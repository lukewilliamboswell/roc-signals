import star.Fuzz
import star.Star
import engine.Core
import pf.Dom
import engine.Engine exposing [Elem, OrderedTable, Table]

## Keys at windows of a view's order: bytes decode into a session over one
## page of ranged views, and after every turn each view must answer for any
## window with exactly the keys a plain list gives there.
##
## The page draws two tables through a window, inside a `when`: a table keyed
## by text, filtered and sorted by a rank of four values, so most rows tie
## (`table`), and an ordered table, whole (`every`) and filtered (`where`).
## Each view reports its order's revision on its list and answers the list's
## `pick` event. A step inserts, edits, ranks, moves, removes or recycles a
## row (removed and inserted again in one turn), puts another ordered table
## with the same rows in its place, rewrites both tables whole,
## changes the query, moves the window, or hides or shows the views. Any
## number of steps may share one turn, so that the rows, the query and the
## window change together.
##
## The model keeps the table's rows as a list in the order their keys
## entered it, and reads a view's order as that list filtered and gathered
## rank by rank. It uses no sort and none of the engine's sequences.
##
## After every turn, for each view:
## - the revision on the page names the order: one revision is never seen
##   with two orders, for the view or for one mounted later in its place;
## - a turn that changes no order (edits in place, moves of the window)
##   leaves every revision as it was, and writes no attribute for it;
## - a turn that wrote rows but leaves a view's order as it was, by the
##   model, leaves that view's revision, also when a key came and went or
##   the table was set anew. A changed query may still give a new one;
## - the keys at windows asked at that revision are the model's slices: the
##   window drawn, whose keys are also the rows drawn; the last two rows, asked
##   past the end; and one row and three rows from every position, so that
##   windows start in, end in and lie inside every run of tied rows;
## - an ask at the revision before a change is answered `OrderChanged`, with
##   no key;
## - an ask creates, moves and removes no row and evaluates no row;
## - the engine is settled, and live allocations return to where they were.

Tag := [ViewRanges]

Op : [Insert(U64, U64), Edit(U64), Rank(U64, U64), Move(U64, Engine.Place(U64)), Remove(U64), Recycle(U64), Renew, Rewrite(U64), Query(U64), Scroll({ start : U64, count : U64 }), Show, Hide]

Row : { rank : U64, edits : U64 }

key_space : U64
key_space = 12

name_of : U64 -> Str
name_of = |key| "k${key.to_str()}"

store = Engine.store(
	Tag.ViewRanges,
	{
		items: Engine.table(Table.empty({})),
		steps: Engine.ordered_table(OrderedTable.empty({})),
		query: Engine.cell(0.U64),
		window: Engine.cell({ start: 0.U64, count: 3.U64 }),
		shown: Engine.cell(True),
		found: Engine.cell(""),
	}.Engine.Cells,
)

cells = store.cells()

## Whether query `q` keeps a row.
keeps : U64 -> (U64, U64 -> Bool)
keeps = |q| |key, rank| match q % 3 {
	0 => True
	1 => key % 3 != 0
	_ => rank > 0
}

## Where a new row goes in the ordered table: the rows of rank 3 last.
end_of : U64 -> Engine.Place(U64)
end_of = |rank| if (rank == 3) Last else First

number_of : Str -> U64
number_of = |name| U64.from_str(name.drop_prefix("k")) ?? crash "view-ranges: a key is k and its number"

op_of : U8, U8, U8 -> Op
op_of = |a, b, c| {
	key = b.to_u64() % key_space
	other = c.to_u64()
	match a % 16 {
		0 | 1 | 2 => Insert(key, other % 4)
		3 => Renew
		4 => Edit(key)
		5 | 6 => Rank(key, other % 4)
		7 | 8 => Move(key, if (other % 14 == 12) First else if (other % 14 == 13) Last else After(other % 14))
		9 => Remove(key)
		10 => Recycle(key)
		11 => Rewrite(b.to_u64() * 256 + other)
		12 => Query(other % 3)
		13 => Scroll({ start: b.to_u64() % 6, count: other % 5 })
		14 => Show
		_ => Hide
	}
}

## The turns of a session. A step whose first byte is 128 or more shares
## its turn with the step after it.
turns_of : List(U8) -> List(List(Op))
turns_of = |bytes| {
	var $turns = []
	var $ops = []
	var $i = 0.U64
	while $i + 2 < bytes.len() {
		first = bytes.get($i) ?? 0
		$ops = $ops.append(op_of(first, bytes.get($i + 1) ?? 0, bytes.get($i + 2) ?? 0))
		$i = $i + 3
		if first < 128 {
			$turns = $turns.append($ops)
			$ops = []
		}
	}
	if ($ops.is_empty()) $turns else $turns.append($ops)
}

## The keys a rewrite holds: those whose bit `seed` sets, from the last.
rewritten : U64 -> List(U64)
rewritten = |seed| {
	var $out = []
	var $bit = 1.U64
	for key in 0.U64..<key_space {
		if (seed // $bit) % 2 == 1 {
			$out = [key].concat($out)
		}
		$bit = $bit * 2
	}
	$out
}

decide : Op -> List(Engine.Write(_))
decide = |op| match op {
	Insert(key, rank) => [cells.items.update(|t| t.insert(name_of(key), { rank, edits: 0 })), cells.steps.update(|t| t.insert_at(key, { rank, edits: 0 }, end_of(rank)))]
	Edit(key) => [cells.items.update(|t| t.update(name_of(key), |row| { ..row, edits: row.edits + 1 })), cells.steps.update(|t| t.update(key, |row| { ..row, edits: row.edits + 1 }))]
	Rank(key, rank) => [cells.items.update(|t| t.update(name_of(key), |row| { ..row, rank })), cells.steps.update(|t| t.update(key, |row| { ..row, rank }))]
	Move(key, place) => [cells.steps.update(|t| t.move(key, place))]
	Remove(key) => [cells.items.update(|t| t.remove(name_of(key))), cells.steps.update(|t| t.remove(key))]
	Recycle(key) => [cells.items.update(|t| if (t.contains(name_of(key))) t.remove(name_of(key)).insert(name_of(key), { rank: 1, edits: 0 }) else t)]
	Renew => [cells.steps.update(|t| t.replace_all(OrderedTable.from_list(t.to_list()) ?? crash "view-ranges: distinct keys"))]
	Rewrite(seed) => {
		keys = rewritten(seed)
		[
			cells.items.set(Table.from_list(keys.map(|key| { key: name_of(key), row: { rank: key % 2, edits: 0 } })) ?? crash "view-ranges: distinct keys"),
			cells.steps.set(OrderedTable.from_list(keys.map(|key| { key, row: { rank: key % 2, edits: 0 } })) ?? crash "view-ranges: distinct keys"),
		]
	}
	Query(q) => [cells.query.set(q)]
	Scroll(at) => [cells.window.set(at)]
	Show => [cells.shown.set(True)]
	Hide => [cells.shown.set(False)]
}

## What a step writes: the tables, the query, the window or whether the views
## show; and whether it sets that whole.
written : Op -> { part : U64, whole : Bool }
written = |op| match op {
	Rewrite(_) => { part: 0, whole: True }
	Query(_) => { part: 1, whole: True }
	Scroll(_) => { part: 2, whole: True }
	Show | Hide => { part: 3, whole: True }
	_ => { part: 0, whole: False }
}

## The steps of a turn as lists that one decision may return: a step that sets
## whole what its list has already written starts the next one.
decisions : List(Op) -> List(List(Op))
decisions = |turn| turn.fold(
	[],
	|lists_so_far, op| match lists_so_far {
		[.. as earlier, now] if !(written(op).whole and now.any(|other| written(other).part == written(op).part)) => earlier.append(now.append(op))
		_ => lists_so_far.append([op])
	},
)

## An asked event's text: the revision, then a start and a count a window.
read_ask : Str -> Engine.AskedRanges(U64)
read_ask = |text| {
	numbers = text.split_on(" ").map(|word| U64.from_str(word) ?? crash "view-ranges: a number")
	order = numbers.first() ?? crash "view-ranges: a revision"
	var $windows = []
	var $i = 1.U64
	while $i + 1 < numbers.len() {
		$windows = $windows.append({ tag: $i // 2, window: { start: numbers.get($i) ?? 0, count: numbers.get($i + 1) ?? 0 } })
		$i = $i + 2
	}
	{ order, windows: $windows }
}

## What the page keeps of an answer: each window's tag and keys, or that the
## order had changed.
told : Try(List(List(Str)), [OrderChanged]) -> Str
told = |found| match found {
	Err(OrderChanged) => "changed"
	Ok(windows) => Str.join_with(windows.map(|keys| "${Str.join_with(keys, ",")};"), "")
}

ranges_of : (k -> Str) -> Engine.RowRanges(ctx, k, _)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
ranges_of = |show| Ranged(
	Engine.view_ranges({
		event: "pick",
		order: "data-order",
		read: read_ask,
		on_keys: Engine.handle(|found| [cells.found.set(told(found.map_ok(|windows| windows.map(|{ tag, keys }| [tag.to_str()].concat(keys.map(show))))))]),
	}),
)

row_view : (k -> Str) -> (Engine.Signal(Engine.ViewRow(ctx, k), k), Engine.State(Engine.ViewRow(ctx, k), Row) -> Elem(Engine.ViewRow(ctx, k)))
row_view = |show| |key, row| Engine.element("li", [Engine.test_id_s(key.map(show))], [Engine.text_s(row.signal().map(|r| r.edits.to_str()))])

## The handler of a turn: that of its first decision, and also of the next.
stepping : List(List(List(Op))) -> Engine.HandlerOf(ctx, Str)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
stepping = |turns| {
	part = |at| Engine.handle(|payload| ((turns.get(U64.from_str(payload) ?? 0) ?? []).get(at) ?? []).map(decide).join())
	most = turns.fold(1.U64, |found, turn| U64.max(found, turn.len()))
	(1.U64).until(most).fold(part(0), |handler, at| handler.also(part(at)))
}

page : List(List(Op)) -> Elem(Engine.StoreRoot(_))
page = |turns| Engine.element(
	"main",
	[],
	[
		Engine.element("input", [Engine.test_id("control"), Engine.on("input", stepping(turns.map(decisions)))], []),
		Engine.element("p", [Engine.test_id("found"), Engine.attr_s("title", cells.found.signal())], []),
		Engine.when(
			cells.shown.signal(),
			|| Engine.element(
				"div",
				[],
				[
					# This list handles an event of its own beside its view's.
					Engine.element(
						"ul",
						[Engine.test_id("table"), Engine.on("click", Engine.does([cells.found.set("clicked")]))],
						[
							Engine.element("p", [], []),
							Engine.table_view(
								cells.items,
								{ query: cells.query.signal(), plan: |q| { keep: |key, row| keeps(q)(number_of(key), row.rank), sort: |_, row| row.rank }, window: cells.window.signal(), count: Counted("data-count"), ranges: ranges_of(|key| key) },
								row_view(|key| key),
							),
						],
					),
					Engine.element("ul", [Engine.test_id("every")], [Engine.ordered_view(cells.steps, { window: cells.window.signal(), ranges: ranges_of(name_of) }, row_view(name_of))]),
					Engine.element("ul", [Engine.test_id("where")], [Engine.ordered_view_where(cells.steps, { query: cells.query.signal(), keep: |q| |key, row| keeps(q)(key, row.rank), window: cells.window.signal(), ranges: ranges_of(name_of) }, row_view(name_of))]),
				],
			),
			|| Engine.text(""),
		),
	],
)

lists : List(Str)
lists = ["table", "every", "where"]

## Whether a step can change no order.
keeps_order : Op -> Bool
keeps_order = |op| match op {
	Edit(_) | Scroll(_) => True
	_ => False
}

## Whether a list's revision may change with this step only if its order does.
keeps_name : Op -> Bool
keeps_name = |op| match op {
	Query(_) | Show | Hide => False
	_ => True
}

## The model: the table's rows in the order their keys entered it, and the
## ordered table's rows in their order.
Model : { items : List({ key : U64, rank : U64 }), steps : List({ key : U64, rank : U64 }), query : U64, window : { start : U64, count : U64 }, shown : Bool }

model_after : Model, Op -> Model
model_after = |m, op| {
	holds = |rows, key| rows.any(|r| r.key == key)
	ranked = |rows, key, rank| rows.map(|r| if (r.key == key) { key, rank } else r)
	without = |rows, key| rows.drop_if(|r| r.key == key)
	match op {
		Insert(key, rank) => {
			..m,
			items: if (holds(m.items, key)) m.items else m.items.append({ key, rank }),
			steps: if (holds(m.steps, key)) m.steps else if (end_of(rank) == Last) m.steps.append({ key, rank }) else [{ key, rank }].concat(m.steps),
		}
		Edit(_) | Renew => m
		Rank(key, rank) => { ..m, items: ranked(m.items, key, rank), steps: ranked(m.steps, key, rank) }
		Move(key, place) => match m.steps.find_first(|r| r.key == key) {
			Err(_) => m
			Ok(row) => {
				rest = without(m.steps, key)
				match place {
					First => { ..m, steps: [row].concat(rest) }
					Last => { ..m, steps: rest.append(row) }
					Before(_) => crash "view-ranges: no step places a row before another"
					After(anchor) => if (holds(rest, anchor)) { ..m, steps: rest.fold([], |out, r| if (r.key == anchor) out.append(r).append(row) else out.append(r)) } else m
				}
			}
		}
		Remove(key) => { ..m, items: without(m.items, key), steps: without(m.steps, key) }
		Recycle(key) => if (holds(m.items, key)) { ..m, items: without(m.items, key).append({ key, rank: 1 }) } else m
		Rewrite(seed) => {
			rows = rewritten(seed).map(|key| { key, rank: key % 2 })
			{ ..m, items: rows, steps: rows }
		}
		Query(q) => { ..m, query: q }
		Scroll(at) => { ..m, window: at }
		Show => { ..m, shown: True }
		Hide => { ..m, shown: False }
	}
}

## The order of each view, by list name.
model_orders : Model -> List(List(Str))
model_orders = |m| {
	kept = |rows| rows.keep_if(|r| keeps(m.query)(r.key, r.rank))
	names = |rows| rows.map(|r| name_of(r.key))
	by_rank = [0.U64, 1, 2, 3].map(|rank| kept(m.items).keep_if(|r| r.rank == rank)).join()
	[names(by_rank), names(m.steps), names(kept(m.steps))]
}

slice : List(Str), { start : U64, count : U64 } -> List(Str)
slice = |keys, { start, count }| keys.drop_first(start).take_first(count)

list_node : Dom.Model, Str -> U64
list_node = |dom, list| Dom.by_attr(dom, "data-testid", list) ?? crash "view-ranges: no ${list} on the page"

revision_of : Dom.Model, Str -> Str
revision_of = |dom, list| Dom.attr_of(Dom.node(dom, list_node(dom, list)), "data-order")

drawn : Dom.Model, Str -> List(Str)
drawn = |dom, list| Dom.node(dom, list_node(dom, list)).kids.keep_if(|kid| Dom.node(dom, kid).tag == "li").map(|kid| Dom.attr_of(Dom.node(dom, kid), "data-testid"))

fire : Core.App(st), Dom.Model, Str, Str, Str -> { eng : Core.App(st), dom : Dom.Model }
fire = |eng, dom, id, event, payload| {
	target = Dom.target(dom, list_node(dom, id), event, Bool.True) ?? crash "view-ranges: ${id} does not handle ${event}"
	(next, cmds) = Core.take_cmds(Core.event(eng, target.node, target.handler, payload), [])
	{ eng: next, dom: Dom.apply(dom, cmds) }
}

## The rows created, removed and moved, and the closures evaluated.
work : Core.App(st) -> { rows : List(U64), evals : U64 }
work = |eng| {
	w = Core.work_counters(eng)
	{ rows: [1, 22, 4].map(|i| w.get(i) ?? 0), evals: Core.evals(eng) }
}

## What a session did: its turns, the turns of three writes or more, the most
## orders one list showed, and the most rows.
Tally : { turns : U64, long : U64, orders : U64, rows : U64 }

no_tally : Tally
no_tally = { turns: 0, long: 0, orders: 0, rows: 0 }

## What some walks must do, by name. A run whose sessions never do one of
## these fails, so a search that tries nothing can't pass.
goals : Tally -> List({ name : Str, reached : Bool })
goals = |tally| [
	{ name: "20 turns", reached: tally.turns >= 20 },
	{ name: "three turns of three writes or more", reached: tally.long >= 3 },
	{ name: "ten orders of one list", reached: tally.orders >= 10 },
	{ name: "eight rows", reached: tally.rows >= 8 },
]

mark! : Tally => {}
mark! = |tally| {
	for { name, reached } in goals(tally) {
		if reached {
			Star.mark!(name)
		}
	}
}

run : List(List(Op)) -> Tally
run = |turns| {
	program = Engine.program_store({ max_inflight: 8 }, || store, || page(turns))
	(eng0, cmds0, _) = (Core.driver(program).init)([])
	var $eng = eng0
	var $dom = Dom.apply(Dom.new({}), cmds0)
	var $m = { items: [], steps: [], query: 0, window: { start: 0, count: 3 }, shown: True }
	# Every revision a list has shown, with the order it named.
	var $seen = lists.map(|list| [(revision_of($dom, list), [])])
	# The revision and order each list ended the last turn with, if shown.
	var $last = lists.map(|list| (revision_of($dom, list), []))
	var $i = 0.U64
	var $rows = 0.U64
	for turn in turns {
		attrs = Core.work_counters($eng).get(9) ?? 0
		stepped = fire($eng, $dom, "control", "input", $i.to_str())
		$eng = stepped.eng
		$dom = stepped.dom
		$m = turn.fold($m, model_after)
		$rows = U64.max($rows, $m.items.len())
		match Core.settled($eng) {
			Ok(_) => {}
			Err({ note, .. }) => crash "view-ranges: after ${Str.inspect(turn)} the engine is not settled: ${note}"
		}
		if turn.all(keeps_order) {
			# A row that enters writes its attributes by another command.
			now = Core.work_counters($eng).get(9) ?? 0
			if now != attrs {
				crash "view-ranges: ${Str.inspect(turn)} wrote ${(now - attrs).to_str()} attributes, and it changed no order"
			}
		}
		if !$m.shown {
			$last = []
		} else {
			orders = model_orders($m)
			now_last = List.map2(lists, orders, |list, order| (revision_of($dom, list), order))
			for at in 0.U64..<$last.len() {
				list = lists.get(at) ?? ""
				(revision, order) = now_last.get(at) ?? crash "view-ranges: a list"
				if ($last.get(at) ?? ("", [])).1 == order and ($last.get(at) ?? ("", [])).0 != revision and turn.all(keeps_name) {
					crash "view-ranges: ${Str.inspect(turn)} gave the ${list} view revision ${revision}, but its order is still ${Str.inspect(order)}"
				}
			}
			$last = now_last
			for at in 0.U64..<lists.len() {
				list = lists.get(at) ?? ""
				order = orders.get(at) ?? []
				history = $seen.get(at) ?? []
				revision = revision_of($dom, list)
				for (earlier, named) in history {
					if earlier == revision and named != order {
						crash "view-ranges: after ${Str.inspect(turn)} the ${list} view names ${Str.inspect(order)} with revision ${revision}, which named ${Str.inspect(named)}"
					}
				}
				every_start = (0.U64).until(order.len()).fold([], |out, start| out.append({ start, count: 1 }).append({ start, count: 3 }))
				windows = [$m.window, { start: order.len().max(2) - 2, count: U64.highest }].concat(every_start)
				payload = |asked| Str.join_with([asked].concat(windows.map(|w| "${w.start.to_str()} ${w.count.to_str()}")), " ")
				before = work($eng)
				answered = fire($eng, $dom, list, "pick", payload(revision))
				after = work(answered.eng)
				got = Dom.attr_of(Dom.node(answered.dom, list_node(answered.dom, "found")), "title")
				want = told(Ok(windows.map_with_index(|window, tag| [tag.to_str()].concat(slice(order, window)))))
				if got != want {
					crash "view-ranges: after ${Str.inspect(turn)} the ${list} view answers ${got} for ${Str.inspect(windows)}, but its order ${Str.inspect(order)} gives ${want}"
				}
				if drawn($dom, list) != slice(order, $m.window) {
					crash "view-ranges: after ${Str.inspect(turn)} the ${list} view draws ${Str.inspect(drawn($dom, list))}, not the keys it answers for its window"
				}
				# The one evaluation is the page's reading of the answer.
				if after.rows != before.rows or after.evals != before.evals + 1 {
					crash "view-ranges: an ask of the ${list} view did work: ${Str.inspect(before)} to ${Str.inspect(after)}"
				}
				stale = match history.last() {
					Ok((earlier, _)) if earlier != revision => fire(answered.eng, answered.dom, list, "pick", payload(earlier))
					_ => fire(answered.eng, answered.dom, list, "pick", payload("99999999"))
				}
				refused = Dom.attr_of(Dom.node(stale.dom, list_node(stale.dom, "found")), "title")
				if refused != "changed" {
					crash "view-ranges: after ${Str.inspect(turn)} the ${list} view answered an ask of an order it no longer has with ${refused}"
				}
				$eng = stale.eng
				$dom = stale.dom
				$seen = $seen.set(at, if (history.any(|(earlier, _)| earlier == revision)) history else history.append((revision, order))) ?? $seen
			}
			clicked = fire($eng, $dom, "table", "click", "")
			if Dom.attr_of(Dom.node(clicked.dom, list_node(clicked.dom, "found")), "title") != "clicked" {
				crash "view-ranges: the list's own click did not reach its handler"
			}
			$eng = clicked.eng
			$dom = clicked.dom
		}
		$i = $i + 1
	}
	{ turns: turns.len(), long: turns.count_if(|turn| turn.len() >= 3), orders: $seen.fold(0, |most, history| U64.max(most, history.len())), rows: $rows }
}

## A session's bytes, and then `length` more writes that `seed` stands for
## (`walk`). Few bytes make a long session this way.
Input : { events : List(U8), seed : U64, length : U8 }

test! : Input => Fuzz.Outcome
test! = |{ events, seed, length }| {
	Star.expect_no_leaks!(|| mark!(run(turns_of(events.concat(walk(seed, length))))))
	Fuzz.keep
}

## A saved session, by its bytes.
ex : Str, List(U8) -> Fuzz.Example(Input)
ex = |name, bytes| Fuzz.example({ name, revision: "1", make: || { events: bytes, seed: 0, length: 0 } })

## The bytes of `length` writes, the same for a seed in every run. An odd
## seed makes long turns: seven of eight steps write rows and share
## theirs with the next, so the ordered table stops naming the changes of its
## order.
walk : U64, U8 -> List(U8)
walk = |seed, length| {
	var $state = seed % 2_147_483_648
	var $bytes = []
	for at in 0.U64..<(length.to_u64() * 3) {
		$state = ($state * 1_103_515_245 + 12_345) % 2_147_483_648
		byte = ($state // 65_536) % 256
		shares = seed % 2 == 1 and at % 3 == 0 and ($state // 16_777_216) % 8 != 0
		$bytes = $bytes.append((if (shares) 128 + byte % 11 else byte).to_u8_wrap())
	}
	$bytes
}

fuzz_target = Fuzz.target_with!({
	name: "view-ranges",
	examples: [
		# Keys 1, 2 and 3 tie; 1 leaves and comes back in one turn, then in two.
		ex("a-tied-key-comes-back", [0, 1, 1, 0, 2, 1, 0, 3, 1, 10, 1, 0, 9, 2, 0, 0, 2, 1]),
		# Ranks 0, four of 1, two of 2, under windows inside the four, over the
		# edge between two ties, and across all: then the second of the four
		# leaves and comes back last of them, and one of them joins the last tie.
		ex("windows-in-and-over-ties", [0, 0, 0, 0, 1, 1, 0, 2, 1, 0, 3, 1, 0, 4, 1, 0, 5, 2, 0, 6, 2, 13, 2, 2, 13, 3, 3, 13, 0, 4, 10, 2, 0, 13, 2, 2, 5, 1, 2]),
		# Six rows, a window of one: ranks and moves past it, an edit, a scroll.
		ex("changes-outside-the-window", [0, 1, 0, 0, 2, 1, 0, 3, 1, 0, 4, 2, 0, 5, 2, 0, 6, 3, 13, 0, 1, 5, 6, 2, 7, 1, 6, 4, 6, 0, 13, 2, 3]),
		# Rows, the query and the window two at a time: a row enters above the
		# window as it moves, a query changes as it moves, a row moves under
		# another query, and all three.
		ex("two-writes-in-one-turn", [11, 15, 170, 128, 0, 1, 13, 1, 2, 140, 0, 1, 13, 2, 3, 133, 3, 0, 12, 0, 2, 135, 5, 12, 140, 0, 0, 13, 0, 4]),
		# A query, a rewrite, a rewrite to the same rows, hidden, changed while hidden, shown.
		ex("query-rewrite-and-remount", [11, 15, 255, 12, 0, 1, 11, 15, 255, 11, 15, 255, 15, 0, 0, 0, 3, 2, 9, 1, 0, 14, 0, 0, 15, 0, 0, 14, 0, 0, 12, 0, 2]),
		# One turn each: rows, a rewrite, a move and another rewrite; the window
		# twice; the query there and back; hidden and shown; a row, then the
		# rows it left before, set again.
		ex("cells-set-again-in-one-turn", [128, 1, 0, 139, 15, 255, 135, 3, 12, 11, 0, 31, 141, 1, 2, 13, 0, 3, 140, 0, 1, 12, 0, 0, 143, 0, 0, 14, 0, 0, 137, 2, 0, 11, 0, 31]),
		# Keys 1 and 2; then 3 enters and leaves in one turn, and 1 leaves and
		# comes back where it was, last, in another.
		ex("a-key-that-comes-and-goes", [0, 2, 0, 0, 1, 1, 128, 3, 1, 9, 3, 0, 137, 1, 0, 0, 1, 1]),
		# Keys 10, 9, 3, 2 and 1; then 10 goes after 9 and 1 after 3 in one turn.
		# All but the first and last place change, and no row changes both of
		# its neighbours.
		ex("two-moves-in-one-turn", [0, 10, 3, 0, 9, 3, 0, 3, 3, 0, 2, 3, 0, 1, 3, 135, 10, 9, 7, 1, 3]),
		Fuzz.example({ name: "a-walk-with-short-turns", revision: "1", make: || { events: [], seed: 134628390, length: 200 } }),
		Fuzz.example({ name: "a-walk-with-long-turns", revision: "1", make: || { events: [], seed: 134628389, length: 200 } }),
		Fuzz.example({ name: "a-walk-with-longer-turns", revision: "1", make: || { events: [], seed: 1797684959, length: 200 } }),
	],
	generator: {
		seed: Fuzz.u64_in(0, 2_147_483_647),
		length: Fuzz.u8,
		events: Fuzz.list(Fuzz.u8, 120),
	}.Fuzz,
	test!,
	show: |{ events, seed, length }| Str.inspect(turns_of(events.concat(walk(seed, length)))),
}).with_goals(goals(no_tally).map(|{ name, .. }| name))

## The same property, model and saved inputs used by the standalone app and suite.
FuzzViewRangesProperty := [].{
	target = fuzz_target
}

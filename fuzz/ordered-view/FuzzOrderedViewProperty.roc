import star.Fuzz
import star.Star
import engine.Core
import pf.Dom
import engine.Engine exposing [Elem, OrderedTable, Table]

## Ordered views of one ordered table: bytes decode into a session of
## decisions over one app, and after every decision the page must be what a
## model of the table says, the engine must be settled, and the rows must
## change exactly as the window before and after require.
##
## The app draws one ordered table cell (keys 0 to 15, a number per row)
## three times, inside a `when`: every row through `ordered_view_counted`
## (its count on the list's `data-count`), a window of it through
## `ordered_view`, and the same window of the rows a query keeps through
## `ordered_view_where` (every row, rows holding an even number, or keys not
## divisible by three). Each drawn row shows its number and reads a
## `keyed_table` selection of picked keys as its class. A decision inserts,
## moves, updates or removes a row, undoes the last turn that wrote the
## table (its inverse, read before the decision), rewrites the table whole,
## picks a key, changes the query or the window (alone, or with a move in
## the same event), or shows or hides the views.
##
## After every step:
## - every view draws, in order, the keys the model's list gives for it,
##   each with its number and its class, and the count is the table's;
## - the engine is settled (`Core.settled`), which checks every view against
##   one built from scratch and every selector against its table;
## - over the three views the rows created, removed and moved are exactly
##   what turning each view's drawn keys before into its keys after costs:
##   the keys that enter, those that leave, and the kept keys off one
##   longest run of their old order (so one move within a window is one
##   MOVE, and an insert one INST);
## - a write of one row's number re-writes that row's text in each view that
##   draws it before and after, and nothing else; a pick re-evaluates and
##   re-writes that row's class in each view that draws it, and nothing else;
## - live allocations return to where they were (`Star.expect_no_leaks!`).

Tag := [OrderedView]

key_space : U64
key_space = 16

Place : [First, Last, Before(U64), After(U64)]

## One decision of the session.
Op : [Insert(U64, Place), Move(U64, Place), Update(U64), Remove(U64), Undo, Rewrite(U64), Pick(U64), Query(U64), Scroll({ start : U64, count : U64 }), MoveScroll(U64, Place, { start : U64, count : U64 }), MoveQuery(U64, Place, U64), Show, Hide]

start_rows : List({ key : U64, row : U64 })
start_rows = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11].map(|key| { key, row: key })

items : OrderedTable(U64, U64)
items = match OrderedTable.from_list(start_rows) {
	Ok(table) => table
	Err(DuplicateKey(_)) => crash "ordered-view: the keys repeat"
}

store = Engine.store(
	Tag.OrderedView,
	{
		items: Engine.ordered_table(items),
		picked: Engine.table(Table.empty({})),
		query: Engine.cell(0.U64),
		window: Engine.cell({ start: 0.U64, count: 4.U64 }),
		shown: Engine.cell(True),
	}.Engine.Cells,
)

cells = store.cells()

## Whether query `q` keeps a row.
keeps : U64 -> (U64, U64 -> Bool)
keeps = |q| |key, row| match q % 3 {
	0 => True
	1 => row % 2 == 0
	_ => key % 3 != 0
}

place_of : U64 -> Place
place_of = |n| {
	m = n % 34
	if m == 0 {
		First
	} else if m == 1 {
		Last
	} else if m < 18 {
		Before(m - 2)
	} else {
		After(m - 18)
	}
}

## Decode one decision from three bytes.
op_of : U8, U8, U8 -> Op
op_of = |a, b, c| {
	key = b.to_u64() % key_space
	place = place_of(c.to_u64())
	at = { start: c.to_u64() % 8, count: 1 + (c.to_u64() // 8) % 5 }
	match a % 16 {
		0 => Insert(key, place)
		1 | 2 | 3 => Move(key, place)
		4 => Update(key)
		5 => Remove(key)
		6 => Undo
		7 => Rewrite(b.to_u64() * 256 + c.to_u64())
		8 => Pick(key)
		9 => Query(c.to_u64() % 3)
		10 => Scroll(at)
		11 => MoveScroll(key, place, at)
		12 => MoveQuery(key, place, c.to_u64() % 3)
		13 => Insert(16 + key, place)
		14 => Show
		_ => Hide
	}
}

ops_of : List(U8) -> List(Op)
ops_of = |bytes| {
	var $ops = []
	var $i = 0.U64
	while $i + 2 < bytes.len() {
		$ops = $ops.append(op_of(bytes.get($i) ?? 0, bytes.get($i + 1) ?? 0, bytes.get($i + 2) ?? 0))
		$i = $i + 3
	}
	$ops
}

## The rows a rewrite holds: the keys below 16 whose bit `seed` sets.
rewrite_rows : U64 -> List({ key : U64, row : U64 })
rewrite_rows = |seed| {
	var $out = []
	var $bit = 1.U64
	for key in 0.U64..<16 {
		if (seed // $bit) % 2 == 1 {
			$out = $out.append({ key, row: key + seed % 3 })
		}
		$bit = $bit * 2
	}
	$out
}

## The decisions travel as their index into a list the control's handler
## keeps; the payload is the index as text.
decide : Op, OrderedTable(U64, U64) -> List(Engine.Write(_))
decide = |op, before| match op {
	Insert(key, place) => [cells.items.update(|t| t.insert_at(key, key * 10, place))]
	Move(key, place) => [cells.items.update(|t| t.move(key, place))]
	Update(key) => [cells.items.update(|t| t.update(key, |row| row + 1))]
	Remove(key) => [cells.items.update(|t| t.remove(key))]
	Undo =>
		match before.inverse() {
			Ok(writes) => [cells.items.update(|t| t.apply(writes))]
			Err(Rewritten) => []
		}
	Rewrite(seed) =>
		match OrderedTable.from_list(rewrite_rows(seed)) {
			Ok(table) => [cells.items.set(table)]
			Err(DuplicateKey(_)) => crash "ordered-view: a rewrite repeats a key"
		}
	Pick(key) => [cells.picked.update(|t| if (t.contains(key)) t.remove(key) else t.insert(key, {}))]
	Query(q) => [cells.query.set(q)]
	Scroll(at) => [cells.window.set(at)]
	MoveScroll(key, place, at) => [cells.items.update(|t| t.move(key, place)), cells.window.set(at)]
	MoveQuery(key, place, q) => [cells.items.update(|t| t.move(key, place)), cells.query.set(q)]
	Show => [cells.shown.set(True)]
	Hide => [cells.shown.set(False)]
}

payload_of : Op -> Str
payload_of = |op| Str.inspect(op)

row_view : Engine.Selection(ctx, U64, Str) -> (Engine.Signal(Engine.ViewRow(ctx, U64), U64), Engine.State(Engine.ViewRow(ctx, U64), U64) -> Elem(Engine.ViewRow(ctx, U64)))
	where [ctx.store : () -> Engine.Reach(ctx, _)]
row_view = |picked| |key, row| Engine.element("li", [Engine.test_id_s(key.map(|k| k.to_str())), Engine.class_s(picked.select())], [Engine.text_s(row.signal().map(|n| n.to_str()))])

## The page: the control, then the three views in a `when`. The control's
## payload is a decision's index in `pending`, the session's list.
page : List(Op) -> Elem(Engine.StoreRoot(_))
page = |pending| {
	picked = Engine.keyed_table(cells.picked, |held| if (held.is_ok()) "picked" else "")
	Engine.element(
		"main",
		[],
		[
			Engine.element("input", [Engine.test_id("control"), Engine.on("input", Engine.handle_by(cells.items.signal(), |before, payload| decide(pending.get(U64.from_str(payload) ?? 0) ?? Hide, before)))], []),
			Engine.when(
				cells.shown.signal(),
				|| Engine.element(
					"div",
					[],
					[
						Engine.element("ul", [Engine.test_id("every")], [Engine.ordered_view_counted(cells.items, { window: Engine.const(Engine.every_row) }, "data-count", row_view(picked))]),
						Engine.element("ul", [Engine.test_id("windowed")], [Engine.ordered_view(cells.items, { window: cells.window.signal() }, row_view(picked))]),
						Engine.element("ul", [Engine.test_id("filtered")], [Engine.ordered_view_where(cells.items, { query: cells.query.signal(), keep: keeps, window: cells.window.signal() }, row_view(picked))]),
					],
				),
				|| Engine.text(""),
			),
		],
	)
}

## The model: the rows in order, the rows the last writing turn of the
## table began with (or that it rewrote the table), the picks, the query,
## the window and whether the views are shown.
Model : { rows : List({ key : U64, row : U64 }), before : [Keyed(List({ key : U64, row : U64 })), Rewritten], picked : List(U64), query : U64, window : { start : U64, count : U64 }, shown : Bool }

model_start : Model
model_start = { rows: start_rows, before: Keyed(start_rows), picked: [], query: 0, window: { start: 0, count: 4 }, shown: True }

put_in : List({ key : U64, row : U64 }), { key : U64, row : U64 }, Place -> List({ key : U64, row : U64 })
put_in = |rows, entry, place| match place {
	First => [entry].concat(rows)
	Last => rows.append(entry)
	Before(anchor) => {
		at = rows.find_first_index(|r| r.key == anchor) ?? crash "ordered-view: anchor"
		rows.take_first(at).append(entry).concat(rows.drop_first(at))
	}
	After(anchor) => {
		at = rows.find_first_index(|r| r.key == anchor) ?? crash "ordered-view: anchor"
		rows.take_first(at + 1).append(entry).concat(rows.drop_first(at + 1))
	}
}

held_anchor : List({ key : U64, row : U64 }), Place, U64 -> Bool
held_anchor = |rows, place, key| match place {
	Before(anchor) | After(anchor) => anchor != key and rows.any(|r| r.key == anchor)
	_ => Bool.True
}

model_rows_after : List({ key : U64, row : U64 }), Op -> List({ key : U64, row : U64 })
model_rows_after = |rows, op| {
	held = |key| rows.any(|r| r.key == key)
	move = |key, place|
		if held(key) and held_anchor(rows, place, key) {
			entry = rows.find_first(|r| r.key == key) ?? crash "ordered-view: held"
			put_in(rows.drop_if(|r| r.key == key), entry, place)
		} else {
			rows
		}
	match op {
		Insert(key, place) => if (held(key) or !held_anchor(rows, place, key)) rows else put_in(rows, { key, row: key * 10 }, place)
		Move(key, place) | MoveScroll(key, place, _) | MoveQuery(key, place, _) => move(key, place)
		Update(key) => rows.map(|r| if (r.key == key) { key, row: r.row + 1 } else r)
		Remove(key) => rows.drop_if(|r| r.key == key)
		_ => rows
	}
}

model_after : Model, Op -> Model
model_after = |m, op| match op {
	Insert(_, _) | Move(_, _) | Update(_) | Remove(_) | MoveScroll(_, _, _) | MoveQuery(_, _, _) => {
		rows = model_rows_after(m.rows, op)
		next = { ..m, rows, before: Keyed(m.rows) }
		match op {
			MoveScroll(_, _, at) => { ..next, window: at }
			MoveQuery(_, _, q) => { ..next, query: q }
			_ => next
		}
	}
	Undo =>
		match m.before {
			Keyed(earlier) => { ..m, rows: earlier, before: Keyed(m.rows) }
			Rewritten => m
		}
	Rewrite(seed) => { ..m, rows: rewrite_rows(seed), before: Rewritten }
	Pick(key) => { ..m, picked: if (m.picked.contains(key)) m.picked.drop_if(|k| k == key) else m.picked.append(key) }
	Query(q) => { ..m, query: q }
	Scroll(at) => { ..m, window: at }
	Show => { ..m, shown: True }
	Hide => { ..m, shown: False }
}

## The keys each view draws: every row, the window, the window of the kept.
views_of : Model -> List(List(U64))
views_of = |m|
	if m.shown {
		keys = m.rows.map(|r| r.key)
		kept = m.rows.keep_if(|r| keeps(m.query)(r.key, r.row)).map(|r| r.key)
		[keys, keys.drop_first(m.window.start).take_first(m.window.count), kept.drop_first(m.window.start).take_first(m.window.count)]
	} else {
		[[], [], []]
	}

## The length of a longest increasing run.
longest_increasing : List(U64) -> U64
longest_increasing = |values| {
	ends = values.fold(
		[],
		|best, value| {
			lengths = best.map(|(v, n)| if (v < value) n else 0)
			longest = lengths.fold(0, |acc, n| if (n > acc) n else acc)
			best.append((value, longest + 1))
		},
	)
	ends.fold(0, |acc, (_, n)| if (n > acc) n else acc)
}

## What turning `old` into `new` costs: rows that enter, that leave, and
## kept rows that move.
structure : List(U64), List(U64) -> { created : U64, removed : U64, moved : U64 }
structure = |old, new| {
	retained = new.keep_if(|key| old.contains(key)).map(|key| old.find_first_index(|x| x == key) ?? 0)
	{
		created: new.keep_if(|key| !old.contains(key)).len(),
		removed: old.keep_if(|key| !new.contains(key)).len(),
		moved: retained.len() - longest_increasing(retained),
	}
}

total : List({ created : U64, removed : U64, moved : U64 }) -> { created : U64, removed : U64, moved : U64 }
total = |parts| parts.fold({ created: 0, removed: 0, moved: 0 }, |a, b| { created: a.created + b.created, removed: a.removed + b.removed, moved: a.moved + b.moved })

## What the page shows: per view, each row's key, number and class.
shown : Dom.Model, Str -> List(Str)
shown = |dom, list| match Dom.by_attr(dom, "data-testid", list) {
	Err(NotFound) => []
	Ok(node) => Dom.node(dom, node).kids.keep_if(|kid| Dom.node(dom, kid).tag == "li").map(
		|kid| {
			row = Dom.node(dom, kid)
			"${Dom.attr_of(row, "data-testid")}:${Dom.text_of(dom, kid)}:${Dom.attr_of(row, "class")}"
		},
	)
}

model_shown : Model -> List(List(Str))
model_shown = |m| views_of(m).map(
	|keys| keys.map(
		|key| {
			row = (m.rows.find_first(|r| r.key == key) ?? { key, row: 0 }).row
			"${key.to_str()}:${row.to_str()}:${if (m.picked.contains(key)) "picked" else ""}"
		},
	),
)

count_shown : Dom.Model -> Str
count_shown = |dom| match Dom.by_attr(dom, "data-testid", "every") {
	Ok(node) => Dom.attr_of(Dom.node(dom, node), "data-count")
	Err(NotFound) => ""
}

work : Core.App(st) -> { created : U64, removed : U64, moved : U64, text : U64, attrs : U64, evals : U64 }
work = |eng| {
	w = Core.work_counters(eng)
	{ created: w.get(1) ?? 0, removed: w.get(22) ?? 0, moved: w.get(4) ?? 0, text: w.get(2) ?? 0, attrs: w.get(3) ?? 0, evals: Core.evals(eng) }
}

run : List(Op) -> {}
run = |ops| {
	program = Engine.program_store({ max_inflight: 8 }, || store, || page(ops))
	(eng0, cmds0, _) = (Core.driver(program).init)([])
	var $eng = eng0
	var $dom = Dom.apply(Dom.new({}), cmds0)
	var $m = model_start
	var $i = 0.U64
	for op in ops {
		control = Dom.by_attr($dom, "data-testid", "control") ?? crash "ordered-view: the control is not drawn"
		target = match Dom.target($dom, control, "input", Bool.True) {
			Ok(found) => found
			Err(NoHandler) => crash "ordered-view: the control has no input handler"
		}
		was = work($eng)
		(eng, cmds) = Core.take_cmds(Core.event($eng, target.node, target.handler, $i.to_str()), [])
		dom = Dom.apply($dom, cmds)
		now = work(eng)
		after = model_after($m, op)
		match Core.settled(eng) {
			Ok(_) => {}
			Err({ note, .. }) => crash "ordered-view: after ${Str.inspect(op)} the engine is not settled: ${note}"
		}
		got = ["every", "windowed", "filtered"].map(|list| shown(dom, list))
		if got != model_shown(after) {
			crash "ordered-view: after ${Str.inspect(op)} the page shows ${Str.inspect(got)} but the model says ${Str.inspect(model_shown(after))}"
		}
		if after.shown and count_shown(dom) != after.rows.len().to_str() {
			crash "ordered-view: after ${Str.inspect(op)} the count is ${count_shown(dom)}, not ${after.rows.len().to_str()}"
		}
		before_views = views_of($m)
		after_views = views_of(after)
		if $m.shown and after.shown {
			want = total(List.map2(before_views, after_views, |old, new| structure(old, new)))
			did = { created: now.created - was.created, removed: now.removed - was.removed, moved: now.moved - was.moved }
			if did != want {
				crash "ordered-view: ${Str.inspect(op)} from ${Str.inspect($m)} changed the rows by ${Str.inspect(did)}, but the views' windows need ${Str.inspect(want)}"
			}
			drawing = |key| List.map2(before_views, after_views, |old, new| old.contains(key) and new.contains(key)).keep_if(|both| both).len()
			match op {
				Update(key) =>
					if now.text - was.text != drawing(key) or now.attrs != was.attrs {
						crash "ordered-view: ${Str.inspect(op)} wrote ${(now.text - was.text).to_str()} texts and ${(now.attrs - was.attrs).to_str()} attributes, not ${drawing(key).to_str()} texts"
					}
				Pick(key) => {
					# A table selection marks the drawn row of the one key it wrote
					# when one is fewer than the rows a view draws, and every drawn
					# row (which prune) otherwise.
					evals = after_views.fold(0, |acc, keys| if (keys.len() > 1) acc + (if (keys.contains(key)) 1 else 0) else acc + keys.len())
					if now.attrs - was.attrs != drawing(key) or now.evals - was.evals != evals or now.text != was.text {
						crash "ordered-view: ${Str.inspect(op)} cost ${Str.inspect({ evals: now.evals - was.evals, attrs: now.attrs - was.attrs })}, not ${Str.inspect({ evals, attrs: drawing(key) })}"
					}
				}
				_ => {}
			}
		}
		$eng = eng
		$dom = dom
		$m = after
		$i = $i + 1
	}
	{}
}

Input : { events : List(U8) }

test! : Input => Fuzz.Outcome
test! = |{ events }| {
	Star.expect_no_leaks!(|| run(ops_of(events)))
	Fuzz.keep
}

## A saved session, by its bytes.
ex : Str, List(U8) -> Fuzz.Example(Input)
ex = |name, bytes| Fuzz.example({ name, revision: "1", make: || { events: bytes } })

fuzz_target = Fuzz.target_with!({
	name: "ordered-view",
	examples: [
		# Move 2 first (in the window), move 9 after 10, update 1, insert 20 before 3, undo.
		ex("moves-an-insert-and-undo", [1, 2, 0, 1, 9, 28, 4, 1, 0, 13, 4, 5, 6, 0, 0]),
		# Query of even numbers, update 2 (it leaves), pick 4, move 4 before 7 with the window scrolled,
		# move 6 first with the query changed.
		ex("filtered-rows-enter-and-leave", [9, 0, 1, 4, 2, 0, 8, 4, 0, 11, 4, 9, 12, 6, 2]),
		# Hide, move 3 last, rewrite, show, undo of a rewrite (nothing), remove 3.
		ex("hidden-rewrite-and-show", [15, 0, 0, 1, 3, 1, 7, 1, 77, 14, 0, 0, 6, 0, 0, 5, 3, 0]),
		# Found by a campaign: a pick of a key drawn in one view while two views draw one row each.
		ex("pick-beside-one-row-windows", [10, 0, 1, 8, 0, 0]),
	],
	generator: Fuzz.map(Fuzz.list(Fuzz.u8, 240), |bytes| { events: bytes }),
	test!,
	show: |{ events }| Str.inspect(ops_of(events)),
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzOrderedViewProperty := [].{
	target = fuzz_target
}

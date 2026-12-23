import star.Fuzz
import star.Star
import engine.Core
import pf.Dom
import engine.Engine exposing [Elem, OrderedTable, Table]

## The selection of a table in a mounted page, against a model that keeps the
## selected keys in a plain list.
##
## The page draws the same rows twice, from a table and from an ordered
## table, each through a window. Two labels stand before the lists and show
## how many rows are selected. An event is up to six writes, all in one
## decision: rows put, taken out, taken out and put back, all edited, all
## replaced inside an `update`, by a `set` or by a reset, and keys selected,
## added, taken out or cleared. A row whose number divides by four is a
## heading, which can't be selected. The view scrolls and hides between them.
##
## After every event:
## - both labels and every drawn row show what the model says, so a label
##   that stands before its list never shows the count of the turn before;
## - the engine is settled, which also compares the selection with the table;
## - an event that only selects or takes out a few keys evaluates the
##   four labels and at most the drawn rows of those keys (every drawn row, if it
##   names as many keys), and no more attributes change than rows that did.
##
## The session frees everything it allocated.
Tag := [SelectableTable]

Row : { key : U64, row : U64 }

key_space : U64
key_space = 12

selectable : U64, U64 -> Bool
selectable = |_, row| row % 4 != 0

## A few rows that events name often, and 100 others, so that a selection of
## many rows (`Many`) is still a small part of the table.
first_rows : List(Row)
first_rows = [1.U64, 2, 3, 5, 6].concat((100.U64).until(200).fold([], |keys, key| keys.append(key))).map(|key| { key, row: key })

## More keys than a selection looks up one by one.
many_keys : U64, U64 -> List(U64)
many_keys = |a, b| (100 + a * 6).until(118 + a * 6 + b).fold([a, b], |keys, key| keys.append(key))

plain : List(Row) -> Table(U64, U64)
plain = |rows| Table.from_list(rows) ?? crash "selectable-table: distinct keys refused"

placed : List(Row) -> OrderedTable(U64, U64)
placed = |rows| OrderedTable.from_list(rows) ?? crash "selectable-table: distinct keys refused"

placed_put : OrderedTable(U64, U64), Row -> OrderedTable(U64, U64)
placed_put = |table, { key, row }| if (table.contains(key)) table.replace(key, row) else table.insert_at(key, row, Last)

store = Engine.store(
	Tag.SelectableTable,
	{
		lists: {
			table: Engine.selectable_table({ rows: plain(first_rows), selectable }),
			ordered: Engine.selectable_ordered_table({ rows: placed(first_rows), selectable }),
		}.Engine.Cells.with_reset(|lists, start_again| { lists, reset: start_again }),
		window: Engine.cell({ start: 0.U64, count: 4.U64 }),
		query: Engine.cell(1.U64),
		acted: Engine.cell({ table: [], ordered: [] }),
		shown: Engine.cell(True),
	}.Engine.Cells,
)

## The lists, the window and whether they show. The type is written out,
## because a build that is not specialized makes an open value at every use.
cells : {
	lists : { lists : { table : Engine.SelectableTable(_, U64, U64), ordered : Engine.SelectableOrderedTable(_, U64, U64) }, reset : Engine.Write(_) },
	window : Engine.Cell(_, { start : U64, count : U64 }),
	query : Engine.Cell(_, U64),
	acted : Engine.Cell(_, { table : List(U64), ordered : List(U64) }),
	shown : Engine.Cell(_, Bool),
}
cells = store.cells()

## One write of an event. `Set` and `Reset` come first in an event, because
## they would discard an earlier write.
Op : [Reset, Set(List(Row)), Put(Row), Drop(U64), Back(Row), EditAll, ReplaceAll(List(Row)), Select(List(U64)), Add(List(U64)), Remove(List(U64)), Clear, Scroll(U64), Search(U64), Show, Hide]

## Up to three rows with different keys.
some_rows : U64, U64 -> List(Row)
some_rows = |a, b| [{ key: a, row: b }, { key: (a + 1 + b % 5) % key_space, row: a + b }, { key: (a + 7) % key_space, row: b + 1 }].take_first(b % 4)

## How many kinds of write `op_of` tells apart.
kinds : U8
kinds = 19

op_of : { kind : U8, a : U64, b : U64 } -> Op
op_of = |{ kind, a, b }| match kind % kinds {
	0 => Reset
	1 => Set(some_rows(a, b))
	2 | 3 => Put({ key: a, row: b })
	4 => Drop(a)
	5 => Back({ key: a, row: b })
	6 => EditAll
	7 => ReplaceAll(some_rows(a, b))
	8 | 9 => Select([a, b])
	10 | 11 => Add([a])
	12 => Remove([a, b])
	13 => Clear
	14 => Scroll(a)
	16 => Search(1 + a % 3)
	17 => Select(many_keys(a, b))
	18 => Add(many_keys(a, b))
	_ => if (b % 2 == 0) Show else Hide
}

writes_of : Op -> List(Engine.Write(_))
writes_of = |op| {
	{ table, ordered } = cells.lists.lists
	match op {
		Reset => [cells.lists.reset]
		Set(rows) => [table.rows.set(plain(rows)), ordered.rows.set(placed(rows))]
		Put({ key, row }) => [table.rows.update(|t| t.put(key, row)), ordered.rows.update(|t| placed_put(t, { key, row }))]
		Drop(key) => [table.rows.update(|t| t.remove(key)), ordered.rows.update(|t| t.remove(key))]
		Back({ key, row }) => [table.rows.update(|t| t.remove(key).put(key, row)), ordered.rows.update(|t| placed_put(t.remove(key), { key, row }))]
		EditAll => [table.rows.update(|t| t.update_all(|_, row| row + 1)), ordered.rows.update(|t| t.update_all(|_, row| row + 1))]
		ReplaceAll(rows) => [table.rows.update(|t| t.replace_all(plain(rows))), ordered.rows.update(|t| t.replace_all(placed(rows)))]
		Select(keys) => [table.selection.select(keys), ordered.selection.select(keys)]
		Add(keys) => [table.selection.add(keys), ordered.selection.add(keys)]
		Remove(keys) => [table.selection.remove(keys), ordered.selection.remove(keys)]
		Clear => [table.selection.clear(), ordered.selection.clear()]
		Scroll(start) => [cells.window.set({ start, count: 4 })]
		Search(q) => [cells.query.set(q)]
		Show => [cells.shown.set(True)]
		Hide => [cells.shown.set(False)]
	}
}

## The writes of an event in the order a decision may make them: a reset, then
## a `set`, then the rest, and only the first of those that set the same cell.
sound : List(Op) -> List(Op)
sound = |ops| {
	first = |is| ops.keep_if(is).take_first(1)
	first(|op| op == Reset)
		.concat(
			first(
				|op| match op {
					Set(_) => True
					_ => False
				},
			),
		)
		.concat(
			first(
				|op| match op {
					Scroll(_) => True
					_ => False
				},
			),
		)
		.concat(
			first(
				|op| match op {
					Search(_) => True
					_ => False
				},
			),
		)
		.concat(first(|op| op == Show or op == Hide))
		.concat(
			ops.keep_if(
				|op| match op {
					Reset | Set(_) | Scroll(_) | Search(_) | Show | Hide => False
					_ => True
				},
			),
		)
}

## Rows in the order they were placed, and the selected keys. `asked` waits
## for the end of the event, as the engine's asks do. The table's own view
## sorts by key.
Model : { rows : List(Row), selected : List(U64), start : U64, query : U64, shown : Bool }

model_start : Model
model_start = { rows: first_rows, selected: [], start: 0, query: 1, shown: True }

row_at : List(Row), U64 -> Try(U64, [Missing])
row_at = |rows, key| match rows.find_first(|held| held.key == key) {
	Ok(held) => Ok(held.row)
	Err(_) => Err(Missing)
}

can_be : List(Row), U64 -> Bool
can_be = |rows, key| match row_at(rows, key) {
	Ok(row) => selectable(key, row)
	Err(Missing) => False
}

model_put : List(Row), Row -> List(Row)
model_put = |rows, { key, row }| if (row_at(rows, key).is_ok()) rows.map(|held| if (held.key == key) { key, row } else held) else rows.append({ key, row })

model_after : Model, List(Op) -> Model
model_after = |model, ops| {
	replaced = |m, rows| { ..m, rows, selected: m.selected.keep_if(|key| can_be(m.rows, key) and row_at(rows, key).is_ok()) }
	written = ops.fold(
		model,
		|m, op| match op {
			Reset => replaced(m, first_rows)
			Set(rows) | ReplaceAll(rows) => replaced(m, rows)
			Put(row) => { ..m, rows: model_put(m.rows, row) }
			Drop(key) => { ..m, rows: m.rows.drop_if(|held| held.key == key) }
			Back(row) => { ..m, rows: m.rows.drop_if(|held| held.key == row.key).append(row) }
			EditAll => { ..m, rows: m.rows.map(|held| { ..held, row: held.row + 1 }) }
			Scroll(start) => { ..m, start }
			Search(query) => { ..m, query }
			Show => { ..m, shown: True }
			Hide => { ..m, shown: False }
			_ => m
		},
	)
	settled = { ..written, selected: written.selected.keep_if(|key| can_be(written.rows, key)) }
	fresh = |m, keys| keys.fold([], |out, key| if (can_be(m.rows, key) and !m.selected.contains(key) and !out.contains(key)) out.append(key) else out)
	ops.fold(
		settled,
		|m, op| match op {
			Select(keys) => { ..m, selected: fresh({ ..m, selected: [] }, keys) }
			Add(keys) => { ..m, selected: m.selected.concat(fresh(m, keys)) }
			Remove(keys) => { ..m, selected: m.selected.drop_if(|key| keys.contains(key)) }
			Clear => { ..m, selected: [] }
			_ => m
		},
	)
}

## The rows a search lets through: those whose key it divides.
keeps : U64, U64 -> Bool
keeps = |query, key| key % query == 0

in_window : Model, List(Row) -> List(Row)
in_window = |m, rows| if (m.shown) rows.keep_if(|{ key, .. }| keeps(m.query, key)).drop_first(m.start).take_first(4) else []

by_key : List(Row) -> List(Row)
by_key = |rows| rows.sort_with(|x, y| if (x.key < y.key) Before else if (x.key > y.key) After else Same)

Page : { counts : List(Str), acted : { table : List(U64), ordered : List(U64) }, table : List(Str), ordered : List(Str) }

model_page : Model -> Page
model_page = |m| {
	count = m.selected.len().to_str()
	texts = |rows| in_window(m, rows).map(|{ key, row }| "${key.to_str()}:${row.to_str()}:${if (m.selected.contains(key)) "selected" else ""}")
	kept = |rows| rows.map(|{ key, .. }| key).keep_if(|key| keeps(m.query, key) and m.selected.contains(key))
	shown = match kept(m.rows) {
		[key] => "only ${key.to_str()}"
		keys => keys.len().to_str()
	}
	{ counts: [count, count, shown, shown], acted: { table: kept(by_key(m.rows)), ordered: kept(m.rows) }, table: texts(by_key(m.rows)), ordered: texts(m.rows) }
}

kept_label = |name, { count, only }| Engine.element(
	"p",
	[
		Engine.test_id(name),
		Engine.attr_s(
			"data-count",
			count.map2(
				only,
				|n, one| match one {
					One(key) => if (n == 1) "only ${key.to_str()}" else "${n.to_str()} and one"
					NotOne => n.to_str()
				},
			),
		),
	],
	[],
)

listed : Iter(U64) -> List(U64)
listed = |keys| List.from_iter(keys)

numbers : List(U64) -> Str
numbers = |keys| Str.join_with(keys.map(|key| key.to_str()), ",")

page : {} -> Elem(Engine.StoreRoot(_))
page = |{}| {
	{ table, ordered } = cells.lists.lists
	label = |name, selection| Engine.element("p", [Engine.test_id(name), Engine.attr_s("data-count", selection.len_with_hidden().map(|n| n.to_str()))], [])
	query = cells.query.signal()
	keep = |divisor| |key, _| keeps(divisor, key)
	plan = |divisor| { keep: keep(divisor), sort: |key, _| key }
	in_table = table.selection.rows()
	in_ordered = ordered.selection.rows()
	Engine.element(
		"main",
		[],
		[
			Engine.element("input", [Engine.test_id("control"), Engine.on("input", Engine.handle(|payload| decoded(payload).map(writes_of).join()))], []),
			label("table-count", table.selection),
			label("ordered-count", ordered.selection),
			Engine.selected_in(table, { query, plan }, |shown| kept_label("table-kept", shown)),
			Engine.selected_in_ordered(ordered, { query, keep }, |shown| kept_label("ordered-kept", shown)),
			Engine.element("button", [Engine.test_id("act"), Engine.on("click", Engine.handle_shown(table, { query, plan }, |keys, _| [cells.acted.update(|acted| { ..acted, table: listed(keys) })]).also(Engine.handle_shown_ordered(ordered, { query, keep }, |keys, _| [cells.acted.update(|acted| { ..acted, ordered: listed(keys) })])))], []),
			Engine.element("p", [Engine.test_id("acted"), Engine.attr_s("data-keys", cells.acted.signal().map(|{ table: keys, ordered: others }| "${numbers(keys)};${numbers(others)}"))], []),
			Engine.when(
				cells.shown.signal(),
				|| Engine.element(
					"div",
					[],
					[
						Engine.element("ul", [Engine.test_id("table")], [Engine.table_view(table.rows, { query, plan, window: cells.window.signal() }, |key, row| Engine.element("li", [Engine.test_id_s(key.map(|k| k.to_str())), Engine.attr_s("data-row", row.signal().map(|n| n.to_str())), Engine.class_s(in_table.select().map(|is| if (is) "selected" else ""))], []))]),
						Engine.element("ul", [Engine.test_id("ordered")], [Engine.ordered_view_where(ordered.rows, { query, keep, window: cells.window.signal() }, |key, row| Engine.element("li", [Engine.test_id_s(key.map(|k| k.to_str())), Engine.attr_s("data-row", row.signal().map(|n| n.to_str())), Engine.class_s(in_ordered.select().map(|is| if (is) "selected" else ""))], []))]),
					],
				),
				|| Engine.text(""),
			),
		],
	)
}

## An event as it travels through the control: three numbers for each write.
Event : List({ kind : U8, a : U64, b : U64 })

coded : Event -> Str
coded = |event| Str.join_with(event.map(|{ kind, a, b }| Str.join_with([kind.to_str(), a.to_str(), b.to_str()], ",")), ";")

decoded : Str -> List(Op)
decoded = |payload| sound(
	payload.split_on(";").keep_oks(
		|part| match part.split_on(",").keep_oks(U64.from_str) {
			[kind, a, b] => Ok(op_of({ kind: kind.to_u8_wrap(), a, b }))
			_ => Err(Malformed)
		},
	),
)

named_node : Dom.Model, Str -> Try(U64, [NotFound])
named_node = |dom, name| Dom.by_attr(dom, "data-testid", name)

page_of : Dom.Model -> Page
page_of = |dom| {
	acted = match named_node(dom, "acted") {
		Ok(node) => {
			lists = Dom.attr_of(Dom.node(dom, node), "data-keys").split_on(";").map(|text| text.split_on(",").keep_oks(U64.from_str))
			{ table: lists.get(0) ?? [], ordered: lists.get(1) ?? [] }
		}
		Err(NotFound) => { table: [], ordered: [] }
	}
	count = |name| match named_node(dom, name) {
		Ok(node) => Dom.attr_of(Dom.node(dom, node), "data-count")
		Err(NotFound) => "no label"
	}
	rows = |name| match named_node(dom, name) {
		Err(NotFound) => []
		Ok(node) => Dom.node(dom, node).kids.keep_if(|kid| Dom.node(dom, kid).tag == "li").map(
			|kid| {
				row = Dom.node(dom, kid)
				"${Dom.attr_of(row, "data-testid")}:${Dom.attr_of(row, "data-row")}:${Dom.attr_of(row, "class")}"
			},
		)
	}
	{ counts: ["table-count", "ordered-count", "table-kept", "ordered-kept"].map(count), acted, table: rows("table"), ordered: rows("ordered") }
}

## The most evaluations and attribute writes an event may cost, if it only
## selects or takes out keys one by one.
most_work : Model, Model, List(Op) -> [AtMost({ evals : U64, attrs : U64 }), Unchecked]
most_work = |before, after, ops| {
	named = ops.map(
		|op| match op {
			Add(keys) | Remove(keys) => Ok(keys)
			_ => Err(More)
		},
	)
	if ops.is_empty() or named.any(|found| found.is_err()) {
		Unchecked
	} else {
		keys = named.keep_oks(|found| found).join()
		changed = |rows| in_window(before, rows).keep_if(|{ key, .. }| before.selected.contains(key) != after.selected.contains(key)).len()
		written = |rows| {
			drawn = in_window(before, rows)
			if (keys.len() >= drawn.len()) drawn.len() else drawn.keep_if(|{ key, .. }| keys.contains(key)).len()
		}
		sorted = by_key(before.rows)
		kept = if (model_page(before).acted.ordered.len() == model_page(after).acted.ordered.len()) 0 else 2
		labels = if (before.selected.len() == after.selected.len()) 0 else 2
		AtMost({ evals: written(sorted) + written(before.rows) + 6, attrs: changed(sorted) + changed(before.rows) + labels + kept })
	}
}

## What a session did.
Tally : { turns : U64, most : U64, lost : U64 }

no_tally : Tally
no_tally = { turns: 0, most: 0, lost: 0 }

## What some walks must do, by name. A run whose sessions never do one of
## these fails, so a search that tries nothing can't pass.
goals : Tally -> List({ name : Str, reached : Bool })
goals = |tally| [
	{ name: "50 turns", reached: tally.turns >= 50 },
	{ name: "three rows selected", reached: tally.most >= 3 },
	{ name: "more rows selected than are looked up", reached: tally.most > 16 },
	{ name: "ten turns that left fewer rows selected", reached: tally.lost >= 10 },
]

mark! : Tally => {}
mark! = |tally| {
	for { name, reached } in goals(tally) {
		if reached {
			Star.mark!(name)
		}
	}
}

run : List(Event) -> Tally
run = |events| {
	var $tally = no_tally
	program = Engine.program_store({ max_inflight: 8 }, || store, || page({}))
	(first, first_cmds, _) = (Core.driver(program).init)([])
	var $eng = first
	var $dom = Dom.apply(Dom.new({}), first_cmds)
	var $m = model_start
	for event in events {
		payload = coded(event)
		ops = decoded(payload)
		control = named_node($dom, "control") ?? crash "selectable-table: the control is not drawn"
		target = Dom.target($dom, control, "input", Bool.True) ?? crash "selectable-table: the control has no input handler"
		evals_before = Core.evals($eng)
		attrs_before = Core.work_counters($eng).get(3) ?? 0
		(eng, cmds) = Core.take_cmds(Core.event($eng, target.node, target.handler, payload), [])
		dom = Dom.apply($dom, cmds)
		after = model_after($m, ops)
		# The command runs on a copy: the page goes on without its turn.
		button = named_node(dom, "act") ?? crash "selectable-table: the command is not drawn"
		aimed = Dom.target(dom, button, "click", Bool.True) ?? crash "selectable-table: the command has no handler"
		(_, act_cmds) = Core.take_cmds(Core.event(eng, aimed.node, aimed.handler, ""), [])
		got = { ..page_of(dom), acted: page_of(Dom.apply(dom, act_cmds)).acted }
		expected = model_page(after)
		if got != expected {
			crash "selectable-table: after ${Str.inspect(ops)} from ${Str.inspect($m)} the page shows ${Str.inspect(got)} but the model says ${Str.inspect(expected)}"
		}
		match Core.settled(eng) {
			Ok(_) => {}
			Err({ note, .. }) => crash "selectable-table: after ${Str.inspect(ops)} from ${Str.inspect($m)} the engine is not settled: ${note}"
		}
		match most_work($m, after, ops) {
			AtMost(most) => {
				work = { evals: Core.evals(eng) - evals_before, attrs: (Core.work_counters(eng).get(3) ?? 0) - attrs_before }
				if work.evals > most.evals or work.attrs > most.attrs {
					crash "selectable-table: ${Str.inspect(ops)} from ${Str.inspect($m)} cost ${Str.inspect(work)}, with ${Str.inspect(most)} allowed"
				}
			}
			Unchecked => {}
		}
		now = after.selected.len()
		$tally = { turns: $tally.turns + 1, most: U64.max($tally.most, now), lost: $tally.lost + (if (now < $m.selected.len()) 1 else 0) }
		$eng = eng
		$dom = dom
		$m = after
	}
	$tally
}

## Events, and then `length` more that `seed` stands for (`walk`). Few bytes
## make a long session this way: a list may decode to thirty events at most.
Input : { events : List(Event), seed : U64, length : U8 }

test! : Input => Fuzz.Outcome
test! = |{ events, seed, length }| {
	Star.expect_no_leaks!(|| mark!(run(events.concat(walk(seed, length.to_u64())))))
	Fuzz.keep
}

reset = { kind: 0.U8, a: 0.U64, b: 0.U64 }

set = |a, b| { kind: 1.U8, a, b }

put = |a, b| { kind: 2.U8, a, b }

drop = |a| { kind: 4.U8, a, b: 0.U64 }

back = |a, b| { kind: 5.U8, a, b }

edit_all = { kind: 6.U8, a: 0.U64, b: 0.U64 }

replace_all = |a, b| { kind: 7.U8, a, b }

select = |a, b| { kind: 8.U8, a, b }

add = |a| { kind: 10.U8, a, b: 0.U64 }

remove = |a, b| { kind: 12.U8, a, b }

clear = { kind: 13.U8, a: 0.U64, b: 0.U64 }

scroll = |a| { kind: 14.U8, a, b: 0.U64 }

search = |a| { kind: 16.U8, a, b: 0.U64 }

select_many = |a, b| { kind: 17.U8, a, b }

add_many = |a, b| { kind: 18.U8, a, b }

show = { kind: 15.U8, a: 0.U64, b: 0.U64 }

hide = { kind: 15.U8, a: 0.U64, b: 1.U64 }

ex : Str, List(Event) -> Fuzz.Example(Input)
ex = |name, events| Fuzz.example({
	name,
	revision: "1",
	make: || { events, seed: 0, length: 0 },
})

## `count` events of one to three writes, the same for a seed in every run.
walk : U64, U64 -> List(Event)
walk = |seed, count| {
	var $state = seed % 2_147_483_648
	var $events = []
	for _ in 0.U64..<count {
		var $event = []
		for _ in 0.U64..<(1 + ($state // 65_536) % 3) {
			$state = ($state * 1_103_515_245 + 12_345) % 2_147_483_648
			$event = $event.append({ kind: (($state // 65_536) % kinds.to_u64()).to_u8_wrap(), a: ($state // 1024) % key_space, b: ($state // 4_194_304) % key_space })
		}
		$events = $events.append($event)
	}
	$events
}

fuzz_target = Fuzz.target_with!({
	name: "selectable-table",
	examples: [
		ex("the-count-comes-before-the-list", [[select(1, 2)], [add(3)], [drop(2)], [remove(1, 3)], [clear]]),
		ex("one-selection-after-another", [[select(1, 2)], [select(3, 5)], [add(1)], [add(2)], [clear], [select(3, 5)], [select(6, 1), clear], [select(1, 1), select(2, 2)]]),
		ex("select-and-insert-in-either-order", [[select(8, 9), put(8, 1), put(9, 1)], [put(10, 2), add(10)]]),
		ex("a-key-that-comes-back", [[select(1, 2)], [back(1, 5)], [drop(1)], [put(1, 1)], [drop(2), put(2, 3)]]),
		ex("a-row-that-becomes-a-heading", [[select(1, 3)], [put(3, 4)], [put(3, 3)], [edit_all], [edit_all], [edit_all]]),
		ex("a-key-that-comes-back-as-a-heading", [[select(1, 2)], [back(1, 4)], [back(1, 5)]]),
		ex("tables-that-replace-it", [[select(1, 2)], [set(1, 1)], [select(1, 1)], [replace_all(1, 3)], [reset], [replace_all(1, 2), replace_all(1, 3)], [reset, set(1, 1), back(1, 2)]]),
		ex("a-row-that-left-the-new-table", [[select(1, 3)], [set(1, 3), back(1, 3)], [reset, drop(1), put(1, 1)]]),
		ex("a-row-that-left-before-the-new-table", [[select(1, 3)], [drop(1), replace_all(1, 3)], [add(1), replace_all(1, 3)]]),
		ex("a-search", [[select(2, 3), add(6)], [search(1)], [add(5)], [search(2), drop(3)], [search(0)], [remove(6, 2)]]),
		ex("many-after-writes", [[put(1, 5)], [put(1, 6)], [select_many(1, 3)], [put(1, 7)], [add(2)], [clear], [clear], [search(1)], [select_many(2, 5)], [remove(1, 2)], [add_many(0, 1)], [drop(1)], [select(1, 2)]]),
		Fuzz.example({ name: "a-walk", revision: "3", make: || { events: [], seed: 285095412, length: 200 } }),
		ex("hidden-and-scrolled", [[select(5, 6)], [scroll(4)], [hide], [drop(5), add(2)], [show], [scroll(0)], [remove(2, 6)]]),
	],
	generator: {
		seed: Fuzz.u64_in(0, 2_147_483_647),
		length: Fuzz.u8,
		events: Fuzz.list(Fuzz.list({ kind: Fuzz.u8, a: Fuzz.u64_in(0, key_space - 1), b: Fuzz.u64_in(0, key_space - 1) }.Fuzz, 6), 30),
	}.Fuzz,
	test!,
	show: |{ events, seed, length }| Str.inspect(events.concat(walk(seed, length.to_u64())).map(|event| decoded(coded(event)))),
}).with_goals(goals(no_tally).map(|{ name, .. }| name))

## The same property, model and saved inputs used by the standalone app and suite.
FuzzSelectableTableProperty := [].{
	target = fuzz_target
}

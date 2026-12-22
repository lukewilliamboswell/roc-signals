import star.Fuzz
import star.Star
import engine.SelectionCore
import engine.TableCore exposing [Table]

## The selected rows of a table (`SelectionCore`), against a model that keeps
## the selected keys in a plain list.
##
## A session mixes turns that write the table, gestures on the rows a view
## shows, keys the app selects, searches and sorts. A turn holds up to five
## writes: rows that come, go and come back, rows that become headings, which
## can't be selected, whole rewrites, and one or more new tables, some with
## serials on both sides of 4,096, where the set's chunks meet. A gesture names
## several windows, among them empty ones and ones past the end. The table is
## the engine's own. The test does what the engine's table cell will do: it
## notes the serial of each row that leaves, and keeps each table that a turn
## replaces until the turn ends.
##
## After every step:
## - the number of selected rows is the model's, and the selected serials
##   that the table holds are those of the model's keys, so no serial of a
##   row that left is still a member;
## - a command gets the selected rows shown, in the view's order.
##
## The session frees everything it allocated.
Input : List({ kind : U8, value : U64 })

step : U8, U64 -> { kind : U8, value : U64 }
step = |kind, value| { kind, value }

Row : [Heading, Plain]

selectable : U64, Row -> Bool
selectable = |_, row| row == Plain

row_of : List(U64), U64 -> Row
row_of = |headings, key| if (headings.contains(key)) Heading else Plain

rows_of : List(U64), List(U64) -> Table(U64, Row)
rows_of = |keys, headings| Table.from_list(keys.map(|key| { key, row: row_of(headings, key) })) ?? crash "selected-rows: distinct keys refused"

Part : SelectionCore.Part(U64, Row)

## The engine's side: the table a turn writes with the rows that left it, the
## tables it replaced, and the selection.
Cell : { table : Table(U64, Row), left : Dict(U64, U64), past : List(Part), held : SelectionCore.Selected }

cell_of : Table(U64, Row) -> Cell
cell_of = |rows| {
	table = TableCore.with_id(rows, 1)
	{ table, left: Dict.empty(), past: [], held: SelectionCore.nothing(table) }
}

begin : Cell -> Cell
begin = |cell| { ..cell, table: TableCore.begin_changes(cell.table), left: Dict.empty() }

put : Cell, U64, Row -> Cell
put = |cell, key, row| { ..cell, table: cell.table.put(key, row) }

take_out : Cell, U64 -> Cell
take_out = |cell, key| {
	{ table, left, .. } = cell
	noted = match TableCore.serial_of(table, key) {
		Ok(serial) if serial < TableCore.serials_start(table) => left.insert(key, serial)
		_ => left
	}
	{ ..cell, table: table.remove(key), left: noted }
}

rewrite : Cell, (U64, Row -> Row) -> Cell
rewrite = |cell, change| { ..cell, table: cell.table.update_all(change) }

## Another table, stored as the engine stores one: a whole rewrite.
replace : Cell, Table(U64, Row) -> Cell
replace = |cell, next| {
	{ table, left, past, .. } = cell
	{ ..cell, table: TableCore.kept(next, TableCore.mark(table)), left: Dict.empty(), past: past.append(SelectionCore.part(table, left)) }
}

end : Cell -> Cell
end = |{ table, left, past, held }| {
	now = SelectionCore.part(table, left)
	moved = past.fold_with_index(held, |selected, before, at| SelectionCore.replaced(selected, before, past.get(at + 1) ?? now, selectable))
	settled = SelectionCore.settle(moved, now, selectable)
	{ table: TableCore.finish_changes(table), left: Dict.empty(), past: [], held: settled }
}

State : {
	cell : Cell,
	# The model: the keys in the table and the selected ones.
	keys : List(U64),
	chosen : List(U64),
	order : U64,
	search : U64,
	# Keys whose rows are headings.
	headings : List(U64),
}

matches : U64, U64 -> Bool
matches = |search, key| search == 0 or key % 3 == search - 1

place : U64, U64 -> U64
place = |order, key| match order {
	0 => key
	1 => 1000 - key
	_ => (key * 37) % 101
}

shown_of : State -> List(U64)
shown_of = |{ keys, order, search, .. }| keys.keep_if(|key| matches(search, key)).sort_with(
	|a, b| {
		(x, y) = (place(order, a), place(order, b))
		if (x < y) Before else if (x > y) After else if (a < b) Before else After
	},
)

agrees : List({ kind : U8, value : U64 }) -> Try({}, Str)
agrees = |steps| {
	start = first_keys
	var $s = { cell: cell_of(rows_of(start, first_headings)), keys: start, chosen: [], order: 0, search: 0, headings: first_headings }
	for { kind, value } in steps {
		$s = after($s, kind, value)
		found = holds_same($s)
		if !found.is_empty() {
			return Err("${found} after ${Str.inspect({ kind, value })}: ${Str.inspect({ keys: $s.keys, chosen: $s.chosen, shown: shown_of($s) })}")
		}
	}
	Ok({})
}

holds_same : State -> Str
holds_same = |s| {
	shown = drawn(s)
	wanted = shown_of(s).keep_if(|key| s.chosen.contains(key))
	held = TableCore.fold_entries(s.cell.table, [], |out, key, { serial, .. }| if (s.cell.held.contains(serial)) out.append(key) else out)
	if s.cell.held.len() != s.chosen.len() {
		"The number of selected rows is ${s.cell.held.len().to_str()}"
	} else if held.any(|key| !s.chosen.contains(key)) {
		"A row is selected that nobody selected"
	} else if held.len() != s.chosen.len() {
		"A selected row was lost"
	} else if SelectionCore.shown_keys(s.cell.held, shown) != wanted {
		"A command got other rows than the selected ones shown"
	} else {
		""
	}
}

drawn : State -> SelectionCore.Shown(U64)
drawn = |s| SelectionCore.shown(s.cell.table, shown_of(s), selectable)

after : State, U8, U64 -> State
after = |s, kind, value| {
	key = value % 40
	shown = shown_of(s)
	count = U64.max(shown.len(), 1)
	from = value % count
	# One window with rows, one that may be empty or overlap it, and one past
	# the end.
	some = [{ start: from, count: 1 + (value // 64) % 5 }, { start: (value // 320) % (count + 2), count: (value // 2240) % 4 }, { start: count + value % 3, count: U64.highest }]
	picked = |windows| joined([], windows.map(|{ start, count: size }| shown.drop_first(start).take_first(size)).join().keep_if(|found| !s.headings.contains(found)))
	gesture = |asked, chosen| with_held(s, SelectionCore.gesture(s.cell.held, drawn(s), asked), chosen)
	match kind {
		0 => turn(s, [Insert(key)])
		1 => turn(s, [Remove(key)])
		2 => turn(s, [Remove(key), Insert(key), write_of(value // 40)])
		# Two tables in one turn, with writes to each.
		3 => turn(s, [Remove(key), Replace(value), write_of(value // 40), Replace(value // 3), Insert(key)])
		4 => turn(s, [write_of(value), write_of(value // 7), write_of(value // 49), write_of(value // 343)])
		5 => turn(s, [Remove(key), write_of(value // 40), Insert(key), UpdateAll])
		6 => gesture(Only(some), picked(some))
		7 => gesture(Take(some), s.chosen.keep_if(|held| !picked(some).contains(held)))
		8 => gesture(Add(some), joined(s.chosen, picked(some)))
		9 => gesture(All, joined(s.chosen, picked([{ start: 0, count: shown.len() }])))
		10 => gesture(Nothing, [])
		11 => { ..s, search: value % 4 }
		12 => { ..s, order: value % 3 }
		13 => turn(s, [write_of(value // 40), High, write_of(value), Insert(key)])
		# A heading for one table only.
		14 => turn(s, [Turn(key), Replace(value // 40), Turn(key), write_of(value // 160)])
		# A row of the new table that is taken out and put back, as it was and
		# as a heading for the old table only.
		15 => turn(s, [Replace(value // 40), Remove(key), Insert(key), write_of(value // 160)])
		16 => turn(s, [Turn(key), Replace(value // 40), Turn(key), Remove(key), Insert(key)])
		_ => {
			asked = [key, (key + 7) % 40, key]
			with_held(s, SelectionCore.of_keys(asked, s.cell.table, selectable), joined([], asked.keep_if(|wanted| s.keys.contains(wanted) and !s.headings.contains(wanted))))
		}
	}
}

joined : List(U64), List(U64) -> List(U64)
joined = |a, b| b.fold(a, |out, key| if (out.contains(key)) out else out.append(key))

with_held : State, SelectionCore.Selected, List(U64) -> State
with_held = |s, held, chosen| {
	{ cell, .. } = s
	{ ..s, cell: { ..cell, held }, chosen }
}

Write : [Insert(U64), Remove(U64), Turn(U64), UpdateAll, Replace(U64), High, Reset]

## Any write, so that a turn mixes them all. The kind and the key come from
## different parts of the number, so that each kind meets each key.
write_of : U64 -> Write
write_of = |value| match value % 8 {
	0 | 1 => Insert(value // 8 % 40)
	2 | 3 => Remove(value // 8 % 40)
	4 => UpdateAll
	5 => Replace(value)
	6 => Turn(value // 8 % 40)
	_ => Reset
}

## The model of a turn: the chosen keys that are still there, and no
## headings, at its end and at each replacement, which ends the turn so far.
turn : State, List(Write) -> State
turn = |s, writes| {
	done = writes.fold(
		{ ..s, cell: begin(s.cell) },
		|held, write| match write {
			Insert(key) => { ..held, cell: put(held.cell, key, row_of(held.headings, key)), keys: joined(held.keys, [key]) }
			Remove(key) => { ..held, cell: take_out(held.cell, key), keys: held.keys.keep_if(|other| other != key) }
			# An edit makes a row a heading, or a heading a row.
			Turn(key) => if (!held.keys.contains(key)) held else {
				headings = toggled(held.headings, key)
				{ ..held, cell: put(held.cell, key, row_of(headings, key)), headings }
			}
			UpdateAll => {
				headings = toggled(held.headings, 12)
				{ ..held, cell: rewrite(held.cell, |key, _| row_of(headings, key)), headings }
			}
			Replace(value) => replaced(held, joined(held.keys.keep_if(|key| (key + value) % 4 != 0), [value % 40, 40 + value % 10]).rev())
			High => replaced_by(held, first_keys, first_keys.fold(high_rows, |rows, key| rows.insert(key, row_of(held.headings, key))))
			Reset => replaced(held, first_keys)
		},
	)
	{ ..done, cell: end(done.cell), chosen: done.chosen.keep_if(|key| done.keys.contains(key) and !done.headings.contains(key)) }
}

replaced : State, List(U64) -> State
replaced = |s, keys| replaced_by(s, keys, rows_of(keys, s.headings))

replaced_by : State, List(U64), Table(U64, Row) -> State
replaced_by = |s, keys, rows| { ..s, cell: replace(s.cell, rows), keys, chosen: s.chosen.keep_if(|key| s.keys.contains(key) and keys.contains(key) and !s.headings.contains(key)) }

## No rows, but 4,090 have come and gone, so the next ones get serials on both
## sides of the border between the set's first two chunks.
high_rows : Table(U64, Row)
high_rows = {
	spent = List.repeat({}, 4090).map_with_index(|_, at| at)
	spent.fold(rows_of(spent, []), |rows, key| rows.remove(key))
}

first_keys : List(U64)
first_keys = [2, 3, 5, 8, 9, 12, 14, 19, 21, 30]

first_headings : List(U64)
first_headings = [9, 19, 29, 39]

toggled : List(U64), U64 -> List(U64)
toggled = |headings, key| if (headings.contains(key)) headings.keep_if(|other| other != key) else headings.append(key)

test! : Input => Fuzz.Outcome
test! = |given| {
	# A mutated example can hold a value the generator never makes.
	steps = given.map(|{ kind, value }| { kind, value: value % 65_536 })
	Star.expect_no_leaks!(
		|| match agrees(steps) {
			Ok({}) => {}
			Err(why) => crash "selected-rows: ${why}"
		},
	)
	Fuzz.keep
}

fuzz_target = Fuzz.target_with!({
	name: "selected-rows",
	examples: [
		# Select, search, and add a new match: no one order has them all.
		Fuzz.example({ name: "two-searches", revision: "1", make: || [step(6, 3), step(11, 1), step(8, 0), step(11, 2), step(8, 1), step(11, 0)] }),
		Fuzz.example({ name: "all-of-a-search", revision: "1", make: || [step(11, 1), step(9, 0), step(11, 0)] }),
		# A key that leaves and comes back in a later turn, both ways.
		Fuzz.example({ name: "returning-key", revision: "1", make: || [step(9, 0), step(1, 3), step(0, 3), step(3, 7), step(0, 3)] }),
		# A key taken out and put back, then a new table in the same turn.
		Fuzz.example({ name: "back-then-replaced", revision: "1", make: || [step(9, 0), step(2, 208)] }),
		# The same, then every row rewritten.
		Fuzz.example({ name: "back-then-rewritten", revision: "1", make: || [step(9, 0), step(2, 168)] }),
		Fuzz.example({ name: "two-replacements", revision: "1", make: || [step(9, 0), step(3, 41)] }),
		# A row that the new table lacks and that comes back later in the turn.
		Fuzz.example({ name: "lost-then-inserted", revision: "1", make: || [step(9, 0), step(4, 6893)] }),
		Fuzz.example({ name: "replaced-then-back", revision: "1", make: || [step(9, 0), step(15, 3)] }),
		Fuzz.example({ name: "heading-replaced-then-back", revision: "1", make: || [step(9, 0), step(16, 3)] }),
		# Select All in a search adds to the rows that the search hides.
		Fuzz.example({ name: "all-beside-hidden", revision: "1", make: || [step(6, 0), step(11, 2), step(9, 0), step(11, 0)] }),
		Fuzz.example({ name: "row-becomes-heading", revision: "1", make: || [step(9, 0), step(4, 118)] }),
		Fuzz.example({ name: "app-selects-heading", revision: "1", make: || [step(17, 9)] }),
		# A row that was a heading when its table was replaced is not selected
		# in the next, where it is an ordinary row again.
		Fuzz.example({ name: "heading-then-replaced", revision: "1", make: || [step(9, 0), step(14, 3)] }),
		Fuzz.example({ name: "across-chunks", revision: "1", make: || [step(13, 3), step(9, 0), step(7, 2), step(2, 5), step(8, 4)] }),
		Fuzz.example({ name: "many-windows", revision: "1", make: || [step(6, 2562), step(8, 4803), step(7, 9285)] }),
	],
	generator: Fuzz.list(Fuzz.map2(Fuzz.u8_in(0, 17), Fuzz.u16, |kind, value| { kind, value: value.to_u64() }), 60),
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzSelectedRowsProperty := [].{
	target = fuzz_target
}

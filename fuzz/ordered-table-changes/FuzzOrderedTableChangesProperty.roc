import star.Fuzz
import star.Star
import engine.Core
import engine.OrderedTableCore exposing [OrderedTable]

## An ordered table's changes, held to a model of what they must say:
## bytes decode into a session of pure turns (`Store.after`) over one store
## of two ordered table cells, `rows` and `spare`, whose orders are kept in
## chunks of at most four keys, so splits and merges happen all the time.
##
## A session keeps up to four `Store` values and each turn takes one up
## again, so histories branch. A turn is either one or two writes, each a
## modifier of a cell running up to four operations (`insert_at`, `put_at`,
## `move`, `replace`, `update`, `remove`, `update_all`) on the table it was
## handed, on a copy of `rows` read from a kept value, or on a new table; or
## an undo of the base value's last writing turn of `rows` (its `inverse`,
## read before the turn and applied in it). A turn places at most eight
## keys, so its order changes never outgrow their bound (that collapse is
## checked by `OrderedTableCore`'s own tests).
##
## The model holds each cell's rows as a list in order and the list its
## last writing turn began with, and whether that turn rewrote the table.
## After every turn, for both cells of the new value:
## - the rows and their order are the model's;
## - the changes are a whole rewrite exactly when the turn left another
##   table in the cell or rewrote every row; otherwise every key they name
##   holds its state when the turn began, and every key whose row or
##   presence differs from then is named;
## - `inverse`, applied, gives back the rows and the order the turn began
##   with, exactly;
## - the table is rearmed, a count equal to the changes' start means the
##   table holds the rows its turn began with, and its order's chunks are
##   well formed (`OrderedTableCore.check`: no empty or oversize chunk, no
##   two small neighbours, every id once, every key's id its chunk's).
## The session frees everything it allocated.
Row : { key : U64, row : U64 }

Place : [First, Last, Before(U64), After(U64)]

Op : [InsertAt(U64, U64, Place), PutAt(U64, U64, Place), Move(U64, Place), Replace(U64, U64), Update(U64), Remove(U64), All]

Source : [Arg, Copy(U64), Fresh(U64)]

Write : [Rows(Source, List(Op)), Spare(List(Op))]

Step : { base : U64, push : Bool, turn : [Writes(List(Write)), UndoLast] }

key_space : U64
key_space = 6

row_space : U64
row_space = 4

held_limit : U64
held_limit = 4

chunk_limit : U64
chunk_limit = 4

bump : U64 -> U64
bump = |row| (row + 1) % row_space

fresh_rows : U64 -> List(Row)
fresh_rows = |seed| [(0, 1), (1, 2), (2, 4), (3, 8), (4, 16), (5, 32)].keep_if(|(_, bit)| (seed // bit) % 2 == 1).map(|(key, _)| { key, row: (seed + key) % row_space })

table_of : List(Row) -> OrderedTable(U64, U64)
table_of = |rows| OrderedTableCore.from_list_limit(rows, chunk_limit) ?? crash "ordered-table-changes: distinct keys refused"

# ------------------------------------------------------------- the codec

byte : List(U8), U64 -> Try(U64, [End])
byte = |bytes, at| match bytes.get(at) {
	Ok(b) => Ok(b.to_u64())
	Err(_) => Err(End)
}

place_of : U64 -> Place
place_of = |n| {
	m = n % 14
	if m == 0 {
		First
	} else if m == 1 {
		Last
	} else if m < 8 {
		Before(m - 2)
	} else {
		After(m - 8)
	}
}

ops_at : List(U8), U64 -> Try({ ops : List(Op), next : U64 }, [End])
ops_at = |bytes, at| {
	count = byte(bytes, at)? % 5
	var $next = at + 1
	var $ops = []
	var $i = 0
	while $i < count {
		kind = byte(bytes, $next)?
		arg = byte(bytes, $next + 1)?
		key = arg % key_space
		place = place_of(arg // key_space)
		row = kind // 8 % row_space
		op = match kind % 8 {
			0 => InsertAt(key, row, place)
			1 => PutAt(key, row, place)
			2 => Move(key, place)
			3 => Replace(key, row)
			4 => Update(key)
			5 => Remove(key)
			6 => All
			_ => Move(key, place)
		}
		$ops = $ops.append(op)
		$next = $next + 2
		$i = $i + 1
	}
	Ok({ ops: $ops, next: $next })
}

write_at : List(U8), U64 -> Try({ write : Write, next : U64 }, [End])
write_at = |bytes, at| {
	kind = byte(bytes, at)?
	{ ops, next } = ops_at(bytes, at + 1)?
	sub = kind // 4
	write = match kind % 4 {
		1 => Rows(Copy(sub % held_limit), ops)
		2 => Rows(Fresh(sub), ops)
		3 => Spare(ops)
		_ => Rows(Arg, ops)
	}
	Ok({ write, next })
}

steps_of : List(U8) -> List(Step)
steps_of = |bytes| {
	var $at = 0
	var $out = []
	var $more = Bool.True
	while $more {
		match byte(bytes, $at) {
			Err(End) => {
				$more = Bool.False
			}
			Ok(head) => {
				base = head % 4
				push = (head // 4) % 2 == 1
				if (head // 8) % 8 == 7 {
					$out = $out.append({ base, push, turn: UndoLast })
					$at = $at + 1
				} else {
					count = 1 + (head // 8) % 2
					var $next = $at + 1
					var $writes = []
					var $i = 0
					var $cut = Bool.False
					while $i < count and !$cut {
						match write_at(bytes, $next) {
							Ok({ write, next }) => {
								$writes = $writes.append(write)
								$next = next
							}
							Err(End) => {
								$cut = Bool.True
							}
						}
						$i = $i + 1
					}
					if $cut {
						$more = Bool.False
					} else {
						$out = $out.append({ base, push, turn: Writes($writes) })
						$at = $next
					}
				}
			}
		}
	}
	$out
}

# ------------------------------------------------------------- the model

put_in : List(Row), Row, Place -> List(Row)
put_in = |rows, entry, place| match place {
	First => [entry].concat(rows)
	Last => rows.append(entry)
	Before(anchor) => {
		at = rows.find_first_index(|r| r.key == anchor) ?? crash "ordered-table-changes: anchor"
		rows.take_first(at).append(entry).concat(rows.drop_first(at))
	}
	After(anchor) => {
		at = rows.find_first_index(|r| r.key == anchor) ?? crash "ordered-table-changes: anchor"
		rows.take_first(at + 1).append(entry).concat(rows.drop_first(at + 1))
	}
}

anchor_held : List(Row), Place -> Bool
anchor_held = |rows, place| match place {
	Before(anchor) | After(anchor) => rows.any(|r| r.key == anchor)
	_ => Bool.True
}

anchored_at : Place, U64 -> Bool
anchored_at = |place, key| match place {
	Before(anchor) | After(anchor) => anchor == key
	_ => Bool.False
}

## The model of one operation: the list it leaves, and whether it rewrote
## every row.
model_op : List(Row), Op -> { rows : List(Row), all : Bool }
model_op = |rows, op| {
	held = |key| rows.any(|r| r.key == key)
	same = { rows, all: Bool.False }
	set_row = |key, f| { rows: rows.map(|r| if (r.key == key) { key, row: f(r.row) } else r), all: Bool.False }
	match op {
		InsertAt(key, row, place) => if (held(key) or !anchor_held(rows, place)) same else { rows: put_in(rows, { key, row }, place), all: Bool.False }
		PutAt(key, row, place) =>
			if held(key) {
				set_row(key, |_| row)
			} else if !anchor_held(rows, place) {
				same
			} else {
				{ rows: put_in(rows, { key, row }, place), all: Bool.False }
			}
		Move(key, place) =>
			if !held(key) or !anchor_held(rows, place) or anchored_at(place, key) {
				same
			} else {
				entry = rows.find_first(|r| r.key == key) ?? crash "ordered-table-changes: held"
				{ rows: put_in(rows.drop_if(|r| r.key == key), entry, place), all: Bool.False }
			}
		Replace(key, row) => if (held(key)) set_row(key, |_| row) else same
		Update(key) => if (held(key)) set_row(key, bump) else same
		Remove(key) => if (held(key)) { rows: rows.drop_if(|r| r.key == key), all: Bool.False } else same
		All => { rows: rows.map(|r| { key: r.key, row: bump(r.row) }), all: Bool.True }
	}
}

apply_op : OrderedTable(U64, U64), Op -> OrderedTable(U64, U64)
apply_op = |table, op| match op {
	InsertAt(key, row, place) => table.insert_at(key, row, place)
	PutAt(key, row, place) => table.put_at(key, row, place)
	Move(key, place) => table.move(key, place)
	Replace(key, row) => table.replace(key, row)
	Update(key) => table.update(key, bump)
	Remove(key) => table.remove(key)
	All => table.update_all(|_, row| bump(row))
}

## One cell as the model holds it: its rows, the rows its last writing turn
## began with, and whether that turn rewrote it.
Cell : { rows : List(Row), began : List(Row), rewrote : Bool }

## A kept value: the store and the model of both cells.
Held(st, h) : { store : Core.Store(st, h), rows : Cell, spare : Cell }

state_of : List(Row), U64 -> [Absent, Was(U64)]
state_of = |rows, key| match rows.find_first(|r| r.key == key) {
	Ok(r) => Was(r.row)
	Err(_) => Absent
}

check_cell : Str, OrderedTable(U64, U64), Cell -> Try({}, Str)
check_cell = |name, table, model| {
	listed = table.to_list()
	keys = [0, 1, 2, 3, 4, 5]
	differs = keys.keep_if(|key| state_of(model.rows, key) != state_of(model.began, key))
	undone = match table.inverse() {
		Ok(writes) => Ok(table.apply(writes).to_list())
		Err(Rewritten) => Err(Rewritten)
	}
	if listed != model.rows {
		Err("${name}: rows ${Str.inspect(listed)}, not ${Str.inspect(model.rows)}")
	} else if !OrderedTableCore.check(table).is_empty() {
		Err("${name}: ${OrderedTableCore.check(table)}")
	} else if !OrderedTableCore.is_ready(table) {
		Err("${name}: not rearmed")
	} else if OrderedTableCore.version(table) == OrderedTableCore.changes_start(table) and listed != model.began {
		Err("${name}: a count equal to the changes' start, with rows other than the turn began with")
	} else {
		match table.changes() {
			Rewritten => if (model.rewrote) Ok({}) else Err("${name}: a keyed turn recorded as a whole rewrite")
			Keyed(record) =>
				if model.rewrote {
					Err("${name}: a whole rewrite recorded as keyed")
				} else if record.to_list().any(|(key, before)| before != state_of(model.began, key)) {
					Err("${name}: a recorded state is not the key's state when the turn began: ${Str.inspect(record.to_list())} against ${Str.inspect(model.began)}")
				} else if differs.any(|key| !record.contains(key)) {
					Err("${name}: a key whose row changed is not recorded")
				} else if undone != Ok(model.began) {
					Err("${name}: the inverse gave ${Str.inspect(undone)}, not ${Str.inspect(model.began)}")
				} else {
					Ok({})
				}
		}
	}
}

run : List(Step) -> {}
run = |steps| {
	description = { rows: Core.ordered_table_of(table_of([{ key: 0, row: 0 }, { key: 1, row: 1 }, { key: 2, row: 2 }]), |t| t, |t| t), spare: Core.ordered_table_of(table_of([{ key: 1, row: 0 }]), |t| t, |t| t) }.Core.Cells
	store = Core.store_of({}, description)
	cells = store.cells()
	start_cell = |table| { rows: table.to_list(), began: table.to_list(), rewrote: Bool.False }
	first = { store, rows: start_cell(store.read(cells.rows)), spare: start_cell(store.read(cells.spare)) }
	var $held = [first]
	for step in steps {
		base = $held.get(step.base % $held.len()) ?? crash "ordered-table-changes: held"
		next = match step.turn {
			UndoLast =>
				match base.store.read(cells.rows).inverse() {
					Ok(writes) => {
						after = base.store.after([cells.rows.update(|t| t.apply(writes))])
						{ store: after, rows: { rows: base.rows.began, began: base.rows.rows, rewrote: Bool.False }, spare: base.spare }
					}
					Err(Rewritten) => base
				}
			Writes(writes) => {
				var $rows = { rows: base.rows.rows, began: base.rows.rows, rewrote: Bool.False }
				var $spare = { rows: base.spare.rows, began: base.spare.rows, rewrote: Bool.False }
				var $wrote_rows = Bool.False
				var $wrote_spare = Bool.False
				var $list = []
				for write in writes {
					match write {
						Rows(source, ops) => {
							$wrote_rows = Bool.True
							(start_rows, forced) = match source {
								Arg => ($rows.rows, Bool.False)
								Copy(i) => (($held.get(i % $held.len()) ?? base).rows.rows, Bool.True)
								Fresh(seed) => (fresh_rows(seed), Bool.True)
							}
							modelled = ops.fold(
								{ rows: start_rows, all: forced },
								|acc, op| {
									m = model_op(acc.rows, op)
									{ rows: m.rows, all: acc.all or m.all }
								},
							)
							$rows = { rows: modelled.rows, began: $rows.began, rewrote: $rows.rewrote or modelled.all }
							copy = match source {
								Copy(i) => Ok(($held.get(i % $held.len()) ?? base).store.read(cells.rows))
								Fresh(seed) => Ok(table_of(fresh_rows(seed)))
								Arg => Err(Arg)
							}
							$list = $list.append(cells.rows.update(|t| ops.fold(copy ?? t, apply_op)))
						}
						Spare(ops) => {
							$wrote_spare = Bool.True
							modelled = ops.fold(
								{ rows: $spare.rows, all: Bool.False },
								|acc, op| {
									m = model_op(acc.rows, op)
									{ rows: m.rows, all: acc.all or m.all }
								},
							)
							$spare = { rows: modelled.rows, began: $spare.began, rewrote: $spare.rewrote or modelled.all }
							$list = $list.append(cells.spare.update(|t| ops.fold(t, apply_op)))
						}
					}
				}
				{
					store: base.store.after($list),
					rows: if ($wrote_rows) $rows else base.rows,
					spare: if ($wrote_spare) $spare else base.spare,
				}
			}
		}
		match check_cell("rows", next.store.read(cells.rows), next.rows) {
			Ok({}) => {}
			Err(problem) => crash "ordered-table-changes: ${problem}"
		}
		match check_cell("spare", next.store.read(cells.spare), next.spare) {
			Ok({}) => {}
			Err(problem) => crash "ordered-table-changes: ${problem}"
		}
		$held = if (step.push and $held.len() < held_limit) $held.append(next) else $held.set(step.base % $held.len(), next) ?? crash "ordered-table-changes: held index"
	}
	{}
}

Input : { events : List(U8) }

test! : Input => Fuzz.Outcome
test! = |{ events }| {
	Star.expect_no_leaks!(|| run(steps_of(events)))
	Fuzz.keep
}

## A long session from a fixed seed: many moves, inserts and removals over
## the two cells, splitting and merging chunks.
series : List(U8)
series = (0.U64).until(600).fold([], |acc, i| acc.append(((i * 7919 + i * i * 31 + 17) % 251).to_u8_wrap()))

fuzz_target = Fuzz.target_with!({
	name: "ordered-table-changes",
	examples: [
		Fuzz.example({ name: "series", revision: "1", make: || { events: series } }),
		Fuzz.example({ name: "move-then-undo", revision: "1", make: || { events: [0, 0, 4, 2, 0, 2, 13, 0, 32, 5, 1, 56] } }),
	],
	generator: Fuzz.map(Fuzz.list(Fuzz.u8, 400), |bytes| { events: bytes }),
	test!,
	show: |{ events }| Str.inspect(steps_of(events)),
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzOrderedTableChangesProperty := [].{
	target = fuzz_target
}

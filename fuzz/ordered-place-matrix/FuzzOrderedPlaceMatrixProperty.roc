import star.Fuzz
import engine.Engine
import engine.OrderedTableCore

## Every single write of an ordered table, from every table of up to four
## rows, against a plain list. A case is a table holding keys 0 up to its
## length in order (key k holds k; chunks of at most four keys, so a table
## of four keys spans two chunks), one write (`insert_at` or `put_at` of
## 100, `move`, `replace` with 100, `update` adding 1, `remove`), a key
## from 0 to 4 and, for a write that places, a place: `First`, `Last`, or
## before or after each key from 0 to 4.
##
## After the write the order and the rows must be the list's, and so must
## every key's `neighbours` and `index_of`, every position's `at`, and the
## order of every pair (`compare_order`). A write the list leaves as it was
## (an `insert_at` of a held key; a `move`, `replace`, `update` or `remove`
## of a missing key; a missing anchor; a key anchored at itself; a move to
## where the key is) must leave the count of writes and the changes as they
## were. Applying the inverse must give back the table the turn began with,
## rows and order, and the order's chunks must stay well formed.
##
## Each case runs in a recording turn of `OrderedTableCore`, and the cases
## that write run again through the public `Engine.OrderedTable`. The one
## example runs all 975 cases; a generated input runs one.
Op : [InsertAt, PutAt, Move, Replace, Update, Remove]

Place : [First, Last, Before(U64), After(U64)]

Case : { length : U64, op : Op, key : U64, place : Place }

Row : { key : U64, row : U64 }

places : List(Place)
places = [First, Last].concat([0, 1, 2, 3, 4].map(|k| Before(k))).concat([0, 1, 2, 3, 4].map(|k| After(k)))

cases : List(Case)
cases = [0, 1, 2, 3, 4].map(
	|length|
		[InsertAt, PutAt, Move, Replace, Update, Remove].map(
			|op| {
				placed = match op {
					InsertAt | PutAt | Move => places
					_ => [Last]
				}
				[0, 1, 2, 3, 4].map(|key| placed.map(|place| { length, op, key, place })).join()
			},
		).join(),
).join()

start_rows : U64 -> List(Row)
start_rows = |length| (0.U64).until(length).fold([], |acc, k| acc.append({ key: k, row: k }))

## The list oracle of a placement; the anchor must be in `rows`.
put_in : List(Row), Row, Place -> List(Row)
put_in = |rows, entry, place| match place {
	First => [entry].concat(rows)
	Last => rows.append(entry)
	Before(anchor) => {
		at = rows.find_first_index(|r| r.key == anchor) ?? crash "ordered-place-matrix: anchor"
		rows.take_first(at).append(entry).concat(rows.drop_first(at))
	}
	After(anchor) => {
		at = rows.find_first_index(|r| r.key == anchor) ?? crash "ordered-place-matrix: anchor"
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

## What the list holds after the write, and whether the table counts it
## as a write.
reference : Case -> { rows : List(Row), wrote : Bool }
reference = |{ length, op, key, place }| {
	rows = start_rows(length)
	held = rows.any(|r| r.key == key)
	unchanged = { rows, wrote: Bool.False }
	match op {
		InsertAt => if (held or !anchor_held(rows, place)) unchanged else { rows: put_in(rows, { key, row: 100 }, place), wrote: Bool.True }
		PutAt =>
			if held {
				{ rows: rows.map(|r| if (r.key == key) { key, row: 100 } else r), wrote: Bool.True }
			} else if !anchor_held(rows, place) {
				unchanged
			} else {
				{ rows: put_in(rows, { key, row: 100 }, place), wrote: Bool.True }
			}
		Move =>
			if !held or !anchor_held(rows, place) or anchored_at(place, key) {
				unchanged
			} else {
				moved = put_in(rows.drop_if(|r| r.key == key), { key, row: key }, place)
				if (moved == rows) unchanged else { rows: moved, wrote: Bool.True }
			}
		Replace => if (held) { rows: rows.map(|r| if (r.key == key) { key, row: 100 } else r), wrote: Bool.True } else unchanged
		Update => if (held) { rows: rows.map(|r| if (r.key == key) { key, row: r.row + 1 } else r), wrote: Bool.True } else unchanged
		Remove => if (held) { rows: rows.drop_if(|r| r.key == key), wrote: Bool.True } else unchanged
	}
}

write_core : OrderedTableCore.OrderedTable(U64, U64), Case -> OrderedTableCore.OrderedTable(U64, U64)
write_core = |table, { op, key, place, .. }| match op {
	InsertAt => table.insert_at(key, 100, place)
	PutAt => table.put_at(key, 100, place)
	Move => table.move(key, place)
	Replace => table.replace(key, 100)
	Update => table.update(key, |row| row + 1)
	Remove => table.remove(key)
}

write_engine : Engine.OrderedTable(U64, U64), Case -> Engine.OrderedTable(U64, U64)
write_engine = |table, { op, key, place, .. }| match op {
	InsertAt => table.insert_at(key, 100, place)
	PutAt => table.put_at(key, 100, place)
	Move => table.move(key, place)
	Replace => table.replace(key, 100)
	Update => table.update(key, |row| row + 1)
	Remove => table.remove(key)
}

## The list's answer for every key's neighbours and position, every
## position's row and every pair's order.
reads_of : List(Row) -> Str
reads_of = |rows| {
	keys = rows.map(|r| r.key)
	around = [0, 1, 2, 3, 4, 100].map(
		|k| match keys.find_first_index(|x| x == k) {
			Ok(at) => {
				before = if (at == 0) Err(First) else Ok(keys.get(at - 1) ?? 0)
				after = match keys.get(at + 1) {
					Ok(next) => Ok(next)
					Err(_) => Err(Last)
				}
				"${k.to_str()}:${Str.inspect(Ok({ before, after }))}@${at.to_str()}"
			}
			Err(_) => "${k.to_str()}:${Str.inspect(Err(Missing))}"
		},
	)
	at = [0, 1, 2, 3, 4, 5].map(|i| Str.inspect(rows.get(i).map_err(|_| OutOfBounds)))
	Str.join_with(around.concat(at), " ")
}

reads_of_table : OrderedTableCore.OrderedTable(U64, U64) -> Str
reads_of_table = |table| {
	around = [0, 1, 2, 3, 4, 100].map(
		|k| match (table.neighbours(k), table.index_of(k)) {
			(Ok(found), Ok(at)) => "${k.to_str()}:${Str.inspect(Ok(found))}@${at.to_str()}"
			(Err(Missing), Err(Missing)) => "${k.to_str()}:${Str.inspect(Err(Missing))}"
			_ => "${k.to_str()}: neighbours and index_of disagree"
		},
	)
	at = [0, 1, 2, 3, 4, 5].map(|i| Str.inspect(table.at(i)))
	Str.join_with(around.concat(at), " ")
}

## Every pair of held keys compares as their positions do.
orders_agree : OrderedTableCore.OrderedTable(U64, U64), List(Row) -> Bool
orders_agree = |table, rows| {
	keys = rows.map(|r| r.key)
	keys.all(
		|a| keys.all(
			|b| {
				pa = keys.find_first_index(|x| x == a) ?? 0
				pb = keys.find_first_index(|x| x == b) ?? 0
				want = if (pa < pb) Before else if (pa > pb) After else Same
				OrderedTableCore.compare_order(table, a, b) == want
			},
		),
	)
}

fail : Case, Str -> Fuzz.Outcome
fail = |case, what| crash "ordered-place-matrix: ${Str.inspect(case)}: ${what}"

check_core : Case -> Fuzz.Outcome
check_core = |case| {
	rows = start_rows(case.length)
	built = OrderedTableCore.from_list_limit(rows, 4) ?? crash "ordered-place-matrix: distinct keys refused"
	start = OrderedTableCore.begin_changes(OrderedTableCore.with_id(built, 3))
	before = OrderedTableCore.version(start)
	after = write_core(start, case)
	want = reference(case)
	undone = match after.inverse() {
		Ok(writes) => after.apply(writes).to_list()
		Err(Rewritten) => []
	}
	if after.to_list() != want.rows {
		fail(case, "rows ${Str.inspect(after.to_list())}, not ${Str.inspect(want.rows)}")
	} else if reads_of_table(after) != reads_of(want.rows) {
		fail(case, "reads ${reads_of_table(after)}, not ${reads_of(want.rows)}")
	} else if !orders_agree(after, want.rows) {
		fail(case, "compare_order disagrees with the list")
	} else if OrderedTableCore.version(after) != before + (if (want.wrote) 1 else 0) {
		fail(case, "count of writes ${OrderedTableCore.version(after).to_str()} from ${before.to_str()}")
	} else if !want.wrote and (after.changes() != start.changes() or OrderedTableCore.relocated(after) != []) {
		fail(case, "a write that changed nothing recorded something")
	} else if undone != rows {
		fail(case, "the inverse gave back ${Str.inspect(undone)}, not ${Str.inspect(rows)}")
	} else if !OrderedTableCore.check(after).is_empty() {
		fail(case, OrderedTableCore.check(after))
	} else {
		Fuzz.keep
	}
}

## The case from the public operations alone.
check_engine : Case -> Fuzz.Outcome
check_engine = |case| {
	rows = start_rows(case.length)
	start = Engine.OrderedTable.from_list(rows) ?? crash "ordered-place-matrix: distinct keys refused"
	after = write_engine(start, case)
	if after.to_list() != reference(case).rows {
		fail(case, "Engine.OrderedTable rows ${Str.inspect(after.to_list())}")
	} else {
		Fuzz.keep
	}
}

check_case : Case -> Fuzz.Outcome
check_case = |case| {
	_ = check_core(case)
	check_engine(case)
}

## `All` runs every case; `One(i)` runs case i of `cases`.
Input : [All, One(U64)]

test : Input -> Fuzz.Outcome
test = |input| match input {
	All => cases.fold(Fuzz.keep, |_, case| check_case(case))
	One(at) => check_case(cases.get(at % cases.len()) ?? crash "ordered-place-matrix: case")
}

## The matrix holds every combination once: five lengths, three placing
## writes at five keys and twelve places, three others at five keys.
expect cases.len() == 975

fuzz_target = Fuzz.target_with({
	name: "ordered-place-matrix",
	examples: [Fuzz.example({ name: "every-case", revision: "1", make: || All })],
	generator: Fuzz.map(Fuzz.u64, |n| One(n)),
	test,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzOrderedPlaceMatrixProperty := [].{
	target = fuzz_target
}

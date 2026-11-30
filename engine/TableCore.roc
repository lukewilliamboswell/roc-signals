## The keyed table representation and recording phase used by the engine.
## Apps reach rows through Engine.Table; bookkeeping remains in this namespace.
TableCore := [].{

	## Unordered rows and one earlier row per distinct key of the last writing
	## turn. The private phase rearms clearing without changing an observation.
	Table(k, v) :: {
		rows : Dict(k, v),
		record : Dict(k, [Absent, Was(v)]),
		whole : [Keyed, Rewritten],
		version : U64,
		start : U64,
		id : U64,
		phase : [Ready, Writing],
	}.{

		## Build an unassigned, ready table with no recorded writes from keyed
		## rows, or `Err(DuplicateKey(key))` naming the first key two rows share,
		## before a cell can admit ambiguous identity. Inserting each row is the
		## check: a dictionary that does not grow already held the key.
		from_list : List({ key : k, row : v }) -> Try(Table(k, v), [DuplicateKey(k)])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		from_list = |entries| {
			var $rows = Dict.with_capacity(entries.len())
			for { key, row } in entries {
				before = $rows.len()
				$rows = $rows.insert(key, row)
				if $rows.len() == before {
					return Err(DuplicateKey(key))
				}
			}
			Ok({ rows: $rows, record: Dict.empty(), whole: Keyed, version: 0, start: 0, id: 0, phase: Ready })
		}

		## An unassigned, ready table with no rows and no recorded writes.
		empty : {} -> Table(k, v)
		empty = |_| { rows: Dict.empty(), record: Dict.empty(), whole: Keyed, version: 0, start: 0, id: 0, phase: Ready }

		## Read the dictionary count without walking rows or the change record.
		len : Table(k, v) -> U64
		len = |table| table.rows.len()

		## Look up by the key's own hash and equality. Returning a row may share
		## its storage with the table; callers must consume such readings before writes.
		get : Table(k, v), k -> Try(v, [Missing])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		get = |table, key| match table.rows.get(key) {
			Ok(row) => Ok(row)
			Err(_) => Err(Missing)
		}

		## Test membership through the dictionary without retaining a row
		## alias across a later write.
		contains : Table(k, v), k -> Bool
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		contains = |table, key| table.rows.contains(key)

		## Record an absent key and add its row. A key the table holds leaves
		## the table as it was and records nothing, as `update` of a missing key
		## does.
		insert : Table(k, v), k, v -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		insert = |table, key, row| keyed_write(
			table,
			key,
			|held| match held {
				Ok(_) => Keep
				Err(_) => Write(Absent, Ok(row))
			},
		)

		## Capture the current row or absence for the shared write path, which
		## keeps the first earlier row even when this key is written again.
		put : Table(k, v), k, v -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		put = |table, key, row| keyed_write(
			table,
			key,
			|held| match held {
				Ok(old) => Write(Was(old), Ok(row))
				Err(_) => Write(Absent, Ok(row))
			},
		)

		## Record and replace an existing row. A missing key is inert because
		## an earlier operation in the same event may have removed it.
		replace : Table(k, v), k, v -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		replace = |table, key, row| keyed_write(
			table,
			key,
			|held| match held {
				Ok(old) => Write(Was(old), Ok(row))
				Err(_) => Keep
			},
		)

		## Apply the modifier to the current row while preserving the first
		## earlier row for this turn. A missing key invokes no modifier.
		update : Table(k, v), k, (v -> v) -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		update = |table, key, change| keyed_write(
			table,
			key,
			|held| match held {
				Ok(old) => Write(Was(old), Ok(change(old)))
				Err(_) => Keep
			},
		)

		## Record an existing row before deletion, retaining it in the change
		## record until the next recording phase or holder disposal.
		remove : Table(k, v), k -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		remove = |table, key| keyed_write(
			table,
			key,
			|held| match held {
				Ok(old) => Write(Was(old), Err(Missing))
				Err(_) => Keep
			},
		)

		## Map every row and replace keyed history with Rewritten. Preserve
		## cell identity and phase while advancing the version; work is linear
		## in rows, plus releasing the preceding change record.
		update_all : Table(k, v), (k, v -> v) -> Table(k, v)
		update_all = |table, change| {
			{ rows, record, version: now, start, id, phase, .. } = table
			{ rows: rows.map(change), record: if (record.is_empty()) record else Dict.empty(), whole: Rewritten, version: now + 1, start, id, phase }
		}

		## Walk the dictionary once in unspecified order, threading the
		## accumulator without constructing an intermediate row list.
		fold : Table(k, v), state, (state, k, v -> state) -> state
		fold = |table, init, step| table.rows.fold(init, step)

		## Allocate one list entry per dictionary row. Its unspecified order
		## is unsuitable as table-view identity or ordering.
		to_list : Table(k, v) -> List({ key : k, row : v })
		to_list = |table| table.rows.fold(List.with_capacity(table.rows.len()), |held, key, row| held.append({ key, row }))

		## Expose the retained first-earlier-row record without copying it.
		## Readers can share its rows, so dropping the table's record releases
		## only that holder; the next writing phase determines its replacement.
		changes : Table(k, v) -> [Keyed(Dict(k, [Absent, Was(v)])), Rewritten]
		changes = |table| match table.whole {
			Keyed => Keyed(table.record)
			Rewritten => Rewritten
		}

		## Translate the retained record into one inverse operation per key.
		## The traversal and output are linear in recorded keys; whole rewrites
		## have no per-key inverse. Returned rows become independent holders.
		inverse : Table(k, v) -> Try(List([Put(k, v), Remove(k)]), [Rewritten])
		inverse = |table| match table.whole {
			Rewritten => Err(Rewritten)
			Keyed =>
				Ok(
					table.record.fold(
						List.with_capacity(table.record.len()),
						|acc, key, before| match before {
							Was(row) => acc.append(Put(key, row))
							Absent => acc.append(Remove(key))
						},
					),
				)
		}

		## Replay writes in list order through the same keyed write path.
		## Repeated keys retain their first earlier row, preserving one inverse
		## for the complete sequence.
		apply : Table(k, v), List([Put(k, v), Remove(k)]) -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		apply = |table, writes| writes.fold(
			table,
			|acc, op| match op {
				Put(key, row) => acc.put(key, row)
				Remove(key) => acc.remove(key)
			},
		)

	}

	## For the engine: how many writes the table has taken.
	version : Table(k, v) -> U64
	version = |table| table.version

	## For the engine: the version at the last clear. A view that has seen
	## exactly this version can bring itself up to date from `changes`.
	changes_start : Table(k, v) -> U64
	changes_start = |table| table.start

	## For the engine: forget recorded writes at mount, initialization or
	## the next writing turn's first modifier. Empty changes are kept as
	## they are; a
	## non-empty one is replaced by a new empty one, since `Dict.clear`
	## walks the whole capacity, which one large turn would leave at the
	## size of the table.
	clear_changes : Table(k, v) -> Table(k, v)
	clear_changes = |table| {
		{ rows, record, version: now, id, .. } = table
		{ rows, record: if (record.is_empty()) record else Dict.empty(), whole: Keyed, version: now, start: now, id, phase: Ready }
	}

	## Start recording a turn once, before its first modifier. Retained
	## changes from the previous writing turn stop holding their rows here.
	begin_changes : Table(k, v) -> Table(k, v)
	begin_changes = |table| match table.phase {
		Writing => table
		Ready => { ..TableCore.clear_changes(table), phase: Writing }
	}

	## Rearm the next write without changing what changes/inverse observe.
	finish_changes : Table(k, v) -> Table(k, v)
	finish_changes = |table| { ..table, phase: Ready }

	## The settled invariant checks that the root closed the writing turn.
	is_ready : Table(k, v) -> Bool
	is_ready = |table| table.phase == Ready

	## For the engine: the table as cell `id` of its store holds it.
	with_id : Table(k, v), U64 -> Table(k, v)
	with_id = |table, id| {
		{ rows, record, whole, version: now, start, phase, .. } = table
		{ rows, record, whole, version: now, start, id, phase }
	}

	## For the engine: what a table cell notes of the table its modifier
	## received, already in its recording phase (`begin_changes`), to judge
	## what the write leaves (`kept`). Within a turn the count can go down:
	## a write that leaves another table stores the count after the mark,
	## not the other table's own.
	mark : Table(k, v) -> { id : U64, start : U64, version : U64 }
	mark = |table| { id: table.id, start: table.start, version: table.version }

	## For the engine: what a table cell stores after a write of it. Only the
	## table the modifier received, changed by the operations above, keeps
	## its changes: it has the cell's `id` and `start` and is still in the
	## recording phase the modifier put it in, since the operations keep the
	## phase. Any other table (a new one from `from_list`, another cell's, a
	## copy kept from an earlier turn) has no changes describing how it
	## differs from what the views last saw, so it is stored as a whole
	## rewrite and every view rebuilds. No write can leave a view stale.
	##
	## The phase is what tells a kept copy apart. Two histories of one pure
	## `Store` value share the cell's `id` and can reach one count with
	## different rows, so a copy from one can carry the `start` the other's
	## turn begins at. Every copy an app can keep past a turn was rearmed
	## (`finish_changes`) when that turn ended, so it is `Ready`; a `Writing`
	## table exists only within one turn of one history, where it descends
	## from the turn's first rows. A copy kept across a turn that wrote
	## nothing is a whole rewrite too, which costs its views a rebuild.
	##
	## What keeps `View.follow` sound: a table whose count equals its
	## changes' start holds the rows its writing turn began with, since every
	## write adds one to the count and a whole rewrite stores the count after
	## the mark.
	kept : Table(k, v), { id : U64, start : U64, version : U64 } -> Table(k, v)
	kept = |table, before| TableCore.judge(table, before).table

	## For the engine: `kept`, and whether it kept the changes (`Own`) or
	## stored the table as a whole rewrite (`Rewritten`). An ordered table
	## keeps its order's changes beside the rows' and drops them with these.
	judge : Table(k, v), { id : U64, start : U64, version : U64 } -> { table : Table(k, v), how : [Own, Rewritten] }
	judge = |table, before|
		if table.id == before.id and table.start == before.start and table.phase == Writing {
			{ table: { ..table, phase: Writing }, how: Own }
		} else {
			{ rows, .. } = table
			{ table: { rows, record: Dict.empty(), whole: Rewritten, version: before.version + 1, start: before.start, id: before.id, phase: Writing }, how: Rewritten }
		}

	## For the engine: record `key`'s row as written without changing it, as
	## a write of the row would (its first earlier row, one more version).
	## An ordered table notes a key it moves: the move changes no row, and
	## the key is one the turn wrote. A key the table does not hold leaves it
	## as it was.
	note : Table(k, v), k -> Table(k, v)
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	note = |table, key| match table {
		{ rows, record, whole, version: now, start, id, phase } => match rows.get(key) {
			Err(_) => { rows, record, whole, version: now, start, id, phase }
			Ok(row) => {
				next_record = match whole {
					Rewritten => record
					Keyed => if (record.contains(key)) record else record.insert(key, Was(row))
				}
				{ rows, record: next_record, whole, version: now + 1, start, id, phase }
			}
		}
	}

	## For the engine: `remove`, also answering the row it removed, which an
	## ordered table keeps to undo the removal in place.
	pop : Table(k, v), k -> { table : Table(k, v), row : Try(v, [Missing]) }
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	pop = |table, key| match table {
		{ rows, record, whole, version: now, start, id, phase } => match rows.get(key) {
			Err(_) => { table: { rows, record, whole, version: now, start, id, phase }, row: Err(Missing) }
			Ok(row) => {
				next_record = match whole {
					Rewritten => record
					Keyed => if (record.contains(key)) record else record.insert(key, Was(row))
				}
				{ table: { rows: drop_key(rows, key), record: next_record, whole, version: now + 1, start, id, phase }, row: Ok(row) }
			}
		}
	}

	## For the engine: the same table with its changes taken as a whole
	## rewrite, as `update_all` leaves them, at the same version. An ordered
	## table collapses a turn whose order changes outgrow their bound.
	forget : Table(k, v) -> Table(k, v)
	forget = |table| match table {
		{ rows, record, version: now, start, id, phase, .. } => { rows, record: if (record.is_empty()) record else Dict.empty(), whole: Rewritten, version: now, start, id, phase }
	}
}

## Look `key` up and let `decide` choose the write: `Keep` leaves the table
## as it was, `Write(before, after)` remembers `before` as the key's state
## when the turn began (its first write wins) and applies `after`:
## `Ok(row)` stores the row, `Err(Missing)` removes it.
##
## The table is taken apart by `match` before anything reads it, and the
## lookup and the write use its parts. Under Boxy (`--specialize=no`), a
## generic function outside the root module that read a field of the table
## (`table.rows.get(key)`) and then passed the table on to be written lost
## its unique hold on the rows, so each keyed write from an app copied every
## row and a fold of writes was quadratic (roc-lang/roc#13624).
## A destructuring statement left the dictionaries shared until the function
## returned, so the parts come from `match` (destructure-sharing). The
## changes take the key with `contains` and `insert`, not `Dict.update`,
## which copied the changes it shared when they grew (dict-update-sharing).
## A removal goes through `Dict.update` in a function of its own
## (`drop_key`): `Dict.remove` copies the rows on every removal under Boxy
## (roc-lang/roc#13087), and the same `Dict.update` written inline here
## copied them under `--opt=speed`. A removal never grows the rows. All are
## compiler behaviour (see design.md's compiler limitations); the meaning
## is the same.
keyed_write : Table(k, v), k, (Try(v, [KeyNotFound]) -> [Keep, Write([Absent, Was(v)], Try(v, [Missing]))]) -> Table(k, v)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
keyed_write = |table, key, decide| match table {
	{ rows, record, whole, version: now, start, id, phase } => match decide(rows.get(key)) {
		Keep => { rows, record, whole, version: now, start, id, phase }
		Write(before, after) => {
			next_record = match whole {
				Rewritten => record
				Keyed => if (record.contains(key)) record else record.insert(key, before)
			}
			next_rows = match after {
				Ok(row) => rows.insert(key, row)
				Err(Missing) => drop_key(rows, key)
			}
			{ rows: next_rows, record: next_record, whole, version: now + 1, start, id, phase }
		}
	}
}

## Remove `key` from the rows, as `Dict.remove` would; see `keyed_write`
## for why it is spelled through `Dict.update` (roc-lang/roc#13087).
drop_key : Dict(k, v), k -> Dict(k, v)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
drop_key = |rows, key| rows.update(key, |_| Err(Missing))

## How many keys a table's changes hold, or `Rewritten`.
recorded : Table(k, v) -> Try(U64, [Rewritten])
recorded = |table| match table.changes() {
	Keyed(record) => Ok(record.len())
	Rewritten => Err(Rewritten)
}

## A key written twice keeps its first state, and the inverse undoes the turn.
expect {
	t0 = Table.from_list([{ key: 1.U64, row: "a" }, { key: 2, row: "b" }])?
	t1 = t0.update(1, |r| "${r}!").update(1, |r| "${r}?").remove(2).insert(3, "c")
	undone = match t1.inverse() {
		Ok(writes) => t1.apply(writes)
		Err(Rewritten) => t1
	}
	actual =
		\\row 1: ${Str.inspect(t1.get(1))}
		\\changed: ${Str.inspect(recorded(t1))}
		\\undone 1: ${Str.inspect(undone.get(1))}
		\\undone 2: ${Str.inspect(undone.get(2))}
		\\undone 3: ${Str.inspect(undone.get(3))}
	expected =
		\\row 1: Ok("a!?")
		\\changed: Ok(3)
		\\undone 1: Ok("a")
		\\undone 2: Ok("b")
		\\undone 3: Err(Missing)
	actual == expected
}

## `contains` follows the writes, and `to_list` gives every row once with
## its key, whatever order the table holds them in.
expect {
	table = Table.from_list([{ key: 1.U64, row: "a" }, { key: 2, row: "b" }, { key: 3, row: "c" }])?.remove(2).put(4, "d")
	listed = table.to_list().sort_with(|x, y| if (x.key < y.key) Before else if (x.key > y.key) After else Same)
	(table.contains(1), table.contains(2), table.contains(4), listed) == (Bool.True, Bool.False, Bool.True, [{ key: 1, row: "a" }, { key: 3, row: "c" }, { key: 4, row: "d" }])
}

## A write that leaves the cell's own table keeps its changes; a new table,
## another cell's, a copy from before the last clear and a copy rearmed with
## the cell's identity and start are each stored as a whole rewrite.
expect {
	cell = TableCore.begin_changes(TableCore.with_id(Table.from_list([{ key: 1.U64, row: "a" }])?, 7))
	before = TableCore.mark(cell)
	own = TableCore.kept(cell.put(2, "b"), before)
	fresh = TableCore.kept(Table.from_list([{ key: 9.U64, row: "z" }])?, before)
	other = TableCore.kept(TableCore.with_id(cell, 8).put(2, "b"), before)
	later = TableCore.begin_changes(TableCore.finish_changes(cell.put(2, "b")))
	stale = TableCore.kept(cell.put(3, "c"), TableCore.mark(later))
	rearmed = TableCore.kept(TableCore.finish_changes(cell).put(2, "b"), before)
	show = |t| {
		how = match t.changes() {
			Keyed(_) => "keyed"
			Rewritten => "rewritten"
		}
		"${how} v${TableCore.version(t).to_str()} from ${TableCore.changes_start(t).to_str()} rows ${t.len().to_str()}"
	}
	actual =
		\\own: ${show(own)}
		\\fresh: ${show(fresh)}
		\\other: ${show(other)}
		\\stale: ${show(stale)}
		\\rearmed: ${show(rearmed)}
	expected =
		\\own: keyed v1 from 0 rows 2
		\\fresh: rewritten v1 from 0 rows 1
		\\other: rewritten v1 from 0 rows 2
		\\stale: rewritten v2 from 1 rows 2
		\\rearmed: rewritten v1 from 0 rows 2
	actual == expected
}

## A writing turn keeps the first earlier row of each key. Closing it
## preserves that record; only the next writing turn replaces it.
expect {
	started = TableCore.begin_changes(Table.from_list([{ key: 1.U64, row: "a" }])?)
	wrote_first = TableCore.begin_changes(started.put(1, "b")).put(1, "c")
	first = TableCore.finish_changes(wrote_first)
	second = TableCore.finish_changes(TableCore.begin_changes(first).put(1, "d"))
	actual = {
		first_inverse: first.inverse()?,
		second_inverse: second.inverse()?,
		ready: TableCore.is_ready(first),
	}
	actual == { first_inverse: [Put(1, "a")], second_inverse: [Put(1, "c")], ready: True }
}

## Two rows with one key are refused with the key; an insert at a held key
## leaves the table as it was and records nothing.
expect {
	refused = Table.from_list([{ key: 1.U64, row: "a" }, { key: 2, row: "b" }, { key: 1, row: "c" }])
	table = Table.from_list([{ key: 1.U64, row: "a" }])?
	inserted = table.insert(1, "z")
	actual =
		\\refused: ${Str.inspect(refused.map_ok(|t| t.len()))}
		\\row 1: ${Str.inspect(inserted.get(1))}
		\\recorded: ${Str.inspect(recorded(inserted))}
		\\added: ${Str.inspect(inserted.insert(2, "b").len())}
		\\empty: ${Str.inspect(Table.empty({}).insert(5.U64, "e").len())}
	expected =
		\\refused: Err(DuplicateKey(1))
		\\row 1: Ok("a")
		\\recorded: Ok(0)
		\\added: 2
		\\empty: 1
	actual == expected
}

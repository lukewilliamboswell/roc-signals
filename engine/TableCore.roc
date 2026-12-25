## The keyed table representation and recording phase used by the engine.
## Apps reach rows through Engine.Table; bookkeeping remains in this namespace.
TableCore := [].{

	## One row held in a table with the monotonically increasing serial it was
	## assigned when its key entered the table.
	Entry(v) : { row : v, serial : U64 }

	## A key's lifetime identity in a table cell: the cell's rewrite epoch and
	## the key's entry serial within that table. An orphan whose captured stamp
	## differs from the table's current stamp belongs to a row that has left.
	Stamp : { epoch : U64, serial : U64 }

	## What a table cell notes of its table before a write: see `mark`.
	Mark : { id : U64, start : U64, version : U64, epoch : U64, watched : Bool }

	## The serial of each row that a table's selection could hold and that was
	## taken out since: a row that was there when the selection last followed
	## the table, or when the table took another's place.
	Left(k) : Dict(k, U64)

	## The keys whose rows changed since the selection last followed the
	## table, those that were taken out included, because a key can come back
	## with another row. A key can be named twice, or its row be gone.
	Edited(k) : [Rows(List(k)), Every]

	## What happened to a table whose rows can be selected since the selection
	## last followed it, oldest first. The table keeps this record for the
	## selection, because its changes can't serve: `update_all` drops them, and
	## an ordered table does after many moves. `Since` starts the rows of one
	## table and gives the serial from which its rows came later than the
	## selection, `Went` is a row that was taken out, `Wrote` a row whose value
	## changed and `WroteAll` a change of every value, and `Replaced` is the
	## table that another one took the place of. The record starts again each
	## time the selection has followed, so each of several answers in one turn
	## costs what it wrote, and not what the turn wrote before it.
	##
	## `Unselected` stands alone: no row is selected, so nothing has to follow
	## the table and no write adds to the record.
	##
	## The record of any other table is empty and stays so. It is one list, so
	## it adds little to the copies that a build which is not specialized makes
	## of every table value.
	Step(k, v) : [Unselected, Since(U64), Went(k, U64), Wrote(k), WroteAll, Replaced({ rows : Dict(k, { row : v, serial : U64 }), epoch : U64 })]

	## Unordered rows (each with its entry serial) and one earlier entry per
	## distinct key of the last writing turn. The private phase rearms clearing
	## without changing an observation; `epoch` advances on whole replacement.
	Table(k, v) :: {
		rows : Dict(k, { row : v, serial : U64 }),
		record : Dict(k, [Absent, Was({ row : v, serial : U64 })]),
		whole : [Keyed, UpdatedAll, Replaced],
		version : U64,
		start : U64,
		id : U64,
		phase : [Ready, Writing],
		next_serial : U64,
		start_serial : U64,
		epoch : U64,
		gone : List(Step(k, v)),
	}.{

		## Build an unassigned, ready table with no recorded writes from keyed
		## rows, assigning entry serials in list order, or `Err(DuplicateKey(key))`
		## naming the first key two rows share, before a cell can admit ambiguous
		## identity. Inserting each row is the check: a dictionary that does not
		## grow already held the key.
		from_list : List({ key : k, row : v }) -> Try(Table(k, v), [DuplicateKey(k)])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		from_list = |entries| {
			var $rows = Dict.with_capacity(entries.len())
			var $serial = 0.U64
			for { key, row } in entries {
				before = $rows.len()
				$rows = $rows.insert(key, { row, serial: $serial })
				if $rows.len() == before {
					return Err(DuplicateKey(key))
				}
				$serial = $serial + 1
			}
			Ok({ rows: $rows, record: Dict.empty(), whole: Keyed, version: 0, start: 0, id: 0, phase: Ready, next_serial: $serial, start_serial: $serial, epoch: 0, gone: [] })
		}

		## An unassigned, ready table with no rows and no recorded writes.
		empty : {} -> Table(k, v)
		empty = |_| { rows: Dict.empty(), record: Dict.empty(), whole: Keyed, version: 0, start: 0, id: 0, phase: Ready, next_serial: 0, start_serial: 0, epoch: 0, gone: [] }

		## Read the dictionary count without walking rows or the change record.
		len : Table(k, v) -> U64
		len = |table| table.rows.len()

		## Look up by the key's own hash and equality. Returning a row may share
		## its storage with the table; callers must consume such readings before writes.
		get : Table(k, v), k -> Try(v, [Missing])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		get = |table, key| match table.rows.get(key) {
			Ok({ row, .. }) => Ok(row)
			Err(_) => Err(Missing)
		}

		## Test membership through the dictionary without retaining a row
		## alias across a later write.
		contains : Table(k, v), k -> Bool
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		contains = |table, key| table.rows.contains(key)

		## Record an absent key and add its row with a fresh entry serial. A key
		## the table holds leaves the table as it was and records nothing, as
		## `update` of a missing key does.
		insert : Table(k, v), k, v -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		insert = |table, key, row| keyed_write(table, key, Insert(row), same_row)

		## Capture the current row or absence for the shared write path, which
		## keeps the first earlier row even when this key is written again. An
		## existing key keeps its entry serial; an absent key gets a fresh one.
		put : Table(k, v), k, v -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		put = |table, key, row| keyed_write(table, key, Put(row), same_row)

		## Record and replace an existing row, keeping its entry serial. A
		## missing key is inert because an earlier operation in the same event
		## may have removed it.
		replace : Table(k, v), k, v -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		replace = |table, key, row| keyed_write(table, key, Replace(row), same_row)

		## Apply the modifier to the current row while preserving its entry
		## serial and the first earlier row for this turn. A missing key invokes
		## no modifier.
		update : Table(k, v), k, (v -> v) -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		update = |table, key, change| keyed_write(table, key, Update, change)

		## Record an existing row before deletion, retaining it in the change
		## record until the next recording phase or holder disposal.
		remove : Table(k, v), k -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		remove = |table, key| keyed_write(table, key, Remove, same_row)

		## Map every row, keeping each key's entry serial, and replace keyed
		## history with a whole rewrite. Preserve cell identity, phase and epoch
		## while advancing the version; work is linear in rows, plus releasing
		## the preceding change record.
		update_all : Table(k, v), (k, v -> v) -> Table(k, v)
		update_all = |table, change| {
			{ rows, record, whole, version: now, start, id, phase, next_serial, start_serial, epoch, gone } = table
			next_whole = if (whole == Replaced) Replaced else UpdatedAll
			{ rows: rows.map(|key, { row, serial }| { row: change(key, row), serial }), record: if (record.is_empty()) record else Dict.empty(), whole: next_whole, version: now + 1, start, id, phase, next_serial, start_serial, epoch, gone: if (records(gone)) gone.append(WroteAll) else gone }
		}

		## Put the rows of `next` in place of all the table's rows. The keys of
		## `next` are its own, so what depends on a key's lifetime starts again,
		## except the selection of a table whose rows can be selected: it keeps
		## the keys that both tables have. Costs no copy of either table.
		replace_all : Table(k, v), Table(k, v) -> Table(k, v)
		replace_all = |table, next| match table {
			{ rows: old, version: now, start, id, phase, epoch, gone, .. } => {
				{ rows, next_serial, .. } = next
				replaced = if (records(gone)) gone.append(Replaced({ rows: old, epoch })).append(Since(next_serial)) else gone
				{ rows, record: Dict.empty(), whole: Replaced, version: now + 1, start, id, phase, next_serial, start_serial: next_serial, epoch: epoch + 1, gone: replaced }
			}
		}

		## Walk the dictionary once in unspecified order, threading the
		## accumulator without constructing an intermediate row list. The record
		## counts as a holder of the rows, so a walk that starts from `table`
		## itself writes a copy, once.
		## TODO compiler: fold `table.rows` when a call counts each of its
		## arguments (`design.md`, compiler limitations: "a call that gets one
		## value twice").
		fold : Table(k, v), state, (state, k, v -> state) -> state
		fold = |table, init, step| {
			held = { rows: table.rows }
			held.rows.fold(init, |acc, key, { row, .. }| step(acc, key, row))
		}

		## Allocate one list entry per dictionary row. Its unspecified order
		## is unsuitable as table-view identity or ordering.
		to_list : Table(k, v) -> List({ key : k, row : v })
		to_list = |table| table.rows.fold(List.with_capacity(table.rows.len()), |held, key, { row, .. }| held.append({ key, row }))

		## Expose the retained first-earlier-row record. Readers can share its
		## rows, so dropping the table's record releases only that holder; the
		## next writing phase determines its replacement.
		changes : Table(k, v) -> [Keyed(Dict(k, [Absent, Was(v)])), Rewritten]
		changes = |table| match table.whole {
			Keyed =>
				Keyed(
					table.record.map(
						|_, before| match before {
							Absent => Absent
							Was({ row, .. }) => Was(row)
						},
					),
				)
			UpdatedAll | Replaced => Rewritten
		}

		## Translate the retained record into one inverse operation per key.
		## The traversal and output are linear in recorded keys; whole rewrites
		## have no per-key inverse. Returned rows become independent holders.
		inverse : Table(k, v) -> Try(List([Put(k, v), Remove(k)]), [Rewritten])
		inverse = |table| match table.whole {
			UpdatedAll | Replaced => Err(Rewritten)
			Keyed =>
				Ok(
					table.record.fold(
						List.with_capacity(table.record.len()),
						|acc, key, before| match before {
							Was({ row, .. }) => acc.append(Put(key, row))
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

	## For the engine: look up a key's row together with its entry serial.
	entry_get : Table(k, v), k -> Try(Entry(v), [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	entry_get = |table, key| match table.rows.get(key) {
		Ok(entry) => Ok(entry)
		Err(_) => Err(Missing)
	}

	## For the engine and tests: the entry serial of a held key.
	serial_of : Table(k, v), k -> Try(U64, [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	serial_of = |table, key| match table.rows.get(key) {
		Ok({ serial, .. }) => Ok(serial)
		Err(_) => Err(Missing)
	}

	## For the engine: a held key's lifetime stamp (table epoch and entry serial).
	stamp_of : Table(k, v), k -> Try(Stamp, [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	stamp_of = |table, key| match table.rows.get(key) {
		Ok({ serial, .. }) => Ok({ epoch: table.epoch, serial })
		Err(_) => Err(Missing)
	}

	## For the engine: the lifetime stamp that a drawn row being disposed in
	## this turn belonged to. If `key` is missing now, or the current writing
	## turn replaced the table whole or removed and re-inserted `key` with a
	## new serial, it answers `Err(Missing)` so any orphan from that row skips.
	orphan_stamp : Table(k, v), k -> Try(Stamp, [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	orphan_stamp = |table, key| match table.rows.get(key) {
		Err(_) => Err(Missing)
		Ok({ serial, .. }) =>
			match table.phase {
				Ready => Ok({ epoch: table.epoch, serial })
				Writing =>
					match table.whole {
						Replaced => Err(Missing)
						Keyed | UpdatedAll =>
							if serial < table.start_serial {
								Ok({ epoch: table.epoch, serial })
							} else {
								Err(Missing)
							}
					}
			}
	}

	## For the engine: read `key`'s row, falling back to the earlier row
	## recorded by a keyed removal (`Was(entry)`) in the turn's changes. A
	## whole rewrite leaves no earlier row and answers `Err(Missing)`.
	read_or_was : Table(k, v), k -> Try(v, [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	read_or_was = |table, key| match table.rows.get(key) {
		Ok({ row, .. }) => Ok(row)
		Err(_) =>
			match table.whole {
				Keyed =>
					match table.record.get(key) {
						Ok(Was({ row, .. })) => Ok(row)
						_ => Err(Missing)
					}
				UpdatedAll | Replaced => Err(Missing)
			}
	}

	## For the engine: walk every row with its entry serial without copying.
	fold_entries : Table(k, v), state, (state, k, Entry(v) -> state) -> state
	fold_entries = |table, init, step| table.rows.fold(init, step)

	## For the engine: expose the retained change record with entry serials
	## directly without allocating a mapped dictionary.
	entry_changes : Table(k, v) -> [Keyed(Dict(k, [Absent, Was(Entry(v))])), Rewritten]
	entry_changes = |table| match table.whole {
		Keyed => Keyed(table.record)
		UpdatedAll | Replaced => Rewritten
	}

	## For the engine: the keys whose rows the last writing turn wrote, added
	## or removed. This and `entry_before` hand out no part of the table, so a
	## reader that goes on to use the table does not make it copy its rows in
	## a build that is not specialized.
	written_keys : Table(k, v) -> [Keys(List(k)), Rewritten]
	written_keys = |table| match table.whole {
		Keyed => Keys(table.record.keys())
		UpdatedAll | Replaced => Rewritten
	}

	## For the engine: the row and serial of a key when the last writing turn
	## began. Only while the table still names what that turn wrote.
	entry_before : Table(k, v), k -> Try(Entry(v), [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	entry_before = |table, key| match table.record.get(key) {
		Ok(Was(entry)) => Ok(entry)
		Ok(Absent) => Err(Missing)
		Err(_) => TableCore.entry_get(table, key)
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
		{ rows, record, version: now, id, next_serial, epoch, gone: held, .. } = table
		gone = emptied(held, next_serial)
		{ rows, record: if (record.is_empty()) record else Dict.empty(), whole: Keyed, version: now, start: now, id, phase: Ready, next_serial, start_serial: next_serial, epoch, gone }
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

	## For the engine: the same table, from now on with a record of the rows
	## that leave it, which its selection needs.
	watch : Table(k, v) -> Table(k, v)
	watch = |table| if (table.gone.is_empty()) { ..table, gone: [Since(table.next_serial)] } else table

	## For the engine: whether the table keeps a record of rows that left.
	is_watched : Table(k, v) -> Bool
	is_watched = |table| !table.gone.is_empty()

	## For the engine: the tables that a turn went through, for the selection.
	## `past` are those it replaced, oldest first, and `left` the rows that
	## left the table as it is now. `edited` names the rows that
	## changed since: every one, if the table was replaced.
	went_through : Table(k, v) -> { past : List({ table : Table(k, v), left : Left(k) }), left : Left(k), edited : Edited(k) }
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	went_through = |table| {
		id = table.id
		var $past = []
		var $left = Dict.empty()
		var $floor = 0.U64
		var $keys = []
		var $every = False
		for step in table.gone {
			match step {
				Unselected => {}
				Since(floor) => {
					$floor = floor
				}
				Went(key, serial) => {
					if serial < $floor {
						$left = $left.insert(key, serial)
						# The key may be back, with a row that can't be selected.
						$keys = $keys.append(key)
					}
				}
				Wrote(key) => {
					$keys = $keys.append(key)
				}
				WroteAll => {
					$every = True
				}
				Replaced({ rows, epoch }) => {
					$every = True
					$past = $past.append({
						table: { rows, record: Dict.empty(), whole: UpdatedAll, version: 0, start: 0, id, phase: Writing, next_serial: $floor, start_serial: $floor, epoch, gone: [] },
						left: $left,
					})
					$left = Dict.empty()
				}
			}
		}
		{ past: $past, left: $left, edited: if ($every) Every else Rows($keys) }
	}

	## The settled invariant checks that the root closed the writing turn.
	is_ready : Table(k, v) -> Bool
	is_ready = |table| table.phase == Ready

	## For the engine: the table as cell `id` of its store holds it.
	with_id : Table(k, v), U64 -> Table(k, v)
	with_id = |table, id| {
		{ rows, record, whole, version: now, start, phase, next_serial, start_serial, epoch, gone, .. } = table
		{ rows, record, whole, version: now, start, id, phase, next_serial, start_serial, epoch, gone }
	}

	## For the engine: what a table cell notes of the table its modifier
	## received, already in its recording phase (`begin_changes`), to judge
	## what the write leaves (`kept`). Within a turn the count can go down:
	## a write that leaves another table stores the count after the mark,
	## not the other table's own.
	mark : Table(k, v) -> TableCore.Mark
	mark = |table| { id: table.id, start: table.start, version: table.version, epoch: table.epoch, watched: TableCore.is_watched(table) }

	## For the engine: the serial below which every row lies that the table
	## held when its writing turn began, or when it was stored as a rewrite.
	## For a table whose rows can be selected it is the serial below which
	## the selection can hold a row. Linear in the record of rows that left.
	serials_start : Table(k, v) -> U64
	serials_start = |table| table.gone.fold(
		table.start_serial,
		|start, step| match step {
			Since(floor) => floor
			_ => start
		},
	)

	## For the engine: whether the turn's changes start where the record of
	## rows that left does. They don't once a selection has followed the table
	## within the turn, as it does after each of several answers in one turn.
	changes_match_left : Table(k, v) -> Bool
	changes_match_left = |table| TableCore.serials_start(table) == table.start_serial

	## For the engine: what a table cell stores after a write of it. Only the
	## table the modifier received, changed by the operations above, keeps
	## its changes: it has the cell's `id` and `start` and is still in the
	## recording phase the modifier put it in, since the operations keep the
	## phase. Any other table (a new one from `from_list`, another cell's, a
	## copy kept from an earlier turn) has no changes describing how it
	## differs from what the views last saw, so it is stored as a whole
	## rewrite (with an incremented `epoch`) and every view rebuilds. No write
	## can leave a view stale.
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
	kept : Table(k, v), TableCore.Mark -> Table(k, v)
	kept = |table, before| TableCore.judge(table, before).table

	## For the engine: the table once its selection has followed it: nothing
	## left it since, and it replaced nothing. `selected` says whether the
	## selection holds a row.
	followed : Table(k, v), Bool -> Table(k, v)
	followed = |table, selected| match table {
		{ rows, record, whole, version: now, start, id, phase, next_serial, start_serial, epoch, gone } => {
			next = if (selected) (if (records(gone)) emptied(gone, next_serial) else [Since(next_serial)]) else [Unselected]
			{ rows, record, whole, version: now, start, id, phase, next_serial, start_serial, epoch, gone: next }
		}
	}

	## For the engine: whether the table records what its selection has to
	## follow. It doesn't while no row is selected.
	is_recorded : Table(k, v) -> Bool
	is_recorded = |table| records(table.gone)

	## For the engine: `kept`, and whether it kept the changes (`Own`) or
	## stored the table as a whole rewrite (`Rewritten`). An ordered table
	## keeps its order's changes beside the rows' and drops them with these.
	judge : Table(k, v), TableCore.Mark -> { table : Table(k, v), how : [Own, Rewritten] }
	judge = |table, before| match judged(TableCore.mark(table), table.phase, before) {
		Own => { table: { ..table, phase: Writing }, how: Own }
		Rewritten => {
			{ rows, next_serial, .. } = table
			{ table: { rows, record: Dict.empty(), whole: Replaced, version: before.version + 1, start: before.start, id: before.id, phase: Writing, next_serial, start_serial: next_serial, epoch: before.epoch + 1, gone: [] }, how: Rewritten }
		}
		Refused(why) => crash why
	}

	## For the engine: one more version, recording no row. An ordered table
	## counts a move this way: the move changes no row, so the rows' changes
	## do not name it, and the order's changes do.
	touch : Table(k, v) -> Table(k, v)
	touch = |table| match table {
		{ rows, record, whole, version: now, start, id, phase, next_serial, start_serial, epoch, gone } => { rows, record, whole, version: now + 1, start, id, phase, next_serial, start_serial, epoch, gone }
	}

	## For the engine: `remove`, also answering the row it removed, which an
	## ordered table keeps to undo the removal in place.
	pop : Table(k, v), k -> { table : Table(k, v), row : Try(v, [Missing]) }
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	pop = |table, key| match table {
		{ rows, record, whole, version: now, start, id, phase, next_serial, start_serial, epoch, gone } => match rows.get(key) {
			Err(_) => { table: { rows, record, whole, version: now, start, id, phase, next_serial, start_serial, epoch, gone }, row: Err(Missing) }
			Ok(entry) => {
				{ table: { rows: drop_key(rows, key), record: remember(record, whole, key, Was(entry)), whole, version: now + 1, start, id, phase, next_serial, start_serial, epoch, gone: leaves(gone, key, Was(entry)) }, row: Ok(entry.row) }
			}
		}
	}

	## For the engine: the same table with its changes taken as a whole
	## rewrite, as `update_all` leaves them, at the same version. An ordered
	## table collapses a turn whose order changes outgrow their bound.
	forget : Table(k, v) -> Table(k, v)
	forget = |table| match table {
		{ rows, record, whole, version: now, start, id, phase, next_serial, start_serial, epoch, gone } =>
			{ rows, record: if (record.is_empty()) record else Dict.empty(), whole: if (whole == Replaced) Replaced else UpdatedAll, version: now, start, id, phase, next_serial, start_serial, epoch, gone }
	}
}

## Every keyed write of a table: find the entry, let `write` say what the key
## holds next, and record what it held when the turn began. A held key keeps
## its entry serial and an absent one gets a new one. A write that does not
## apply leaves the table as it was. Only `Update` calls `change`.
##
## Three compiler defects set its shape. Keep it until they are fixed (see
## "Compiler Limitations" in design.md):
##
## TODO compiler(https://github.com/roc-lang/roc/issues/13624):
## - The table is taken apart by `match`, and the lookup and the write use its
##   parts. Reading a field first (`table.rows.get(key)`), or taking the table
##   apart in a statement, keeps the rows shared, so each write copies every
##   row and a fold of writes is quadratic (roc-lang/roc#13624).
## - `remember` uses `contains` and `insert`, not `Dict.update`, which copies
##   the changes when they grow.
## - The write is a tag, with `change` beside it. A closure that decides, or a
##   tag that holds `change`, is allocated on every write in a build that is
##   not specialized.
keyed_write : Table(k, v), k, [Insert(v), Put(v), Replace(v), Update, Remove], (v -> v) -> Table(k, v)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
keyed_write = |table, key, write, change| match table {
	{ rows, record, whole, version: now, start, id, phase, next_serial, start_serial, epoch, gone } => {
		(before, after, next_id) = match rows.get(key) {
			Ok(old) => (
				Was(old),
				match write {
					Insert(_) => Keep
					Put(row) | Replace(row) => Store({ row, serial: old.serial })
					Update => Store({ row: change(old.row), serial: old.serial })
					Remove => Drop
				},
				next_serial,
			)
			Err(_) => (
				Absent,
				match write {
					Insert(row) | Put(row) => Store({ row, serial: next_serial })
					Replace(_) | Update | Remove => Keep
				},
				next_serial + 1,
			)
		}
		match after {
			Keep => { rows, record, whole, version: now, start, id, phase, next_serial, start_serial, epoch, gone }
			Store(entry) => { rows: rows.insert(key, entry), record: remember(record, whole, key, before), whole, version: now + 1, start, id, phase, next_serial: next_id, start_serial, epoch, gone: edits(gone, key, before) }
			Drop => { rows: drop_key(rows, key), record: remember(record, whole, key, before), whole, version: now + 1, start, id, phase, next_serial, start_serial, epoch, gone: leaves(gone, key, before) }
		}
	}
}

## The record of rows that left, once `key` does.
leaves : List(TableCore.Step(k, v)), k, [Absent, Was(TableCore.Entry(v))] -> List(TableCore.Step(k, v))
leaves = |gone, key, before| if !records(gone) {
	gone
} else match before {
	Was({ serial, .. }) => gone.append(Went(key, serial))
	Absent => gone
}

## The record once the value of `key` changed. A row that is new since the
## selection last followed isn't named: if its key was there before, `leaves`
## named it, and otherwise nothing selected it yet.
edits : List(TableCore.Step(k, v)), k, [Absent, Was(TableCore.Entry(v))] -> List(TableCore.Step(k, v))
edits = |gone, key, before| if !records(gone) {
	gone
} else match before {
	Was(_) => gone.append(Wrote(key))
	Absent => gone
}

## Whether a write adds to the record.
records : List(TableCore.Step(k, v)) -> Bool
records = |gone| match gone {
	[] | [Unselected] => False
	_ => True
}

## The record with nothing in it, for a selection that can hold the rows with
## serials below `floor`.
emptied : List(TableCore.Step(k, v)), U64 -> List(TableCore.Step(k, v))
emptied = |gone, floor| match gone {
	[] | [Unselected] => gone
	[Since(same)] if same == floor => gone
	_ => [Since(floor)]
}

## What a write of the table `before` left: that table, or another one. The
## selection of a table can't follow it to another, whose write has already
## lost the old rows.
judged : TableCore.Mark, [Ready, Writing], TableCore.Mark -> [Own, Rewritten, Refused(Str)]
judged = |after, phase, before|
	if after.id == before.id and after.start == before.start and phase == Writing {
		Own
	} else if before.watched {
		Refused("contract: an update of ${named(before.id)} returned ${named(after.id)}. The rows of the first can be selected, so replace them with `set`, or with `replace_all` inside the update: the selection then keeps the keys that both have")
	} else {
		Rewritten
	}

## A table in a message, by the cell its identity names (`Core.live_ids`
## apart for a mounted store).
named : U64 -> Str
named = |id| if (id == 0) "a table that no cell holds" else "the table of the store's cell ${(id % 0x1_0000_0000 - 1).to_str()}"

## The `change` of a write that calls none.
same_row : v -> v
same_row = |row| row

## The changes of a turn once `key`, which was `before`, is written. The
## first write of a key wins, and a whole rewrite records no key.
remember : Dict(k, [Absent, Was(TableCore.Entry(v))]), [Keyed, UpdatedAll, Replaced], k, [Absent, Was(TableCore.Entry(v))] -> Dict(k, [Absent, Was(TableCore.Entry(v))])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
remember = |record, whole, key, before| match whole {
	UpdatedAll | Replaced => record
	Keyed => if (record.contains(key)) record else record.insert(key, before)
}

## Remove `key` from the rows, as `Dict.remove` would. It calls itself so
## that it is not inlined into `remove`.
## TODO compiler(https://github.com/roc-lang/roc/issues/13087): restore
## `Dict.remove` once the upstream fix passes the scaling gates (see "Compiler
## Limitations" in design.md).
drop_key : Dict(k, v), k -> Dict(k, v)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
drop_key = |rows, key| drop_key_once(rows, key, Bool.True)

drop_key_once : Dict(k, v), k, Bool -> Dict(k, v)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
drop_key_once = |rows, key, run| if (run) rows.update(key, |_| Err(Missing)) else drop_key_once(rows, key, Bool.True)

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

## Entry serials are assigned in list order by `from_list`, preserved across
## `put` on a held key, `replace`, `update` and `update_all`, and allocated
## monotonically when a key enters anew (including after removal).
expect {
	t0 = Table.from_list([{ key: "c", row: 1.U64 }, { key: "a", row: 2 }, { key: "b", row: 3 }])?
	t1 = t0.put("a", 20).update("b", |n| n + 1).replace("c", 10).insert("d", 4).put("e", 5)
	t2 = t1.update_all(|_, n| n * 2)
	t3 = t2.remove("a").insert("a", 99)
	actual = {
		initial: [TableCore.serial_of(t0, "c"), TableCore.serial_of(t0, "a"), TableCore.serial_of(t0, "b")],
		kept: [TableCore.serial_of(t1, "c"), TableCore.serial_of(t1, "a"), TableCore.serial_of(t1, "b"), TableCore.serial_of(t1, "d"), TableCore.serial_of(t1, "e")],
		mapped: [TableCore.serial_of(t2, "c"), TableCore.serial_of(t2, "a"), TableCore.serial_of(t2, "b")],
		reinserted: TableCore.serial_of(t3, "a"),
	}
	actual == {
		initial: [Ok(0), Ok(1), Ok(2)],
		kept: [Ok(0), Ok(1), Ok(2), Ok(3), Ok(4)],
		mapped: [Ok(0), Ok(1), Ok(2)],
		reinserted: Ok(5),
	}
}

## `read_or_was` returns the live row when present, falls back to the earlier
## row recorded by a keyed removal (`Was`), and refuses a missing key after a
## whole rewrite (`update_all` or replacement). `orphan_stamp` rejects removed,
## same-turn re-inserted, and replaced keys while keeping live and updated keys.
expect {
	t0 = TableCore.begin_changes(TableCore.with_id(Table.from_list([{ key: 1.U64, row: "a" }, { key: 2, row: "b" }])?, 7))
	mark = TableCore.mark(t0)
	removed = t0.remove(1)
	reinserted = removed.insert(1, "a2")
	updated = t0.update(1, |r| "${r}!")
	rewritten = TableCore.kept(Table.from_list([{ key: 1.U64, row: "fresh" }])?, mark)
	rewritten_then_all = rewritten.update_all(|_, r| "${r}!")
	reinserted_then_all = reinserted.update_all(|_, r| "${r}!")
	all_mapped = t0.remove(1).update_all(|_, r| "${r}!")
	actual = {
		live: TableCore.read_or_was(removed, 2),
		was: TableCore.read_or_was(removed, 1),
		never: TableCore.read_or_was(removed, 9),
		after_rewrite: TableCore.read_or_was(rewritten, 2),
		after_update_all: TableCore.read_or_was(all_mapped, 1),
		stamp_updated: TableCore.orphan_stamp(updated, 1) == TableCore.stamp_of(t0, 1),
		stamp_removed: TableCore.orphan_stamp(removed, 1),
		stamp_reinserted: TableCore.orphan_stamp(reinserted, 1),
		stamp_reinserted_then_all: TableCore.orphan_stamp(reinserted_then_all, 1),
		stamp_kept_then_all: TableCore.orphan_stamp(reinserted_then_all, 2) == TableCore.stamp_of(t0, 2),
		stamp_replaced: TableCore.orphan_stamp(rewritten, 1),
		stamp_replaced_then_all: TableCore.orphan_stamp(rewritten_then_all, 1),
		epoch_bumped: TableCore.stamp_of(rewritten, 1) != TableCore.stamp_of(t0, 1),
	}
	actual == {
		live: Ok("b"),
		was: Ok("a"),
		never: Err(Missing),
		after_rewrite: Err(Missing),
		after_update_all: Err(Missing),
		stamp_updated: True,
		stamp_removed: Err(Missing),
		stamp_reinserted: Err(Missing),
		stamp_reinserted_then_all: Err(Missing),
		stamp_kept_then_all: True,
		stamp_replaced: Err(Missing),
		stamp_replaced_then_all: Err(Missing),
		epoch_bumped: True,
	}
}

## A table whose rows can be selected refuses another in its place: a new
## one, another cell's, and a copy kept from an earlier turn. The message
## names the cells of a mounted store too, whose ids lie past the first range.
expect {
	new = Table.from_list([{ key: 1.U64, row: "a" }]) ?? Table.empty({})
	cell = |id| TableCore.with_id(new, id)
	watched = |id| TableCore.begin_changes(TableCore.watch(cell(id)))
	verdict = |after, before| match judged(TableCore.mark(after), after.phase, TableCore.mark(before)) {
		Own => "own"
		Rewritten => "rewritten"
		Refused(why) => why.split_on(". ").first() ?? why
	}
	mounted = 0x1_0000_0000.U64
	refused = |table| "contract: an update of the table of the store's cell 2 returned ${table}"
	[
		verdict(watched(3).remove(1), watched(3)),
		verdict(new, TableCore.begin_changes(cell(3))),
		verdict(new, watched(3)),
		verdict(watched(5), watched(mounted + 3)),
		verdict(TableCore.finish_changes(watched(3)), watched(3)),
	]
		== ["own", "rewritten", refused("a table that no cell holds"), refused("the table of the store's cell 4"), refused("the table of the store's cell 2")]
}

## Once a selection has followed, the record holds only what came after.
expect {
	table = TableCore.begin_changes(TableCore.watch(Table.from_list([1.U64, 2, 3].map(|key| { key, row: "a" })) ?? Table.empty({})))
	edited = |now| TableCore.went_through(now).edited
	first = table.update(1, |_| "b").insert(4, "new").update_all(|_, row| row)
	second = TableCore.followed(first, True).update(2, |_| "c").update(9, |_| "none")
	[edited(table), edited(first), edited(second), edited(TableCore.followed(second, True)), edited(table.remove(1).insert(1, "heading"))] == [Rows([]), Every, Rows([2]), Rows([]), Rows([1])]
}

## While nothing is selected no write adds to the record, a replacement
## included. It starts with the first selected row.
expect {
	rows = |text| Table.from_list([1.U64, 2].map(|key| { key, row: text })) ?? Table.empty({})
	resting = TableCore.followed(TableCore.begin_changes(TableCore.watch(rows("a"))), False)
	written = resting.update(1, |_| "b").remove(2).replace_all(rows("c")).update_all(|_, _| "d")
	ended = TableCore.finish_changes(written)
	record = |table| {
		{ past, edited, .. } = TableCore.went_through(table)
		(TableCore.is_recorded(table), past.len(), edited)
	}
	started = TableCore.followed(written, True).update(1, |_| "e")
	[record(written), record(TableCore.begin_changes(ended)), record(started)] == [(False, 0, Rows([])), (False, 0, Rows([])), (True, 0, Rows([1]))]
}

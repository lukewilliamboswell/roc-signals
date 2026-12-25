import PosSeq
import TableCore exposing [Table]

## A hand-ordered keyed table and its recording phase, used by the engine.
## Apps reach it through Engine.OrderedTable; bookkeeping remains in this
## namespace, as a table's does in TableCore.
##
## An ordered table is a table (`TableCore.Table`: rows by key, the last
## writing turn's earlier rows, and the identity, count and phase a cell's
## lens guards) beside the order of its keys (`PosSeq`) and the changes of
## that order its last writing turn made. Sharing the table is sharing its
## protocol: a cell, a reset, `Store.after` and the root's rearming treat
## both alike, and every write of either advances the one count.
OrderedTableCore := [].{

	## One change of the order a writing turn made, with what undoes it
	## exactly: where the key sat, as the key after it (`Before(next)`) or
	## the end (`Last`), and for a removal the row it held.
	Step(k, v) : [Inserted(k), Removed(k, v, [Before(k), Last]), Moved(k, [Before(k), Last])]

	## The changes of the order since the turn began, and once those outgrow
	## their bound or another table comes, the order it began with. `Lost` is
	## a table that a write put in the place of another, which was gone.
	Log(k, v) : [Steps(List(Step(k, v))), Began(PosSeq(k)), Lost]

	## A write that `apply` replays: `Put` replaces a held key's row where it
	## is or inserts an absent key at its place, `Move` moves a held key and
	## `Remove` removes one.
	Write(k, v) : [Put(k, v, [First, Last, Before(k), After(k)]), Move(k, [First, Last, Before(k), After(k)]), Remove(k)]

	## Rows by key in the order the app placed them, and the last writing
	## turn's changes: the rows' (in `table`) and the order's (`log`). They
	## are apart: a turn that rewrote every row where it was still names each
	## change of the order.
	OrderedTable(k, v) :: { table : Table(k, v), seq : PosSeq(k), log : Log(k, v) }.{

		## Build an ordered table from keyed rows, in the order given, or
		## `Err(DuplicateKey(key))` for the first key two rows share.
		from_list : List({ key : k, row : v }) -> Try(OrderedTable(k, v), [DuplicateKey(k)])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		from_list = |entries| OrderedTableCore.from_list_limit(entries, default_limit)

		## An ordered table with no rows.
		empty : {} -> OrderedTable(k, v)
		empty = |_| { table: Table.empty({}), seq: PosSeq.empty(default_limit), log: Steps([]) }

		## The number of rows.
		len : OrderedTable(k, v) -> U64
		len = |ordered| ordered.seq.len()

		## The row at `key`.
		get : OrderedTable(k, v), k -> Try(v, [Missing])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		get = |ordered, key| ordered.table.get(key)

		## Whether `key` has a row.
		contains : OrderedTable(k, v), k -> Bool
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		contains = |ordered, key| ordered.seq.contains(key)

		## The row at position `index`, with its key.
		at : OrderedTable(k, v), U64 -> Try({ key : k, row : v }, [OutOfBounds])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		at = |ordered, index| match ordered.seq.at(index) {
			Ok(key) => Ok({ key, row: row_of(ordered.table, key) })
			Err(OutOfBounds) => Err(OutOfBounds)
		}

		## The position of `key`.
		index_of : OrderedTable(k, v), k -> Try(U64, [Missing])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		index_of = |ordered, key| ordered.seq.index_of(key)

		## The first row.
		first : OrderedTable(k, v) -> Try({ key : k, row : v }, [Empty])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		first = |ordered| match ordered.seq.first() {
			Ok(key) => Ok({ key, row: row_of(ordered.table, key) })
			Err(Empty) => Err(Empty)
		}

		## The last row.
		last : OrderedTable(k, v) -> Try({ key : k, row : v }, [Empty])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		last = |ordered| match ordered.seq.last() {
			Ok(key) => Ok({ key, row: row_of(ordered.table, key) })
			Err(Empty) => Err(Empty)
		}

		## The keys just before and just after `key`.
		neighbours : OrderedTable(k, v), k -> Try({ before : Try(k, [First]), after : Try(k, [Last]) }, [Missing])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		neighbours = |ordered, key| ordered.seq.neighbours(key)

		## The `count` rows from position `start`, with their keys.
		slice : OrderedTable(k, v), { start : U64, count : U64 } -> List({ key : k, row : v })
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		slice = |ordered, window| {
			table = ordered.table
			ordered.seq.slice(window).map(|key| { key, row: row_of(table, key) })
		}

		## TODO compiler: remove `held` and walk `ordered.table`/`ordered.seq`
		## directly once `fuzz/table-walk-scaling` passes without it (`design.md`,
		## compiler limitations: "a call that gets one value twice").
		fold : OrderedTable(k, v), s, (s, k, v -> s) -> s
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		fold = |ordered, init, step| {
			held = { ordered: ordered }
			table = held.ordered.table
			held.ordered.seq.fold(init, |acc, key| step(acc, key, row_of(table, key)))
		}

		## Every row with its key, in order.
		to_list : OrderedTable(k, v) -> List({ key : k, row : v })
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		to_list = |ordered| ordered.fold(List.with_capacity(ordered.len()), |acc, key, row| acc.append({ key, row }))

		## Add a row at a key the table does not hold, at `place`. A key it
		## holds, or an anchor it does not, leaves the table as it was.
		insert_at : OrderedTable(k, v), k, v, [First, Last, Before(k), After(k)] -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		insert_at = |ordered, key, row, place| match ordered {
			{ table, seq, log } =>
				if seq.contains(key) or !anchored(seq, place) {
					{ table, seq, log }
				} else {
					bounded({ table: table.insert(key, row), seq: seq.insert(key, place), log: logged(log, Inserted(key)) })
				}
		}

		## Replace the row of a held key where it is, or insert an absent key
		## at `place` (an anchor the table does not hold: unchanged).
		put_at : OrderedTable(k, v), k, v, [First, Last, Before(k), After(k)] -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		put_at = |ordered, key, row, place| match ordered {
			{ table, seq, log } =>
				if seq.contains(key) {
					{ table: table.replace(key, row), seq, log }
				} else if !anchored(seq, place) {
					{ table, seq, log }
				} else {
					bounded({ table: table.insert(key, row), seq: seq.insert(key, place), log: logged(log, Inserted(key)) })
				}
		}

		## Replace a held key's row where it is. A missing key: unchanged.
		##
		## The key is tested before the write, as `insert_at` tests it,
		## although the table's own `replace` keeps a missing key: written
		## straight through, the write copied the rows under Boxy on
		## `nightly-2026-11-30-67e986d` (https://github.com/roc-lang/roc/issues/13695,
		## design.md's compiler limitations).
		replace : OrderedTable(k, v), k, v -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		replace = |ordered, key, row| match ordered {
			{ table, seq, log } =>
				if seq.contains(key) {
					{ table: table.replace(key, row), seq, log }
				} else {
					{ table, seq, log }
				}
		}

		## Change a held key's row where it is. A missing key: unchanged.
		## The key is tested first for the reason `replace` gives.
		update : OrderedTable(k, v), k, (v -> v) -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		update = |ordered, key, change| match ordered {
			{ table, seq, log } =>
				if seq.contains(key) {
					{ table: table.update(key, change), seq, log }
				} else {
					{ table, seq, log }
				}
		}

		## Move a held key to `place`. A missing key, a missing anchor, the
		## key as its own anchor and a place that is where the key already is
		## leave the table as it was.
		move : OrderedTable(k, v), k, [First, Last, Before(k), After(k)] -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		move = |ordered, key, place| match ordered {
			{ table, seq, log } =>
				match seq.neighbours(key) {
					Err(Missing) => { table, seq, log }
					Ok(around) =>
						if !anchored(seq, place) or names(place, key) or stays(around, place) {
							{ table, seq, log }
						} else {
							bounded({ table: TableCore.touch(table), seq: seq.move(key, place), log: logged(log, Moved(key, was_before(around))) })
						}
				}
		}

		## Remove a held key's row. A missing key: unchanged.
		remove : OrderedTable(k, v), k -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		remove = |ordered, key| match ordered {
			{ table, seq, log } =>
				match seq.neighbours(key) {
					Err(Missing) => { table, seq, log }
					Ok(around) =>
						match TableCore.pop(table, key) {
							{ table: popped, row: Ok(row) } => bounded({ table: popped, seq: seq.remove(key), log: logged(log, Removed(key, row, was_before(around))) })
							{ row: Err(Missing), .. } => crash "internal: OrderedTable.remove: the order holds a key the rows do not"
						}
				}
		}

		## Change every row, keeping the order: a whole rewrite.
		update_all : OrderedTable(k, v), (k, v -> v) -> OrderedTable(k, v)
		update_all = |ordered, change| match ordered {
			{ table, seq, log } => { table: table.update_all(change), seq, log }
		}

		## Put the rows of `next` in place of all the table's rows, in its
		## order (see `Table.replace_all`). It is a new order only if the keys
		## differ from those the turn began with (`reordered`).
		replace_all : OrderedTable(k, v), OrderedTable(k, v) -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		replace_all = |ordered, next| match ordered {
			{ table, seq, log } => {
				{ table: next_table, seq: next_seq, .. } = next
				# TODO compiler: remove `held_next` once `t.replace_all(t)` passes
				# without it under Roc 0.1.0 (`design.md`, compiler limitations:
				# "a call that gets one value twice").
				held_next = { seq: next_seq }
				began = match log {
					Steps(steps) => Began(rewound(steps, seq))
					Began(start) => Began(start)
					Lost => Lost
				}
				{ table: table.replace_all(next_table), seq: held_next.seq, log: began }
			}
		}

		## The last writing turn's rows: the keys whose rows it wrote, added
		## or removed, each with its row before the turn's first write of it,
		## or `Rewritten`. A move changes no row and is not named here; the
		## order's changes are (`relocated`, `inverse`).
		changes : OrderedTable(k, v) -> [Keyed(Dict(k, [Absent, Was(v)])), Rewritten]
		changes = |ordered| ordered.table.changes()

		## The writes that undo the last writing turn, rows and order alike:
		## the turn's order changes undone from the last to the first, then
		## each written row put back as it was.
		inverse : OrderedTable(k, v) -> Try(List(Write(k, v)), [Rewritten])
		inverse = |ordered| match (ordered.log, TableCore.entry_changes(ordered.table)) {
			(Steps(steps), Keyed(record)) => {
				var $undo = List.with_capacity(steps.len() + record.len())
				var $i = steps.len()
				while $i > 0 {
					$i = $i - 1
					$undo = match steps.get($i) {
						Ok(Inserted(key)) => $undo.append(Remove(key))
						Ok(Removed(key, row, after)) => $undo.append(Put(key, row, as_place(after)))
						Ok(Moved(key, after)) => $undo.append(Move(key, as_place(after)))
						Err(_) => crash "internal: OrderedTable.inverse: step index"
					}
				}
				undo_order = $undo
				Ok(
					record.fold(
						undo_order,
						|acc, key, before| match before {
							Was({ row, .. }) => acc.append(Put(key, row, Last))
							Absent => acc
						},
					),
				)
			}
			_ => Err(Rewritten)
		}

		## Apply writes in list order, recording each.
		apply : OrderedTable(k, v), List(Write(k, v)) -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		apply = |ordered, writes| {
			var $table = ordered
			for write in writes {
				$table = match write {
					Put(key, row, place) => $table.put_at(key, row, place)
					Move(key, place) => $table.move(key, place)
					Remove(key) => $table.remove(key)
				}
			}
			$table
		}
	}

	## For the engine and its tests: `from_list` with chunks of at most
	## `limit` keys.
	from_list_limit : List({ key : k, row : v }), U64 -> Try(OrderedTable(k, v), [DuplicateKey(k)])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	from_list_limit = |entries, limit| match Table.from_list(entries) {
		Ok(table) => Ok({ table, seq: PosSeq.from_list(entries.map(|e| e.key), limit), log: Steps([]) })
		Err(DuplicateKey(key)) => Err(DuplicateKey(key))
	}

	## For the engine: the keys the last writing turn inserted, removed or
	## moved, in the order it did (a key may repeat); none for a turn that
	## changed only rows, or whose changes of the order were dropped, which
	## `changes` calls `Rewritten`.
	relocated : OrderedTable(k, v) -> List(k)
	relocated = |ordered| match ordered.log {
		Steps(steps) =>
			steps.map(
				|step| match step {
					Inserted(key) => key
					Removed(key, _, _) => key
					Moved(key, _) => key
				},
			)
		Began(_) | Lost => []
	}

	## For the engine: whether the last writing turn changed the order of the
	## keys. Costs a few lookups for each change of the order (`kept_order`),
	## and after so many changes that they were dropped, or another table, a
	## pass over the keys to the first that differs. It says yes, without
	## knowing, for a table that a write put in the place of another.
	reordered : OrderedTable(k, v) -> Bool
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	reordered = |ordered| match ordered.log {
		Steps(steps) => !kept_order(steps, ordered.seq)
		Began(start) => !start.same_keys(ordered.seq)
		Lost => True
	}

	## For the engine: the keys of the `count` rows from position `start`.
	slice_keys : OrderedTable(k, v), { start : U64, count : U64 } -> List(k)
	slice_keys = |ordered, window| ordered.seq.slice(window)

	## For the engine: the keys in the order's chunk at `place`
	## (`PosSeq.keys_in_chunk`).
	keys_in_chunk : OrderedTable(k, v), U64 -> List(k)
	keys_in_chunk = |ordered, place| ordered.seq.keys_in_chunk(place)

	## For the engine: the keys at each of `windows` (`PosSeq.keys_at`).
	keys_at : OrderedTable(k, v), List({ start : U64, count : U64 }) -> { keys : List(List(k)), passed : U64 }
	keys_at = |ordered, windows| ordered.seq.keys_at(windows)

	## For the engine: whether `a` comes before, at or after `b`, both held.
	compare_order : OrderedTable(k, v), k, k -> [Before, Same, After]
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	compare_order = |ordered, a, b| ordered.seq.compare_order(a, b)

	## The number of chunks of the order.
	chunk_count : OrderedTable(k, v) -> U64
	chunk_count = |ordered| ordered.seq.chunk_count()

	## For tests: what breaks the table's invariants, or "": the order's own
	## (`PosSeq.check`), and the order holding exactly the rows' keys.
	check : OrderedTable(k, v) -> Str
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	check = |ordered| {
		{ table, seq, .. } = ordered
		structure = seq.check()
		if !structure.is_empty() {
			structure
		} else if seq.len() != table.len() {
			"the order holds ${seq.len().to_str()} keys and the rows ${table.len().to_str()}"
		} else if seq.to_list().any(|key| !table.contains(key)) {
			"the order holds a key the rows do not"
		} else {
			""
		}
	}

	## For the engine: how many writes the table has taken (see TableCore).
	version : OrderedTable(k, v) -> U64
	version = |ordered| TableCore.version(ordered.table)

	## For the engine: the version at the last clear (see TableCore).
	changes_start : OrderedTable(k, v) -> U64
	changes_start = |ordered| TableCore.changes_start(ordered.table)

	## For the engine: forget recorded writes of rows and order.
	clear_changes : OrderedTable(k, v) -> OrderedTable(k, v)
	clear_changes = |ordered| match ordered {
		{ table, seq, log } => { table: TableCore.clear_changes(table), seq, log: cleared(log) }
	}

	## For the engine: start recording a turn once, before its first modifier.
	begin_changes : OrderedTable(k, v) -> OrderedTable(k, v)
	begin_changes = |ordered| match ordered {
		{ table, seq, log } =>
			if TableCore.is_ready(table) {
				{ table: TableCore.begin_changes(table), seq, log: cleared(log) }
			} else {
				{ table, seq, log }
			}
	}

	## For the engine: rearm the next write, keeping what changes and
	## inverse observe.
	finish_changes : OrderedTable(k, v) -> OrderedTable(k, v)
	finish_changes = |ordered| match ordered {
		{ table, seq, log } => { table: TableCore.finish_changes(table), seq, log }
	}

	## For the engine: see `TableCore.watch`.
	watch : OrderedTable(k, v) -> OrderedTable(k, v)
	watch = |ordered| match ordered {
		{ table, seq, log } => { table: TableCore.watch(table), seq, log }
	}

	## For the engine: see `TableCore.followed`.
	followed : OrderedTable(k, v), Bool -> OrderedTable(k, v)
	followed = |ordered, selected| match ordered {
		{ table, seq, log } => { table: TableCore.followed(table, selected), seq, log }
	}

	## For the engine: the rows without their order, which a selection of them
	## doesn't depend on.
	rows_of : OrderedTable(k, v) -> Table(k, v)
	rows_of = |ordered| ordered.table

	## For the settle check: whether the root closed the writing turn.
	is_ready : OrderedTable(k, v) -> Bool
	is_ready = |ordered| TableCore.is_ready(ordered.table)

	## For the engine: the table as cell `id` of its store holds it.
	with_id : OrderedTable(k, v), U64 -> OrderedTable(k, v)
	with_id = |ordered, id| match ordered {
		{ table, seq, log } => { table: TableCore.with_id(table, id), seq, log }
	}

	## For the engine: read a row, falling back to a keyed removal's earlier
	## row in the turn's changes (see TableCore.read_or_was).
	read_or_was : OrderedTable(k, v), k -> Try(v, [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	read_or_was = |ordered, key| TableCore.read_or_was(ordered.table, key)

	## For the engine: a held key's lifetime stamp (see TableCore.stamp_of).
	stamp_of : OrderedTable(k, v), k -> Try(TableCore.Stamp, [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	stamp_of = |ordered, key| TableCore.stamp_of(ordered.table, key)

	## For the engine: the lifetime stamp a disposed row belonged to (see
	## TableCore.orphan_stamp).
	orphan_stamp : OrderedTable(k, v), k -> Try(TableCore.Stamp, [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	orphan_stamp = |ordered, key| TableCore.orphan_stamp(ordered.table, key)

	## For the engine: expose the retained change record without copying.
	entry_changes : OrderedTable(k, v) -> [Keyed(Dict(k, [Absent, Was(TableCore.Entry(v))])), Rewritten]
	entry_changes = |ordered| TableCore.entry_changes(ordered.table)

	## For the engine: what a cell notes before its modifier (see TableCore).
	mark : OrderedTable(k, v) -> TableCore.Mark
	mark = |ordered| TableCore.mark(ordered.table)

	## For the engine: what a cell stores after a write of it (see
	## `TableCore.kept`). A table stored as a whole rewrite drops its order
	## changes with its rows'.
	kept : OrderedTable(k, v), TableCore.Mark -> OrderedTable(k, v)
	kept = |ordered, before| match ordered {
		{ table, seq, log } =>
			match TableCore.judge(table, before) {
				{ table: judged, how: Own } => { table: judged, seq, log }
				{ table: judged, how: Rewritten } => { table: judged, seq, log: Lost }
			}
	}
}

## The chunk size of an ordered table's order.
default_limit : U64
default_limit = 512

## Order changes past this many per row of the table, beyond the floor,
## collapse the turn to a whole rewrite: its log is then bounded by the
## table's size, as a table's changes are by its keys.
log_ratio : U64
log_ratio = 8

log_floor : U64
log_floor = 64

## The row of a key the order holds.
row_of : Table(k, v), k -> v where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
row_of = |table, key| table.get(key) ?? crash "internal: OrderedTable: the order holds a key the rows do not"

## Whether the anchor of `place` is held (`First` and `Last` need none).
anchored : PosSeq(k), [First, Last, Before(k), After(k)] -> Bool
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
anchored = |seq, place| match place {
	First => True
	Last => True
	Before(anchor) => seq.contains(anchor)
	After(anchor) => seq.contains(anchor)
}

## Whether `place` is anchored at `key` itself.
names : [First, Last, Before(k), After(k)], k -> Bool where [k.is_eq : k, k -> Bool]
names = |place, key| match place {
	Before(anchor) => anchor == key
	After(anchor) => anchor == key
	_ => False
}

## Whether moving a key with these neighbours to `place` leaves it where it is.
stays : { before : Try(k, [First]), after : Try(k, [Last]) }, [First, Last, Before(k), After(k)] -> Bool
	where [k.is_eq : k, k -> Bool]
stays = |{ before, after }, place| match place {
	First => before.is_err()
	Last => after.is_err()
	Before(anchor) => after == Ok(anchor)
	After(anchor) => before == Ok(anchor)
}

## Where a key with these neighbours sits: before the key after it, or last.
was_before : { before : Try(k, [First]), after : Try(k, [Last]) } -> [Before(k), Last]
was_before = |{ after, .. }| match after {
	Ok(next) => Before(next)
	Err(Last) => Last
}

as_place : [Before(k), Last] -> [First, Last, Before(k), After(k)]
as_place = |after| match after {
	Before(next) => Before(next)
	Last => Last
}

logged : OrderedTableCore.Log(k, v), Step(k, v) -> OrderedTableCore.Log(k, v)
logged = |log, step| match log {
	Steps(steps) => Steps(steps.append(step))
	Began(start) => Began(start)
	Lost => Lost
}

cleared : OrderedTableCore.Log(k, v) -> OrderedTableCore.Log(k, v)
cleared = |log| match log {
	Steps(steps) => if (steps.is_empty()) Steps(steps) else Steps([])
	Began(_) | Lost => Steps([])
}

## The order that `steps` changed into `seq`.
rewound : List(Step(k, v)), PosSeq(k) -> PosSeq(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
rewound = |steps, seq| {
	var $seq = seq
	var $i = steps.len()
	while $i > 0 {
		$i = $i - 1
		$seq = match steps.get($i) {
			Ok(Inserted(key)) => $seq.remove(key)
			Ok(Removed(key, _, after)) => $seq.insert(key, as_place(after))
			Ok(Moved(key, after)) => $seq.move(key, as_place(after))
			Err(_) => crash "internal: OrderedTable.rewound: step index"
		}
	}
	$seq
}

## Whether the changes that left `seq` put every key back where it was.
##
## The keys must be the same ones. Then the changes are undone from the last
## to the first, on the neighbours of the keys near them alone, and the order
## is the old one exactly when every key follows the key it followed. The
## sequence itself is only read.
##
## The two dictionaries hold the neighbours that differ from those in `seq`.
## They are variables of this loop, because in a build that is not
## specialized a function that takes and returns them copies them.
kept_order : List(Step(k, v)), PosSeq(k) -> Bool
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
kept_order = |steps, seq| {
	if steps.is_empty() {
		return True
	}
	# A write that changes nothing is not a step.
	if steps.len() == 1 or !same_members(steps, seq) {
		return False
	}
	var $before = Dict.empty()
	var $after = Dict.empty()
	var $last = match seq.last() {
		Ok(key) => Ok(key)
		Err(Empty) => Err(First)
	}
	var $i = steps.len()
	while $i > 0 {
		$i = $i - 1
		(key, leaves, comes) = match steps.get($i) {
			Ok(Inserted(put)) => (put, True, Stays)
			Ok(Removed(taken, _, place)) => (taken, False, To(place))
			Ok(Moved(moved, place)) => (moved, True, To(place))
			Err(_) => crash "internal: OrderedTable.kept_order: step index"
		}
		if leaves {
			# The keys around it meet.
			previous = follows_now($before, seq, key)
			next = precedes_now($after, seq, key)
			match next {
				Ok(following) => {
					$before = $before.insert(following, previous)
				}
				Err(Last) => {
					$last = previous
				}
			}
			match previous {
				Ok(behind) => {
					$after = $after.insert(behind, next)
				}
				Err(First) => {}
			}
		}
		match comes {
			To(Before(following)) => {
				previous = follows_now($before, seq, following)
				$before = $before.insert(key, previous)
				$before = $before.insert(following, Ok(key))
				$after = $after.insert(key, Ok(following))
				match previous {
					Ok(behind) => {
						$after = $after.insert(behind, Ok(key))
					}
					Err(First) => {}
				}
			}
			To(Last) => {
				previous = $last
				$before = $before.insert(key, previous)
				$after = $after.insert(key, Err(Last))
				match previous {
					Ok(behind) => {
						$after = $after.insert(behind, Ok(key))
					}
					Err(First) => {}
				}
				$last = Ok(key)
			}
			Stays => {}
		}
	}
	for (key, was) in $before.to_list() {
		match seq.neighbours(key) {
			Ok({ before: now, .. }) => if now != was {
				return False
			}
			Err(Missing) => {}
		}
	}
	True
}

## Whether the changes that left `seq` took out every key they put in, and
## put back every key they took out.
same_members : List(Step(k, v)), PosSeq(k) -> Bool
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
same_members = |steps, seq| {
	var $seen = Set.empty()
	for step in steps {
		(key, there) = match step {
			Inserted(put) => (put, False)
			Removed(taken, _, _) => (taken, True)
			Moved(moved, _) => (moved, True)
		}
		if !$seen.contains(key) {
			$seen = $seen.insert(key)
			if seq.contains(key) != there {
				return False
			}
		}
	}
	True
}

## The key that `key` follows at this step, and below the one it precedes.
follows_now : Dict(k, Try(k, [First])), PosSeq(k), k -> Try(k, [First])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
follows_now = |before, seq, key| match before.get(key) {
	Ok(found) => found
	Err(_) => match seq.neighbours(key) {
		Ok(around) => around.before
		Err(Missing) => crash "internal: OrderedTable.kept_order: a key with no place"
	}
}

precedes_now : Dict(k, Try(k, [Last])), PosSeq(k), k -> Try(k, [Last])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
precedes_now = |after, seq, key| match after.get(key) {
	Ok(found) => found
	Err(_) => match seq.neighbours(key) {
		Ok(around) => around.after
		Err(Missing) => crash "internal: OrderedTable.kept_order: a key with no place"
	}
}

## Collapse a turn whose order changes outgrow their bound to a whole
## rewrite, and keep the order it began with. Copies the keys, once a turn.
bounded : OrderedTable(k, v) -> OrderedTable(k, v)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
bounded = |ordered| match ordered {
	{ table, seq, log: Steps(steps) } =>
		if steps.len() * log_ratio > seq.len() + log_floor {
			{ table: TableCore.forget(table), seq, log: Began(rewound(steps, seq)) }
		} else {
			{ table, seq, log: Steps(steps) }
		}
	{ table, seq, log } => { table, seq, log }
}

## Every order change of one turn is undone by its inverse: rows and order
## both come back, even when an anchor was itself moved or removed later in
## the turn, and no-op writes record nothing.
expect {
	start = OrderedTableCore.from_list_limit([{ key: 1.U64, row: "a" }, { key: 2, row: "b" }, { key: 3, row: "c" }, { key: 4, row: "d" }, { key: 5, row: "e" }], 4)?
	armed = OrderedTableCore.begin_changes(start)
	noops = armed.move(2, After(1)).move(1, First).move(5, Last).move(3, Before(3)).move(9, First).move(3, Before(9)).insert_at(2, "x", Last).insert_at(7, "x", After(9)).remove(9).replace(9, "z")
	wrote = armed
		.move(5, First)
		.insert_at(6, "f", Before(2))
		.update(2, |row| "${row}!")
		.remove(3)
		.move(2, Last)
		.remove(4)
		.put_at(1, "A", First)
		.move(6, Before(1))
	undone = match wrote.inverse() {
		Ok(writes) => wrote.apply(writes)
		Err(Rewritten) => wrote
	}
	actual =
		\\noops: ${Str.inspect(OrderedTableCore.version(noops))} ${Str.inspect(noops.to_list() == armed.to_list())}
		\\wrote: ${Str.inspect(wrote.to_list())}
		\\undone: ${Str.inspect(undone.to_list())}
		\\check: ${Str.inspect(OrderedTableCore.check(undone))}
		\\relocated: ${Str.inspect(OrderedTableCore.relocated(wrote))}
	expected =
		\\noops: 0 True
		\\wrote: [{ key: 5, row: "e" }, { key: 6, row: "f" }, { key: 1, row: "A" }, { key: 2, row: "b!" }]
		\\undone: [{ key: 1, row: "a" }, { key: 2, row: "b" }, { key: 3, row: "c" }, { key: 4, row: "d" }, { key: 5, row: "e" }]
		\\check: ""
		\\relocated: [5, 6, 3, 2, 4, 6]
	actual == expected
}

## A turn whose order changes outgrow the bound is a whole rewrite.
expect {
	start = OrderedTableCore.begin_changes(OrderedTableCore.from_list_limit([{ key: 1.U64, row: {} }, { key: 2, row: {} }], 4)?)
	var $churn = start
	var $i = 0.U64
	while $i < 40 {
		$churn = if ($i % 2 == 0) $churn.move(1, Last) else $churn.move(2, Last)
		$i = $i + 1
	}
	churn = $churn
	(churn.inverse().is_err(), churn.changes() == Rewritten, OrderedTableCore.version(churn)) == (Bool.True, Bool.True, 40)
}

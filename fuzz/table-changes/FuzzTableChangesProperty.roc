import star.Fuzz
import star.Star
import engine.Core
import engine.TableCore exposing [Table]
import engine.View
import star.Model

## A table's changes, held to a model of what they must say: bytes decode
## into a session of pure turns (`Store.after`) over one store of two table
## cells, `rows` and `spare`, and after every turn each cell's table must say
## exactly how it differs from the rows its last writing turn began with.
##
## A session keeps up to four `Store` values, and each turn takes one of them
## up again, so histories branch: two values of one store share their cells'
## identities and can reach one write count with different rows. A turn is
## one to three writes, in order:
## - keyed operations on the table the modifier was handed (`insert`, `put`,
##   `replace`, `update`, `remove`), `update_all`, an undo of the turn so far
##   (`apply` of the table's own `inverse`) and an undo of the base value's
##   last writing turn (its `inverse`, read before the turn);
## - the same operations after the modifier ignores its argument and starts
##   from another table: a copy of `rows` read from any kept value (an older
##   one, the base itself, one of another history), a copy of `spare` (another
##   cell's identity) or a new table from `from_list`;
## - keyed writes of `spare`, which leave `rows`' changes as they were.
##
## The model holds rows as a sorted list and, for each cell, the rows its last
## writing turn began with and the keys it wrote, or that it rewrote the table
## whole. It never asks the table. After every turn, for both cells of the new
## value:
## - the rows are the model's;
## - the changes are a whole rewrite exactly when a write of the turn left a
##   table other than the one its modifier was handed, or replaced every row;
##   otherwise they name exactly the keys the turn wrote, each with its row (or
##   absence) when the turn began, and nothing else;
## - `inverse`, applied to the table, gives the rows the turn began with;
## - the table is rearmed for its next writing turn, and a count equal to the
##   changes' start means the table holds the rows its turn began with;
## - a view of the base value's table, brought up to date with the new one by
##   `View.follow`, holds the ordered keys of a view built from scratch: a
##   count can never make a changed table look unchanged.
## The session frees everything it allocated.
##
## Under `roc test` the same turns run as a `Model.Machine` over a small
## world (`small_machine`): every session of three turns drawn from a menu
## of keyed writes, undos, whole rewrites, copies and new tables, branching
## from either of two kept values, keeps every rule. Each defect the table's
## design rules out (a change keeping the latest row rather than the first,
## changes not cleared when a writing turn begins, `kept` judging a table by
## its identity, its start or both without its phase) breaks a rule there
## within two turns.

# ------------------------------------------------------------------ steps

## A keyed operation, `update_all` (`All`), an undo of the turn so far
## (`Undo`) or an undo of the base value's last writing turn (`UndoLast`).
Op : [Insert(U64, U64), Put(U64, U64), Replace(U64, U64), Update(U64), Remove(U64), All, Undo, UndoLast]

## The table a write of `rows` starts from: the one its modifier was handed,
## a copy of `rows` or of `spare` read from the kept value at that index, or
## a new table of the rows `fresh_rows` gives.
Source : [Arg, Copy(U64), Other(U64), Fresh(U64)]

## One write of a turn: one modifier of a cell.
Write : [Rows(Source, List(Op)), Spare(List(Op))]

## One pure turn: which kept value it starts from, its writes, and whether
## its result is kept beside the others or in the base's place.
Step : { base : U64, writes : List(Write), push : Bool }

## Keys and rows are small, so sessions write one key twice and histories
## meet at one count with different rows.
key_space : U64
key_space = 6

row_space : U64
row_space = 4

held_limit : U64
held_limit = 4

## What `update` and `update_all` do to a row.
bump : U64 -> U64
bump = |row| (row + 1) % row_space

## The rows `Fresh(seed)` stands for: the keys below five whose bit `seed`
## sets.
fresh_rows : U64 -> List((U64, U64))
fresh_rows = |seed| [(0, 1), (1, 2), (2, 4), (3, 8), (4, 16)].keep_if(|(_, bit)| (seed // bit) % 2 == 1).map(|(key, _)| (key, (seed + key) % row_space))

first_rows : List((U64, U64))
first_rows = [(0, 0), (1, 1)]

first_spare : List((U64, U64))
first_spare = [(1, 0), (2, 1)]

# ------------------------------------------------------------- the codec

## Read the steps the bytes hold; a step cut short by the end is dropped.
steps_of : List(U8) -> List(Step)
steps_of = |bytes| {
	var $at = 0
	var $out = []
	var $more = Bool.True
	while $more {
		match step_at(bytes, $at) {
			Ok({ step, next }) => {
				$out = $out.append(step)
				$at = next
			}
			Err(End) => {
				$more = Bool.False
			}
		}
	}
	$out
}

byte : List(U8), U64 -> Try(U64, [End])
byte = |bytes, at| match bytes.get(at) {
	Ok(b) => Ok(b.to_u64())
	Err(_) => Err(End)
}

step_at : List(U8), U64 -> Try({ step : Step, next : U64 }, [End])
step_at = |bytes, at| {
	head = byte(bytes, at)?
	count = (head // 4) % 4
	var $next = at + 1
	var $writes = []
	var $i = 0
	while $i < count {
		{ write, next } = write_at(bytes, $next)?
		$writes = $writes.append(write)
		$next = next
		$i = $i + 1
	}
	Ok({ step: { base: head % 4, writes: $writes, push: (head // 16) % 2 == 1 }, next: $next })
}

write_at : List(U8), U64 -> Try({ write : Write, next : U64 }, [End])
write_at = |bytes, at| {
	kind = byte(bytes, at)?
	{ ops, next } = ops_at(bytes, at + 1)?
	sub = kind // 8
	write = match kind % 8 {
		1 => Rows(Copy(sub % held_limit), ops)
		2 => Rows(Other(sub % held_limit), ops)
		3 => Rows(Fresh(sub), ops)
		4 => Spare(ops)
		_ => Rows(Arg, ops)
	}
	Ok({ write, next })
}

ops_at : List(U8), U64 -> Try({ ops : List(Op), next : U64 }, [End])
ops_at = |bytes, at| {
	count = byte(bytes, at)? % 4
	var $next = at + 1
	var $ops = []
	var $i = 0
	while $i < count {
		kind = byte(bytes, $next)?
		arg = byte(bytes, $next + 1)?
		key = arg % key_space
		row = (arg // key_space) % row_space
		op = match kind % 8 {
			0 => Insert(key, row)
			1 => Put(key, row)
			2 => Replace(key, row)
			3 => Update(key)
			4 => Remove(key)
			5 => All
			6 => Undo
			_ => UndoLast
		}
		$ops = $ops.append(op)
		$next = $next + 2
		$i = $i + 1
	}
	Ok({ ops: $ops, next: $next })
}

## The bytes a session is written as: what `steps_of` reads back.
bytes_of : List(Step) -> List(U8)
bytes_of = |steps| steps.fold([], |out, step| step_bytes(out, step))

step_bytes : List(U8), Step -> List(U8)
step_bytes = |out, { base, writes, push }| {
	head = base + 4 * writes.len() + (if (push) 16 else 0)
	writes.fold(out.append(head.to_u8_wrap()), |acc, write| write_bytes(acc, write))
}

write_bytes : List(U8), Write -> List(U8)
write_bytes = |out, write| {
	(kind, ops) = match write {
		Rows(Arg, os) => (0, os)
		Rows(Copy(i), os) => (1 + 8 * i, os)
		Rows(Other(i), os) => (2 + 8 * i, os)
		Rows(Fresh(seed), os) => (3 + 8 * seed, os)
		Spare(os) => (4, os)
	}
	ops.fold(out.append(kind.to_u8_wrap()).append(ops.len().to_u8_wrap()), |acc, op| op_bytes(acc, op))
}

op_bytes : List(U8), Op -> List(U8)
op_bytes = |out, op| {
	arg = |key, row| (key + key_space * row).to_u8_wrap()
	(kind, a) = match op {
		Insert(k, r) => (0, arg(k, r))
		Put(k, r) => (1, arg(k, r))
		Replace(k, r) => (2, arg(k, r))
		Update(k) => (3, arg(k, 0))
		Remove(k) => (4, arg(k, 0))
		All => (5, 0)
		Undo => (6, 0)
		UndoLast => (7, 0)
	}
	out.append(kind).append(a)
}

# --------------------------------------------------------------- the model

## One row in the model with its monotonic table entry serial (`Exact` when
## deterministic, or `FreshAfter(lo)` when an unordered multi-key inverse
## re-inserted two or more removed keys in dictionary order).
Serial : [Exact(U64), FreshAfter(U64)]

Entry : { key : U64, row : U64, serial : Serial }

## What the model knows of a cell's last writing turn: the entries it began
## with and the keys it wrote, or that it updated all rows (`UpdatedAll`,
## preserving epoch) or replaced the table whole (`Replaced`, bumping epoch).
Last : [Keyed(List(Entry), List(U64)), UpdatedAll, Replaced]

## One cell as the model holds it, including monotonic entry serials, the
## turn's starting serial watermark, and rewrite epoch.
Held : { rows : List(Entry), next_serial : U64, start_serial : U64, epoch : U64, last : Last }

## A cell's rows within a turn: the entries the turn began with, its next
## entry serial, its starting serial watermark, its rewrite epoch, the keys it
## has written and its rewrite kind.
Turn : { rows : List(Entry), began : List(Entry), next_serial : U64, start_serial : U64, epoch : U64, whole : [Keyed, UpdatedAll, Replaced], written : List(U64) }

serialised : List((U64, U64)) -> { rows : List(Entry), next_serial : U64 }
serialised = |pairs| {
	var $entries = List.with_capacity(pairs.len())
	var $serial = 0.U64
	for (key, row) in pairs {
		$entries = $entries.append({ key, row, serial: Exact($serial) })
		$serial = $serial + 1
	}
	{ rows: $entries.sort_with(by_entry_key), next_serial: $serial }
}

by_entry_key : Entry, Entry -> [Before, Same, After]
by_entry_key = |a, b| if (a.key < b.key) Before else if (a.key > b.key) After else Same

pairs_of : List(Entry) -> List((U64, U64))
pairs_of = |entries| entries.map(|e| (e.key, e.row))

eget : List(Entry), U64 -> Try(Entry, [Missing])
eget = |rows, key| match rows.find_first(|e| e.key == key) {
	Ok(entry) => Ok(entry)
	Err(_) => Err(Missing)
}

rget : List(Entry), U64 -> Try(U64, [Missing])
rget = |rows, key| match eget(rows, key) {
	Ok(entry) => Ok(entry.row)
	Err(Missing) => Err(Missing)
}

by_key : (U64, U64), (U64, U64) -> [Before, Same, After]
by_key = |(a, _), (b, _)| if (a < b) Before else if (a > b) After else Same

eset : List(Entry), U64, U64, Try(U64, [Missing]) -> { rows : List(Entry), next_serial : U64 }
eset = |rows, next_serial, key, after| {
	existing = eget(rows, key)
	without = rows.drop_if(|e| e.key == key)
	match after {
		Ok(row) =>
			match existing {
				Ok(old) => { rows: without.append({ key, row, serial: old.serial }).sort_with(by_entry_key), next_serial }
				Err(Missing) => { rows: without.append({ key, row, serial: Exact(next_serial) }).sort_with(by_entry_key), next_serial: next_serial + 1 }
			}
		Err(Missing) => { rows: without, next_serial }
	}
}

sorted_keys : List(U64) -> List(U64)
sorted_keys = |keys| keys.sort_with(|a, b| if (a < b) Before else if (a > b) After else Same)

note : Turn, U64, Try(U64, [Missing]) -> Turn
note = |t, key, after| {
	written = if (t.written.contains(key)) t.written else sorted_keys(t.written.append(key))
	{ rows, next_serial } = eset(t.rows, t.next_serial, key, after)
	{ ..t, rows, next_serial, written }
}

## Replay a list of inverse writes whose dictionary iteration order is
## unspecified: if two or more writes re-insert currently absent keys, mark
## those fresh serials `FreshAfter(t.next_serial)` rather than assuming order.
apply_unordered_undo : Turn, List(Op) -> Turn
apply_unordered_undo = |t, ops| {
	base_serial = t.next_serial
	reinserted = ops.keep_if(
		|op| match op {
			Put(k, _) => rget(t.rows, k).is_err()
			_ => Bool.False
		},
	)
	after = ops.fold(t, |acc, o| model_op(acc, o, []))
	if reinserted.len() <= 1 {
		after
	} else {
		rows = after.rows.map(
			|entry| match entry.serial {
				Exact(s) if s >= base_serial => { ..entry, serial: FreshAfter(base_serial) }
				_ => entry
			},
		)
		{ ..after, rows }
	}
}

## The undo of the base value's last writing turn, as the operations its
## inverse holds: one per key it wrote.
last_undo : Last -> List(Op)
last_undo = |last| match last {
	Keyed(began, written) => written.map(
		|key| match rget(began, key) {
			Ok(row) => Put(key, row)
			Err(Missing) => Remove(key)
		},
	)
	UpdatedAll | Replaced => []
}

model_op : Turn, Op, List(Op) -> Turn
model_op = |t, op, undo_last| {
	present = |key| rget(t.rows, key).is_ok()
	match op {
		Insert(k, r) => if (present(k)) t else note(t, k, Ok(r))
		Put(k, r) => note(t, k, Ok(r))
		Replace(k, r) => if (present(k)) note(t, k, Ok(r)) else t
		Update(k) => match rget(t.rows, k) {
			Ok(r) => note(t, k, Ok(bump(r)))
			Err(Missing) => t
		}
		Remove(k) => if (present(k)) note(t, k, Err(Missing)) else t
		All => { ..t, rows: t.rows.map(|e| { ..e, row: bump(e.row) }), whole: if (t.whole == Replaced) Replaced else UpdatedAll }
		Undo =>
			if t.whole != Keyed {
				t
			} else {
				ops = t.written.map(
					|key| match rget(t.began, key) {
						Ok(row) => Put(key, row)
						Err(Missing) => Remove(key)
					},
				)
				apply_unordered_undo(t, ops)
			}
		UndoLast => apply_unordered_undo(t, undo_last)
	}
}

## One model value: both cells.
Expected : { rows : Held, spare : Held }

model_start : Expected
model_start = {
	r = serialised(first_rows)
	s = serialised(first_spare)
	{
		rows: { rows: r.rows, next_serial: r.next_serial, start_serial: r.next_serial, epoch: 0, last: Keyed(r.rows, []) },
		spare: { rows: s.rows, next_serial: s.next_serial, start_serial: s.next_serial, epoch: 0, last: Keyed(s.rows, []) },
	}
}

## The model after one turn from `base`, with `kept` the model values the
## turn's copies read from.
model_turn : Expected, List(Expected), List(Write) -> Expected
model_turn = |base, kept, writes| {
	pick = |i| kept.get(i % kept.len()) ?? crash "table-changes: no kept value"
	start = |held| { rows: held.rows, began: held.rows, next_serial: held.next_serial, start_serial: held.next_serial, epoch: held.epoch, whole: Keyed, written: [] }
	# A copy carries its own last writing turn's changes, which its
	# operations and an undo inside the modifier read until the cell stores
	# it, as a whole replacement (`Replaced`, incrementing epoch).
	copied = |held| match held.last {
		Keyed(began, written) => { rows: held.rows, began, next_serial: held.next_serial, start_serial: held.next_serial, epoch: held.epoch, whole: Keyed, written }
		UpdatedAll => { rows: held.rows, began: held.rows, next_serial: held.next_serial, start_serial: held.next_serial, epoch: held.epoch, whole: UpdatedAll, written: [] }
		Replaced => { rows: held.rows, began: held.rows, next_serial: held.next_serial, start_serial: held.next_serial, epoch: held.epoch, whole: Replaced, written: [] }
	}
	undo_last = last_undo(base.rows.last)
	folded = writes.fold(
		{ rows: start(base.rows), spare: start(base.spare), wrote_rows: Bool.False, wrote_spare: Bool.False },
		|acc, write| match write {
			Rows(source, ops) => {
				run = |t| ops.fold(t, |u, op| model_op(u, op, undo_last))
				stored = |t| {
					ran = run(t)
					{ ..acc.rows, rows: ran.rows, next_serial: ran.next_serial, start_serial: ran.next_serial, epoch: acc.rows.epoch + 1, whole: Replaced }
				}
				rows = match source {
					Arg => run(acc.rows)
					Copy(i) => stored(copied(pick(i).rows))
					Other(i) => stored(copied(pick(i).spare))
					Fresh(seed) => {
						fresh = serialised(fresh_rows(seed))
						stored({ rows: fresh.rows, began: fresh.rows, next_serial: fresh.next_serial, start_serial: fresh.next_serial, epoch: 0, whole: Keyed, written: [] })
					}
				}
				{ ..acc, rows, wrote_rows: Bool.True }
			}
			Spare(ops) => { ..acc, spare: ops.fold(acc.spare, |t, op| model_op(t, op, last_undo(base.spare.last))), wrote_spare: Bool.True }
		},
	)
	close = |t, held, wrote|
		if wrote {
			last = match t.whole {
				Keyed => Keyed(t.began, t.written)
				UpdatedAll => UpdatedAll
				Replaced => Replaced
			}
			{ rows: t.rows, next_serial: t.next_serial, start_serial: t.start_serial, epoch: t.epoch, last }
		} else {
			held
		}
	{ rows: close(folded.rows, base.rows, folded.wrote_rows), spare: close(folded.spare, base.spare, folded.wrote_spare) }
}

# ------------------------------------------------------------- the subject

start_table : List((U64, U64)) -> Table(U64, U64)
start_table = |rows| Table.from_list(rows.map(|(key, row)| { key, row })) ?? crash "table-changes: a starting table repeats a key"

## The store every session starts from.
store = Core.store_of({}, { rows: Core.table(start_table(first_rows)), spare: Core.table(start_table(first_spare)) }.Core.Cells)

cells = store.cells()

run_op : Table(U64, U64), Op, List([Put(U64, U64), Remove(U64)]) -> Table(U64, U64)
run_op = |table, op, undo_last| match op {
	Insert(k, r) => table.insert(k, r)
	Put(k, r) => table.put(k, r)
	Replace(k, r) => table.replace(k, r)
	Update(k) => table.update(k, bump)
	Remove(k) => table.remove(k)
	All => table.update_all(|_, r| bump(r))
	Undo => match table.inverse() {
		Ok(writes) => table.apply(writes)
		Err(Rewritten) => table
	}
	UndoLast => table.apply(undo_last)
}

inverse_or_none : Table(U64, U64) -> List([Put(U64, U64), Remove(U64)])
inverse_or_none = |table| match table.inverse() {
	Ok(writes) => writes
	Err(Rewritten) => []
}

## The rows a table holds, sorted by key.
rows_of : Table(U64, U64) -> List((U64, U64))
rows_of = |table| table.to_list().map(|{ key, row }| (key, row)).sort_with(by_key)

# -------------------------------------------------------------- the checks

## A view of every row, by key, in chunks of four.
view_of : Table(U64, U64) -> View(U64, U64, U64)
view_of = |table| View.build(table, { query: { keep: |_, _| Bool.True, sort: |key, _| key }, window: { start: 0, count: 2 }, limit: 4, site: "table-changes" })

## Check monotonic entry serials, rewrite epoch and `read_or_was` across the
## full key space against the model cell.
check_identity : Str, Table(U64, U64), Held -> Try({}, Str)
check_identity = |name, table, held| {
	var $seen = Set.empty()
	var $k = 0.U64
	while $k < key_space {
		k = $k
		match (TableCore.serial_of(table, k), TableCore.stamp_of(table, k), eget(held.rows, k)) {
			(Ok(serial), Ok(stamp), Ok(entry)) => {
				if stamp.epoch != held.epoch or stamp.serial != serial {
					return Err("${name} key ${k.to_str()} stamp ${Str.inspect(stamp)}, expected epoch ${held.epoch.to_str()} serial ${serial.to_str()}")
				}
				if $seen.contains(serial) {
					return Err("${name} repeated entry serial ${serial.to_str()} at key ${k.to_str()}")
				}
				$seen = $seen.insert(serial)
				match entry.serial {
					Exact(want) => if serial != want {
						return Err("${name} key ${k.to_str()} serial ${serial.to_str()}, expected ${want.to_str()}")
					}
					FreshAfter(lo) => if serial < lo or serial >= held.next_serial {
						return Err("${name} key ${k.to_str()} serial ${serial.to_str()} outside [${lo.to_str()}, ${held.next_serial.to_str()})")
					}
				}
			}
			(Err(Missing), Err(Missing), Err(Missing)) => {}
			(got_s, _, want_e) => return Err("${name} key ${k.to_str()} serial_of ${Str.inspect(got_s)}, model ${Str.inspect(want_e)}")
		}
		want_read = match rget(held.rows, k) {
			Ok(row) => Ok(row)
			Err(Missing) =>
				match held.last {
					Keyed(began, written) if written.contains(k) => rget(began, k)
					_ => Err(Missing)
				}
		}
		if TableCore.read_or_was(table, k) != want_read {
			return Err("${name} key ${k.to_str()} read_or_was ${Str.inspect(TableCore.read_or_was(table, k))}, expected ${Str.inspect(want_read)}")
		}
		if TableCore.orphan_stamp(table, k) != TableCore.stamp_of(table, k) {
			return Err("${name} key ${k.to_str()} ready-phase orphan_stamp differs from stamp_of")
		}
		$k = $k + 1
	}
	Ok({})
}

## Replay the turn's writes on `rows` in `Writing` phase (before `finish_changes`)
## and verify `TableCore.orphan_stamp` for every key in `0..<key_space`.
check_orphan_writing : Table(U64, U64), List({ value : _, model : Expected }), List(Write), Held -> Try({}, Str)
check_orphan_writing = |base_rows, kept, writes, model_rows| {
	wrote_rows = writes.any(
		|write| match write {
			Rows(_, _) => Bool.True
			Spare(_) => Bool.False
		},
	)
	if !wrote_rows {
		return Ok({})
	}
	pick = |i| kept.get(i % kept.len()) ?? crash "table-changes: no kept value"
	undo_last = inverse_or_none(base_rows)
	var $cur = TableCore.begin_changes(base_rows)
	for write in writes {
		match write {
			Rows(source, ops) => {
				mark = TableCore.mark($cur)
				began = match source {
					Arg => $cur
					Copy(i) => pick(i).value.read(cells.rows)
					Other(i) => pick(i).value.read(cells.spare)
					Fresh(seed) => start_table(fresh_rows(seed))
				}
				after = ops.fold(began, |t, op| run_op(t, op, undo_last))
				$cur = TableCore.kept(after, mark)
			}
			Spare(_) => {}
		}
	}
	var $k = 0.U64
	while $k < key_space {
		k = $k
		got = TableCore.orphan_stamp($cur, k)
		want = match (model_rows.last, eget(model_rows.rows, k)) {
			(Replaced, _) => Err(Missing)
			(_, Err(Missing)) => Err(Missing)
			(_, Ok(entry)) => {
				preexisting = match entry.serial {
					Exact(s) => s < model_rows.start_serial
					FreshAfter(lo) => lo < model_rows.start_serial
				}
				if (preexisting) TableCore.stamp_of($cur, k) else Err(Missing)
			}
		}
		if got != want {
			return Err("rows key ${k.to_str()} writing-phase orphan_stamp ${Str.inspect(got)}, expected ${Str.inspect(want)}")
		}
		$k = $k + 1
	}
	Ok({})
}

## What a table must hold and say, against the model's cell.
check_cell : Str, Table(U64, U64), Held -> Try({}, Str)
check_cell = |name, table, held| {
	rows = rows_of(table)
	want_rows = pairs_of(held.rows)
	if rows != want_rows {
		return Err("${name} holds ${Str.inspect(rows)}, the model ${Str.inspect(want_rows)}")
	}
	if !TableCore.is_ready(table) {
		return Err("${name} was not rearmed when its writing turn ended")
	}
	check_identity(name, table, held)?
	version = TableCore.version(table)
	start = TableCore.changes_start(table)
	match (table.changes(), held.last) {
		(Rewritten, UpdatedAll) | (Rewritten, Replaced) =>
			if version <= start {
				Err("${name} was rewritten whole, but its count ${version.to_str()} is not past its start ${start.to_str()}")
			} else {
				Ok({})
			}
		(Rewritten, Keyed(_, written)) => Err("${name}'s changes say it was rewritten whole; its turn wrote the keys ${Str.inspect(written)} of the table its modifier was handed")
		(Keyed(record), UpdatedAll) | (Keyed(record), Replaced) => Err("${name}'s changes name the keys ${Str.inspect(sorted_keys(record.fold([], |acc, key, _| acc.append(key))))}; its turn left another table, or replaced every row, which is a whole rewrite")
		(Keyed(record), Keyed(began, written)) => {
			keys = sorted_keys(record.fold([], |acc, key, _| acc.append(key)))
			if keys != written {
				return Err("${name}'s changes name the keys ${Str.inspect(keys)}; its turn wrote ${Str.inspect(written)}")
			}
			wrong = record.fold([], |acc, key, before| acc.append((key, before))).keep_if(
				|(key, before)| match (before, rget(began, key)) {
					(Was(row), Ok(was)) => row != was
					(Absent, Err(Missing)) => Bool.False
					_ => Bool.True
				},
			)
			if !wrong.is_empty() {
				return Err("${name}'s changes give ${Str.inspect(wrong)}, but the turn began with ${Str.inspect(began)}")
			}
			undone = rows_of(table.apply(inverse_or_none(table)))
			if undone != pairs_of(began) {
				return Err("${name}'s inverse gives ${Str.inspect(undone)}; its turn began with ${Str.inspect(pairs_of(began))}")
			}
			if version == start and rows != pairs_of(began) {
				return Err("${name}'s count ${version.to_str()} equals its start, but it holds ${Str.inspect(rows)} and its turn began with ${Str.inspect(pairs_of(began))}")
			}
			Ok({})
		}
	}
}

## A view of the base value's table, brought up to date with the new one,
## holds what a view built from scratch holds.
check_follow : Str, Table(U64, U64), Table(U64, U64) -> Try({}, Str)
check_follow = |name, before, after| {
	followed = view_of(before).follow(after)
	keys = followed.view.keys()
	want = rows_of(after).map(|(key, _)| key)
	if keys != want {
		Err("${name}: a view followed to the new table (${Str.inspect(followed.how)}) holds ${Str.inspect(keys)}; the table holds ${Str.inspect(want)}")
	} else if followed.how == Unchanged and rows_of(before) != rows_of(after) {
		Err("${name}: follow found the table unchanged, but it went from ${Str.inspect(rows_of(before))} to ${Str.inspect(rows_of(after))}")
	} else {
		Ok({})
	}
}

## Every rule, for both cells of the value a turn left.
check_turn : Table(U64, U64), Table(U64, U64), Table(U64, U64), Table(U64, U64), Expected -> Try({}, Str)
check_turn = |rows_before, spare_before, rows, spare, model| {
	check_cell("rows", rows, model.rows)?
	check_cell("spare", spare, model.spare)?
	check_follow("rows", rows_before, rows)?
	check_follow("spare", spare_before, spare)
}

# ------------------------------------------------------------- the session

## One turn of a session from the values it keeps: the values after it, or
## the first rule the turn broke.
advance : List({ value : _, model : Expected }), Step -> Try(List({ value : _, model : Expected }), Str)
advance = |kept, step| {
	at = step.base % kept.len()
	base = kept.get(at) ?? crash "table-changes: no base"
	pick = |i| kept.get(i % kept.len()) ?? crash "table-changes: no kept value"
	undo_last = inverse_or_none(base.value.read(cells.rows))
	undo_spare = inverse_or_none(base.value.read(cells.spare))
	writes = step.writes.map(
		|write| match write {
			Rows(source, ops) => {
				from = match source {
					Arg => Err(Arg)
					Copy(i) => Ok(pick(i).value.read(cells.rows))
					Other(i) => Ok(pick(i).value.read(cells.spare))
					Fresh(seed) => Ok(start_table(fresh_rows(seed)))
				}
				cells.rows.update(
					|table| {
						began = match from {
							Ok(other) => other
							Err(Arg) => table
						}
						ops.fold(began, |t, op| run_op(t, op, undo_last))
					},
				)
			}
			Spare(ops) => cells.spare.update(|table| ops.fold(table, |t, op| run_op(t, op, undo_spare)))
		},
	)
	value = base.value.after(writes)
	model = model_turn(base.model, kept.map(|k| k.model), step.writes)
	check_turn(base.value.read(cells.rows), base.value.read(cells.spare), value.read(cells.rows), value.read(cells.spare), model)?
	check_orphan_writing(base.value.read(cells.rows), kept, step.writes, model.rows)?
	Ok(
		if step.push and kept.len() < held_limit {
			kept.append({ value, model })
		} else {
			kept.set(at, { value, model }) ?? crash "table-changes: no base"
		},
	)
}

## A session starts from the store and the model's start.
first_kept = [{ value: store, model: model_start }]

## Run one session; the first broken rule crashes with the step it broke at.
run_steps : List(Step) -> Tally
run_steps = |steps| {
	var $kept = first_kept
	var $n = 0
	var $tally = no_tally
	for step in steps {
		match advance($kept, step) {
			Ok(next) => {
				wrote = match next.get(if (next.len() > $kept.len()) next.len() - 1 else step.base % $kept.len()) {
					Ok({ value, .. }) => value.read(cells.rows).changes()
					Err(_) => crash "table-changes: the turn left no value"
				}
				(rewritten, keyed) = match wrote {
					Rewritten => (1, 0)
					Keyed(record) => (0, if (record.len() > 0) 1 else 0)
				}
				$tally = { turns: $tally.turns + 1, rewritten: $tally.rewritten + rewritten, keyed: $tally.keyed + keyed, held: next.len() }
				$kept = next
			}
			Err(problem) => crash "table-changes: at step ${$n.to_str()} (${Str.inspect(step)}): ${problem}"
		}
		$n = $n + 1
	}
	$tally
}

# ------------------------------------------------------- the small world

## What a search remembers a session by: everything a later turn and the
## rules can read of each kept value (each cell's rows, changes, count,
## start and phase) beside the model's. The tables themselves have no hash.
observed : { kept : List({ value : _, model : Expected }), broken : Try({}, Str) } -> Str
observed = |session| {
	cell = |table| (rows_of(table), changes_text(table), TableCore.version(table), TableCore.changes_start(table), TableCore.is_ready(table))
	Str.inspect((session.broken, session.kept.map(|k| (k.model, cell(k.value.read(cells.rows)), cell(k.value.read(cells.spare))))))
}

changes_text : Table(U64, U64) -> Str
changes_text = |table| match table.changes() {
	Rewritten => "rewritten"
	Keyed(record) => Str.inspect(record.fold([], |acc, key, before| acc.append((key, before))).sort_with(|(a, _), (b, _)| if (a < b) Before else if (a > b) After else Same))
}

## The small world's writes: each keyed operation on the table handed to
## the modifier, an undo of the turn so far and of the last writing turn,
## `update_all`, a write of nothing, a copy of either cell's table from a
## kept value, a new table, and a write of the other cell.
small_writes : List(List(Write))
small_writes = [
	[Rows(Arg, [Insert(2, 0)])],
	[Rows(Arg, [Put(0, 2)])],
	[Rows(Arg, [Replace(1, 3)])],
	[Rows(Arg, [Update(0)])],
	[Rows(Arg, [Remove(1)])],
	[Rows(Arg, [All])],
	[Rows(Arg, [UndoLast])],
	[Rows(Arg, [])],
	[Rows(Arg, [Put(0, 3)]), Rows(Arg, [Remove(0), Undo])],
	[Rows(Copy(0), [])],
	[Rows(Copy(1), [Put(0, 1)])],
	[Rows(Other(0), [])],
	[Rows(Fresh(3), [])],
	[Spare([Put(1, 2)])],
]

## A session as a machine: the values kept, and the first rule a turn
## broke, if one did. At most two values are kept, so a turn can branch
## from either.
small_machine : Model.Machine(_, Step)
small_machine = {
	init: { kept: first_kept, broken: Ok({}) },
	enabled: |session| {
		bases = if (session.kept.len() > 1) [0, 1] else [0]
		bases.join_map(|base| small_writes.join_map(|writes| [{ base, writes, push: Bool.False }].concat(if (session.kept.len() < 2) [{ base, writes, push: Bool.True }] else [])))
	},
	step: |session, step| match session.broken {
		Err(_) => session
		Ok(_) => match advance(session.kept, step) {
			Ok(kept) => { kept, broken: Ok({}) }
			Err(problem) => { ..session, broken: Err(problem) }
		}
	},
	rules: [
		Model.always("every turn leaves each cell's changes describing its turn", |session| session.broken.is_ok()),
		Model.sometimes("a cell is rewritten whole", |session| session.kept.any(|k| k.model.rows.last == UpdatedAll or k.model.rows.last == Replaced)),
		Model.sometimes("two histories are kept", |session| session.kept.len() == 2),
		Model.sometimes(
			"a turn writes one key twice",
			|session| session.kept.any(
				|k| match k.model.rows.last {
					Keyed(began, [0]) => pairs_of(k.model.rows.rows) != first_rows and pairs_of(began) == first_rows
					_ => Bool.False
				},
			),
		),
	],
}

## Every session of three turns of the small world keeps every rule.
expect {
	report = Model.explore(small_machine, { depth: 3, key: observed, verify: EveryStep })
	match report.verdict {
		Holds(_) => Bool.True
		_ => crash Model.explain(report)
	}
}

# ---------------------------------------------------------------- examples

w : List(Write) -> Step
w = |writes| { base: 0, writes, push: Bool.False }

## Keep the result beside the others.
kept_as : Step, U64 -> Step
kept_as = |step, base| { ..step, base, push: Bool.True }

## Two histories of one store reach one count with different rows, and a
## copy from one is handed to the other: the shortest trace the table model
## found against a `kept` that judged by identity and start alone.
branching_steps : List(Step)
branching_steps = [
	kept_as(w([Rows(Arg, [Insert(5, 0)])]), 0),
	kept_as(w([Rows(Arg, [])]), 1),
	kept_as(w([Rows(Arg, [Insert(5, 1)])]), 0),
	{ base: 3, writes: [Rows(Copy(2), [Put(5, 0)])], push: Bool.False },
]

## Keyed writes: one key twice in a turn, removes of absent keys, an undo of
## the turn so far, and an undo of the last writing turn.
keyed_steps : List(Step)
keyed_steps = [
	w([Rows(Arg, [Put(0, 2), Put(0, 3), Remove(1)]), Rows(Arg, [Insert(2, 0), Update(0)])]),
	w([Rows(Arg, [Replace(4, 1), Remove(4), Insert(0, 1)])]),
	w([Rows(Arg, [Put(3, 3), Undo, Put(5, 2)])]),
	w([Rows(Arg, [UndoLast])]),
	w([Spare([Put(4, 3)])]),
	w([Rows(Arg, [UndoLast, Update(2)])]),
]

## Whole rewrites: `update_all`, a new table, the other cell's table, and a
## copy of this one, each followed by keyed writes in the same turn, then an
## undo after a whole rewrite, which writes nothing.
whole_steps : List(Step)
whole_steps = [
	w([Rows(Arg, [Put(1, 2), All, Put(3, 0)])]),
	w([Rows(Fresh(13), [Insert(5, 1)])]),
	w([Rows(Other(0), [Remove(1)]), Rows(Arg, [Undo])]),
	kept_as(w([Rows(Arg, [Put(0, 3)])]), 0),
	w([Rows(Copy(1), [])]),
	w([Rows(Arg, [UndoLast])]),
	w([Rows(Copy(0), [Put(2, 2)]), Rows(Arg, [Update(2)])]),
]

## A copy kept across a turn that wrote nothing: still another table.
idle_copy_steps : List(Step)
idle_copy_steps = [
	kept_as(w([Rows(Arg, [])]), 0),
	w([Spare([Update(1)])]),
	{ base: 0, writes: [Rows(Copy(1), [Put(1, 3)])], push: Bool.False },
	w([Rows(Arg, [UndoLast])]),
]

## Remove + reinsert followed by `update_all`, and whole replacement followed
## by `update_all`, in one turn: exercises `orphan_stamp` with `start_serial`
## and preserved `Replaced` state, plus `read_or_was` fallback.
orphan_steps : List(Step)
orphan_steps = [
	w([Rows(Arg, [Remove(0), Insert(0, 3), All])]),
	w([Rows(Fresh(3), []), Rows(Arg, [All])]),
	w([Rows(Arg, [Remove(1)])]),
	w([Rows(Arg, [Put(1, 2), Remove(1)])]),
]

## Every named session must decode to the steps it is written as.
written_cases : List({ name : Str, steps : List(Step) })
written_cases = [
	{ name: "branching-histories", steps: branching_steps },
	{ name: "keyed", steps: keyed_steps },
	{ name: "whole", steps: whole_steps },
	{ name: "idle-copy", steps: idle_copy_steps },
	{ name: "orphan-stamps", steps: orphan_steps },
]

expect written_cases.all(|written| steps_of(bytes_of(written.steps)) == written.steps)

## The model alone: a copy handed to a cell is a whole replacement, and an undo
## of the last writing turn writes back exactly the keys it wrote.
expect {
	copied = model_turn(model_start, [model_start], [Rows(Copy(0), [Put(1, 3)])])
	edited = model_turn(model_start, [model_start], [Rows(Arg, [Put(0, 2), Remove(1)])])
	undone = model_turn(edited, [edited], [Rows(Arg, [UndoLast])])
	copied.rows.last == Replaced
		and match edited.rows.last {
			Keyed(began, [0, 1]) => pairs_of(began) == first_rows
			_ => Bool.False
		}
		and pairs_of(undone.rows.rows) == first_rows
		and match undone.rows.last {
			Keyed(began, [0, 1]) => pairs_of(began) == [(0, 2)]
			_ => Bool.False
		}
}

## `n` bytes, the same for a seed in every run.
seeded : U64, U64 -> List(U8)
seeded = |seed, n| {
	var $x = seed
	var $out = List.with_capacity(n)
	while $out.len() < n {
		$x = $x.times_wrap(6364136223846793005).plus_wrap(1442695040888963407)
		$out = $out.append($x.shr_zf_wrap(40).to_u8_wrap())
	}
	$out
}

## A session's bytes, and then as many more as `length` steps take, which
## `seed` stands for. A fuzzer makes short inputs, and a seed stands for a
## long one.
Input : { events : List(U8), seed : U64, length : U8 }

session_of : Input -> List(Step)
session_of = |{ events, seed, length }| steps_of(events.concat(seeded(seed, length.to_u64() * 12)))

## What a session did.
Tally : { turns : U64, rewritten : U64, keyed : U64, held : U64 }

no_tally : Tally
no_tally = { turns: 0, rewritten: 0, keyed: 0, held: 0 }

## What some walks must do, by name. A run whose sessions never do one of
## these fails, so a search that tries nothing can't pass.
goals : Tally -> List({ name : Str, reached : Bool })
goals = |tally| [
	{ name: "50 turns run", reached: tally.turns >= 50 },
	{ name: "a table rewritten whole", reached: tally.rewritten > 0 },
	{ name: "five turns that wrote by key", reached: tally.keyed >= 5 },
	{ name: "four values kept", reached: tally.held == held_limit },
]

mark! : Tally => {}
mark! = |tally| {
	for { name, reached } in goals(tally) {
		if reached {
			Star.mark!(name)
		}
	}
}

test! : Input => Fuzz.Outcome
test! = |input| {
	Star.expect_no_leaks!(|| mark!(run_steps(session_of(input))))
	Fuzz.keep
}

ex : Str, List(Step) -> Fuzz.Example(Input)
ex = |name, steps| Fuzz.example({ name, revision: "1", make: || { events: bytes_of(steps), seed: 0, length: 0 } })

fuzz_target = Fuzz.target_with!({
	name: "table-changes",
	examples: written_cases.map(|written| ex(written.name, written.steps)).append(Fuzz.example({ name: "a-walk", revision: "1", make: || { events: [], seed: 6, length: 100 } })),
	generator: {
		seed: Fuzz.u64_in(0, 2_147_483_647),
		length: Fuzz.u8,
		events: Fuzz.list(Fuzz.u8, 400),
	}.Fuzz,
	test!,
	show: |input| Str.inspect({ input, steps: session_of(input) }),
}).with_goals(goals(no_tally).map(|{ name, .. }| name))

## The same property, model and saved inputs used by the standalone app and suite.
FuzzTableChangesProperty := [].{
	target = fuzz_target
}

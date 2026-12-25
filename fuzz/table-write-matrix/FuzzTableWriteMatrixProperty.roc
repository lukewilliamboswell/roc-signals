import star.Fuzz
import engine.Engine
import engine.TableCore

## Every single-key keyed write, from every state one key of a table can
## be in, against a pure reference. A case is the key's row (absent, 0 or
## 1), what the turn's changes say of it (a whole rewrite, nothing yet, or
## its state when the turn began: absent, 0 or 1), one write (`insert` of
## 2, `put` or `replace` of 2 or 1, `update` adding 1, `remove`) and the
## table's recording phase. After the write the key's row, the changes'
## entry for it, the kind of changes, the count of writes, the start of
## the changes, the cell identity and the phase must be the reference's:
## the first write of a key in a turn records its state, a later one
## records nothing, and an `insert` of a held key or a `replace`,
## `update` or `remove` of an absent one changes nothing and counts no
## write. A write of a row equal to the held one is a write like any other.
## Another row of the table is neither changed nor recorded.
##
## Each case runs on `TableCore.Table` in both phases and, from the public
## operations alone (which reach only the ready phase), on `Engine.Table`.
## The one example runs all 210 cases; a generated input runs one.
Existing : [Absent, Present(U64)]

Record : [Rewritten, NotRecorded, Recorded([Absent, Was(U64)])]

Op : [Insert, Put(U64), Replace(U64), Update, Remove]

Case : { existing : Existing, record : Record, op : Op, writing : Bool }

key : U64
key = 7

other : U64
other = 99

existings : List(Existing)
existings = [Absent, Present(0), Present(1)]

records : List(Record)
records = [Rewritten, NotRecorded, Recorded(Absent), Recorded(Was(0)), Recorded(Was(1))]

op_list : List(Op)
op_list = [Insert, Put(2), Put(1), Replace(2), Replace(1), Update, Remove]

cases : List(Case)
cases = existings.map(|existing| records.map(|record| op_list.map(|op| [False, Bool.True].map(|writing| { existing, record, op, writing })).join()).join()).join()

## How a case's starting table is reached: the key's row when the turn
## began, then writes in the turn that leave it in the case's state.
Plan : { seed : Existing, prefix : List([Put(U64), Remove]), rewrite : Bool }

plan : Case -> Plan
plan = |{ existing, record, .. }| match record {
	Rewritten => { seed: existing, prefix: [], rewrite: Bool.True }
	NotRecorded => { seed: existing, prefix: [], rewrite: Bool.False }
	Recorded(Absent) =>
		match existing {
			Absent => { seed: Absent, prefix: [Put(9), Remove], rewrite: Bool.False }
			Present(v) => { seed: Absent, prefix: [Put(v)], rewrite: Bool.False }
		}
	Recorded(Was(w)) =>
		match existing {
			Absent => { seed: Present(w), prefix: [Remove], rewrite: Bool.False }
			Present(v) => { seed: Present(w), prefix: [Put(v)], rewrite: Bool.False }
		}
}

seed_rows : Existing -> List({ key : U64, row : U64 })
seed_rows = |seed| match seed {
	Absent => [{ key: other, row: 5 }]
	Present(v) => [{ key: other, row: 5 }, { key, row: v }]
}

## What the reference expects after the write.
Expected : { row : Existing, record : Record, wrote : Bool }

reference : Case -> Expected
reference = |{ existing, record, op, .. }| {
	after = match (op, existing) {
		(Insert, Absent) => Ok(Present(2))
		(Insert, Present(_)) => Err(Unchanged)
		(Put(v), _) => Ok(Present(v))
		(Replace(v), Present(_)) => Ok(Present(v))
		(Update, Present(v)) => Ok(Present(v + 1))
		(Remove, Present(_)) => Ok(Absent)
		(_, Absent) => Err(Unchanged)
	}
	match after {
		Err(Unchanged) => { row: existing, record, wrote: Bool.False }
		Ok(row) => {
			recorded = match record {
				NotRecorded =>
					match existing {
						Absent => Recorded(Absent)
						Present(v) => Recorded(Was(v))
					}
				_ => record
			}
			{ row, record: recorded, wrote: Bool.True }
		}
	}
}

write_core : TableCore.Table(U64, U64), Op -> TableCore.Table(U64, U64)
write_core = |table, op| match op {
	Insert => table.insert(key, 2)
	Put(v) => table.put(key, v)
	Replace(v) => table.replace(key, v)
	Update => table.update(key, |row| row + 1)
	Remove => table.remove(key)
}

write_engine : Engine.Table(U64, U64), Op -> Engine.Table(U64, U64)
write_engine = |table, op| match op {
	Insert => table.insert(key, 2)
	Put(v) => table.put(key, v)
	Replace(v) => table.replace(key, v)
	Update => table.update(key, |row| row + 1)
	Remove => table.remove(key)
}

row_of : Try(U64, [Missing]) -> Existing
row_of = |found| match found {
	Ok(v) => Present(v)
	Err(Missing) => Absent
}

record_of : [Keyed(Dict(U64, [Absent, Was(U64)])), Rewritten], U64 -> Record
record_of = |changes, at| match changes {
	Rewritten => Rewritten
	Keyed(dict) =>
		match dict.get(at) {
			Ok(before) => Recorded(before)
			Err(_) => NotRecorded
		}
}

fail : Case, Str -> Fuzz.Outcome
fail = |case, what| crash "table-write-matrix: ${Str.inspect(case)}: ${what}"

## The case on `TableCore.Table`, in its phase, with a cell identity.
check_core : Case -> Fuzz.Outcome
check_core = |case| {
	{ seed, prefix, rewrite } = plan(case)
	held = TableCore.Table.from_list(seed_rows(seed)) ?? crash "table-write-matrix: seed refused"
	begun = TableCore.begin_changes(TableCore.with_id(held, 3))
	written = prefix.fold(
		if (rewrite) begun.update_all(|_, row| row) else begun,
		|t, step| match step {
			Put(v) => t.put(key, v)
			Remove => t.remove(key)
		},
	)
	start = if (case.writing) written else TableCore.finish_changes(written)
	before = TableCore.mark(start)
	after = write_core(start, case.op)
	mark = TableCore.mark(after)
	want = reference(case)
	if row_of(after.get(key)) != want.row {
		fail(case, "row ${Str.inspect(row_of(after.get(key)))}, not ${Str.inspect(want.row)}")
	} else if record_of(after.changes(), key) != want.record {
		fail(case, "changes ${Str.inspect(record_of(after.changes(), key))}, not ${Str.inspect(want.record)}")
	} else if mark.version != before.version + (if (want.wrote) 1 else 0) {
		fail(case, "count of writes ${mark.version.to_str()} from ${before.version.to_str()}")
	} else if mark.start != before.start or mark.id != before.id or TableCore.is_ready(after) != !case.writing {
		fail(case, "start, identity or phase changed")
	} else if after.get(other) != Ok(5) or (rewrite == Bool.False and record_of(after.changes(), other) != NotRecorded) {
		fail(case, "another row was changed or recorded")
	} else {
		Fuzz.keep
	}
}

## The case on `Engine.Table` from the public operations: a new table is
## ready and its changes start empty, so the turn's writes are the prefix.
check_engine : Case -> Fuzz.Outcome
check_engine = |case| {
	{ seed, prefix, rewrite } = plan(case)
	held = Engine.Table.from_list(seed_rows(seed)) ?? crash "table-write-matrix: seed refused"
	start = prefix.fold(
		if (rewrite) held.update_all(|_, row| row) else held,
		|t, step| match step {
			Put(v) => t.put(key, v)
			Remove => t.remove(key)
		},
	)
	after = write_engine(start, case.op)
	want = reference(case)
	if row_of(after.get(key)) != want.row {
		fail(case, "Engine.Table row ${Str.inspect(row_of(after.get(key)))}, not ${Str.inspect(want.row)}")
	} else if record_of(after.changes(), key) != want.record {
		fail(case, "Engine.Table changes ${Str.inspect(record_of(after.changes(), key))}, not ${Str.inspect(want.record)}")
	} else if after.get(other) != Ok(5) {
		fail(case, "Engine.Table changed another row")
	} else {
		Fuzz.keep
	}
}

check_case : Case -> Fuzz.Outcome
check_case = |case| {
	_ = check_core(case)
	if (case.writing) Fuzz.keep else check_engine(case)
}

## `All` runs every case; `One(i)` runs case i of `cases`.
Input : [All, One(U64)]

test : Input -> Fuzz.Outcome
test = |input| match input {
	All => cases.fold(Fuzz.keep, |_, case| check_case(case))
	One(at) => check_case(cases.get(at % cases.len()) ?? crash "table-write-matrix: case")
}

## The matrix holds every combination once.
expect cases.len() == 210

fuzz_target = Fuzz.target_with({
	name: "table-write-matrix",
	examples: [Fuzz.example({ name: "every-case", revision: "1", make: || All })],
	generator: Fuzz.map(Fuzz.u8, |byte| One(byte.to_u64())),
	test,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzTableWriteMatrixProperty := [].{
	target = fuzz_target
}

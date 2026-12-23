import star.Fuzz
import star.Star
import engine.Engine

## A fold of n keyed writes over a table held once costs allocator traffic
## in proportion to n. For each keyed operation (`insert` and `put` into an
## empty table, `replace`, `update` and `remove` of every row of a full one,
## and `apply` of n puts) the fold is measured, and so is a plain dictionary that
## gets the same keys one by one. A table keeps its rows and its record of changes in a
## dictionary each, which grow in the same steps as the plain one, so a fold may
## request only so many times its bytes and allocations (`times_bytes`,
## `growth_allocs`), at any count. A fold that copies the rows on every write
## requests bytes that grow with n times n. Every allocation must be released when
## the fold returns, and the rows it leaves must be the ones the writes describe.
##
## `Texts` has rows on the heap, and the fold goes over keys with their rows, as an
## app fills a table from what it has read. The function then holds a counted value
## beside the table, and some builds copy the table for that
## (`Scaling.known_defects`). `Numbers` has rows that nothing counts, so it holds the
## engine's own writes in place in every build.
##
## The folds run in this module, outside the engine, as an app's would:
## the lost hold on the rows that made them quadratic showed only for a
## call into the engine's generic table code under Boxy. Each kind of row has a
## fold of its own, because a fold with an open type is another program. The repository
## builds this target in the development, shipping and both speed
## lowerings (`Targets.lowered_suites`).
Op : [Insert, Put, Replace, Update, Remove, Apply]

Kind : [Texts, Numbers]

Input : { kind : Kind, op : Op, count : U64 }

## What the writes leave: the count of the rows, and the sum of the keys whose row is
## the one that was written, each with one more.
Left : { len : U64, sum : U64 }

keys : U64 -> List(U64)
keys = |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append(key))

text_at : [Before, After], U64 -> Str
text_at = |when, key| "row number ${key.to_str()} of the table ${if (when == Before) "before the write" else "after the write"}"

number_at : [Before, After], U64 -> U64
number_at = |when, key| if (when == Before) key else key + 1_000_000

# ------------------------------------------------------- rows of text

Texts : { table : Engine.Table(U64, Str), rows : List({ key : U64, row : Str }), writes : List([Put(U64, Str), Remove(U64)]) }

texts : [Before, After], U64 -> List({ key : U64, row : Str })
texts = |when, n| keys(n).map(|key| { key, row: text_at(when, key) })

start_texts : Op, U64 -> Texts
start_texts = |op, n| {
	full = || Engine.Table.from_list(texts(Before, n)) ?? crash "table-write-scaling: distinct keys refused"
	match op {
		Insert | Put => { table: Engine.Table.empty({}), rows: texts(After, n), writes: [] }
		Replace | Update | Remove => { table: full(), rows: texts(After, n), writes: [] }
		Apply => { table: Engine.Table.empty({}), rows: [], writes: texts(After, n).map(|{ key, row }| Put(key, row)) }
	}
}

fold_texts : Op, Texts -> Engine.Table(U64, Str)
fold_texts = |op, { table, rows, writes }| match op {
	Insert => rows.fold(table, |t, { key, row }| t.insert(key, row))
	Put => rows.fold(table, |t, { key, row }| t.put(key, row))
	Replace => rows.fold(table, |t, { key, row }| t.replace(key, row))
	Update => rows.fold(table, |t, { key, .. }| t.update(key, |_| "written"))
	Remove => rows.fold(table, |t, { key, .. }| t.remove(key))
	Apply => table.apply(writes)
}

left_texts : Op, Engine.Table(U64, Str) -> Left
left_texts = |op, table| {
	at = |key| if (op == Update) "written" else text_at(After, key)
	{ len: table.len(), sum: table.fold(0, |acc, key, row| if (row == at(key)) acc + key + 1 else acc) }
}

# ---------------------------------------------------- rows of numbers

Numbers : { table : Engine.Table(U64, U64), rows : List({ key : U64, row : U64 }), writes : List([Put(U64, U64), Remove(U64)]) }

numbers : [Before, After], U64 -> List({ key : U64, row : U64 })
numbers = |when, n| keys(n).map(|key| { key, row: number_at(when, key) })

start_numbers : Op, U64 -> Numbers
start_numbers = |op, n| {
	full = || Engine.Table.from_list(numbers(Before, n)) ?? crash "table-write-scaling: distinct keys refused"
	match op {
		Insert | Put => { table: Engine.Table.empty({}), rows: numbers(After, n), writes: [] }
		Replace | Update | Remove => { table: full(), rows: numbers(After, n), writes: [] }
		Apply => { table: Engine.Table.empty({}), rows: [], writes: numbers(After, n).map(|{ key, row }| Put(key, row)) }
	}
}

fold_numbers : Op, Numbers -> Engine.Table(U64, U64)
fold_numbers = |op, { table, rows, writes }| match op {
	Insert => rows.fold(table, |t, { key, row }| t.insert(key, row))
	Put => rows.fold(table, |t, { key, row }| t.put(key, row))
	Replace => rows.fold(table, |t, { key, row }| t.replace(key, row))
	Update => rows.fold(table, |t, { key, .. }| t.update(key, |row| row + 1_000_000))
	Remove => rows.fold(table, |t, { key, .. }| t.remove(key))
	Apply => table.apply(writes)
}

left_numbers : Engine.Table(U64, U64) -> Left
left_numbers = |table| { len: table.len(), sum: table.fold(0, |acc, key, row| if (row == number_at(After, key)) acc + key + 1 else acc) }

# --------------------------------------------------------------- the check

## Every key 0..n holds the row after the write, or, after `remove`, no row is left.
expected : Input -> Left
expected = |{ op, count, .. }| match op {
	Remove => { len: 0, sum: 0 }
	_ => { len: count, sum: count * (count + 1) // 2 }
}

## The whole of a case, for its rows and what it gives back.
written : Input -> Left
written = |{ kind, op, count }| match kind {
	Texts => left_texts(op, fold_texts(op, start_texts(op, count)))
	Numbers => left_numbers(fold_numbers(op, start_numbers(op, count)))
}

## The traffic of the fold alone.
folded! : Input => Star.Stats
folded! = |{ kind, op, count }| match kind {
	Texts => {
		from = start_texts(op, count)
		m = Star.start_measure!("fold")
		table = fold_texts(op, from)
		stats = m.finish!()
		if (table.len() == expected({ kind, op, count }).len) stats else crash "table-write-scaling: the measured fold left another table"
	}
	Numbers => {
		from = start_numbers(op, count)
		m = Star.start_measure!("fold")
		table = fold_numbers(op, from)
		stats = m.finish!()
		if (table.len() == expected({ kind, op, count }).len) stats else crash "table-write-scaling: the measured fold left another table"
	}
}

## The traffic of a plain dictionary that gets the same keys one by one.
plain! : U64 => Star.Stats
plain! = |n| {
	from = keys(n)
	m = Star.start_measure!("plain")
	var $plain = Dict.empty()
	for key in from {
		$plain = $plain.insert(key, key)
	}
	stats = m.finish!()
	if ($plain.len() == n) stats else crash "table-write-scaling: the plain dictionary lost a key"
}

## How many times the bytes of the plain dictionary a fold may request. A row of
## text is larger than a key, so its table grows by more in each step.
times_bytes : Kind -> U64
times_bytes = |kind| match kind {
	Texts => 10
	Numbers => 4
}

## The allocations that a fold may make beyond those of two plain dictionaries.
## A fold makes one such dictionary for the rows and one for the changes.
growth_allocs : U64
growth_allocs = 8

test! : Input => Fuzz.Outcome
test! = |input| {
	name = "table-write-scaling ${Str.inspect(input.kind)}-${Str.inspect(input.op)}"
	{ value, stats } = Star.measure!("case", || written(input))
	if value != expected(input) {
		crash "${name}: ${input.count.to_str()} keys left ${Str.inspect(value)}, not ${Str.inspect(expected(input))}"
	}
	if stats.entry_live_allocs != stats.exit_live_allocs or stats.entry_live_bytes != stats.exit_live_bytes {
		crash "${name}: ${input.count.to_str()} keys kept allocations past its return: ${Str.inspect(stats)}"
	}
	fold = folded!(input)
	plain = plain!(input.count)
	times = times_bytes(input.kind)
	if fold.requested_bytes > plain.requested_bytes * times {
		crash "${name}: bytes grew: ${input.count.to_str()} keys requested ${fold.requested_bytes.to_str()} bytes, more than ${times.to_str()} times the ${plain.requested_bytes.to_str()} of a plain dictionary"
	}
	if fold.allocs > plain.allocs * 2 + growth_allocs {
		crash "${name}: allocations grew: ${input.count.to_str()} keys allocated ${fold.allocs.to_str()} times, more than ${growth_allocs.to_str()} beyond twice the ${plain.allocs.to_str()} of a plain dictionary, so its writes allocate"
	}
	Fuzz.keep
}

ops : List(Op)
ops = [Insert, Put, Replace, Update, Remove, Apply]

fuzz_target = Fuzz.target_with!({
	name: "table-write-scaling",
	examples: [Texts, Numbers].map(|kind| ops.map(|op| [100.U64, 200, 400].map(|count| Fuzz.example({ name: "${Str.inspect(kind)}-${Str.inspect(op)}-${count.to_str()}", revision: "1", make: || { kind, op, count } }))).join()).join(),
	generator: {
		kind: Fuzz.map(Fuzz.u8, |byte| if (byte % 2 == 0) Texts else Numbers),
		op: Fuzz.map(Fuzz.u8, |byte| ops.get(byte.to_u64() % ops.len()) ?? Apply),
		count: Fuzz.u64_in(1, 800),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzTableWriteScalingProperty := [].{
	target = fuzz_target
}

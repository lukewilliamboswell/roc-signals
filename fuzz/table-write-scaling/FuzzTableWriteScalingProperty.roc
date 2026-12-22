import star.Fuzz
import star.Star
import engine.Engine

## A fold of n keyed writes over a table held once costs allocator traffic
## in proportion to n. For each keyed operation (`insert` and `put` into an
## empty table, `replace`, `update` and `remove` of every row of a full one,
## and `apply` of n puts) the fold over n keys and over 4n keys is
## measured. The 4n fold must request less than six times the bytes of the
## n fold (a fold that copies the rows on every write requests about
## sixteen times), every allocation it makes must be released when it
## returns, and the rows it leaves must be the ones the writes describe.
## A write allocates nothing of its own: the 4n fold over a table made before
## the measurement must allocate less than a fixed number of times, which the
## steps of the tables' growth use.
##
## The folds run in this module, outside the engine, as an app's would:
## the lost hold on the rows that made them quadratic showed only for a
## call into the engine's generic table code under Boxy. The repository
## builds this target in the development, shipping and both speed
## lowerings (`Targets.lowered_suites`).
Op : [Insert, Put, Replace, Update, Remove, Apply]

Input : { op : Op, count : U64 }

## A full table: key k holds k.
full : U64 -> Engine.Table(U64, U64)
full = |n| Engine.Table.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: key }))) ?? crash "table-write-scaling: distinct keys refused"

## A put of k + 1 at every key 0..n.
puts : U64 -> List([Put(U64, U64), Remove(U64)])
puts = |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, k| acc.append(Put(k, k + 1)))

## What a fold writes to, an empty table or a full one, and what it goes
## over: a list of keys, or `apply`'s writes. The keys are a list because a
## range allocates for each number in a build that is not specialized.
Start : { table : Engine.Table(U64, U64), keys : List(U64), writes : List([Put(U64, U64), Remove(U64)]) }

start : Input -> Start
start = |{ op, count }| {
	keys = (0.U64).until(count).fold(List.with_capacity(count), |acc, k| acc.append(k))
	match op {
		Insert | Put => { table: Engine.Table.empty({}), keys, writes: [] }
		Replace | Update | Remove => { table: full(count), keys, writes: [] }
		Apply => { table: Engine.Table.empty({}), keys: [], writes: puts(count) }
	}
}

folded : Input, Start -> Engine.Table(U64, U64)
folded = |{ op, .. }, { table, keys, writes }| match op {
	Insert => keys.fold(table, |t, k| t.insert(k, k + 1))
	Put => keys.fold(table, |t, k| t.put(k, k + 1))
	Replace => keys.fold(table, |t, k| t.replace(k, k + 1))
	Update => keys.fold(table, |t, k| t.update(k, |row| row + 1))
	Remove => keys.fold(table, |t, k| t.remove(k))
	Apply => table.apply(writes)
}

## The rows the fold leaves, as their count and the sum of key and row.
written : Input -> { len : U64, sum : U64 }
written = |input| {
	table = folded(input, start(input))
	{ len: table.len(), sum: table.fold(0, |acc, key, row| acc + key + row) }
}

## The allocations of the fold alone.
fold_allocs! : Input => U64
fold_allocs! = |input| {
	from = start(input)
	m = Star.start_measure!("fold")
	table = folded(input, from)
	stats = m.finish!()
	if (table.len() == expected(input).len) stats.allocs else crash "table-write-scaling: the measured fold left another table"
}

## The allocations a fold may make at any count, for the steps in which its
## tables grow.
growth_allocs : U64
growth_allocs = 64

## What the writes describe: every key 0..n holds k + 1, or, after
## `remove`, no row is left.
expected : Input -> { len : U64, sum : U64 }
expected = |{ op, count }| match op {
	Remove => { len: 0, sum: 0 }
	_ => { len: count, sum: count * count }
}

measured! : Input, Str => Star.Stats
measured! = |input, label| {
	{ value, stats } = Star.measure!(label, || written(input))
	if value != expected(input) {
		crash "table-write-scaling: ${Str.inspect(input.op)} over ${input.count.to_str()} keys left ${Str.inspect(value)}, not ${Str.inspect(expected(input))}"
	}
	if stats.entry_live_allocs != stats.exit_live_allocs or stats.entry_live_bytes != stats.exit_live_bytes {
		crash "table-write-scaling: ${Str.inspect(input.op)} over ${input.count.to_str()} keys kept allocations past its return: ${Str.inspect(stats)}"
	}
	stats
}

## The ratio the 4n fold's requested bytes must stay below. Not five: a
## hash table that grows by steps (the table's rows, an `each`'s key
## index) puts linear work anywhere from four to eight times the bytes
## at 4n, as n and 4n fall between its steps, and specialized builds
## request 5.0 to 5.3 times for `insert`, `put` and `apply` into an
## empty table and an `each` of 100 rows. A copy of everything on
## every write requests about sixteen.
bound : U64
bound = 6

test! : Input => Fuzz.Outcome
test! = |input| {
	small = measured!(input, "small")
	large = measured!({ ..input, count: input.count * 4 }, "large")
	if large.requested_bytes >= small.requested_bytes * bound {
		crash "table-write-scaling: ${Str.inspect(input.op)} over ${(input.count * 4).to_str()} keys requested ${large.requested_bytes.to_str()} bytes, at least ${bound.to_str()} times the ${small.requested_bytes.to_str()} of ${input.count.to_str()} keys"
	}
	allocs = fold_allocs!({ ..input, count: input.count * 4 })
	if allocs >= growth_allocs {
		crash "table-write-scaling: ${Str.inspect(input.op)} over ${(input.count * 4).to_str()} keys allocated ${allocs.to_str()} times, at least ${growth_allocs.to_str()}, so its writes allocate"
	}
	Fuzz.keep
}

ops : List(Op)
ops = [Insert, Put, Replace, Update, Remove, Apply]

fuzz_target = Fuzz.target_with!({
	name: "table-write-scaling",
	examples: ops.map(|op| [100.U64, 500, 2500].map(|count| Fuzz.example({ name: "${Str.inspect(op)}-${count.to_str()}", revision: "1", make: || { op, count } }))).join(),
	generator: {
		op: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 6 {
				0 => Insert
				1 => Put
				2 => Replace
				3 => Update
				4 => Remove
				_ => Apply
			},
		),
		count: Fuzz.u64_in(1, 2500),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzTableWriteScalingProperty := [].{
	target = fuzz_target
}

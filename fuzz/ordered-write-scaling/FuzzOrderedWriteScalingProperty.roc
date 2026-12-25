import star.Bench
import star.Fuzz
import star.Star
import star.Target
import engine.OrderedTableCore exposing [OrderedTable]
import engine.PosSeq

## A write of an ordered table costs the chunk it places the key in and a
## pass over the chunk ids, never the table: `engine/design.md`'s budget
## for `insert_at`, `move` and `remove` is O(chunk + T/chunk) to place the
## key and one log step, and it forbids moving or renaming another chunk's
## keys and rewriting ranks. Its compiler limitations measured this by
## hand (1,000 moves cost the same at 5,000, 20,000 and 80,000 rows); this
## gate holds it in every lowering.
##
## A table of T rows (key k holds k), built whole and then given room by
## one insert (the first insert into a table built whole grows its
## dictionaries, a cost amortised over the inserts that follow), takes 32
## writes of one kind, as an app's decisions would make them in a turn:
## `insert_at` of new keys at the front, before the middle row and at the
## end; `move` of rows near the middle two places on (inside one chunk)
## and from the middle to the front (across chunks); and `remove` of rows
## at the middle. `apply` takes the same number in one list: inserts, new
## rows for held keys, and moves with removes. Every write lands in the
## same chunk at every size: T is a multiple of 768, twice the 384 keys a
## chunk holds when built whole, so the middle row starts a chunk. 32
## writes stay inside one chunk's spare room (no split) and below the
## log's bound (64 steps).
##
## The property runs the writes at T and 4T (1,536 and 6,144 rows), and a
## list for `apply` at 16T too: the rows left must be the ones the writes describe, the table's invariants
## must hold (`OrderedTableCore.check`), the writes must leave no more
## live than they found beyond what they did at T, and they must request
## at most a fixed 64 more bytes, since a write copies nothing of the
## table. The workloads sweep T from 1,536 to 98,304 and fit the writes'
## retired instructions. With a fixed chunk, O(chunk + T/chunk) is linear
## in T, so they declare `Linear`; but a pass over the table is linear too,
## and the class cannot tell them apart. What does is the slope: a pass
## over the chunk ids costs what one id costs over the 384 rows a chunk
## holds, and a pass over the rows at least what a key costs, every row.
## So the scaling task also holds each workload's growth from its smallest
## to its largest case to a quarter of a pass over the keys a write,
## against `ordered-write pass` measured in the same build, and to one
## requested byte a row (`Scaling.per_row_bounds`), which a copy of the
## table or of the order exceeds. Where a compiler copies the rows on a
## keyed write (design.md's compiler limitations),
## `Scaling.known_defects` names the build.
Op : [InsertFront, InsertMiddle, InsertEnd, MoveNear, MoveFar, Remove, ApplyInserts, ApplyHeld, ApplyMovesAndRemoves]

Input : { op : Op, rows : U64 }

## The writes of one measurement.
writes : U64
writes = 32

## The first key a write inserts, above every row's.
fresh : U64
fresh = 1099511627776

## A table of `n` rows (key k holds k) with room for the writes: the insert
## of `fresh - 1` at the end grows its dictionaries, then its changes are
## cleared, as the next writing turn's first modifier clears them.
table : U64 -> OrderedTable(U64, U64)
table = |n| {
	built = match OrderedTable.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: key }))) {
		Ok(rows) => rows
		Err(DuplicateKey(_)) => crash "ordered-write-scaling: distinct keys refused"
	}
	OrderedTableCore.clear_changes(built.insert_at(fresh - 1, 0, Last))
}

## The 32 writes of `op` on a table of `n` rows and the warm-up row.
written : Op, U64, OrderedTable(U64, U64) -> OrderedTable(U64, U64)
written = |op, n, start| {
	middle = n // 2
	match op {
		ApplyInserts => start.apply(upto(writes).map(|i| Put(fresh + i, i, Before(middle))))
		ApplyHeld => start.apply(upto(writes).map(|i| Put(middle + i, i, Last)))
		ApplyMovesAndRemoves => start.apply(upto(writes // 2).map(|i| [Move(middle + 4 * i, After(middle + 4 * i + 2)), Remove(middle + 4 * i + 1)]).join())
		_ => {
			var $t = start
			for i in 0.U64..<writes {
				$t = match op {
					InsertFront => $t.insert_at(fresh + i, i, First)
					InsertMiddle => $t.insert_at(fresh + i, i, Before(middle))
					InsertEnd => $t.insert_at(fresh + i, i, Last)
					MoveNear => $t.move(middle + 4 * i, After(middle + 4 * i + 2))
					MoveFar => $t.move(middle + i, First)
					Remove => $t.remove(middle + i)
					_ => crash "ordered-write-scaling: a list for `apply` is one write"
				}
			}
			$t
		}
	}
}

## What the writes leave, in a model of the order: the length, and the
## keys from position `middle - 2` on and at the front.
expected : Op, U64 -> { len : U64, front : List(U64), middle : List(U64) }
expected = |op, n| {
	middle = n // 2
	new_keys = upto(writes).map(|i| fresh + i)
	rows = upto(n)
	order = match op {
		InsertFront => upto(writes).map(|i| fresh + writes - 1 - i).concat(rows)
		InsertMiddle | ApplyInserts => rows.take_first(middle).concat(new_keys).concat(rows.drop_first(middle))
		InsertEnd | ApplyHeld => rows
		MoveNear => rows.take_first(middle).concat(upto(writes).map(|i| [middle + 4 * i + 1, middle + 4 * i + 2, middle + 4 * i, middle + 4 * i + 3]).join()).concat(rows.drop_first(middle + 4 * writes))
		MoveFar => upto(writes).map(|i| middle + writes - 1 - i).concat(rows.take_first(middle)).concat(rows.drop_first(middle + writes))
		Remove => rows.take_first(middle).concat(rows.drop_first(middle + writes))
		ApplyMovesAndRemoves => rows.take_first(middle).concat(upto(writes // 2).map(|i| [middle + 4 * i + 2, middle + 4 * i, middle + 4 * i + 3]).join()).concat(rows.drop_first(middle + 2 * writes))
	}
	len = match op {
		InsertFront | InsertMiddle | InsertEnd | ApplyInserts => n + 1 + writes
		MoveNear | MoveFar | ApplyHeld => n + 1
		Remove => n + 1 - writes
		ApplyMovesAndRemoves => n + 1 - writes // 2
	}
	at = match op {
		MoveFar => middle
		_ => middle - 2
	}
	{ len, front: order.take_first(4), middle: order.drop_first(at).take_first(8) }
}

## What the writes left, read as `expected` reads its model.
observed : Op, U64, OrderedTable(U64, U64) -> { len : U64, front : List(U64), middle : List(U64) }
observed = |op, n, after| {
	at = match op {
		MoveFar => n // 2
		_ => n // 2 - 2
	}
	keys = |window| OrderedTableCore.slice_keys(after, window)
	{ len: after.len(), front: keys({ start: 0, count: 4 }), middle: keys({ start: at, count: 8 }) }
}

## The writes of `op` on a uniquely held table of `n` rows, measured; the
## rows they leave are checked against the model after the measurement.
measured! : Op, U64, Str => Star.Stats
measured! = |op, n, name| {
	start = table(n)
	measurement = Star.start_measure!("writes")
	after = written(op, n, start)
	stats = measurement.finish!()
	broken = OrderedTableCore.check(after)
	if !broken.is_empty() {
		crash "${name}: the table breaks its invariants after the writes at ${n.to_str()} rows: ${broken}"
	}
	if observed(op, n, after) != expected(op, n) {
		crash "${name}: the writes at ${n.to_str()} rows left ${Str.inspect(observed(op, n, after))}, not ${Str.inspect(expected(op, n))}"
	}
	stats
}

## The bytes a measured region left live beyond those it found.
retained : Star.Stats -> U64
retained = |stats| if (stats.exit_live_bytes > stats.entry_live_bytes) stats.exit_live_bytes - stats.entry_live_bytes else 0

name_of : Op -> Str
name_of = |op| match op {
	InsertFront => "insert-front"
	InsertMiddle => "insert-middle"
	InsertEnd => "insert-end"
	MoveNear => "move-near"
	MoveFar => "move-far"
	Remove => "remove"
	ApplyInserts => "apply-inserts"
	ApplyHeld => "apply-held"
	ApplyMovesAndRemoves => "apply-moves-and-removes"
}

## A failure crashes with a message that starts with the gate's name and
## the op and names the rule (`retained`, `bytes grew`), as
## `EngineTurn.gate!`'s do, so the scaling task's known-defect markers
## match on it.
test! : Input => Fuzz.Outcome
test! = |{ op, rows: n }| {
	name = "ordered-write-scaling ${name_of(op)}"
	larger = match op {
		ApplyInserts | ApplyHeld | ApplyMovesAndRemoves => [4 * n, 16 * n]
		_ => [4 * n]
	}
	small = measured!(op, n, name)
	for size in larger {
		large = measured!(op, size, name)
		if retained(large) > retained(small) + 64 {
			crash "${name}: retained ${retained(large).to_str()} bytes after the writes at ${size.to_str()} rows against ${retained(small).to_str()} at ${n.to_str()}"
		}
		if large.requested_bytes > small.requested_bytes + 64 {
			crash "${name}: bytes grew: the writes at ${size.to_str()} rows requested ${large.requested_bytes.to_str()} bytes against ${small.requested_bytes.to_str()} at ${n.to_str()}, beyond Flat(64)"
		}
	}
	Fuzz.keep
}

ops : List(Op)
ops = [InsertFront, InsertMiddle, InsertEnd, MoveNear, MoveFar, Remove, ApplyInserts, ApplyHeld, ApplyMovesAndRemoves]

## The sizes the workloads sweep: multiples of 768, a factor of 64,
## reaching 98,304 rows (the compiler limitations' 80,000 and beyond).
sizes : List(U64)
sizes = [1536, 3072, 6144, 12288, 24576, 49152, 98304]

fuzz_target = Fuzz.target_with!({
	name: "ordered-write-scaling",
	examples: ops.map(|op| Fuzz.example({ name: "${name_of(op)}-1536", revision: "1", make: || { op, rows: 1536 } })),
	generator: {
		op: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 9 {
				0 => InsertFront
				1 => InsertMiddle
				2 => InsertEnd
				3 => MoveNear
				4 => MoveFar
				5 => Remove
				6 => ApplyInserts
				7 => ApplyHeld
				_ => ApplyMovesAndRemoves
			},
		),
		rows: Fuzz.map(Fuzz.u64_in(1, 8), |k| 768 * k),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## One `bench` workload per kind of write: the 32 writes on a uniquely held
## table of T rows over `sizes`, at most `Linear` and within
## `Scaling.per_row_bounds`.
bench_workloads : List(Target)
bench_workloads = ops.map(
	|op| Bench.in_place({
		name: "ordered-write ${name_of(op)}",
		cases: sizes,
		setup: table,
		update: |t| written(op, t.len() - 1, t),
		max_growth: Linear,
	}),
)

## The reference the scaling task holds the other workloads' growth per
## row against (`Scaling.per_row_reference`): one pass over the keys of an
## order of T keys (`PosSeq.fold`, a call a key), the cheapest pass over the
## rows a regression could add, measured in the same build.
reference_pass : Target
reference_pass = Bench.in_place({
	name: "ordered-write pass",
	cases: sizes,
	setup: |n| PosSeq.from_list(upto(n), 512),
	update: |seq| if (seq.fold(0, |acc, key| acc + key) == U64.highest) crash "ordered-write-scaling: the keys overflow" else seq,
	max_growth: Linear,
})

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzOrderedWriteScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads.append(reference_pass)
}

## The keys 0 up to `n`.
upto : U64 -> List(U64)
upto = |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append(key))

import star.Fuzz
import star.Target
import engine.Engine
import harness.EngineTurn

## A table's changes are reclaimed by the next writing turn, at a cost in
## the keys the previous writing turn wrote and never in the table.
## `engine/design.md` ("Cleared before the next writing turn", "Earlier
## rows are bounded by the last writing turn"): the next writing turn's
## first modifier clears the record, which "can reclaim the previous writing
## turn's J earlier rows before this turn's modifier, costing O(J_previous)
## even when the current turn writes one key"; its complexity budget gives
## a keyed write, per table view, no pass over or copy of the table.
##
## The page is a store holding a table of T rows, each with a label held
## on the heap, and a table view drawing its first 20 rows by key. A
## warm-up click writes J keys outside the window in one turn (`many`) or
## one (`one`); the measured click writes one key outside the window, so
## it clears the warm-up's J earlier rows before its own write:
##
## - `after-many-j`: J = j and 4j at T = 16,384 (J stays below the eighth
##   of the table past which a view rebuilds): linear in J_previous;
## - `after-many-t`: J = 64 at T = n and 4n: constant in T;
## - `after-one`: two consecutive one-key turns at T = n and 4n: constant
##   in T.
##
## Every earlier row shares its label with the row that replaced it, so
## releasing it is real work for each key, as it is for any row holding a
## list or a long text. The property measures the turn at both sizes: the
## same commands (none: the writes are outside the window), no evaluation
## of a drawn row, no more retained and at most a fixed 64 more bytes
## requested; releasing the earlier rows requests nothing. The workloads
## fit retired instructions against `Linear` over J from 128 to 2,048, and
## against `Constant` over T from 1,536 to 24,576.
Op : [AfterManyJ, AfterManyT, AfterOne]

Input : { op : Op, size : U64 }

TableReclaim := [TableReclaim]

## A row: a count the turns write, and a label on the heap that the row
## before a write and the row after it share.
Row : { n : U64, label : Str }

store = Engine.store(TableReclaim.TableReclaim, { items: Engine.table(Engine.Table.empty({})), query: Engine.cell({}) }.Engine.Cells)

cells = store.cells()

window : Engine.Window
window = { start: 0, count: 20 }

## The table's size in an `after-many-j` case.
j_rows : U64
j_rows = 16384

## The keys an `after-many-t` warm-up writes.
j_fixed : U64
j_fixed = 64

## The first key a warm-up writes: well past the window.
first_written : U64
first_written = 100

rows : U64 -> Engine.Table(U64, Row)
rows = |t| Engine.Table.from_list((0.U64).until(t).fold(List.with_capacity(t), |acc, key| acc.append({ key, row: { n: key, label: "a label long enough to live on the heap, row ${key.to_str()}" } }))) ?? crash "table-reclaim-scaling: distinct keys refused"

## The table's size and the keys the warm-up writes in a case of size `size`.
shape : Op, U64 -> { t : U64, j : U64 }
shape = |op, size| match op {
	AfterManyJ => { t: j_rows, j: size }
	AfterManyT => { t: size, j: j_fixed }
	AfterOne => { t: size, j: 1 }
}

bump : Row -> Row
bump = |row| { ..row, n: row.n + 1 }

## A write of `j` keys from `first_written`.
write_keys : U64 -> (Engine.Table(U64, Row) -> Engine.Table(U64, Row))
write_keys = |j| |table| {
	var $t = table
	var $key = first_written
	while $key < first_written + j {
		$t = $t.update($key, bump)
		$key = $key + 1
	}
	$t
}

program : Input -> Engine.Program(_)
program = |{ op, size }| {
	{ t, j } = shape(op, size)
	Engine.program_store(
		{},
		|| store.with_initial(cells.items, rows(t)),
		|| Engine.element(
			"div",
			[],
			[
				Engine.element("button", [Engine.test_id("warm"), Engine.on("click", Engine.does([cells.items.update(write_keys(j))]))], []),
				Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.does([cells.items.update(|table| table.update(t - 1, bump))]))], []),
				Engine.element(
					"ul",
					[],
					[
						Engine.table_view(
							cells.items,
							{ query: cells.query.signal(), plan: |_| Engine.sort_by({ keep: |_, _| Bool.True, sort: |key, _| key }), window: Engine.const(window) },
							|_key, row| Engine.element("li", [], [Engine.text_s(row.signal().map(|r| r.n.to_str()))]),
						),
					],
				),
			],
		),
	)
}

## A page of a case of size `size` after the warm-up turn, aimed at the
## measured turn.
mounted : Op -> (U64 -> EngineTurn.Mounted(_))
mounted = |op| |size| EngineTurn.mount(program({ op, size }), { before: ["warm"], aimed: "turn" })

name_of : Op -> Str
name_of = |op| match op {
	AfterManyJ => "after-many-j"
	AfterManyT => "after-many-t"
	AfterOne => "after-one"
}

test! : Input => Fuzz.Outcome
test! = |{ op, size: n }| {
	name = "table-reclaim-scaling ${name_of(op)}"
	for at in [n, 4 * n] {
		{ evals, rows_created: created, rows_moved: moved, rows_removed: removed, .. } = EngineTurn.work(mounted(op)(at))
		got = { evals, created, moved, removed }
		# The written key's row placed twice (before and after); no drawn row.
		want = { evals: 2, created: 0, moved: 0, removed: 0 }
		if got != want {
			crash "${name}: work: a turn at ${at.to_str()} did ${Str.inspect(got)}, but its write names ${Str.inspect(want)}"
		}
	}
	# `after-many-j` is budgeted O(J_previous): specialized builds release the
	# earlier rows in 0 bytes, while Boxy's iterative decref worklist requests
	# linear temporary bytes in J_previous (retaining 0). `after-many-t` and
	# `after-one` must be constant in T (`Flat(64)`).
	EngineTurn.gate!({ name, n, setup: mounted(op), bytes: if (op == AfterManyJ) Below(5) else Flat(64), commands: Same })
}

ops : List(Op)
ops = [AfterManyJ, AfterManyT, AfterOne]

## The two sizes a case's fixed examples measure.
example_sizes : Op -> List(U64)
example_sizes = |op| match op {
	AfterManyJ => [64, 256]
	_ => [1536, 6144]
}

fuzz_target = Fuzz.target_with!({
	name: "table-reclaim-scaling",
	examples: ops.map(|op| example_sizes(op).map(|n| Fuzz.example({ name: "${name_of(op)}-${n.to_str()}", revision: "1", make: || { op, size: n } }))).join(),
	generator: Fuzz.map(
		Fuzz.u8,
		|byte| {
			op = ops.get(byte.to_u64() % ops.len()) ?? AfterOne
			k = (byte.to_u64() // ops.len()) % 4 + 1
			{ op, size: if (op == AfterManyJ) 128 * k else 1536 * k }
		},
	),
	test!,
	show: Str.inspect,
})

## The keys an `after-many-j` workload's warm-up writes, on a table of
## 16,384 rows: a factor of 16, below macOS libmalloc's large-region
## `__munmap` threshold (at 2,048 entries the Dict buffer crosses into
## munmap, adding a step on the top point alone).
j_sizes : List(U64)
j_sizes = [64, 128, 256, 512, 1024]

## One `bench` workload per case.
bench_workloads : List(Target)
bench_workloads = ops.map(
	|op| match op {
		AfterManyJ => EngineTurn.workload({ name: "table-reclaim ${name_of(op)}", cases: j_sizes, setup: mounted(op), max_growth: Linear })
		_ => EngineTurn.workload({ name: "table-reclaim ${name_of(op)}", cases: EngineTurn.sizes, setup: mounted(op), max_growth: Constant })
	},
)

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzTableReclaimScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

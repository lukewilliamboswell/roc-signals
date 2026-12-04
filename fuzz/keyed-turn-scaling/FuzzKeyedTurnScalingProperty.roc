import star.Fuzz
import star.Target
import engine.Engine
import harness.EngineTurn

## A turn that writes one key of a table costs the same at any size of the
## table: `engine/design.md`'s budget for keyed writes to a table, per table
## view, is a search of the ordered keys and a move inside one chunk, O(W)
## more when the change reaches the window, and never a pass over or a copy
## of the table. The page is a store holding a table of T rows and a table
## view drawing a fixed window of its first 20 rows by key; one click is a
## decision that writes one key through the table cell's generated
## modifier: `put` of a drawn row, `update` of a drawn row, `remove` of a
## drawn row (the 21st row enters the window), `insert` of a key after
## every row (outside the window) and `update` of the last row (outside the
## window). A warm-up click before it inserts one more key after every
## row, so the measured turn clears one earlier row, as a turn in a session
## does (O(J_previous)), and finds the table with room to grow: the first
## insert into a table built whole grows its dictionary, a cost amortised
## over the inserts that follow, not one of a turn.
##
## The property measures the turn at T and 4T (1,536 and 6,144, 6,144 and
## 24,576 rows: multiples of the 768 rows a chunk of the view's ordered keys
## holds when built whole, so the chunk written is the same at every size;
## see `EngineTurn.sizes`): the same commands, no more retained, and at
## most a fixed 64 more bytes requested. The workloads fit its retired
## instructions over T from 1,536 to 24,576 against a `Logarithmic` ceiling
## (the binary search of the chunks). Where a compiler copies the table's
## rows or the keys' chunk list on such a write (design.md's compiler
## limitations), `Scaling.known_defects` names the build, and the
## `scaling` task and `fuzz-smoke` expect the byte rule to fail there and
## fail once it passes.
Op : [Put, Update, Remove, InsertEnd, UpdateOutside]

Input : { op : Op, rows : U64 }

KeyedRoom := [KeyedRoom]

store = Engine.store(KeyedRoom.KeyedRoom, { items: Engine.table(Engine.Table.empty({})), query: Engine.cell({}) }.Engine.Cells)

cells = store.cells()

## The rows drawn: a fixed window of the first 20 by key.
window : Engine.Window
window = { start: 0, count: 20 }

## Key k holds 1,000,000 + k, so every drawn row's text has one width.
rows : U64 -> Engine.Table(U64, U64)
rows = |n| Engine.Table.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: 1000000 + key }))) ?? crash "keyed-turn-scaling: distinct keys refused"

## The one keyed write of the measured turn, on a table of `n` rows.
write : Op, U64 -> (Engine.Table(U64, U64) -> Engine.Table(U64, U64))
write = |op, n| match op {
	Put => |t| t.put(5, 2000005)
	Update => |t| t.update(7, |row| row + 1)
	Remove => |t| t.remove(5)
	InsertEnd => |t| t.insert(n, 1000000 + n)
	UpdateOutside => |t| t.update(n - 1, |row| row + 1)
}

button = |id, op| Engine.element("button", [Engine.test_id(id), Engine.on("click", Engine.does([cells.items.update(op)]))], [])

program : Input -> Engine.Program(_)
program = |{ op, rows: n }| Engine.program_store(
	{},
	|| store.with_initial(cells.items, rows(n)),
	|| Engine.element(
		"div",
		[],
		[
			button("warm", |t| t.insert(n + 1, 1000001 + n)),
			button("turn", write(op, n)),
			Engine.element(
				"ul",
				[],
				[
					Engine.table_view(
						cells.items,
						{ query: cells.query.signal(), plan: |_| Engine.sort_by({ keep: |_, _| Bool.True, sort: |key, _| key }), window: Engine.const(window) },
						|_key, row| Engine.element("li", [], [Engine.text_s(row.signal().map(U64.to_str))]),
					),
				],
			),
		],
	),
)

## A page of `n` rows after the warm-up turn, aimed at the measured turn.
mounted : Op -> (U64 -> EngineTurn.Mounted(_))
mounted = |op| |n| EngineTurn.mount(program({ op, rows: n }), { before: ["warm"], aimed: "turn" })

name_of : Op -> Str
name_of = |op| match op {
	Put => "put"
	Update => "update"
	Remove => "remove"
	InsertEnd => "insert-at-end"
	UpdateOutside => "update-outside-window"
}

test! : Input => Fuzz.Outcome
test! = |{ op, rows: n }| EngineTurn.gate!({ name: "keyed-turn-scaling ${name_of(op)}", n, setup: mounted(op), bytes: Flat(64), commands: Same })

ops : List(Op)
ops = [Put, Update, Remove, InsertEnd, UpdateOutside]

fuzz_target = Fuzz.target_with!({
	name: "keyed-turn-scaling",
	examples: ops.map(|op| [1536.U64, 6144].map(|n| Fuzz.example({ name: "${name_of(op)}-${n.to_str()}", revision: "1", make: || { op, rows: n } }))).join(),
	generator: {
		op: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 5 {
				0 => Put
				1 => Update
				2 => Remove
				3 => InsertEnd
				_ => UpdateOutside
			},
		),
		rows: Fuzz.map(Fuzz.u64_in(1, 8), |k| 768 * k),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## One `bench` workload per keyed write: one turn on a page of T rows over
## `EngineTurn.sizes`, its instructions at most logarithmic in T.
bench_workloads : List(Target)
bench_workloads = ops.map(|op| EngineTurn.workload({ name: "keyed-turn ${name_of(op)}", cases: EngineTurn.sizes, setup: mounted(op), max_growth: Logarithmic }))

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzKeyedTurnScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

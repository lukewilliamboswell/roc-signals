import star.Fuzz
import star.Target
import engine.Engine
import engine.TableCore
import engine.View
import harness.EngineTurn

## A change of a table view's window, and a move of a row within it, cost
## the windows and never the table. `engine/design.md`'s complexity budget
## gives "Change a table view's window" O(old window + new window), plus
## the chunk count to find the position, never touching the ordered keys or
## the table, and "A move of a row within a view" O(W), never O(T).
##
## The page is a store holding a table of T rows, sorted by their row (key
## k holds 2k, so a row can be given a place between two others), and a
## table view drawing a window of it from a window cell. One click is a
## decision: a write of the window (scroll by one row, page down, jump to
## the last rows, shrink, grow) or a keyed write that moves a drawn row to
## another place inside the window. A warm-up click before it inserts one
## key after every row, as `keyed-turn-scaling` does, so the measured turn
## finds the table's changes holding one earlier row and the table with
## room to grow.
##
## The `T` cases draw 20 rows of T = n and 4n rows (multiples of the 768
## entries a chunk of the ordered keys holds when built whole; see
## `EngineTurn.sizes`): the same commands, no more retained, at most a
## fixed 64 more bytes requested, and exactly the rows created, moved and
## removed and the evaluations the window's change names, the same at both
## sizes. The `W` cases page down and scroll by one a window of W = n and
## 4n rows of a table of 6,144: linear in W (fewer than 5 times the bytes).
##
## The `AskFar` case asks a ranged view for the keys of three windows, two of
## them at the end of its order: at n, 4n and 16n rows the turn creates no
## row, evaluates only the page's reader of the answer and requests as many
## bytes. The view's own reading of those windows then passes over exactly
## the chunks of its order, 2, 8 and 32 for the fixed example, and once more
## for each window that starts in a chunk another has read. That pass is
## linear in the chunks, not in the rows, and is the one a scroll makes.
##
## The workloads fit retired instructions: a window change over T from
## 1,536 to 6,144 against `Constant` (the chunk count the position is
## found by, 2 to 8 here, is a pass of a few instructions per chunk beside
## the thousands a drawn row costs; a pass over the rows of the table is
## not), a move against `Logarithmic` (the binary search of the chunks a
## keyed write makes), and a window change over W from 64 to 1,024 against
## `Linear`.
Op : [ScrollOne, PageDown, JumpFar, Shrink, Grow, Move, AskFar, PageDownWide, ScrollOneWide]

Input : { op : Op, size : U64 }

ViewWindow := [ViewWindow]

store = Engine.store(ViewWindow.ViewWindow, { items: Engine.table(Engine.Table.empty({})), query: Engine.cell({}), window: Engine.cell({ start: 0, count: 0 }), answered: Engine.cell(0.U64) }.Engine.Cells)

cells = store.cells()

## The rows of a `W` case's table.
wide_rows : U64
wide_rows = 6144

## The window drawn at mount in a `T` case.
drawn : U64
drawn = 20

## Key k holds 2k.
rows : U64 -> Engine.Table(U64, U64)
rows = |n| Engine.Table.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: 2 * key }))) ?? crash "view-window-scaling: distinct keys refused"

## The table's size and the window's count of a case of size `size`.
shape : Op, U64 -> { t : U64, w : U64 }
shape = |op, size| match op {
	PageDownWide | ScrollOneWide => { t: wide_rows, w: size }
	_ => { t: size, w: drawn }
}

## The measured turn's writes, on a table of `t` rows drawn `w` at a time.
writes : Op, { t : U64, w : U64 } -> List(Engine.Write(_))
writes = |op, { t, w }| match op {
	ScrollOne | ScrollOneWide => [cells.window.set({ start: 1, count: w })]
	PageDown | PageDownWide => [cells.window.set({ start: w, count: w })]
	JumpFar => [cells.window.set({ start: t - w, count: w })]
	Shrink => [cells.window.set({ start: 0, count: w // 2 })]
	Grow => [cells.window.set({ start: 0, count: 2 * w })]
	# Key 5 (row 10) moves between keys 15 and 16 (rows 30 and 32).
	Move => [cells.items.update(|table| table.update(5, |_| 31))]
	# This case fires the list's own event, not the control.
	AskFar => []
}

## The windows `AskFar` reads: a row near the start, and two near the end.
asked_windows : U64 -> List(Engine.Window)
asked_windows = |t| [{ start: 3, count: 1 }, { start: t - 30, count: 10 }, { start: t - 10, count: 10 }]

## The view's ranges in the `AskFar` case. The warm-up turn is the page's
## first and inserts a row, so it gives the order revision 1.
ranges : Op, U64 -> Engine.RowRanges(ctx, U64, _)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
ranges = |op, t| match op {
	AskFar => Ranged(
		Engine.view_ranges({
			event: "pick",
			order: "data-order",
			read: |_| { order: 1, windows: asked_windows(t).map(|window| { tag: {}, window }) },
			on_keys: Engine.handle(
				|found| match found {
					Ok(windows) => [cells.answered.set(windows.map(|{ keys, .. }| keys).join().len())]
					Err(OrderChanged) => crash "view-window-scaling ask-far: the order is not the one the warm-up turn left"
				},
			),
		}),
	)
	_ => Unranged
}

program : Input -> Engine.Program(_)
program = |{ op, size }| {
	{ t, w } = shape(op, size)
	Engine.program_store(
		{},
		|| store.with_initial(cells.items, rows(t)).with_initial(cells.window, { start: 0, count: w }),
		|| Engine.element(
			"div",
			[],
			[
				Engine.element("button", [Engine.test_id("warm"), Engine.on("click", Engine.does([cells.items.update(|table| table.insert(t + 1, 2 * t + 2))]))], []),
				Engine.element("button", [Engine.test_id("back"), Engine.on("click", Engine.does([cells.window.set({ start: 0, count: w })]))], []),
				Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.does(writes(op, { t, w })))], []),
				Engine.element("p", [], [Engine.text_s(cells.answered.signal().map(|n| n.to_str()))]),
				Engine.element(
					"ul",
					[Engine.test_id("list")],
					[
						# A row's text is its row modulo 3,072, so the rows at
						# the end of tables of 1,536 k rows read alike.
						Engine.table_view(
							cells.items,
							{ query: cells.query.signal(), plan: |_| { keep: |_, _| Bool.True, sort: |_, row| row }, window: cells.window.signal(), ranges: ranges(op, t) },
							|_key, row| Engine.element("li", [], [Engine.text_s(row.signal().map(|r| (r % 3072).to_str()))]),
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
mounted = |op| |size| if (op == AskFar) EngineTurn.mount_on(program({ op, size }), { before: ["warm"], aimed: "list", event: "pick", payload: "ask".to_utf8() }) else EngineTurn.mount(program({ op, size }), { before: if (op == PageDownWide) ["warm", "turn", "back"] else ["warm"], aimed: "turn" })

name_of : Op -> Str
name_of = |op| match op {
	ScrollOne => "scroll-one"
	PageDown => "page-down"
	JumpFar => "jump-far"
	Shrink => "shrink"
	Grow => "grow"
	Move => "move"
	AskFar => "ask-far"
	PageDownWide => "page-down-wide"
	ScrollOneWide => "scroll-one-wide"
}

## The work a turn of a case of size `size` names: the rows the window's
## change creates, moves and removes, and the evaluations: one of the
## site's reading of the window cell when it is written, one for each
## created row's text and, for the move, the two placements of the written
## key (its row before and after) and its drawn row's text.
expected : Op, U64 -> { evals : U64, created : U64, moved : U64, removed : U64 }
expected = |op, size| match op {
	ScrollOne | ScrollOneWide => { evals: 1 + 1, created: 1, moved: 0, removed: 1 }
	PageDown | JumpFar => { evals: 1 + drawn, created: drawn, moved: 0, removed: drawn }
	Shrink => { evals: 1, created: 0, moved: 0, removed: drawn // 2 }
	Grow => { evals: 1 + drawn, created: drawn, moved: 0, removed: 0 }
	Move => { evals: 2 + 1, created: 0, moved: 1, removed: 0 }
	# The page's reader of the answer.
	AskFar => { evals: 1, created: 0, moved: 0, removed: 0 }
	PageDownWide => { evals: 1 + size, created: size, moved: 0, removed: size }
}

## Whether a case's measure is the table (`T`), so its turn must cost the
## same at both sizes, or the window (`W`), linear in it.
by_window : Op -> Bool
by_window = |op| match op {
	PageDownWide | ScrollOneWide => Bool.True
	_ => Bool.False
}

test! : Input => Fuzz.Outcome
test! = |{ op, size: n }| {
	name = "view-window-scaling ${name_of(op)}"
	for at in [n, 4 * n] {
		{ evals, rows_created: created, rows_moved: moved, rows_removed: removed, .. } = EngineTurn.work(mounted(op)(at))
		got = { evals, created, moved, removed }
		if got != expected(op, at) {
			crash "${name}: work: a turn at ${at.to_str()} did ${Str.inspect(got)}, but the window's change names ${Str.inspect(expected(op, at))}"
		}
	}
	if op == AskFar {
		for size in [n, 4 * n, 16 * n] {
			table = TableCore.Table.from_list((0.U64).until(size).fold(List.with_capacity(size), |acc, key| acc.append({ key, row: 2 * key }))) ?? crash "view-window-scaling: distinct keys refused"
			view = View.build(table, { query: { keep: |_, _| Bool.True, sort: |_, row| row }, window: { start: 0, count: drawn }, limit: 1024, site: name })
			{ keys, passed } = view.keys_at(asked_windows(size))
			# The first and second windows each leave the pass in a chunk that
			# the next one reads on from.
			if keys.join().len() != 21 or view.chunk_count() != size.div_ceil_by(768) or passed != view.chunk_count() + 2 {
				crash "${name}: steps: windows of ${size.to_str()} rows passed ${passed.to_str()} chunks of ${view.chunk_count().to_str()} for ${keys.join().len().to_str()} keys"
			}
		}
		_ = EngineTurn.gate!({ name, n: 4 * n, setup: mounted(op), bytes: Flat(64), commands: Same })
	}
	if by_window(op) {
		EngineTurn.gate!({ name, n, setup: mounted(op), bytes: Below(5), commands: Any })
	} else {
		EngineTurn.gate!({ name, n, setup: mounted(op), bytes: Flat(64), commands: Same })
	}
}

ops : List(Op)
ops = [ScrollOne, PageDown, JumpFar, Shrink, Grow, Move, AskFar, PageDownWide, ScrollOneWide]

## The two sizes a case's fixed examples measure.
example_sizes : Op -> List(U64)
example_sizes = |op| if (by_window(op)) [64, 256] else [1536, 6144]

fuzz_target = Fuzz.target_with!({
	name: "view-window-scaling",
	examples: ops.map(|op| example_sizes(op).map(|n| Fuzz.example({ name: "${name_of(op)}-${n.to_str()}", revision: "1", make: || { op, size: n } }))).join(),
	generator: Fuzz.map(
		Fuzz.u8,
		|byte| {
			op = ops.get(byte.to_u64() % ops.len()) ?? ScrollOne
			k = (byte.to_u64() // ops.len()) % 4 + 1
			{ op, size: if (by_window(op)) 64 * k else 1536 * k }
		},
	),
	test!,
	show: Str.inspect,
})

## The window sizes a `W` workload sweeps, on a table of 6,144 rows.
window_sizes : List(U64)
window_sizes = [64, 128, 256, 512, 1024]

growth : Op -> Target.Growth
growth = |op| match op {
	Move | JumpFar | AskFar => Logarithmic
	PageDownWide | ScrollOneWide => Linear
	_ => Constant
}

## One `bench` workload per case: one turn over `EngineTurn.sizes` rows of
## the table, or over `window_sizes` rows drawn.
bench_workloads : List(Target)
bench_workloads = ops.map(|op| EngineTurn.workload({ name: "view-window ${name_of(op)}", cases: if (by_window(op)) window_sizes else EngineTurn.sizes, setup: mounted(op), max_growth: growth(op) }))

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzViewWindowScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

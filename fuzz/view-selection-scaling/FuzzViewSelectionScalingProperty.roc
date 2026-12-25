import star.Fuzz
import star.Target
import engine.Engine
import harness.EngineTurn

## A change of a keyed selection re-evaluates the rows it names, however
## many rows are drawn. `engine/design.md`'s complexity budget gives "Keyed
## selection change (`keyed`, `keyed_maybe`)" two rows re-evaluated, found
## by two lookups in the site's index, never O(L) or O(W) row
## re-evaluation, and "A turn that writes J keys of a table read by
## `keyed_table`" J lookups and at most J row evaluations when J is less
## than the rows drawn.
##
## The page is a store holding a table of T rows drawn whole by a table
## view (`Engine.every_row`, so W = T and a cost in the rows drawn is a cost
## in T), a selected key, a focused key and a table of picked keys; each
## drawn row reads all four selections into its attributes. One click is a
## decision: `keyed` moves the selected key from key 3 to key 7, `keyed-maybe`
## moves the focus from key 3 to key 7, `keyed-table` picks key 7. The rows
## are those of a selectable table: `select-row` makes key 7 the only selected
## row where none was, and `add-row` adds it. `key-press` is Shift-Down with
## half the rows selected: the event of the list makes the range a row longer.
## Its commands name the place of the new row, so they are not compared.
## `key-press-scrolled` is the same with 40 rows drawn, as a long list has them,
## and the range ends outside them. Here T is the table alone, so this case also
## holds in a build that is not specialized. `key-press-headings` is that with
## the range beside headings, half the table of them: the press before has read
## them to find where the range ends, and this one doesn't again. `lift-row` begins
## to drag a row of a long list, and `drop-row` lets it go in the middle of it, where the app writes a text.
##
## The property measures each case at T = n and 4n: exactly 2 evaluations
## for a selection that moves (the row it leaves and the row it selects)
## and 1 for a picked key, no row created, moved or removed, the same
## commands, no more retained and at most a fixed 64 more bytes requested.
## The workloads fit retired instructions over T from 1,536 to 12,288 rows
## drawn against `Constant`. A key press and a drop find rows by their place
## in the order, which passes over the sizes of its chunks (`Seq.read_windows`).
## Those are fitted against `Linear` over more rows, and `Scaling.per_row_bounds`
## holds their growth to far less than a pass over the rows.
Op : [Keyed, KeyedMaybe, KeyedTable, SelectRow, AddRow, KeyPress, KeyPressScrolled, KeyPressHeadings, LiftRow, DropRow]

Input : { op : Op, rows : U64 }

ViewSelection := [ViewSelection]

store = Engine.store(
	ViewSelection.ViewSelection,
	{
		items: Engine.selectable_table({ rows: Engine.Table.empty({}), selectable: |_, row| row != heading }),
		picked: Engine.table(Engine.Table.empty({})),
		selected: Engine.cell(3.U64),
		focus: Engine.cell(Selected(3.U64)),
		dropped: Engine.cell(0.U64),
	}.Engine.Cells,
)

cells = store.cells()

## The value of a row that can't be selected.
heading : U64
heading = U64.highest

## `n` rows, the first `headings` of them headings.
rows : U64, U64 -> Engine.Table(U64, U64)
rows = |n, headings| Engine.Table.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: if (key < headings) heading else key }))) ?? crash "view-selection-scaling: distinct keys refused"

## The measured turn's writes.
writes : Op -> List(Engine.Write(_))
writes = |op| match op {
	Keyed => [cells.selected.set(7)]
	KeyedMaybe => [cells.focus.set(Selected(7))]
	KeyedTable => [cells.picked.update(|table| table.insert(7, {}))]
	SelectRow => [cells.items.selection.select([7])]
	AddRow => [cells.items.selection.add([7])]
	KeyPress | KeyPressScrolled | KeyPressHeadings | LiftRow | DropRow => []
}

program : Input -> Engine.Program(_)
program = |{ op, rows: n }| {
	selected = Engine.keyed(cells.selected.signal(), "selected", "")
	focused = Engine.keyed_maybe(cells.focus.signal(), "focused", "")
	picked = Engine.keyed_table(cells.picked, |held| if (held.is_ok()) "picked" else "")
	in_rows = cells.items.selection.rows()
	Engine.program_store(
		{},
		|| store.with_initial(cells.items.rows, rows(n, if (op == KeyPressHeadings) n // 2 else 0)),
		|| Engine.element(
			"div",
			[],
			[
				Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.does(writes(op)))], []),
				Engine.element("button", [Engine.test_id("half"), Engine.on("click", Engine.does([cells.items.selection.select(if (op == KeyPressHeadings) [n // 2] else (0.U64).until(n // 2).fold([], |acc, key| acc.append(key)))]))], []),
				Engine.element("p", [Engine.attr_s("title", cells.dropped.signal().map(|count| count.to_str()))], []),
				Engine.element(
					"ul",
					[Engine.test_id("list")],
					[
						Engine.table_view(
							cells.items.rows,
							{ query: Engine.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key }, window: Engine.const(if (draws_all(op)) Engine.every_row else { start: 0, count: 40 }), ranges: Selecting(Engine.row_gestures(cells.items, { event: "click", order: "data-order", answer: "data-answer", read: |_| { number: 1, order: 0, gesture: if (op == DropRow) Drop(At(n // 2)) else Step({ by: 1, extend: True }) }, on_move: Runs(Engine.handle(|{ keys, .. }| [cells.dropped.set(keys.len())])) })) },
							|_key, _row| Engine.element("li", [Engine.class_s(selected.select()), Engine.attr_s("data-focus", focused.select()), Engine.attr_s("data-picked", picked.select()), Engine.attr_s("data-row", in_rows.select().map(|is| if (is) "selected" else ""))], []),
						),
					],
				),
			].concat(if (is_drag(op)) [other_list] else []),
		),
	)
}

## The list that a row is dragged from.
other_list = Engine.element(
	"ul",
	[Engine.test_id("other")],
	[
		Engine.table_view(
			cells.items.rows,
			{ query: Engine.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key }, window: Engine.const({ start: 0, count: 40 }), ranges: Selecting(Engine.row_gestures(cells.items, { event: "click", order: "data-order", answer: "data-answer", read: |_| { number: 1, order: 0, gesture: Lift(3) } })) },
			|_, _| Engine.element("li", [], []),
		),
	],
)

is_drag : Op -> Bool
is_drag = |op| op == LiftRow or op == DropRow

draws_all : Op -> Bool
draws_all = |op| match op {
	KeyPressScrolled | KeyPressHeadings | LiftRow | DropRow => False
	_ => True
}

is_press : Op -> Bool
is_press = |op| match op {
	KeyPress | KeyPressScrolled | KeyPressHeadings | LiftRow | DropRow => True
	_ => False
}

## A page of `n` rows, aimed at the measured turn.
mounted : Op -> (U64 -> EngineTurn.Mounted(_))
mounted = |op| |n| EngineTurn.mount(
	program({ op, rows: n }),
	match op {
		KeyPress | KeyPressScrolled | KeyPressHeadings => { before: ["half", "list"], aimed: "list" }
		LiftRow => { before: [], aimed: "other" }
		DropRow => { before: ["other"], aimed: "list" }
		_ => { before: [], aimed: "turn" }
	},
)

name_of : Op -> Str
name_of = |op| match op {
	Keyed => "keyed"
	KeyedMaybe => "keyed-maybe"
	KeyedTable => "keyed-table"
	SelectRow => "select-row"
	AddRow => "add-row"
	KeyPress => "key-press"
	KeyPressScrolled => "key-press-scrolled"
	KeyPressHeadings => "key-press-headings"
	LiftRow => "lift-row"
	DropRow => "drop-row"
}

## The rows a case's selection names.
evaluations : Op -> U64
evaluations = |op| match op {
	Keyed | KeyedMaybe => 2
	KeyedTable | SelectRow | AddRow | KeyPress | DropRow => 1
	KeyPressScrolled | KeyPressHeadings | LiftRow => 0
}

test! : Input => Fuzz.Outcome
test! = |{ op, rows: n }| {
	name = "view-selection-scaling ${name_of(op)}"
	for at in [n, 4 * n] {
		{ evals, rows_created: created, rows_moved: moved, rows_removed: removed, .. } = EngineTurn.work(mounted(op)(at))
		got = { evals, created, moved, removed }
		want = { evals: evaluations(op), created: 0, moved: 0, removed: 0 }
		if got != want {
			crash "${name}: work: a turn at ${at.to_str()} rows drawn did ${Str.inspect(got)}, but the selection names ${Str.inspect(want)}"
		}
	}
	EngineTurn.gate!({ name, n, setup: mounted(op), bytes: Flat(64), commands: if (is_press(op)) Any else Same })
}

ops : List(Op)
ops = [Keyed, KeyedMaybe, KeyedTable, SelectRow, AddRow, KeyPress, KeyPressScrolled, KeyPressHeadings, LiftRow, DropRow]

fuzz_target = Fuzz.target_with!({
	name: "view-selection-scaling",
	examples: ops.map(|op| [1536.U64, 3072].map(|n| Fuzz.example({ name: "${name_of(op)}-${n.to_str()}", revision: "1", make: || { op, rows: n } }))).join(),
	generator: {
		op: Fuzz.map(Fuzz.u8, |byte| ops.get(byte.to_u64() % ops.len()) ?? Keyed),
		rows: Fuzz.map(Fuzz.u64_in(1, 4), |k| 768 * k),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## The rows drawn a workload sweeps: every row of the table is mounted
## before each run, so the sweep stops at 12,288.
drawn_sizes : List(U64)
drawn_sizes = [1536, 3072, 6144, 12288]

## The rows of the table for a turn that finds rows by their place. An order
## of fewer rows has so few chunks that one more shows as a step.
placed_sizes : List(U64)
placed_sizes = [6144, 12288, 24576, 49152, 98304]

finds_places : Op -> Bool
finds_places = |op| match op {
	KeyPress | KeyPressScrolled | KeyPressHeadings | DropRow => True
	_ => False
}

## One `bench` workload per selection: one turn on a page of each size.
bench_workloads : List(Target)
bench_workloads = ops.map(
	|op| {
		(cases, max_growth) = if (finds_places(op)) (placed_sizes, Linear) else (drawn_sizes, Constant)
		EngineTurn.workload({ name: "view-selection ${name_of(op)}", cases, setup: mounted(op), max_growth })
	},
)

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzViewSelectionScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

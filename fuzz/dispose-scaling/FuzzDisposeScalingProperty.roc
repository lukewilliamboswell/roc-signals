import star.Fuzz
import star.Target
import engine.Engine
import harness.EngineTurn

## Disposing a scope costs its own size and nothing outside it, and leaks
## nothing. `engine/design.md`'s complexity budget states a `when`/`switch`
## flip and a `remount_on` key change as O(disposed + mounted subtree), and
## "Dispose a scope" as O(scope size) with no "work outside the scope". A
## row is disposed by the change of its site's rows, which has its own
## budget: an `each` list change compares the list, O(L) ("`each` is honest
## about its cost"), and evaluates and rebuilds only the rows it changed; a
## keyed write to a table, per table view, is a search of the ordered keys
## and a move inside one chunk, "O(W) more when a change reaches the
## window" (`View.window_changes` compares the two windows), never a pass
## over the table.
##
## The page is a store and one site: a `when`, a `switch` or a
## `remount_on` over a subtree of n elements, each with a text hole that
## reads a cell; an `each` of n rows; or a table view of a table of n rows
## that draws every row (`view-row`: W = n) or a fixed window of its first
## 20 (`view-row-windowed`). One control is clicked: it flips the `when`
## (`when-hide`, `when-show`), flips the `switch` between two subtrees of n
## elements, remounts the `remount_on`, or removes and puts back the row at
## position 5 of the `each` or key 5 of the table.
##
## Each case is measured twice at n and 4n. Its turn (`EngineTurn.gate_work!`):
## exact scope and row counts and signal reads (the subtree's n holes on a
## mount, none on a disposal); requested bytes below five times (linear)
## for a subtree and a view that draws every row, and within a fixed 64
## more at 4n for the `each`'s row and the windowed view's; no more
## retained (a mounted subtree is retained in proportion to its size); and
## the same commands for a row (a subtree's reused node ids follow its
## size). And its cycle (`EngineTurn.cycle!`): mounting and disposing the
## subtree or the row again, after one cycle warmed the page, leaves
## exactly as many live allocations and bytes as it found. The workloads
## fit the turn's retired instructions against `Linear` for a subtree, the
## `each` (its comparison) and the view that draws every row (its two
## windows), and `Logarithmic` for the windowed view's row (the search of
## the ordered keys).
Case : [WhenHide, WhenShow, Switch, Remount, EachRow, ViewRow, ViewWindowed]

Input : { case : Case, size : U64 }

DisposeRoom := [DisposeRoom]

store = Engine.store(
	DisposeRoom.DisposeRoom,
	{
		shown: Engine.cell(Bool.False),
		pick: Engine.cell(0.U8),
		generation: Engine.cell(0.U64),
		label: Engine.cell("x"),
		items: Engine.cell([]),
		rows: Engine.table(Engine.Table.empty({})),
		query: Engine.cell({}),
	}.Engine.Cells,
)

cells = store.cells()

## A subtree of n elements, `li` or (`alt`) `span`, each with a text hole
## on `label`.
subtree = |n, alt| Engine.element(
	"div",
	[],
	(0.U64).until(n).fold(
		List.with_capacity(n),
		|acc, _| {
			text = Engine.text_s(cells.label.signal())
			acc.append(if (alt) Engine.element("span", [], [text]) else Engine.element("li", [], [text]))
		},
	),
)

key : U64 -> Str
key = |id| (1000000 + id).to_str()

## The `each` list without its item 5, or with it back at position 5.
toggle_item : List(U64) -> List(U64)
toggle_item = |list| match list.get(5) {
	Ok(5) => list.drop_at(5)
	_ => list.take_first(5).append(5).concat(list.drop_first(5))
}

toggle_row : Engine.Table(U64, U64) -> Engine.Table(U64, U64)
toggle_row = |t| if (t.contains(5)) t.remove(5) else t.insert(5, 1000005)

table : U64 -> Engine.Table(U64, U64)
table = |n| Engine.Table.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, k| acc.append({ key: k, row: 1000000 + k }))) ?? crash "dispose-scaling: distinct keys refused"

turn_button = |write| Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.does([write]))], [])

program : Input -> Engine.Program(_)
program = |{ case, size: n }| Engine.program_store(
	{},
	|| store.with_initial(cells.items, (0.U64).until(n).fold(List.with_capacity(n), |acc, k| acc.append(k))).with_initial(cells.rows, table(n)),
	|| {
		(write, site) = match case {
			WhenHide | WhenShow => (cells.shown.update(|b| !b), Engine.when(cells.shown.signal(), || subtree(n, Bool.False), || Engine.element("p", [], [])))
			Switch => (cells.pick.update(|p| 1 - p), Engine.switch(cells.pick.signal(), [0, 1], |p| subtree(n, p != 0)))
			Remount => (cells.generation.update(|g| g + 1), Engine.remount_on(cells.generation.signal(), || subtree(n, Bool.False)))
			EachRow => (cells.items.update(toggle_item), Engine.each(cells.items.signal().map(|list| Engine.Rows.distinct(list, key)), |row| Engine.element("li", [], [Engine.text_s(row.key())])))
			ViewRow | ViewWindowed => (
				cells.rows.update(toggle_row),
				Engine.table_view(
					cells.rows,
					{ query: cells.query.signal(), plan: |_| { keep: |_, _| Bool.True, sort: |k, _| k }, window: Engine.const(if (case == ViewRow) Engine.every_row else { start: 0, count: 20 }) },
					|_key, row| Engine.element("li", [], [Engine.text_s(row.signal().map(U64.to_str))]),
				),
			)
		}
		Engine.element("div", [], [turn_button(write), Engine.element("ul", [], [site])])
	},
)

## The clicks before the measured turn: a cycle of the case, then, for a
## hide or a flip, the click that leaves the subtree to be disposed shown.
before : Case -> List(Str)
before = |case| match case {
	WhenHide => ["turn", "turn", "turn"]
	WhenShow | Switch | EachRow | ViewRow | ViewWindowed => ["turn", "turn"]
	Remount => ["turn"]
}

## The clicks of one cycle: a `when` shown and hidden, a `switch` there and
## back, a remount, a row removed and put back.
cycle_turns : Case -> U64
cycle_turns = |case| if (case == Remount) 1 else 2

turned : Case -> (U64 -> EngineTurn.Mounted(_))
turned = |case| |n| EngineTurn.mount(program({ case, size: n }), { before: before(case), aimed: "turn" })

## A page that has run one cycle, ready for the next: hidden, at the first
## case, or with the row in place.
cycled : Case -> (U64 -> EngineTurn.Mounted(_))
cycled = |case| |n| EngineTurn.mount(program({ case, size: n }), { before: if (case == Remount) ["turn"] else ["turn", "turn"], aimed: "turn" })

## The work of the measured turn at size `n`. Every turn reads its site's
## signal once; a `when` hide mounts an empty branch.
work : Case -> (U64 -> EngineTurn.Work)
work = |case| |n| {
	none = { rows_created: 0, rows_removed: 0, rows_reused: 0, rows_updated: 0, rows_moved: 0, scopes_created: 0, scopes_disposed: 0, evals: 1 }
	match case {
		WhenHide => { ..none, scopes_created: 1, scopes_disposed: 1 }
		WhenShow | Switch | Remount => { ..none, scopes_created: 1, scopes_disposed: 1, evals: 1 + n }
		EachRow => { ..none, rows_removed: 1, rows_reused: n - 1, scopes_disposed: 1 }
		ViewRow => { ..none, rows_removed: 1, scopes_disposed: 1 }
		# Key 20 enters the window as key 5 leaves it, and its hole is read.
		ViewWindowed => { ..none, rows_created: 1, rows_removed: 1, scopes_created: 1, scopes_disposed: 1, evals: 2 }
	}
}

name_of : Case -> Str
name_of = |case| match case {
	WhenHide => "when-hide"
	WhenShow => "when-show"
	Switch => "switch"
	Remount => "remount"
	EachRow => "each-row"
	ViewRow => "view-row"
	ViewWindowed => "view-row-windowed"
}

## A row disposed whose turn allocates nothing that grows with the site.
flat : Case -> Bool
flat = |case| case == ViewWindowed

test! : Input => Fuzz.Outcome
test! = |{ case, size: n }| {
	name = "dispose-scaling ${name_of(case)}"
	_ = EngineTurn.gate_work!({
		name,
		n,
		setup: turned(case),
		bytes: if (flat(case)) Flat(64) else Below(5),
		retains: if (case == WhenShow or case == Switch or case == Remount) Below(5) else Flat(64),
		commands: if (case == EachRow or case == ViewRow or case == ViewWindowed) Same else Any,
		work: work(case),
	})
	EngineTurn.cycle!({ name, n, setup: cycled(case), turns: cycle_turns(case) })
}

cases : List(Case)
cases = [WhenHide, WhenShow, Switch, Remount, EachRow, ViewRow, ViewWindowed]

fuzz_target = Fuzz.target_with!({
	name: "dispose-scaling",
	examples: cases.map(|case| [1536.U64, 6144].map(|n| Fuzz.example({ name: "${name_of(case)}-${n.to_str()}", revision: "1", make: || { case, size: n } }))).join(),
	generator: {
		case: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 7 {
				0 => WhenHide
				1 => WhenShow
				2 => Switch
				3 => Remount
				4 => EachRow
				5 => ViewRow
				_ => ViewWindowed
			},
		),
		size: Fuzz.map(Fuzz.u64_in(1, 8), |k| 768 * k),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## One `bench` workload per case: one turn on a page of size n over
## `EngineTurn.sizes`.
bench_workloads : List(Target)
bench_workloads = cases.map(|case| EngineTurn.workload({ name: "dispose ${name_of(case)}", cases: EngineTurn.sizes, setup: turned(case), max_growth: if (case == ViewWindowed) Logarithmic else Linear }))

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzDisposeScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

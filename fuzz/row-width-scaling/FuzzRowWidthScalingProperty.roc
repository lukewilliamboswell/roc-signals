import star.Fuzz
import star.Target
import engine.Engine
import harness.EngineTurn
import pf.Html

## Mounting or disposing one row of an `each` costs the row's own size:
## `engine/design.md`'s complexity budget states an `each` list change as
## O(K) row evaluations and DOM commands beside its comparison, and
## "Dispose a scope" as O(scope size). Here the list is short and fixed
## and the row is wide: each row is an element with one text hole and w
## static `Html` paragraphs of fixed text and a class, in groups of 128 (a
## row template allows an element at most 255 children), so
## the row's size, not the list's, is what grows.
##
## The page is a store holding a list of four items drawn by that `each`.
## One click adds a fifth item at the end (`mount`), or removes it
## (`dispose`); a warm-up cycle before it adds and removes it once, so the
## site's columns and the command buffer have their room.
##
## The property measures the turn at w and 4w: the exact rows created and
## removed, scopes and signal reads (one hole a row, however wide), the
## same commands, and no more bytes requested or retained than a fixed 64
## more at 4w: a row is drawn by one `INST` of the template its site
## compiled once at mount, and its static children hold no storage of the
## row's, so neither its commands nor its allocations grow with them; and
## the cycle (`EngineTurn.cycle!`) leaves
## exactly as many live allocations and bytes as it found. The workloads
## fit the turn's retired instructions over w from 1,536 to 24,576 against
## `Linear`.
Case : [Mount, Dispose]

Input : { case : Case, width : U64 }

WidthRoom := [WidthRoom]

## `unread` is never read: a store's record builder takes two fields.
store = Engine.store(WidthRoom.WidthRoom, { items: Engine.cell([0.U64, 1, 2, 3]), unread: Engine.cell({}) }.Engine.Cells)

cells = store.cells()

## The list with item 4 at its end, or without it.
toggle : List(U64) -> List(U64)
toggle = |list| if (list.len() > 4) list.drop_last(1) else list.append(4)

## `width` static paragraphs in groups of 128: a row template allows an
## element at most 255 children.
groups = |width| (0.U64).until(width // 128).fold(
	List.with_capacity(width // 128),
	|acc, _| acc.append(Html.div("group", (0.U64).until(128).fold(List.with_capacity(128), |kids, _| kids.append(Html.p("x", "cell"))))),
)

program : Input -> Engine.Program(_)
program = |{ width, case: _ }| Engine.program_store(
	{},
	|| store,
	|| Engine.element(
		"div",
		[],
		[
			Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.does([cells.items.update(toggle)]))], []),
			Engine.element(
				"ul",
				[],
				[
					Engine.each(
						cells.items.signal().map(|list| Engine.Rows.distinct(list, |id| (1000000 + id).to_str())),
						|row| Engine.element("li", [], [Engine.text_s(row.key())].concat(groups(width))),
					),
				],
			),
		],
	),
)

## A page of rows `width` wide, warmed by one cycle, aimed at the measured
## turn: a mount, or (after one more click) a disposal.
turned : Case -> (U64 -> EngineTurn.Mounted(_))
turned = |case| |w| EngineTurn.mount(program({ case, width: w }), { before: if (case == Mount) ["turn", "turn"] else ["turn", "turn", "turn"], aimed: "turn" })

## The turn's work: one row created or removed, its scope, the list read
## and, for a mount, the row's one hole.
work : Case -> (U64 -> EngineTurn.Work)
work = |case| |_| match case {
	Mount => { rows_created: 1, rows_removed: 0, rows_reused: 4, rows_updated: 0, rows_moved: 0, scopes_created: 1, scopes_disposed: 0, evals: 2 }
	Dispose => { rows_created: 0, rows_removed: 1, rows_reused: 4, rows_updated: 0, rows_moved: 0, scopes_created: 0, scopes_disposed: 1, evals: 1 }
}

name_of : Case -> Str
name_of = |case| match case {
	Mount => "mount"
	Dispose => "dispose"
}

test! : Input => Fuzz.Outcome
test! = |{ case, width: w }| {
	name = "row-width-scaling ${name_of(case)}"
	_ = EngineTurn.gate_work!({ name, n: w, setup: turned(case), bytes: Flat(64), retains: Flat(64), commands: Same, work: work(case) })
	EngineTurn.cycle!({ name, n: w, setup: turned(Mount), turns: 2 })
}

cases : List(Case)
cases = [Mount, Dispose]

fuzz_target = Fuzz.target_with!({
	name: "row-width-scaling",
	examples: cases.map(|case| [1536.U64, 6144].map(|w| Fuzz.example({ name: "${name_of(case)}-${w.to_str()}", revision: "1", make: || { case, width: w } }))).join(),
	generator: {
		case: Fuzz.map(Fuzz.u8, |byte| if (byte % 2 == 0) Mount else Dispose),
		width: Fuzz.map(Fuzz.u64_in(1, 8), |k| 768 * k),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## One `bench` workload per case: one turn on rows of width w over
## `EngineTurn.sizes`, its instructions at most linear in w.
bench_workloads : List(Target)
bench_workloads = cases.map(|case| EngineTurn.workload({ name: "row-width ${name_of(case)}", cases: EngineTurn.sizes, setup: turned(case), max_growth: Linear }))

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzRowWidthScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

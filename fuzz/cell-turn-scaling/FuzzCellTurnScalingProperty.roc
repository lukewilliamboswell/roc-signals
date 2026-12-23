import star.Fuzz
import star.Target
import engine.Engine
import harness.EngineTurn

## A turn that writes a store cell or a local state costs its readers and
## the path to them, never the rest of the page (`engine/design.md`,
## "Complexity budget": "Write a local state", "Write a store cell", "Route
## an event to its handler", "Write several things in one event (`also`)",
## "Apply a decision's list"). Each case is an app-like page at a size n,
## one click of whose `turn` button is the measured turn; a warm-up click
## of the same button first leaves the page in the state any later turn
## finds it in. The property measures the turn at n and 4n through the
## host's driver (`fuzz/scaling-harness`): its requested bytes, its
## commands, what it retains, the app closures it evaluates, which must be
## exactly the readers of what it wrote at both sizes, and the readers its
## pass goes over to find them, which follow neither the width of a block
## (`CellFlat`, `FanOut`) nor that of a row's template (`RowItem`,
## `RowCell`), as long as either is wide enough to have an index. The
## workloads fit its retired instructions over sizes a factor of 16 apart
## against the class the budget states.
##
## Beside unrelated work, n is that work's size and the turn's cost must not
## follow it: n static siblings, a table view drawing every one of n rows,
## and n readers of unrelated cells.
##
## - `Cell`: a decision writes a counter cell read by one text; the
##   unrelated work sits under a site of its own, which the root's pass
##   skips by its reads.
## - `CellWord1`: writes cell 0 (`count`, word 0 bit 0) while a direct reader
##   and n grouped readers read cell 64 (word 1 bit 0, 64 cells away): under
##   256-cell read signatures they do not collide, so only cell 0's reader
##   evaluates (`evals == 1`) with constant bytes and instructions.
## - `CellFlat`: the same, with the unrelated readers as holes of the root
##   block itself, which finds the one reader in its index
##   (`engine/Readers.roc`).
## - `Overlap`: writes two cells, read by three holes of the root block, one
##   of them reading both, before n unrelated ones. Each is evaluated once.
##   The smallest page tests its readers one by one and the next has an
##   index, so the same commands at both show that the index keeps the
##   order of a scan.
## - `Several`: writes eight cells, each read by four holes of the root block,
##   before n unrelated ones. Their positions are merged once for the write,
##   and the readers gone over include that merge, so a search repeated for
##   each reader would show.
## - `State`: a local state's handler writes it, read by one text, beside
##   the unrelated work and n sibling states, each read by a text of its
##   own: the pass starts at the written state's site and never visits a
##   sibling's readers.
## - `NestedState`: a local state nested inside outer states over a 73-cell
##   store holding an n-row table and an n-element list writes only the inner
##   local state: boxed `Root(st)` never copies the store during traversal.
## - `ListCell`: a cell holds a list of n numbers and the decision writes
##   one of them, read by one text: the list is written in place.
##
## Along an event's path:
##
## - `Depth`: the handler sits under n nested `when` sites and writes a
##   cell read at the top, so the turn is routed down n sites: linear in n
##   (O(path depth)), with the same commands at every depth. Its bytes are
##   held below linear: a specialized build requests none per site on the
##   path, and a Boxy build a fixed few hundred, as each site it passes
##   answers with a new closure.
## - `Width`: the handler sits under four nested `when` sites and writes a
##   local state there, beside n sibling `when` sites with a handler each:
##   routing costs the path, not its siblings.
## - `FanOut`: the written state's block holds n + 1 child sites. The
##   first holds the button and the one text that reads the state; the
##   others read a cell. The event and then the pass enter the first
##   through the block's child list, which must be updated in place, not
##   copied (roc-lang/roc#13374's shape), so the bytes are flat in n; the
##   pass finds the child that reads the state in the block's index.
##
## Inside rows, whose template has one index for all of them:
##
## - `RowItem`: one of four rows is written, whose template reads it once and
##   an unrelated cell n times.
## - `RowCell`: each of n rows reads the written cell once and an unrelated
##   cell forty times: every row is a reader, so n evaluations.
##
## Decisions and `also`:
##
## - `Decision`: a decision writes n distinct cells of a store of 32, each
##   read by one text: n evaluations and linear in n. Here n is at most 32.
## - `TwoCells`: a decision writes two cells, read together by a `derive`
##   (with one text below it) and by a text, beside the unrelated work:
##   each is evaluated once.
## - `Also`: one click writes a local state and, through `also`, a cell.
##   Inside the state a `derive` of both, a text of both, a `derive` of the
##   state read beside the cell and a `derive` of the cell read beside the
##   state each evaluate once, after every write (design.md, "Glitch
##   freedom and ordering").
##
## The command buffer:
##
## - `LongBatch`: the turn follows one that drew a text of 32n bytes, and
##   requests no more after a long one than after a short one. An engine that
##   let a buffer go for its length would allocate again after the long one.
Case : [Cell, CellWord1, CellFlat, Overlap, Several, State, NestedState, ListCell, Depth, Width, FanOut, Decision, TwoCells, Also, RowItem, RowCell, LongBatch]

Input : { case : Case, n : U64 }

CellRoom := [CellRoom]

## Four counters, as a list of their cells.
four = |_| { w: Engine.cell(0.U64), x: Engine.cell(0.U64), y: Engine.cell(0.U64), z: Engine.cell(0.U64) }.Engine.Cells.map(|h| [h.w, h.x, h.y, h.z])

sixteen = |_| { w: four({}), x: four({}), y: four({}), z: four({}) }.Engine.Cells.map(|h| h.w.concat(h.x).concat(h.y).concat(h.z))

## The store: 73 cells spanning cell words 0 and 1 of the 256-cell read
## signature. `count` is cell 0 (word 0, bit 0) and `extra` index 23 is cell 64
## (word 1, bit 0), so writing `count` must not wake readers of cell 64.
store = Engine.store(
	CellRoom.CellRoom,
	{
		count: Engine.cell(0.U64),
		other: Engine.cell(0.U64),
		more: Engine.cell(0.U64),
		flag: Engine.cell(Bool.True),
		values: Engine.cell([]),
		a: Engine.cell(0.U64),
		b: Engine.cell(0.U64),
		items: Engine.table(Engine.Table.empty({})),
		query: Engine.cell({}),
		many: { l: sixteen({}), r: sixteen({}) }.Engine.Cells.map(|h| h.l.concat(h.r)),
		extra: { l: sixteen({}), r: sixteen({}) }.Engine.Cells.map(|h| h.l.concat(h.r)),
	}.Engine.Cells,
)

cells = store.cells()

## Cell 64 (word 1, bit 0): shares bit position 0 with `cells.count` (cell 0)
## modulo 64, exercising non-collision across the 256-cell signature words.
cell_64 = cells.extra.get(23) ?? crash "cell-turn-scaling: extra has 32 cells"

inc : U64 -> U64
inc = |v| v + 1

## Key k holds 1,000,000 + k, so every drawn row's text has one width.
rows : U64 -> Engine.Table(U64, U64)
rows = |n| Engine.Table.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: 1000000 + key }))) ?? crash "cell-turn-scaling: distinct keys refused"

repeat : U64, (U64 -> a) -> List(a)
repeat = |n, f| (0.U64).until(n).fold(List.with_capacity(n), |acc, k| acc.append(f(k)))

button = |handler| Engine.element("button", [Engine.test_id("turn"), Engine.on("click", handler)], [])

reader = |value| Engine.element("p", [], [Engine.text_s(value.map(U64.to_str))])

## n static siblings, a table view drawing every one of n rows, and n
## readers of two cells no case writes.
unrelated = |n| [
	Engine.element("ul", [], repeat(n, |_| Engine.element("li", [], [Engine.text("x")]))),
	Engine.element(
		"ul",
		[],
		[
			Engine.table_view(
				cells.items,
				{ query: cells.query.signal(), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key }, window: Engine.const(Engine.every_row) },
				|_key, row| Engine.element("li", [], [Engine.text_s(row.signal().map(U64.to_str))]),
			),
		],
	),
	Engine.element("ol", [], repeat(n, |k| reader(if (k % 2 == 0) cells.other.signal() else cells.more.signal()))),
]

## The unrelated work under a site of its own, whose reads the root's pass
## tests once.
grouped = |n| Engine.state({}, |_| Engine.element("div", [], unrelated(n)))

## `body` under `d` nested `when` sites.
nest = |d, body| if d == 0 {
	body()
} else {
	Engine.when(cells.flag.signal(), || Engine.element("div", [], [nest(d - 1, body)]), || Engine.text(""))
}

## Write one element of a list in place; a list too short is left as it
## is. The list is not named again after the update, which would hold it
## shared and copy it.
bump : List(U64) -> List(U64)
bump = |values| if values.len() <= 7 {
	values
} else {
	values.update(7, inc) ?? crash "cell-turn-scaling: a list longer than 7 has index 7"
}

view = |case, n| match case {
	Cell => Engine.element("div", [], [button(Engine.does([cells.count.update(inc)])), reader(cells.count.signal()), grouped(n)])
	CellWord1 => Engine.element(
		"div",
		[],
		[
			button(Engine.does([cells.count.update(inc)])),
			reader(cells.count.signal()),
			reader(cell_64.signal()),
			Engine.state({}, |_| Engine.element("div", [], [Engine.element("ol", [], repeat(n, |_| reader(cell_64.signal())))].concat(unrelated(n)))),
		],
	)
	CellFlat => Engine.element("div", [], [button(Engine.does([cells.count.update(inc)])), reader(cells.count.signal())].concat(unrelated(n)))
	Overlap => Engine.element(
		"div",
		[],
		[
			button(Engine.does([cells.a.update(inc), cells.b.update(inc)])),
			reader(cells.b.signal()),
			reader(cells.a.signal().map2(cells.b.signal(), |x, y| x * 1000 + y)),
			reader(cells.a.signal()),
		]
			.concat(unrelated(n)),
	)
	Several => {
		written = cells.many.take_first(8)
		Engine.element(
			"div",
			[],
			[button(Engine.does(written.map(|c| c.update(inc))))]
				.concat(written.map(|c| repeat(4, |_| reader(c.signal()))).join())
				.concat(unrelated(n)),
		)
	}
	State => Engine.element(
		"div",
		[],
		[Engine.state(0.U64, |s| Engine.element("div", [], [button(s.update(inc)), reader(s.signal())]))]
			.concat(unrelated(n))
			.concat(repeat(n, |_| Engine.state(0.U64, |t| reader(t.signal())))),
	)
	NestedState => Engine.element(
		"div",
		[],
		[
			Engine.state(
				0.U64,
				|outer| Engine.state(
					0.U64,
					|inner| Engine.element("div", [], [button(inner.update(inc)), reader(inner.signal()), reader(outer.lift().signal())]),
				),
			),
			grouped(n),
		],
	)
	ListCell => Engine.element("div", [], [button(Engine.does([cells.values.update(bump)])), reader(cells.values.signal().map(|l| l.get(7) ?? 0))])
	Depth => Engine.element("div", [], [reader(cells.count.signal()), nest(n, || button(Engine.does([cells.count.update(inc)])))])
	Width => Engine.element(
		"div",
		[],
		[nest(4, || Engine.state(0.U64, |s| Engine.element("div", [], [button(s.update(inc)), reader(s.signal())])))]
			.concat(repeat(n, |_| Engine.when(cells.flag.signal(), || Engine.element("button", [Engine.on("click", Engine.does([]))], []), || Engine.text("")))),
	)
	FanOut => Engine.state(
		0.U64,
		|s| Engine.element(
			"div",
			[],
			[Engine.when(cells.flag.signal(), || Engine.element("div", [], [button(s.update(inc)), reader(s.signal())]), || Engine.text(""))]
				.concat(repeat(n, |_| Engine.when(cells.flag.signal(), || reader(cells.other.signal()), || Engine.text("")))),
		),
	)
	Decision => Engine.element(
		"div",
		[],
		[button(Engine.does(cells.many.take_first(n).map(|c| c.update(inc))))]
			.concat(cells.many.map(|c| reader(c.signal()))),
	)
	TwoCells => Engine.element(
		"div",
		[],
		[
			button(Engine.does([cells.a.update(inc), cells.b.update(inc)])),
			Engine.derive(cells.a.signal().map2(cells.b.signal(), |x, y| x + y), |sum| reader(sum)),
			reader(cells.a.signal().map2(cells.b.signal(), |x, y| x * 1000 + y)),
			grouped(n),
		],
	)
	Also => Engine.element(
		"div",
		[],
		[
			Engine.state(
				0.U64,
				|s| Engine.element(
					"div",
					[],
					[
						button(s.update(inc).also(Engine.does([cells.a.update(inc)]))),
						Engine.derive(s.signal().map2(cells.a.signal(), |x, y| x + y), |sum| reader(sum)),
						reader(s.signal().map2(cells.a.signal(), |x, y| x * 1000 + y)),
						Engine.derive(s.signal(), |inner| reader(inner.map2(cells.a.signal(), |x, y| x * 1000 + y))),
						Engine.derive(cells.a.signal(), |outer| reader(outer.map2(s.lift().signal(), |y, x| x * 1000 + y))),
					],
				),
			),
			grouped(n),
		],
	)
	RowItem => Engine.element(
		"div",
		[],
		[
			button(Engine.does([cells.items.update(|table| table.update(0, inc))])),
			drawn(|row| [reader(row.signal())].concat(repeat(n, |_| reader(cells.other.signal())))),
		],
	)
	RowCell => Engine.element(
		"div",
		[],
		[
			button(Engine.does([cells.count.update(inc)])),
			drawn(|_| [reader(cells.count.signal())].concat(repeat(40, |_| reader(cells.other.signal())))),
		],
	)
	LongBatch => Engine.element(
		"div",
		[],
		[
			button(Engine.does([cells.count.update(inc)])),
			Engine.element("button", [Engine.test_id("fill"), Engine.on("click", Engine.does([cells.other.update(|_| n)]))], []),
			reader(cells.count.signal()),
			Engine.element("p", [], [Engine.text_s(cells.other.signal().map(|length| "x".repeat(length * 32)))]),
		],
	)
}

## The table drawn whole, each row holding `body` of its row.
drawn = |body| Engine.element(
	"ul",
	[],
	[
		Engine.table_view(
			cells.items,
			{ query: cells.query.signal(), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key }, window: Engine.const(Engine.every_row) },
			|_key, row| Engine.element("li", [], body(row)),
		),
	],
)

program : Input -> Engine.Program(_)
program = |{ case, n }| Engine.program_store(
	{},
	|| store.with_initial(cells.items, rows(if (case == RowItem) 4 else n)).with_initial(cells.values, List.repeat(0, n)),
	|| view(case, n),
)

## A page of size `n` after one warm-up click, aimed at the same button. For
## `LongBatch` the long batch comes last.
mounted : Case -> (U64 -> EngineTurn.Mounted(_))
mounted = |case| |n| EngineTurn.mount(program({ case, n }), { before: if (case == LongBatch) ["turn", "fill"] else ["turn"], aimed: "turn" })

name_of : Case -> Str
name_of = |case| match case {
	Cell => "cell"
	CellWord1 => "cell-word1"
	CellFlat => "cell-flat"
	Overlap => "overlap"
	Several => "several"
	State => "state"
	NestedState => "nested-state"
	ListCell => "list-cell"
	Depth => "depth"
	Width => "width"
	FanOut => "fan-out"
	Decision => "decision"
	TwoCells => "two-cells"
	Also => "also"
	RowItem => "row-item"
	RowCell => "row-cell"
	LongBatch => "long-batch"
}

## What each case's gate holds: its bytes between n and 4n, its commands,
## the closures its turn evaluates (a function of n for `Decision`), the
## readers its pass goes over, the
## class of its instructions, the sizes the workload sweeps and the two the
## fixed examples measure.
Rule : { bytes : EngineTurn.Bytes, commands : EngineTurn.Commands, evals : U64 -> U64, tested : U64 -> U64, growth : Target.Growth, cases : List(U64), examples : List(U64) }

rule : Case -> Rule
rule = |case| {
	flat = { bytes: Flat(64), commands: Same, evals: |_| 1, tested: |_| 1, growth: Constant, cases: EngineTurn.sizes, examples: [256, 1024] }
	match case {
		Cell => { ..flat, tested: |_| 2 }
		CellWord1 => { ..flat, tested: |_| 3 }
		CellFlat => flat
		# Four positions merged in one round, then three readers.
		Overlap => { ..flat, evals: |_| 3, tested: |n| if (n + 4 <= 32) n + 4 else 7, examples: [16, 256] }
		# 32 positions merged in three rounds, then 32 readers.
		Several => { ..flat, evals: |_| 32, tested: |_| 128 }
		State => flat
		NestedState => { ..flat, tested: |_| 2 }
		ListCell => flat
		Depth => { ..flat, tested: |_| 2, bytes: Below(5), growth: Linear, cases: [32, 64, 128, 256, 512], examples: [16, 64] }
		Width => flat
		FanOut => { ..flat, tested: |_| 2 }
		Decision => { ..flat, bytes: Below(5), commands: Any, evals: |k| k, tested: |_| 32, growth: Linear, cases: [2, 4, 8, 16, 32], examples: [2, 8] }
		TwoCells => { ..flat, evals: |_| 3, tested: |_| 4 }
		Also => { ..flat, evals: |_| 7, tested: |_| 9 }
		# A row's template holds at most 255 holes.
		RowItem => { ..flat, evals: |_| 3, tested: |n| if (n + 1 <= 32) n + 2 else 2, cases: [15, 30, 60, 120, 240], examples: [7, 60] }
		RowCell => { ..flat, bytes: Below(5), commands: Any, evals: |n| n, tested: |n| n + 1, growth: Linear, cases: [64, 128, 256, 512, 1024], examples: [64, 256] }
		LongBatch => { ..flat, bytes: Flat(0), tested: |_| 2, examples: [64] }
	}
}

test! : Input => Fuzz.Outcome
test! = |{ case, n }| {
	name = "cell-turn-scaling ${name_of(case)}"
	{ bytes, commands, evals, tested, growth: _, cases: _, examples: _ } = rule(case)
	EngineTurn.evaluated({ name, n, setup: mounted(case), expected: evals })
	EngineTurn.tested({ name, n, setup: mounted(case), expected: tested })
	EngineTurn.gate!({ name, n, setup: mounted(case), bytes, commands })
}

all : List(Case)
all = [Cell, CellWord1, CellFlat, Overlap, Several, State, NestedState, ListCell, Depth, Width, FanOut, Decision, TwoCells, Also, RowItem, RowCell, LongBatch]

fuzz_target = Fuzz.target_with!({
	name: "cell-turn-scaling",
	examples: all.map(|case| rule(case).examples.map(|n| Fuzz.example({ name: "${name_of(case)}-${n.to_str()}", revision: "1", make: || { case, n } }))).join(),
	generator: Fuzz.map2(
		Fuzz.u8,
		Fuzz.u64_in(1, 8),
		|byte, k| {
			case = all.get(byte.to_u64() % all.len()) ?? Cell
			{ case, n: k * (rule(case).examples.first() ?? 1) }
		},
	),
	test!,
	show: Str.inspect,
})

## One `bench` workload per case: one turn on a page of each size, its
## instructions held to the class the complexity budget states.
bench_workloads : List(Target)
bench_workloads = all.map(|case| EngineTurn.workload({ name: "cell-turn ${name_of(case)}", cases: rule(case).cases, setup: mounted(case), max_growth: rule(case).growth }))

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzCellTurnScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

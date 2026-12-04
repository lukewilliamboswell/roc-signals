import star.Fuzz
import star.Target
import engine.Engine
import harness.EngineTurn

## A change of a table view's query rebuilds the view in the size of the
## table and nothing more; a write of an equal query or window is pruned;
## and an event that writes the table, the query and the window together
## changes the rows drawn once. `engine/design.md`'s complexity budget gives
## "Change a table view's query" O(T) to filter and a sort of the rows kept,
## its table views section a rebuild "linear in the table" that keeps the
## rows in the window before and after, its rules equality pruning at "a
## table view's query and window", and "One change of the rows drawn": an
## event that writes two of the table, the query and the window never takes
## a row out of the window and back.
##
## The page is a store holding a table of T rows, a query cell (the key it
## hides) and a window cell, and a table view drawing 20 of the rows the
## query keeps, sorted by rank. Keys 0 to 63 rank first, in order, so the
## rows drawn are the same at every size; every other key k ranks
## 64 + k * 40,503 modulo 65,536, which scatters them, so a rebuild's sort
## is real work and not a pass over rows already in order. One click is a
## decision:
##
## - `hide-drawn`: the query hides the first drawn row (key 0); a rebuild,
##   one row leaves and one enters;
## - `hide-undrawn`: the query changes to one hiding no row; a rebuild, and
##   the window is the same: no row created, removed or evaluated, no
##   command;
## - `query-equal`, `window-equal`: a write of the query or the window with
##   the value it holds: pruned at the site, no work in the size of the
##   table;
## - `together-kept`: one event writes a drawn row's label (key 5), the
##   query with the value it holds and the window one row on: one row
##   leaves, one enters, and the written row is kept and re-evaluated, not
##   removed and created again;
## - `together-rebuild`: as `together-kept` with a query hiding no row: the
##   same rows, after a rebuild.
##
## A warm-up click first inserts one row ranked after every other, so the
## turn finds the table's changes holding one earlier row and the table
## with room to grow. The property measures each case at T = n and 4n: the
## rows created, moved and removed (and as many scopes created and
## disposed), and the evaluations, exactly as the case names them (a
## rebuild counts one for each row it places, T + 1 with the warm-up's
## row); at most a fixed 64 more bytes requested where there is no rebuild
## and fewer than 5 times where there is; no more retained; and the same
## commands. The workloads fit retired instructions over T from 1,536 to
## 24,576 against `NLogN` for a rebuild, `Constant` for a pruned write and
## `Logarithmic` for `together-kept` (a keyed write's search of the ordered
## keys).
Op : [HideDrawn, HideUndrawn, QueryEqual, WindowEqual, TogetherKept, TogetherRebuild]

Input : { op : Op, rows : U64 }

ViewQuery := [ViewQuery]

## The key the query hides; `U64.highest` hides no row.
Query : { hide : U64 }

## A row: its place in the view's order and the text it draws.
Row : { rank : U64, label : U64 }

shown_all : Query
shown_all = { hide: U64.highest }

window : Engine.Window
window = { start: 0, count: 20 }

store = Engine.store(ViewQuery.ViewQuery, { items: Engine.table(Engine.Table.empty({})), query: Engine.cell(shown_all), window: Engine.cell(window) }.Engine.Cells)

cells = store.cells()

## The first 64 keys rank first, in order, so the rows drawn are the same
## at every size; the rest rank in scattered order.
rank : U64 -> U64
rank = |key| if (key < 64) key else 64 + (key * 40503) % 65536

rows : U64 -> Engine.Table(U64, Row)
rows = |n| Engine.Table.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: { rank: rank(key), label: key } }))) ?? crash "view-query-scaling: distinct keys refused"

## A query hiding no row of the table, unequal to `shown_all`.
hides_none : Query
hides_none = { hide: U64.highest - 1 }

## The measured turn's writes.
writes : Op -> List(Engine.Write(_))
writes = |op| {
	relabel = cells.items.update(|table| table.update(5, |row| { ..row, label: row.label + 1 }))
	one_on = cells.window.set({ start: 1, count: window.count })
	match op {
		HideDrawn => [cells.query.set({ hide: 0 })]
		HideUndrawn => [cells.query.set(hides_none)]
		QueryEqual => [cells.query.set(shown_all)]
		WindowEqual => [cells.window.set(window)]
		TogetherKept => [relabel, cells.query.set(shown_all), one_on]
		TogetherRebuild => [relabel, cells.query.set(hides_none), one_on]
	}
}

program : Input -> Engine.Program(_)
program = |{ op, rows: n }| Engine.program_store(
	{},
	|| store.with_initial(cells.items, rows(n)),
	|| Engine.element(
		"div",
		[],
		[
			Engine.element("button", [Engine.test_id("warm"), Engine.on("click", Engine.does([cells.items.update(|table| table.insert(n, { rank: 1000000, label: n }))]))], []),
			Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.does(writes(op)))], []),
			Engine.element(
				"ul",
				[],
				[
					Engine.table_view(
						cells.items,
						{ query: cells.query.signal(), plan: |{ hide }| Engine.sort_by({ keep: |key, _| key != hide, sort: |_, row| row.rank }), window: cells.window.signal() },
						|_key, row| Engine.element("li", [], [Engine.text_s(row.signal().map(|r| r.label.to_str()))]),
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
	HideDrawn => "hide-drawn"
	HideUndrawn => "hide-undrawn"
	QueryEqual => "query-equal"
	WindowEqual => "window-equal"
	TogetherKept => "together-kept"
	TogetherRebuild => "together-rebuild"
}

## Whether the case rebuilds the view.
rebuilds : Op -> Bool
rebuilds = |op| match op {
	HideDrawn | HideUndrawn | TogetherRebuild => Bool.True
	_ => Bool.False
}

## The work a turn on `n` rows names. The site reads the query or the
## window cell once when it is written, and prunes there when the value is
## equal; a rebuild places every row of the table (`n` and the warm-up's),
## one evaluation each; a keyed write places its key twice (its row before
## and after); a created row and a written drawn row evaluate their text
## once.
expected : Op, U64 -> { evals : U64, created : U64, moved : U64, removed : U64 }
expected = |op, n| match op {
	HideDrawn => { evals: 1 + (n + 1) + 1, created: 1, moved: 0, removed: 1 }
	HideUndrawn => { evals: 1 + (n + 1), created: 0, moved: 0, removed: 0 }
	QueryEqual | WindowEqual => { evals: 1, created: 0, moved: 0, removed: 0 }
	TogetherKept => { evals: 2 + 1 + 1 + 1 + 1, created: 1, moved: 0, removed: 1 }
	TogetherRebuild => { evals: 2 + 1 + 1 + (n + 1) + 1 + 1, created: 1, moved: 0, removed: 1 }
}

test! : Input => Fuzz.Outcome
test! = |{ op, rows: n }| {
	name = "view-query-scaling ${name_of(op)}"
	for at in [n, 4 * n] {
		{ evals, rows_created: created, rows_moved: moved, rows_removed: removed, scopes_created, scopes_disposed, .. } = EngineTurn.work(mounted(op)(at))
		got = { evals, created, moved, removed }
		if got != expected(op, at) or scopes_created != created or scopes_disposed != removed {
			crash "${name}: work: a turn at ${at.to_str()} rows did ${Str.inspect(got)} with ${scopes_created.to_str()} scopes created and ${scopes_disposed.to_str()} disposed, but the change names ${Str.inspect(expected(op, at))}"
		}
	}
	bytes = if (rebuilds(op)) Below(5) else Flat(64)
	EngineTurn.gate!({ name, n, setup: mounted(op), bytes, commands: Same })
}

ops : List(Op)
ops = [HideDrawn, HideUndrawn, QueryEqual, WindowEqual, TogetherKept, TogetherRebuild]

fuzz_target = Fuzz.target_with!({
	name: "view-query-scaling",
	examples: ops.map(|op| [1536.U64, 6144].map(|n| Fuzz.example({ name: "${name_of(op)}-${n.to_str()}", revision: "1", make: || { op, rows: n } }))).join(),
	generator: {
		op: Fuzz.map(Fuzz.u8, |byte| ops.get(byte.to_u64() % ops.len()) ?? QueryEqual),
		rows: Fuzz.map(Fuzz.u64_in(1, 4), |k| 1536 * k),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

growth : Op -> Target.Growth
growth = |op| match op {
	HideDrawn | HideUndrawn | TogetherRebuild => NLogN
	QueryEqual | WindowEqual => Constant
	TogetherKept => Logarithmic
}

## One `bench` workload per case: one turn on a page of T rows over
## `EngineTurn.sizes`.
bench_workloads : List(Target)
bench_workloads = ops.map(|op| EngineTurn.workload({ name: "view-query ${name_of(op)}", cases: EngineTurn.sizes, setup: mounted(op), max_growth: growth(op) }))

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzViewQueryScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

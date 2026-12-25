import star.Fuzz
import star.Target
import engine.Engine exposing [OrderedTable]
import harness.EngineTurn

## Turns that draw an ordered table cost what `engine/design.md`'s
## complexity budget gives them, measured through the host's driver:
##
## - A keyed turn of an ordered table, per `ordered_view`: one lookup of
##   the place of each key placed, O(J (chunk + T/chunk)), O(W) more when a
##   change reaches the window, and never a pass over the table or its
##   order or a copy of the order. One click writes one key (J = 1):
##   `insert_at` of a new key at the front (it enters the window), before
##   the middle row and at the end (outside it); `move` of a drawn row two
##   places on, of the middle row to the front (it enters the window) and
##   to the end (outside it); `remove` of a drawn row (the 21st enters);
##   and `update` and `replace` of a drawn row.
## - A keyed turn of an ordered table, per `ordered_view_where`: per key
##   written or placed, a call of `keep` and, if placed, a removal and a
##   binary search of the table's order, O((chunk + T/chunk) log T); never
##   a pass over the table or a sort. One click inserts a kept key at the
##   front, or moves the kept middle row to the front, of a view of the
##   even keys.
## - Mount and scroll of an `ordered_view`: O(W + T/chunk), never O(T).
##   One click shows the view (a `when` mounts it), or scrolls its window
##   from the first rows to the 40th row from the end.
## - Change of an `ordered_view_where`'s query: O(T) with `keep`, in the
##   table's order, and no sort. One click changes the query from the
##   even keys to the odd ones.
##
## The page is a store holding an ordered table of T rows and one view of
## it drawing 20 rows. Key k holds 1,000,000 + k mod 768, so the rows a
## turn draws read the same at every size; a warm-up click inserts one key
## at the end first (an even key, which the filtered view keeps), so the
## measured turn finds the table's dictionaries and the filtered view's
## kept keys with room and clears one earlier row, as a turn in a session
## does: the first insert into a dictionary built whole grows it, a cost
## amortised over the inserts that follow.
##
## The property measures each turn at T and 4T (1,536 and 6,144, 6,144 and
## 24,576 rows: multiples of 768, twice the keys a chunk of the order
## holds when built whole, so the chunk a write lands in holds the same
## keys at every size). Every turn draws the same commands at both sizes.
## Every turn but the query's must count the same work and note the same
## probe facts (`EngineTurn.counts!`), so a pass over rows that evaluates
## or enters them fails even when it allocates nothing, and request at
## most a fixed 64 more bytes. The query's turn must call `keep` once per
## row (its evaluations at 4T are exactly 3T more than at T, everything
## else the same) and request fewer than five times the bytes. The
## workloads fit retired instructions over T from 1,536 to 98,304 against
## `Linear`: the turns' O(T/chunk) passes over chunk ids are linear with a
## slope of a fraction of an instruction a row, so the scaling task also
## holds every turn but the query's to a quarter of a pass over the keys
## and one requested byte a row of the table (`Scaling.per_row_bounds`;
## see `fuzz/ordered-write-scaling`), which a pass over the rows or a copy
## of the table or the order exceeds. The query's turn is linear and must not
## sort: its growth per row must stay level across the sweep
## (`Scaling.straight`), where a sort's rises with T.
Op : [InsertFront, InsertMiddle, InsertEnd, MoveNear, MoveFar, MoveOutside, Remove, UpdateDrawn, ReplaceDrawn, WhereInsertFront, WhereMoveFar, WhereMoveMany, Scroll, Mount, Query]

Input : { op : Op, rows : U64 }

OrderedRoom := [OrderedRoom]

store = Engine.store(
	OrderedRoom.OrderedRoom,
	{
		items: Engine.ordered_table(OrderedTable.empty({})),
		window: Engine.cell({ start: 0.U64, count: 20.U64 }),
		query: Engine.cell(0.U64),
		shown: Engine.cell(True),
	}.Engine.Cells,
)

cells = store.cells()

## The key a write inserts, above every row's.
fresh : U64
fresh = 1099511627776

## Key k holds 1,000,000 + k mod 768.
rows : U64 -> OrderedTable(U64, U64)
rows = |n| match OrderedTable.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: 1000000 + key % 768 }))) {
	Ok(table) => table
	Err(DuplicateKey(_)) => crash "ordered-turn-scaling: distinct keys refused"
}

## The kept rows that `WhereMoveMany` moves together, as a drag of selected
## rows does. None of them may cost a pass over the rows
## (`Scaling.per_row_bounds`).
many : U64
many = 64

## Whether query `q` keeps a row: the even keys, or the odd ones.
keeps : U64 -> (U64, U64 -> Bool)
keeps = |q| |key, _row| key % 2 == q

## The writes of the measured turn on a page of `n` rows.
decision : Op, U64 -> List(Engine.Write(_))
decision = |op, n| match op {
	InsertFront => [cells.items.update(|t| t.insert_at(fresh, 2000000, First))]
	InsertMiddle => [cells.items.update(|t| t.insert_at(fresh, 2000000, Before(n // 2)))]
	InsertEnd => [cells.items.update(|t| t.insert_at(fresh, 2000000, Last))]
	MoveNear => [cells.items.update(|t| t.move(5, After(7)))]
	MoveFar => [cells.items.update(|t| t.move(n // 2, First))]
	MoveOutside => [cells.items.update(|t| t.move(n // 2, Last))]
	Remove => [cells.items.update(|t| t.remove(5))]
	UpdateDrawn => [cells.items.update(|t| t.update(7, |row| row + 1))]
	ReplaceDrawn => [cells.items.update(|t| t.replace(7, 2000007))]
	WhereInsertFront => [cells.items.update(|t| t.insert_at(fresh, 2000000, First))]
	WhereMoveFar => [cells.items.update(|t| t.move(n // 2, First))]
	WhereMoveMany => [cells.items.update(|t| t.apply((0.U64).until(many).fold([], |moves, i| moves.append(Move(n // 2 + 2 * i, Before(0))))))]
	Scroll => [cells.window.set({ start: n - 40, count: 20 })]
	Mount => [cells.shown.set(True)]
	Query => [cells.query.set(1)]
}

row_view = |_key, row| Engine.element("li", [], [Engine.text_s(row.signal().map(U64.to_str))])

## The view a turn draws through: the query's turn a filtered view, every
## other an `ordered_view`.
view_of : Op -> Engine.Elem(_)
view_of = |op| match op {
	Query | WhereInsertFront | WhereMoveFar | WhereMoveMany => Engine.ordered_view_where(cells.items, { query: cells.query.signal(), keep: keeps, window: cells.window.signal() }, row_view)
	_ => Engine.ordered_view(cells.items, { window: cells.window.signal() }, row_view)
}

program : Input -> Engine.Program(_)
program = |{ op, rows: n }| Engine.program_store(
	{},
	|| store.with_initial(cells.items, rows(n)).with_initial(cells.shown, op != Mount),
	|| Engine.element(
		"div",
		[],
		[
			Engine.element("button", [Engine.test_id("warm"), Engine.on("click", Engine.does([cells.items.update(|t| t.insert_at(fresh - 2, 2000000, Last))]))], []),
			Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.does(decision(op, n)))], []),
			Engine.element("ul", [], [Engine.when(cells.shown.signal(), || view_of(op), || Engine.text(""))]),
		],
	),
)

## A page of `n` rows after the warm-up turn, aimed at the measured turn.
mounted : Op -> (U64 -> EngineTurn.Mounted(_))
mounted = |op| |n| EngineTurn.mount(program({ op, rows: n }), { before: ["warm"], aimed: "turn" })

name_of : Op -> Str
name_of = |op| match op {
	InsertFront => "insert-front"
	InsertMiddle => "insert-middle"
	InsertEnd => "insert-end"
	MoveNear => "move-near"
	MoveFar => "move-far"
	MoveOutside => "move-outside"
	Remove => "remove"
	UpdateDrawn => "update-drawn"
	ReplaceDrawn => "replace-drawn"
	WhereInsertFront => "where-insert-front"
	WhereMoveFar => "where-move-far"
	WhereMoveMany => "where-move-many"
	Scroll => "scroll"
	Mount => "mount"
	Query => "query"
}

## The query's turn counts the same work at T and 4T but for `keep`, asked
## once of every row: its evaluations differ by exactly 3T.
query_counts! : Str, U64 => {}
query_counts! = |name, n| {
	small = EngineTurn.counted(mounted(Query)(n))
	large = EngineTurn.counted(mounted(Query)(4 * n))
	evals = 21
	others = |work| work.set(evals, 0) ?? crash "ordered-turn-scaling: no evaluation counter"
	small_evals = small.work.get(evals) ?? 0
	large_evals = large.work.get(evals) ?? 0
	if large_evals != small_evals + 3 * n {
		crash "${name}: counts differ: ${small_evals.to_str()} evaluations at ${n.to_str()} rows and ${large_evals.to_str()} at ${(4 * n).to_str()}, not ${(3 * n).to_str()} more (one call of keep a row)"
	}
	if others(small.work) != others(large.work) or small.facts != large.facts {
		crash "${name}: counts differ: work ${Str.inspect(small.work)} and probe facts ${small.facts.len().to_str()} at ${n.to_str()} rows, work ${Str.inspect(large.work)} and probe facts ${large.facts.len().to_str()} at ${(4 * n).to_str()}"
	}
}

test! : Input => Fuzz.Outcome
test! = |{ op, rows: n }| {
	name = "ordered-turn-scaling ${name_of(op)}"
	setup = mounted(op)
	match op {
		Query => {
			query_counts!(name, n)
			EngineTurn.gate!({ name, n, setup, bytes: Below(5), commands: Same })
		}
		_ => {
			_ = EngineTurn.counts!({ name, n, setup })
			EngineTurn.gate!({ name, n, setup, bytes: Flat(64), commands: Same })
		}
	}
}

ops : List(Op)
ops = [InsertFront, InsertMiddle, InsertEnd, MoveNear, MoveFar, MoveOutside, Remove, UpdateDrawn, ReplaceDrawn, WhereInsertFront, WhereMoveFar, WhereMoveMany, Scroll, Mount, Query]

## The sizes the workloads sweep: multiples of 768, a factor of 64,
## reaching 98,304 rows.
sizes : List(U64)
sizes = [1536, 3072, 6144, 12288, 24576, 49152, 98304]

fuzz_target = Fuzz.target_with!({
	name: "ordered-turn-scaling",
	examples: ops.map(|op| [1536.U64, 6144].map(|n| Fuzz.example({ name: "${name_of(op)}-${n.to_str()}", revision: "1", make: || { op, rows: n } }))).join(),
	generator: {
		op: Fuzz.map(
			Fuzz.u8,
			|byte| ops.get(byte.to_u64() % ops.len()) ?? Query,
		),
		rows: Fuzz.map(Fuzz.u64_in(1, 8), |k| 1536 * k),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## One `bench` workload per turn: one turn on a page of T rows over
## `sizes`, at most `Linear`; every turn but the query's is also held to
## `Scaling.per_row_bounds`.
bench_workloads : List(Target)
bench_workloads = ops.map(
	|op| EngineTurn.workload({
		name: "ordered-turn ${name_of(op)}",
		cases: sizes,
		setup: mounted(op),
		max_growth: Linear,
	}),
)

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzOrderedTurnScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

import star.Fuzz
import star.Target
import engine.Engine
import harness.EngineTurn

## A turn that changes the list of an `each` site of L rows costs what
## `engine/design.md`'s complexity budget states for an `each` list change:
## O(L) key and item comparisons, O(K) row evaluations and DOM commands,
## never "O(L) row re-evaluation or rebuild; O(L²) planning". The
## comparison is honestly linear in the list ("`each` is honest about its
## cost: comparing a new list value with the site's columns is linear in
## the list"), so what this gate holds constant is everything else.
##
## The page is a store holding a list of L items drawn by an `each` whose
## row shows its item's value in a text hole, keyed by the item's id. Two
## warm-up clicks append an item and remove the sixth, as a session's
## earlier turns would: the site's columns and the list then have room to
## grow (the first append to a list built whole doubles it, a cost
## amortised over the appends that follow, not one of a turn), and the
## append finds a freed row's node ids to reuse. A reverse is warmed by one
## reverse too, so the command buffer has room for its moves. One click is a
## decision that writes the list through its cell: append one item, change
## one item's value (the key list unchanged), swap two items, remove one,
## or reverse the list.
##
## The property measures the turn at L and 4L: the exact rows created,
## removed, reused, updated and moved, scopes created and disposed, and
## signal reads (`EngineTurn.gate_work!`), the same at both sizes except
## the rows a reconciliation reuses (every old row it keeps, by
## definition) and a reverse's moves (two for each pair of swapped ends);
## the same commands, except for the reverse, whose moves grow with L;
## no more retained; and requested bytes within a fixed 64 more at 4L: the
## comparison reads the list and the site's columns and allocates nothing
## that grows with them, and the cell's list and the columns are written
## in place. The reverse's bytes stay below five times (linear: its moves
## and the plan's steps). The workloads fit its
## retired instructions over L from 1,536 to 24,576 against `Linear` (the
## comparison), and the reverse against `NLogN`, the bound of the plan's
## longest increasing run, though its swapped ends are linear.
Op : [Append, Change, Swap, Remove, Reverse]

Input : { op : Op, rows : U64 }

Item : { id : U64, value : U64 }

EachRoom := [EachRoom]

## `unread` is never read: a store's record builder takes two fields.
store = Engine.store(EachRoom.EachRoom, { items: Engine.cell([]), unread: Engine.cell({}) }.Engine.Cells)

cells = store.cells()

## Ids and values from 0 below 1,000,000, so every key and every row's text
## has one width.
items : U64 -> List(Item)
items = |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, id| acc.append({ id, value: id }))

key : Item -> Str
key = |item| (1000000 + item.id).to_str()

## The one write of the measured turn. After the warm-up the list holds
## ids 0 to n but 5; the append puts id 5 back at its end.
write : Op -> (List(Item) -> List(Item))
write = |op| match op {
	Append => |l| l.append({ id: 5, value: 5 })
	Change => |l| match l.get(5) {
		Ok(item) => match l.set(5, { ..item, value: item.value + 1 }) {
			Ok(next) => next
			Err(_) => []
		}
		Err(_) => l
	}
	Swap => |l| match l.swap(2, 7) {
		Ok(next) => next
		Err(_) => []
	}
	Remove => |l| l.drop_at(5)
	Reverse => reverse
}

## The list reversed in place, a swap of each pair of ends.
reverse : List(Item) -> List(Item)
reverse = |list| {
	var $l = list
	var $i = 0.U64
	var $j = $l.len()
	while $i + 1 < $j {
		$j = $j - 1
		$l = match $l.swap($i, $j) {
			Ok(next) => next
			Err(_) => []
		}
		$i = $i + 1
	}
	$l
}

button = |id, f| Engine.element("button", [Engine.test_id(id), Engine.on("click", Engine.does([cells.items.update(f)]))], [])

program : Input -> Engine.Program(_)
program = |{ op, rows: n }| Engine.program_store(
	{},
	|| store.with_initial(cells.items, items(n)),
	|| Engine.element(
		"div",
		[],
		[
			button("grow", |l| l.append({ id: n, value: n })),
			button("warm", |l| l.drop_at(5)),
			button("turn", write(op)),
			Engine.element(
				"ul",
				[],
				[
					Engine.each(
						cells.items.signal(),
						key,
						|row| Engine.element("li", [], [Engine.text_s(row.field(|item| (1000000 + item.value).to_str()))]),
					),
				],
			),
		],
	),
)

## A page of `n` items after the warm-up turns, aimed at the measured turn.
mounted : Op -> (U64 -> EngineTurn.Mounted(_))
mounted = |op| |n| EngineTurn.mount(program({ op, rows: n }), { before: if (op == Reverse) ["grow", "warm", "turn"] else ["grow", "warm"], aimed: "turn" })

## The work the turn does on a page mounted with `n` items, whose list
## holds `n` again when the turn starts. Every turn reads the list once.
work : Op -> (U64 -> EngineTurn.Work)
work = |op| |n| {
	rows = n
	none = { rows_created: 0, rows_removed: 0, rows_reused: rows, rows_updated: 0, rows_moved: 0, scopes_created: 0, scopes_disposed: 0, evals: 1 }
	match op {
		# The new row's text hole is evaluated as it is created.
		Append => { ..none, rows_created: 1, scopes_created: 1, evals: 2 }
		# One row's hole, and no other row's.
		Change => { ..none, rows_updated: 1, evals: 2 }
		# The two ends of the middle swapped: two moves, nothing evaluated.
		Swap => { ..none, rows_moved: 2 }
		Remove => { ..none, rows_removed: 1, rows_reused: rows - 1, scopes_disposed: 1 }
		# Swapped ends to the middle: two moves a pair, and `rows` is even.
		Reverse => { ..none, rows_moved: rows }
	}
}

name_of : Op -> Str
name_of = |op| match op {
	Append => "append"
	Change => "change-one-value"
	Swap => "swap"
	Remove => "remove"
	Reverse => "reverse"
}

test! : Input => Fuzz.Outcome
test! = |{ op, rows: n }| EngineTurn.gate_work!({
	name: "each-turn-scaling ${name_of(op)}",
	n,
	setup: mounted(op),
	bytes: if (op == Reverse) Below(5) else Flat(64),
	retains: Flat(64),
	commands: if (op == Reverse) Any else Same,
	work: work(op),
})

ops : List(Op)
ops = [Append, Change, Swap, Remove, Reverse]

fuzz_target = Fuzz.target_with!({
	name: "each-turn-scaling",
	examples: ops.map(|op| [1536.U64, 6144].map(|n| Fuzz.example({ name: "${name_of(op)}-${n.to_str()}", revision: "1", make: || { op, rows: n } }))).join(),
	generator: {
		op: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 5 {
				0 => Append
				1 => Change
				2 => Swap
				3 => Remove
				_ => Reverse
			},
		),
		rows: Fuzz.map(Fuzz.u64_in(1, 8), |k| 768 * k),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## One `bench` workload per list change: one turn on a page of L rows over
## `EngineTurn.sizes`, its instructions at most linear in L (the reverse at
## most n log n).
bench_workloads : List(Target)
bench_workloads = ops.map(|op| EngineTurn.workload({ name: "each-turn ${name_of(op)}", cases: EngineTurn.sizes, setup: mounted(op), max_growth: if (op == Reverse) NLogN else Linear }))

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzEachTurnScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

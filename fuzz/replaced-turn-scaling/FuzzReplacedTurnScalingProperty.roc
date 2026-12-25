import star.Fuzz
import star.Star
import engine.Engine
import harness.EngineTurn

## What a turn requests that replaces every row of a table and then writes
## some of the new ones, for a table with a selection and for one without.
##
## The old rows stay until the selection has followed the new table. If the
## engine held the new rows too, each later write would copy them all.
##
## - `set` followed by eight keyed writes requests at most a fixed amount more
##   than `set` followed by one, at `rows` and at four times as many. The
##   writes are in one `update`. A build that is not specialized copies the
##   rows once for each `update` of a cell, with and without a `set`.
## - The first of them may copy the rows, once.
## - The table with a selection requests at most a fixed amount more than the
##   table without one, while nothing is selected.
## - A turn that puts or removes one row makes at most `follows` allocations more with the
##   selection than without it, while nothing is selected, and as few with many
##   rows as with few.
## - A decision that selects rows by `add([key])`, one write for each, costs
##   the same for each write at 64 writes and at 256.
Input : { rows : U64 }

Tag := [ReplacedTurn]

store = Engine.store(
	Tag.ReplacedTurn,
	{
		plain: Engine.table(Engine.Table.empty({})),
		list: Engine.selectable_table({ rows: Engine.Table.empty({}), selectable: |_, _| True }),
	}.Engine.Cells,
)

cells : { plain : Engine.Cell(_, Engine.Table(U64, U64)), list : Engine.SelectableTable(_, U64, U64) }
cells = store.cells()

numbers : U64 -> List(U64)
numbers = |n| {
	var $out = List.with_capacity(n)
	for i in 0.U64..<n {
		$out = $out.append(i)
	}
	$out
}

rows_of : U64, U64 -> Engine.Table(U64, U64)
rows_of = |n, value| Engine.Table.from_list(numbers(n).map(|key| { key, row: value })) ?? crash "replaced-turn-scaling: distinct keys refused"

Kind : [Plain, Selectable, Adds]

## What one turn requests that sets `n` new rows and writes `count`.
turn! : Kind, U64, U64 => U64
turn! = |kind, n, count| {
	adds = |_| numbers(count).map(|key| cells.list.selection.add([key]))
	writes = |cell| if (count == 0) [cell.set(rows_of(n, 1))] else [cell.set(rows_of(n, 1)), cell.update(|table| numbers(count).fold(table, |held, key| held.put(key, 2)))]
	stats = click!(
		n,
		[],
		|_| match kind {
			Plain => writes(cells.plain)
			Selectable => writes(cells.list.rows)
			Adds => adds({})
		},
	)
	stats.requested_bytes
}

## The allocations of a turn that puts or removes one row, once a turn before
## has.
write! : [Plain, Selectable], [Put, Removal], U64 => U64
write! = |kind, how, n| {
	write_in = |cell| [
		cell.update(
			|table| match how {
				Put => table.put(0, 2)
				Removal => table.remove(if (table.contains(0)) 0 else 1)
			},
		),
	]
	stats = click!(
		n,
		["turn"],
		|_| match kind {
			Plain => write_in(cells.plain)
			Selectable => write_in(cells.list.rows)
		},
	)
	stats.allocs
}

click! : U64, List(Str), ({} -> List(Engine.Write(_))) => { allocs : U64, requested_bytes : U64 }
click! = |n, before, decide| {
	program = Engine.program_store(
		{},
		|| store.with_initial(cells.plain, rows_of(n, 0)).with_initial(cells.list.rows, rows_of(n, 0)),
		|| Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.handle(|_| decide({})))], []),
	)
	mounted = EngineTurn.mount(program, { before, aimed: "turn" })
	m = Star.start_measure!("replaced")
	after = EngineTurn.turn(mounted)
	stats = m.finish!()
	if EngineTurn.work(after).rows_created != 0 {
		crash "replaced-turn-scaling: a turn made a row"
	}
	{ allocs: stats.allocs, requested_bytes: stats.requested_bytes }
}

## A selectable table is two cells of the store, and in a build that is not
## specialized one more cell makes the path to its neighbour longer: by one
## allocation for the write, and by one for the end of the turn.
follows : U64
follows = 2

## More than any table value, lens or log entry of a turn, and far less than
## one more copy of the rows.
fixed : U64
fixed = 32_768

expect_at_most : Str, U64, U64 -> {}
expect_at_most = |name, got, most| if (got > most) crash "replaced-turn-scaling ${name}: requested ${got.to_str()}, with ${most.to_str()} allowed" else {}

test! : Input => Fuzz.Outcome
test! = |{ rows }| {
	for how in [Put, Removal] {
		quiet = write!(Plain, how, rows)
		for n in [rows, 4 * rows] {
			expect_at_most("allocations of one ${Str.inspect(how)} in ${n.to_str()} rows, nothing selected", write!(Selectable, how, n), quiet + follows)
		}
	}
	for n in [rows, 4 * rows] {
		var $none = []
		for kind in [Plain, Selectable] {
			name = "${Str.inspect(kind)} of ${n.to_str()}"
			set = turn!(kind, n, 0)
			one = turn!(kind, n, 1)
			eight = turn!(kind, n, 8)
			expect_at_most("${name}: eight writes after a set", eight, one + fixed)
			expect_at_most("${name}: one write after a set", one, set + 48 * n + fixed)
			$none = $none.append(set)
		}
		match $none {
			[plain, selectable] => expect_at_most("a selection of ${n.to_str()}", selectable, plain + 2 * fixed)
			_ => {}
		}
		few = turn!(Adds, n, 64)
		expect_at_most("256 adds in one decision of ${n.to_str()}", turn!(Adds, n, 256), 4 * few + fixed)
	}
	Fuzz.keep
}

fuzz_target = Fuzz.target_with!({
	name: "replaced-turn-scaling",
	examples: [1024.U64].map(|rows| Fuzz.example({ name: rows.to_str(), revision: "1", make: || { rows: rows } })),
	generator: Fuzz.map(Fuzz.u64_in(1, 8), |k| { rows: 1024 * k }),
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzReplacedTurnScalingProperty := [].{
	target = fuzz_target
}

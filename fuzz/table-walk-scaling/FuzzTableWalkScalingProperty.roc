import star.Fuzz
import star.Star
import engine.Engine

## A walk of a table that starts from the table itself visits the rows that
## the table had, whatever the walk writes.
##
## `table.fold(table, …)` gives one table to a call twice, to read and to
## write. The table has no other holder here, as in a worker's job or in a
## table that a function has just made, so a write that counts one holder too
## few would change the rows under the walk. For each kind of table a walk of
## n rows and one of 4n removes every other row, removes all, writes every
## row, or adds a row for each. The rows left must be the model's, in order
## for an ordered table, and the walk must give back all that it took. A walk that only reads
## must allocate the same few times at both sizes.
##
## The rows are texts on the heap, so a row that is lost or kept is counted.
Op : [ReadAll, RemoveOdd, RemoveAll, WriteAll, AddEach]

Kind : [Keyed, Ordered]

Input : { kind : Kind, op : Op, count : U64 }

## One row of the model.
Item : { key : U64, row : Str }

written_mark : Str
written_mark = " after the walk"

row_at : U64 -> Str
row_at = |key| "row number ${key.to_str()} of the table"

items : U64 -> List(Item)
items = |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: row_at(key) }))

## What the walk must leave of `n` rows, in the order of an ordered table,
## which takes each new row first.
expected : Op, U64 -> List(Item)
expected = |op, n| match op {
	ReadAll => items(n)
	RemoveOdd => items(n).keep_if(|{ key, .. }| key % 2 == 0)
	RemoveAll => []
	WriteAll => items(n).map(|{ key, row }| { key, row: "${row}${written_mark}" })
	AddEach => (0.U64).until(n).fold([], |acc, i| acc.append({ key: 2 * n - 1 - i, row: row_at(n - 1 - i) })).concat(items(n))
}

## The rows left by a walk over a table that nothing else holds.
walked : Input -> List(Item)
walked = |{ kind, op, count }| match kind {
	Keyed => {
		table = Engine.Table.from_list(items(count)) ?? crash "table-walk-scaling: distinct keys refused"
		left = match op {
			ReadAll => {
				bytes = table.fold(0.U64, |sum, _, row| sum + row.count_utf8_bytes())
				if (bytes == 0 and count > 0) crash "table-walk-scaling: the rows were empty" else table
			}
			RemoveOdd => table.fold(table, |kept, key, _| if (key % 2 == 1) kept.remove(key) else kept)
			RemoveAll => table.fold(table, |kept, key, _| kept.remove(key))
			WriteAll => table.fold(table, |kept, key, row| kept.put(key, "${row}${written_mark}"))
			AddEach => table.fold(table, |kept, key, row| kept.insert(count + key, row))
		}
		left.to_list()
	}
	Ordered => {
		table = Engine.OrderedTable.from_list(items(count)) ?? crash "table-walk-scaling: distinct keys refused"
		left = match op {
			ReadAll => {
				bytes = table.fold(0.U64, |sum, _, row| sum + row.count_utf8_bytes())
				if (bytes == 0 and count > 0) crash "table-walk-scaling: the rows were empty" else table
			}
			RemoveOdd => table.fold(table, |kept, key, _| if (key % 2 == 1) kept.remove(key) else kept)
			RemoveAll => table.fold(table, |kept, key, _| kept.remove(key))
			WriteAll => table.fold(table, |kept, key, row| kept.replace(key, "${row}${written_mark}"))
			AddEach => table.fold(table, |kept, key, row| kept.insert_at(count + key, row, First))
		}
		left.to_list()
	}
}

by_key : Item, Item -> [Before, Same, After]
by_key = |a, b| if (a.key < b.key) Before else if (a.key > b.key) After else Same

measured! : Input, Str => Star.Stats
measured! = |input, label| {
	{ value, stats } = Star.measure!(
		label,
		|| {
			(left, right) = match input.kind {
				Keyed => (walked(input).sort_with(by_key), expected(input.op, input.count).sort_with(by_key))
				Ordered => (walked(input), expected(input.op, input.count))
			}
			{ len: left.len(), wanted: right.len(), wrong: left != right }
		},
	)
	if value.wrong {
		crash "table-walk-scaling ${case_of(input)}: a walk over ${input.count.to_str()} rows left ${value.len.to_str()} rows, and they are not the ${value.wanted.to_str()} of the model"
	}
	if stats.entry_live_allocs != stats.exit_live_allocs or stats.entry_live_bytes != stats.exit_live_bytes {
		crash "table-walk-scaling ${case_of(input)}: a walk over ${input.count.to_str()} rows kept allocations: ${Str.inspect(stats)}"
	}
	stats
}

case_of : Input -> Str
case_of = |{ kind, op, .. }| "${Str.inspect(kind)}-${Str.inspect(op)}"

## The allocations of a walk that only reads, with the table made before.
read_allocs! : Kind, U64 => U64
read_allocs! = |kind, count| match kind {
	Keyed => {
		table = Engine.Table.from_list(items(count)) ?? crash "table-walk-scaling: distinct keys refused"
		m = Star.start_measure!("read")
		sum = table.fold(0.U64, |acc, key, _| acc + key)
		stats = m.finish!()
		if (sum == sum_of(count) and table.len() == count) stats.allocs else crash "table-walk-scaling: a walk that reads missed a row"
	}
	Ordered => {
		table = Engine.OrderedTable.from_list(items(count)) ?? crash "table-walk-scaling: distinct keys refused"
		m = Star.start_measure!("read")
		sum = table.fold(0.U64, |acc, key, _| acc + key)
		stats = m.finish!()
		if (sum == sum_of(count) and table.len() == count) stats.allocs else crash "table-walk-scaling: a walk that reads missed a row"
	}
}

sum_of : U64 -> U64
sum_of = |count| if (count == 0) 0 else count * (count - 1) // 2

test! : Input => Fuzz.Outcome
test! = |input| {
	four = { ..input, count: input.count * 4 }
	_ = measured!(input, "small")
	_ = measured!(four, "large")
	if input.op == ReadAll {
		few = read_allocs!(input.kind, input.count)
		many = read_allocs!(input.kind, four.count)
		if many > few + 1 {
			crash "table-walk-scaling ${case_of(input)}: a walk that reads ${four.count.to_str()} rows allocated ${many.to_str()} times, and ${few.to_str()} times for ${input.count.to_str()}"
		}
	}
	Fuzz.keep
}

ops : List(Op)
ops = [ReadAll, RemoveOdd, RemoveAll, WriteAll, AddEach]

fuzz_target = Fuzz.target_with!({
	name: "table-walk-scaling",
	examples: [Keyed, Ordered].map(
		|kind| ops.map(|op| [3.U64, 8, 100].map(|count| Fuzz.example({ name: "${Str.inspect(kind)}-${Str.inspect(op)}-${count.to_str()}", revision: "1", make: || { kind, op, count } }))).join(),
	).join(),
	generator: {
		kind: Fuzz.map(Fuzz.u8, |byte| if (byte % 2 == 0) Keyed else Ordered),
		op: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 5 {
				0 => ReadAll
				1 => RemoveOdd
				2 => RemoveAll
				3 => WriteAll
				_ => AddEach
			},
		),
		count: Fuzz.u64_in(0, 200),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzTableWalkScalingProperty := [].{
	target = fuzz_target
}

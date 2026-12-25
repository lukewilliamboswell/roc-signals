import engine.OrderedTableCore exposing [OrderedTable]
import engine.OrderedView
import engine.TableCore exposing [Table]
import engine.View
import star.Fuzz
import star.Star

## What a view allocates to follow its table, and whether it says that its
## order is new. Each case writes a table of `count` rows, at `changed` of
## them or at every one, and measures `View.follow` or `OrderedView.follow`
## alone, if not said otherwise: no engine, no page and no copy that the
## write makes.
##
## - A write of some rows is bounded by those rows, whatever the size of the
##   table. Reading whether a row still follows the row it followed costs
##   lookups and one short list.
## - A rewrite is bounded by the rows, because the order is built again. The
##   comparison with the old order adds nothing that grows.
## - The order is new exactly when a row changed places. Rows that are
##   written, sort by a new value or are all rewritten, and come out where
##   they were, leave it alone. So does a row of an ordered table that moves
##   past rows the view does not keep.
## - A view of every row of an ordered table learns from the table that keys
##   were moved away and back, or taken out and put back. That costs the
##   changes named, also after a rewrite of the rows, and a copy of the keys
##   once there are too many to name. These cases measure the writes too.
## - A view without ranges doesn't ask (`Unheard`): it names the keys that
##   moved and pays nothing for their order. Half a byte a row is for
##   looking whether one of them is in the window, among the chunks.
Op : [Written, Resorted, Moved, AllResorted, AllTurned, PastHidden, PastKept, AllWritten, TakenBack, RewrittenAndTakenBack, ManyTakenBack, Unheard]

Input : { op : Op, count : U64, changed : U64 }

upto : U64 -> List(U64)
upto = |n| {
	var $out = List.with_capacity(n)
	for i in 0.U64..<n {
		$out = $out.append(i)
	}
	$out
}

## Row `key` sorts by `key * 10`, so there is room between two rows.
entries : U64 -> List({ key : U64, row : U64 })
entries = |n| upto(n).map(|key| { key, row: key * 10 })

window : { start : U64, count : U64 }
window = { start: 0, count: 20 }

table_case! : U64, (Table(U64, U64) -> Table(U64, U64)) => { reordered : Bool, kept : U64, stats : Star.Stats }
table_case! = |count, write| {
	table = TableCore.begin_changes(Table.from_list(entries(count)) ?? crash "follow-scaling: distinct keys refused")
	view = View.build(table, { query: { keep: |_, _| True, sort: |_, row| row }, window, limit: 512, site: "follow-scaling" })
	written = write(table)
	m = Star.start_measure!("follow")
	followed = view.follow(written)
	stats = m.finish!()
	{ reordered: followed.reordered, kept: followed.view.len(), stats }
}

## Every second row of the ordered table is kept.
ordered_case! : U64, (OrderedTable(U64, U64) -> OrderedTable(U64, U64)) => { reordered : Bool, kept : U64, stats : Star.Stats }
ordered_case! = |count, write| {
	table = OrderedTableCore.begin_changes(OrderedTableCore.from_list_limit(entries(count), 512) ?? crash "follow-scaling: distinct keys refused")
	view = OrderedView.build(table, { filter: Kept(|_, row| row % 20 == 0), window, limit: 512, site: "follow-scaling" }).view
	written = write(table)
	m = Star.start_measure!("follow")
	followed = view.follow(written, { drawn: |key| key < 40, ranged: True })
	stats = m.finish!()
	{ reordered: followed.reordered, kept: followed.view.len() * 2, stats }
}

## A view of every row of the ordered table, which asks the table whether its
## order is new. The writes are measured too: they drop the changes of the
## order once there are too many, and keep the order the turn began with.
every_case! : U64, (OrderedTable(U64, U64) -> OrderedTable(U64, U64)) => { reordered : Bool, kept : U64, stats : Star.Stats }
every_case! = |count, write| {
	table = OrderedTableCore.begin_changes(OrderedTableCore.from_list_limit(entries(count), 512) ?? crash "follow-scaling: distinct keys refused")
	view = OrderedView.build(table, { filter: Every, window, limit: 512, site: "follow-scaling" }).view
	m = Star.start_measure!("follow")
	followed = view.follow(write(table), { drawn: |key| key < 40, ranged: True })
	stats = m.finish!()
	{ reordered: followed.reordered, kept: followed.view.len(), stats }
}

## A view of every row whose order the page doesn't hear of. The writes are
## not measured.
unheard_case! : U64, (OrderedTable(U64, U64) -> OrderedTable(U64, U64)) => { reordered : Bool, kept : U64, stats : Star.Stats }
unheard_case! = |count, write| {
	table = OrderedTableCore.begin_changes(OrderedTableCore.from_list_limit(entries(count), 512) ?? crash "follow-scaling: distinct keys refused")
	view = OrderedView.build(table, { filter: Every, window, limit: 512, site: "follow-scaling" }).view
	written = write(table)
	m = Star.start_measure!("follow unheard")
	followed = view.follow(written, { drawn: |key| key < 40, ranged: False })
	stats = m.finish!()
	{ reordered: followed.reordered, kept: followed.view.len(), stats }
}

measured! : Input => { reordered : Bool, kept : U64, stats : Star.Stats }
measured! = |{ op, count, changed }| {
	# The rows changed lie apart, each with rows after it that stay.
	apart = count // changed
	keys = upto(changed).map(|i| i * apart - (i * apart) % 2)
	each = |write| |table| keys.fold(table, write)
	match op {
		Written => table_case!(count, each(|table, key| table.put(key, key * 10)))
		Resorted => table_case!(count, each(|table, key| table.put(key, key * 10 + 5)))
		Moved => table_case!(count, each(|table, key| table.put(key, key * 10 + 15)))
		AllResorted => table_case!(count, |table| table.update_all(|_, row| row + 1))
		AllTurned => table_case!(count, |table| table.update_all(|_, row| count * 10 - row))
		PastHidden => ordered_case!(count, each(|table, key| table.move(key, After(key + 1))))
		PastKept => ordered_case!(count, each(|table, key| table.move(key, After(key + 2))))
		TakenBack => every_case!(count, each(taken_back))
		RewrittenAndTakenBack => every_case!(count, |table| each(taken_back)(table.update_all(|_, row| row)))
		ManyTakenBack => every_case!(count, |table| upto(count // 8).fold(table, |out, i| taken_back(out, i * 8)))
		Unheard => unheard_case!(count, each(|table, key| table.move(key, Last)))
		AllWritten => ordered_case!(count, |table| table.update_all(|_, row| row))
	}
}

## A key moves away and back, and the one after it is taken out and put back.
taken_back : OrderedTable(U64, U64), U64 -> OrderedTable(U64, U64)
taken_back = |table, key| table.move(key, Last).move(key, Before(key + 1)).remove(key + 1).insert_at(key + 1, key * 10 + 10, After(key))

new_order : Op -> Bool
new_order = |op| match op {
	Moved | AllTurned | PastKept => True
	Written | Resorted | AllResorted | PastHidden | AllWritten | TakenBack | RewrittenAndTakenBack | ManyTakenBack | Unheard => False
}

## Taking the first row out of a chunk of the order copies that chunk, and an
## insert may split or grow one, so the bounds have room for some of those.
bound : Input -> { bytes : U64, allocs : U64 }
bound = |{ op, count, changed }| match op {
	Written => { bytes: 512, allocs: 4 }
	Resorted | Moved => { bytes: changed * 512 + 16_384, allocs: 12 }
	PastHidden | PastKept => { bytes: changed * 1024 + 32_768, allocs: changed * 4 + 24 }
	TakenBack => { bytes: changed * 2048 + 32_768, allocs: changed + 32 }
	Unheard => { bytes: changed * 16 + count // 2 + 1024, allocs: 12 }
	RewrittenAndTakenBack => { bytes: changed * 2048 + count * 32 + 32_768, allocs: changed + 32 }
	ManyTakenBack => { bytes: count * 128 + 8192, allocs: count // 7 + 64 }
	AllResorted | AllTurned | AllWritten => { bytes: count * 128 + 8192, allocs: count // 128 + 48 }
}

most_rows : U64
most_rows = 50_000

## Few enough changed rows that the view takes them one by one.
absorbed : Input -> Bool
absorbed = |{ count, changed, .. }| changed * 16 <= count

test! : Input => Fuzz.Outcome
test! = |input| if (input.count > most_rows or input.changed == 0 or !absorbed(input)) Fuzz.reject else {
	{ reordered, kept, stats } = measured!(input)
	if reordered != new_order(input.op) {
		crash "follow-scaling: ${Str.inspect(input)} says ${Str.inspect(reordered)} for a new order"
	}
	if kept < input.count or kept > input.count + 1 {
		crash "follow-scaling: ${Str.inspect(input)} keeps ${kept.to_str()} rows"
	}
	most = bound(input)
	if stats.requested_bytes > most.bytes or stats.allocs > most.allocs {
		crash "follow-scaling: ${Str.inspect(input)} requested ${stats.requested_bytes.to_str()} bytes in ${stats.allocs.to_str()} allocations, with ${most.bytes.to_str()} and ${most.allocs.to_str()} allowed"
	}
	Fuzz.keep
}

ops : List(Op)
ops = [Written, Resorted, Moved, AllResorted, AllTurned, PastHidden, PastKept, AllWritten, TakenBack, RewrittenAndTakenBack, ManyTakenBack, Unheard]

fuzz_target = Fuzz.target_with!({
	name: "follow-scaling",
	examples: ops.map(|op| [(2000.U64, 1.U64), (2000, 100), (50_000, 1), (50_000, 100)].map(|(count, changed)| Fuzz.example({ name: "${Str.inspect(op)}-${changed.to_str()}-of-${count.to_str()}", revision: "1", make: || { op, count, changed } }))).join(),
	generator: Fuzz.map2(
		Fuzz.map(Fuzz.u8, |byte| ops.get(byte.to_u64() % ops.len()) ?? Written),
		Fuzz.map2(Fuzz.u64_in(16, 10_000), Fuzz.u64_in(1, 600), |count, changed| { count, changed: U64.min(changed, count // 16) }),
		|op, { count, changed }| { op, count, changed },
	),
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzFollowScalingProperty := [].{
	target = fuzz_target
}

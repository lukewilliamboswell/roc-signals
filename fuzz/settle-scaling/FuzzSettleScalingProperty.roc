import star.Fuzz
import star.Star
import engine.Gestures
import engine.OrderedTableCore exposing [OrderedTable]
import engine.OrderedView
import engine.SelectionCore
import engine.TableCore exposing [Table]
import engine.View

## What the rules of the selected rows (`SelectionCore`) allocate, one rule at
## a time, with no engine around them.
##
## A table of `count` rows is wholly selected, and every second serial is
## unused. The rule is measured once and held to a bound of its own, not
## compared with another size, so growth in the rows of the table and growth
## in the rows the turn names both break it:
##
## - A rule that follows the rows named, `changed` of them, may request 64
##   bytes for each, a byte for every 64 rows of the table, which is the list
##   of the set's chunks, and 2,048 bytes, in at most 24 allocations.
## - `of_keys` makes a new set, so it may also request the chunks its keys fall
##   in: 520 bytes, in one allocation, for every 4,096 serials.
## - A rule that follows the whole table may request 64 bytes for each row and
##   4,096 bytes, in at most 128 allocations: a list that grows, and one chunk
##   of the set for every 4,096 serials.
## - `Counted` corrects the number of selected rows in a view after a turn
##   that wrote and took out some of them. `Listed` gives a command its keys
##   while a few or many of the rows are selected. It passes over the table,
##   and may request 128 bytes for each key it gives. `ListedOrdered` is the
##   same for an ordered table, and may allocate once for each chunk of keys.
## - `StepOn`, `StepBack` and `StepPlaced` are one key press with Shift that
##   makes a long range a row longer or shorter, past a heading or not, in a
##   sorted and in an ordered list. `ClickIn` takes one row out. They cost
##   the same however long the range is.
## - `SelectAll` selects every row where one was, and then a reader that draws
##   40 rows asks which keys changed. It may make a list of the keys and one of
##   their serials, and nothing else in proportion to the rows.
## - `DragOver` drags over the last `changed` rows, the first of which is a
##   heading. It costs in proportion to those rows, however long the list is.
## - `Answers` and `AnswersAll` are `changed` answers that share a turn, each
##   of which makes one row a heading and lets the selection follow. The second
##   kind comes after an `update_all` that makes every second row a heading.
##   Each answer may request a fixed amount, and the `update_all` what
##   `UpdateAll` may, once. A follow lists the headings it finds, so one that
##   looked at the whole turn or table again would break the bound.
##
## Boxy copied all the rows for a closure that captured the table, and a chunk
## of the set for each row written in a loop. Every result was right, and it
## showed only here.
Op : [Remove, Return, Update, Head, UpdateAll, HeadAll, Replace, ReplaceLeft, Range, Apart, Keys, Shown, Answers, AnswersAll, Counted, Listed, ListedOrdered, StepOn, StepBack, StepPlaced, ClickIn, SelectAll, DragOver]

Input : { op : Op, count : U64, changed : U64 }

Row : { name : Str, heading : Bool }

selectable : U64, Row -> Bool
selectable = |_, row| !row.heading

upto : U64 -> List(U64)
upto = |n| (0.U64).until(n).fold(List.with_capacity(n), |out, i| out.append(i))

plain : Row
plain = { name: "row", heading: False }

## Rows 0 to `n`, whose serials are the even numbers.
full : U64 -> Table(U64, Row)
full = |n| {
	spare = 1_000_000_000
	made = Table.from_list(upto(n * 2).map(|at| { key: if (at % 2 == 0) at // 2 else spare + at, row: plain })) ?? crash "settle-scaling: distinct keys refused"
	upto(n).fold(made, |table, at| table.remove(spare + at * 2 + 1))
}

## `changed` rows spread over the table.
spread : Input -> List(U64)
spread = |{ count, changed, .. }| upto(changed).map(|at| at * (count // changed))

left_of : List(U64) -> Dict(U64, U64)
left_of = |keys| keys.fold(Dict.empty(), |out, key| out.insert(key, key * 2))

view_of : Table(U64, Row), U64 -> SelectionCore.Shown(U64)
view_of = |table, count| SelectionCore.shown(table, upto(count), selectable)

## Measure one rule on `input`, and how many rows it leaves selected or names.
measured! : Input => { found : U64, wanted : U64, stats : Star.Stats }
measured! = |input| {
	{ op, count, changed } = input
	keys = spread(input)
	every = |table| SelectionCore.of_keys(upto(count), table, selectable)
	settled! = |write, left, wanted| {
		table = TableCore.begin_changes(full(count))
		held = every(table)
		now = write(table)
		m = Star.start_measure!("settle")
		after = SelectionCore.settle(held, SelectionCore.part(now, left), selectable)
		stats = m.finish!()
		{ found: after.len(), wanted, stats }
	}
	replaced! = |gone, wanted| {
		table = TableCore.begin_changes(full(count))
		held = every(table)
		old = gone.fold(table, |out, key| out.remove(key))
		# The next table lacks other rows, taken out after it came.
		lost = gone.map(|key| key + 1)
		new = lost.fold(TableCore.kept(full(count), TableCore.mark(old)), |out, key| out.remove(key))
		(old_left, new_left) = (left_of(gone), left_of(lost))
		m = Star.start_measure!("replace")
		(before, now) = (SelectionCore.part(old, old_left), SelectionCore.part(new, new_left))
		after = SelectionCore.settle(SelectionCore.replaced(held, before, now, selectable), now, selectable)
		stats = m.finish!()
		{ found: after.len(), wanted, stats }
	}
	gesture! = |windows, wanted| {
		table = full(count)
		(held, view) = (every(table), view_of(table, count))
		m = Star.start_measure!("gesture")
		after = SelectionCore.gesture(held, view, Take(windows))
		stats = m.finish!()
		{ found: after.len() + SelectionCore.shown_keys(after, view).len(), wanted: wanted * 2, stats }
	}
	answers! = |begin, wanted| {
		start = begin(TableCore.begin_changes(TableCore.watch(full(count))))
		everything = SelectionCore.Picks.none(start).ask(Select(upto(count)))
		var $table = start
		var $picks = everything.answer(TableCore.followed(start, True), |_, _| True)
		m = Star.start_measure!("answers")
		for key in keys {
			$table = $table.update(key, |row| { ..row, heading: True })
			$picks = $picks.follow($table, selectable)
			$table = TableCore.followed($table, True)
		}
		stats = m.finish!()
		{ found: $picks.selected().len(), wanted, stats }
	}
	match op {
		# Two of three rows are in the view that counts. The turn writes some
		# rows and takes them out of the selection.
		Counted => {
			table = TableCore.begin_changes(TableCore.watch(full(count)))
			keep = |key, _| key % 3 != 0
			all_picked = SelectionCore.Picks.none(table).ask(Select(upto(count))).answer(TableCore.followed(table, True), |_, _| True).rest()
			first = all_picked.tally(table, keep, First)
			now = TableCore.followed(keys.fold(table, |out, key| out.update(key, |row| { ..row, name: "changed" })), True)
			after = all_picked.ask(Remove(keys)).answer(now, |_, _| True)
			m = Star.start_measure!("counted")
			second = after.tally(now, keep, After(first))
			stats = m.finish!()
			{ found: SelectionCore.Tally.count_of(second), wanted: upto(count).keep_if(|key| key % 3 != 0).len() - keys.keep_if(|key| key % 3 != 0).len(), stats }
		}
		ListedOrdered => {
			rows = OrderedTable.from_list(upto(count).map(|key| { key, row: plain })) ?? crash "settle-scaling: distinct keys refused"
			by_key = OrderedTableCore.rows_of(rows)
			picks = SelectionCore.Picks.none(by_key).ask(Select(keys)).answer(by_key, |_, _| True)
			m = Star.start_measure!("listed ordered")
			found = picks.listed_ordered(rows, |_, _| True)
			stats = m.finish!()
			{ found: found.len(), wanted: changed, stats }
		}
		# The range is every row but the last `changed`, and a heading follows it.
		StepOn | StepBack | StepPlaced | ClickIn | SelectAll | DragOver => {
			table = full(count).update(count - changed, |row| { ..row, heading: True })
			view = View.build(table, { query: { keep: |_, _| True, sort: |key, _| key }, window: { start: 0, count: 20 }, limit: 512, site: "settle-scaling" })
			ordered = OrderedTable.from_list(upto(count).map(|key| { key, row: { ..plain, heading: key == count - changed } })) ?? crash "settle-scaling: distinct keys refused"
			list_ = if (op == StepPlaced) Placed(OrderedView.build(ordered, { filter: Every, window: { start: 0, count: 20 }, limit: 512, site: "settle-scaling" }).view, ordered) else Sorted(view, table)
			where_ = { list: [], order: 1, saw: 1 }
			made = |picks, gesture| (Gestures.apply(picks, gesture, where_, list_, selectable) ?? crash "settle-scaling: a gesture in the present order is refused").picks.rest()
			first = made(SelectionCore.Picks.none(if (op == StepPlaced) OrderedTableCore.rows_of(ordered) else table), Only(0))
			range = if (op == SelectAll or op == DragOver) first else made(first, Extend(count - changed - 1))
			gesture = match op {
				StepOn => Step({ by: 1, extend: True })
				StepBack => Step({ by: -1, extend: True })
				StepPlaced => Step({ by: 1, extend: True })
				SelectAll => Everything
				DragOver => Drag({ from: count - changed, to: count - 1 })
				_ => Toggle(count // 4)
			}
			m = Star.start_measure!("gesture")
			after = Gestures.apply(range, gesture, where_, list_, selectable) ?? crash "settle-scaling: a gesture in the present order is refused"
			news = after.picks.changed_since({ seen: range.version_of(), most: 39 })
			stats = m.finish!()
			wanted = match op {
				StepOn | StepPlaced => count - changed + 1
				SelectAll => count - 1
				# Over the heading alone, the row selected before stays.
				DragOver => if (changed == 1) U64.min(count - 1, 1) else changed - 1
				_ => count - changed - 1
			}
			known = match news {
				Keys(named) => named.len() <= 39
				Many => op == SelectAll or (op == DragOver and changed > 39)
			}
			{ found: if (known) after.picks.selected().len() else count + 1, wanted, stats }
		}
		Listed => {
			table = TableCore.begin_changes(TableCore.watch(full(count)))
			picks = SelectionCore.Picks.none(table).ask(Select(keys)).answer(TableCore.followed(table, True), |_, _| True)
			m = Star.start_measure!("listed")
			found = picks.listed(table, { keep: |_, _| True, sort: |key, _| count - key })
			stats = m.finish!()
			{ found: if (found == keys.fold([], |out, key| [key].concat(out))) found.len() else 0, wanted: changed, stats }
		}
		Answers => answers!(|table| table, count - changed)
		AnswersAll => answers!(|table| table.update_all(|key, row| { ..row, heading: key % 2 == 0 }), count // 2 - keys.count_if(|key| key % 2 == 1))
		Remove => settled!(|table| keys.fold(table, |out, key| out.remove(key)), left_of(keys), count - changed)
		Return => settled!(|table| keys.fold(table, |out, key| out.remove(key).insert(key, plain)), left_of(keys), count)
		Update => settled!(|table| keys.fold(table, |out, key| out.update(key, |row| { ..row, name: "changed" })), Dict.empty(), count)
		Head => settled!(|table| keys.fold(table, |out, key| out.update(key, |row| { ..row, heading: True })), Dict.empty(), count - changed)
		UpdateAll => settled!(|table| table.update_all(|_, row| { ..row, name: "changed" }), Dict.empty(), count)
		HeadAll => settled!(|table| table.update_all(|key, row| { ..row, heading: key % 2 == 0 }), Dict.empty(), count // 2)
		Replace => replaced!([], count)
		# Every second row at most, so that a row and the one after it differ.
		ReplaceLeft => {
			gone = upto(U64.min(changed, count // 2)).map(|at| at * 2)
			replaced!(gone, count - gone.len() * 2)
		}
		Range => gesture!([{ start: count - changed, count: changed }], count - changed)
		Apart => gesture!(keys.map(|start| { start, count: 1 }), count - changed)
		Keys => {
			table = full(count)
			m = Star.start_measure!("keys")
			picked = SelectionCore.of_keys(keys, table, selectable)
			stats = m.finish!()
			{ found: picked.len() + table.len(), wanted: changed + count, stats }
		}
		Shown => {
			table = full(count)
			(held, order) = (every(table), upto(count))
			m = Star.start_measure!("shown")
			found = SelectionCore.shown_keys(held, SelectionCore.shown(table, order, selectable))
			stats = m.finish!()
			{ found: found.len() + table.len(), wanted: count * 2, stats }
		}
	}
}

bound : Input -> { bytes : U64, allocs : U64 }
bound = |{ op, count, changed }| match op {
	UpdateAll | HeadAll | Replace | ReplaceLeft | Shown => { bytes: count * 64 + 4096, allocs: 128 }
	Remove | Return | Update | Head | Range | Apart => { bytes: changed * 64 + count // 64 + 2048, allocs: 24 }
	Counted => { bytes: changed * 128 + 2048, allocs: 24 }
	StepOn | StepBack | StepPlaced | ClickIn => { bytes: count // 32 + 6144, allocs: 80 }
	SelectAll => { bytes: count * 16 + count // 4 + 6144, allocs: count // 2048 + 80 }
	DragOver => { bytes: changed * 32 + count // 32 + 6144, allocs: changed // 2048 + 80 }
	Listed => { bytes: changed * 128 + 2048, allocs: 24 }
	ListedOrdered => { bytes: changed * 128 + count + 2048, allocs: count // 128 + 24 }
	Answers => { bytes: changed * 2400, allocs: changed * 24 }
	AnswersAll => { bytes: changed * 2400 + count * 64 + 4096, allocs: changed * 24 + 128 }
	Keys => {
		chunks = count // 2048 + 1
		{ bytes: changed * 64 + count // 64 + 2048 + chunks * 520, allocs: 24 + chunks }
	}
}

most_rows : U64
most_rows = 50_000

test! : Input => Fuzz.Outcome
test! = |input| if (input.count == 0 or input.count > most_rows or input.changed == 0 or input.changed > input.count) Fuzz.reject else {
	{ found, wanted, stats } = measured!(input)
	if found != wanted {
		crash "settle-scaling: ${Str.inspect(input)} found ${found.to_str()} rows, not ${wanted.to_str()}"
	}
	most = bound(input)
	if stats.requested_bytes > most.bytes or stats.allocs > most.allocs {
		crash "settle-scaling: ${Str.inspect(input)} requested ${stats.requested_bytes.to_str()} bytes in ${stats.allocs.to_str()} allocations, with ${most.bytes.to_str()} and ${most.allocs.to_str()} allowed"
	}
	Fuzz.keep
}

ops : List(Op)
ops = [Remove, Return, Update, Head, UpdateAll, HeadAll, Replace, ReplaceLeft, Range, Apart, Keys, Shown, Counted, Listed, ListedOrdered, StepOn, StepBack, StepPlaced, ClickIn, SelectAll, DragOver]

## The answers of one turn, at two counts.
shared : List(Op)
shared = [Answers, AnswersAll]

example = |input| {
	{ op, count, changed } = input
	Fuzz.example({ name: "${Str.inspect(op)}-${changed.to_str()}-of-${count.to_str()}", revision: "3", make: || input })
}

fuzz_target = Fuzz.target_with!({
	name: "settle-scaling",
	examples: shared.map(|op| [8.U64, 256].map(|changed| example({ op, count: 2000, changed }))).join().concat(ops.map(|op| [(2000.U64, 100.U64), (2000, 1000), (50_000, 100), (50_000, 1000)].map(|(count, changed)| example({ op, count, changed }))).join()),
	generator: Fuzz.map2(
		Fuzz.map(Fuzz.u8, |byte| ops.concat(shared).get(byte.to_u64() % (ops.len() + shared.len())) ?? Remove),
		Fuzz.map2(Fuzz.u64_in(1, 10_000), Fuzz.u64_in(1, 1000), |count, changed| { count, changed: U64.min(changed, count) }),
		|op, { count, changed }| { op, count, changed },
	),
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzSettleScalingProperty := [].{
	target = fuzz_target
}

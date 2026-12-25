import pf.Engine exposing [Elem, OrderedTable, Signal, Table]
import pf.Html

## A list of 1,000 tasks ordered by hand: an ordered table cell drawn
## through a filtered, counted ordered view with a window of ten, whose
## rows read the picked keys (a table cell) as a selection. A box in the list
## asks the view for the keys at positions of its whole order.
OrderedApp := [Ordered].{

	## One task: its title and whether it is done.
	Task : { title : Str, done : Bool }

	## The tasks, in the order they start in. Every third is done.
	tasks : OrderedTable(U64, Task)
	tasks = match OrderedTable.from_list(OrderedApp.keys(0, 1000).map(|key| { key, row: { title: "Task ${key.to_str()}", done: key % 3 == 2 } })) {
		Ok(table) => table
		Err(DuplicateKey(key)) => crash "OrderedApp.tasks lists the key ${key.to_str()} twice"
	}

	## The keys from `start` below `end`, in order.
	keys : U64, U64 -> List(U64)
	keys = |start, end| {
		var $keys = []
		for key in start..<end {
			$keys = $keys.append(key)
		}
		$keys
	}

	## Which tasks the list shows.
	Filter : [All, Active]

	## Whether `filter` shows a task.
	shows : Filter -> (U64, Task -> Bool)
	shows = |filter| |_, task| match filter {
		All => True
		Active => !task.done
	}

	## The store: the tasks, the picked keys, the filter and the window.
	store = Engine.store(
		OrderedApp.Ordered,
		{
			tasks: Engine.ordered_table(OrderedApp.tasks),
			picked: Engine.table(Table.empty({})),
			filter: Engine.cell(All),
			window: Engine.cell({ start: 0.U64, count: 10.U64 }),
			asked: Engine.cell("Nothing asked"),
		}.Engine.Cells,
	)

	## The store's cells.
	cells = OrderedApp.store.cells()

	program : Engine.Program
	program = Engine.program_store({ storage_keys: [], max_inflight: 8 }, |_boot| OrderedApp.store, |_boot| OrderedApp.view({}))

	## What "Move up" writes for `key`, given the tasks before it writes: a
	## move before the task before it, read from the reading, written by key
	## in the cell's own table. The first task, or a key the tasks no longer
	## hold, writes nothing.
	moved_up : OrderedTable(U64, Task), U64 -> List(Engine.Write(_))
	moved_up = |table, key| match table.neighbours(key) {
		Ok({ before: Ok(previous), .. }) => [OrderedApp.cells.tasks.update(|held| held.move(key, Before(previous)))]
		_ => []
	}

	## What "Undo" writes, given the tasks before it writes: the writes that
	## undo the last turn that wrote them, rows and order alike.
	undone : OrderedTable(U64, Task) -> List(Engine.Write(_))
	undone = |table| match table.inverse() {
		Ok(writes) => [OrderedApp.cells.tasks.update(|held| held.apply(writes))]
		Err(Rewritten) => []
	}

	## What the box asks: the order's revision, then the start and the count
	## of each range. Anything else names no order, so it is refused as one
	## that has changed.
	asked_ranges : Str -> Engine.AskedRanges({})
	asked_ranges = |text| {
		nothing = { order: U64.highest, windows: [] }
		numbers = text.split_on(" ").map(U64.from_str)
		if numbers.len() % 2 == 0 or numbers.any(|number| number.is_err()) {
			nothing
		} else {
			at = |index| (numbers.get(index) ?? Ok(0)) ?? 0
			windows = OrderedApp.keys(0, numbers.len() // 2).map(|range| { tag: {}, window: { start: at(2 * range + 1), count: at(2 * range + 2) } })
			{ order: at(0), windows }
		}
	}

	## What the page says of an answer.
	told : Try(List(Engine.RangeKeys({}, U64)), [OrderChanged]) -> Str
	told = |found| match found {
		Err(OrderChanged) => "Another order"
		Ok(ranges) => "Tasks ${Str.join_with(ranges.map(|range| Str.join_with(range.keys.map(|key| key.to_str()), " ")), ", ")}"
	}

	## One drawn row: its title, whether it is picked, and a button that
	## picks it.
	row : Signal(r, U64), Signal(r, Task), Signal(r, Str) -> Elem(r)
		where [r.store : () -> Engine.Reach(r, _)]
	row = |key, task, picked|
		Html.li(
			[Engine.test_id_s(key.map(|id| "row-${id.to_str()}")), Engine.class_s(picked)],
			[
				Html.span_s(task.map(|t| t.title), []),
				Html.button_s(key.map(|id| "Pick ${id.to_str()}"), [], Engine.handle_by(key, |id, _| [OrderedApp.cells.picked.update(|table| if (table.contains(id)) table.remove(id) else table.insert(id, {}))])),
			],
		)

	## The buttons: each a decision over the cells.
	toolbar : {} -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	toolbar = |{}| {
		list = OrderedApp.cells.tasks
		Html.div(
			"toolbar",
			[
				Html.button("Move 5 first", [], Engine.does([list.update(|table| table.move(5, First))])),
				Html.button("Move 7 first", [], Engine.does([list.update(|table| table.move(7, First))])),
				Html.button("Move 6 up", [], Engine.handle_by(list.signal(), |table, _| OrderedApp.moved_up(table, 6))),
				Html.button("Move 900 last", [], Engine.does([list.update(|table| table.move(900, Last))])),
				Html.button("Move 5 before 5", [], Engine.does([list.update(|table| table.move(5, Before(5)))])),
				Html.button("Insert after 2", [], Engine.does([list.update(|table| table.insert_at(2000, { title: "Task new", done: False }, After(2)))])),
				Html.button("Rename 3", [], Engine.does([list.update(|table| table.update(3, |task| { ..task, title: "Task three" }))])),
				Html.button("Finish 4", [], Engine.does([list.update(|table| table.update(4, |task| { ..task, done: True }))])),
				Html.button("Undo", [], Engine.handle_by(list.signal(), |table, _| OrderedApp.undone(table))),
				Html.button("Active", [], Engine.does([OrderedApp.cells.filter.set(Active)])),
				Html.button("All", [], Engine.does([OrderedApp.cells.filter.set(All)])),
			],
		)
	}

	## The page: the toolbar and the filtered list through a window of ten,
	## its count of kept tasks on the list's `data-count`.
	view : {} -> Elem(Engine.StoreRoot(_))
	view = |{}| {
		picked = Engine.keyed_table(OrderedApp.cells.picked, |held| if (held.is_ok()) "picked" else "")
		Html.div(
			"ordered",
			[
				OrderedApp.toolbar({}),
				Html.p_s(OrderedApp.cells.asked.signal(), [Engine.test_id("asked")]),
				Html.ul(
					[Engine.test_id("rows")],
					[
						Engine.element("input", [Html.aria_label("Ask")], []),
						Engine.ordered_view_where(
							OrderedApp.cells.tasks,
							{
								query: OrderedApp.cells.filter.signal(),
								keep: OrderedApp.shows,
								window: OrderedApp.cells.window.signal(),
								count: Counted("data-count"),
								ranges: Ranged(
									Engine.view_ranges({
										event: "input",
										order: "data-order",
										read: OrderedApp.asked_ranges,
										on_keys: Engine.handle(|found| [OrderedApp.cells.asked.set(OrderedApp.told(found))]),
									}),
								),
							},
							|key, task| OrderedApp.row(key, task.signal(), picked.select()),
						),
					],
				),
			],
		)
	}
}

## "Move 6 up" moves a task before the one before it and writes nothing for
## the first; undoing the move puts the order back.
expect {
	moved = OrderedApp.store.after(OrderedApp.moved_up(OrderedApp.tasks, 6))
	first = OrderedApp.moved_up(OrderedApp.tasks, 0)
	tasks = moved.read(OrderedApp.cells.tasks)
	undo = tasks.inverse()?
	undone = moved.after([OrderedApp.cells.tasks.update(|held| held.apply(undo))]).read(OrderedApp.cells.tasks)
	order = |t| t.slice({ start: 4, count: 3 }).map(|e| e.key)
	(order(tasks), first.len(), order(undone)) == ([4, 6, 5], 0, [4, 5, 6])
}

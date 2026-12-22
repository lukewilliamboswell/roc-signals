import pf.Engine exposing [Elem, OrderedTable, Signal, State]
import pf.Html

## A plan whose steps the user orders by hand: an ordered table drawn
## through a filtered ordered view.
Steps := [Steps].{

	## One step of the plan.
	Step : { title : Str, done : Bool }

	# region table
	## The steps the plan starts with, in order.
	first_steps : OrderedTable(Str, Step)
	first_steps = match OrderedTable.from_list(["Plan", "Build", "Test", "Ship"].map(|title| { key: title, row: { title, done: False } })) {
		Ok(table) => table
		Err(DuplicateKey(title)) => crash "Steps.first_steps lists ${title} twice"
	}

	## Which steps the list shows.
	Show : [Every, Open]

	store = Engine.store(
		Steps.Steps,
		{
			steps: Engine.ordered_table(Steps.first_steps),
			show: Engine.cell(Every),
		}.Engine.Cells,
	)
	# endregion table

	cells : {
		steps : Engine.Cell(_, OrderedTable(Str, Step)),
		show : Engine.Cell(_, Show),
	}
	cells = Steps.store.cells()

	program : Engine.Program
	program = Engine.program_store({ storage_keys: [], max_inflight: 8 }, |_boot| Steps.store, |_boot| Steps.view({}))

	# region moves
	## Move a step up: before the step before it. The decision reads the
	## table to find that step, and writes the move by key; the first step
	## writes nothing.
	move_up : OrderedTable(Str, Step), Str -> List(Engine.Write(_))
	move_up = |table, key| match table.neighbours(key) {
		Ok({ before: Ok(previous), .. }) => [Steps.cells.steps.update(|held| held.move(key, Before(previous)))]
		_ => []
	}

	## Move a step down: after the step after it.
	move_down : OrderedTable(Str, Step), Str -> List(Engine.Write(_))
	move_down = |table, key| match table.neighbours(key) {
		Ok({ after: Ok(next), .. }) => [Steps.cells.steps.update(|held| held.move(key, After(next)))]
		_ => []
	}

	## Add a step just after `key`.
	add_after : Str, Str -> Engine.Write(_)
	add_after = |key, title| Steps.cells.steps.update(|held| held.insert_at(title, { title, done: False }, After(key)))
	# endregion moves

	# region undo
	## Undo the last turn that wrote the steps: its rows and its order.
	undo : OrderedTable(Str, Step) -> List(Engine.Write(_))
	undo = |table| match table.inverse() {
		Ok(writes) => [Steps.cells.steps.update(|held| held.apply(writes))]
		Err(Rewritten) => []
	}
	# endregion undo

	# region row
	## One drawn step: its title, and buttons that move it and finish it.
	row : Signal(r, Str), State(r, Step) -> Elem(r)
		where [r.store : () -> Engine.Reach(r, _)]
	row = |key, step| {
		steps = Steps.cells.steps
		Html.li(
			[Engine.test_id_s(key)],
			[
				Html.span_s(step.signal().map(|s| if (s.done) "${s.title} (done)" else s.title), []),
				Html.button_s(key.map(|k| "Up ${k}"), [], Engine.handle_by({ key, table: steps.signal() }.Engine.Signal, |{ key: k, table }, _| Steps.move_up(table, k))),
				Html.button_s(key.map(|k| "Down ${k}"), [], Engine.handle_by({ key, table: steps.signal() }.Engine.Signal, |{ key: k, table }, _| Steps.move_down(table, k))),
				Html.button_s(key.map(|k| "Finish ${k}"), [], step.update(|s| { ..s, done: True })),
			],
		)
	}
	# endregion row

	# region view
	## The page: the steps the filter shows, in the order the user gave
	## them, through an ordered view.
	view : {} -> Elem(Engine.StoreRoot(_))
	view = |{}| {
		steps = Steps.cells.steps
		Html.div(
			"plan",
			[
				Html.button("Open steps", [], Engine.does([Steps.cells.show.set(Open)])),
				Html.button("Every step", [], Engine.does([Steps.cells.show.set(Every)])),
				Html.button("Add Review", [], Engine.does([Steps.add_after("Test", "Review")])),
				Html.button("Undo", [], Engine.handle_by(steps.signal(), |table, _| Steps.undo(table))),
				Html.ul(
					[Engine.test_id("steps")],
					[
						Engine.ordered_view_where(
							steps,
							{
								query: Steps.cells.show.signal(),
								keep: |show| |_key, step| show == Every or !step.done,
								window: Engine.const(Engine.every_row),
							},
							|key, step| Steps.row(key, step),
						),
					],
				),
			],
		)
	}
	# endregion view
}

# region expects
## Moving a step up writes one move by key, and undoing it puts the order
## back; the first step has nowhere to go.
expect {
	moved = Steps.store.after(Steps.move_up(Steps.first_steps, "Test"))
	order = |store| store.read(Steps.cells.steps).to_list().map(|e| e.key)
	undone = moved.after(Steps.undo(moved.read(Steps.cells.steps)))
	actual = { moved: order(moved), first: Steps.move_up(Steps.first_steps, "Plan").len(), undone: order(undone) }
	actual == { moved: ["Plan", "Test", "Build", "Ship"], first: 0, undone: ["Plan", "Build", "Test", "Ship"] }
}
# endregion expects

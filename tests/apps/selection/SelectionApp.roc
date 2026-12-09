import pf.Engine exposing [Elem, Signal, Table]
import pf.Html

## Keyed selections over 1,000 rows: a set of picked keys and a note per
## key, each a table cell read by a table view's drawn rows; one focused
## key, read by the same rows and by an `each`.
SelectionApp := [Selection].{

	## The rows the app draws, by key.
	items : Table(U64, Str)
	items = match Table.from_list(SelectionApp.keys(0, 1000).map(|key| { key, row: "Item ${key.to_str()}" })) {
		Ok(table) => table
		Err(DuplicateKey(key)) => crash "SelectionApp.items lists the key ${key.to_str()} twice"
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

	## The store: the rows, the picked keys, a note per key, the focused
	## key and the window the table view draws.
	store = Engine.store(
		SelectionApp.Selection,
		{
			items: Engine.table(SelectionApp.items),
			picked: Engine.table(Table.empty({})),
			notes: Engine.table(Table.empty({})),
			focus: Engine.cell(Unselected),
			window: Engine.cell({ start: 0.U64, count: 10.U64 }),
		}.Engine.Cells,
	)

	## The store's cells.
	cells = SelectionApp.store.cells()

	program : Engine.Program
	program = Engine.program_store({ storage_keys: [], max_inflight: 8 }, |_boot| SelectionApp.store, |_boot| SelectionApp.view({}))

	## The picks with `key` picked if it was not, and put back if it was.
	toggled : Table(U64, {}), U64 -> Table(U64, {})
	toggled = |table, key| if (table.contains(key)) table.remove(key) else table.insert(key, {})

	## The picks with every key of `written` toggled, as keyed writes of one
	## event.
	toggled_all : Table(U64, {}), List(U64) -> Table(U64, {})
	toggled_all = |table, written| written.fold(table, |held, key| SelectionApp.toggled(held, key))

	## Every key from `start` below `end` picked: a whole rewrite of the
	## picks table.
	range_picked : U64, U64 -> Table(U64, {})
	range_picked = |start, end| match Table.from_list(SelectionApp.keys(start, end).map(|key| { key, row: {} })) {
		Ok(table) => table
		Err(DuplicateKey(_)) => Table.empty({})
	}

	## What "Undo picks" writes, given the picks before it writes: the
	## writes that undo the last turn that wrote them, which the table's
	## changes hold until the next turn that writes it. A whole rewrite
	## has none.
	undone : Table(U64, {}) -> List(Engine.Write(_))
	undone = |table| match table.inverse() {
		Ok(writes) => [SelectionApp.cells.picked.update(|held| held.apply(writes))]
		Err(Rewritten) => []
	}

	## One drawn row: its text, whether it is picked, whether it is focused
	## and its note, each read as a selection of the row's key.
	row : Signal(r, U64), Signal(r, Str), Signal(r, Str), Signal(r, Str), Signal(r, Str) -> Elem(r)
		where [r.store : () -> Engine.Reach(r, _)]
	row = |key, text, picked, focused, note|
		Html.li(
			[Engine.test_id_s(key.map(|id| "row-${id.to_str()}")), Engine.class_s(picked), Engine.attr_s("data-focus", focused)],
			[
				Html.span_s(text, []),
				Html.span_s(note, []),
				Html.button_s(key.map(|id| "Pick ${id.to_str()}"), [], Engine.handle_by(key, |id, _| [SelectionApp.cells.picked.update(|table| SelectionApp.toggled(table, id))])),
			],
		)

	## The buttons: each a decision over the selection cells.
	toolbar : {} -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	toolbar = |{}| {
		picked = SelectionApp.cells.picked
		Html.div(
			"toolbar",
			[
				Html.button("Pick 3 and 5", [], Engine.does([picked.update(|table| SelectionApp.toggled_all(table, [3, 5]))])),
				Html.button("Pick 500", [], Engine.does([picked.update(|table| SelectionApp.toggled(table, 500))])),
				Html.button("Pick the first hundred", [], Engine.does([picked.set(SelectionApp.range_picked(0, 100))])),
				Html.button("Pick none", [], Engine.does([picked.set(Table.empty({}))])),
				Html.button("Undo picks", [], Engine.handle_by(picked.signal(), |table, _| SelectionApp.undone(table))),
				Html.button("Note 4", [], Engine.does([SelectionApp.cells.notes.update(|table| table.put(4, "noted"))])),
				Html.button("Focus 2", [], Engine.does([SelectionApp.cells.focus.set(Selected(2))])),
				Html.button("Focus 7", [], Engine.does([SelectionApp.cells.focus.set(Selected(7))])),
				Html.button("Focus none", [], Engine.does([SelectionApp.cells.focus.set(Unselected)])),
				Html.button("Scroll and pick 12", [], Engine.does([picked.update(|table| SelectionApp.toggled(table, 12)), SelectionApp.cells.window.set({ start: 5, count: 10 })])),
			],
		)
	}

	## The page: the toolbar, a table view of the rows through a window of
	## ten, and an `each` of four keys that reads the focused key as text.
	view : {} -> Elem(Engine.StoreRoot(_))
	view = |{}| {
		picked = Engine.keyed_table(SelectionApp.cells.picked, |held| if (held.is_ok()) "picked" else "")
		noted = Engine.keyed_table(SelectionApp.cells.notes, |held| held ?? "")
		focused = Engine.keyed_maybe(SelectionApp.cells.focus.signal(), "focused", "")
		named = Engine.keyed(
			SelectionApp.cells.focus.signal().map(
				|held| match held {
					Selected(key) => key.to_str()
					Unselected => ""
				},
			),
			"focused",
			"",
		)
		Html.div(
			"selection",
			[
				SelectionApp.toolbar({}),
				Html.ul(
					[Engine.test_id("rows")],
					[
						Engine.table_view(
							SelectionApp.cells.items,
							{ query: Engine.const({}), plan: |_| { keep: |_, _| True, sort: |key, _| key }, window: SelectionApp.cells.window.signal() },
							|key, text| SelectionApp.row(key, text.signal(), picked.select(), focused.select(), noted.select()),
						),
					],
				),
				Html.ul(
					[Engine.test_id("names")],
					[Engine.each(Engine.const(Engine.Rows.distinct(["1", "2", "7", "9"], |key| key)), |entry| Html.li([Engine.test_id_s(entry.key().map(|key| "name-${key}")), Engine.attr_s("data-focus", entry.select(named))], [Html.span_s(entry.key(), [])]))],
				),
			],
		)
	}
}

## Toggling a key twice puts the picks back, and undoing a turn's toggles
## restores the picks that turn began with.
expect {
	start = SelectionApp.range_picked(0, 2)
	once = SelectionApp.toggled_all(start, [1, 5])
	undone = match once.inverse() {
		Ok(writes) => once.apply(writes)
		Err(Rewritten) => once
	}
	actual = { once: [0, 1, 5].map(|key| once.contains(key)), undone: [0, 1, 5].map(|key| undone.contains(key)) }
	actual == { once: [True, False, True], undone: [True, True, False] }
}

app [main] { pf: platform "../../../platform/main.roc" }

import pf.Engine exposing [Elem, Signal, State, Table]
import pf.Html

## A list of contacts in which the user selects rows, and a heading that
## can't be selected.
main : Engine.Program
main = Engine.program_store({ storage_keys: [], max_inflight: 32 }, |_boot| store, |_boot| page())

Contact : { name : Str, is_heading : Bool }

Tag := [App]

people : Table(U64, Contact)
people = match Table.from_list([
	{ key: 1, row: { name: "Family", is_heading: True } },
	{ key: 2, row: { name: "Ada", is_heading: False } },
	{ key: 3, row: { name: "Ben", is_heading: False } },
]) {
	Ok(table) => table
	Err(DuplicateKey(key)) => crash "people lists the key ${key.to_str()} twice"
}

# region store
store = Engine.store(
	Tag.App,
	{
		contacts: Engine.selectable_table({
			rows: people,
			selectable: |_, contact| !contact.is_heading,
		}),
		search: Engine.cell(""),
		open: Engine.cell(Nobody),
	}.Engine.Cells,
)

cells : { contacts : Engine.SelectableTable(_, U64, Contact), search : Engine.Cell(_, Str), open : Engine.Cell(_, [Nobody, Open(U64)]) }
cells = store.cells()

# endregion store

## The contacts whose name holds what the user searches for, by key.
plan : Str -> Engine.QueryPlan(U64, Contact, U64)
plan = |search| { keep: |_, contact| contact.name.contains(search), sort: |key, _| key }

# region count
shown_count : () -> Elem(Engine.StoreRoot(_))
shown_count = || Engine.selected_in(
	cells.contacts,
	{ query: cells.search.signal(), plan },
	|{ count, .. }| Html.p_s(count.map(|n| "${n.to_str()} of them shown"), [Engine.test_id("shown")]),
)

# endregion count

# region delete
delete : () -> Engine.HandlerOf(Engine.StoreRoot(_), _)
delete = || Engine.handle_shown(
	cells.contacts,
	{ query: cells.search.signal(), plan },
	|keys, _| [cells.contacts.rows.update(|table| keys.fold(table, |held, key| held.remove(key)))],
)

# endregion delete

# region gestures
gestures : () -> Engine.RowGestures(Engine.StoreRoot(_), U64, Contact)
gestures = || Engine.row_gestures(
	cells.contacts,
	{
		event: "input",
		order: "data-order",
		answer: "data-answer",
		read: asked,
		on_change: Runs(at_most_nine()),
		on_activate: Runs(Engine.handle(|key| [cells.open.set(Open(key))])),
	},
)

contact_list : () -> Elem(Engine.StoreRoot(_))
contact_list = || {
	selected = cells.contacts.selection.rows()
	Engine.table_view(
		cells.contacts.rows,
		{ query: cells.search.signal(), plan, window: Engine.const(Engine.every_row), ranges: Selecting(gestures()) },
		|key, contact| row(key, contact, selected.select()),
	)
}

# endregion gestures

# region nine
at_most_nine : () -> Engine.HandlerOf(Engine.StoreRoot(_), Engine.Chosen(U64))
at_most_nine = || Engine.handle(
	|chosen| if (chosen.len_with_hidden() > 9) [cells.contacts.selection.select(chosen.keys_with_hidden().take_first(9))] else [],
)

# endregion nine

# region read
## The text of the event has the number of the event, the order that the page
## saw and the gesture, as in `3 1 extend 12`.
asked : Str -> Engine.AskedGesture
asked = |text| {
	fields = text.split_on(" ")
	number = |index| U64.from_str(fields.get(index) ?? "") ?? crash "a gesture without a number: ${text}"
	gesture = match fields.drop_first(2) {
		["only", ..] => Only(number(3))
		["toggle", ..] => Toggle(number(3))
		["toggle-alone", ..] => ToggleAlone(number(3))
		["toggle-focus"] => ToggleFocus
		["extend", ..] => Extend(number(3))
		["drag", ..] => Drag({ from: number(3), to: number(4) })
		["down", .. as shift] => Step({ by: 1, extend: shift == ["shift"] })
		["up", .. as shift] => Step({ by: -1, extend: shift == ["shift"] })
		["all"] => Everything
		["none"] => Nothing
		["open"] => Activate(Focus)
		["open", ..] => Activate(At(number(3)))
		_ => crash "an unknown gesture: ${text}"
	}
	{ number: number(0), order: number(1), gesture }
}

expect asked("3 1 extend 12") == { number: 3, order: 1, gesture: Extend(12) }
expect asked("4 1 up shift").gesture == Step({ by: -1, extend: True })

# endregion read

# region page
## Select All leaves the heading out, because it isn't selectable. The field in
## the list sends the text of a gesture, as a script of a page would for its
## clicks and keys.
page : () -> Elem(Engine.StoreRoot(_))
page = || {
	contacts = cells.contacts
	Html.div(
		"contacts",
		[
			Html.p_s(contacts.selection.len_with_hidden().map(|count| "${count.to_str()} selected"), [Engine.test_id("count")]),
			Html.button("Select all", [], Engine.does([contacts.selection.select([1, 2, 3])])),
			Html.button("Clear", [], Engine.does([contacts.selection.clear()])),
			Html.text_input(Engine.const("Search"), "search", cells.search.signal(), [], Engine.handle(|typed| [cells.search.set(typed)])),
			shown_count(),
			Html.button("Delete", [], delete()),
			Html.p_s(
				cells.open.signal().map(
					|open| match open {
						Open(key) => "Contact ${key.to_str()} is open"
						Nobody => "No contact is open"
					},
				),
				[Engine.test_id("open")],
			),
			Html.ul(
				[Engine.test_id("contacts")],
				[
					Engine.element("input", [Html.aria_label("Gesture")], []),
					contact_list(),
				],
			),
		],
	)
}

row : Signal(r, U64), State(r, Contact), Signal(r, Bool) -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
row = |key, contact, is_selected|
	Html.li(
		[Engine.class_s(is_selected.map(|yes| if (yes) "selected" else ""))],
		[Html.button_s(contact.signal().map(|held| held.name), [], Engine.handle_by(key, |id, _| [cells.contacts.selection.add([id])]))],
	)

# endregion page

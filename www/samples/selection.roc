app [main] { pf: platform "../../platform/main.roc" }

import pf.Engine exposing [Elem, Signal, State, Table]
import pf.Html

## A list of contacts in which the user selects rows, and a heading that
## can't be selected.
main : Engine.Program
main = Engine.program_store({ storage_keys: [], max_inflight: 32 }, |_boot| store, |_boot| page({}))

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
	}.Engine.Cells,
)

cells : { contacts : Engine.Selectable(_, Table(U64, Contact), U64), search : Engine.Cell(_, Str) }
cells = store.cells()

# endregion store

# region page
## Select All leaves the heading out, because it isn't selectable.
page : {} -> Elem(Engine.StoreRoot(_))
page = |{}| {
	contacts = cells.contacts
	selected = contacts.selection.rows()
	Html.div(
		"contacts",
		[
			Html.p_s(contacts.selection.len_with_hidden().map(|count| "${count.to_str()} selected"), [Engine.test_id("count")]),
			Html.button("Select all", [], Engine.does([contacts.selection.select([1, 2, 3])])),
			Html.button("Clear", [], Engine.does([contacts.selection.clear()])),
			Html.ul(
				[],
				[
					Engine.table_view(
						contacts.rows,
						{ query: Engine.const({}), plan: |_| { keep: |_, _| True, sort: |key, _| key }, window: Engine.const(Engine.every_row) },
						|key, contact| row(key, contact, selected.select()),
					),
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

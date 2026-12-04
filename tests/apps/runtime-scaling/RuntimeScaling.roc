import pf.Engine
import pf.Html

## A fixture for the browser runtime's scaling guard
## (`tests/runtime/runtime-scaling.mjs`): a page of `n` rows, mounted at a
## size the address chooses (`?rows=1000`), and beside them in the same
## list a short table of 20 rows whose turns each change one thing. The
## guard applies the mount and each turn through `runtime.mjs` to a
## counting document at several sizes: the mount's DOM work is linear in
## its rows, and a turn's is the same at every size, whatever the page
## holds.
##
## The turns write only the short table, so the engine's work for each is
## the same at every size too: a table view compares the rows it drew with
## its window, which is linear in the window (engine/design.md), and under
## Boxy on Roc 0.1.0 a keyed write copies the table it writes.
RuntimeScaling := [Rows].{

	## `rank` orders the drawn rows, so a turn can move one row without
	## touching another.
	Row : { name : Str, rank : U64 }

	store = Engine.store(Rows, { rows: Engine.table(Engine.Table.empty({})), page: Engine.table(Engine.Table.empty({})), count: Engine.cell(0.U64) }.Engine.Cells)
	cells = store.cells()

	## The rows of the short table the turns change.
	short : U64
	short = 20

	## The size the address asks for (`?rows=N`), 10 when it names none.
	size_of : Str -> U64
	size_of = |url| {
		query = (url.split_on("#").first() ?? "").split_on("?").drop_first(1).first() ?? ""
		match query.split_on("&").find_first(|part| part.starts_with("rows=")) {
			Ok(part) => U64.from_str(part.drop_prefix("rows=")) ?? 10
			Err(_) => 10
		}
	}

	## A number below ten million in seven digits, so that a row's text and
	## rank are as long at every size and a turn's batch has the same bytes.
	padded : U64 -> Str
	padded = |n| {
		digits = n.to_str()
		"${Str.repeat("0", 7 - digits.count_utf8_bytes())}${digits}"
	}

	## Row `key` of a table as it starts, named with `label`.
	row_of : Str, U64 -> Row
	row_of = |label, key| { name: "${label} ${padded(key)}", rank: key }

	## A table of keys 0 to `count - 1`, its rows named with `label`.
	filled : Str, U64 -> Engine.Table(U64, Row)
	filled = |label, count| match Engine.Table.from_list((0.U64..<count).iter().map(|key| { key, row: row_of(label, key) }).fold(List.with_capacity(count), |out, row| out.append(row))) {
		Ok(table) => table
		Err(DuplicateKey(key)) => crash "RuntimeScaling.filled: the key ${key.to_str()} repeats"
	}

	## Every row of `table` in rank order, drawn as a list item whose text
	## is its name and whose `data-rank` is its rank; `on` is a row's own
	## handler.
	drawn : Engine.Cell(_, Engine.Table(U64, Row)), U64, (Engine.State(_, Row) -> Engine.Elem(_)) -> Engine.Elem(_)
	drawn = |table, count, inner| Engine.table_view(
		table,
		{
			query: Engine.const({}),
			plan: |_| {
				keep: |_, _| True,
				sort: |_, row| row.rank,
				compare: |a, b| if a < b {
					Before
				} else if a == b {
					Same
				} else {
					After
				},
			},
			window: Engine.const({ start: 0, count }),
		},
		|_, row| Html.li([Engine.attr_s("data-rank", row.signal().map(|value| padded(value.rank)))], [inner(row)]),
	)

	## The turns the guard measures, each one change to the short table's
	## drawn rows or to one text: rename a row, a row's own handler, remove
	## one, put it back, move one to the end, and count.
	view : U64 -> Engine.Elem(Engine.StoreRoot(_))
	view = |count| Engine.element(
		"div",
		[],
		[
			Html.button("Rename", [], Engine.does([cells.rows.update(|table| table.update(7, |row| { ..row, name: "${row.name}!" }))])),
			Html.button("Remove", [], Engine.does([cells.rows.update(|table| table.remove(7))])),
			Html.button("Restore", [], Engine.does([cells.rows.update(|table| table.insert(7, row_of("row", 7)))])),
			Html.button("Move", [], Engine.does([cells.rows.update(|table| table.update(3, |row| { ..row, rank: 1000 }))])),
			Html.button("Count", [], Engine.does([cells.count.update(|n| n + 1)])),
			Html.p_s(cells.count.signal().map(|n| "Count ${n.to_str()}"), []),
			Html.ul(
				[],
				[
					drawn(cells.rows, short, |row| Html.button_s(row.signal().map(|value| value.name), [], row.update(|value| { ..value, name: "${value.name}?" }))),
					drawn(cells.page, count, |row| Engine.text_s(row.signal().map(|value| value.name))),
				],
			),
		],
	)

	## The short table and the page of rows the address asks for, mounted
	## with the page.
	program : Engine.Program
	program = Engine.program_store(
		{},
		|boot| store.with_initial(cells.rows, filled("row", short)).with_initial(cells.page, filled("page", size_of(boot.url))),
		|boot| view(size_of(boot.url)),
	)
}

## The address chooses the size, and a missing or unreadable one is 10.
expect (RuntimeScaling.size_of("/?rows=1000"), RuntimeScaling.size_of("/?a=1&rows=4#x"), RuntimeScaling.size_of("/"), RuntimeScaling.size_of("/?rows=x")) == (1000, 4, 10, 10)

## Every name and rank has the same length.
expect [RuntimeScaling.row_of("row", 0).name, RuntimeScaling.row_of("page", 123456).name, RuntimeScaling.padded(1000)] == ["row 0000000", "page 0123456", "0001000"]

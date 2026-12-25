import PortJson
import PortRegistry
import WebEffects
import WebServiceWire
import FileType
import ProgramCore
import WebBoot
import WebEnvironment
import engine.Engine as SharedEngine
import Layout
import FileInternal
import WorkerRuntime
import FileType as CheckedFileType
import Web

## The Web platform’s Engine API forwards to the shared engine package.
import Handoff as HandoffCore

Engine := [].{

	## Validated names are owned by the public Web module; these aliases keep
	## the constructors available beside the builders that consume them.
	Tag : SharedEngine.Tag

	## Attribute grammar, with literal guidance for class and test-id builders.
	AttrName : SharedEngine.AttrName

	## Open nonempty event types, including computed custom event names.
	EventType : SharedEngine.EventType

	## The same Fetch method token held by requests and File factory defaults.
	Method : Web.Method

	## A Fetch method that carries a body, for `File.upload`: never `GET` or
	## `HEAD`, so a literal one does not compile.
	UploadMethod : Web.UploadMethod

	## The context at the top of an application without a store: the context of
	## the [Elem] that `program`'s view returns. Nested contexts ([In], [Row])
	## are built on top of it.
	Root : SharedEngine.Root

	## The context at the top of an app with a store (`program_store`): the
	## instance moves its store, whose storage type is `st`, into each root
	## call and takes it back from the answer. It is the context of
	## the [Elem] that `program_store`'s view returns, written
	## `Engine.StoreRoot(_)`. Other code rarely names it: a function that
	## uses the store is generic over its context, with
	## `where [ctx.store : () -> Reach(ctx, st)]`.
	StoreRoot(st) : SharedEngine.StoreRoot(st)

	## How a context `ctx` reaches the app's store, whose type is `st`.
	## Every context of an app built with `program_store` has one, answered by
	## its `store` method ([StoreRoot], [In] and [Row] each have it), and it
	## is the one thing a function that reads or writes cells asks of its
	## context:
	##
	## ```
	## badge : {} -> Elem(ctx)
	##     where [ctx.store : () -> Engine.Reach(ctx, _)]
	## ```
	##
	## The store's type can be left to the compiler with `_`, as here, or
	## named once in the module that builds the store.
	Reach(ctx, st) : SharedEngine.Reach(ctx, st)

	## The storage type of the store that `tag` names, whose cells'
	## types nest as `st` (see `store`). It is what `st` stands for in a
	## [Cell], a [Write] and a [Reach] of that store.
	Stored(tag, st) : SharedEngine.Stored(tag, st)

	## One cell of the app's store, whose type is `st`, holding an `a`.
	## Get the cells from the [Store] (`cells`); each
	## cell's place in the store comes from its place in the description.
	##
	## A cell is read in any context, at any depth, with no `lift`: `signal` needs
	## only that the context reaches a store of type `st`, which every context of
	## an app built with `program_store` does. It is written by a decision:
	## `set` and `update` make the writes a `handle` or a `react` returns. A
	## write to a cell refreshes the readers of that cell and no one else's.
	Cell(st, a) : SharedEngine.Cell(st, a)

	## One write to the store, as a value: which cells, and how. Make one
	## with `Cell.set`, `Cell.update` or a group's reset
	## (`Cells.with_reset`), and return a list of them from the function
	## given to `handle` or `react`. The list is the whole transition: the
	## engine applies it in order and wakes the readers of exactly the cells
	## it names. Each write's value comes from the one reading the decision
	## was given, so the order of writes to different cells never matters.
	##
	## Two writes of one cell are applied in order too. An `update` changes
	## what the write before it left, and a write after the reset of its group
	## refines the reset ("start again, but with this"). A `set` or a reset
	## replaces what an earlier write left, without a word. So use `set` only
	## for a value that doesn't come from the cell, and `update` for
	## everything else.
	Write(st) : SharedEngine.Write(st)

	## `handle(decide)` is a handler that writes the cells `decide` names,
	## given the event's payload (an input's text, a checkbox's Boolean checked
	## state or a click's modifiers and link facts): one pure function decides
	## a transition that spans cells.
	##
	## ```
	## Engine.on_click(Engine.handle(|_| [cells.count.update(|n| n + 1), cells.last.set("bumped")]))
	## ```
	##
	## Only the cells in the list are written, so a decision that returns
	## `[]` wakes no one. It works at any depth with no `lift`, as cells do.
	## To write local state in the same event, compose it with that state's
	## handler (`Handler.also`).
	handle : (p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> Reach(ctx, st)]
	handle = SharedEngine.handle

	## As `handle`, where `decide` also receives `v`, read once when
	## the event fires and before any of this decision's own writes, so
	## every write is computed from the same reading:
	##
	## ```
	## Engine.handle_by(here, |at, _| if (at.session.is_signed_in()) [cells.loc.set("/home")] else [])
	## ```
	##
	## To read several values, combine them into one with the record
	## builder ([Signal]). Composed after another handler
	## (`first.also(Engine.handle_by(v, ..))`), the reading is taken after
	## `first` has written: `draft.update(|_| "").also(Engine.handle_by(draft.signal(), ..))`
	## reads the emptied draft. Put the decision first to read what the
	## event found.
	handle_by : Signal(ctx, b), (b, p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> Reach(ctx, st)]
	handle_by = SharedEngine.handle_by

	## `does(writes)` is a handler that makes `writes`, whatever the
	## event's payload: the handler of a button whose transition needs
	## nothing from the event.
	##
	## ```
	## Html.button("Reset", [], Engine.does([cells.form.reset, cells.note.set("Started again")]))
	## ```
	##
	## The list is built where the handler is made, once, so it cannot
	## depend on the payload or on a reading: a transition that does is a
	## `handle` or a `handle_by`.
	does : List(Write(st)) -> HandlerOf(ctx, p)
		where [ctx.store : () -> Reach(ctx, st)]
	does = SharedEngine.does

	## `react(decide)` is an effect site's [Reaction] that writes the cells
	## `decide` names, given the value the request was issued for and its
	## result: an answer's whole transition, as `handle` is an event's.
	react : (r, result -> List(Write(st))) -> Reaction(ctx, r, result)
		where [ctx.store : () -> Reach(ctx, st)]
	react = SharedEngine.react

	## As `react`, where `decide` also receives `v`, read once when
	## the result arrives and before any of this decision's own writes.
	## Composed after another reaction (`Reaction.also`), the reading is
	## taken after that reaction has written.
	react_by : Signal(ctx, b), (b, r, result -> List(Write(st))) -> Reaction(ctx, r, result)
		where [ctx.store : () -> Reach(ctx, st)]
	react_by = SharedEngine.react_by

	## A description of cells: build one with `cell` and Roc's record
	## builder, which calls `map2`, and nest one description in another:
	##
	## ```
	## schema = { session: Engine.cell(Anonymous), page: Article.cells({}) }.Cells
	## ```
	##
	## Each cell's place in the store comes from its position in the
	## description, so a feature module exports the description of its own
	## cells and the app nests it as it is. `whole` is the storage of the
	## store the cells end up in and `st` theirs within it; an annotation
	## can leave `st` to the compiler:
	## `cells : {} -> Engine.Cells(whole, _, Handles(whole))`.
	Cells(whole, st, h) : SharedEngine.Cells(whole, st, h)

	## The description of one cell that starts at `init`, a field of the
	## record a store's cells are described with:
	##
	## ```
	## { count: Engine.cell(0), name: Engine.cell("") }.Engine.Cells
	## ```
	##
	## The record builder combines two fields or more. A description of
	## one cell is that cell, put in a record by `map`:
	##
	## ```
	## Engine.cell("").map(|source| { source: source })
	## ```
	cell : a -> Cells(whole, a, Cell(whole, a))
	cell = SharedEngine.cell

	## Keyed rows held in a table cell. Change them through the cell’s update
	## decision; table views reflect those writes in the same turn. A table
	## has no display order: its table views choose filtering and order.
	Table(k, v) : SharedEngine.Table(k, v)

	## The description of one cell holding a table, starting at `start`,
	## for rows that are edited by key and drawn as a list:
	##
	## ```
	## { todos: Engine.table(Engine.Table.empty({})), query: Engine.cell(Todo.all) }.Engine.Cells
	## ```
	##
	## A table that starts with rows written in the program starts at a
	## top-level constant built with `Table.from_list`, which the compiler
	## checks for a repeated key; rows that arrive at run time are written
	## in by a decision (`todos.set(table)`).
	##
	## Its cell is an ordinary [Cell]. A decision changes the table with
	## the table's own operations, so every write records the rows it
	## changed, and it stands in the decision's list beside its other
	## writes:
	##
	## ```
	## Engine.handle_by(key, |id, _| [todos.update(|table| table.update(id, Todo.toggle)), edits.update(|n| n + 1)])
	## ```
	##
	## `table_view` draws a filtered, sorted window of the table from that
	## changes, at the cost of the rows written, never of the table. A write
	## that leaves another table in the cell than the one it held (a `set`
	## of a new one from `Table.from_list`, a copy kept from earlier) is a
	## whole rewrite: every view of the cell rebuilds.
	##
	## Read one row or the count with the cell's `signal`
	## (`todos.signal().map(|table| table.len())`). Such a reader is
	## re-evaluated on every write of the table, and pruned if its result
	## is equal; only a row of a `table_view` wakes for its own row alone.
	table : Table(k, v) -> Cells(whole, Table(k, v), Cell(whole, Table(k, v)))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	table = SharedEngine.table

	## A table-view plan: `keep` selects rows, and `sort` gives the ordered
	## value (`s.order_relative_to`) they are placed by. Ties where two rows
	## have equal sort values keep the order their keys entered the table, so
	## the view's order is total by construction and equal sort values never
	## poison.
	QueryPlan(k, v, s) : SharedEngine.QueryPlan(k, v, s)

	## The part of a view that is drawn: `count` rows from position
	## `start` of the view's order. A window that reaches past the last row
	## draws the rows there are.
	Window : SharedEngine.Window

	## The window that draws every row a view keeps, however many it comes
	## to hold: `window: Engine.const(Engine.every_row)`. It is for a list
	## that is short by nature (the cards of a column, the fields of a
	## form). A row that enters, leaves or moves costs the rows drawn, so a
	## long list wants a window of its own.
	every_row : Window
	every_row = SharedEngine.every_row

	## Whether a view also sets the attribute of this name on its parent
	## element to the number of rows it keeps, in decimal:
	##
	## ```
	## Engine.element(
	##     "ul",
	##     [],
	##     [Engine.table_view(todos, { query, plan: Todo.plan, window, count: Counted("data-count") }, |key, todo| Todo.row(key, todo))],
	## )
	## ```
	##
	## Use it for a long list drawn through a small `window`, when the page
	## must know how many rows there are in all, to size a scroller or to
	## say "12 of 3,400". The attribute is set at mount and again in each
	## turn that changes the number, which the view already holds, so
	## counting costs nothing per row; a reader of the table that counted
	## the rows itself would pass over the table on every write.
	##
	## The view must sit directly inside an element of your view, outside
	## the rows of an `each` or another table view: a counted view with no
	## such parent stops the app when it mounts, naming the site. The
	## attribute belongs to the view: do not also set it on the element,
	## or the two overwrite each other.
	RowCount : SharedEngine.RowCount

	## Whether a view also answers an event of its parent element that names
	## rows by position: see [view_ranges].
	RowRanges(ctx, k, v) : SharedEngine.RowRanges(ctx, k, v)

	## An event of a view's parent element that the view answers with keys,
	## made by [view_ranges].
	ViewRanges(ctx, k) : SharedEngine.ViewRanges(ctx, k)

	## The gestures of a list whose rows the user selects, made by
	## [row_gestures].
	RowGestures(ctx, k, v) : SharedEngine.RowGestures(ctx, k, v)

	## What the user did on a list. `Only`, `Toggle` and `Extend` are a click,
	## alone, with the key that adds one row, and with Shift. `ToggleAlone` is
	## `Toggle` in a list that selects one row at a time: the others leave.
	## `ToggleFocus` is `Toggle` of the row that the user went to last.
	## `Drag` selects the rows from the one pressed to the one at the release.
	## `Step` moves by
	## that many rows that can be selected, up if `by` is negative, and stops
	## at the ends of the list. `Activate` opens a row: the one at a place, or
	## for Return the one that the user selected last. `Show` answers the place of
	## that row and does no more, for a list that has to draw the row before it
	## can answer a key. `Menu` asks for the menu of
	## the row at a place, and changes nothing. `Lift` says that the user begins
	## to drag the row at a place, and `Drop` where they let go: above the row at a
	## place, or at the end of the list. A place counts from 0
	## in the view's order, also outside the window.
	Gesture : SharedEngine.Gesture

	## A gesture as the page sends it: with a number, which comes back in the
	## answer, and the order that it saw, as in [AskedRanges].
	AskedGesture : SharedEngine.AskedGesture

	## The selection that a gesture leaves.
	Chosen(k) : SharedEngine.Chosen(k)

	## The rows that the user dragged ([row_gestures]), and where they go. `keys`
	## are in the order of the list that they came from. `place` is `Before` the
	## next row that the list shows, never one of `keys`, or `Last`, the end of the
	## table, also behind rows that the query hides. It is never `First` or
	## `After`, so a `Move` of each key to `place` keeps their order.
	Moved(k) : SharedEngine.Moved(k)

	## What a list does with gestures ([row_gestures]).
	RowGesturesProps(ctx, k) : SharedEngine.RowGesturesProps(ctx, k)

	## `row_gestures(contacts, { event, order, answer, read })` lets the user
	## select the rows of a selectable table in a view of it. Give the view
	## `ranges: Selecting(…)`.
	##
	## The view's parent element sends `event`, whose text `read` turns into a
	## gesture. The engine applies it in the same turn, whatever rows the page
	## holds: it knows the order, which rows can be selected, and the two ends
	## of the range that the user is selecting. Send one event for each click
	## and key press. A gesture that names a place must be sent before the page
	## takes another turn; one that names another order stops the app.
	##
	## Then the parent's attribute `answer` holds the gesture's number, and
	## after a space the place of the row it went to, which the page should
	## scroll to. There is no place if the gesture went to no row, or if
	## `on_change` refused that row. A change by
	## the app, a sort or a search writes nothing there.
	##
	## `on_change` runs when a gesture changed the selection, before the page
	## sees it, so it can refuse rows by selecting others. `RowSelection.show`
	## also writes the row's place to `answer` with the last gesture's number.
	## `on_activate` gets
	## the key of a row that the user opens. `on_menu` gets the keys that a menu
	## is for: the selected rows that the view shows, in its order, if the
	## clicked row is one of them, and otherwise that row alone. It doesn't run
	## for a row that can't be selected. A menu on a few selected rows costs a
	## lookup for each, and on more one pass over the view.
	##
	## `on_move` gets the rows that the user dragged, chosen at `Lift` as for a
	## menu, once `Drop` says where. The page sends nothing while the pointer moves, and
	## nothing for a drag that is given up. Rows that left the table meanwhile are
	## not among them. It doesn't run if none is left, or if the rows are there
	## already in the view that they came from. The writes are the app's. `Move` is
	## one of an ordered table; a sorted view has no use for `place`:
	##
	## ```
	## on_move: Runs(Engine.handle(|{ keys, place }| [steps.rows.update(|table| table.apply(keys.map(|key| Move(key, place))))]))
	## ```
	##
	## Two views of one selectable table take each other's rows: `Lift` goes to
	## the one and `Drop` to the other, whose `on_move` runs. [table_number] tells
	## the page which lists those are. If their queries show different rows, that
	## `on_move` must also write what the query reads, or the rows go back to the
	## first list.
	##
	## The table must be the one that the view shows. If it is another, the
	## page stops when it is built.
	row_gestures : Selectable(st, tb, k, v), RowGesturesProps(ctx, k) -> RowGestures(ctx, k, v)
		where [ctx.store : () -> Reach(ctx, st)]
	row_gestures = SharedEngine.row_gestures

	## A number for the table of a selection, the same for each list that shows
	## it and another for every other table of the same store. Only compare it
	## for equality (never do arithmetic on it or compare numbers from different
	## stores). A page that drags rows between lists compares it.
	table_number : Selectable(st, tb, k, v) -> U64
	table_number = SharedEngine.table_number

	## What a page asks of a view's order: the order it saw, as the view's
	## `order` attribute names it, and the windows of it to read. `tag` says
	## what each window is for, and comes back with its keys.
	AskedRanges(t) : SharedEngine.AskedRanges(t)

	## The keys at one asked window, in the view's order.
	RangeKeys(t, k) : SharedEngine.RangeKeys(t, k)

	## `view_ranges({ event, order, read, on_keys })` turns positions in a
	## view into its rows' keys. A list that draws a small window can offer to
	## copy or print a range far outside it: the page then knows where the range
	## starts and ends, and only the view knows whose rows those are. To let the
	## user select rows, use [row_gestures].
	##
	## ```
	## Engine.table_view(
	##     contacts,
	##     {
	##         query,
	##         plan,
	##         window,
	##         ranges: Ranged(
	##             Engine.view_ranges({
	##                 event: "copy-range",
	##                 order: "data-order",
	##                 read: |text| Range.read(text),
	##                 on_keys: Engine.handle(|found| match found {
	##                     Ok(ranges) => [copied.set(ranges.map(|{ keys, .. }| keys).join())]
	##                     Err(OrderChanged) => []
	##                 }),
	##             }),
	##         ),
	##     },
	##     template,
	## )
	## ```
	##
	## The view listens for `event` on its parent element. `read` takes the
	## event's text, as an [on] handler receives it, and answers which windows
	## of the order it asks for. `on_keys` then runs once, in the same turn,
	## with the keys at each window, in the order asked. They are the keys of
	## the rows the view would draw there, rows with equal sort values
	## included, for the table, query and plan the page last showed. A window
	## that reaches past the last row gives the keys there are.
	##
	## The view sets the attribute `order` of its parent to a number that
	## names its order. The page sends that number back with the positions.
	## The number changes in every turn that may change the order anywhere,
	## inside the window or not: a row that enters, leaves or moves, another
	## query, or a whole new table. It does not change when a row is edited in
	## its place or the window moves, and it is never used twice while the app
	## runs. If the number sent is not the current one, the positions mean
	## other rows now, and `on_keys` is given `OrderChanged` and no key. Only
	## compare the number for equality.
	##
	## Reading costs the keys returned, plus a pass over the chunks the view
	## keeps its order in (up to 1,024 keys each, or 512 in an ordered table),
	## as scrolling does. All the windows share the pass if they are in
	## ascending order. No row is evaluated or drawn, and the table is not
	## read.
	##
	## The view must sit directly inside an element, as for [RowCount]. The
	## attribute and the event belong to the view: anything else that sets the
	## attribute on that element, or handles the event there, stops the app
	## when it mounts. Two views in one element need two of each.
	view_ranges : { event : EventType, order : AttrName, read : (Str -> AskedRanges(t)), on_keys : HandlerOf(ctx, Try(List(RangeKeys(t, k)), [OrderChanged])) } -> ViewRanges(ctx, k)
	view_ranges = SharedEngine.view_ranges

	## What a `table_view` shows of its table. `query` is plain data
	## the site can compare (the filter and order the user chose) and
	## `plan` turns it into the [QueryPlan] that selects and orders rows;
	## `window` is the part of that order to draw. `count` and `ranges` can be
	## left out: they let the parent element know how many rows there are
	## ([RowCount]) and ask which rows are at positions ([view_ranges]).
	TableViewProps(ctx, q, k, v, s) : SharedEngine.TableViewProps(ctx, q, k, v, s)

	## `table_view(table, props, template)` renders one row for each
	## row of `table` in the window of a filtered, sorted view of it:
	##
	## ```
	## Engine.table_view(
	##     todos,
	##     { query: query.signal(), plan: Todo.plan, window: window.signal() },
	##     |key, todo| Todo.row(key, todo),
	## )
	## ```
	##
	## The site keeps the view (the ordered keys of every row that passes
	## the filter) up to date from the table's changes: a turn
	## that wrote some rows costs those rows, a search and a move in the
	## ordered keys each, whatever the size of the table. No list of rows
	## is built, kept or compared. A row that left the window is removed,
	## one that entered is created, one that moved is moved with its nodes
	## and any state nested in it, and one whose row was written
	## re-evaluates its own holes.
	##
	## `template` runs once per site and must return a single element. It
	## is given the row's key, fixed for the drawn row's lifetime, and a
	## [State] of the row in its context: `row.signal()` reads
	## the row of that key from the table, and `row.update(f)` and its
	## relatives write that row of that table (`Table.update`), so a row's
	## handlers cannot name another table by mistake and a component drawn
	## over a `State` draws a row unchanged. Other writes are decisions
	## over the table's cell
	## (`Engine.handle_by(key, |id, _| [todos.update(|table| table.remove(id))])`).
	## Values from the enclosing context enter with `lift_row`.
	##
	## The site finds a row by the table's key itself, through the key's
	## `is_eq` and `to_hash`. A row is drawn while it is in the window:
	## state nested in it is kept when the row moves and dropped when it
	## leaves the window. An event changes the rows drawn once, whatever
	## it wrote of the table, the query and the window: a row drawn before
	## the event and after it is the same row throughout, and the rows
	## that enter are created from the first to the last, as at mount.
	##
	## A change of `query` to an unequal value, or a whole rewrite of the
	## table, rebuilds the view in the size of the table; a change of
	## `window` costs the two windows. Reading a drawn row after a keyed
	## removal in the same turn falls back to the earlier row recorded in the
	## turn's changes; a whole rewrite leaves no earlier row and stays a
	## contract error.
	table_view : Cell(st, Table(k, v)), TableViewProps(ctx, q, k, v, s), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool, s.order_relative_to : s, s -> [Before, Same, After]]
	table_view = SharedEngine.table_view

	## Where a row goes in an [OrderedTable]: first, last, or just before or
	## just after the row of another key.
	Place(k) : SharedEngine.Place(k)

	## One write of an ordered table, as `OrderedTable.inverse` gives it and
	## `OrderedTable.apply` replays it: `Put` replaces a held key's row where
	## it is or adds an absent key at its place, `Move` moves a held key and
	## `Remove` removes one.
	OrderedWrite(k, v) : SharedEngine.OrderedWrite(k, v)

	## Keyed rows in the order the user placed them: a to-do list ordered by
	## hand, the cards of a column, the steps of a plan, an outline. A row is
	## found by its key, as in a [Table], and also has a place: a write says
	## which row moves and where it goes (`Before(key)`, `After(key)`,
	## `First`, `Last`), so moving one row writes one row, never the rank of
	## every row. Draw it with `ordered_view` or `ordered_view_where`.
	##
	## A write that cannot apply leaves the table as it was and records
	## nothing: `insert_at` of a key the table holds; `move`, `replace`,
	## `update` and `remove` of a key it does not; an anchor it does not hold;
	## a row anchored at itself; and a move to where the row already is. An
	## earlier write of the same event may have removed the row or the
	## anchor; a decision that must tell the user reads the table first.
	## `neighbours(key)` gives the keys around a row, for "move up" and "move
	## down". `inverse` undoes the last writing turn's rows and order alike.
	## Rows sorted by a field rather than placed by hand are a [Table] drawn
	## through a `table_view`.
	OrderedTable(k, v) : SharedEngine.OrderedTable(k, v)

	## The description of one cell holding an ordered table, starting at
	## `start`. A decision changes it with the table's own operations, in its
	## cell's `update`, and a write that leaves another table in the cell (a
	## `set` of a new one, a reset) is a whole rewrite:
	##
	## ```
	## Engine.handle_by(key, |id, _| [steps.update(|table| table.move(id, First))])
	## ```
	ordered_table : OrderedTable(k, v) -> Cells(whole, OrderedTable(k, v), Cell(whole, OrderedTable(k, v)))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	ordered_table = SharedEngine.ordered_table

	## Two cells of a store: a table whose rows the user can select, and the
	## selection. Describe them with `selectable_table`, and annotate a store's
	## cells with [SelectableTable] or [SelectableOrderedTable].
	Selectable(st, tb, k, v) : SharedEngine.Selectable(st, tb, k, v)

	## The cells of `selectable_table`.
	SelectableTable(st, k, v) : SharedEngine.SelectableTable(st, k, v)

	## The cells of `selectable_ordered_table`.
	SelectableOrderedTable(st, k, v) : SharedEngine.SelectableOrderedTable(st, k, v)

	## The value that a selection's cell holds. Nothing but the engine reads it.
	RowPicks(k) : SharedEngine.RowPicks(k)

	## What the engine keeps of a selectable table's description, for the
	## gestures of a list ([row_gestures]).
	RowRules(tb, k, v) : SharedEngine.RowRules(tb, k, v)

	## The selected rows of one table of the store. A selection is a set of
	## rows, not of positions: a sort or a search changes nothing in it, and a
	## row that a query hides stays selected. A row that leaves the table, or
	## that can't be selected any more, leaves the selection. What counts is
	## the end of an event's writes, so a decision that takes a row out and
	## puts it back has only edited it.
	RowSelection(st, k) : SharedEngine.RowSelection(st, k)

	## A table whose rows the user can select, starting with `rows`, and the
	## cell of its selection, which starts empty. `selectable` says which rows
	## can be selected; a heading among the rows can't.
	##
	## ```
	## store = Engine.store(
	##     Tag.App,
	##     {
	##         contacts: Engine.selectable_table({ rows: Table.empty({}), selectable: |_, row| !row.heading }),
	##         search: Engine.cell(""),
	##     }.Engine.Cells,
	## )
	## contacts = store.cells().contacts
	## Engine.does([contacts.rows.update(|t| t.insert(7, ada)), contacts.selection.select([7])])
	## ```
	##
	## A `set` of the table, `Table.replace_all` and a reset keep the selected
	## keys that the new rows have too. An `update` that returns another table
	## is a contract error: the engine could not see which rows it replaced.
	selectable_table : { rows : Table(k, v), selectable : (k, v -> Bool) } -> Cells(whole, (Table(k, v), RowPicks(k)), SelectableTable(whole, k, v))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selectable_table = SharedEngine.selectable_table

	## `selectable_table` for rows in the order the user placed them.
	selectable_ordered_table : { rows : OrderedTable(k, v), selectable : (k, v -> Bool) } -> Cells(whole, (OrderedTable(k, v), RowPicks(k)), SelectableOrderedTable(whole, k, v))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selectable_ordered_table = SharedEngine.selectable_ordered_table

	## What a `selected_in` body's context adds to the one around it.
	Tallied(q, k) : SharedEngine.Tallied(q, k)

	## What `selected_in` tells its body: how many selected rows the view
	## shows, and the key of the row if it is one.
	ShownSelected(ctx, k) : SharedEngine.ShownSelected(ctx, k)

	## `selected_in(contacts, { query, plan }, body)` tells `body` about the
	## selected rows that a view with this query and plan shows. Give it what
	## the table view gets; the view needn't be on the page. `count` is their
	## number, for a label such as "3 selected", or for whether a command has
	## rows to act on. `only` is the key of the row if exactly one is selected,
	## for a pane that shows its details.
	##
	## ```
	## Engine.selected_in(cells.contacts, { query, plan }, |{ count, .. }| Html.p([], [Html.text_s(count.map(|n| "${n.to_str()} selected"))]))
	## ```
	##
	## The body is mounted once, as in `derive`, and its readers wake only when
	## what they read changes. A click corrects the number from the rows it
	## changed. A new query, and a table that is rewritten, cost one pass over
	## the table while more than a few rows are selected.
	selected_in : SelectableTable(st, k, v), { query : Signal(ctx, q), plan : (q -> QueryPlan(k, v, s)) }, (ShownSelected(In(ctx, Tallied(q, k)), k) -> Elem(In(ctx, Tallied(q, k)))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), q.is_eq : q, q -> Bool, k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selected_in = SharedEngine.selected_in

	## `selected_in` for an ordered table, with the `keep` of its
	## `ordered_view_where`.
	selected_in_ordered : SelectableOrderedTable(st, k, v), { query : Signal(ctx, q), keep : (q -> (k, v -> Bool)) }, (ShownSelected(In(ctx, Tallied(q, k)), k) -> Elem(In(ctx, Tallied(q, k)))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), q.is_eq : q, q -> Bool, k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selected_in_ordered = SharedEngine.selected_in_ordered

	## A handler for a command on the selected rows that a view shows, such as
	## Delete: `decide` gets their keys in the view's order. A selected row that
	## the query hides is not among them. The keys are worked out when the
	## handler runs, in one pass over the table, and nothing is evaluated
	## before.
	##
	## ```
	## Engine.handle_shown(cells.contacts, { query, plan }, |keys, _| [cells.contacts.rows.update(|table| keys.fold(table, |held, key| held.remove(key)))])
	## ```
	handle_shown : SelectableTable(st, k, v), { query : Signal(ctx, q), plan : (q -> QueryPlan(k, v, s)) }, (Iter(k), p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
	handle_shown = SharedEngine.handle_shown

	## `handle_shown` for an ordered table, with the `keep` of its
	## `ordered_view_where`. The keys are in the table's order.
	handle_shown_ordered : SelectableOrderedTable(st, k, v), { query : Signal(ctx, q), keep : (q -> (k, v -> Bool)) }, (Iter(k), p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	handle_shown_ordered = SharedEngine.handle_shown_ordered

	## What an `ordered_view` shows of its table: `window` is the part of its
	## order to draw. `count` and `ranges` can be left out, as in
	## [TableViewProps].
	OrderedViewProps(ctx, k, v) : SharedEngine.OrderedViewProps(ctx, k, v)

	## `ordered_view(table, { window }, template)` renders one row for each
	## row of an ordered table cell in `window` of the table's order. The
	## template is the one a `table_view` takes, a row's key and a [State]
	## of its row, so one row component draws both.
	##
	## The view keeps no order of its own: mounting it, scrolling and a
	## whole rewrite cost the rows drawn, however long the table. A write of
	## a row re-evaluates that drawn row. A move or an insert in the window
	## is one move or one new row, and a move after the window draws
	## nothing. Rows read selections (`Selection.select`) as a table view's
	## rows do. A row removed from the table must not be read again by the
	## handler that removed it: that is a contract error.
	ordered_view : Cell(st, OrderedTable(k, v)), OrderedViewProps(ctx, k, v), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	ordered_view = SharedEngine.ordered_view

	## What an `ordered_view_where` shows of its table. `query` is plain data
	## the site can compare, and `keep` turns it into the test a row must pass;
	## `window` is the part of the rows kept to draw. `count` and `ranges` can
	## be left out, as in [TableViewProps], and are of the rows kept.
	OrderedViewWhereProps(ctx, q, k, v) : SharedEngine.OrderedViewWhereProps(ctx, q, k, v)

	## `ordered_view_where(table, { query, keep, window }, template)` draws
	## the rows of an ordered table that `keep(query)` lets through, in the
	## table's order: the active items of a list ordered by hand, or the
	## visible rows of an outline. `query` is plain data the view can
	## compare (a filter the user chose); `keep` turns it into the test.
	##
	## A write costs the rows it wrote: a row enters or leaves as `keep` now
	## answers, and a moved or inserted row finds its place against the
	## table's order. A change of `query` to an unequal value, a whole
	## rewrite and a turn that writes a large part of the table pass over the
	## table once.
	ordered_view_where : Cell(st, OrderedTable(k, v)), OrderedViewWhereProps(ctx, q, k, v), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
	ordered_view_where = SharedEngine.ordered_view_where

	## An app's store: the cells it holds, their starting values, and the
	## cells it gives to readers. Build it once with `store`, as a top-level value a
	## module that composes the app can import, and hand it to
	## `program_store`.
	Store(st, h) : SharedEngine.Store(st, h)

	## The store the cells `d` describe, named by `tag`: a value of
	## a type declared for this store, usually the one tag of the module
	## that builds it:
	##
	## ```
	## AppStore := [Conduit].{
	##     store = Engine.store(AppStore.Conduit, { session: Engine.cell(Anonymous), .. }.Engine.Cells)
	## }
	## ```
	##
	## The name is part of the type of every cell the store gives out,
	## so a cell of another store is a type error wherever this one is
	## reached, even when the two stores' cells have the same types.
	store : tag, Cells(Stored(tag, st), st, h) -> Store(Stored(tag, st), h)
	store = SharedEngine.store

	## The context inside a `state`, `derive` or resource body: it can read a
	## value of type `s` beside what `outer` can read. Signals and handlers
	## from `outer` enter with `lift`.
	In(outer, s) : SharedEngine.In(outer, s)

	## The context inside one row of an `each` template, nested in `outer`:
	## the row's text key and its item. Values and handlers from `outer`
	## enter with `lift_row`.
	Row(outer, item) : SharedEngine.Row(outer, item)

	## The context inside one drawn row of a `table_view`, nested in
	## `outer`: the table's key of the row, fixed for the drawn row's
	## lifetime. Values and handlers from `outer` enter with `lift_row`,
	## as in an `each` row.
	ViewRow(outer, k) : SharedEngine.ViewRow(outer, k)

	## How a row context `row`, nested in `outer`, gives its key of type `k`
	## to a reader: the answer of the `row_key` method a [Row] and a
	## [ViewRow] have, and nothing else does. A function that must run
	## directly in a row asks for it, as `Selection.select` and `lift_row` do:
	## `where [row.row_key : () -> Engine.KeyReach(row, outer, k)]`. It is
	## opaque: only the engine builds one.
	KeyReach(row, outer, k) : SharedEngine.KeyReach(row, outer, k)

	## A read-only signal of type `a`, readable in context `ctx`.
	##
	## A signal declares what it reads when it is built; dependencies are never
	## discovered by running a reader. Only readers of what a turn wrote are
	## re-evaluated. Make a signal with `const`, `State.signal`, `Cell.signal`,
	## a [RowRef] accessor or `derive`, then transform it with `map` and `map2`.
	## A varying signal is a recipe, not a cache: its mapping functions run each
	## time its reader is re-evaluated. A constant maps once at construction.
	## Mapping functions must be pure and should be cheap
	## (`derive` memoises an expensive or shared result).
	##
	## `map2` has the shape Roc's record builder calls, so several signals
	## combine into one signal of a record, which reads what all of them
	## read: `{ filter: cells.filter.signal(), sort: cells.sort.signal() }.Engine.Signal`.
	## It is how a decision takes a reading of several cells (`handle_by`,
	## `react_by`) and how a table view's query is made of two.
	Signal(ctx, a) : SharedEngine.Signal(ctx, a)

	## An event handler usable in context `ctx`: what an event writes, given
	## a payload of type `p`. An attach function chooses the payload kind, so
	## text and received files use the same reducers, decisions and composition. Make one with the [State] methods for local state, or
	## with `handle` for the store's cells, and attach it with `on`,
	## `on_click` or an `Html` control. A handler runs once per event, in the
	## turn that delivers it.
	HandlerOf(ctx, p) : SharedEngine.HandlerOf(ctx, p)

	## Text events use the generic handler family with a text payload.
	Handler(ctx) : SharedEngine.Handler(ctx)

	## File events use that same family with received handles and refusals.
	FilesHandler(ctx) : HandlerOf(ctx, Received)

	## A file the user gave the app, or a range of one (`File.slice`): a handle
	## with its `name`, `size` and `mime` type, never its bytes on the page. Send
	## it to a worker task in the task's input, and read its bytes in the job
	## with `read!` or `contents!`, which bring across exactly what the job asks
	## for. For a small file, `read_bytes({})` and `read_utf8({})` ask for its
	## bytes on the page instead. A file stays available while any value holds
	## it, and is released when nothing does.
	File : FileInternal.File

	## A permitted entry and the snapshot its next replacement expects.
	SaveTarget : FileInternal.SaveTarget

	## Picker and handoff file metadata checked by its constructor.
	FileType : CheckedFileType

	## Why the browser refused permission to open or write a file.
	DeniedReason : FileInternal.DeniedReason

	## A failed confirmation of whether a write committed or a committed
	## write whose snapshot could not be returned.
	UncertainReason : FileInternal.UncertainReason

	## The files one event delivered, and how many more it carried than the
	## instance could hold (they were not delivered).
	Received : FileInternal.Received

	## How much a read of a file into the page accepts: `max_bytes`, 8 MiB
	## unless the app says otherwise (`file.read_bytes({ max_bytes: n })`),
	## under the page's `maxFileBytes` ceiling.
	ReadProps : FileInternal.ReadProps

	## Browser cache policy for HTTP and downloaded files.
	Cache : WebServiceWire.Cache

	## Whether requests include cross-origin credentials.
	Credentials : WebServiceWire.Credentials

	## An awaited request with typed success and failure. Return asks from an
	## effect plan, and map their answers when the plan mixes different requests.
	## `sent` exposes the original request for pure request/answer tests.
	Ask(output, error) : SharedEngine.Ask(output, error)

	## An HTTP response at any status, for applications that classify statuses.
	Response : WebServiceWire.Response

	## Why an HTTP request produced no response.
	HttpFailure : WebServiceWire.HttpFailure

	## A fetched response, with its body retained as a file handle.
	Fetched : FileInternal.Fetched

	## Why a fetch produced no response file.
	FetchFailure : FileInternal.FetchFailure

	## Errors for an app that explicitly classifies a fetched response's status
	## and keeps only a 2xx file body. File.fetch itself returns every status.
	FetchError : FileInternal.FetchError

	## A non-zero duration in milliseconds (1 to 4,294,967,295 ms). Numeric
	## literals check this while compiling, so `Ms(0)` and `Engine.interval(0)`
	## are compile errors; computed durations enter through `from_u32`.
	Milliseconds : SharedEngine.Milliseconds

	## Issue a command, which has no result, alongside a plan's typed asks.
	command : Command -> Ask(output, error)
	command = SharedEngine.command

	## Ask for a 2xx response body, treating other statuses as HttpError.Status.
	http_body : HttpProps -> Ask(Str, HttpError)
	http_body = |props| WebEffects.http(props).map(
		|result| match result {
			Ok(response) => if (response.status >= 200 and response.status < 300) Ok(response.body) else Err(Status(response.status))
			Err(error) => Err(error)
		},
	)

	## Request current URL, connectivity, visibility, time, entropy, languages,
	## time zone and declared storage/media values after construction. Use this
	## to update deterministic initial UI from live facts. The normal in-flight
	## bound applies; admission beyond it answers Err(Refused). Facts are sampled
	## when the next browser-task read runs, after startup acknowledgement.
	environment : {} -> Ask(Boot, [Refused])
	environment = WebEnvironment.environment

	## Sample the wall clock once after the delay; Timer(0) is a legal sample.
	timer : U32 -> Ask(I64, [Refused])
	timer = WebEffects.timer

	## Sample the wall clock on each interval tick until its site is disposed.
	interval : Milliseconds -> Ask(I64, [Refused])
	interval = WebEffects.interval

	## Queue a follow-up in this turn, answered with an empty value.
	again : {} -> Ask({}, error)
	again = SharedEngine.again

	## Follow matching changes for a declared browser media query.
	media_changes : Str -> Ask(Bool, [Refused])
	media_changes = WebEnvironment.media_changes

	## Follow the current location after history traversal.
	popstate : {} -> Ask(Str, [Refused])
	popstate = WebEffects.popstate

	## Read one local-storage key, distinguishing absence from empty text.
	storage_get : Str -> Ask(Str, [Missing, Refused])
	storage_get = |key| WebEffects.storage_get(Local, key)

	## Read one session-storage key with the same absence semantics.
	session_get : Str -> Ask(Str, [Missing, Refused])
	session_get = |key| WebEffects.storage_get(Session, key)

	## Follow another document's changes to a local-storage key.
	storage_changes : Str -> Ask([Set(Str), Removed], [Refused])
	storage_changes = WebEffects.storage_changes

	## Follow browser failures of writes to local/session storage.
	storage_write_failures : {} -> Ask({ store : [Local, Session], key : Str, reason : [Quota, Unavailable] }, [Refused])
	storage_write_failures = WebEffects.storage_write_failures

	## Follow browser connectivity changes.
	online_changes : {} -> Ask(Bool, [Refused])
	online_changes = WebEffects.online_changes

	## Follow document visibility changes.
	visibility_changes : {} -> Ask(Bool, [Refused])
	visibility_changes = WebEffects.visibility_changes

	## Push a history entry in the current browser document.
	push : Str -> Command
	push = WebEffects.push

	## Replace the current browser history entry.
	replace : Str -> Command
	replace = WebEffects.replace

	## Set the browser document title.
	title : Str -> Command
	title = WebEffects.title

	## Write a text key in this origin's local storage or this tab's session.
	storage_set : [Local, Session], { key : Str, value : Str } -> Command
	storage_set = WebEffects.storage_set

	## Remove a text key from the chosen browser storage.
	storage_remove : [Local, Session], Str -> Command
	storage_remove = WebEffects.storage_remove

	## Ask for a URL backed by the file's retained browser handle.
	object_url : File -> Ask(Str, FileError)
	object_url = FileInternal.File.object_url

	## Ask for the digest of the file or range, without copying it into the page.
	sha256 : File -> Ask(List(U8), FileError)
	sha256 = FileInternal.File.sha256

	## Read a bounded file or range into the page as bytes.
	read_bytes : File, ReadProps -> Ask(List(U8), FileError)
	read_bytes = FileInternal.File.read_bytes

	## Read a bounded file or range into the page as UTF-8 text.
	read_utf8 : File, ReadProps -> Ask(Str, FileError)
	read_utf8 = FileInternal.File.read_utf8

	## Send a file or range as the body of an HTTP request.
	upload : File, UploadProps -> Ask(Response, HttpFailure)
	upload = FileInternal.File.upload

	## Fetch an HTTP response whose body stays outside the page as a file.
	fetch : FetchProps -> Ask(Fetched, FetchFailure)
	fetch = FileInternal.File.fetch

	## Browser fetch options; only the URL is required.
	FetchProps : FileInternal.FetchProps

	## HTTP options; only the URL is required.
	HttpProps : WebEffects.HttpProps

	## Construct a request with explicit browser cache and credential policies.
	http : HttpProps -> Ask(Response, HttpFailure)
	http = WebEffects.http

	## How `File.upload` sends a file: `url` (required), `method` (`"POST"`
	## by default), `headers` (none by default) and `timeout` (`Unlimited`
	## by default, or `Ms(ms)`).
	## Credentials default to SameOrigin; Include permits credentials across origins.
	UploadProps : FileInternal.UploadProps

	## A piece of state as context `ctx` sees it, holding an `s`.
	## `state` makes a local one, `Cell.state` gives a cell as one, and a
	## table view gives each drawn row its row as one.
	##
	## Read it with `signal`; write it only through handlers (`update`, `set_value`,
	## ...) and reactions (`on_result`). A write marks the state changed and its
	## readers refresh; equality pruning happens where the value is read (text,
	## attributes, rows, `derive`), not at the state, so a reducer that returns an
	## equal value still costs a refresh pass but emits no DOM commands. Reducers
	## receive the value uniquely owned, so list and record updates happen in place.
	State(ctx, s) : SharedEngine.State(ctx, s)

	## What each drawn row of an `each` or a `table_view` sees as a
	## function of its key, read in the row with `select`. A selection
	## knows which keys a change concerns, so a change re-evaluates only the
	## drawn rows of those keys instead of every row. Make one with `keyed`
	## (one selected key), `keyed_maybe` (one key or none) or `keyed_table`
	## (a table cell: a set of keys, or state that belongs to a key).
	Selection(outer, k, v) : SharedEngine.Selection(outer, k, v)

	## `keyed(selected, yes, no)`: rows whose key equals `selected` see `yes`, all
	## others `no`. Read through `select`, a change of `selected`
	## re-evaluates exactly the previously and the newly selected rows instead of
	## every row.
	keyed : Signal(ctx, k), v, v -> Selection(ctx, k, v)
		where [k.is_eq : k, k -> Bool]
	keyed = SharedEngine.keyed

	## `keyed_maybe(selected, yes, no)`: as `keyed`, for a selection that may
	## name no row (`Unselected`), such as a focused row of a table whose keys
	## are numbers with no spare value. A change re-evaluates at most the row
	## it leaves and the row it selects.
	keyed_maybe : Signal(ctx, [Selected(k), Unselected]), v, v -> Selection(ctx, k, v)
		where [k.is_eq : k, k -> Bool]
	keyed_maybe = SharedEngine.keyed_maybe

	## `keyed_table(cell, see)`: each row sees `see` of what the table in
	## `cell` holds at the row's key, or `Err(Missing)`. A table of `{}`
	## rows is a set of keys:
	##
	## ```
	## picked = Engine.keyed_table(cells.picked, |held| if (held.is_ok()) "picked" else "")
	## ```
	##
	## A table of richer rows holds view state that belongs to a key: a
	## draft, whether a row is expanded, a request's progress. A turn that
	## writes some keys of the table re-evaluates the drawn rows of those
	## keys alone, however many rows are drawn and however many keys the
	## table holds; a rewrite of the table, or a turn that writes as many
	## keys as there are drawn rows, re-evaluates the drawn rows, whose
	## holes then prune. A plain reader of the table cell, by contrast, is
	## evaluated on every write of it.
	keyed_table : Cell(st, Table(k, a)), (Try(a, [Missing]) -> v) -> Selection(ctx, k, v)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	keyed_table = SharedEngine.keyed_table

	## The current row of an `each` template. The template runs once per `each`
	## site, not once per row, so it reads the row through these accessors rather
	## than receiving a row value.
	RowRef(outer, item) : SharedEngine.RowRef(outer, item)

	## An attribute, event listener or focus reference on an element, in context
	## `ctx`. Make one with `attr`, `attr_s`, `attr_presence`, `class`,
	## `class_s`, `test_id`,
	## `test_id_s`, `on`, `on_click`, `ref` or `ref_s`.
	Attr(ctx) : SharedEngine.Attr(ctx)

	## A piece of UI in context `ctx`: an element, a text node or a dynamic site
	## (`state`, `derive`, `resource`, `when`, `switch`, `remount_on`, `each`,
	## `table_view` or an effect site).
	## An `Elem` is a description; the engine mounts it once and afterwards updates
	## only what reads a state or cell the turn wrote.
	Elem(ctx) : SharedEngine.Elem(ctx)

	## `state(init, body)` holds local state, starting at `init`, for the elements
	## `body` builds. There is one instance per mount of the site (so one per row
	## inside an `each` row) and it lives as long as the enclosing scope: it is
	## dropped when its branch or row is disposed, and starts again at
	## `init` if remounted. Values from the enclosing context enter `body` with
	## `lift`. Contexts nest without limit: past 64 nested states or derived
	## signals on one path a
	## write can cost a few extra evaluations, which equality pruning discards.
	state : s, (State(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
	state = SharedEngine.state

	## A list of items whose text keys are unique by construction, for `each`
	## and `Html.select`. Build one from outside data with `Rows.from_list`
	## (which answers `DuplicateKey(key)` rather than poisoning), keep the first
	## item of each key with `Rows.distinct`, or key by 0-based position with
	## `Rows.by_position`. Draw a part of a page with `Rows.slice`, which keeps
	## the keys and costs the same for a page of any size, add rows from
	## elsewhere with `Rows.union`, and read the keys with `Rows.keys`.
	Rows(item) : SharedEngine.Rows(item)

	## `each(rows, template)` renders one row per keyed item of `rows`.
	## Rows are matched by key across updates: a surviving row is kept
	## (and moved if needed) rather than rebuilt, a row whose item is unchanged does
	## no work, and a changed item re-evaluates only that row's holes that read it.
	##
	## `template` runs once per site against a [RowRef] and must return a single
	## element. Keys are unique by construction (`Rows`). A row may name an element
	## with `ref_s`, usually from its key; reference names must be unique among
	## live elements, and the empty name names nothing.
	each : Signal(ctx, Rows(item)), (RowRef(ctx, item) -> Elem(Row(ctx, item))) -> Elem(ctx)
		where [item.is_eq : item, item -> Bool]
	each = SharedEngine.each

	## `when(cond, yes, no)` builds only the branch `cond` selects, and rebuilds it
	## when `cond` changes, disposing the old branch with everything it owns.
	## Because the unselected branch is never built, recursive UI can be expressed
	## directly.
	when : Signal(ctx, Bool), (() -> Elem(ctx)), (() -> Elem(ctx)) -> Elem(ctx)
	when = SharedEngine.when

	## `switch(sel, cases, body)` builds `body(k)` for the current value `k` of
	## `sel`, and rebuilds it when `sel` changes to a different case. `cases` lists
	## every value `sel` can take, so the site listens to everything any branch
	## could read; a value outside `cases` is a contract error.
	switch : Signal(ctx, k), List(k), (k -> Elem(ctx)) -> Elem(ctx)
		where [k.is_eq : k, k -> Bool]
	switch = SharedEngine.switch

	## `remount_on(key, body)` builds `body()` and, whenever `key`
	## changes to a value unequal to the one the body was built for,
	## disposes it and builds it again from scratch, as `switch` does when
	## its case changes: its nodes are removed, state inside starts again,
	## timers and subscriptions inside are cancelled, and requests in flight
	## inside are kept and delivered here, where their writes to the
	## disposed state are skipped. Use it for state that belongs to one key,
	## such as a draft for the open message:
	##
	## ```
	## Engine.remount_on(open.signal(), || detail(open.signal()))
	## ```
	##
	## The body takes no argument: it reads the key, if it needs it, like
	## any other value. An equal key costs one evaluation of the key; an
	## unequal one, disposing and mounting the body. The site keeps the key
	## to compare, so a key should be small, such as an id.
	remount_on : Signal(ctx, k), (() -> Elem(ctx)) -> Elem(ctx)
		where [k.is_eq : k, k -> Bool]
	remount_on = SharedEngine.remount_on

	## `derive(input, body)` evaluates `input` once per change of what it
	## reads and gives `body` the result as a new signal. Readers inside `body` that
	## read only the derived value do no work while it is equal to the previous
	## result, so use `derive` for a value that is expensive or read in many
	## places. Values from the enclosing context enter `body` with `lift`.
	derive : Signal(ctx, a), (Signal(In(ctx, a), a) -> Elem(In(ctx, a))) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	derive = SharedEngine.derive

	## A request from an effect site.
	##
	## Commands are emitted and forgotten: `Push` and `Replace` (history), `Title`,
	## `StorageSet` and `StorageRemove` (local storage), and `Focus`, `Blur` and
	## `SelectText` on a reference named with `ref` (resolved at the end of the
	## turn; a reference that is not mounted then is counted stale). With
	## `PortCommand` and `Save` they are the tags of [Command].
	##
	## In an [Ask], awaited requests deliver typed results to the site's
	## [Reaction]. The underlying request kinds `Http`,
	## `StorageGet` and `Timer` deliver one; `Interval`, `Popstate`,
	## `OnlineChanges` and `VisibilityChanges` are subscriptions that deliver any
	## number until their site is disposed. `Self` asks for a follow-up turn whose
	## result is `Now`, so a site can write state in response to its value changing.
	## `Http`'s `timeout_ms` of 0 means no timeout; it is capped at 10 minutes.
	##
	## `Work` runs a job of the worker task registered under `task` (see
	## `Program.with_workers`) on `input`, off the page's thread, where it may
	## read the `files` its input holds through effects and answer with files
	## of its own; it delivers one `Work` answer or `WorkLost(fault)`.
	## `timeout_ms` 0 means no timeout; it is capped at 10 minutes and
	## delivers `Timeout` when it expires. `on_dispose` says whether disposing
	## its site stops the job (`Stop`, like a timer) or keeps it, delivering
	## its answer to the nearest surviving ancestor (`Keep`); `on_cancel`
	## whether a cancelled running job ends its worker (`Stop`) or completes
	## with its answer dropped (`Finish`). A preparation's task is `Prepared`,
	## its input led by the preparation's. Issuing work for a task that is not
	## registered is a contract error. Apps use the typed API, `Worker`,
	## which builds it.
	##
	## `ReadBytes` and `ReadUtf8` read a file into the page (`File.read_bytes`,
	## `File.read_utf8`) and deliver one `FileBytes`, `FileText` or
	## `FileFailed`. `Sha256` digests a file and `ObjectUrl` makes a URL that
	## shows it (`File.sha256`, `File.object_url`), delivering `Digest`,
	## `FileUrl` or `FileFailed`. Like a timer these belong to their site.
	## `Upload` is an HTTP request whose body is a file (`File.upload`): it is
	## answered and kept as `Http` is.
	##
	Request : SharedEngine.Request

	## The opaque operands of a platform service. Use its typed ask to build
	## the request and retain the reader for its answer.
	ServiceRequest : SharedEngine.ServiceRequest

	## A service command constructed by a typed platform operation, such as
	## a port's send. Include it in an effect plan or a scope's cleanup.
	ServiceCommand : SharedEngine.ServiceCommand

	## An answer to a platform service. Its typed operation reads it.
	ServiceResult : SharedEngine.ServiceResult

	## A request that is emitted and forgotten: the commands of [Request],
	## and nothing that awaits a result. It is what the plan of an
	## `on_cleanup` returns, where a request that awaits a result would
	## outlive the scope that asked for it: this type has no such tag, so a
	## cleanup that asks for one does not compile.
	##
	## Each tag carries what the tag of the same name in [Request] carries,
	## and a value written as a tag (`Title("Inbox")`), or built by
	## `File.download` or a port command's `send`, fits a list of either type.
	Command : SharedEngine.Command

	## The result of an awaited request: an HTTP response (`Http`, with any status),
	## a network failure (`Network`) or `Timeout`, a storage `Value` or `Missing`, a
	## timer or interval tick (`Fired` with its sampled wall time), the URL after `Popstate` (`Location`), a
	## connectivity or visibility change (`Online`, `Visible`), a `Self` follow-up
	## (`Now`), `Refused` when the in-flight bound turned the request away, or a
	## worker job's answer with the files it holds, handles the page now owns
	## (`Work`; `Worker` decodes it) or the reason it produced none
	## (`WorkLost`), or `WorkRefused(TooDeep)` when its input was nested past
	## the payload bound and nothing was sent (`WorkRefused(NanKeys)` when a
	## dictionary in it held two NaN keys), a file's bytes or text read into the page (`FileBytes`,
	## `FileText`), a file's SHA-256 digest (`Digest`) or a URL that shows it
	## (`FileUrl`), or why an operation on a file produced nothing
	## (`FileFailed`), or a response whose body is a file
	## (`Fetched`).
	Result : SharedEngine.Result

	## A port message as it crosses: JSON text, the byte blocks its
	## `{"$bytes":N}` markers name and the files its `{"$file":N}` markers
	## name. `Port` writes and reads it for an app's own types.
	PortMessage : PortJson.Message

	## Why a port request has no answer: the page's JavaScript threw or
	## rejected, or answered with something that is not JSON data (`Threw`,
	## with the message), its answer was larger than the runtime takes
	## (`TooLarge`), or it ended a subscription (`Closed`). `Threw` and `Closed` end a subscription;
	## `TooLarge` reports one message and the subscription goes on.
	PortFailure : [Threw(Str), TooLarge, Closed]

	## How a subscription's undelivered messages wait: `Latest` keeps only
	## the newest; `Every(n)` keeps up to `n` (1 to 1024) in order and refuses
	## the JavaScript's `emit` beyond them.
	PortDelivery : PortRegistry.Delivery

	## A port the program registers with `Program.with_ports`: its name and
	## shape. Each typed port makes its own (`registration`).
	PortRegistration : PortRegistry.Registration

	## Why an operation on a file produced nothing. One closed type for every
	## operation on a file, each of which says which arms it can produce:
	##
	## - `Unreadable`: the user's file changed or went away since it was given;
	## - `TooLarge`: it is more than the operation accepts: a page read past
	##   its `max_bytes` or the page's `maxFileBytes` mount option, a digest of
	##   a range past `maxFileBytes`, a URL for a 17th range of one file, or,
	##   in a task's job, an `append!` that would take what the job has
	##   appended past the `maxOutputBytes` mount option;
	## - `InvalidUtf8`: text was asked for and the bytes are not UTF-8;
	## - `Unavailable`: the browser cannot perform the operation (a digest
	##   without WebCrypto, which a page served over plain HTTP from another
	##   host than localhost does not have);
	## - `Refused`: the in-flight bound turned the request away, as the typed
	##   asks report
	##   it (a raw result is `Refused` itself);
	## - `OutsideFile`: in a task's job, a `read!` of a range that does not
	##   lie within the file (`File.slice` answers it too).
	##
	## A task's job reads files with effects that answer it too, and a task
	## that passes it on answers `Worker.Error`'s `Failed`.
	FileError : FileInternal.FileError

	## Why a `Work` request produced no answer: the worker's instance faulted
	## running the job (`Contract`, `ResourceLimit`, `OutOfMemory`, `AppCrash`,
	## `ExpectFailed` and `Internal`, the fault classes of an instance;
	## `ResourceLimit` also when the answer exceeded `maxOutputBytes` or the
	## page has no room for the files of an answer), the
	## browser has no workers or a job running on the page's thread reached a
	## worker-only effect (`Unavailable`), or the worker itself failed
	## (`Executor`). The diagnostic goes to the page's console, never into the
	## result.
	WorkFault : WorkerRuntime.WorkFault

	## Why an HTTP request did not produce a successful response, as `http_body`
	## reports it: the browser could not reach the server (`Network`, with the
	## browser's message), the request's `timeout_ms` expired (`Timeout`), the
	## server answered outside 2xx (`Status`), the response body exceeded the
	## request's `max_bytes` or the mount's `maxFileBytes` (`TooLarge`), or the
	## in-flight bound refused the request (`Refused`).
	HttpError : [Network(Str), Timeout, Status(U16), TooLarge, Refused]

	## A file a task's job is writing: make one with `Files.build!`, append
	## to it with `append!` and `append_file!`, and `finish!` it into a
	## [File]. It lives only in the job that opened it.
	Builder : FileInternal.Builder

	## What an effect site does with a result: what it writes, given the value
	## the request was issued for and its typed result. Make one with `State.on_result`
	## for local state or with `react` for the store's cells, or use `ignore`.
	## `first.also(second)` runs both on one result, in order, as one atomic
	## transition, the second seeing the first's writes, like `Handler.also`.
	## `with_progress(props, handler)` attaches a separate sampled transfer
	## reaction to this site’s HTTP, upload and fetch requests. The handler
	## receives the original issued-for item; a report keeps its request live.
	## Composing attached reactions with `also` runs their progress writes in
	## operand order, atomically, at the smaller requested interval. Calling
	## `with_progress` again replaces the resulting attachment.
	Reaction(ctx, a, result) : SharedEngine.Reaction(ctx, a, result)

	## A sampled count from one transfer, with a truthful known or unknown total.
	Transfer : SharedEngine.Transfer

	## A progress handler receives the original issued-for item and sampled counts.
	ProgressReaction(ctx, a) : SharedEngine.ProgressReaction(ctx, a)

	## The requested sampling interval, with a 16 ms minimum.
	ProgressProps : SharedEngine.ProgressProps

	## Turn a sampled count into a pure decision over store cells.
	react_progress : (a, Transfer -> List(Write(st))) -> ProgressReaction(ctx, a)
		where [ctx.store : () -> Reach(ctx, st)]
	react_progress = SharedEngine.react_progress

	## A reaction that discards every result, for sites that only issue commands.
	ignore : {} -> Reaction(ctx, a, result)
	ignore = SharedEngine.ignore

	## `on_cleanup(name, v, plan)` runs `plan` on `v`, read in the scope's last
	## environment, when the scope this site is mounted in is disposed, and issues
	## the commands in the disposing turn. A plan returns [Command]s (history,
	## title, storage writes, focus, port commands, saves): a request that awaits
	## a result would outlive its owner, and the type has none, so the compiler
	## rejects it. Each run is counted by `name`. The site renders nothing and
	## reads nothing while it is live.
	on_cleanup : Str, Signal(ctx, a), (a -> List(Command)) -> Elem(ctx)
	on_cleanup = SharedEngine.on_cleanup

	## A cleanup site that issues nothing and only counts its runs under `name`.
	cleanup : Str -> Elem(ctx)
	cleanup = SharedEngine.cleanup

	## `watch(v, plan, reaction)` issues `plan(v)` when the site mounts and again
	## whenever `v` changes to an unequal value; results go to `reaction`. Awaited
	## requests belong to the site: when it is disposed, its subscriptions,
	## timers, operations on files and worker jobs are cancelled, and admitted
	## `Http`, `Upload`, `Fetch` and `StorageGet` requests, port calls and the
	## jobs of tasks that say `on_dispose: Keep` are delivered to the nearest
	## surviving ancestor instead. At most 32 requests are
	## in flight by default (see `program_boot`); beyond that a request is answered
	## with `Refused`.
	watch : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	watch = SharedEngine.watch

	## Keep every request while accepting only the latest issuing step's results.
	## Older results and progress still count as delivered to the site, but run
	## neither their retained reader nor their reaction. After disposal, a kept
	## request must also still match this signal in its surviving ancestor.
	## A changed value with an empty plan invalidates the older step too.
	## Subscriptions are a contract error here; use watch_latest to stop them.
	keep_current : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	keep_current = SharedEngine.keep_current

	## Like `watch`, but issues only when `v` changes after mount, never for its
	## initial value.
	watch_changes : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	watch_changes = SharedEngine.watch_changes

	## `watch_latest(v, plan, reaction)` issues like `watch` (at mount, and whenever `v`
	## changes to an unequal value) but keeps only the requests of the current
	## value: the latest value wins. Before it issues for a new value, every
	## awaited request it still owns from earlier ones is cancelled, whatever its
	## kind (an `Http` request is aborted, a subscription stops, a timer is
	## cleared), and follow-ups or refusals still queued for it are dropped, all
	## counted (`cancelled`, `stale`). A late answer for a superseded value never
	## reaches `reaction`, so a search box or a selected item needs no request
	## serial in its state. A `plan` that returns `[]` makes a change a pure
	## cancel.
	##
	## Supersession is this site's explicit policy; `watch` and `watch_changes` never
	## cancel what they issued. Disposal follows `watch`: subscriptions and timers
	## stop, and admitted `Http` and `StorageGet` requests of the current value
	## are delivered to the nearest surviving ancestor. A change costs one read of
	## `v` plus work linear in the requests the site owns.
	watch_latest : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	watch_latest = SharedEngine.watch_latest

	## `resource(input, cfg, body)` gives `body` a signal whose value follows
	## results of the requests issued for `input`. `Worker.resource` and
	## `Port.resource` follow one answer; use this form for another value,
	## such as a count of answers or a list built from several.
	##
	## At mount the value starts at `cfg.pending(cfg.init, a)` for the input's
	## value `a`, and `cfg.plan(a)` is issued. When `input` changes to an unequal
	## value, the site supersedes requests as `watch_latest` does, sets its value
	## to `cfg.pending(s, a)` and issues `cfg.plan(a)`, in one pass before `body`
	## reads the signal. The turn that changed the input therefore shows the
	## start of the new request, such as a loading state keeping the old answer.
	## Each result for a request the site owns sets the value to
	## `cfg.resolve(s, a, res)`, with the value `a` it was issued for.
	##
	## Readers of only this signal do no work when `pending` or `resolve`
	## returns a value equal to the previous one. To compare, the site holds
	## that previous value while they run, so they receive it shared: keep it
	## small, or build a fresh value rather than update a large one in place.
	## The value lives as long as the site's scope. Disposal drops it, stops
	## the site's scoped requests, and reparents admitted requests to the
	## nearest surviving ancestor, where writes to the retired state are
	## skipped and counted. Signals from outside enter `body` with `lift`.
	resource : Signal(ctx, a), { init : s, pending : (s, a -> s), plan : (a -> List(Ask(output, error))), resolve : (s, a, Try(output, error) -> s) }, (Signal(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool, s.is_eq : s, s -> Bool]
	resource = SharedEngine.resource

	## What a resource that follows one answer holds (`Worker.resource`,
	## `Port.resource`): whether a request for the current input is in flight,
	## and the latest answer.
	##
	## - `request` is `Pending` from the turn the input changes until its
	##   answer arrives, and `Idle` otherwise.
	## - `answer` is `Unanswered` before the first answer, `Answered(output)`
	##   once there is one, or `Failed(error)` when a request produced none.
	##   A new input keeps the previous answer, so a view can go on showing it
	##   while the next one is wanted.
	##
	## `remote.answered()` reads the latest answer as a `Try`: `?? default`
	## shows a fallback, `.map_ok(f)` picks from it, and a handler matches
	## `Ok(output)`. It keeps the answer while a newer request is pending,
	## and is `Err(NoAnswer)` before the first answer and after a failure.
	Remote(output, error) : SharedEngine.Remote(output, error)

	## One job of a gathered question: `Working`, `Answered(output)` or
	## `Failed(error)`.
	JobState(output, error) : SharedEngine.JobState(output, error)

	## What a `gather` resource holds: `jobs`, the current question's jobs in
	## input order, each shown as it settles, and `all`, the whole list as a
	## [Remote]: `Pending` while any job works, `Answered(outputs)` in input
	## order once every job has answered, `Failed(error)` (the first in
	## input order) once none works and one failed, and the previous
	## question's answer meanwhile. `working` counts the jobs that have yet
	## to answer.
	Gathered(output, error) : SharedEngine.Gathered(output, error)

	## `gather(ask, inputs, body)` asks `ask(input)` for each input, all at
	## once, and gives `body` a signal gathering the answers (see
	## [Gathered]): a worker task's jobs over shards of one question, an HTTP
	## request per URL, or a port call per item (`Worker.gather` adapts tasks
	## directly). An empty list is answered at once with `[]`.
	##
	## A new, unequal list stops every request of the old one and asks
	## again, as `resource` does; an equal list asks nothing. Each request
	## takes a slot of the in-flight bound, and one refused there is its
	## job's `Failed`, so split a question into no more parts than the bound
	## allows (32 by default). Disposal follows `resource`.
	gather : (input -> Ask(output, error)), Signal(ctx, List(input)), (Signal(In(ctx, Gathered(output, error)), Gathered(output, error)) -> Elem(In(ctx, Gathered(output, error)))) -> Elem(ctx)
		where [input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	gather = SharedEngine.gather

	## An outbox as context `ctx` sees it: what a handler posts for its
	## sender to send. `outbox` makes a local one, and `OutboxCell.outbox` gives one of
	## the store.
	##
	## It names its sender and holds no posts, so a copy of it in a state below the
	## sender loses none. A turn may post several times, and to several outboxes,
	## and all its posts are sent when it ends.
	Outbox(ctx, a) : SharedEngine.Outbox(ctx, a)

	## What the layer of an `outbox` holds, as `In(ctx, Engine.Posts(item))` names it.
	## Nothing in an app reads it.
	Posts(a) : SharedEngine.Posts(a)

	## What sends the posts of an outbox: `on_post` or `on_post_by`.
	Sender(ctx, a) : SharedEngine.Sender(ctx, a)

	## The sender of one outbox of the store, for `Store.sending`.
	StoreSender(st) : SharedEngine.StoreSender(st)

	## `outbox(sender, body)` gives `body` an outbox of its own, as `state` gives it
	## a state, and `sender` sends what is posted to it. Each mount has its own, so a
	## component or a row can keep its requests to itself. `sender` reads and writes
	## what is around the outbox. In `body` those values enter with `lift`.
	##
	## A post is sent even when the part of the page with the outbox has gone. A
	## request that part made may be answered later, and its reaction may post
	## once more: the sender then reads the last value of each state that has gone,
	## and the current value of all others. Only what a late post asks for that is
	## stopped with its part, such as a timer, isn't asked for any more.
	##
	## ```
	## Engine.outbox(
	## 	Engine.on_post_by(draft.signal(), |text, _| [save(text)], draft.on_result(saved)),
	## 	|saving| Html.button("Save", [], saving.post({})),
	## )
	## ```
	outbox : Sender(ctx, a), (Outbox(In(ctx, Posts(a)), a) -> Elem(In(ctx, Posts(a)))) -> Elem(ctx)
	outbox = SharedEngine.outbox

	## An outbox of the store: post with `cells.saving.post(item)`, a [Write] in the
	## list that a decision returns, next to the writes that change the cells.
	OutboxCell(st, a) : SharedEngine.OutboxCell(st, a)

	## The description of an outbox of the store, a field of the record that its
	## cells are described with:
	##
	## ```
	## { draft: Engine.cell(""), saving: Engine.outbox_cell({}) }.Engine.Cells
	## ```
	##
	## Its sender goes in the list of `Store.sending`. A group's reset doesn't take a
	## post back.
	outbox_cell : {} -> Cells(whole, Posts(a), OutboxCell(whole, a))
	outbox_cell = SharedEngine.outbox_cell

	## `on_post(plan, reaction)` sends the posts of the outbox that it is given to
	## (`outbox`, `Store.sending`): at the end of a turn that posted, it issues
	## `plan(item)` for each post, in the order in which they were made, and each
	## result reaches `reaction` with the item it was posted with. Nothing is ever
	## cancelled for a later post. When a local outbox goes away, a post of that turn
	## is still sent, and a request follows the rule of `watch` (an HTTP request or a
	## port call is delivered to the nearest surviving ancestor).
	##
	## When as many requests are in flight as the app may have, the request waits
	## and is sent as soon as another is answered, in the order of the posts. It
	## never fails with `Refused` for that. A subscription doesn't wait.
	##
	## All posts of a turn are sent in the order in which they were made, whichever
	## outbox they went to. The place of an outbox on the page, or of its sender in
	## the list of the store, says nothing. A post made by `reaction` is sent at the end
	## of that turn.
	##
	## Use it for a request the user's action asks for: a save, an add, a
	## write to a store.
	on_post : (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Sender(ctx, a)
	on_post = SharedEngine.on_post

	## `on_post` whose plan is also given a reading, taken only when a post is sent.
	## The site and its requests keep the small item, not the reading; the reaction
	## receives that same posted item.
	on_post_by : Signal(ctx, reading), (reading, item -> List(Ask(output, error))), Reaction(ctx, item, Try(output, error)) -> Sender(ctx, item)
	on_post_by = SharedEngine.on_post_by

	## Environment facts from a boot-based first render or an environment
	## request: the URL, independently
	## declared local and session storage keys' values (missing keys are absent),
	## whether each storage service is available, and whether the browser is
	## online and the page visible. An unavailable service has an empty list;
	## writes to it do not persist and report through StorageWriteFailures.
	## Read declared session keys with boot_session, and local keys with boot_storage.
	## All fields have defaults: a URL of `/`, empty available local and session
	## storage, online and visible, with no media queries, time and seed zero,
	## en-US and full-range UTC. The wall time, entropy seed, languages and zone
	## stay fixed within this returned value; request fresh facts or use a timer
	## for another clock sample. boot_media reads a declared query or
	## reports Undeclared. `primary_modifier` is the system's shortcut
	## modifier, the one `Chord.primary` requires: `Meta` (Command) on macOS
	## and iOS, `Ctrl` elsewhere and by default. Use it to show a shortcut
	## hint; the keymap needs no second chord for it.
	Boot : WebBoot.Boot

	## The user's UTC offsets over an inclusive millisecond span, as boot
	## measured them (`boot.zone`). Opaque: only checked boot/environment data,
	## and `utc` make one. `zone.name()` is the browser's IANA name for it
	## (`""` when unknown), and `zone.offset_at(at_ms)` the minutes east of
	## UTC at a time, or `Err(OutsideZone)` beyond the span, where the
	## platform does not guess an offset and the app decides what to show.
	Zone : WebBoot.Zone

	## An offset of zero covering the entire I64 wall-clock range.
	utc : Zone
	utc = WebBoot.utc

	## A session draft read before mount, or Missing when no value was stored.
	boot_session : Boot, Str -> Try(Str, [Missing])
	boot_session = WebBoot.boot_session

	## Keep the browser's leave warning while any live guard reads True.
	## This site renders nothing, takes no in-flight slot and settles once per turn.
	guard_leave : Signal(ctx, Bool) -> Elem(ctx)
	guard_leave = SharedEngine.guard_leave

	## Text from the native paste event, or a refusal at the deployment's bound.
	Paste : SharedEngine.Paste

	## Deliver a checkbox’s or radio’s Boolean checked state on change.
	on_checked : HandlerOf(ctx, Bool) -> Attr(ctx)
	on_checked = SharedEngine.on_checked

	## Attach text paste through the typed payload codec, preventing its default.
	on_paste_text : HandlerOf(ctx, Paste) -> Attr(ctx)
	on_paste_text = SharedEngine.on_paste_text

	## The boot value of a declared storage key, or `Missing` if it has none.
	boot_storage : Boot, Str -> Try(Str, [Missing])
	boot_storage = WebBoot.boot_storage

	## A declared media query's first-paint value, or Undeclared for a query
	## absent from ProgramProps.media. Test that error in the app's pure logic.
	boot_media : Boot, Str -> Try(Bool, [Undeclared])
	boot_media = WebBoot.boot_media

	## A signal that never changes. It reads no state or cell, so it triggers no refresh.
	const : a -> Signal(ctx, a)
	const = SharedEngine.const

	## Build an element from a checked tag, attributes and children. `Html`
	## offers typed helpers for common elements and controls.
	element : Tag, List(Attr(ctx)), List(Elem(ctx)) -> Elem(ctx)
	element = SharedEngine.element

	## Follow scroll offsets through the report queue, keeping the newest
	## value before the next frame rather than dispatching every native event.
	on_scroll : HandlerOf(ctx, Layout.Scroll) -> Attr(ctx)
	on_scroll = SharedEngine.on_scroll

	## Observe the content box until the declaring element's scope is disposed.
	on_size : HandlerOf(ctx, Layout.Size) -> Attr(ctx)
	on_size = SharedEngine.on_size

	## Visibility's optional one-screen-ahead observation.
	SeenProps : SharedEngine.SeenProps

	## Report intersection changes through the ordinary typed handler family.
	on_seen : SeenProps, HandlerOf(ctx, Layout.Seen) -> Attr(ctx)
	on_seen = SharedEngine.on_seen

	## A dialog controlled by a signal: the record form of Html.dialog. It is
	## shown while open is true. Closing it sends False to on_close; the app
	## writes the state that open reads. Content lives while the dialog is open.
	dialog_element : { label : Str, open : Signal(ctx, Bool), on_close : HandlerOf(ctx, Bool), modal : [Modal, NonModal], attrs : List(Attr(ctx)), children : List(Elem(ctx)) } -> Elem(ctx)
	dialog_element = SharedEngine.dialog_element

	## A popover controlled by a signal: the record form of Html.popover.
	## Browser dismissal sends False to on_toggle so the app can change the
	## state read by open. Content lives while the popover is open.
	popover_element : { label : Str, open : Signal(ctx, Bool), on_toggle : HandlerOf(ctx, Bool), dismiss : [Auto, Manual], attrs : List(Attr(ctx)), children : List(Elem(ctx)) } -> Elem(ctx)
	popover_element = SharedEngine.popover_element

	## A static text node.
	text : Str -> Elem(ctx)
	text = SharedEngine.text

	## A text node whose content follows a value; the DOM is written only when
	## the text changes.
	text_s : Signal(ctx, Str) -> Elem(ctx)
	text_s = SharedEngine.text_s

	## Set literal attribute text, including empty and "false" text as present.
	## Typed Html helpers decide absence upstream. Use a property builder for
	## names a control claims.
	attr : AttrName, Str -> Attr(ctx)
	attr = SharedEngine.attr

	## Follow a signal with an attribute, writing only when it changes. An
	## empty string or "false" keeps any attribute present. Names claimed by
	## an element property are rejected on that property's elements; use
	## `prop_s` for live control state.
	attr_s : AttrName, Signal(ctx, Str) -> Attr(ctx)
	attr_s = SharedEngine.attr_s

	## Follow explicit presence: empty and "false" text remain present, and
	## `Absent` alone removes an attribute. Typed Html helpers choose absence
	## upstream. As with `attr_s`,
	## names claimed by a property must use that property's builder instead.
	attr_presence : AttrName, Signal(ctx, [Absent, Present(Str)]) -> Attr(ctx)
	attr_presence = SharedEngine.attr_presence

	## A static `class` attribute.
	class : Str -> Attr(ctx)
	class = SharedEngine.class

	## A `class` attribute that follows a value.
	class_s : Signal(ctx, Str) -> Attr(ctx)
	class_s = SharedEngine.class_s

	## A static `data-testid` attribute, for spec locators.
	test_id : Str -> Attr(ctx)
	test_id = SharedEngine.test_id

	## A `data-testid` attribute that follows a value.
	test_id_s : Signal(ctx, Str) -> Attr(ctx)
	test_id_s = SharedEngine.test_id_s

	## Listen for an event's text payload by its bare event name. Custom names
	## may contain a colon. An `EventType` never ends in a retired policy or
	## files suffix and is never `keydown` or `keyup`: use `on_with` for
	## policies, `on_files` for file handles and `on_key` for keys.
	on : EventType, Handler(ctx) -> Attr(ctx)
	on = SharedEngine.on

	## Browser policies fixed at declaration: prevention and stopping a
	## bubbling event before it reaches listeners outside the mount.
	Policy : SharedEngine.Policy

	## Facts captured for one click: ctrl, alt, shift, meta, and link as NoLink
	## or Link({ href, target, download }). Text is authored, never URL-resolved.
	Click : SharedEngine.Click

	## A pointer's state when the browser dispatches it. `at` is the nearest
	## declared zone under the pointer, independently of capture; its x and y
	## are fractions from 0 to 10000. `Outside` means there is no usable zone.
	Pointer : SharedEngine.Pointer

	## Listen for text with policies whose fields the compiler checks.
	## `prevent` prevents the default; `stop` keeps a bubbling event from
	## listeners outside this mount. On a non-bubbling event `stop` does nothing,
	## so the target's own browser listeners still run.
	on_with : EventType, Policy, Handler(ctx) -> Attr(ctx)
	on_with = SharedEngine.on_with

	## Receive a typed pointer press, move, release or cancellation. Ordinary
	## moves remain separate occurrences, suitable for drawing a stroke.
	on_pointer : [Down, Move, Up, Cancel], HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer = SharedEngine.on_pointer

	## Receive pointerdown and ask its declaring element to capture that
	## pointer before the event can wait. A refused capture still dispatches.
	on_pointer_capture : HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer_capture = SharedEngine.on_pointer_capture

	## Receive the newest waiting pointermove per pointer at the frame. An
	## occurrence such as pointerup drains its earlier waiting move first.
	on_pointer_paced : HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer_paced = SharedEngine.on_pointer_paced

	## A browser key and the chord the rendered keymap heard.
	Key : SharedEngine.Key

	## A key with exact modifiers; compare it with Key.heard.
	Chord : SharedEngine.Chord

	## An ordered filter and per-chord browser default policy.
	Keymap : SharedEngine.Keymap

	## Evidence that a declaration is outside every row lifetime.
	OutsideRows(ctx) : SharedEngine.OutsideRows(ctx)

	## The required rendered map with a key phase and propagation policy.
	KeyProps(ctx) : SharedEngine.KeyProps(ctx)

	## A document shortcut's required rendered map, phase and stop policy.
	DocumentKeyProps(ctx) : SharedEngine.DocumentKeyProps(ctx)

	## Receive only keys the rendered map hears; other keys pass to ancestors.
	on_key : KeyProps(ctx), HandlerOf(ctx, Key) -> Attr(ctx)
	on_key = SharedEngine.on_key

	## Hear document keys after this mount's element handlers. A declaration
	## cannot sit under a row, and the most recently mounted matching one wins.
	on_document_key : DocumentKeyProps(ctx), HandlerOf(ctx, Key) -> Attr(ctx)
		where [ctx.outside_rows : () -> OutsideRows(ctx)]
	on_document_key = SharedEngine.on_document_key

	## A typed row of the platform's closed element-property vocabulary.
	Prop(a) : SharedEngine.Prop(a)

	## Set an element property from a row that fixes its value type. A property
	## on an unsupported element, a duplicate declaration, or an ordinary
	## attribute with a name the row claims is a contract error at mount.
	prop : Prop(a), a -> Attr(ctx)
	prop = SharedEngine.prop

	## Follow a signal with a property, writing only when its value changes.
	prop_s : Prop(a), Signal(ctx, a) -> Attr(ctx)
	prop_s = SharedEngine.prop_s

	## Where the browser aligns a target within its scrolling ancestors.
	Align : SharedEngine.Align

	## One axis of an explicit scroll; End is resolved by the browser.
	Edge : SharedEngine.Edge

	## Whether a scroll uses CSS behavior, moves instantly or animates.
	ScrollBehavior : SharedEngine.ScrollBehavior

	## Scroll alignment with nearest-edge behavior unless the caller chooses otherwise.
	ScrollProps : SharedEngine.ScrollProps

	## Scroll a named element after the batch; a missing name counts as stale.
	## Its narrow tag also fits a cleanup plan.
	scroll_into_view : Str, ScrollProps -> [ScrollIntoView(Str, { block : Align, inline : Align, behavior : ScrollBehavior })]
	scroll_into_view = SharedEngine.scroll_into_view

	## Name this element as a focus reference for `Focus`, `Blur` and `SelectText`
	## requests, so the app never handles engine node ids. Names are unique
	## among live elements and released with the element. An empty name names
	## nothing. Use `ref_s` when the name depends on a signal or row key.
	ref : Str -> Attr(ctx)
	ref = SharedEngine.ref

	## Name this element from a signal, including a row key. An empty name
	## registers nothing; two live elements with one name are a contract error
	## checked at the end of the turn. Changing a name emits no DOM command.
	ref_s : Signal(ctx, Str) -> Attr(ctx)
	ref_s = SharedEngine.ref_s

	## Receive modifiers and the nearest link's authored destination, target and
	## download presence, captured at dispatch within this mount.
	on_click : HandlerOf(ctx, Click) -> Attr(ctx)
	on_click = SharedEngine.on_click

	## Receive typed click facts with synchronous prevention and propagation
	## declared here. Roc receives raw destinations and decides app navigation.
	on_click_with : Policy, HandlerOf(ctx, Click) -> Attr(ctx)
	on_click_with = SharedEngine.on_click_with

	## Receive handles from `Change` on a file input, `Drop` on a drop target,
	## or `Paste`. `Drop` prevents the browser's default for drop and dragover
	## on that target. An occurrence with no files runs no handler. Build the
	## handler with the same generic decisions and reducers as a text handler;
	## see `Html.file_input`.
	on_files : [Change, Drop, Paste], FilesHandler(ctx) -> Attr(ctx)
	on_files = FileInternal.on_files

	## What the host drives: an app built with `program` or `program_boot`, bound
	## as the app's `main`. The platform mounts it with the boot data and runs one
	## turn per DOM event or effect result. `with_workers` adds the worker
	## tasks its `Work` requests may name:
	## `Engine.program(view).with_workers([count.registration()])` for a
	## `Worker.task`, and `with_ports` the ports the page's JavaScript supplies.
	## The parameter is the type of the plain store the instance holds beside
	## its sites. The platform infers it from `main`; no separate app-level
	## `Store` declaration is required.
	Program(st) : ProgramCore.Program(st)

	## Check the default first page while the app compiles. Bind this call as
	## a top-level constant in main.roc: a contract error or crash reached by
	## that mount is then reported at the call. The result is the mount batch's
	## byte length. Remove the constant to stop checking that default page.
	mounts : Program(st) -> U64
	mounts = ProgramCore.mounts

	## A worker task or preparation for `Program.with_workers`. Make one with
	## a typed task's or preparation's `registration` (see `Worker`).
	Registration : WorkerRuntime.Registration

	## A canonical root-relative initial-entry path. Literal and computed path
	## constructors refuse query/fragment facts and spellings needing repair.
	EntryPath : SharedEngine.EntryPath

	## Declared mount identity and an optional fallback entry path. Defaults
	## describe an HTML div and refuse unknown paths instead of selecting home.
	EntryProps : SharedEngine.EntryProps

	## An immutable finite route catalogue reused by build enumeration, initial
	## entry selection and typed path lookup. Each mounted app owns fresh state.
	Entries(route) : SharedEngine.Entries(route)

	## Declare concrete initial entries once. Paths and typed routes are unique;
	## a fallback must name a declared path. An invalid constant fails while the
	## catalogue is built. The catalogue holds at most 4096 entries and 65536
	## encoded path bytes, with each path at most 2048 UTF-8 bytes.
	entries : EntryProps, List({ path : EntryPath, route : route }) -> Entries(route)
		where [route.is_eq : route, route -> Bool, route.to_hash : route, Hasher -> Hasher]
	entries = SharedEngine.entries

	## Build a deterministic first frame for every declared entry. The callback
	## receives its fixed route, without live Boot. Later browser facts arrive
	## through ordinary effects; generated pages bind the complete initial DOM.
	program_startup : ProgramProps, Entries(route), (route -> Elem(Root)) -> Program({})
	program_startup = ProgramCore.program_startup

	## Start each deterministic route with its own fresh store and scopes. The
	## fixed-route initializer may return an ordinary prepared Store description;
	## it cannot sample the browser's live Boot or share mounted instance state.
	program_startup_store : ProgramProps, Entries(route), (route -> Store(st, h)), (route -> Elem(StoreRoot(st))) -> Program(st)
	program_startup_store = ProgramCore.program_startup_store

	## Configure whether a browser can start multiple installed windows.
	HandoffProps : HandoffCore.Props

	## The checked catalogue of the file and link handoffs this app handles.
	Handoffs(kind) : HandoffCore.Catalogue(kind)

	## A file or link declaration in the catalogue.
	HandoffKind(kind) : HandoffCore.Kind(kind)

	## One handed-over file selection or link, with typed external failures.
	Handoff(kind) : HandoffCore.Value(kind)

	## Counts of files the browser could not read or the instance could not
	## admit. A handoff can contain usable files alongside these refusals.
	FileRefusal : HandoffCore.FileRefusal

	## A handed-over link was invalid or exceeded the accepted byte limit.
	## `TooLong` carries both the measured size and the limit.
	LinkError : HandoffCore.LinkError

	## Live handoffs reach the store after the initial frame commits. An empty
	## AtStart is delivered when the app starts without handed-over work.
	Handed(kind) : HandoffCore.Handed(kind)

	## Build the catalogue before mounting the program. Each kind value and
	## name must be unique, and file extensions cannot overlap between kinds.
	handoffs : HandoffProps, List(HandoffKind(kind)) -> Handoffs(kind)
		where [kind.is_eq : kind, kind -> Bool, kind.to_hash : kind, Hasher -> Hasher]
	handoffs = HandoffCore.catalogue

	## Declare an installed file handoff and the fixed path its launch opens.
	open_files : { kind : kind, name : Str, types : List(FileType), entry : EntryPath } -> HandoffKind(kind)
	open_files = HandoffCore.open_files

	## Declare an installed web+ scheme and the fixed path its launch opens.
	open_links : { kind : kind, name : Str, scheme : Str, entry : EntryPath } -> HandoffKind(kind)
	open_links = HandoffCore.open_links

	## The [Program] for an app that needs no boot data: mount `view()` with the
	## default in-flight bound of 32.
	program : (() -> Elem(Root)) -> Program({})
	program = ProgramCore.program

	## Declare values the app reads at boot. Every field has a default, so
	## callers name only what differs. Request catalogues instead use
	## `with_ports` and `with_workers` on the resulting program. zone_days asks
	## for that many days of zone offsets on each side of mount (default 366,
	## at most 7305); zero asks only for the offset at mount.
	ProgramProps : WebBoot.ProgramProps

	## The [Program] for an app that reads boot data: the host reads
	## `storage_keys` from local storage before mount, and `view` receives them in
	## the [Boot] with the URL and connectivity. `max_inflight` bounds the awaited
	## requests in flight at once.
	program_boot : ProgramProps, (Boot -> Elem(Root)) -> Program({})
	program_boot = ProgramCore.program_boot

	## The [Program] for an app with a [Store]: as `program_boot`, with the
	## store `start` gives for the boot data held beside the sites, where every
	## context of `view` reaches its cells. `start` is usually the app's store
	## with the cells that depend on the boot data set (`Store.with_initial`).
	program_store : ProgramProps, (Boot -> Store(st, h)), (Boot -> Elem(StoreRoot(st))) -> Program(st)
	program_store = ProgramCore.program_store

}

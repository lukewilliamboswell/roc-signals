import HandlerCore
import Core
import Web
import Layout
import TableCore
import OrderedTableCore
import SelectionCore
import EntryRoutes
import SignalCore
import Services
import Sig

## The authoring API of the roc-signals web platform: the reactive engine as an
## app sees it.
##
## An app describes its UI as an [Elem] tree over typed signals ([Signal])
## and its state; `program` turns that description into the [Program] the
## host drives. The engine mounts the tree once, then runs one turn
## per DOM event or effect result: handlers write state, and only the text,
## attributes, rows and sites that read what changed are re-evaluated,
## emitting DOM commands for values that actually changed.
##
## A helper ending `_s` takes a signal where its unsuffixed form takes a
## constant, for example `text_s` beside `text`.
##
## State lives in one of three places:
##
## - the app's [Store], held at the root: named cells ([Cell]) that any
##   context reads and writes with no `lift`, written by decisions (`handle`,
##   `react`) that return their writes ([Write]);
## - a table (`table`), a cell of the store holding rows by key, drawn
##   through a filtered, sorted, windowed view (`table_view`);
## - local state (`state`), which lives and dies with the piece of
##   the view that declares it ([State]).
##
## A component is a function, usually of a type module, over what it is
## handed: the cells it reads and writes, or a [State].
##
## Every dynamic site (`state`, `derive`, `resource`, `when`, `switch`,
## `remount_on`, `each`, `table_view`, effect sites) is one closure that owns
## its typed storage, so updates happen in place. `design.md`
## ("Representation: Sites That Own Their Storage") describes the model;
## Appendix B specifies the command stream and the host protocol.
##
## Most types here are opaque: an app builds values with the functions below
## and never sees their representation (except the nominal props records such
## as [TableViewProps] and transparent result/record aliases such as
## [Selectable], [AskedGesture] and [Moved]). The engine itself is the
## platform's internal `Core` module.
Engine := [].{

	## Validated names are owned by the public Web module; these aliases keep
	## the constructors available beside the builders that consume them.
	Tag : Web.Tag

	## Attribute grammar, with literal guidance for class and test-id builders.
	AttrName : Web.AttrName

	## Open nonempty event types, including computed custom event names.
	EventType : Web.EventType

	## The context at the top of an application without a store: the context of
	## the [Elem] that `program`'s view returns. Nested contexts ([In], [Row])
	## are built on top of it.
	Root : Core.Root({})

	## The context at the top of an app with a store (`program_store`): the
	## instance moves its store, whose storage type is `st`, into each root
	## call and takes it back from the answer. It is the context of
	## the [Elem] that `program_store`'s view returns, written
	## `Engine.StoreRoot(_)`. Other code rarely names it: a function that
	## uses the store is generic over its context, with
	## `where [ctx.store : () -> Reach(ctx, st)]`.
	StoreRoot(st) : Core.Root(st)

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
	Reach(ctx, st) : Core.StoreReach(ctx, st)

	## The storage type of the store that `tag` names, whose cells'
	## types nest as `st` (see `store`). It is what `st` stands for in a
	## [Cell], a [Write] and a [Reach] of that store.
	Stored(tag, st) : Core.Stored(tag, st)

	## One cell of the app's store, whose type is `st`, holding an `a`.
	## Get the cells from the [Store] (`cells`); each
	## cell's place in the store comes from its place in the description.
	##
	## A cell is read in any context, at any depth, with no `lift`: `signal` needs
	## only that the context reaches a store of type `st`, which every context of
	## an app built with `program_store` does. It is written by a decision:
	## `set` and `update` make the writes a `handle` or a `react` returns. A
	## write to a cell refreshes the readers of that cell and no one else's.
	Cell(st, a) : EngineCell(st, a)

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
	Write(st) : Core.Write(st)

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
	handle = |decide| HandlerCore.wrap(Core.store_handler(decide))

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
	handle_by = |b, decide| HandlerCore.wrap(Core.store_handler_by(core_signal(b), decide))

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
	does = |writes| HandlerCore.wrap(Core.store_handler(|_| writes))

	## `react(decide)` is an effect site's [Reaction] that writes the cells
	## `decide` names, given the value the request was issued for and its
	## result: an answer's whole transition, as `handle` is an event's.
	react : (r, result -> List(Write(st))) -> Reaction(ctx, r, result)
		where [ctx.store : () -> Reach(ctx, st)]
	react = |decide| Core.store_reaction(decide)

	## As `react`, where `decide` also receives `v`, read once when
	## the result arrives and before any of this decision's own writes.
	## Composed after another reaction (`Reaction.also`), the reading is
	## taken after that reaction has written.
	react_by : Signal(ctx, b), (b, r, result -> List(Write(st))) -> Reaction(ctx, r, result)
		where [ctx.store : () -> Reach(ctx, st)]
	react_by = |b, decide| Core.store_reaction_by(core_signal(b), decide)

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
	Cells(whole, st, h) :: { d : Core.Cells(whole, st, h) }.{

		## Two descriptions side by side: the record builder's combinator.
		map2 : Cells(whole, a, ha), Cells(whole, b, hb), (ha, hb -> hc) -> Cells(whole, (a, b), hc)
		map2 = |l, r, f| { d: l.d.map2(r.d, f) }

		## The same cells, handing out `f` of them: a feature can
		## give its owner its cells in whatever shape suits it.
		map : Cells(whole, st, h), (h -> k) -> Cells(whole, st, k)
		map = |{ d }, f| { d: d.map(f) }

		## The same cells, handing out `f` of them and of a
		## [Write] that starts every one of them again at the value it was
		## described with:
		##
		## ```
		## { draft: Engine.cell(""), sent: Engine.cell(0) }.Engine.Cells.with_reset(|cells, reset| { cells, reset })
		## ```
		##
		## The write belongs to the description, so a cell added to it later
		## is started again by the same write and no list of cells to reset
		## is kept anywhere. A cell starts again at the value its description
		## gave it, not at one `Store.with_initial` put there; a table starts
		## again at the rows it was described with, as a whole rewrite, so
		## its views rebuild.
		with_reset : Cells(whole, st, h), (h, Write(whole) -> k) -> Cells(whole, st, k)
		with_reset = |{ d }, f| { d: d.with_reset(f) }
	}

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
	cell = |init| { d: Core.cell(init).map(wrap_cell) }

	## Keyed rows held in a table cell. Change them through the cell’s update
	## decision; table views reflect those writes in the same turn. A table
	## has no display order: its table views choose filtering and order.
	Table(k, v) :: { t : TableCore.Table(k, v) }.{

		## Build a table from keyed rows, or `Err(DuplicateKey(key))` naming the
		## first key two rows share. This is the door for rows from outside (a
		## server's answer, storage, a file): the decision that receives them
		## matches the result and shows the refusal as a state of its own, and
		## writing the table into its cell (`books.set(table)`) is a whole
		## rewrite, so every table view rebuilds in the size of the table.
		##
		## Rows written in the program are checked while compiling: a top-level
		## constant that matches the result and crashes on `Err` is evaluated
		## by the compiler, so a repeated key is a compile error naming it.
		##
		## ```
		## initial_cards : Engine.Table(Str, Card)
		## initial_cards = match Engine.Table.from_list(Kanban.cards) {
		##     Ok(table) => table
		##     Err(DuplicateKey(title)) => crash "initial_cards lists the card ${title} twice"
		## }
		## ```
		##
		## The table has no order of its own.
		from_list : List({ key : k, row : v }) -> Try(Table(k, v), [DuplicateKey(k)])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		from_list = |keyed_rows| match TableCore.Table.from_list(keyed_rows) {
			Ok(built) => Ok({ t: built })
			Err(DuplicateKey(key)) => Err(DuplicateKey(key))
		}

		## A table with no rows: the start of a table cell that is filled at run
		## time (`Engine.table(Engine.Table.empty({}))`), or a value to set when
		## every row should go.
		empty : {} -> Table(k, v)
		empty = |_| { t: TableCore.Table.empty({}) }

		## Count the rows currently in the table, without building a list.
		len : Table(k, v) -> U64
		len = |{ t }| t.len()

		## Read the row at a key. A missing key answers Missing; use contains when
		## only existence matters.
		get : Table(k, v), k -> Try(v, [Missing])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		get = |{ t }, key| t.get(key)

		## Whether a key has a row. A decision that must tell the user a key
		## already exists reads this before it inserts.
		contains : Table(k, v), k -> Bool
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		contains = |{ t }, key| t.contains(key)

		## Add a row at a key the table does not hold. A key it holds leaves the
		## table as it was, as `update` of a key it does not hold does: a decision
		## that must tell the user the key exists reads the table first
		## (`contains`), and `put` inserts or replaces. A table view of the cell
		## sees the new row in this turn.
		insert : Table(k, v), k, v -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		insert = |{ t }, key, row| { t: t.insert(key, row) }

		## Set the row at a key, adding it if absent. A drawn row of that key keeps
		## its state. Use insert to require a new key or replace to leave a missing
		## key alone: `todos.update(|table| table.put(id, todo))`.
		put : Table(k, v), k, v -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		put = |{ t }, key, row| { t: t.put(key, row) }

		## Replace an existing row. A missing key leaves the table unchanged, so a
		## write after an earlier removal does not recreate that row.
		replace : Table(k, v), k, v -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		replace = |{ t }, key, row| { t: t.replace(key, row) }

		## Change an existing row with a pure function. A missing key leaves the
		## table unchanged. Use it inside the table cell’s update decision. A
		## function that captures a value can allocate at each call in a build
		## that is not specialized.
		update : Table(k, v), k, (v -> v) -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		update = |{ t }, key, change| { t: t.update(key, change) }

		## Remove the row at a key. A missing key leaves the table unchanged; a
		## drawn row that leaves its table view is disposed with its local state.
		remove : Table(k, v), k -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		remove = |{ t }, key| { t: t.remove(key) }

		## Change every row with a pure function. This is a whole rewrite: every
		## table view rebuilds in the size of the table and there are no per-key changes.
		update_all : Table(k, v), (k, v -> v) -> Table(k, v)
		update_all = |{ t }, change| { t: t.update_all(change) }

		## Put the rows of `next` in place of all the table's rows, as a whole
		## rewrite. A `set` of the cell does the same; this is for an `update`
		## that goes on with writes of the new rows. In a table whose rows can
		## be selected, a selected key that `next` has too stays selected.
		replace_all : Table(k, v), Table(k, v) -> Table(k, v)
		replace_all = |{ t }, next| { t: t.replace_all(next.t) }

		## Visit every row in no particular order, carrying an accumulated result.
		## The work is proportional to the number of rows.
		fold : Table(k, v), state, (state, k, v -> state) -> state
		fold = |{ t }, initial, step| t.fold(initial, step)

		## Collect every row with its key, in no particular order. Sort this list
		## before displaying or comparing it; building it costs the size of the table.
		to_list : Table(k, v) -> List({ key : k, row : v })
		to_list = |{ t }| t.to_list()

		## Read the last writing turn’s keys, with each row’s state before its
		## first write, or Rewritten for a whole rewrite. Unrelated turns retain
		## them; the next writing turn replaces them. A pure test
		## using Store.after can assert exactly which rows its decision wrote.
		changes : Table(k, v) -> [Keyed(Dict(k, [Absent, Was(v)])), Rewritten]
		changes = |{ t }| t.changes()

		## Build the writes that undo these keyed changes. A whole rewrite answers
		## Rewritten because it keeps no earlier rows. A later event’s decision
		## can read this inverse before writing and apply it to undo the last
		## writing turn. Keep it in a history cell to survive the next write.
		inverse : Table(k, v) -> Try(List([Put(k, v), Remove(k)]), [Rewritten])
		inverse = |{ t }| t.inverse()

		## Apply keyed puts and removals in list order, recording each write. Use
		## this to apply the writes returned by inverse in an undo decision.
		apply : Table(k, v), List([Put(k, v), Remove(k)]) -> Table(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		apply = |{ t }, writes| { t: t.apply(writes) }
	}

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
	table = |{ t }| { d: Core.table_of(t, outer, inner).map(wrap_cell) }

	## Where a row goes in an [OrderedTable]: first, last, or just before or
	## just after the row of another key.
	Place(k) : [First, Last, Before(k), After(k)]

	## One write of an ordered table, as `OrderedTable.inverse` gives it and
	## `OrderedTable.apply` replays it: `Put` replaces a held key's row where
	## it is or inserts an absent key at its place, `Move` moves a held key,
	## `Remove` removes one.
	OrderedWrite(k, v) : [Put(k, v, Place(k)), Move(k, Place(k)), Remove(k)]

	## Keyed rows in the order the user placed them: a to-do list ordered by
	## hand, the cards of a column, the steps of a plan, an outline. Each row
	## is found by its key, as in a [Table], and also has a place: a write
	## names the row it moves and where it goes (`Before(key)`, `After(key)`,
	## `First`, `Last`), so moving one row writes one row, never every row's
	## rank. Draw it with `ordered_view` or `ordered_view_where`.
	##
	## A write that cannot apply leaves the table as it was and records
	## nothing: a key it already holds for `insert_at`, a key it does not hold
	## for `move`, `replace`, `update` and `remove`, an anchor it does not
	## hold, a row anchored at itself, and a move to where the row already
	## is. An earlier write of the same event may have removed the row or the
	## anchor, which no app can avoid; a decision that must tell the user
	## reads the table first. A table of rows sorted by a field the user does
	## not choose is a [Table] drawn through a `table_view`.
	OrderedTable(k, v) :: { t : OrderedTableCore.OrderedTable(k, v) }.{

		## Build an ordered table from keyed rows, in the order given, or
		## `Err(DuplicateKey(key))` naming the first key two rows share. As
		## with `Table.from_list`, a top-level constant that crashes on `Err`
		## makes a repeated key in the program a compile error, and writing
		## the table into its cell (`steps.set(table)`) is a whole rewrite.
		from_list : List({ key : k, row : v }) -> Try(OrderedTable(k, v), [DuplicateKey(k)])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		from_list = |keyed_rows| match OrderedTableCore.OrderedTable.from_list(keyed_rows) {
			Ok(built) => Ok({ t: built })
			Err(DuplicateKey(key)) => Err(DuplicateKey(key))
		}

		## An ordered table with no rows.
		empty : {} -> OrderedTable(k, v)
		empty = |_| { t: OrderedTableCore.OrderedTable.empty({}) }

		## The number of rows.
		len : OrderedTable(k, v) -> U64
		len = |{ t }| t.len()

		## The row at a key, or `Missing`.
		get : OrderedTable(k, v), k -> Try(v, [Missing])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		get = |{ t }, key| t.get(key)

		## Whether a key has a row.
		contains : OrderedTable(k, v), k -> Bool
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		contains = |{ t }, key| t.contains(key)

		## The row at a position, counting from 0, with its key. Finding a
		## position costs the table's chunk count, not its rows.
		at : OrderedTable(k, v), U64 -> Try({ key : k, row : v }, [OutOfBounds])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		at = |{ t }, index| t.at(index)

		## The position of a key's row, counting from 0.
		index_of : OrderedTable(k, v), k -> Try(U64, [Missing])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		index_of = |{ t }, key| t.index_of(key)

		## The first row, with its key.
		first : OrderedTable(k, v) -> Try({ key : k, row : v }, [Empty])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		first = |{ t }| t.first()

		## The last row, with its key.
		last : OrderedTable(k, v) -> Try({ key : k, row : v }, [Empty])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		last = |{ t }| t.last()

		## The keys just before and just after a key's row: what a "move up"
		## or "move down" decision reads (`Before(before)`, `After(after)`).
		neighbours : OrderedTable(k, v), k -> Try({ before : Try(k, [First]), after : Try(k, [Last]) }, [Missing])
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		neighbours = |{ t }, key| t.neighbours(key)

		## The `count` rows from position `start`, in order, with their keys.
		slice : OrderedTable(k, v), Window -> List({ key : k, row : v })
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		slice = |{ t }, window| t.slice(window)

		## Visit every row in order, carrying an accumulated result.
		fold : OrderedTable(k, v), state, (state, k, v -> state) -> state
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		fold = |{ t }, initial, step| t.fold(initial, step)

		## Every row with its key, in order.
		to_list : OrderedTable(k, v) -> List({ key : k, row : v })
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		to_list = |{ t }| t.to_list()

		## Add a row at a key the table does not hold, at a place. A key it
		## holds, or an anchor it does not, leaves the table as it was.
		insert_at : OrderedTable(k, v), k, v, Place(k) -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		insert_at = |{ t }, key, row, place| { t: t.insert_at(key, row, place) }

		## Replace a held key's row where it is, or add an absent key at a
		## place.
		put_at : OrderedTable(k, v), k, v, Place(k) -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		put_at = |{ t }, key, row, place| { t: t.put_at(key, row, place) }

		## Replace a held key's row, keeping its place. A missing key leaves
		## the table as it was.
		replace : OrderedTable(k, v), k, v -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		replace = |{ t }, key, row| { t: t.replace(key, row) }

		## Change a held key's row with a pure function, keeping its place. A
		## missing key leaves the table as it was. A function that captures a
		## value can allocate at each call in a build that is not specialized.
		update : OrderedTable(k, v), k, (v -> v) -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		update = |{ t }, key, change| { t: t.update(key, change) }

		## Move a held key's row to a place, keeping its row: a drawn row of
		## it moves with its state. A missing key or anchor, the key as its
		## own anchor, and the place the row already has leave the table as
		## it was.
		move : OrderedTable(k, v), k, Place(k) -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		move = |{ t }, key, place| { t: t.move(key, place) }

		## Remove a held key's row. A missing key leaves the table as it was.
		remove : OrderedTable(k, v), k -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		remove = |{ t }, key| { t: t.remove(key) }

		## Change every row with a pure function, keeping the order. This is
		## a whole rewrite: every view of the table draws its window again.
		update_all : OrderedTable(k, v), (k, v -> v) -> OrderedTable(k, v)
		update_all = |{ t }, change| { t: t.update_all(change) }

		## Put the rows of `next`, in its order, in place of all the table's
		## rows (see `Table.replace_all`).
		replace_all : OrderedTable(k, v), OrderedTable(k, v) -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		replace_all = |{ t }, next| { t: t.replace_all(next.t) }

		## The last writing turn's rows: the keys whose rows it wrote, added
		## or removed, each with its row before the turn first wrote it, or
		## `Rewritten`. A move changes no row, so it is not named here:
		## `inverse` undoes it. Unrelated turns keep them; the next writing
		## turn replaces them.
		changes : OrderedTable(k, v) -> [Keyed(Dict(k, [Absent, Was(v)])), Rewritten]
		changes = |{ t }| t.changes()

		## The writes that undo the last writing turn, its rows and its order
		## alike, or `Rewritten` for a whole rewrite or a turn whose order
		## changes outgrew their bound (more than one per eight rows of the
		## table, beyond 64). A later event's decision reads it before writing
		## and applies it to undo that turn.
		inverse : OrderedTable(k, v) -> Try(List(OrderedWrite(k, v)), [Rewritten])
		inverse = |{ t }| t.inverse()

		## Apply writes in list order, recording each.
		apply : OrderedTable(k, v), List(OrderedWrite(k, v)) -> OrderedTable(k, v)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		apply = |{ t }, writes| { t: t.apply(writes) }
	}

	## The description of one cell holding an [OrderedTable], starting at
	## `start`. Its cell is an ordinary [Cell] whose writes are the table's
	## own operations, recorded as a table's are, so `ordered_view` draws
	## its window from the rows and places a turn wrote:
	##
	## ```
	## Engine.handle_by(key, |id, _| [steps.update(|table| table.move(id, First))])
	## ```
	##
	## A write that leaves another table in the cell (a `set` of a new one,
	## a copy kept from earlier, a reset) is a whole rewrite.
	ordered_table : OrderedTable(k, v) -> Cells(whole, OrderedTable(k, v), Cell(whole, OrderedTable(k, v)))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	ordered_table = |{ t }| { d: Core.ordered_table_of(t, ordered_outer, ordered_inner).map(wrap_cell) }

	## Two cells of a store: a table whose rows the user can select, and the
	## selection. Describe them with `selectable_table`, and annotate a store's
	## cells with [SelectableTable] or [SelectableOrderedTable].
	Selectable(st, tb, k, v) : { rows : Cell(st, tb), selection : RowSelection(st, k), rules : RowRules(tb, k, v) }

	## The cells of `selectable_table`.
	SelectableTable(st, k, v) : Selectable(st, Table(k, v), k, v)

	## The cells of `selectable_ordered_table`.
	SelectableOrderedTable(st, k, v) : Selectable(st, OrderedTable(k, v), k, v)

	## The value that a selection's cell holds. Nothing but the engine reads it.
	RowPicks(k) :: SelectionCore.Picks(k)

	## What the engine keeps of a selectable table's description, for the
	## gestures of a list ([row_gestures]).
	RowRules(tb, k, v) :: { lets : (k, v -> Bool), keys_of : (tb, SelectionCore.Picks(k) -> List(k)), keeps : (tb, SelectionCore.Picks(k), k -> Bool) }

	## The selected rows of one table of the store. A selection is a set of
	## rows, not of positions: a sort or a search changes nothing in it, and a
	## row that a query hides stays selected. A row that leaves the table, or
	## that can't be selected any more, leaves the selection. What counts is
	## the end of an event's writes, so a decision that takes a row out and
	## puts it back has only edited it.
	RowSelection(st, k) :: { c : Core.Cell(st, SelectionCore.Picks(k)), serial_of : (st, k -> Try(U64, [Missing])) }.{

		## Select only the rows of `keys`. Like `add` and `remove` it is done
		## when the event's writes are in place, so a decision can insert a row
		## and select it in either order. A key that is not in the table, or
		## whose row can't be selected, names no row.
		select : RowSelection(st, k), List(k) -> Write(st)
		select = |{ c, .. }, keys| c.update(|picks| picks.ask(Select(keys)))

		## Select the rows of `keys` too.
		add : RowSelection(st, k), List(k) -> Write(st)
		add = |{ c, .. }, keys| c.update(|picks| picks.ask(Add(keys)))

		## Take the rows of `keys` out of the selection.
		remove : RowSelection(st, k), List(k) -> Write(st)
		remove = |{ c, .. }, keys| c.update(|picks| picks.ask(Remove(keys)))

		## Select nothing.
		clear : RowSelection(st, k) -> Write(st)
		clear = |{ c, .. }| c.update(|picks| picks.ask(Clear))

		## Have each list of the table that takes gestures ([row_gestures])
		## scroll to the row of `key`, once the event's writes are in place: a
		## row that the event moved or inserted is shown where it now is. It
		## changes nothing in the selection. A list whose query hides the row
		## stays where it is. One that the same event mounts scrolls there too.
		## Use it for what the user did to one row, and not for a change that
		## arrives by itself.
		##
		## The list must be new on its element, as a list that `when` or
		## `remount_on` makes again with its element is. If only the view in an
		## element that stays is mounted again, the gesture numbers of the page
		## and the view differ, and the page leaves the row until the next gesture.
		show : RowSelection(st, k), k -> Write(st)
		show = |{ c, .. }, key| c.update(|picks| picks.showing(key))

		## How many rows are selected, those that a query hides included.
		len_with_hidden : RowSelection(st, k) -> Signal(ctx, U64)
			where [ctx.store : () -> Reach(ctx, st)]
		len_with_hidden = |{ c, .. }| SignalCore.varying(c.signal().map(|picks| picks.selected().len()))

		## Whether each row is selected, for the rows of a view of the table:
		## read it in the template with `Selection.select`. A click re-evaluates
		## the rows it changed.
		rows : RowSelection(st, k) -> Selection(ctx, k, Bool)
			where [ctx.store : () -> Reach(ctx, st)]
		rows = |{ c, serial_of }| { s: Core.picked_rows(c, serial_of) }
	}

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
	selectable_table = |{ rows, selectable }| {
		followed = |held, selected| outer(TableCore.followed(inner(held), selected))
		picks_wrap = { wrap: |picks| RowPicks.(picks), unwrap: |RowPicks.(picks)| picks }
		{ d: Core.selectable(Core.table_of(TableCore.watch(rows.t), outer, inner), inner, followed, selectable, picks_wrap).map(|cells| wrap_selectable(cells, |held, key| TableCore.serial_of(inner(held), key))) }
	}

	## `selectable_table` for rows in the order the user placed them.
	selectable_ordered_table : { rows : OrderedTable(k, v), selectable : (k, v -> Bool) } -> Cells(whole, (OrderedTable(k, v), RowPicks(k)), SelectableOrderedTable(whole, k, v))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selectable_ordered_table = |{ rows, selectable }| {
		followed = |held, selected| ordered_outer(OrderedTableCore.followed(ordered_inner(held), selected))
		rows_of = |held| OrderedTableCore.rows_of(ordered_inner(held))
		picks_wrap = { wrap: |picks| RowPicks.(picks), unwrap: |RowPicks.(picks)| picks }
		{ d: Core.selectable(Core.ordered_table_of(OrderedTableCore.watch(rows.t), ordered_outer, ordered_inner), rows_of, followed, selectable, picks_wrap).map(|cells| wrap_selectable(cells, |held, key| TableCore.serial_of(rows_of(held), key))) }
	}

	## What a `selected_in` body's context adds to the one around it.
	Tallied(q, k) : Core.Tallied(q, k)

	## What `selected_in` tells its body: how many selected rows the view
	## shows, and the key of the row if it is one.
	ShownSelected(ctx, k) : { count : Signal(ctx, U64), only : Signal(ctx, [One(k), NotOne]) }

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
	selected_in = |{ rows, selection, .. }, { query, plan }, body| Core.selected_in({ rows: rows.c, selection: selection.c }, inner, core_signal(query), |q| plan(q).keep, |{ count, only }| body({ count: SignalCore.varying(count), only: SignalCore.varying(only) }))

	## `selected_in` for an ordered table, with the `keep` of its
	## `ordered_view_where`.
	selected_in_ordered : SelectableOrderedTable(st, k, v), { query : Signal(ctx, q), keep : (q -> (k, v -> Bool)) }, (ShownSelected(In(ctx, Tallied(q, k)), k) -> Elem(In(ctx, Tallied(q, k)))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), q.is_eq : q, q -> Bool, k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selected_in_ordered = |{ rows, selection, .. }, { query, keep }, body| Core.selected_in({ rows: rows.c, selection: selection.c }, |held| OrderedTableCore.rows_of(ordered_inner(held)), core_signal(query), keep, |{ count, only }| body({ count: SignalCore.varying(count), only: SignalCore.varying(only) }))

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
	handle_shown = |{ rows, selection, .. }, { query, plan }, decide| HandlerCore.wrap(Core.handle_listed({ rows: rows.c, selection: selection.c }, core_signal(query), |picks, held, q| picks.listed(inner(held), plan(q)), decide))

	## `handle_shown` for an ordered table, with the `keep` of its
	## `ordered_view_where`. The keys are in the table's order.
	handle_shown_ordered : SelectableOrderedTable(st, k, v), { query : Signal(ctx, q), keep : (q -> (k, v -> Bool)) }, (Iter(k), p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	handle_shown_ordered = |{ rows, selection, .. }, { query, keep }, decide| HandlerCore.wrap(
		Core.handle_listed(
			{ rows: rows.c, selection: selection.c },
			core_signal(query),
			|picks, held, q| picks.listed_ordered(ordered_inner(held), keep(q)),
			decide,
		),
	)

	## A table-view plan: `keep` selects rows, and `sort` gives the ordered
	## value (`s.order_relative_to`) they are placed by. Ties where two rows
	## have equal sort values keep the order their keys entered the table, so
	## the view's order is total by construction and equal sort values never
	## poison.
	QueryPlan(k, v, s) : Core.QueryPlan(k, v, s)

	## The part of a view that is drawn: `count` rows from position
	## `start` of the view's order. A window that reaches past the last row
	## draws the rows there are.
	Window : Core.Window

	## The window that draws every row a view keeps, however many it comes
	## to hold: `window: Engine.const(Engine.every_row)`. It is for a list
	## that is short by nature (the cards of a column, the fields of a
	## form). A row that enters, leaves or moves costs the rows drawn, so a
	## long list wants a window of its own.
	every_row : Window
	every_row = { start: 0, count: U64.highest }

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
	RowCount : [Uncounted, Counted(AttrName)]

	## Whether a view also answers an event of its parent element that names
	## rows by position: see [view_ranges].
	RowRanges(ctx, k, v) : [Unranged, Ranged(ViewRanges(ctx, k)), Selecting(RowGestures(ctx, k, v))]

	## An event of a view's parent element that the view answers with keys,
	## made by [view_ranges].
	ViewRanges(ctx, k) :: { r : Core.ViewRanges(ctx, k) }

	## The gestures of a list whose rows the user selects, made by
	## [row_gestures].
	RowGestures(ctx, k, v) :: { g : Core.RowGestures(ctx, k, v) }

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
	Gesture : [Only(U64), Toggle(U64), ToggleAlone(U64), ToggleFocus, Extend(U64), Drag({ from : U64, to : U64 }), Everything, Nothing, Step({ by : I64, extend : Bool }), Activate([Focus, At(U64)]), Show, Menu(U64), Lift(U64), Drop([At(U64), End])]

	## A gesture as the page sends it: with a number, which comes back in the
	## answer, and the order that it saw, as in [AskedRanges].
	AskedGesture : { number : U64, order : U64, gesture : Gesture }

	## The selection that a gesture leaves.
	Chosen(k) :: { c : Core.Chosen(k) }.{

		## How many rows are selected, those that the query hides included.
		len_with_hidden : Chosen(k) -> U64
		len_with_hidden = |{ c }| c.count

		## Their keys, in no order that means anything. Finding them passes over
		## the table once, so ask only if the number isn't enough.
		keys_with_hidden : Chosen(k) -> List(k)
		keys_with_hidden = |{ c }| (c.keys)({})
	}

	## The rows that the user dragged ([row_gestures]), and where they go. `keys`
	## are in the order of the list that they came from. `place` is `Before` the
	## next row that the list shows, never one of `keys`, or `Last`, the end of the
	## table, also behind rows that the query hides. It is never `First` or
	## `After`, so a `Move` of each key to `place` keeps their order.
	Moved(k) : { keys : List(k), place : Place(k) }

	## What a list does with gestures ([row_gestures]).
	RowGesturesProps(ctx, k) := { event : EventType, order : AttrName, answer : AttrName, read : (Str -> AskedGesture), on_change : [NoHandler, Runs(HandlerOf(ctx, Chosen(k)))] ?? NoHandler, on_activate : [NoHandler, Runs(HandlerOf(ctx, k))] ?? NoHandler, on_menu : [NoHandler, Runs(HandlerOf(ctx, List(k)))] ?? NoHandler, on_move : [NoHandler, Runs(HandlerOf(ctx, Moved(k)))] ?? NoHandler }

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
	## `on_change` refused that row. `RowSelection.show` writes the place of its
	## row there too, with the number of the last gesture. Any other change by
	## the app, a sort or a search writes nothing there.
	##
	## `on_change` runs when a gesture changed the selection, before the page
	## sees it, so it can refuse rows by selecting others. `on_activate` gets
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
	row_gestures = |{ rows, selection, rules }, props| {
		on_change = match props.on_change {
			NoHandler => NoHandler
			Runs(handler) => {
				{ run } = HandlerCore.unwrap(handler)
				Runs({ run: |env, chosen| run(env, { c: chosen }) })
			}
		}
		on_activate = match props.on_activate {
			NoHandler => NoHandler
			Runs(handler) => Runs(HandlerCore.unwrap(handler))
		}
		on_menu = match props.on_menu {
			NoHandler => NoHandler
			Runs(handler) => Runs(HandlerCore.unwrap(handler))
		}
		on_move = match props.on_move {
			NoHandler => NoHandler
			Runs(handler) => Runs(HandlerCore.unwrap(handler))
		}
		{ g: Core.row_gestures({ rows: rows.c, selection: selection.c, lets: rules.lets, keys_of: rules.keys_of, keeps: rules.keeps }, { event: props.event.text(), order: props.order, answer: props.answer, read: props.read, on_change, on_activate, on_menu, on_move }) }
	}

	## A number for the table of a selection, the same for each list that shows
	## it and another for every other table of the same store. Only compare it
	## for equality (never do arithmetic on it or compare numbers from different
	## stores). A page that drags rows between lists compares it.
	table_number : Selectable(st, tb, k, v) -> U64
	table_number = |{ rows, .. }| rows.c.cell

	## What a page asks of a view's order: the order it saw, as the view's
	## `order` attribute names it, and the windows of it to read. `tag` says
	## what each window is for, and comes back with its keys.
	AskedRanges(t) : { order : U64, windows : List({ tag : t, window : Window }) }

	## The keys at one asked window, in the view's order.
	RangeKeys(t, k) : { tag : t, keys : List(k) }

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
	view_ranges = |{ event, order, read, on_keys }| { r: Core.view_ranges({ event: event.text(), order, read, on_keys: HandlerCore.unwrap(on_keys) }) }

	## What a `table_view` shows of its table. `query` is plain data
	## the site can compare (the filter and order the user chose) and
	## `plan` turns it into the [QueryPlan] that selects and orders rows;
	## `window` is the part of that order to draw. `count` and `ranges` can be
	## left out: they let the parent element know how many rows there are
	## ([RowCount]) and ask which rows are at positions or handle row gestures
	## ([view_ranges], [row_gestures]).
	TableViewProps(ctx, q, k, v, s) := { query : Signal(ctx, q), plan : (q -> QueryPlan(k, v, s)), window : Signal(ctx, Window), count : RowCount ?? Uncounted, ranges : RowRanges(ctx, k, v) ?? Unranged }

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
	table_view = |{ c }, props, template| Core.table_view(inner_cell(c), { query: core_signal(props.query), plan: props.plan, window: core_signal(props.window), count: props.count, ranges: core_ranges(props.ranges) }, |key, row| template(SignalCore.varying(key), { s: row }))

	## What an `ordered_view` shows of its table: `window` is the part of its
	## order to draw. `count` and `ranges` can be left out, as in
	## [TableViewProps].
	OrderedViewProps(ctx, k, v) := { window : Signal(ctx, Window), count : RowCount ?? Uncounted, ranges : RowRanges(ctx, k, v) ?? Unranged }

	## `ordered_view(table, { window }, template)` renders one row for each
	## row of an ordered table cell in `window` of the table's own order,
	## with the template a `table_view` takes: the row's key and a [State] of
	## its row, so a row component draws a table's row or an ordered table's
	## alike. The view keeps no order of its own, so mounting it, scrolling
	## and a whole rewrite cost the rows drawn, however long the table.
	##
	## A write of rows re-evaluates the drawn rows it wrote. A move, an insert
	## or a removal that reaches the window changes the rows drawn once, from
	## the window before to the window after: a row moved within the window is
	## one move of its nodes, keeping its state, and an inserted row is one
	## new row. One outside the window draws nothing. Selections read in the
	## rows (`Selection.select`) work as in a table view.
	ordered_view : Cell(st, OrderedTable(k, v)), OrderedViewProps(ctx, k, v), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	ordered_view = |{ c }, props, template| Core.ordered_view(ordered_inner_cell(c), { window: core_signal(props.window), count: props.count, ranges: core_ranges(props.ranges) }, |key, row| template(SignalCore.varying(key), { s: row }))

	## What an `ordered_view_where` shows of its table. `query` is plain data
	## the site can compare, and `keep` turns it into the test a row must pass;
	## `window` is the part of the rows kept to draw. `count` and `ranges` can
	## be left out, as in [TableViewProps], and are of the rows kept.
	OrderedViewWhereProps(ctx, q, k, v) := { query : Signal(ctx, q), keep : (q -> (k, v -> Bool)), window : Signal(ctx, Window), count : RowCount ?? Uncounted, ranges : RowRanges(ctx, k, v) ?? Unranged }

	## `ordered_view_where(table, { query, keep, window }, template)` draws
	## the rows of an ordered table that `keep(query)` lets through, in the
	## table's order: the active items of a hand-ordered list, or the rows of
	## an outline whose parents are expanded. `query` is plain data the site
	## can compare, as a table view's is, and `keep` turns it into the test.
	##
	## The site keeps the keys `keep` lets through. A written row enters or
	## leaves as `keep` now answers, and a row the turn moved or inserted is
	## found its place by a search against the table's order, so a turn
	## costs the keys it wrote. A change of `query` to an unequal value, a
	## whole rewrite and changes large next to the table pass over the table.
	ordered_view_where : Cell(st, OrderedTable(k, v)), OrderedViewWhereProps(ctx, q, k, v), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
	ordered_view_where = |{ c }, props, template| Core.ordered_view_where(ordered_inner_cell(c), { query: core_signal(props.query), keep: props.keep, window: core_signal(props.window), count: props.count, ranges: core_ranges(props.ranges) }, |key, row| template(SignalCore.varying(key), { s: row }))

	## An app's store: the cells it holds, their starting values, and the
	## cells it gives to readers. Build it once with `store`, as a top-level value a
	## module that composes the app can import, and hand it to
	## `program_store`.
	Store(st, h) :: { s : Core.Store(st, h) }.{

		## The record of cells its description produced.
		cells : Store(st, h) -> h
		cells = |{ s }| s.cells()

		## The same store with `cell` starting at `value` instead, for a
		## start that depends on the boot data. For a table cell, `value` is
		## the table `Table.from_list` gives. It is a start, not a write: the
		## table has no changes afterwards, so a test that applies a
		## transition with `after` reads that transition's rows in it.
		with_initial : Store(st, h), Cell(st, a), a -> Store(st, h)
		with_initial = |{ s }, { c }, value| { s: s.with_initial(c, value) }

		## The same store after `writes`, applied in order, as the engine
		## applies a decision's, for a pure `expect` on a transition:
		##
		## ```
		## expect store.after(signed_out(at)).read(cells.session) == Anonymous
		## ```
		##
		## Each call is one turn. A table's first write replaces its preceding
		## writing turn's changes; later updates in this list keep the first
		## earlier row per key. A table this list does not write keeps its
		## changes, so `read(table).inverse()` describes its last writing turn.
		## Read that inverse before building writes to undo the preceding turn;
		## inside the first update it already describes the new turn.
		after : Store(st, h), List(Write(st)) -> Store(st, h)
		after = |{ s }, writes| { s: s.after(writes) }

		## What `cell` holds in this store: its starting value, or
		## with `after`, what a transition left in it.
		read : Store(st, h), Cell(st, a) -> a
		read = |{ s }, { c }| s.read(c)

		## The same store with what sends its outboxes. The program's start gives
		## the list, because a sender reads the cells:
		##
		## ```
		## start = |_boot| store.sending([
		## 	cells.saving.sent_by(Engine.on_post(|draft| [save(draft)], Engine.react(saved))),
		## ])
		## ```
		##
		## Each outbox of the store has one sender, for as long as the program runs, so
		## an answer that comes when its part of the page has gone can still post. A
		## program doesn't start when an outbox has none, or has two.
		sending : Store(st, h), List(StoreSender(st)) -> Store(st, h)
		sending = |{ s }, senders| { s: s.sending(senders) }

		## What the last `after` posted to `box`, in order: what its sender would now
		## send.
		##
		## ```
		## expect store.after(save(draft)).posted(cells.saving) == [draft]
		## ```
		posted : Store(st, h), OutboxCell(st, a) -> List(a)
		posted = |{ s }, { o }| s.posted(o)
	}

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
	store = |tag, { d }| { s: Core.store_of(tag, d) }

	## The context inside a `state`, `derive` or resource body: it can read a
	## value of type `s` beside what `outer` can read. Signals and handlers
	## from `outer` enter with `lift`.
	In(outer, s) : Core.In(outer, s)

	## The context inside one row of an `each` template, nested in `outer`:
	## the row's text key and its item. Values and handlers from `outer`
	## enter with `lift_row`.
	Row(outer, item) : Core.Row(outer, item)

	## The context inside one drawn row of a `table_view`, nested in
	## `outer`: the table's key of the row, fixed for the drawn row's
	## lifetime. Values and handlers from `outer` enter with `lift_row`,
	## as in an `each` row.
	ViewRow(outer, k) : Core.ViewRow(outer, k)

	## How a row context `row`, nested in `outer`, gives its key of type `k`
	## to a reader: the answer of the `row_key` method a [Row] and a
	## [ViewRow] have, and nothing else does. A function that must run
	## directly in a row asks for it, as `Selection.select` and `lift_row` do:
	## `where [row.row_key : () -> Engine.KeyReach(row, outer, k)]`. It is
	## opaque: only the engine builds one.
	KeyReach(row, outer, k) : Core.KeyReach(row, outer, k)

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
	Signal(ctx, a) : SignalCore.Value(ctx, a)

	## An event handler usable in context `ctx`: what an event writes, given
	## a payload of type `p`. An attach function chooses the payload kind, so
	## text and received files use the same reducers, decisions and composition. Make one with the [State] methods for local state, or
	## with `handle` for the store's cells, and attach it with `on`,
	## `on_click` or an `Html` control. A handler runs once per event, in the
	## turn that delivers it.
	HandlerOf(ctx, p) : HandlerCore.HandlerOf(ctx, p)

	## Text events use the generic handler family with a text payload.
	Handler(ctx) : HandlerOf(ctx, Str)

	## An awaited request with typed success and failure. Return asks from an
	## effect plan, and map their answers when the plan mixes different requests.
	## `sent` exposes the original request for pure request/answer tests.
	Ask(output, error) : Core.Ask(output, error)

	## A non-zero duration in milliseconds (1 to 4,294,967,295 ms). Numeric
	## literals check this while compiling, so `Ms(0)` and `Engine.interval(0)`
	## are compile errors; computed durations enter through `from_u32`.
	Milliseconds :: U32.{

		## Check a numeric literal while compiling: 1 to 4,294,967,295 ms.
		from_numeral : Numeral -> Try(Milliseconds, [InvalidNumeral(Str)])
		from_numeral = |numeral| {
			value = U32.from_numeral(numeral)?
			if (value == 0) Err(InvalidNumeral("Milliseconds must be at least 1; a timeout of Ms(0) is invalid (write Unlimited for none) and an interval period cannot be 0")) else Ok(Milliseconds.(value))
		}

		## Check a computed duration in milliseconds, refusing 0.
		from_u32 : U32 -> Try(Milliseconds, [Zero])
		from_u32 = |ms| if (ms == 0) Err(Zero) else Ok(Milliseconds.(ms))

		## The positive millisecond count as a plain `U32`.
		to_u32 : Milliseconds -> U32
		to_u32 = |Milliseconds.(ms)| ms

		## Structural equality on the millisecond count.
		is_eq : _
	}

	## Issue a command, which has no result, alongside a plan's typed asks.
	command : Command -> Ask(output, error)
	command = Core.command

	## Queue a follow-up in this turn, answered with an empty value.
	again : {} -> Ask({}, error)
	again = Core.again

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
	State(ctx, s) :: { s : Core.State(ctx, s) }.{

		## The state's current value.
		signal : State(ctx, s) -> Signal(ctx, s)
		signal = |{ s }| SignalCore.varying(s.signal())

		## A handler that replaces the state with `f` of it, ignoring the event's
		## payload.
		update : State(ctx, s), (s -> s) -> HandlerOf(ctx, p)
		update = |{ s }, f| HandlerCore.wrap(s.update(f))

		## A handler whose reducer also receives `v`, read in the handler's context
		## when the event fires (typically the row key or a row field), so a row's
		## handler needs no captured row.
		update_by : State(ctx, s), Signal(ctx, b), (s, b -> s) -> HandlerOf(ctx, p)
		update_by = |{ s }, b, f| HandlerCore.wrap(s.update_by(core_signal(b), f))

		## An effect site's [Reaction] that writes this state: the reducer receives
		## the value the request was issued for and its [Result]. If the state has been
		## disposed by the time a reparented result arrives, the write is skipped and
		## counted (`skipped`).
		on_result : State(ctx, s), (s, a, result -> s) -> Reaction(ctx, a, result)
		on_result = |{ s }, f| s.on_result(f)

		## Reduce progress in an ordinary turn; retired local writes are skipped.
		on_progress : State(ctx, s), (s, a, Transfer -> s) -> ProgressReaction(ctx, a)
		on_progress = |{ s }, f| s.on_progress(f)

		## A handler whose reducer receives its typed payload: text, received
		## file handles, or another kind chosen by its attach function.
		set_value : State(ctx, s), (s, p -> s) -> HandlerOf(ctx, p)
		set_value = |{ s }, f| HandlerCore.wrap(s.set_value(f))

		## A handler whose reducer receives both `v`, read when the event fires, and
		## the event's payload.
		set_value_by : State(ctx, s), Signal(ctx, b), (s, b, p -> s) -> HandlerOf(ctx, p)
		set_value_by = |{ s }, b, f| HandlerCore.wrap(s.set_value_by(core_signal(b), f))

		## Use state from the enclosing context inside a `state` or `derive`
		## body nested in it.
		lift : State(ctx, s) -> State(In(ctx, t), s)
		lift = |{ s }| { s: s.lift() }

		## Use state from the enclosing context inside the row template of
		## an `each` or a `table_view` nested in it.
		lift_row : State(ctx, s) -> State(row, s)
			where [row.row_key : () -> KeyReach(row, ctx, k)]
		lift_row = |{ s }| { s: s.lift_row() }

	}

	## What each drawn row of an `each` or a `table_view` sees as a
	## function of its key, read in the row with `select`. A selection
	## knows which keys a change concerns, so a change re-evaluates only the
	## drawn rows of those keys instead of every row. Make one with `keyed`
	## (one selected key), `keyed_maybe` (one key or none) or `keyed_table`
	## (a table cell: a set of keys, or state that belongs to a key).
	Selection(outer, k, v) :: { s : Core.Selection(outer, k, v) }.{

		## What this row sees of the selection, as a function of the row's
		## key: an `each` row's text key, a `table_view` row's table key. It
		## compiles only directly in a row whose key has the selection's
		## key type; a value made from it and lifted into a `state` in the
		## row is an ordinary reading there, evaluated on every change.
		select : Selection(outer, k, v) -> Signal(row, v)
			where [row.row_key : () -> KeyReach(row, outer, k)]
		select = |{ s }| SignalCore.varying(s.select())

		## Use a selection from the enclosing context inside a `state` or
		## `derive` body nested in it, for the rows of a site there.
		lift : Selection(ctx, k, v) -> Selection(In(ctx, t), k, v)
		lift = |{ s }| { s: s.lift() }

		## Use a selection from the enclosing context inside a row nested
		## in it, for the rows of an `each` or a `table_view` in that row.
		lift_row : Selection(ctx, k, v) -> Selection(row, k, v)
			where [row.row_key : () -> KeyReach(row, ctx, j)]
		lift_row = |{ s }| { s: s.lift_row() }
	}

	## `keyed(selected, yes, no)`: rows whose key equals `selected` see `yes`, all
	## others `no`. Read through `select`, a change of `selected`
	## re-evaluates exactly the previously and the newly selected rows instead of
	## every row.
	keyed : Signal(ctx, k), v, v -> Selection(ctx, k, v)
		where [k.is_eq : k, k -> Bool]
	keyed = |sel, yes, no| { s: Core.keyed(core_signal(sel), yes, no) }

	## `keyed_maybe(selected, yes, no)`: as `keyed`, for a selection that may
	## name no row (`Unselected`), such as a focused row of a table whose keys
	## are numbers with no spare value. A change re-evaluates at most the row
	## it leaves and the row it selects.
	keyed_maybe : Signal(ctx, [Selected(k), Unselected]), v, v -> Selection(ctx, k, v)
		where [k.is_eq : k, k -> Bool]
	keyed_maybe = |sel, yes, no| { s: Core.keyed_maybe(core_signal(sel), yes, no) }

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
	keyed_table = |{ c }, see| { s: Core.keyed_table(inner_cell(c), see) }

	## The current row of an `each` template. The template runs once per `each`
	## site, not once per row, so it reads the row through these accessors rather
	## than receiving a row value.
	RowRef(outer, item) :: { r : Core.RowRef(outer, item) }.{

		## The row's key. It is fixed for the row's lifetime, so it never triggers a refresh.
		key : RowRef(outer, item) -> Signal(Row(outer, item), Str)
		key = |{ r }| SignalCore.varying(r.key())

		## A projection of the row's item. It is re-evaluated only for rows whose new
		## item differs from the old one.
		field : RowRef(outer, item), (item -> a) -> Signal(Row(outer, item), a)
		field = |{ r }, f| SignalCore.varying(r.field(f))

		## The row's whole item, for a handler or a reaction that takes it
		## as its reading (`Engine.handle_by(row.item(), ..)`). Like `field`,
		## it is re-evaluated only for rows whose new item differs from the
		## old one; a hole that shows one part of the item reads that part
		## with `field`.
		item : RowRef(outer, item) -> Signal(Row(outer, item), item)
		item = |{ r }| SignalCore.varying(r.item())

		## What this row sees of a [Selection] of text keys: the same as
		## `selection.select()`, which also reads a `table_view` row.
		select : RowRef(outer, item), Selection(outer, Str, v) -> Signal(Row(outer, item), v)
		select = |_, selection| selection.select()
	}

	## An attribute, event listener or focus reference on an element, in context
	## `ctx`. Make one with `attr`, `attr_s`, `attr_presence`, `class`,
	## `class_s`, `test_id`,
	## `test_id_s`, `on`, `on_click`, `ref` or `ref_s`.
	Attr(ctx) : Core.Attr(ctx)

	## A piece of UI in context `ctx`: an element, a text node or a dynamic site
	## (`state`, `derive`, `resource`, `when`, `switch`, `remount_on`, `each`,
	## `table_view` or an effect site).
	## An `Elem` is a description; the engine mounts it once and afterwards updates
	## only what reads a state or cell the turn wrote.
	Elem(ctx) : Core.Elem(ctx)

	## `state(init, body)` holds local state, starting at `init`, for the elements
	## `body` builds. There is one instance per mount of the site (so one per row
	## inside an `each` row) and it lives as long as the enclosing scope: it is
	## dropped when its branch or row is disposed, and starts again at
	## `init` if remounted. Values from the enclosing context enter `body` with
	## `lift`. Contexts nest without limit: past 64 nested states or derived
	## signals on one path a
	## write can cost a few extra evaluations, which equality pruning discards.
	state : s, (State(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
	state = |init, body| Core.state(init, |s| body({ s: s }))

	## A list of items whose text keys are unique by construction, for `each`
	## and `Html.select`. Build one from outside data with `Rows.from_list`
	## (which answers `DuplicateKey(key)` rather than poisoning), keep the first
	## item of each key with `Rows.distinct`, or key by 0-based position with
	## `Rows.by_position`. Draw a part of a page with `Rows.slice`, which keeps
	## the keys and costs the same for a page of any size, add rows from
	## elsewhere with `Rows.union`, and read the keys with `Rows.keys`.
	Rows(item) : Core.Rows(item)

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
	each = |rows, template| Core.each(core_signal(rows), |r| template({ r: r }))

	## `when(cond, yes, no)` builds only the branch `cond` selects, and rebuilds it
	## when `cond` changes, disposing the old branch with everything it owns.
	## Because the unselected branch is never built, recursive UI can be expressed
	## directly.
	when : Signal(ctx, Bool), (() -> Elem(ctx)), (() -> Elem(ctx)) -> Elem(ctx)
	when = |cond, yes, no| Core.when(core_signal(cond), yes, no)

	## `switch(sel, cases, body)` builds `body(k)` for the current value `k` of
	## `sel`, and rebuilds it when `sel` changes to a different case. `cases` lists
	## every value `sel` can take, so the site listens to everything any branch
	## could read; a value outside `cases` is a contract error.
	switch : Signal(ctx, k), List(k), (k -> Elem(ctx)) -> Elem(ctx)
		where [k.is_eq : k, k -> Bool]
	switch = |sel, cases, body| Core.switch(core_signal(sel), cases, body)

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
	remount_on = |key, body| Core.remount_on(core_signal(key), body)

	## `derive(input, body)` evaluates `input` once per change of what it
	## reads and gives `body` the result as a new signal. Readers inside `body` that
	## read only the derived value do no work while it is equal to the previous
	## result, so use `derive` for a value that is expensive or read in many
	## places. Values from the enclosing context enter `body` with `lift`.
	derive : Signal(ctx, a), (Signal(In(ctx, a), a) -> Elem(In(ctx, a))) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	derive = |input, body| Core.derive(core_signal(input), |v| body(SignalCore.varying(v)))

	## Opaque service data produced by a typed platform request.
	ServiceRequest : Services.Request

	## An unawaited operation produced by a typed platform command.
	ServiceCommand : Services.Command

	## An opaque platform result delivered to the request's reader.
	ServiceResult : Services.Result

	## A platform service, a same-turn follow-up or an engine command.
	Request : [
		ServiceRequest(ServiceRequest),
		ServiceCommand(ServiceCommand),

		Self,

		## Animate the complete host-call batch with unique types in first-issue order.
		## Mount and its follow-ups are ignored; an unavailable browser API applies
		## the batch immediately. This command has no result or in-flight slot.
		ViewTransition(List(Str)),
		Focus(Str),
		Blur(Str),
		SelectText(Str),
		ApplyValue(Str),
		FocusInPlace(Str),
		ScrollIntoView(Str, { block : Align, inline : Align, behavior : ScrollBehavior }),
		ScrollTo(Str, { top : Edge, left : Edge, behavior : ScrollBehavior }),

	]

	## A request that is emitted and forgotten: the commands of [Request],
	## and nothing that awaits a result. It is what the plan of an
	## `on_cleanup` returns, where a request that awaits a result would
	## outlive the scope that asked for it: this type has no such tag, so a
	## cleanup that asks for one does not compile.
	##
	## A command has the same operands in [Request].
	Command : [
		ServiceCommand(ServiceCommand),

		## Animate the complete host-call batch with unique types in first-issue order.
		## Mount and its follow-ups are ignored; an unavailable browser API applies
		## the batch immediately. This command has no result or in-flight slot.
		ViewTransition(List(Str)),
		Focus(Str),
		Blur(Str),
		SelectText(Str),
		ApplyValue(Str),
		FocusInPlace(Str),
		ScrollIntoView(Str, { block : Align, inline : Align, behavior : ScrollBehavior }),
		ScrollTo(Str, { top : Edge, left : Edge, behavior : ScrollBehavior }),
	]

	## An opaque service outcome, a follow-up answer or an admission refusal.
	Result : [ServiceResult(ServiceResult), Now, Refused]

	## What an effect site does with a result: what it writes, given the value
	## the request was issued for and its typed result. Make one with `State.on_result`
	## for local state or with `react` for the store's cells, or use `ignore`.
	## `first.also(second)` runs both on one result, in order, as one atomic
	## transition, the second seeing the first's writes, like `Handler.also`.
	## `with_progress(props, handler)` attaches a separate sampled transfer
	## reaction to this site’s requests that support progress. The handler
	## receives the original issued-for item; a report keeps its request live.
	## Composing attached reactions with `also` runs their progress writes in
	## operand order, atomically, at the smaller requested interval. Calling
	## `with_progress` again replaces the resulting attachment.
	Reaction(ctx, a, result) : Core.Reaction(ctx, a, result)

	## A sampled count from one transfer, with a truthful known or unknown total.
	Transfer : Core.Transfer

	## A progress handler receives the original issued-for item and sampled counts.
	ProgressReaction(ctx, a) : Core.ProgressReaction(ctx, a)

	## The requested sampling interval, with a 16 ms minimum.
	ProgressProps : Core.ProgressProps

	## Turn a sampled count into a pure decision over store cells.
	react_progress : (a, Transfer -> List(Write(st))) -> ProgressReaction(ctx, a)
		where [ctx.store : () -> Reach(ctx, st)]
	react_progress = Core.store_progress

	## A reaction that discards every result, for sites that only issue commands.
	ignore : {} -> Reaction(ctx, a, result)
	ignore = |_| Core.ignore({})

	## `on_cleanup(name, v, plan)` runs `plan` on `v`, read in the scope's last
	## environment, when the scope this site is mounted in is disposed, and issues
	## the commands in the disposing turn. A plan returns [Command]s: a request that awaits
	## a result would outlive its owner, and the type has none, so the compiler
	## rejects it. Each run is counted by `name`. The site renders nothing and
	## reads nothing while it is live.
	on_cleanup : Str, Signal(ctx, a), (a -> List(Command)) -> Elem(ctx)
	on_cleanup = |name, v, plan| Core.on_cleanup(name, core_signal(v), plan)

	## A cleanup site that issues nothing and only counts its runs under `name`.
	cleanup : Str -> Elem(ctx)
	cleanup = |name| Core.cleanup(name)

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
	watch = |v, plan, reaction| Core.watch(core_signal(v), plan, reaction)

	## Keep every request while accepting only the latest issuing step's results.
	## Older results and progress still count as delivered to the site, but run
	## neither their retained reader nor their reaction. After disposal, a kept
	## request must also still match this signal in its surviving ancestor.
	## A changed value with an empty plan invalidates the older step too.
	## Subscriptions and requests that are answered in parts are a contract error
	## here; use watch_latest to stop them.
	keep_current : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	keep_current = |value, plan, reaction| Core.keep_current(core_signal(value), plan, reaction)

	## Like `watch`, but issues only when `v` changes after mount, never for its
	## initial value.
	watch_changes : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	watch_changes = |v, plan, reaction| Core.watch_changes(core_signal(v), plan, reaction)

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
	watch_latest = |v, plan, reaction| Core.watch_latest(core_signal(v), plan, reaction)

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
	resource = |input, cfg, body| Core.resource(core_signal(input), cfg, |v| body(SignalCore.varying(v)))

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
	Remote(output, error) : Core.Remote(output, error)

	## One job of a gathered question: `Working`, `Answered(output)` or
	## `Failed(error)`.
	JobState(output, error) : Core.JobState(output, error)

	## What a `gather` resource holds: `jobs`, the current question's jobs in
	## input order, each shown as it settles, and `all`, the whole list as a
	## [Remote]: `Pending` while any job works, `Answered(outputs)` in input
	## order once every job has answered, `Failed(error)` (the first in
	## input order) once none works and one failed, and the previous
	## question's answer meanwhile. `working` counts the jobs that have yet
	## to answer.
	Gathered(output, error) : Core.Gathered(output, error)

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
	gather = |ask, inputs, body| Core.gather(ask, core_signal(inputs), |v| body(SignalCore.varying(v)))

	## An outbox as context `ctx` sees it: what a handler posts for its
	## sender to send. `outbox` makes a local one, and `OutboxCell.outbox` gives one of
	## the store.
	##
	## It names its sender and holds no posts, so a copy of it in a state below the
	## sender loses none. A turn may post several times, and to several outboxes,
	## and all its posts are sent when it ends.
	Outbox(ctx, a) :: { o : Core.Outbox(ctx, a) }.{

		## A handler that posts `item`. Join it with `also` to one that changes a
		## state: `draft.update(|_| "").also(saving.post({}))`.
		post : Outbox(ctx, a), a -> HandlerOf(ctx, p)
		post = |{ o }, item| HandlerCore.wrap(o.post(item))

		## A handler that posts each item of `items(value, payload)`: `value` is read
		## when the event fires, and the payload is the event's. An empty list posts
		## nothing. After another handler (`also`), the reading is taken when that one
		## has written.
		post_by : Outbox(ctx, a), Signal(ctx, b), (b, p -> List(a)) -> HandlerOf(ctx, p)
		post_by = |{ o }, reading, items| HandlerCore.wrap(o.post_by(core_signal(reading), items))

		## A [Reaction] that posts each item of `items(value, result)`, given the
		## value that the request was issued for and its result.
		on_result : Outbox(ctx, a), (b, result -> List(a)) -> Reaction(ctx, b, result)
		on_result = |{ o }, items| o.on_result(items)

		## Use an outbox from the enclosing context inside a `state`, a `derive` or
		## an `outbox` nested in it.
		lift : Outbox(ctx, a) -> Outbox(In(ctx, t), a)
		lift = |{ o }| { o: o.lift() }

		## Use an outbox from the enclosing context inside a row nested in it.
		lift_row : Outbox(ctx, a) -> Outbox(row, a)
			where [row.row_key : () -> KeyReach(row, ctx, k)]
		lift_row = |{ o }| { o: o.lift_row() }
	}

	## What the layer of an `outbox` holds, as `In(ctx, Engine.Posts(item))` names it.
	## Nothing in an app reads it.
	Posts(a) : Core.Posts(a)

	## What sends the posts of an outbox: `on_post` or `on_post_by`.
	Sender(ctx, a) :: { s : Core.Sender(ctx, a) }.{

		## The same sender, started afresh when `key` changes. What it has sent
		## then has the fate of a request whose site goes away: a request that would
		## have been stopped with its part of the page is stopped, and one that is
		## kept is answered.
		restarted_by : Sender(ctx, a), Signal(ctx, k) -> Sender(ctx, a)
			where [k.is_eq : k, k -> Bool]
		restarted_by = |{ s }, key| { s: s.restarted_by(core_signal(key)) }
	}

	## The sender of one outbox of the store, for `Store.sending`.
	StoreSender(st) : Core.StoreSender(st)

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
	outbox = |{ s }, body| Core.outbox(s, |o| body({ o: o }))

	## An outbox of the store: post with `cells.saving.post(item)`, a [Write] in the
	## list that a decision returns, next to the writes that change the cells.
	OutboxCell(st, a) : EngineOutboxCell(st, a)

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
	outbox_cell = |_| { d: Core.outbox_cell({}).map(|o| { o: o }) }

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
	on_post = |plan, reaction| { s: Core.on_post(plan, reaction) }

	## `on_post` whose plan is also given a reading, taken only when a post is sent.
	## The site and its requests keep the small item, not the reading; the reaction
	## receives that same posted item.
	on_post_by : Signal(ctx, reading), (reading, item -> List(Ask(output, error))), Reaction(ctx, item, Try(output, error)) -> Sender(ctx, item)
	on_post_by = |reading, plan, reaction| { s: Core.on_post_by(core_signal(reading), plan, reaction) }

	## Keep the browser's leave warning while any live guard reads True.
	## This site renders nothing, takes no in-flight slot and settles once per turn.
	guard_leave : Signal(ctx, Bool) -> Elem(ctx)
	guard_leave = |value| Core.guard_leave(core_signal(value))

	## Text from the native paste event, or a refusal at the deployment's bound.
	Paste : Core.Paste

	## Deliver a checkbox’s or radio’s Boolean checked state on change.
	on_checked : HandlerOf(ctx, Bool) -> Attr(ctx)
	on_checked = |handler| Core.on_checked(HandlerCore.unwrap(handler))

	## Attach text paste through the typed payload codec, preventing its default.
	on_paste_text : HandlerOf(ctx, Paste) -> Attr(ctx)
	on_paste_text = |handler| Core.on_paste_text(HandlerCore.unwrap(handler))

	## A signal that never changes. It reads no state or cell, so it triggers no refresh.
	const : a -> Signal(ctx, a)
	const = |value| SignalCore.fixed(value)

	## Build an element from a checked tag, attributes and children. `Html`
	## offers typed helpers for common elements and controls.
	element : Tag, List(Attr(ctx)), List(Elem(ctx)) -> Elem(ctx)
	element = |tag, attrs, kids| Core.element_named(tag, attrs, kids)

	## Follow scroll offsets through the report queue, keeping the newest
	## value before the next frame rather than dispatching every native event.
	on_scroll : HandlerOf(ctx, Layout.Scroll) -> Attr(ctx)
	on_scroll = |handler| Core.on_scroll(HandlerCore.unwrap(handler))

	## Observe the content box until the declaring element's scope is disposed.
	on_size : HandlerOf(ctx, Layout.Size) -> Attr(ctx)
	on_size = |handler| Core.on_size(HandlerCore.unwrap(handler))

	## Visibility's optional one-screen-ahead observation.
	SeenProps : Core.SeenProps

	## Report intersection changes through the ordinary typed handler family.
	on_seen : SeenProps, HandlerOf(ctx, Layout.Seen) -> Attr(ctx)
	on_seen = |props, handler| Core.on_seen(props, HandlerCore.unwrap(handler))

	## A dialog controlled by a signal: the record form of Html.dialog. It is
	## shown while open is true. Closing it sends False to on_close; the app
	## writes the state that open reads. Content lives while the dialog is open.
	dialog_element : { label : Str, open : Signal(ctx, Bool), on_close : HandlerOf(ctx, Bool), modal : [Modal, NonModal], attrs : List(Attr(ctx)), children : List(Elem(ctx)) } -> Elem(ctx)
	dialog_element = |props| Core.controlled_dialog({ label: props.label, open: core_signal(props.open), on_close: HandlerCore.unwrap(props.on_close), modal: props.modal, attrs: props.attrs, children: props.children })

	## A popover controlled by a signal: the record form of Html.popover.
	## Browser dismissal sends False to on_toggle so the app can change the
	## state read by open. Content lives while the popover is open.
	popover_element : { label : Str, open : Signal(ctx, Bool), on_toggle : HandlerOf(ctx, Bool), dismiss : [Auto, Manual], attrs : List(Attr(ctx)), children : List(Elem(ctx)) } -> Elem(ctx)
	popover_element = |props| Core.controlled_popover({ label: props.label, open: core_signal(props.open), on_toggle: HandlerCore.unwrap(props.on_toggle), dismiss: props.dismiss, attrs: props.attrs, children: props.children })

	## A static text node.
	text : Str -> Elem(ctx)
	text = |s| Core.text(s)

	## A text node whose content follows a value; the DOM is written only when
	## the text changes.
	text_s : Signal(ctx, Str) -> Elem(ctx)
	text_s = |signal| match SignalCore.representation(signal) {
		Constant(value) => Core.text(value)
		Reading(value) => Core.text_s(value)
	}

	## Set literal attribute text, including empty and "false" text as present.
	## Typed Html helpers decide absence upstream. Use a property builder for
	## names a control claims.
	attr : AttrName, Str -> Attr(ctx)
	attr = |name, value| Core.attr_named(name, value)

	## Follow a signal with an attribute, writing only when it changes. An
	## empty string or "false" keeps any attribute present. Names claimed by
	## an element property are rejected on that property's elements; use
	## `prop_s` for live control state.
	attr_s : AttrName, Signal(ctx, Str) -> Attr(ctx)
	attr_s = |name, signal| match SignalCore.representation(signal) {
		Constant(value) => Core.attr_named(name, value)
		Reading(value) => Core.attr_named_s(name, value)
	}

	## A text that the user edits in a control the host draws, such as a native
	## field, with the event that reports an edit. The control already shows an
	## edit when the event arrives. When the handler stores the text as it was
	## typed, nothing is sent back. When it stores another text, or refuses the
	## edit and leaves the old one in place, the attribute is sent once, after
	## the handler:
	##
	## ```
	## Engine.element(
	##     "ui-text-field",
	##     [Engine.attr_edited({ name: "value", value: name.signal(), event: "input", shown: |sent| sent, on_edit: name.set_value(|_, typed| typed.trim_start()) })],
	##     [],
	## )
	## ```
	##
	## `shown` gives the text the control shows, from the text its event
	## carries, for a control that sends more than its text. It must give that
	## text exactly. The engine compares it with the app's, whole, so a `shown`
	## that trims a text the app trims too makes the two equal: nothing is
	## sent, and the control keeps the spaces the user typed.
	##
	## With [attr_s] and [on] apart, every edit is sent back in full, and a
	## refused one sends nothing.
	##
	## It is for a platform's own controls, and the platform must name the
	## attribute and the event that belong together: the engine can't tell
	## that a control shows its `value` and reports it as `input`. The host
	## has duties too, which engine/design.md, "Edited attributes", states.
	attr_edited : { name : AttrName, value : Signal(ctx, Str), event : EventType, shown : (Str -> Str), on_edit : Handler(ctx) } -> Attr(ctx)
	attr_edited = |{ name, value, event, shown, on_edit }| Core.attr_edited({ name, value: core_signal(value), event: event.text(), shown, on_edit: HandlerCore.unwrap(on_edit) })

	## Follow explicit presence: empty and "false" text remain present, and
	## `Absent` alone removes an attribute. Typed Html helpers choose absence
	## upstream. As with `attr_s`,
	## names claimed by a property must use that property's builder instead.
	attr_presence : AttrName, Signal(ctx, [Absent, Present(Str)]) -> Attr(ctx)
	attr_presence = |name, signal| Core.attr_named_presence(name, core_signal(signal))

	## A static `class` attribute.
	class : Str -> Attr(ctx)
	class = |c| Core.class(c)

	## A `class` attribute that follows a value.
	class_s : Signal(ctx, Str) -> Attr(ctx)
	class_s = |signal| match SignalCore.representation(signal) {
		Constant(value) => Core.class(value)
		Reading(value) => Core.class_s(value)
	}

	## A static `data-testid` attribute, for spec locators.
	test_id : Str -> Attr(ctx)
	test_id = |id| Core.test_id(id)

	## A `data-testid` attribute that follows a value.
	test_id_s : Signal(ctx, Str) -> Attr(ctx)
	test_id_s = |signal| match SignalCore.representation(signal) {
		Constant(value) => Core.test_id(value)
		Reading(value) => Core.test_id_s(value)
	}

	## Listen for an event's text payload by its bare event name. Custom names
	## may contain a colon. An `EventType` never ends in a retired policy or
	## files suffix and is never `keydown` or `keyup`: use `on_with` for
	## policies, `on_files` for file handles and `on_key` for keys.
	on : EventType, Handler(ctx) -> Attr(ctx)
	on = |ev, handler| Core.on(ev.text(), HandlerCore.unwrap(handler))

	## Browser policies fixed at declaration: prevention and stopping a
	## bubbling event before it reaches listeners outside the mount.
	Policy : Core.Policy

	## Facts captured for one click: ctrl, alt, shift, meta, and link as NoLink
	## or Link({ href, target, download }). Text is authored, never URL-resolved.
	Click : Core.Click

	## A pointer's state when the browser dispatches it. `at` is the nearest
	## declared zone under the pointer, independently of capture; its x and y
	## are fractions from 0 to 10000. `Outside` means there is no usable zone.
	Pointer : Core.Pointer

	## Listen for text with policies whose fields the compiler checks.
	## `prevent` prevents the default; `stop` keeps a bubbling event from
	## listeners outside this mount. On a non-bubbling event `stop` does nothing,
	## so the target's own browser listeners still run.
	on_with : EventType, Policy, Handler(ctx) -> Attr(ctx)
	on_with = |event, policy, handler| Core.on_with(event.text(), policy, HandlerCore.unwrap(handler))

	## Receive a typed pointer press, move, release or cancellation. Ordinary
	## moves remain separate occurrences, suitable for drawing a stroke.
	on_pointer : [Down, Move, Up, Cancel], HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer = |event, handler| Core.on_pointer(event, HandlerCore.unwrap(handler))

	## Receive pointerdown and ask its declaring element to capture that
	## pointer before the event can wait. A refused capture still dispatches.
	on_pointer_capture : HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer_capture = |handler| Core.on_pointer_capture(HandlerCore.unwrap(handler))

	## Receive the newest waiting pointermove per pointer at the frame. An
	## occurrence such as pointerup drains its earlier waiting move first.
	on_pointer_paced : HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer_paced = |handler| Core.on_pointer_paced(HandlerCore.unwrap(handler))

	## A browser key and the chord the rendered keymap heard.
	Key : Core.Key

	## A key with exact modifiers; compare it with Key.heard.
	Chord : Core.Chord

	## An ordered filter and per-chord browser default policy.
	Keymap : Core.Keymap

	## Evidence that a declaration is outside every row lifetime.
	OutsideRows(ctx) : Core.OutsideRows(ctx)

	## The required rendered map with a key phase and propagation policy.
	KeyProps(ctx) := { keymap : Signal(ctx, Keymap), on : [Down, Up] ?? Down, stop : Bool ?? False }

	## A document shortcut's required rendered map, phase and stop policy.
	DocumentKeyProps(ctx) := { keymap : Signal(ctx, Keymap), on : [Down, Up] ?? Down, stop : Bool ?? False }

	## Receive only keys the rendered map hears; other keys pass to ancestors.
	on_key : KeyProps(ctx), HandlerOf(ctx, Key) -> Attr(ctx)
	on_key = |props, handler| Core.on_key({ keymap: core_signal(props.keymap), on: props.on, stop: props.stop }, HandlerCore.unwrap(handler))

	## Hear document keys after this mount's element handlers. A declaration
	## cannot sit under a row, and the most recently mounted matching one wins.
	on_document_key : DocumentKeyProps(ctx), HandlerOf(ctx, Key) -> Attr(ctx)
		where [ctx.outside_rows : () -> OutsideRows(ctx)]
	on_document_key = |props, handler| Core.on_document_key({ keymap: core_signal(props.keymap), on: props.on, stop: props.stop }, HandlerCore.unwrap(handler))

	## A typed row of the platform's closed element-property vocabulary.
	Prop(a) :: { p : Core.Prop(a) }.{

		## Live text on an input, textarea, select or option, mirrored as its
		## value attribute. Text controls keep a focused or composing draft until
		## blur. Applying this row to a file input is a contract error.
		value : Prop(Str)
		value = { p: Core.Prop.value }

		## An input's checked state, set from a boolean and mirrored as its
		## checked attribute. Other elements cannot declare this property.
		checked : Prop(Bool)
		checked = { p: Core.Prop.checked }

		## Mark any element as a pointer zone. The hit test hands this text
		## back to the app without interpreting it; empty text disables the zone.
		pointer_zone : Prop(Str)
		pointer_zone = { p: Core.Prop.pointer_zone }
	}

	## Set an element property from a row that fixes its value type. A property
	## on an unsupported element, a duplicate declaration, or an ordinary
	## attribute with a name the row claims is a contract error at mount.
	prop : Prop(a), a -> Attr(ctx)
	prop = |{ p }, value| Core.prop(p, value)

	## Follow a signal with a property, writing only when its value changes.
	prop_s : Prop(a), Signal(ctx, a) -> Attr(ctx)
	prop_s = |{ p }, signal| match SignalCore.representation(signal) {
		Constant(value) => Core.prop(p, value)
		Reading(value) => Core.prop_s(p, value)
	}

	## Where the browser aligns a target within its scrolling ancestors.
	Align : [Start, Center, End, Nearest]

	## One axis of an explicit scroll; End is resolved by the browser.
	Edge : [Keep, Start, End, Px(U32)]

	## Whether a scroll uses CSS behavior, moves instantly or animates.
	ScrollBehavior : [Auto, Instant, Smooth]

	## Scroll alignment with nearest-edge behavior unless the caller chooses otherwise.
	ScrollProps := { block : Align ?? Nearest, inline : Align ?? Nearest, behavior : ScrollBehavior ?? Auto }

	## Scroll a named element after the batch; a missing name counts as stale.
	## Its narrow tag also fits a cleanup plan.
	scroll_into_view : Str, ScrollProps -> [ScrollIntoView(Str, { block : Align, inline : Align, behavior : ScrollBehavior })]
	scroll_into_view = |name, props| ScrollIntoView(name, { block: props.block, inline: props.inline, behavior: props.behavior })

	## Name this element as a focus reference for `Focus`, `Blur` and `SelectText`
	## requests, so the app never handles engine node ids. Names are unique
	## among live elements and released with the element. An empty name names
	## nothing. Use `ref_s` when the name depends on a signal or row key.
	ref : Str -> Attr(ctx)
	ref = |name| Core.ref(name)

	## Name this element from a signal, including a row key. An empty name
	## registers nothing; two live elements with one name are a contract error
	## checked at the end of the turn. Changing a name emits no DOM command.
	ref_s : Signal(ctx, Str) -> Attr(ctx)
	ref_s = |signal| match SignalCore.representation(signal) {
		Constant(value) => Core.ref(value)
		Reading(value) => Core.ref_s(value)
	}

	## Receive modifiers and the nearest link's authored destination, target and
	## download presence, captured at dispatch within this mount.
	on_click : HandlerOf(ctx, Click) -> Attr(ctx)
	on_click = |handler| Core.on_click(HandlerCore.unwrap(handler))

	## Receive typed click facts with synchronous prevention and propagation
	## declared here. Roc receives raw destinations and decides app navigation.
	on_click_with : Policy, HandlerOf(ctx, Click) -> Attr(ctx)
	on_click_with = |policy, handler| Core.on_click_with(policy, HandlerCore.unwrap(handler))

	## What the host drives: an app built with `program` or `program_boot`, bound
	## as the app's `main`. The platform mounts it with the boot data and runs one
	## turn per DOM event or effect result. `with_workers` adds the worker
	## tasks its `Work` requests may name:
	## `Engine.program(view).with_workers([count.registration()])` for a
	## `Worker.task` provides registered tasks.
	## The parameter is the type of the plain store the instance holds beside
	## its sites. The platform infers it from `main`; no separate app-level
	## `Store` declaration is required.
	Program(st) : Core.Program(st)

	## Check the default first page while the app compiles. Bind this call as
	## a top-level constant in main.roc: a contract error or crash reached by
	## that mount is then reported at the call. The result is the mount batch's
	## byte length. Remove the constant to stop checking that default page.
	mounts : Program(st) -> U64
	mounts = |app_program| {
		(_, commands, _) = (Core.driver(app_program).init)([])
		commands.len()
	}

	## Internal lowering shared with the platform-facing EngineHost namespace.
	ProgramBuilder := [].{

		## Build a boot-dependent store and view from the platform's checked mount bytes.
		raw_store : Core.MountProps, (List(U8) -> { start : Store(st, h), view : Elem(StoreRoot(st)) }) -> Program(st)
		raw_store = |cfg, build| Core.program_raw(
			cfg,
			|bytes| match build(bytes) {
				{ start, view } => { start: start.s.initial(), view }
			},
		)

		## Build a store and view from the selected entry after checking the platform's startup bytes.
		startup_store : Core.MountProps, Entries(route), { check : List(U8) -> {}, start : route -> Store(st, h), view : route -> Elem(StoreRoot(st)) } -> Program(st)
		startup_store = |cfg, catalogue, { check, start, view }| Core.program_startup_raw(cfg, catalogue, { check, start: |route| start(route).s.initial(), view })
	}

	## A canonical root-relative initial-entry path. Literal and computed path
	## constructors refuse query/fragment facts and spellings needing repair.
	EntryPath : EntryRoutes.Path

	## Declared mount identity and an optional fallback entry path. Defaults
	## describe an HTML div and refuse unknown paths instead of selecting home.
	EntryProps : EntryRoutes.Props

	## An immutable finite route catalogue reused by build enumeration, initial
	## entry selection and typed path lookup. Each mounted app owns fresh state.
	Entries(route) : EntryRoutes.Catalogue(route)

	## Declare concrete initial entries once. Paths and typed routes are unique;
	## a fallback must name a declared path. An invalid constant fails while the
	## catalogue is built. The catalogue holds at most 4096 entries and 65536
	## encoded path bytes, with each path at most 2048 UTF-8 bytes.
	entries : EntryProps, List({ path : EntryPath, route : route }) -> Entries(route)
		where [route.is_eq : route, route -> Bool, route.to_hash : route, Hasher -> Hasher]
	entries = EntryRoutes.make

	## Build a deterministic first frame for every declared entry. The callback
	## receives its fixed route, without live platform facts. Later facts arrive
	## through ordinary effects; generated pages bind the complete initial DOM.
	program_startup : ProgramProps, Entries(route), (route -> Elem(Root)) -> Program({})
	program_startup = |cfg, catalogue, view| Core.program_startup(cfg, catalogue, |_| Core.no_store, view)

	## Start each deterministic route with its own fresh store and scopes. The
	## fixed-route initializer may return an ordinary prepared Store description;
	## it cannot sample the adapter's live mount data or share mounted instance state.
	program_startup_store : ProgramProps, Entries(route), (route -> Store(st, h)), (route -> Elem(StoreRoot(st))) -> Program(st)
	program_startup_store = |cfg, catalogue, initial, view| Core.program_startup(cfg, catalogue, |route| initial(route).s.initial(), view)

	## The [Program] for an app that needs no boot data: mount `view()` with the
	## default in-flight bound of 32.
	program : (() -> Elem(Root)) -> Program({})
	program = |view| Core.program(view)

	## The maximum awaited requests the engine admits at once, default 32.
	ProgramProps : Core.MountProps

	## Start a store without platform initialization data.
	program_store : ProgramProps, (() -> Store(st, h)), (() -> Elem(StoreRoot(st))) -> Program(st)
	program_store = |props, start, view| Core.program_raw(props, |_| { start: start().s.initial(), view: view() })
}

## The public cell aliases this opaque implementation. Keeping it outside
## Engine's namespace separates its method binders from public operations;
## the record and generated lens still have the same single owner.
EngineCell(st, a) :: { c : Core.Cell(st, a) }.{

	## The cell's current value.
	signal : Engine.Cell(st, a) -> Engine.Signal(ctx, a)
		where [ctx.store : () -> Engine.Reach(ctx, st)]
	signal = |{ c }| SignalCore.varying(c.signal())

	## The cell as a [Engine.State] of the context this is called in, for a
	## component that takes a `State(ctx, a)` and should not care whether
	## its state is the app's or its own. A write through that state is
	## a write of the cell.
	state : Engine.Cell(st, a) -> Engine.State(ctx, a)
		where [ctx.store : () -> Engine.Reach(ctx, st)]
	state = |{ c }| { s: c.as_state() }

	## A [Engine.Write] that replaces the cell with `value`, for the list a
	## decision returns (`handle`, `react`). Use it for a value that does
	## not come from the cell itself; to update what the cell holds, use
	## `update`.
	set : Engine.Cell(st, a), a -> Engine.Write(st)
	set = |{ c }, value| c.set(value)

	## A [Engine.Write] that replaces the cell with `f` of it, for the list a
	## decision returns. `f` receives the value uniquely owned, so a
	## large value (a list, a table) is changed in place: `set` of a
	## value built from a reading of the cell would copy it, and so
	## would an `f` that holds such a reading.
	update : Engine.Cell(st, a), (a -> a) -> Engine.Write(st)
	update = |{ c }, f| c.update(f)
}

## The outbox of a store behind the public name, kept out of Engine's namespace
## as a cell is.
EngineOutboxCell(st, a) :: { o : Core.OutboxCell(st, a) }.{

	## A [Engine.Write] that posts `item`, for the list a decision returns
	## (`handle`, `react`).
	post : Engine.OutboxCell(st, a), a -> Engine.Write(st)
	post = |{ o }, item| o.post(item)

	## What sends the posts of this outbox, for the list of `Store.sending`.
	sent_by : Engine.OutboxCell(st, a), Engine.Sender(Engine.StoreRoot(st), a) -> Engine.StoreSender(st)
	sent_by = |{ o }, { s }| o.sent_by(s)

	## The outbox as an [Engine.Outbox] of the context this is called in, for a
	## component that takes an outbox and should not care whether it is the app's
	## or its own.
	outbox : Engine.OutboxCell(st, a) -> Engine.Outbox(ctx, a)
		where [ctx.store : () -> Engine.Reach(ctx, st)]
	outbox = |{ o }| { o: o.as_outbox() }
}

## The cell the engine made, wrapped for the public API.
wrap_cell : Core.Cell(st, a) -> Engine.Cell(st, a)
wrap_cell = |c| { c: c }

## The two cells of a selectable table, wrapped for the public API.
wrap_selectable : Core.Selectable(st, tb, k, v), (tb, k -> Try(U64, [Missing])) -> Engine.Selectable(st, tb, k, v)
wrap_selectable = |{ rows, selection, lets, keys_of, keeps }, serial_in| {
	get = rows.get
	{ rows: wrap_cell(rows), selection: { c: selection, serial_of: |st, key| serial_in(get(st), key) }, rules: { lets, keys_of, keeps } }
}

## Move the public table's representation into the engine; no rows are copied.
## A `match`, not a parameter pattern: inlined into a cell's modifier, a
## pattern left the representation shared until the caller returned, so
## the turn's first write copied every row (compiler behaviour; see
## design.md's compiler limitations).
inner : Engine.Table(k, v) -> TableCore.Table(k, v)
inner = |table| match table {
	{ t } => t
}

## Wrap the uniquely held representation without retaining another reference.
outer : TableCore.Table(k, v) -> Engine.Table(k, v)
outer = |table| { t: table }

## Move the public ordered table's representation into the engine, as
## `inner` does for a table.
ordered_inner : Engine.OrderedTable(k, v) -> OrderedTableCore.OrderedTable(k, v)
ordered_inner = |table| match table {
	{ t } => t
}

## Wrap the uniquely held representation without retaining another reference.
ordered_outer : OrderedTableCore.OrderedTable(k, v) -> Engine.OrderedTable(k, v)
ordered_outer = |table| { t: table }

## Adapt a generated lens for an ordered view, as `inner_cell` does.
ordered_inner_cell : Core.Cell(st, Engine.OrderedTable(k, v)) -> Core.Cell(st, OrderedTableCore.OrderedTable(k, v))
ordered_inner_cell = |c| {
	cell: c.cell,
	get: |st| ordered_inner((c.get)(st)),
	modify: |st, change| (c.modify)(st, |held| ordered_outer(change(ordered_inner(held)))),
	put: |st, next| (c.put)(st, ordered_outer(next)),
}

## Adapt a generated lens for a table view. Each modifier moves the wrapper
## into its representation and back, so a row update retains unique ownership.
inner_cell : Core.Cell(st, Engine.Table(k, v)) -> Core.Cell(st, TableCore.Table(k, v))
inner_cell = |c| {
	cell: c.cell,
	get: |st| inner((c.get)(st)),
	modify: |st, change| (c.modify)(st, |held| outer(change(inner(held)))),
	put: |st, next| (c.put)(st, outer(next)),
}

## A table plan selects rows with `keep` and orders them with `sort`.
expect {
	plan : Engine.QueryPlan(U64, I64, I64)
	plan = { keep: |_key, score| score >= 0.I64, sort: |_key, score| score }
	{ kept: (plan.keep)(1, 2), excluded: (plan.keep)(1, -1), placed: (plan.sort)(9, 2) } == { kept: True, excluded: False, placed: 2 }
}

## The engine's own form of a view's ranges.
core_ranges : Engine.RowRanges(ctx, k, v) -> Core.RowRanges(ctx, k, v)
core_ranges = |ranges| match ranges {
	Unranged => Unranged
	Ranged({ r }) => Ranged(r)
	Selecting({ g }) => Selecting(g)
}

## Convert the public representation only at an engine boundary. Constants
## become readers here, without keeping a second holder beside their value.
core_signal : Engine.Signal(ctx, a) -> Core.Signal(ctx, a)
core_signal = SignalCore.to_core

## Literal and all-fixed interpolation results stay fixed through mapping
## and lifting, without inferring constants from a signal's mask.
expect {
	literal : Engine.Signal(Engine.Root, Str)
	literal = "literal"
	joined : Engine.Signal(Engine.Root, Str)
	joined = "before ${Engine.const("fixed")} after"
	mapped : Engine.Signal(Engine.Row(Engine.In(Engine.Root, {}), Str), Str)
	mapped = literal.map(|text| "${text}!").lift().lift_row()
	actual = match (SignalCore.representation(mapped), SignalCore.representation(joined)) {
		(Constant(a), Constant(b)) => { mapped: a, joined: b }
		_ => { mapped: "varying", joined: "varying" }
	}
	actual == { mapped: "literal!", joined: "before fixed after" }
}

## Numeric interpolation uses one text signal reader and keeps the input's
## declared dependencies; explicit text conversion combines differing types.
expect {
	count : Engine.Signal(U64, U64)
	count = SignalCore.varying({ mask: Sig.bit(0), read: |value| value, sel: NoSel })
	caption : Engine.Signal(U64, Str)
	caption = "count ${count}!"
	mixed : Engine.Signal(U64, Str)
	mixed = "${Engine.const("count")} ${count.to_text_signal()}"
	value = core_signal(caption)
	{ mask: value.mask, text: (value.read)(7), mixed: (core_signal(mixed).read)(7) } == { mask: Sig.bit(0), text: "count 7!", mixed: "count 7" }
}

## map2 keeps a varying row's selection when its other input is truly fixed.
expect {
	row : Engine.Signal(Engine.Row(Core.Root({}), {}), Str)
	row = Engine.keyed(SignalCore.varying({ mask: Sig.bit(3), read: |_| "A", sel: NoSel }), "yes", "no").select()
	joined = row.map2(Engine.const("!"), |seen, ending| "${seen}${ending}")
	value = core_signal(joined)
	selection = match value.sel {
		Sel(mask, _) => mask
		NoSel => Sig.empty
	}
	{ selection, mask: value.mask, text: (value.read)(Row.{ outer: Root.{ store: Box.box({}) }, key: "A", item: {} }) } == { selection: Sig.bit(3), mask: Sig.empty, text: "yes!" }
}

## Fixed text, ordinary attributes and block properties use their existing
## static builders. Static reference and explicit-presence holes still count.
expect {
	page = Engine.element("div", [Engine.attr_s("title", "fixed"), Engine.class_s("fixed"), Engine.test_id_s("fixed"), Engine.ref_s("fixed"), Engine.attr_presence("data-empty", Engine.const(Present("")))], [Engine.text_s("fixed"), Engine.element("input", [Engine.prop_s(Engine.Prop.value, "fixed")], [])])
	mounted = Core.mount(page)
	Core.evals(mounted) == 2 and Core.settled(mounted).is_ok()
}

## Milliseconds accepts 1 through U32 max as literals and through from_u32,
## and refuses 0 from computed U32 values.
expect {
	min_ms : Engine.Milliseconds
	min_ms = 1
	max_ms : Engine.Milliseconds
	max_ms = 4294967295
	{
		min: min_ms.to_u32(),
		max: max_ms.to_u32(),
		zero: Engine.Milliseconds.from_u32(0),
		one: Engine.Milliseconds.from_u32(1),
		top: Engine.Milliseconds.from_u32(4294967295),
		eq: Engine.Milliseconds.from_u32(500) == Ok(500),
	} == {
		min: 1,
		max: 4294967295,
		zero: Err(Zero),
		one: Ok(min_ms),
		top: Ok(max_ms),
		eq: True,
	}
}

## A store that starts with a selection is settled once the page is drawn, and
## the selection keeps the rows that the page starts with: selected by
## `after`, and then given other rows, in either order.
expect {
	store = Engine.store(StartWithRows.StartWithRows, { list: Engine.selectable_table({ rows: numbered([1, 2, 3]), selectable: |key, _| key != 3 }), other: Engine.cell(0.U64) }.Engine.Cells)
	started : { list : SelectableTable(_, U64, U64), other : Cell(_, U64) }
	started = store.cells()
	{ rows, selection, .. } = started.list
	next = numbered([2, 3, 4])
	begun : _, U64 -> Bool
	begun = |start, count| {
		view = Engine.program_store({}, || start, || Engine.element("p", [Engine.attr_s("data-count", selection.len_with_hidden().map(|chosen| "chosen: ${chosen.to_str()}"))], []))
		(page, cmds, _) = (Core.driver(view).init)([])
		Core.settled(page).is_ok() and Str.from_utf8_lossy(cmds).contains("chosen: ${count.to_str()}")
	}
	selected = store.after([selection.select([1, 2, 3])])
	[
		begun(selected, 2),
		begun(selected.with_initial(rows, next), 1),
		begun(store.with_initial(rows, next).after([selection.select([2, 3, 4])]), 2),
		begun(store.with_initial(rows, next), 0),
	]
		== [True, True, True, True]
}

StartWithRows := [StartWithRows]

numbered : List(U64) -> Table(U64, U64)
numbered = |keys| Table.from_list(keys.map(|key| { key, row: key })) ?? Table.empty({})

## Public Engine.HandlerOf.filter_map, filter_map_by and when forward cleanly
## over both constant and varying signals, skipping with zero work on Err/False.
expect {
	view = Engine.state(
		0.U64,
		|count| Engine.element(
			"div",
			[
				Engine.on("fm", count.set_value(|n, add| n + add).filter_map(|text| U64.from_str(text))),
				Engine.on(
					"fmb",
					count.set_value(|n, add| n + add).filter_map_by(
						count.signal(),
						|cur, text| match U64.from_str(text) {
							Ok(v) if v > cur => Ok(v - cur)
							_ => Err(TooSmall)
						},
					),
				),
				Engine.on("never", count.update(|n| n + 1).when(Engine.const(False))),
				Engine.on("gated", count.update(|n| n + 1).when(count.signal().map(|n| n >= 5))),
			],
			[Engine.text_s(count.signal().map(U64.to_str))],
		),
	)
	(m0, _) = Core.take_cmds(Core.mount(view), [])
	fire = |inst, handler, payload| {
		before = Core.evals(inst)
		after = Core.event(inst, 1, handler, payload)
		(clean, cmds) = Core.take_cmds(after, [])
		(clean, Core.evals(clean) - before, cmds.drop_first(1), Core.settled(clean).is_ok())
	}
	(m1, e1, c1, s1) = fire(m0, 0, "nope")
	(m2, e2, c2, s2) = fire(m1, 2, "")
	(m3, e3, c3, s3) = fire(m2, 3, "")
	(m4, e4, c4, s4) = fire(m3, 0, "5")
	(m5, e5, c5, s5) = fire(m4, 1, "4")
	(m6, e6, c6, s6) = fire(m5, 1, "8")
	(_m7, e7, c7, s7) = fire(m6, 3, "")
	{
		skips: (e1, c1.is_empty(), e2, c2.is_empty(), e3, c3.is_empty(), e5, c5.is_empty()),
		accepts: (e4, Str.from_utf8_lossy(c4).ends_with("5"), e6, Str.from_utf8_lossy(c6).ends_with("8"), e7, Str.from_utf8_lossy(c7).ends_with("9")),
		settled: s1 and s2 and s3 and s4 and s5 and s6 and s7,
	} == {
		skips: (0, True, 0, True, 0, True, 0, True),
		accepts: (1, True, 1, True, 1, True),
		settled: True,
	}
}

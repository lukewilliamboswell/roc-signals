+++
title = "Tables and Table Views"
description = "Rows held by key in the store, and a sorted, filtered window of them that follows each write at the cost of the rows written."
weight = 7
template = "page.html"
+++

# Tables and Table Views

A list the user edits is the place where "compare the old value with the new
one" costs most: one changed row would mean looking at every row. So rows
that are edited by key, and anything drawn sorted, filtered or long, are held
in a *table*. Every write to a table names the rows it touches, and a *table view*
draws part of the table from its changes, without ever comparing two lists.

The snippets on this page come from a league table, `www/samples/scores/`.

## A table is a cell

`Engine.table(start)` describes a cell of the store that holds rows by key,
starting at the table `start`:

{{ sample(file="scores/Scores.roc", region="table") }}

- The key is a typed value of your choosing, here a `U64`. A table finds a
  row through the key's own equality and hash, and a key occurs once.
- `Table.from_list(rows)` builds a table, or answers `Err(DuplicateKey(key))`
  naming the first key two rows share. The roster is a top-level constant
  that matches on it and crashes on `Err`: the compiler evaluates a
  top-level constant, so a key written twice in the program's own rows is a
  compile error naming the key, and the running app never meets it.
- A table that starts empty starts at `Table.empty({})`.
- A table has no order of its own. An order the user sees is worked out by a
  table view, from the rows' fields.
- The table is held in an ordinary cell, `Scores.cells.league.players`, read with
  `signal()` and written with `update`, like any other
  ([Shared State](@/docs/shared-state.md)).

The value in the cell is a `Table(k, v)`, from the `Table` module. It
changes only through its own operations, and that is how each write says
which rows it touched:

| Operation | What it writes |
|---|---|
| `table.insert(key, row)` | A row under a new key. A key the table holds leaves it unchanged: read `contains` first when the user must be told |
| `table.put(key, row)` | The row at `key`, inserted or replaced |
| `table.update(key, f)`, `table.replace(key, row)` | The row at `key`. A key the table does not hold leaves it unchanged |
| `table.remove(key)` | Removes the row at `key`. A missing key leaves the table unchanged |
| `table.update_all(f)` | Every row: a whole rewrite |
| `table.get(key)`, `table.contains(key)`, `table.len()` | Nothing: they read |
| `table.fold(start, f)`, `table.to_list()` | Nothing: they read every row, in no particular order. `to_list` gives each row with its key; sort the list before showing or comparing it |

## Draw a table view

A table view draws the rows a query keeps, in the query's order, and of those only
the rows inside a window. `Engine.table_view(table, { query, plan, window },
template)` is its site:

{{ sample(file="scores/Scores.roc", region="board") }}

This board also sets `count`, which can be left out: the view counts the
rows its query keeps into an attribute of the list ([Counting the rows
kept](#counting-the-rows-kept)).

The table view keeps the place of every row the query keeps. When a row is
written, it works out that row's place again and touches only that row on
the page: its text changes, it moves, or it enters or leaves the window.
What a write costs depends on the rows written, not on the size of the table.

### The query is data

`query` is a value the site can compare: the filter and the order the user
chose, the kind of thing a URL or a saved setting holds. `plan` turns it
into a `QueryPlan(k, v, s)`, the two functions a table view needs:

{{ sample(file="scores/Scores.roc", region="plan") }}

`keep` selects rows, and `sort` gives a row's sort value, compared by its
type's `order_relative_to`. Ties where two sort values compare `Same` keep the
order their keys entered the table, so the view's order is total by
construction and two equal sort values never poison. A table has no display
order of its own; it remembers only the order keys entered it, which breaks a
view's ties. Keys need no order of their own.

`Order.asc`, `Order.desc` and `Order.directed(value, descending)` keep both
directions in one type. `Order.pair(first, second)` compares two priorities;
nest pairs for more (for example, to break ties by key instead of entry order).
`Order.utf8(text)` gives identifiers an explicit UTF-8 byte order, with no
allocation during comparison. It is not a reader's language-sensitive order:
uppercase ASCII precedes lowercase, and different normalization forms stay
different. Normalize at input when the app requires it, and give names an
application-defined order when byte order is unsuitable. A nominal sort value
can provide its own `order_relative_to`, just like a number does.

The query is data rather than the functions themselves because functions
cannot be compared: given a record of functions, the site could not tell a
new query from the same one. When the query changes to an unequal value the
table view builds itself again, with a pass over the table.

### The window

`window` is `{ start, count }`: the table view creates rows on the page only for
the `count` rows from position `start` of its order. Scrolling or paging is
a write of the window, and costs the rows that leave and enter. A window
that reaches past the last row draws the rows there are.

`Engine.every_row` is the window that draws every row the query keeps,
however many they come to: `window: Engine.const(Engine.every_row)`. Use it
for a list that is short by nature, such as the cards of a column. A long
list wants a window of its own: with every row drawn, one row that enters,
leaves or moves costs a comparison across all of them.

Here the listing and the window are cells, so buttons change them. Either
could as well be local state or a constant: each is just a `Signal`.

### Following a scrollbar

A fixed-height list can write the same window from a scroll report instead
of a paging button:

{{ sample(file="scores/Scores.roc", region="scroll") }}

The scroller's CSS fixes its height, and every row uses the height the
window calculation assumes. A spacer keeps the full row count's height;
only the drawn rows change with the window. Set `overflow-anchor: none`
and keep the spacer independent of drawn rows, so a window write cannot
move the scrollbar and produce another scroll report. A size report can
also change the window's count as its container grows or shrinks. Both
writes use the ordinary turn and preserve rows kept by the final window.

This model assumes fixed-height rows. Measuring each row, page scrolling
and variable-height virtualization are outside the platform's layout
vocabulary. [Scrolling and layout](@/docs/effects-and-browser.md#scrolling-and-layout)
describes size/seen observations and their lifetimes.

### Counting the rows kept

A window draws a few rows, and the page sometimes needs to know how many
the query keeps in all: to size a scroller for every row, or to say "3 of
1,200". With `count: Counted(name)` beside its `window`, a view sets the
attribute `name` of its parent element to that number, in decimal. The board above sets `data-count` on its list: `6` at
first, `3` once only the red team is shown, `4` when a red player joins.
The attribute is written when the view mounts and again in each turn that
changes the number; the view already holds the number, so counting costs
nothing per row. A reader of the table that counted the rows itself would
filter the whole table on every write.

The view must be placed directly inside an element of your view, outside
the rows of an `each` or another table view, so it has a parent to write
to. Placed anywhere else, it stops the app when it mounts, with an error
naming the site. The attribute is the view's: do not set it on the element
as well, or the two overwrite each other. A spec reads it with
`expect-attr`.

### Which rows are at these positions? {#ranges}

A list that draws a small window can offer to copy or print a range of rows
far outside it. The control then knows the first and last positions, and only
the view knows whose rows those are. To let the user select rows, use
[`row_gestures`](#row-gestures). Do not
filter and sort the table again to find out. With `ranges:
Ranged(Engine.view_ranges({ event, order, read, on_keys }))` beside its
`window`, the view answers with their keys:

- `event` is the event of the parent element that asks. Its text is the
  element's `value`, as for `Engine.on`, so a custom element can say what it
  likes there.
- `order` is an attribute that the view sets on the parent to a number that
  names its present order. The control sends it back with the positions.
- `read` turns the event's text into that number and the windows to read. Each
  window has a `tag` of your own, such as whether to copy its rows or print
  them.
- `on_keys` is the handler. It gets `Ok` with the keys at each window, or
  `Err(OrderChanged)`.

The keys are those of the rows the view would draw there, with ties in the
same places. If a row has entered, left or moved since the control read the
number, or the query has changed, the positions mean other rows. The handler
then gets `OrderChanged` and no keys, so it never acts on the wrong rows;
let the user choose again. Edits that
leave every row in its place keep the number, and so does scrolling.

A read costs the keys it returns and a pass over the blocks of about a
thousand keys the view keeps its order in, as a scroll does. It evaluates
and draws no row. The view needs a parent element as for `count`, and that
element can have no other handler of the same event and nothing else that sets
the `order` attribute, so two views in one element need two of each. The
[API reference](@/docs/reference.md) has the types.

## A drawn row is handed its row

The template runs once for the whole table view, not once per row. It receives the
row's key, fixed for the drawn row's lifetime, and a `State` of the row:

{{ sample(file="scores/Scores.roc", region="row") }}

- `player.signal()` reads the row at this key. `player.update(f)` and the other
  `State` reducers write that row and no other, so a row's own handlers
  cannot name the wrong row or the wrong table.
- Any other write (removing the row, inserting one, writing several) changes
  the table itself, so it is a decision over the table's cell.
- A function written over a `State` draws a table's row unchanged, as it
  draws a local state or a cell.
- The template must return a single element. Values from outside the row
  enter with `lift_row`; cells need no lift.
- The template's context is `ViewRow(ctx, k)`: a drawn row of a table
  view, known by the table's key. An `each` row is a `Row(ctx, item)`, a
  different context, so a component written for one cannot be drawn by the
  other by mistake.

## Write the table

Writes to a table stand in a decision's list beside its other writes:

{{ sample(file="scores/Scores.roc", region="writes") }}

- `joined` writes two cells that must agree, the table and the next key, in
  one decision.
- `awarded` makes several keyed writes in one event. Every table view absorbs each
  of them from the table's changes.
- `shown` changes the query and puts the window back at the top: a change of
  what is shown is a transition like any other.

The toolbar attaches them, with the two kinds of whole rewrite:

{{ sample(file="scores/Scores.roc", region="toolbar") }}

Write a table with `update`, never with a `set` of a table built from a
reading of the cell: that copies the table.

A fold may start from its own table, as `table.fold(table, |kept, key, row| …)`
does to remove rows. It sees the rows that the table had.
Don't do that with a plain list or dictionary. A defect of Roc 0.1.0 in builds
that are not specialized lets `list.fold(list, …)` read what it has just written.
It happens with a value that nothing else holds. One is the new list that `f` gets
from `g` in `signal.map(g).map(f)`. Use a loop there: start with `var $next = list`,
and write `for value in list { $next = step($next, value) }`.

### Rows from outside

Rows that arrive at run time (a server's answer, storage, a file) enter
through `Table.from_list`, in the decision that receives them. On `Ok`
the decision sets the table into its cell; on `Err(DuplicateKey(key))` it
writes a state of the app's own instead, which the page shows like any
other failure of what arrived. The Reading List example refuses a shelf
with two books under one id this way, and names the id.

### Whole rewrites

`update_all`, a `set` of a new table (`Table.from_list(rows)`),
`replace_all` inside an `update` and a generated reset replace every row. They do not record each key: every table view
of the table builds itself again, with a pass over the table and a sort.
Rows that are in the window before and after are kept, not created again.

The `league` group's reset puts the table back to the rows it was described
with. A table described as `Engine.table(Table.empty({}))` and filled later,
with `with_initial` or a `set`, resets to empty.

## Several table views, and plain readers

Any number of table views can draw one table, each with its own query and window.
They all follow the same writes:

{{ sample(file="scores/Scores.roc", region="podium") }}

A value that reads the table's cell without a table view is an ordinary reader:

{{ sample(file="scores/Scores.roc", region="reader") }}

It is evaluated on every write to the table, and pruned if its result is
equal. That is fine for a count or one row by key. Only a row of a table view
wakes for its own row alone.

## Selecting rows {#selection}

Which rows are picked, expanded or focused is state about the rows that is
not part of them. Keep it in a second table whose rows are `{}`, a set of
keys, and let each drawn row read it as a *selection*:

{{ sample(file="scores/Scores.roc", region="picked") }}

- `Engine.keyed_table(cell, see)` is what each drawn row sees: `see` of what
  the table holds at the row's key, `Ok` or `Err(Missing)`. A table of
  richer rows works the same way, for state that belongs to one key (a
  draft, whether a row is open, a request's progress).
- `picked.select()` reads it in the row. It is a signal of the row, so it
  goes wherever a signal goes, and it compiles only directly in a row whose
  key has the selection's key type.
- Picking one player writes one key of `picked`, and only that player's
  drawn row is evaluated again: not every drawn row, and nothing for a key
  that is not drawn. A rewrite of the picks table (a `set` of a new table)
  evaluates every drawn row once, and the rows whose class did not change
  emit nothing.
- `Engine.keyed(selected, yes, no)` is the selection of one key, and
  `Engine.keyed_maybe` of one key or `Unselected`: a change of either
  evaluates the row it leaves and the row it selects. The same selections
  read the rows of an `each` (whose keys are its text keys).

A selection read in a `state` nested in the row, or joined with another
signal by `map2` or an interpolation, is an ordinary reading there: it is
evaluated on every write of what the selection reads, and pruned. Read it
directly in the row, and pass what it gives to the parts that need it.

### Rows the user selects {#selected-rows}

A set of keys suits a few picks. For a list in which the user selects rows
and then acts on them, describe the table with its selection:

{{ sample(file="selection/main.roc", region="store") }}

`cells.contacts` is then a record of two cells. `contacts.rows` is an
ordinary table cell, for writes and for a table view. `contacts.selection`
is the selection:

- `select(keys)`, `add(keys)`, `remove(keys)` and `clear()` are writes. They
  are done when the event's other writes are in place, so a handler can
  insert a row and select it in either order.
- `show(key)` is a write that has the list scroll to a row, if the list takes
  [gestures](#row-gestures). It selects nothing. If you mount a view again, mount its
  parent element with it, because the numbers of the gestures start again.
- `rows()` is what each drawn row sees, a `Bool`: read it with `select()`, as
  above.
- `len_with_hidden()` is the number of selected rows. A label that stands
  before the list has the new number in the same turn.

`len_with_hidden()` also counts rows that a search hides. For the number the
user sees, name the view: give `Engine.selected_in` the `query` and `plan`
that you give the table view.

{{ sample(file="selection/main.roc", region="count") }}

The body also gets `only`, which is `One(key)` while exactly one selected row
is shown and `NotOne` otherwise. Use it for a pane that shows the details of
the selected row.

Like `derive`, it mounts its body once and gives it signals. The label may
stand anywhere, also with no list on the page. The number is corrected from
the rows a click changed, so it costs the same in a long table. A new query
passes over the table once while more than a few rows are selected.

A command such as Delete must act on the same rows. `Engine.handle_shown`
makes its handler and gives it their keys, in the view's order:

{{ sample(file="selection/main.roc", region="delete") }}

The keys are found when the handler runs, in one pass over the table at
most. Don't keep a list of them in a cell for this. For an ordered table,
use `selected_in_ordered` and `handle_shown_ordered`, which take the `keep`
of its `ordered_view_where`.

#### Clicks and keys {#row-gestures}

Let the view turn clicks and keys into a selection. It knows the order and
every row, drawn or not, so a range can end far outside the window. Give it
`ranges: Selecting(…)`:

{{ sample(file="selection/main.roc", region="gestures") }}

`row` is the template of a row, and `at_most_nine` is explained below.

- `event` is an event of the parent element, sent once for each click and key
  press. `read` turns its text into the number of the event, the order that
  the page saw, and the gesture, as `asked` does below. Don't join several
  key presses into one.
- `order` is the attribute that names the view's order, as for
  [`view_ranges`](#ranges).
- `answer` is an attribute that the view sets after each gesture: the
  gesture's number, and after a space the place of the row it went to. The
  page scrolls there. When the gesture went to no row, or to one that `on_change` refused,
  there is only the number. A sort or a search writes nothing there, so it never scrolls
  the list. To have the page scroll to a row that the app moved or added because the user
  asked, return `selection.show(key)` with the write.

{{ sample(file="selection/main.roc", region="read") }}

| Gesture | Usual key | What it does |
| --- | --- | --- |
| `Only(place)` | Click | Selects the row and no other |
| `Toggle(place)` | Command-click | Adds the row, or takes it out |
| `ToggleAlone(place)` | Command-click in a list that selects one row | Selects the row and no other, or takes it out |
| `ToggleFocus` | Shift-Space | Takes out the row that the user went to last, or adds it again |
| `Extend(place)` | Shift-click | Moves the end of the range to the row; other selected rows stay. If no row is selected, the range starts at the first |
| `Drag({ from, to })` | A press on one row and a release on another | Selects the rows between the two and no others. The range starts at the first row from `from` that can be selected. If none of the rows can be, nothing changes |
| `Step({ by, extend })` | Down, Up, Page Down, with Shift for `extend` | Goes that many rows on, over those that can't be selected, and stops at the ends of the list. With `extend` it moves one edge of a block of selected rows, and a block that it meets joins the range. A row that `ToggleFocus` took out stays out, and another range starts at the next row |
| `Everything`, `Nothing` | Command-A, Escape | Selects all rows that the query shows and no others, or none |
| `Activate(At(place))` | Double-click | Selects the row and opens it |
| `Activate(Focus)` | Return | Opens the row that the user went to last |
| `Show` | A key on a row that the page has not drawn | Answers the place of the row that `Activate(Focus)` opens, and changes nothing. The page can then draw the row before it handles the key |
| `Menu(place)` | Secondary click | Asks for the menu of the row and changes nothing |
| `Lift(place)` | A press that begins to move | Begins to drag the row, or every selected row that the query shows if it is one of them |
| `Drop(At(place))`, `Drop(End)` | The release | Lets the rows go above the row at the place, or at the end of the list |

A place counts from 0 in the view's order. Places mean other rows once the
order has changed, so the page must send a gesture before it takes the
next turn; a gesture that names a place in another order stops the app. `Step`,
`ToggleFocus`, `Activate(Focus)`, `Show` and `Drop(End)` name no place. All but the
last go on from the row itself wherever it is now. A row is known by its key: if the app sets the whole table again,
Down still goes on from the row with the same key. If that row is gone, it
goes on from where the row was.

The gestures must be those of the table that the view shows. With another
table's, the page stops when it is built.

`on_change` runs when a gesture has changed the selection. It gets the
number of selected rows, and their keys if it asks, and its writes are part of
the same turn. So an app that allows at most nine rows can select nine of
them, and the page never shows ten:

{{ sample(file="selection/main.roc", region="nine") }}

`on_menu` runs for `Menu(place)`, with the keys of the rows that the menu is
for. If the row is selected, those are the selected rows that the query shows, in
their order, and otherwise that row alone. Nothing runs for a row that can't be
selected. Keep the keys in a cell or a state while the menu is open, because the
selection can change behind it.

`on_move` runs for `Drop`, with the keys of the dragged rows in their order and the
place where they go. That is `Before` the next row that the query shows, or `Last`,
the end of the table, also behind rows that the query hides. The app moves them, as in
`table.apply(keys.map(|key| Move(key, place)))`. `Move` is a write of an ordered table. A
list sorted by a value can take rows from another list, and then `place` means nothing
to it.

The page sends nothing while the pointer moves, and nothing if the user gives the
drag up. `on_move` doesn't run if the rows left the table, or if they are there
already in the list that they come from.

If two lists show one table, such as the columns of a board, send `Lift` to the list
that the rows come from and `Drop` to the other. `Engine.table_number(table)` tells
whether they do. The handler of the other list always runs. It must also write what its
query reads, or the rows go back.

A click or key press costs the same in a long list as in a short one. A range
costs the rows it adds or takes out. The first Shift key press after the order
changed, or after the app selected rows itself, also reads the selected rows
around it once. `keys_with_hidden()` passes over the table, and so does a menu for
more than a few selected rows.

A selected row stays selected when the list is sorted or a search hides it.
It leaves the selection when it leaves the table, or when `selectable` no
longer allows it. What counts is the end of an event: a handler that removes a
row and puts it back has only edited it, and one that adds the key again in a
later event has made another row, which isn't selected.

Hide rows with the view's query, and not by setting a smaller table. A `set`
keeps selected only the keys that the new table has. Use
`Table.replace_all` for the same inside an `update`, because an `update` that
returns another table stops the app when the table has a selection.

## A drawn row's own state {#row-state}

State declared inside the template belongs to the drawn row, not to the
table:

{{ sample(file="scores/Scores.roc", region="cheers") }}

It moves with the drawn row when the row's place changes. It goes when the
drawn row leaves the window, whether by a scroll, a change of query or a move past the
window's edge, and a drawn row that comes back starts fresh. State that must
outlive that is a field of the row in the table.

| Change | The drawn row | Its own state |
|---|---|---|
| Its row in the table is written | Kept; holes that read the row re-evaluate | Kept |
| Its place in the order changes, inside the window | Moved, with its nodes | Kept |
| It leaves the window, or its key is removed | Removed | Gone |
| It enters the window | Created | Starts fresh |
| The query changes, or the table is rewritten whole | Kept if it is in the window before and after | Kept with it |
| One event writes the table, the query and the window together | Kept if it is in the window before the event and after it | Kept with it |

An event changes the rows a table view draws once, from the window before it to
the window after it, whatever it wrote on the way. A decision that inserts a
row above the window and moves the window down by one leaves every row on
the page where it was. Rows that enter in one event are created from the
first to the last, as the rows of a new table view are, so a request each row
issues when it is created goes out in the table view's order.

## Ordered tables {#ordered}

A table has no order of its own: a table view sorts it by a field. When the
order is the user's (a to-do list dragged into place, the cards of a column,
the steps of a plan, an outline), storing a rank in a field makes one move
rewrite the rank of every row between the two places. An *ordered table*
keeps the order itself: each write names the row it places and where it
goes, so a move writes one row. The snippets here come from a plan whose
steps the user orders, `www/samples/steps/`.

`Engine.ordered_table(start)` describes its cell, and
`OrderedTable.from_list` builds one from rows in the order given (answering
`DuplicateKey(key)` as `Table.from_list` does):

{{ sample(file="steps/Steps.roc", region="table") }}

A place is `First`, `Last`, `Before(key)` or `After(key)`. `insert_at` and
`put_at` add a row at a place, `move` moves a row there, and `replace`,
`update` and `remove` change a row where it is. `neighbours(key)` gives the
keys just before and after a row, which is what "move up" and "move down"
read; `at`, `index_of`, `first`, `last`, `slice`, `fold` and `to_list` read
in order. A decision reads the table and writes the move by key:

{{ sample(file="steps/Steps.roc", region="moves") }}

A write that cannot apply leaves the table as it was and writes nothing:
`insert_at` of a key the table holds; `move`, `replace`, `update` and
`remove` of a key it does not; a place anchored at a key it does not hold or
at the row itself; and a move to where the row already is. An earlier write
of the same event may have removed the row or the anchor, so none of these
is an error, and none picks another place for you.

### Draw it

`Engine.ordered_view(table, { window }, template)` draws the rows in the
table's order, through a window, and `Engine.ordered_view_where(table, {
query, keep, window }, template)` draws the rows `keep(query)` lets through.
The template is a table view's: a row's key and a `State` of its row, so a
row component draws either kind of table, and selections work in its rows
as they do in a table view's:

{{ sample(file="steps/Steps.roc", region="view") }}

{{ sample(file="steps/Steps.roc", region="row") }}

A move within the window moves that row's nodes, keeping its local state;
an insert creates one row; a write of a row's value re-evaluates that row
and moves nothing; a move after the window draws nothing. An
`ordered_view` keeps no order of its own, so mounting it, scrolling and
setting a new table cost the rows drawn, however long the table.
Both take `count` and `ranges` as a table view does, for the [number of
rows](#counting-the-rows-kept) and the [keys at positions](#ranges).

### Undo

`OrderedTable.inverse` gives the writes that undo the last turn that wrote
the table, its rows and its order alike, and `apply` replays them:

{{ sample(file="steps/Steps.roc", region="undo") }}

`changes` names the keys whose rows the turn wrote, added or removed; a move
changes no row, so only `inverse` undoes it. A turn that moves more rows
than one in eight of the table, beyond 64, is kept as a whole rewrite and
has no inverse, as `update_all` and a `set` of a new table have none.

A transition is tested like any other, over `Store.after`:

{{ sample(file="steps/Steps.roc", region="expects") }}

{{ sample(file="steps/specs/a-a-step-moves-up.scm", syntax="scheme") }}

## Testing

A transition over a table is tested like any decision, by reading the table
of the store it leaves:

{{ sample(file="scores/Scores.roc", region="expects") }}

The table of that store keeps the changes, so a test can also
ask which rows a transition wrote: `table.inverse()` is one write for each,
and `table.changes()` each written key with its row as it was.

A spec pins what a write does on the page, and how much:

{{ sample(file="scores/specs/a-point-moves-a-row.scm", syntax="scheme") }}

Four metrics say what a write did to the rows drawn: `rows_created`,
`rows_removed`, `rows_moved`, and `rows_updated`, the drawn rows a table view kept whose
row was written ([Testing](@/docs/testing.md#work-budgets)).

## A table or a list?

`Engine.each` ([Conditionals and Lists](@/docs/dynamic-structure.md)) draws
a list that is a plain value, by comparing the new list with the rows it
drew. That comparison is linear in the list, which is right for a list that
is small or computed: the options of a select, the items of an answer, a few
rows in local state. Reach for a table when rows are edited by key, when the
list is sorted or filtered on the page, or when it is long, and for an
ordered table when the user decides the order.

## Costs and limits

- A keyed write costs each table view of the table a search for the row's place,
  and each plain reader of the table one evaluation.
- A change of query, a whole rewrite and the mount of a table view each cost a
  pass over the table and a sort of the rows kept. So does an event that
  writes a large share of the table's rows by key, more than about an
  eighth of them: the table view builds itself again, since that then costs less
  than placing each row. How few rows the table view keeps does not matter: a
  table view of ten rows of a large table follows a write of all ten row by row.
- A move costs the rows the table view draws, so keep a window on a long list.
  So does a move of an ordered table that reaches the window, though it
  emits one `MOVE`.
- A write of an ordered table costs a chunk of at most 512 keys and a pass
  over the chunks; an `ordered_view` finds where each placed row now is,
  and an `ordered_view_where` places each by a search of the table's order.
  A change of an `ordered_view_where`'s query passes over the table, in
  order, with no sort.
- An event that writes several of a table view's table, query and window
  settles them together. A query or window derived from local state follows
  that state before the table view reads it. The table view compares the
  drawn rows before the event with the final window once, preserving every
  drawn row that remains in it.
- A write to a key the table does not hold writes nothing and reports
  nothing: an earlier write of the same event may have removed the row. An
  `insert` of a key it holds writes nothing too.
- A row read after its key left the table in the same event is a contract
  error.
- `Table.changes` retains the last turn that wrote this table, including
  across unrelated turns. The next writing turn clears it before its first
  modifier runs; further writes in that event keep the first earlier row
  per key. A signal can read these changes like any other part of the cell.
- `Table.inverse` gives writes that undo those retained changes, and
  `Table.apply` applies them. A later event's decision can read the inverse
  before its writes begin and use it to undo the last writing turn. Inside
  a modifier the inverse describes that event's writes instead. Keep an
  inverse in a history cell if it must survive the next write of the table.
  Earlier rows are held until that next write or disposal of their holder;
  there is no time bound, and no earlier whole table is kept. The next
  writing turn pays for freeing those earlier rows, so a single keyed write
  can also pay cleanup proportional to the previous turn's recorded keys.

Two compiler defects touch tables today, each with its upstream issue:

- Many writes to a table in one event are a fold over the keys, as `awarded`
  is, not a `while` loop over a `var` that holds the table: the loop copies
  the table on every pass in an optimised build
  ([roc-lang/roc#12971](https://github.com/roc-lang/roc/issues/12971)).
- How a write of a large value costs depends on how the compiler lowers
  the app. Roc 0.1.0 lowers development and `--opt=size` builds with Boxy
  by default, and there a keyed write copies the table's rows, a write of
  one element of a list in a store cell copies the list, and a write of a
  local state's value copies it. A build with `--specialize=yes` makes all
  three in place. The copies are a defect of Roc 0.1.0 that later nightlies fix.
  An allocation guard (`tests/runtime/write-scaling.mjs`) measures a
  development and a `--opt=size` build: it fails if a write that is in
  place in its lowering starts to copy, and prints each that copies, so the
  fix shows when it lands. The platform is designed for the fix, and
  nothing in an app changes when it lands.

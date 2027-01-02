# Roc Signals Engine Design

The engine is a pure Roc package. It owns site identity, state, the turn
scheduler, rendering commands and effect lifetime. A platform supplies a host
and a typed authoring API over `EngineHost`. The
[Web Platform Design](../design.md) defines the Web services, browser runtime,
hosts and corresponding testing contracts.

## Representation: Sites That Own Their Storage

The engine's data model is **one closure per site, each capturing only its
own typed storage**, with the application's shared state in one store that
the instance holds beside the site tree, as plain data no closure captures.

### Sites and messages

A mounted site is an `Inst(ctx)`: a closure taking the current environment, a
message and the turn accumulator, and returning its replacement, an
outcome and the accumulator. Messages are:

- `Fire(path, pos, handler, payload)` — route an event or effect result down
  the site path to the block that owns the target.
- `Changed(pass)` — a refresh. `Turn(mask)` is a pass of a turn: some of what
  `mask` names changed; refresh what reads it. `Check` is the settle check (see
  [Fuzzing, walks, soak and contract tests](../design.md#fuzzing-walks-soak-and-contract-tests)),
  a harness's pass that refreshes everything. The two are different tags, so a
  turn whose mask has every bit set is still a turn.
- `Dispose(remove)` — release this site, emitting `REMOVE` for its top-level
  nodes when `remove` is set (an ancestor that removes its own DOM passes
  `False` to children).

Every site kind — `state`, `when`, `switch`, `remount_on`, `each`,
`table_view` and the ordered views, `derive`, `resource`, effect sites, and the root site, which
holds the view's top block and receives the store in its context for each
call — implements these three messages.
The engine therefore needs no node table, no erased value registry and no
type tags: the closure's own captures are the typed storage, and the only
dispatch is the message.

A site also answers a fourth message, `Describe`, which is a harness's
question and outside the reactive model (see
[The probe](../design.md#the-probe)): the site notes what it holds and asks
its children. It is sent only to a copy of the tree that is then dropped,
never in a turn, so no site decides anything by it and no answer is read
back by the engine.

### Contexts, layers and cells

A site's environment is a typed context:

- `Root(st)` — the top of the tree. It carries a boxed handle (`Box(st)`) to
  the program's store, whose store type is `st` (`{}` for a program without
  one), so nested `In`, `Row` and `ViewRow` environments carry a pointer-sized
  reference rather than copying the store struct by value across site
  traversals.
- `In(outer, s)` — inside a state, derived or asynchronous layer of type `s`.
- `Row(outer, item)` — inside one row of an `each` site: its text key and
  its item.
- `ViewRow(outer, k)` — inside one drawn row of a table view or an ordered
  view: the table's key, typed as the table types it.

Each `In`, `Row` or `ViewRow` adds a *layer*, named by its index on the path
from the root. Values crossing into a nested context are lifted explicitly
(`lift`, `lift_row`). Lifting changes the reader's path through the
environment, never what it reads: a layer keeps its index.

The two row contexts are distinct types, so a component written for the
rows of a table view cannot be drawn by an `each` of the same key type, nor
the other way round. Both answer one method, `row_key`, with a
`KeyReach(row, outer, k)`: how a row-side reader reaches the row's key and
the enclosing context, and how it makes the same row context with another
key. `In` and `Root` do not answer it, so `lift_row` and `Selection.select`
compile only directly in a row, and a selection's key type must be the
row's key type. `KeyReach` is opaque: no app can build one, so no other
type can pass itself off as a row.

Every context type also answers one method, `store`, with a
`Reach(ctx, st)`: how that context reads the store, and how it returns itself
with a function applied to the store. `Root` answers from what it carries;
`In` and `Row` build theirs on the enclosing context's. A store *cell* is
therefore read and written in any context, at any depth, with no `lift`, and
a function that reaches the store asks of its context:
`where [ctx.store : () -> Engine.Reach(ctx, st)]`. Reading and writing are
one requirement, not two: a reach holds both.

A function that must not occur under a row asks a separate question:
`where [ctx.outside_rows : () -> Engine.OutsideRows(ctx)]`. `Root` answers
it, and `In` forwards its enclosing context's evidence; `Row` does not.
`OutsideRows(ctx)` is opaque, state-free evidence, with no environment or
store reference. Thus `on_document_key` cannot compile in a row or in a
layer nested within one, without a mount-time failure that follows row data.

**Read signatures.** The public `Engine.Signal(ctx, a)` holds either a
constant value or a varying Core recipe, as an opaque representation. Mapping
a constant runs once at construction; combining one constant with a varying
signal preserves the latter's keyed selection. Lifting preserves this mark.
A zero ordinary mask never proves a signal constant: row keys and keyed
selections remain varying.

A varying `Core.Signal(ctx, a)` is `{ mask, read, sel }`: a signature of
what it reads, a reader from the environment, and an optional keyed selector.
A signature is a fixed-width inline bitset of five 64-bit words (no heap
allocation): one 64-bit word for layer indices (modulo 64) and four 64-bit
words (256 bits) for store cell positions (modulo 256). The first 256 cells of
a store each have a distinct signature bit, so medium and large stores suffer
no mod-64 false-positive wakeups. A signature can only over-approximate: two
layers 64 apart on one path, or two cells 256 apart in the store, share a bit,
and a shared bit costs an evaluation that equality pruning then discards. A
reader of something that changed is never skipped. A cell never shares a bit
with a layer, so a store of any size leaves the precision of local state as it
was, and layers nest without a limit.

Text literals produce constant text signals. Interpolation parts provide
`to_text_signal`; one literal has one part type, with explicit conversion for
mixed signal types. Constant pieces are assembled at construction. The joined
reader samples each varying part once and joins text once. It preserves one
keyed selector only when exactly one varying part has it and all other varying
parts have zero ordinary mask; otherwise selection dependencies become ordinary
reads, as in map2. Manual hook calls require one more static segment than
parts and raise a named contract error on any arity mismatch.

Exactly six signal attach forms use existing static builders for constants:
text_s, attr_s, class_s, test_id_s, prop_s and ref_s. Static references retain
their ordinary reference hole and sampling. A constant row property still uses
the existing per-row property hole, since cloning does not copy live control
state and selects must see their options first. Explicit attr_presence retains
its Dyn route; controlled shown properties and other signal-consuming sites
retain their required machinery. Constant recognition invents no reference or
absence representation and changes no wire counter's meaning.

A platform's own builder asks the same question with
`EngineHost.constant_value`, which gives a constant's value or `Varies`.
`EngineHost.attrs_s` makes fixed attributes of a constant. `constant_value`
looks only at the representation and reads nothing, so a signal that has not
changed yet, and one with a zero mask, is never taken for a constant.

**Write sets.** What an event wrote is kept exactly wherever exactness
decides something. A write set names both the layers written by index and the
store cells written by position, without wrapping. Which site settles a
written layer, what a site hands up, what a reparented reaction may still
touch, and which table cells rearm at end of turn are all read from the exact
set, never from a signature. Only the root settles cells, refreshing their
readers through the 256-bit cell signature: a write to one cell can also
visit the readers of a cell 256 positions away that shares its bit, and they
prune.

A `State(ctx, s)` is a piece of state as one context sees it, local or
shared. It is a lens (`get`, `modify`) with what a read of it listens to
and what a write through it reports. A `HandlerOf(ctx, p)` is an environment
transformer over a typed payload that answers what it wrote,
`(ctx, p) -> (ctx, written)` (`Handler(ctx)` is its text alias),
and a `Reaction(ctx, a, result)` is the same for a typed effect result. The set is the
handler's answer, not a property fixed before it runs, so a handler that
decides what to write from what it reads reports only the writes it made,
and nothing is declared twice.

### The store

State that more than one part of the application cares about (the session,
the current location, a page's loaded data, the rows of a list) lives in the
*store*: a set of *cells*, each one piece of state read and written through a
`Cell(st, a)`. In a large application
the code that writes a piece of state and the code that reads it are often
far apart; because every context reaches the store, no level between them has
to carry it.

- **Described once.** An app describes its store with Roc's record builder:
  each field is `Engine.cell(init)`, `Engine.table(start)` or another
  description, so a feature describes its own cells and the app nests them:
  `{ session: Engine.cell(Anonymous), article: Article.cells({}) }.Engine.Cells`.
  The builder combines fields pairwise (`Cells.map2`), so a description's
  storage is the nested pairs of its fields' storage, and each cell's place
  in that nesting is known where the description is built. The builder
  takes two fields or more; a description of one cell is the cell itself,
  named by `map`: `Engine.cell(init).map(|c| { c: c })`.
- **Lenses are generated, never written.** From its place each cell gets its
  position, which gives its signature bit, and its getter and modifier,
  composed from the pair projections on the way down. Two hand-written
  lenses can overlap, and a write through one then leaves a reader of the
  other stale with nothing in the types to catch it; generated from the
  description, each covers exactly its own cell. What is generated is a
  modifier, not a setter: a modifier hands its function the cell's value
  uniquely owned, where a setter is given a value built while the old one
  was still held, which for a large value is a copy. The storage is the
  builder's
  nested pairs, not a record the author wrote, because Roc has no field
  accessor or updater as a value to address such a record with (see
  [Compiler Limitations](../design.md#compiler-limitations)). The author never spells
  the storage type: `_` stands for it in every annotation.
- **Named.** `Engine.store(tag, cells)` builds the store, and `tag` is a
  value of a type declared for that store, usually the one tag of the module
  that builds it. The tag is held nowhere. It is part of the storage type,
  `Stored(tag, st)`, and so of every cell, write and reach of that store:
  a cell of another store is a compile error wherever this one is reached,
  even when the two stores' cells have the same types. It is a value, not a
  phantom type fixed by an annotation, because an annotation can be left
  out.
- **Started.** `store.cells()` is the record of cells the description
  described. `store.with_initial(cell, value)` starts a cell at a value that
  depends on the boot data, and `Engine.program_store(cfg, start, view)`
  mounts the view over the store `start(boot)` gives. A start is not a
  write: a table started this way has no changes.
- **Held beside the sites.** The instance is the store's one holder. It holds
  the store as plain data beside its site tree, never inside a site's closure.
  Each turn moves it into one `Root` box (`Box(st)`) for its root calls and
  unboxes it back at turn end, so nested scopes stay pointer-sized while a
  write at any depth still receives its cell's value uniquely owned. The
  platform's `Program(st)` carries that storage type through mount and
  events without exposing engine state. The platform's `requires` clause
  binds `Store` to the type inferred from the app's `main`; no separate
  app-level `Store` declaration is required.
- **Started again by a write.** A cell lives as long as the instance and is
  never disposed, so state that should start fresh, such as a page's form
  once the reader leaves the page, is started again on purpose.
  `description.with_reset(|cells, reset| ...)` hands a description's cells out
  together with one write that puts every cell it describes back to the
  value it was described with (not a value `with_initial` gave it). The
  write is generated where the lenses are, so a cell added to the feature
  later is covered with no other edit, and it goes through each cell's own
  lens, so a table in the group is put back as a whole rewrite. The engine
  does not apply it: the transition that leaves the page includes it (see
  [Values, Handlers, and Coordinated State](#values-handlers-and-coordinated-state)).

### Blocks and holes

The static content of a site that draws no rows is flattened at mount into a
*block*:

- *holes* — dynamic text, attributes and element properties, each with its read signature, reader
  and last observed value (emitted, or echoed by a controlled browser property or an edited attribute);
- *reference holes* — named element addresses, whose signal updates the
  reference map without emitting a DOM command;
- *handlers* — in mount order, so a handler number is a dense index;
- *children* — nested sites with their static read signatures;
- the block's node ids and its top-level nodes (for removal).

A refresh with mask `m`, the signature of what changed, re-evaluates the
holes whose signature intersects `m` and any controlled shown hole marked
by its own browser echo, emits a command only when the new
value differs from the last one, and
descends only into children whose signature intersects `m`. A site's reads
are computed statically (`elem_reads`) without mounting it, including the
reads of branches that are not currently mounted, so a conditional listens to
everything it could need. A layer site (`state`, `derive`, `resource`) strips
its own layer's bit below depth 64 from the reads it reports above it, because
no pass from above carries that layer's bit; below depth 64 a local-only state
reports an empty signature upward, and layer sites skip reconstructing `In` on
turn passes that do not intersect their block's reads.

A platform's builder that takes its props as one signal declares its
attributes with `EngineHost.attrs_s(signal, names, values)`. They are ordinary holes,
next to each other and with one signature, and each keeps the value it last
sent. A pass, a mount and the settle check work the reading out at the first of
them, and the rest take their value from its list. A write then costs one
evaluation however many attributes the builder has, and one comparison for each.

An element takes one handler per event type, whatever its policies or payload
kind. Two handlers for one event type on one
element are a `contract` error at mount, naming the event, the element and
the site: the runtime keeps one listener per event and element, so the
second would be dropped without a word. Two things that must both happen are
one handler made with `also` (see
[Values, Handlers, and Coordinated State](#values-handlers-and-coordinated-state)).

### Edited attributes

A host's own control, such as a native text field, shows an edit before the
app hears of it. `attr_edited({ name, value, event, shown, on_edit })`
declares the attribute and the event as one pair, by the mechanism of a
dialog's open state. When the event fires, the attribute's hole takes the
text the control now shows, `shown` of the event's text, as its last value
and is marked for one evaluation, before the handler runs. The ordinary pass
then compares the app's text with it, whole: an equal text emits nothing, and
a changed or refused one emits one `ATTR`, also when the app's text did not
change. In a row the pair has a cache column even when its text never
changes.

The engine compares the text itself, and takes no key or hash in its place
from the app. Two texts with one key would leave the control showing one
while the app holds the other, and the comparison is small beside the decoding
of the event.

The host holds the other half of the contract. The listener's policies carry
`edited` (64).

- When the host sends the event, it takes the text it sent as the attribute's
  value. No command back means that the edit stands.
- Before it reads the control for an edit, it has applied the commands of
  every turn that ran before, whatever began the turn: an earlier edit, a
  timer or an answer. A host that can't leaves the attribute out of the
  commands of each turn that ran before that control's latest edit, because
  they are about a text the control no longer shows.
- An event whose listener lacks the policy keeps the other meaning, and
  silence restores the attribute. `attr_s` and `on` used apart send every
  accepted edit back in full.

The engine can't tell which attribute a control shows and which event reports
it. A platform that pairs the wrong two gets a control that is not corrected.

The Web platform does not export `attr_edited`. A browser input's text is the
`value` property, whose writes the runtime defers while the control has focus
and which `ApplyValue` re-applies, so its runtime must see each rendered value.

### The index of a block's readers

A block names its readers by position: its holes first, then its children. A
row template does the same with its holes, for all of its rows. What a reader
reads never changes once it is mounted, so `engine/Readers.roc` builds an
index then and no turn writes it. For each bit that some reader has, it holds
the positions of its readers in ascending order. A pass visits only those,
in the order in which a scan of every mask would find them.

| Work | Cost, for W readers that read R bits in all |
|---|---|
| Build the index, once at mount | O(W + R), and four bytes for each bit a reader reads |
| Find the readers of one bit | O(1), then each reader once |
| Find the P readers of B bits | O(P log B): their positions are merged, two runs at a time, then each reader once |
| A write whose merge would cost W or more | O(W): every mask is tested, as without an index |

**A block of 32 readers or fewer has no index.** A pass over the index costs
about as much as testing six readers, and building one costs about as much as
twenty passes save. Most blocks are small, mounted often and written seldom,
so a small block pays for an empty tag and tests each reader.

The settle check evaluates every hole and enters every child, whatever the
masks and the index say, so a reader that a pass missed is found there.
`fuzz/block-readers` compares a page that is scanned with the same page
indexed. `fuzz/cell-turn-scaling` holds the readers a turn goes over, with the
steps of a merge among them, and `fuzz/row-mount-scaling` holds what a mount
of readers requests at three widths.

The nested sites of a row are all entered when a write meets what any of them
reads. Their number is bounded by the template and does not follow the rows.

### Keyed lists: templates and typed columns

`each(rows, template)` draws a list that is a plain value, held as `Rows` (its
items with their keys), and it has its own representation:

- The row template runs **once per site**, against a `RowRef` accessor rather
  than a row value. It compiles to a DOM template (sent once as `TEMPLATE`)
  plus a hole table: text, attribute, property, event, reference and nested-site placeholders.
- Rows are **typed columns** indexed by slot: items, keys, the last value of
  every live hole, nested site instances, dirty marks, plus `order` (slots by
  position), a free-slot list, and an open-addressing key index from the exact
  key bytes to a slot.
- Creating a row costs one `INST` command and column appends. A row whose
  template contains nested sites (`state`, `when`, `each`) is *dynamic* and also
  owns a small list of child instances. A branch of a `when` or `switch` in
  it has a template too (see [A branch in a row](#a-branch-in-a-row)).
- Handlers in a row template receive the row's key and item through the
  context when they fire; they never capture a row.
- Keyed selection (see [Keyed selection](#keyed-selection)) lets a row depend
  on what a selection holds at its key, so a change re-evaluates only the rows
  of the keys it concerns.

Reconciliation compares the new list against the site's columns with fast
paths for a common prefix and suffix, swapped ends, pure insertion and pure
removal, and otherwise a keyed move planned with a longest increasing
subsequence, so surviving rows move rather than rebuild. The plan is made
apart from the rows, by `Reconcile.plan`, from the two lengths, a test of
whether an old and a new position hold one key, and a lookup of a new key's
old position. It hands its steps (keep, create, drop, move, each with the
place it goes before) one at a time to the site, which applies each to its
columns as it comes, so no list of steps is built and the fast paths
allocate nothing for the plan. Its moves are the fewest its shape allows:
two for each pair of swapped ends, and on the general path the kept rows
of the middle less one longest increasing run of their old positions.
The longest run is the one a table view's window uses too (`View`). A row also keeps an ordered index of its currently shown dialog and popover
addresses. A changed shown command updates only that address in the rows on
its call path; hiding and disposal remove it before an id can be reused.
The index supports direct affected-owner removal and preserves show-intent
chronology across template holes and nested sites. Moving a row re-emits
those shown properties in that order, without scanning the row's tree.
Reinsertion loses native top-layer membership, so re-showing can restack the
moved controls above unmoved ones and focus their first control again.
A browser echo of true that emits no new show keeps the existing order.
This bookkeeping holds command addresses, never application identity.

A kept row whose new
item is equal to its old item is pruned; a changed item marks the row dirty and
only its live holes that read the row layer are re-evaluated.

One reconciliation emits its commands in a fixed order. First the
structure: the `MOVE`s of swapped ends, then the rows the new list drops,
removed in their old order (`REMOVE` each, or one `CLEAR` when the list
empties a site that is its parent's only child), then the rows it adds and
the kept rows that move, created and moved. Then
the holes: each row the turn marked, in the order it was marked, has its
marked holes re-evaluated and their changes emitted (`SETTEXT`, `ATTR`,
`HPROP`), and its nested sites refreshed. A row created in the turn is
drawn whole by its `INST` and is not visited again. Where rows are created
and moved depends on the path. A pure insertion creates from the first
new row to the last; a swap of the two ends emits two `MOVE`s; the general
path places from the last position to the first, creating each new row,
and moving each kept row off the longest increasing run of old positions,
before the row placed just after it. On that path rows that enter together
are therefore created, and the requests their effect sites issue at mount
are issued, from the last to the first, the reverse of a mount, a pure
insertion and a table view.

That comparison is linear in the list and needs the list from before, which
is right for a list that is small or computed: the options of a select, the
items of an answer, a list a `derive` produced, a few rows in local state.
A site compares only the rows it is given. To draw a part of a page that is
in memory, give it `Rows.slice` of the page: the part shares the page's items
and its checked keys, so the turn costs the rows of the part.
Rows the user edits by key, and anything sorted, filtered or long, are a
table drawn through a view.

### A branch in a row

The function that describes a branch is fixed when the template of its row is
made, so it gives every row the same description. The branch is therefore
compiled once for each list, as the row is, and a row fills it in with one
`INST` before the placeholder that its own template has for it. The branch
needs no anchor of its own, and its element takes the events of its handlers.

- **Its template is made when a row first shows it.** A branch that no row
  has shown is never described, compiled or sent. A wrong element in it is
  refused then, in the words and at the place that a page would give. A list
  inside a row is a list of its own, so each outer row makes the templates of
  its inner rows and their branches again.
- **The list keeps it.** The rows' columns hold one entry for each branch
  (`Made`), also for the branches inside a branch. They are shared by the rows
  and go with the list, not with a row.
- **A row keeps what differs.** That is the branch's node, the ids its template
  binds, the last value of each hole and its own nested sites (`FilledBranch`).
- **A change of the choice swaps the branch.** The old one is disposed with
  what it owns and the new one filled in from its template. What becomes of its
  requests is as on a page.

A keyed selection read in a branch wakes the branch in every row, as it did
before, because only a hole of the row itself has a selector.

What a branch allocates doesn't depend on the number of rows:

- a list for what its holes last showed, when one of them can change;
- in a row whose template has a nested site of any kind, one list for the anchors
  and one for the sites, however many there are.

`fuzz/row-mount-scaling` holds this at three numbers of rows, for one, two and
four branches and for a change of the choice in every row.
`fuzz/branch-templates` holds that a filled branch does what a mounted one does.

The metric `branches_filled` counts the branches filled in, and `rows_created`
counts only rows. The spec runner checks that the two add up to the `INST`
commands.

Some branches have no template, and each row mounts them as a page does
(`template_holes`):

- several nodes side by side, a comment, or nothing but another site;
- a control that reports what a person did to it, whose answer must know what
  the control already shows;
- a dialog or popover that is shown, because a row keeps the order in which its
  own were shown;
- an observer of size or sight, and a document key handler;
- a view that reports to its parent element;
- more than 255 attributes or children on one element, depth 255 or more, or
  more than 65,535 holes. A template counts per-element attributes, children
  and path depth in single bytes and holes in two bytes, and a page has no such
  limit.

A branch in a `state`, a `derive` or another layer inside the row isn't in the
row's context, so it is mounted as on a page too.

### Keyed selection

A `Selection(outer, k, v)` is what each drawn row of a site nested in
`outer` sees as a function of its key: `keyed(selected, yes, no)` (one
key), `keyed_maybe(selected, yes, no)` (one key or `Unselected`) and
`keyed_table(cell, see)` (what a table cell holds at the key, or `Missing`).
A row reads it with `Selection.select`, the same reader for an `each` row
(whose key is its text key) and a table view row (the table's key). What a
change concerns comes from the write, not from a comparison of two sets:

- **A row hole holds a selector.** A selection's reading is a hole of the row
  template with no ordinary mask and a *selector*: the selection's
  signature and a small typed state machine the site's columns hold, one
  per hole. It is a closure over its own state, so the state is typed and
  has one holder. The site's signature includes the selection's; a pass
  that meets it asks each selector which rows the change concerns, before
  the site reconciles its list or changes the rows it draws, so a row that
  enters is evaluated once, at creation, and a kept row whose reading
  changed is evaluated once, when the rows settle.
- **One key.** The selector keeps the key it last saw. A change marks the
  row of that key and the row of the new one: two at most, found in the
  site's own index of its rows (an `each` site's text-key index, a view
  site's index by the table's key).
- **A table.** The selector keeps the version of the table it last saw,
  never the table. A version equal to the table's marks nothing. One equal
  to the version the table's changes start from marks the drawn rows of the
  keys those changes record, when they are fewer than the rows drawn; a
  rewrite, missed writes, or as many keys as drawn rows marks every drawn
  row, whose holes prune. A table of `{}` rows is a set of keys; a table of
  richer rows holds view state that belongs to a key (a draft, a request's
  progress) without a field in the drawn table's rows.
- **Learnt from a row.** A selector reads its selection through a row
  context, which a site with no rows drawn does not have. Such a site's
  selectors start again, and the first row it draws records what they read
  without marking anything, since that row is evaluated whole.
- **Below the row it is an ordinary read.** `lift` and `lift_row` of a
  signal made from a selection, and `map2` or an interpolation joining it
  with another reading, keep its signature as an ordinary read: the row's
  nested sites and the joined hole are evaluated on every change of what
  the selection reads, and prune. `Selection.lift` and `Selection.lift_row`
  instead carry a selection into a nested context for the rows of a site
  there.
- **Settled.** The settle check asks every selector that has learnt from a
  row whether it is up to date: one key equal to what its selection reads,
  a table selector at its table's version with the table rearmed.

### Selected rows of a table

`Engine.selectable_table({ rows, selectable })` describes two cells: the
table's, and one that holds which of its rows the user selected. They are
two cells so that a click wakes the readers of the selection and none of the
table. `selectable_ordered_table` is the same for an ordered table.

- **A set of rows, not of keys or positions.** The selection holds entry
  serials, in chunks of 4,096 bits (`SerialSet`). A sort or a query changes
  nothing in it, a key that is removed and added in a later turn is another
  row, and a hidden row is an ordinary member. `SelectionCore` has the rules
  as pure functions.
- **Settled when the writes of an event are in place.** `store_settle` lets
  the cells that take part follow, before any reader refreshes: first the
  table's descriptor takes the selection through what happened to the rows,
  then the selection's own does what the decision asked of it (`select`,
  `add`, `remove`, `clear`), by keys. A selection that changed is added to
  the write set, so a label that stands before the list shows the new count
  in the same pass. Each answer of a shared turn settles by itself, as it
  would in a turn of its own, and looks only at what it wrote.
- **The last word on a key decides.** The writes of a decision wait in the
  selection's cell. When they are answered, each key is looked up once, so a
  thousand `add([key])` cost what one `add` of a thousand keys does, beside
  what every write of a cell costs.
- **The table records what happened to its rows.** Its changes can't serve: `update_all`
  drops them, an ordered table drops them after many moves, and they name
  everything since the turn began. While a row is selected, the table keeps a
  list of the rows taken out or edited and of the tables that were replaced,
  until the selection has followed (`TableCore.Step`). With nothing selected
  the list is `[Unselected]`, no write adds to it, and the root runs no step,
  so a write costs what the extra cell of the store costs and no more. The
  record starts with the first selected row, in one of two places. A gesture
  works out its rows before the app's writes of the same event, so the record
  starts when its selection is put in the store, or those writes would be
  missed. What a decision asks for is done on the table that all the writes
  leave, so there the record starts with the answer. The settle check fails if
  a row is selected and the table doesn't record. A table without a selection
  keeps an empty list. That widens every table value by one list, which
  a build that isn't specialized copies with it.
- **Replacing the rows.** `set`, a reset and `Table.replace_all` hand the old
  rows to that record, so nothing is copied, and the selected keys that the
  new rows have too stay selected. An `update` that returns another table
  has already lost the old rows, so for a table with a selection it is a
  `contract` error.
- **Which rows changed.** The selection names the keys that a turn selected
  or took out, while they are few (`Picks`), and the drawn rows of those keys
  are re-evaluated. A selected row that left is named too. When a `select` or
  `clear` takes out more than that, or a rewrite takes out any, every drawn
  row is, and its holes prune.
- **The number in a view.** `selected_in` is a derived site that keeps its
  count, the key if it counted one row, the selection it counted and the
  versions of both cells (`SelectionCore.Tally`). It corrects the count from the keys that the turn
  selected or wrote, with the row and the bit each had before. It counts
  again, in one pass over the table that tests the bit before the query, for
  a new query, a rewritten table, a selection whose changes aren't named, and
  when the keys are more than a quarter of the rows. While only a few keys can
  be selected, it looks those up. When the others leave and one row is left,
  one more pass finds its key. When no row is selected and none was, it
  keeps what it has without looking at the table or the query. The rows that
  are selected next are then all that can count, so they alone are looked up,
  however many turns wrote the table since.
- **A command's rows.** `handle_shown` does the same pass when its handler
  runs, and sorts only what it found. A signal of keys would repeat that work
  at every change.

- **Gestures.** With `ranges: Selecting(row_gestures(…))` a view's site
  listens for one event of its parent element and applies what it reads to
  the selection (`Gestures.apply`), then writes both. The rules need the
  order of the view, the rows with `selectable`, and the selection, and only
  the site has all three, so no page or host keeps a copy of any.
  - *Two ends.* The selection remembers the row a range starts from (the
    anchor), and the one the user went to last (the focus). Both are known by
    key, with the place each had and the order it was in. A row that an app
    sets again with the same key is the same row to the user, though it has a
    new serial. When the order is the same the place serves; otherwise the row
    is looked up in the view. Rows that arrive, leave or become headings
    therefore move neither end to another block. If one of the two rows is
    gone, the range ends at the edge of the block that the other is in, and
    only when no row of the block is left does a step go to another. They are kept in the selection's cell, also when a gesture
    changes no row, and no reader sees them.
  - *One event, one turn.* Events aren't joined, so each starts from what
    the one before left. A key held down therefore depends on the cost of
    a step: two lookups and the rows it adds, never the range or the table.
    Only the first step after the order changed, or after the app selected
    rows, reads the selected rows around it, to find where they end.
  - *What lies beside a range.* A block of selected rows goes on past headings,
    so finding where one ends can mean reading many of them. The selection
    keeps how far around the range nothing else is selected (`clear`), until
    the selection, the order or the table changes, so a run of headings is read
    once and not at every step.
  - *What AppKit does.* The rules are those of an `NSTableView`, whose answers to
    the same clicks and keys are the fixed cases of `selection-gestures`
    (`appkit-selection.tsv`, written by `AppKitSelection.swift`). A step that
    extends moves one edge of a block of selected rows and drops no other row: a
    block that it meets joins the range. A range that gets smaller goes past a
    row that arrived in it. A range from the anchor to a clicked row
    takes the place of the blocks at its two ends. After `Toggle` took a row out,
    or after `Everything`, a step goes on from the last block, or from the first
    if the range had gone up. In four edge cases listed in `ours` in
    `fuzz/selection-gestures/FuzzSelectionGesturesProperty.roc`, extending moves
    the range edge instead of doing nothing (diverging deliberately from
    `appkit-selection.tsv`).
  - *Rows that are apart.* AppKit has no key that takes a row out. After
    `ToggleFocus` did, a step that extends leaves the row out and starts another
    range at the next row, so the keyboard can select rows that are apart.
  - *Everything* replaces the selection with the rows that the query shows. A
    row that a search hides leaves it, so what a person sees selected after it is
    all that is selected.
  - *No change.* A gesture that leaves the same rows selected, such as
    `Everything` for the second time, keeps the selection's version: it wakes
    no reader, and `on_change` doesn't run.
  - *An old order is a contract error.* A gesture names a place in the order
    that its page shows. The page takes a turn's commands before it sends
    another event, so the two orders are always the same, and a page that
    breaks this would select other rows than the user clicked. `apply` gives
    no selection for such a gesture, so the site can't miss it. `Step`,
    `ToggleFocus`, `Activate(Focus)`, `Show` and `Drop(End)` name no place.
  - *One table.* The site compares the cell of its rows with the one that the
    gestures select in when it is built. The types can't: two tables can hold
    the same types.
  - *The answer.* The site sets the attribute `answer` to the gesture's
    number and the place of its row. It is the order for the page to scroll
    there. An order, a query or another write by the app can't move the list
    under the user. Only `RowSelection.show` writes it besides, for a row that
    the app moved or added because the user asked. The view looks its place up
    when it has followed the table, and sends it with the number of the last
    gesture, so a page that has sent another gesture since leaves it. For this
    the site reads the selection's cell, whether or not its rows do. The row
    to show is in the selection's cell until the turn ends, and no reader sees
    it.
  - *A menu.* `Menu` answers the keys that a context menu is for, because only
    the site knows which row is at a place and which selected rows the query
    shows. It changes neither the selection nor the two ends.
  - *Dragged rows.* `Lift` puts the keys that a menu would get in the
    selection's cell, where no reader sees them, with the site of the list. The
    page can drop the view of the row that was pressed while the user scrolls to a
    far place, so it can't name the rows at the end. `Drop` names a gap in the order
    that its own list shows. The site turns it into `Before` the next row that isn't
    dragged, or `Last`, because a dragged row moves away from its place. Two sites
    that show one table share its selection, so `Drop` finds what `Lift` left at the
    other. `on_move` doesn't run if every row has left, or if the rows stand there
    already in the list that they came from. In another list they always go: its app
    has to write what its query reads. A drag that is given up sends nothing, and its
    keys stay until the next one.
  - *The app's part.* `on_change`, `on_activate`, `on_menu` and `on_move` run after the
    selection is written and before readers refresh, in the same event.

### Tables and views

A *table* is a store cell that holds rows by key, made with
`Engine.table(start)` from the table it starts at. Its cell is an ordinary `Cell(st, Table(k, v))`; its
value changes only through the table's own operations, and each of them
names the rows it touches.

- **Rows by key.** `Table(k, v)` maps a key to a row, finding it by the key's
  own equality and hash. `insert`, `put`, `replace`, `update` and `remove`
  each touch one key; `update_all` replaces every row, and so does a `set`
  of a new table. `Table.from_list` builds a table from keyed rows, or
  answers `DuplicateKey(key)` for the first key two rows share, and
  `Table.empty` is a table with no rows. Rows written in the program are
  checked while compiling: a top-level constant that matches on
  `from_list` and crashes on `Err` is evaluated by the compiler, so a
  repeated key is a compile error naming it. `get`,
  `contains` and `len` read, and so do `fold` and `to_list`, which visit
  every row in no particular order. A table has no display order of its own;
  it remembers only the order keys entered it (a monotonic `U64` entry serial
  assigned when a key enters, preserved by `put`/`replace`/`update`/`update_all`,
  assigned anew if removed and re-inserted, and assigned in list order by
  `from_list`), which breaks a view's ties. An order the user chooses is a
  field of the row that a view sorts by (or an `OrderedTable`).
- **The last writing turn's changes.** Beside its rows a table keeps, for
  every key its last writing turn wrote, the row as it was before that turn's
  first write of the key, or the fact that it was absent. A key written twice keeps its first entry, so the
  changes are bounded by the distinct keys one turn writes. An operation that
  replaces every row does not record per key: it marks the changes as a whole
  rewrite. The changes are how a keyed write says which rows it touched, and
  where each used to sit.
- **Counted.** A table counts its writes and remembers the count at which its
  changes began. A view remembers the count it is up to date with. A view
  that has seen exactly the count the changes start from can bring itself up
  to date from the changes; any other has missed writes and builds again.
  A table whose count equals the start of its changes holds the rows its
  writing turn began with, which is what lets a view at that count take the
  table as unchanged. Within a turn the count can go down: a write that hands
  back the table as an earlier handler of the same event read it stores that
  table's count.
- **No write can leave a view behind.** A table cell's generated modifier
  puts the table into its recording phase and notes its identity and where
  its changes began before the function it applies runs. If what comes back
  is that same table, changed by its own operations, the changes stand: it
  has the cell's identity and start and is still recording. If it is any
  other table (a new one, another cell's, one saved in an earlier turn), the
  cell stores it as a whole rewrite. So a `set` of a new table, a generated
  reset and a function that ignores its argument are all whole rewrites, and
  none can leave a view showing rows the table no longer has.
  Identity and count alone cannot tell a saved table from the cell's own:
  two `Store` values taken up from one store are two histories with the
  same cell identities, and they can reach one count with different rows.
  The phase does. Every table an app can keep past a turn was rearmed when
  that turn ended, so it is not recording, and a recording table exists
  only inside one turn of one history, where it descends from the rows the
  turn began with. A table saved across a turn that wrote nothing is a whole
  rewrite too.
  A mounted program's table identities are disjoint from those in a `Store`
  value, so a table read with `Store.read` and set into a live cell is a whole
  rewrite.

`Table.update`, `replace` and `remove` of a key the table does not hold leave
it as it was, because an earlier write of the same event may have removed
that row. `Table.insert` of a key the table holds leaves it as it was, as
`update` of a key it does not hold does: a decision that must tell the user
the key exists reads the table first. A table cannot be built from two rows
with one key: `Table.from_list` answers `DuplicateKey(key)`.

A *table view* (a view in this section) draws part of a table: the rows a query
keeps, in the query's order, and of those only the rows inside a window.
`Engine.table_view(table, { query, plan, window }, template)` is its site.

- **The query is data.** `query` is a value the site can compare: the filter and
  order the user chose, the kind of thing a URL or a saved filter holds. `plan`
  turns it into a `QueryPlan(k, v, s)`, the two functions a view needs: `keep`
  (is this row in the view) and `sort` (the ordered value it is placed by). A
  record of functions cannot be compared, so with the functions as the query
  the site could not tell a changed query from the same one.
- **The order is total.** A view orders rows by the sort value's own
  `order_relative_to`, breaking ties where two sort values compare `Same` by
  the table's monotonic entry serial (the order keys entered the table). View
  entries carry that serial, so a view rebuilt from scratch gives the exact
  same tie-broken order and `Core.settled` keeps its meaning; two rows with
  equal sort values never poison. Lookup still uses the key's equality and
  hash, so keys need no order of their own. `Order` supplies paired
  priorities, ascending or descending values in one type, and explicit UTF-8
  text order; application types can provide their own `order_relative_to`
  without importing the platform. `Order.utf8` is not locale collation or
  normalization and allocates no encoded key. An `order_relative_to` that is
  not a consistent order stays a contract error naming the site.
- **The view's storage.** The site owns the ordered keys of every row the
  query keeps, each with the sort value and entry serial it was placed by, the
  window, and the keys the window shows. The ordered keys are held in chunks,
  so placing a row moves at most one chunk's entries and finding the chunk is
  a binary search; because an entry carries its sort value and serial, a
  search never reads a row.
- **The window.** `window` is `{ start, count }`. The site keeps the place of
  every row the query keeps but creates nodes only for the `count` rows from
  position `start`. Scrolling is a write of the window. A window that
  reaches past the last row draws the rows there are, and
  `Engine.every_row`, whose count is the largest there is, draws every row
  the query keeps.
- **Kept from the changes.** When its table was written, the site reads the
  changes. For each written key it works out the key's place under the row as
  it was (from the changes) and under the row as it is (from the table). If
  the place is the same, the ordered keys are not touched; otherwise the
  entry is removed and inserted again. The rows drawn are worked out again
  only if a change landed at or before the window's last row.
- **One change of the rows drawn.** A pass that reaches the site brings the
  ordered keys up to date with the table, reads the query and the window,
  and only then changes the rows drawn, once: one comparison of the rows
  drawn before with the window now. An event that writes two of the table,
  the query and the window therefore never takes a row out of the window
  and back. A row drawn before the event and after it is one row
  throughout, and no row is created that the event does not leave drawn.
  The pass that reaches the site carries every write of the event the site
  can read (see
  [Glitch freedom and ordering](#glitch-freedom-and-ordering)): a local
  state written with the table has joined it above the site, and a
  `derive` of that state has followed. So the table, the query and the
  window arrive together, whichever of them are cells and whichever local.
- **Applied as row operations.** The site's rows are an `each` site's rows:
  the same once-per-site template, typed columns, nested sites, fire path and
  disposal. Only reconciliation differs. A row that left the window is
  removed, one that entered is created, one that moved is moved with its
  nodes and anything nested in it, and one whose row was written is marked,
  so its holes that read the row are re-evaluated and pruned there. No list
  of rows is built, kept or compared, and the commands are the ones an
  `each` site emits. Every row that left is removed
  first, then rows that entered and rows that moved are created and moved
  from the first to the last, each before the next row that stays put, as
  a mount creates them, and then the marked rows' holes are refreshed. For
  rows that own requests that is the order the requests are issued in, and
  so which are refused at the in-flight bound.
- **The count of rows kept.** With `count: Counted(name)` in its props a
  view's site also sets the attribute `name` of its parent element to the number of rows the query keeps, in
  decimal: one `ATTR` at mount, after the rows the mount creates, and one
  in each pass that changes that number, after the change of the rows
  drawn and before the marked rows' holes are refreshed. The number is the
  length of the site's ordered keys, which the pass has brought up to
  date, so counting costs no pass over the table: the site reads it before
  `follow` and after the change of the rows drawn, and emits only when the
  two differ. It is for a list drawn through a small window that must size
  its scroller for every row. The name is a checked `AttrName`, and a
  reserved transport name is a contract error where the view is
  described. The parent must be an element the site's block mounts: a
  site at the top of a branch or of the page, or anywhere in a drawn row
  (whose template places its sites by anchor), names no parent, and a
  counted view there is a contract error at mount, naming the site. The
  attribute is the view's; an app that also writes it on the element gets
  whichever was written last. A view whose `count` is left out emits nothing
  more.
- **Keys at positions of the order.** With `ranges: Ranged(view_ranges({
  event, order, read, on_keys }))` in its props a view turns positions in its
  order into keys, for a page that lets the user name rows it has not drawn.
  The site listens for `event` on its parent element. A turn of that event
  parses the text with `read` into the order it speaks of and any number of
  tagged windows, reads the keys at each window from the site's ordered keys,
  and runs `on_keys` with them before anything is written. The site's keys
  are then exactly those of the last pass, so the answer is about the view
  the page shows, its ties included.
  - *The order has a name.* The site sets the attribute `order` of its
    parent to a revision: the number of the turn that last changed its
    order. It emits one `ATTR` at mount, for an empty view too, and one in
    each pass that changed the order: a key entered, left or changed places
    anywhere in it, or the query changed. It is emitted
    with the count, in the batch that holds the pass's row commands. Edits
    that leave every row in place, few or a rewrite of the whole table, and
    a change of the window emit none. A view that is built again compares
    its old keys with its new ones up to the first that differs.
    Turn numbers only rise, so a revision never names two orders, also when a
    site is disposed and mounted again.
  - *Another order is an answer.* When the event names a revision other than
    the site's, `on_keys` is given `Err(OrderChanged)` and no key. The site
    keeps one order and cannot answer for an earlier one.
  - *The cost.* The keys returned, and one pass over the chunks of the order
    to find the positions, the pass a scroll makes: linear in the number of
    chunks, not logarithmic, and shared by windows in ascending order. No
    row is evaluated and the table is not read. The report is one box in
    the site that only a ranged view has.
  - *One handler and one writer.* The parent is under the rules of the
    count. The element's own handlers and the site's live in different
    blocks, so the parent checks both at mount: a second handler of `event`,
    the element's or another view's, is a contract error. So is anything else
    that sets the attribute `order`: the element, another view's order, or a
    count, this view's own included. The page would otherwise send back a
    number that is not this order's, and never get a key. The site's `LISTEN` carries a handler number of
    2³¹ plus the site's index in its block, which routes the event to the
    site instead of to one of the block's handlers.
- **Rows are found by the typed key.** The site indexes its rows by the
  table's key, through the key's own equality and hash. It never makes a
  text of a key to find a row: an inspected value is a debugging
  representation, and two keys that print alike must not become one row.
  Text keys are the contract of `each` alone.
- **Rebuilt when the changes cannot serve.** The site builds its view again,
  with a pass over the table to filter and a sort of the rows kept, when it
  has missed writes, when the table was rewritten whole, when the query
  changed to an unequal value, and when the changes are so large next to the
  table that absorbing it would cost more. A rebuild costs the table,
  however few of its rows the view keeps, so the changes are weighed against
  the table's size: a view of a few rows of a large table absorbs a write of
  all of them. Rows that are in the window before and after a rebuild are
  kept, not recreated.
- **A drawn row is handed its row.** The template receives the row's key, fixed
  for the drawn row's lifetime, and a `State` of the row. A read is the row at
  that key in that table; a write is `Table.update` of that key through the
  table's cell. A component drawn over a `State` therefore draws a table's row
  unchanged, and a write through the row's `State` can reach no other row and no
  other table. Any other write (remove, insert, a write of several rows) goes
  through the table's cell. Reading a drawn row after a keyed removal in the
  same turn (for example in an `also` handler chain after removing the row, or
  in an `on_cleanup` over the row's signal) falls back to the earlier row
  already recorded in the turn's changes (`Was(row)`). A whole rewrite
  (`cell.set(table)`) that drops the key leaves no earlier row, so reading the
  row afterwards stays a `contract` error naming the site.
- **A drawn row's orphans read the table.** The row's context holds its key,
  not its row, so a request admitted below a drawn row that reparents to the
  table view site captures the key's table lifetime stamp (rewrite epoch and
  entry serial) when its row is disposed. When its result or a progress report
  arrives, the orphan runs only if the table still holds the key at that exact
  stamp, reading the row as the table holds it then: a row that only left the
  window and was updated in place keeps its stamp and runs. When the key has
  left the table, or was removed and inserted again with a new entry serial
  (or the table was replaced whole), the orphan's reaction or progress decision
  does not run: the result counts as delivered and the run counts once as
  `skipped`. Its writes to store cells are skipped with it, and it never
  overwrites a newly inserted row of the same key. This costs one lookup of
  the key per result, and retains no earlier row.
- **Up to date before anything else.** On every `Changed`, whatever it names,
  a view site first brings its view up to date with its table, which is a
  comparison of two counts when nothing was written. The root's pass
  carries every cell a turn wrote and is the turn's first, so a refresh
  that starts at a layer's site afterwards finds the view up to date. The
  site checks all the same: drawing from a view the turn's writes have
  passed would name rows the table no longer has.
- **Cleared before the next writing turn.** Every view reads the same
  changes in the turn's one `Changed` pass. After it, the root rearms the
  recording phase of exactly the table cells the turn wrote, without changing
  the record. Before the next writing turn's first modifier runs, that
  generated modifier clears the record; further modifiers and `also` handlers
  in the same event retain its first earlier row per key. A turn that does
  not write the table leaves the record unchanged. Rearming has no public
  observation and starts no second propagation pass (see [One turn](#one-turn)). Clearing
  can reclaim the previous writing turn's J earlier rows before this turn's
  modifier, costing O(J_previous) even when the current turn writes one key.
  This moves reclamation from the previous turn's end; over a session its
  work is proportional to recorded keys, not a worst-case O(J_current) bound.

A plain reader of a table cell (`todos.signal().map(|t| t.len())`, one row by
key) is an ordinary reader of the cell: it is evaluated on every write to the
table and pruned at its hole. Only a row of a view wakes for its own row
alone.

`Table.inverse` gives the writes that undo what the changes hold, and
`Table.apply` applies such a list, recording each write like any other. The
changes remain until the next writing turn begins. A later event's decision
may read the last writing turn's inverse before its writes begin, then apply
it to undo that turn. An inverse taken inside a modifier describes the current
writing turn instead. A history that must outlive the next table write keeps
the inverse in its own cell. `Table.changes` reads the same retained record,
so a signal over changes or inverse stays true through unrelated turns.

The changes' bookkeeping is the engine's alone: clearing them, giving a table
its cell's identity, judging what a write of the cell left, and reading the
two counts. An app that gave another table the cell's identity would pass
it off as the cell's own, and every view would go on showing rows the table
no longer has. These operations are functions of the unexposed `TableCore`
namespace, separate from the members of `Engine.Table`. Roc's associated
members are public through aliases too; keeping bookkeeping off every
app-facing type makes it impossible for an app to call it.

**Known limits.**

- A change of query, a whole rewrite of the table, changes large next to
  the table and the mount of a view each cost a pass over the table and a
  sort of the rows kept.
- A move is linear in the rows drawn: the window's changes are found by
  comparing two windows. A view is meant to be windowed; with every row
  drawn, one moved row costs the whole view.
- A row's own state (a `state` nested in its template) goes when the row
  leaves the window, by a scroll, a change of query, or a move past the
  window's edge. State that must outlive that is a field of the row.
- Each view of a table pays for each written key, and each plain reader of
  the table is evaluated on each write to it.
- A table is written with `update`. A `set` of a table built from a reading
  of the same cell copies the table, and is a whole rewrite unless the
  reading was taken after an earlier write of the cell in the same event (a
  handler composed with `also`), when it is still a keyed write.
- A write to a key the table does not hold writes nothing and reports no
  error, so a row handler that names another table's cell by mistake is
  silent. An error would punish a write that lost a race with its row's
  removal, which no app can avoid. An `expect` over `Store.after` sees that
  the transition wrote no row.

### Ordered tables and their views

An *ordered table* is a store cell that holds rows by key in an order the
user chose: a list ordered by hand, the cards of a column, an outline in
depth-first order. It is made with `Engine.ordered_table(start)`, and its
cell is an ordinary `Cell(st, OrderedTable(k, v))`. A table has no order of
its own and a view sorts it by a field; storing a rank in that field makes
one move rewrite every rank between the two places, and a fractional rank
pushes rebalancing onto the app. An ordered table's writes name the row
they place and where it goes instead.

- **Placed by key.** `Place(k)` is `First`, `Last`, `Before(key)` or
  `After(key)`. `insert_at` and `put_at` add a row at a place, `move`
  moves a held row there, and `replace`, `update` and `remove` act on a
  row where it is. `at`, `index_of`, `first`, `last`, `slice`, `fold` and
  `to_list` read in order, and `neighbours(key)` gives the keys just
  before and after a row, which is what a "move up" decision reads.
- **Race-safe writes record nothing.** A write that cannot apply leaves
  the table as it was, records nothing and counts no write: `insert_at`
  of a held key; `move`, `replace`, `update` and `remove` of a missing
  key; an anchor the table does not hold; a key anchored at itself; and a
  move to where the row already is. An earlier write of the same event may
  have removed the row or the anchor, so none of them is an error, and
  none guesses another place (no fallback to `Last`).
- **The order is chunks with stable ids.** `PosSeq` holds the keys in
  chunks of at most 512, each with an id that does not change when another
  chunk splits or merges, and a key's chunk is found by its id in one
  lookup. Inserting, removing and moving a key cost the chunk it is in and
  a pass over the chunk ids in order, which is the table's size divided by
  the chunk size; no write moves another chunk's keys or renames them.
  Splitting a chunk renames only the keys that move to the new one, and
  no two neighbouring chunks hold half a chunk or fewer between them, so
  the chunk count stays within four times the table's size over the chunk
  size, plus one. A move writes the key's new id over its old one rather
  than removing and inserting it (see
  [Compiler Limitations](../design.md#compiler-limitations)).
- **The rows are a table, the order beside them.** An ordered table holds
  a table (`TableCore`) and its order, so its rows' changes, its identity,
  its count and its recording phase are the table's own, and a cell's
  lens, a reset, `Store.after` and the root's rearming treat it as they
  treat a table: a write that leaves another ordered table in the cell is a
  whole rewrite, and the root rearms it at the end of the turn that wrote
  it. Every write, of a row or of the order, adds one to the count.
- **Changes: the rows', and the order's.** `changes` names the keys whose
  rows the turn wrote, added or removed, with each row before its first
  write, as a table's do; a move changes no row and is not named there.
  Beside them the table logs each change of its order with the key after
  the row's old place (or `Last`), and the row a removal took. `inverse`
  undoes the order's changes from the last to the first, then puts every
  written row back where it is. Each step of the log is undone exactly
  in the order it was made, because when its undo runs the table is as the
  step left it: the key it names as the old successor is there. So the
  rows and the order come back as they were even when an anchor was moved
  or removed later in the turn. The log is bounded by the table: a turn
  whose order changes exceed one per eight rows, beyond 64, is recorded as
  a whole rewrite and has no inverse.

The two views draw an ordered table with the template a table view has: a
row's key and a `State` of its row, whose write is `OrderedTable.update` of
that key, so a row component draws either kind of table. Their site is the
table view's site (`view_site`), over the operations of an `OrderedView`
instead of a `View`, so its rows, its selection, its one change of the
rows drawn, its count and its settle check are the same.

- **`ordered_view`: the table is the order.** It keeps no order of its
  own. Its window is a slice of the table's order, so a mount, a scroll,
  a whole rewrite and missed writes cost the rows drawn, never the table.
  A turn that only wrote rows marks the drawn rows of the keys it wrote. A
  turn that changed the order reaches the window only if a key it placed
  was drawn or is now in the window, or the window's first key or its
  length changed: otherwise the window is a run of keys the turn did not
  place, and the same run as before. That costs a lookup of the place of
  each key placed.
- **`ordered_view_where`: the kept keys in the table's order.** The site
  keeps the keys `keep(query)` lets through in a `PosSeq` of their own. A
  turn removes the keys it placed, so the keys left keep the table's order
  among themselves; a key whose row it wrote but did not place stays,
  leaves or enters as `keep` now answers; then each placed key `keep` lets
  through is inserted beside the table's key before or after it, or by a
  binary search against the table's order if the view holds neither. A
  change at or before the window's last position reaches the window. A
  change of query to an unequal value, a rewrite, missed writes and changes
  large next to the table build the kept keys again with a pass over the
  table in order, with no sort.
- **One change of the rows drawn.** When a turn reaches the window, the
  view draws it once, comparing the rows drawn before with the window
  after (`View.diff`, the comparison a table view draws with): rows that
  left are removed, rows that entered are created, kept rows off one
  longest run of their old order are moved, and drawn rows whose rows were
  written are marked. A move within the window is one `MOVE`, an insert
  one `INST`, a write of a row's value no structural command and an
  evaluation of that row's holes that read it.
- **Counted and ranged.** `count` and `ranges` in their props mean what they
  mean for a table view: the number of rows the view keeps, and the keys at
  positions of its order. An `ordered_view` reads those keys from the table's
  order, and its revision changes when a turn leaves the keys in another
  order. The view keeps no order of its own and asks the table, which undoes
  the turn's changes of the order on the neighbours of the keys they name
  (`OrderedTableCore.reordered`). It asks only if the view has ranges,
  because that costs every change of the order. After so many changes that
  the table stopped naming them, or after another table was set, it compares
  the keys with the order the turn began with. An `update` that returns
  another table has lost that order, so it always gives a new revision. An
  `ordered_view_where`'s changes only for keys it keeps or kept, and for a
  change of query.

**Known limits.**

- A change of the order that reaches the window costs the rows drawn, as
  a table view's move does: with every row drawn (`every_row`), one moved
  row costs the whole view. The command it emits is still one `MOVE`.
- Finding a position (`at`, `index_of`, `compare_order`, a slice's start)
  passes over the chunk ids, the table's size divided by 512; a filtered
  view's insert makes a binary search of such comparisons.
- `neighbours` is a lookup and the chunk, plus the chunk ids at a chunk's
  edge.

### State, derivation and conditionals

- `state(init, body)` adds a layer holding a typed value per instance of its
  context (per row inside a row). It is *local* state: it is created with the
  piece of the view around it and goes with it. A handler below it writes
  through the state lens; the layer reports itself when written.
- `derive(input, body)` evaluates `input` once per change of what it reads,
  exposes the result as a new layer, and stops propagation when the
  recomputation is equal. Readers that read only the derived value do no work.
- `resource(input, cfg, body)` is the asynchronous counterpart of `derive`: a
  layer whose value is folded from the answers to requests issued for its
  input (see [Supersession and asynchronous layers](../design.md#supersession-and-asynchronous-layers)).
- `when(cond, yes, no)` and `switch(sel, cases, body)` build only the selected
  branch, as a block anchored by an empty text node, and rebuild it when the
  selected value changes. Both are one kind of site (`Branches`). `switch` lists every case so its static reads are the
  union over them; a value outside `cases` is a contract error. Because an
  unselected branch is never built, recursive UI is expressed directly.
- `remount_on(key, body)` builds `body()` and, when `key` changes to an
  unequal value, disposes it and builds it again, as `switch` does when its
  case changes. It is how local state that belongs to one key, such as a
  draft for the open message, starts again when the key does. The
  site keeps the key to compare, so a key is small, such as an id.

`guard_leave(dirty)` is a site that renders no DOM and owns no id or
in-flight slot. Its closure keeps its last Boolean and contributes one to
the engine's count while mounted and true. A signal change or disposal
updates that count. At the end of the turn, like focus, the root emits at
most one `GUARD on` command, only when whether any guard is true differs
from the last value emitted. Disposing one true guard and mounting another
in one turn therefore emits nothing. While any guard is on, the runtime
asks the browser to confirm leaving; the flag, decided by the last batch,
is the policy, so `beforeunload` needs no turn. No app callback runs there.

### In-place ownership

The engine's speed depends on Roc updating each piece of state in place. The
ownership law that makes this hold is:

- **One holder per piece of state.** Exactly one closure references a site's
  storage; the instance alone holds its plain store beside the site tree.
  Consuming and rebuilding each holder leaves the updated storage uniquely
  owned. The native runner also moves its instance out before an engine call,
  so its bookkeeping cannot retain a second store reference during a write.
- **A write doesn't fall back to the list that it writes.** `list.set(at, x) ?? list`
  holds the list while it is written, so it is copied. A write crashes where the
  index can't be out of bounds, or tests it first. The check's stage "shared
  writes" refuses the other form, also as the `Err` branch of a `match`.
- **The environment is moved, not shared.** A handler receives the context by
  value and returns it. A state's value moves into the environment for the
  reducer and comes back out, and the store moves into the root context and
  comes back out, so a reducer or an `update` sees its value uniquely owned.
- **The engine holds what it decodes or takes over itself, and then hands to an
  app's function,** until that function is done: an answer, a list that comes with
  an event, a message from outside. It doesn't hold what an app's function made.
  Nothing else holds such a new value, and Roc 0.1.0 gives a wrong result when a
  function uses it twice ([Compiler Limitations](../design.md#compiler-limitations)).
- **No earlier copy is kept to find a change.** States and cells do not keep
  the previous value for equality pruning, because that copy would be a
  second holder and every write would copy what it changes. What changed
  comes from the write. Pruning happens at holes, rows of a list and
  `derive`, where the values compared are small.
- **Earlier rows are bounded by the last writing turn.** A table's changes
  hold one earlier row per distinct key that turn wrote, or a whole-rewrite
  marker. Those rows may live until the next write of the table or disposal
  of its holder; there is no time bound and no earlier whole table is kept.
  Clearing releases them before the next turn's first modifier receives the
  uniquely held table. A row holding a large value is copied at most once
  while recording the first earlier value for that key in one writing turn. The
  next writing turn pays for releasing the previous record, O(J_previous);
  retaining changes delays that cleanup rather than making it constant.
- **A keyed write allocates only for what it stores.** An app folds
  `insert`, `put`, `replace`, `update` and `remove` over many keys, so an
  allocation of the write's own would be paid for each key. The function an
  app passes to `update` is the app's: when it captures a value, a build that
  is not specialized can still allocate for it at each write. How the shared
  write is written to hold this is a workaround (see
  [Compiler Limitations](../design.md#compiler-limitations)).

Patterns that hold this law against current compiler behaviour (returning a
rebuilt site from each branch directly, holding the instance and its sites
opaque over transparent bodies) are workarounds for upstream issues and are marked
as such in the code. They are not semantics. Holding the store beside the
sites is not one of them: the store is the instance's state, not a site's
storage, and it moves through the environments rather than being captured.
The law above is what the engine asks of the compiler, and the compilers the
platform is built with fall short of it (see
[Compiler Limitations](../design.md#compiler-limitations)). Through the host's box:

- with `--specialize=yes`, a keyed write of a table, a write of one element
  of a list in a store cell, a write of one in a local state and a small
  write beside them are all in place, in development and shipping
  (`--opt=size`) builds;
- with Boxy, which lowers those builds by default, the small write is in
  place and the other three copy the value written on each write; that is a
  defect of Roc 0.1.0 alone, and the nightlies since 2026-11-27
  cannot lower the fixture with Boxy at all (roc-lang/roc#13619). A table
  view's ordered keys are captured by a boxed site closure as a local
  state is, which the guard does not measure.

The allocation guard (`tests/runtime/write-scaling.mjs`, development and
shipping builds of one fixture, each named with its lowering) asserts the
writes that are in place in that lowering and prints each that is not,
beside its defect, so a regression fails and a fix shows.

The same law constrains apps. These patterns copy silently on every update:

- filtering or mapping a list that another reader still holds;
- keeping a large state below smaller ones instead of outermost;
- deriving projections that retain the whole state;
- a `set` of a value built from a reading of the same large cell, or an
  `update` whose function holds that reading. The reading is a second
  holder. An `update` by a function of the value alone is in place, as far
  as the compiler keeps the law above, except that a table's first write
  of a row in a writing turn copies that row once to record its earlier
  value.

Per-event allocation counts are how such a copy is caught; a soak's plateau
shows only what is retained.

Memory is reclaimed deterministically by reference counting: disposing a site
drops its closure, which releases everything it captured. The structure is a
tree of closures with no back-references, so there are no reference cycles.

## Values, Handlers, and Coordinated State

A layer or a cell describes a current value. An event describes an
occurrence. Equality prunes value propagation; it never merges two separately
accepted events. A report replaced before delivery was never accepted:
a source declared as a report states a value rather than an occurrence.

State lives in three places, and each is written in its own way:

| Place | Holds | Lives | Written by |
|---|---|---|---|
| Store cell | State more than one part of the app cares about | As long as the instance | A write (`set`, `update`) in a decision's list |
| Table (a store cell) | Rows edited by key and drawn sorted, filtered or long | As long as the instance | The table's operations, in a write of its cell or through a view row's `State` |
| Local state (`Engine.state`) | What one piece of the view cares about: whether a menu is open, the text of a draft | As long as that piece is mounted; `remount_on` starts it again | `State` reducers |

- **A handler is a pure environment transformer.** It runs only when its
  event fires, receives the payload, and answers the environment with its
  writes applied and the set it wrote.
- **Local state is written by reducers.** `update`, `update_by`, `set_value`,
  `set_value_by` and `on_result` are applied to the value the
  state holds at that moment. The same `State` API writes a table view's row, and
  `cell.state()` gives a component written over a `State` a cell to draw
  without knowing it is one.
- **A write to shared state is a value.** `cell.set(value)` replaces what a
  cell holds; `cell.update(f)` applies a function to it. Each is a
  `Write(st)`: which cells, and how. `update` hands `f` the value uniquely
  owned, which is what a large value needs; `set` is for a value that does
  not depend on the old one.
- **A decision is one pure function from a reading to a list of writes.**
  `Engine.handle(|payload| writes)` makes a handler of one and
  `Engine.react(|issued_for, res| writes)` a reaction. `handle_by(signal, ...)`
  and `react_by(signal, ...)` also give the function a reading of `signal`, taken
  once, when the event or the answer arrives and before any of the
  decision's own writes. A reading of several values is one `Signal` of a
  record: `Signal.map2` has the shape Roc's record builder calls, so
  `{ a: va, b: vb }.Engine.Signal` reads what both read.
  `Engine.does(writes)` is the handler of a list that needs neither the
  payload nor a reading. These constructors, the reducers `set_value` and
  `set_value_by`, and handler composition are generic over the event's
  payload: text, files or a later declared kind use the same family. A
  handler of one payload can attach only through a kind of that payload.
  A transition usually touches several cells that must agree. One function
  sees one reading and returns every write, so there is no order to get
  wrong; a reaction per cell would decide the same transition again for each
  cell, each from a different state of the others, and a wrong order would
  give wrong output with no error.
- **The write set is taken from the list.** The engine applies the list in
  order and reports exactly the cells it names. A handler carries no static
  write mask and nothing is declared twice. A decision that returns `[]`
  writes nothing, wakes no one and runs no pass.
- **Order inside a list.** Writes to different cells are each computed from
  the one reading, so their order cannot matter. Two writes to one cell are
  applied in order, and each starts from what the ones before it left: an
  `update` computes from it, a `set` or a reset replaces it, and a write of one
  cell after the reset of its group refines the reset ("start again, but with
  this"). A `set` after another write of its cell therefore loses that write
  without a word. The engine doesn't refuse it: whether a list holds two such
  writes depends on the data, and stopping the app would lose more than the
  write. An author avoids the loss with `update`, the write for every value
  that comes from the cell. The row operations of one list on a table apply in
  order too.
- **`also` makes two handlers one event.** `first.also(second)` runs `first`
  and then `second` for the same event as one transition: `second` receives
  the environment `first` returned, and the event reports the union of what
  both wrote. `Reaction.also` is the same for one result. It is how a local
  write and a decision are one event: a menu that closes itself and records
  the choice in a cell. The order is that of one list: a `set` composed after
  another handler's write of that cell replaces it. A decision composed second takes its reading from the
  environment `first` returned:
  `draft.update(|_| "").also(Engine.handle_by(draft.signal(), ..))` reads the
  emptied draft. Writes compose: whatever `first` wrote, a local state or a
  cell, a table's row included, is what `second` and its reading see. What
  is computed from state is not recomputed between them. A `derive` or a
  `resource` layer in that environment, and an `each` row's item, hold the
  value of the last pass, before this event, until the event's own pass
  recomputes them; a reading that combines a state `first` wrote with a
  `derive` of it therefore sees the new state beside the old derived value.
  A decision that needs a value computed from `first`'s write reads what
  that value is computed from, not its `derive`. Both handlers have the same
  payload type, including when that payload is the files of one event.
- **One event is one atomic transition.** All writes made while an event
  fires are in place before any observation runs.
- **A reset is a write the transition includes.** The generated reset of a
  feature's cells (see [The store](#the-store)) is one more write in the list
  of the transition that leaves the page. The engine cannot know that a
  transition should have included it; a pure test of the transition can.
- **A decision is tested as a function.** `store.after(writes)` applies a
  list to the store's starting storage in order, as a turn
  does, and `read(cell)` reads a cell of the result. A transition
  is checked by a top-level `expect` with no engine and no browser. Each
  `after` is one pure turn: a written table starts its record before its first
  modifier and retains the first earlier row per key for the list. The turn
  rearms exactly the table cells its writes name. Unrelated tables retain
  their last writing turn's changes. A decision may read the preceding
  inverse before building writes; the first modifier sees the new record.
- **Equality is an observation contract.** A successful `==` lets the engine
  keep the last emitted value and skip every downstream observation. It must
  imply that no observation can distinguish the two values. A conservative
  comparison that reports a difference only costs extra work.

Handler-level posts go through outboxes (`outbox(sender, body)` and
`outbox_cell` in `design.md`): each post of a turn is an occurrence queued in
issue order, so equal posts are sent without an app-level serial.

## Identity: Construction Site Within Explicit Scopes

There are no author-written node ids or event ids. Three identities serve
different purposes and must not be conflated:

- **Structural identity** is the construction site within a live owning scope:
  the path of child positions from the root through blocks, branches and
  rows. It governs the lifetime of local state, branches and rows.
- **Application identity** is a key within one site: exact text within an
  `each` site, the table's typed key within a view. It preserves a surviving
  row's state across changes to what the site draws, not across disposal or
  across independent sites.
- **A store cell** is its place in its store's description. It does not
  depend on where it is read or written, and it lives as long as the
  instance.

Rules:

- **Scopes contain positional shifting.** Branches, remounted bodies and rows
  are scopes, so adding or removing UI inside one does not shift identities
  in its siblings.
- **An `each` key is exact UTF-8 bytes.** No normalization, case folding or
  hash-only equality. A duplicate key within one site is a `contract`
  diagnostic naming the key and the site path; it is never an alias.
- **A table's key is a typed value.** A table, and every view of it, finds a
  row by the key's own equality and hash, never by a text made from the key.
  A key occurs once in a table by construction: `Table.from_list` answers
  `DuplicateKey(key)` for two rows with one key, and `insert` of a held key
  leaves the table as it was.
- **Engine ids are private.** DOM node ids, handler numbers, site ids, cell
  positions and effect ids are dense integers minted by the engine. Apps
  never see them; focus targets are named references scoped to the element
  that declares them. A reference's name is an address in the app's
  vocabulary, never a row's identity: rows are found by their keys. Two live
  references with one name are a `contract` error, and the empty name names
  nothing. An app may build a name from a row's key because a typed reference
  carried through the plain-data request channel would need a value registry;
  the duplicate check makes a collision an error rather than an alias.
- **Ids are recycled, never aliased across a live lifetime.** Freed node ids,
  slots and site ids are reused only after their owner is disposed. An event
  that arrives for a freed id finds no route and is dropped.

### Observable lifetime rules

| Change | State and effects | Rendered structure |
|---|---|---|
| Reorder a surviving key | Preserve its row state and active work | Move existing nodes |
| Insert or remove another key | Preserve unaffected rows | Insert or remove only the affected rows |
| Update an item, same key | Preserve the row; re-evaluate holes that read the row | Update only changed holes |
| Remove a key | Dispose the row's sites; stop their scoped effects (subscriptions, timers, operations on files on the page, jobs of tasks that say `on_dispose: Stop`); admitted requests, kept jobs included, reparent to the `each` site | Remove its node |
| Reinsert a removed key | A new row lifetime | Build new structure |
| Change an item's key | End the old row, create a new one | Remove and insert |
| Move an item between `each` sites | Dispose at the old site, create at the new | No cross-site transfer |
| Write a row of a table | Preserve the row in every view whose window holds it before and after; re-evaluate its holes that read the row | Update only changed holes; move its nodes if its place changed |
| Move a row of an ordered table | Preserve the row in every view whose window holds it before and after | Move its nodes: one `MOVE` within a window |
| A row leaves a table view's window (a scroll, a change of query, a move past the window's edge, removal from the table) | Dispose the row's sites, as for a removed key; its admitted requests reparent to the table view site. The table's row is untouched | Remove its node |
| A row enters a table view's window | A new row lifetime. Rows that enter in one turn are created from the first to the last, as a mount creates them | Build new structure |
| One event writes two of a table view's table, query and window | A row in the window before the event and after it is preserved; no row is created that the event does not leave drawn | One change of the rows drawn: move, remove and insert as the window after the event requires |
| Change a table view's query, or rewrite its table whole | Rows in the window before and after are preserved; the rest leave or enter | Move, remove and insert as the new window requires |
| Switch a branch or case | Dispose the departing branch; ancestors survive | Mount the selected branch |
| Change the key of a `remount_on` | Dispose the body; local state inside starts again; admitted requests reparent to the site | Remove the body's nodes and build it again |
| Hide a region with an attribute or class | Its sites stay live | Nodes stay |
| Write a store cell | The cell and everything mounted survive; its readers refresh | Update only changed holes |
| Dispose the root | Dispose everything it owns; the instance drops the store | Remove its nodes |

A turn decides each site's structure once, from what the turn left: a
`when`, `switch` or `remount_on` reads its selector or key once, an `each`
site reads its list and reconciles once, and a table view changes its rows
drawn once (see [One turn](#one-turn)). So no scope is disposed and created
again within one turn. A scope whose branch, case, key or row is the same
after the turn as before it is kept, whatever the turn wrote between: a
selector written away and back in one event, or a table's row removed and
inserted again by one event, leaves its scope as it was. A scope ends
within a turn only because its identity changed, and the scope created for
the new identity is new.

State that must survive filtering, pagination or route changes belongs in the
store: a cell, or a field of a table's row. Keeping a scope alive is never
inferred from a reused key, and there is no implicit `keep_alive`.

## Explicit Scopes and Disposal

A removal is animated only through a browser view-transition snapshot. The
runtime never retains a node after its `REMOVE` or `CLEAR`, because its id
may already name a new owner. A long exit that retains a live node is app
state, disposed by a later write.

Every site is a scope. Disposing it:

1. disposes its children in order (each child disposes its own);
2. releases registrations outside the node tables with `RELEASE`, including
   size and seen observations, before
   emitting `REMOVE` for its top-level nodes when its parent is not already
   removing an ancestor (or `CLEAR` when an `each` or view site is the sole
   child of its parent);
3. frees its node ids, routes, focus references and, for an `each` or view
   site, its site id;
4. stops its scoped effects (`CANCEL`): subscriptions, intervals, timers,
   operations on files on the page and jobs of tasks that say `on_dispose:
   Stop`, and drops queued follow-ups addressed to it (counted stale);
5. hands its admitted requests up as orphans, the jobs of tasks that say
   `on_dispose: Keep` among them (see [Disposal and
   reparenting](../design.md#disposal-and-reparenting)).

An observation on an element inside a row belongs to the row root, so one
`RELEASE` releases its observations without scanning other rows. Nested
sites dispose and release their own observations before an ancestor removal
or clear detaches them.

Dropping the site's closure releases its storage. Nothing is left registered in
the host or the runtime for a disposed scope: the runtime holds DOM nodes by id
and effect handles by id, and the commands above release both. A file handle
the scope's storage held goes when its last reference does, which disposing
the scope brings about unless a value outside it still holds the handle.

A table view site is a scope as an `each` site is, and each row it draws is a
scope. A row is disposed when it leaves the window, whether or not the table
still holds its key: what was the row's own goes, and the table's row stays.
A table view site that is disposed drops its view; the table and its changes are the
store's and are not touched.

The store is not a scope. Its cells are never disposed while the instance
lives, and no disposal starts one again: only a write does. A reaction
reparented from a disposed scope therefore writes cells exactly as it would
have, while its writes to the scope's retired local state are skipped.

**Leak invariant:** after any sequence of events returns the UI to an earlier
shape, live allocations, live effect ids, live file handles and Wasm pages
return to a plateau.
Soak runs assert it natively and in Chrome.

`on_cleanup(name, value, plan)` is a site that renders nothing and reads
nothing while it is live. When its scope is disposed it reads `value` in the
scope's last environment and turns it into commands with `plan`, in the
disposing turn. A plan returns a list of `Command`: the tag union of the
requests that are emitted and forgotten (history, title, storage writes,
focus, port commands, saves) and of nothing else. A request that awaits a
result would outlive its owner, and no value of that type is one, so a
cleanup that asks for one does not compile. The rule is the type's, because
a check made when a scope is disposed would first run in whichever branch
closes last. The engine turns each command into the request it issues with a
total `match`. A function that builds a command (`File.download`, a port
command's `send`) is typed by the one tag it returns, so its value fits a
list of requests and a list of commands alike. Cleanup runs are counted per
name in the engine's work record (Appendix B) so specs assert them
(`expect-cleanup`); `cleanup(name)` is the form that only counts.

## Propagation: Turns, Ordering, and Pruning

### One turn

Every external input — a DOM event or an effect result — is one *turn*, and
no app can tell otherwise. A platform may give the engine several effect
results together ([Answers that share a turn](#answers-that-share-a-turn)):

1. **Route.** A static node's route gives the site path and the handler number
   comes from the event record; a row node gives its site's path and the
   slot. An event for a freed node is dropped without touching state.
2. **Fire.** The event travels down the path. The instance moves the store
   into the root context, and each layer the event passes moves its value
   into the environment. The owning block runs the handler. A reducer is
   applied to the local state it names; a decision takes its reading and
   returns its list of writes, which are applied to the store in order. The
   handler answers the environment and the exact set of layers and cells it
   wrote. An open-state event first records the browser's value in its paired
   shown hole and marks that hole dirty, before running the handler. This is
   a browser fact, not a write to an application cell or local state.
3. **Settle.** The environment travels back up and each layer takes its value
   back. A state layer the event wrote, with nothing written above it on the
   event's path and no cell written, starts the event's pass at its own
   site: it refreshes its own subtree there, so a write to one local state
   never visits the readers of a sibling at the same depth. A written layer
   that has something written above it (an outer layer, or a cell) hands
   its write up and waits at its site for that write's pass. An
   asynchronous layer that an answer changed refreshes its own subtree at
   its site. The instance takes the store back from the root answer.
4. **Changed pass.** If the turn wrote cells, the instance moves the store into one root `Changed`
   pass with their signature. Each site refreshes the holes that read
   something in it and descends only into children that read something in
   it ([The index of a block's readers](#the-index-of-a-blocks-readers)). When the pass reaches the site of a layer that waits, the layer
   joins it: the site adds its own layer to what the pass carries, for its
   own subtree. A table view site reads its table's changes here, with its query
   and its window, and changes the rows it draws once. A waiting layer the
   pass did not reach has no reader in common with it, since nothing in its
   subtree reads what the pass carried. The site that started the pass (the
   root for a cell, otherwise the outermost written layer) then sends a
   walk down the event's path, which refreshes each such layer's subtree
   at its own site. An echoed shown hole joins the ordinary pass when it
   reaches its block; otherwise the same path walk reaches that one marked
   hole, including beyond an equality-pruned derive. It is evaluated once,
   after all writes and derives above it. With no writes and no echo, a turn
   runs no pass. No sibling is visited to discover an echo.
5. **End of turn.** When the pass has refreshed every reader, the root site
   rearms, in the store the instance moved into the pass, exactly the table
   cells the turn wrote, retaining their changes
   until the next writing turn's first modifier. When no table was written,
   that is one test of the turn's signature against the tables' bits. Sharing
   a signature bit does not rearm an unrelated cell. A table the turn wrote
   is rearmed whether or not a view draws it. The reference names the turn mounted or renamed are
   checked for duplicates, after every departing reference has been removed
   and before focus is resolved. Then focus requests made during the turn are resolved to
   node ids and emitted, and follow-up turns queued by the turn run next, in
   order.

### Answers that share a turn

Answers often arrive in groups: a pool of workers finishes many jobs while the
page draws once. With a turn each, a page that shows a count evaluates and
sends it once an answer, although only the last value is ever seen. So a
platform can `collect` answers and `settle` once. `collect` runs an answer's
handler. It writes cells and layers, and every written layer waits at its site.
`settle` refreshes the readers of everything written: one root pass for the
cells, a walk down the path of each answer that wrote layers, then one end of
turn. Each answer keeps its own path and set of waiting layers, because two of
them can write layers at the same depth of different scopes.

**The rule.** The final view, the requests and commands, and the order in which
they are asked for are what a turn for each answer gives. One thing differs when
all slots for requests are taken: a post that waits may be sent after what the
later answers of the group ask for. With a turn each, it takes the slot that the
first answer frees before the second answer's readers ask. The values that only a turn in between
would have shown are not evaluated, and are not sent. That is safe only while
no site could have noticed such a value. The sites that could are these, and
each records what it notices when it mounts:

| Site | Notices | Without a refresh |
|---|---|---|
| `watch`, `watch_latest`, `watch_changes` | what it watches | a value it would have asked for is skipped |
| `resource` | its input | a request is not made, or not superseded |
| `when`, `switch`, `remount_on`, `placeholder` | what decides the scope | a scope that goes and returns keeps its state and never repeats its requests |
| `each`, table views, when a row has sites | the source of the rows | the same, for a row |
| any of these under a `derive` | also what the `derive` reads | a reaction reads a derived value that is out of date |

These sets are joined into one mask as blocks mount, so a mount does no pass
for it and a site adds one word operation. The mask never shrinks: a bit of a
site that is gone costs a question, not an error. A branch counts even if no
request is in it now, because the branch that is not built is not known.

When an answer writes something in the mask, the instance asks before the next
answer fires. No question follows the last answer of a group, so an answer that
comes alone evaluates what it does in a turn of its own, and requests less than
1 KB more, whatever the size of the page. An `Asks` message goes to the sites
that read what was written, and each compares its value with the one it last saw.
Each value read for that counts as an evaluation, whatever the comparison finds.
Many answers write a value that is equal, and those need no refresh. If a site finds a difference, the engine settles what it has
collected, and the next answer starts on a view that is up to date. A layer
in the mask is refreshed without the question, since its value is on the
answer's path and not in the root.

How much this saves depends on the app. Two examples of roc-native-macos, driven
on this engine with stand-ins for their requests, took these turns and hole
evaluations, with those that the questions made:

| App | One by one | In small groups | All that arrive together |
|---|---|---|---|
| Checksum, 64 digests | 64 turns, 704 | groups of 8: 9 turns, 486 | 2 turns, 458 |
| Mandelbrot, 2 passes of 20 bands | 40 turns, 291 | groups of 5: 8 turns, 99 | 2 turns, 33 |

Checksum's extra turn is its first answer. An outbox was a value of the store then,
and that answer emptied the one that its request sites read. Before each later
answer of a group they were asked about it again, which took two evaluations. An app that starts its next request
from each answer gains nothing, because each such answer needs a refresh.

An answer is dropped as stale by the same test as in a turn of its own. No
other input can come between `collect` and `settle`: a page event, an ingress
or a result that arrives alone is then a contract error, so a platform settles
first. `fuzz/shared-answers` gives the same answers to two copies of a page,
one by one and in groups of random sizes, and compares sites, layers, rows,
shown values, requests and their order after each group.

### Glitch freedom and ordering

Every write of a turn is in place before any site refreshes: a decision's
list is applied whole, and handlers composed with `also` run to the end,
before the environment starts back up. So no hole, branch, row or effect site
ever observes a partial write set.

Within a pass, order follows nesting: a `derive` layer is recomputed, and a
`resource` layer begun for a changed input, before anything below it reads
it; a branch decision is made before the branch's holes are refreshed; an
`each` site marks rows for outer-layer and selection changes before
reconciling its list, and a table view site brings its view up to date before it
touches a row, so a row created in this turn is evaluated exactly once.

One pass settles everything an event wrote on its path. When one event
writes more than one thing there, such as a local state and a cell through
`also`, or two nested layers, the pass starts at the outermost write: at the
root for a cell, otherwise at the outermost written layer's own site. Each
layer written below it joins the pass where the pass reaches its site: the
site adds its layer to what the pass carries, for its own subtree. Order
within the pass follows nesting, so when the pass reaches a reader it
carries every write of the event that the reader can read, and every
`derive`, `resource` and row above the reader has followed them. A reader of
two written things is evaluated once.

Two passes, one for each write, would break this in either order. With the
inner layer first, a reader below it that also reads something derived from
the outer write (a `derive`, a `resource`, a row's item) meets the new inner
value beside the old derived one. With the outer write first, a reader of it
and of a `derive` of the inner layer meets the new outer value beside the
old derived one. Each is a pair that never held: a text would be written
twice, and an effect site would issue a request for it.

A layer's bit is added at its own site and nowhere above it. A layer is
readable only below its site, so nothing outside its subtree can need it,
and no reader of a sibling layer at the same index is woken. A waiting layer
the pass does not reach has nothing in its subtree that reads what the pass
carried, so no reader is shared between them. A walk down the event's path
after the pass refreshes that layer's subtree at its own site, where the
layers written below it join in the same way. The walk visits the sites on
the event's path and evaluates nothing outside the subtrees it refreshes.

The walk follows the event's path by child positions, not by identities,
and the turn may have changed what lies on it. Positions change only where
the turn built a scope: a `when`, `switch`, `remount_on` or `placeholder`
that built its block, in the pass or in a refresh the walk made, or a row
the pass created, which may take the slot of a row it removed. Below such a
site the event's positions name what the new block holds, not the event's
path, so the walk never enters a block the turn built: a site that chooses
its block stops the walk when it built that block after the event came down
through it. Nothing there waits, since the block was built from the values
the turn left. Rows of one `each` or table view share their template, so a
new row in a reused slot has the old row's positions down to its first
site that chooses its block, which was built with the row and stops the
walk; a slot that holds no row ends it, and a kept row keeps its slot
wherever it moves. A written layer whose scope the turn disposed is not
refreshed anywhere: its value goes with its scope, as if the write had
never been made, and it counts nothing in `dirty_source_roots`. Nothing is
lost that a reader could see, since a layer is read only inside its own
scope, and the event's writes to cells and to surviving layers stand.

Effect results and follow-ups are turns of their own, applied in arrival
order, except that a report replaced in place keeps the place of its
source's waiting entry. Which of two concurrent results should win is application state, never
a host inference.

### Equality pruning

Pruning happens at observation points:

- every hole compares its new value to its last observation: a command, or
  the browser value an open-state event echoed;
- `each` compares a kept row's new item to its old item;
- `derive` compares its recomputation to its last value;
- `resource` compares its layer after each `pending`, `update` and `resolve` to its
  previous value, and `gather` the job that was written;
- `when`/`switch` compare the selected branch, and `remount_on` its key;
- a table view site and an ordered view site compare their query and their
  window with the ones they hold;
- effect sites compare their watched value.

States and cells do not prune on write: a handler that returns an equal value
still reports what it wrote, and the readers below prune. A table does not
compare either: a keyed write records its row whether or not the new row is
equal, a view marks the row, and the row's holes prune. This is deliberate
(see [In-place ownership](#in-place-ownership)).

### Re-entrancy

Synchronous browser callbacks raised while JavaScript applies a batch, or
while Wasm runs, never re-enter the engine. They are queued and delivered as
their own turns after the current batch.

The runtime's ingress queue has two budgets of 4096 entries each. Entries
*waiting* were queued while the runtime was idle: reports waiting for their
frame, one replaceable entry per source. An idle input that finds 4096
waiting drains the queue early (rule 6 below), so the number of sources,
which follows the app's data, never causes a poison. Entries *raised* were
queued since the runtime last left idle, while a turn ran or a batch was
applied; when the runtime returns to idle, whatever is still queued is
waiting. A raised entry beyond its budget is a feedback loop between the DOM
and the engine. That overflow is not refused event by event (which would
drop non-lossy input or strand an in-flight id): it poisons the runtime with
class `resource_limit`, reported like any other fault, and waiting entries
never count towards it. A full raised budget while a marked batch waits for
its view-transition callback instead forces that batch to apply and drains
the queue. Early effects and DOM application retain the ordinary busy
overflow rule. The queue therefore retains at most 8192 entries. A drain
never returns the runtime to idle holding more than 4096: it delivers the
oldest early instead, which only a drain cut short by a view transition can
need.

A drain delivers at most 4096 turns for raised entries; reports that waited
for their frame spend none. A loop that raises only one further event per
turn never fills the raised budget, but still cannot settle: its 4097th
raised turn in one drain poisons with `resource_limit`.
The native runner keeps the same two budgets and the same drain budget for
the inputs one step raises.

### Reports and occurrences

A report source states a current value. `OnlineChanges`,
`VisibilityChanges`, `MediaChanges(query)`, `StorageChanges(key)` and port
subscriptions declared `Latest` are report sources, identified by request id.
An awaited HTTP, upload or fetch request whose reaction asks for progress is
also a report source, identified by its request id: its progress reports do
not retire that id, and its final result is an occurrence. Other sources join
only through a declaration that states their identity and which results are reports.
An `on_pointer_paced` move is identified by its declaring element, handler
number and pointer id. Element identity, rather than a recycled node id,
keeps a new element's reports separate; two pointers never replace each
other's moves. Scroll reports are identified by element and handler; size
and seen reports by element and kind. Media uses its subscription id.
Several observer entries for one target enter in callback order and the
report index retains the newest. Disconnected targets are skipped.
Clicks, key presses, input, change, submit, focus and file events, final
request results, `Every` port messages, subscription `Closed` and `Threw`,
interval ticks and `Popstate` are occurrences. Their repeated occurrences
remain distinct. A `Latest` message represented by `PortFailed(TooLarge)`
is still a report; another message can replace it and the subscription
continues.

A report's payload is fixed when reported, never read again at delivery.
The runtime applies the declared delivery policy through one ingress queue:

1. A report source has at most one replaceable entry, reached through its
   source index. A newer report replaces that entry's payload in place,
   keeping the source's position. A quiet source needs no index entry.
2. Queuing an occurrence pins all earlier reports in O(1), by advancing
   the index's epoch. A later report from a pinned source starts a new
   entry behind the occurrence.
3. Reports raised while idle wait for `requestAnimationFrame`, with one
   `FRAME_WAIT_MS = 100` timer alongside it. Whichever fires first drains
   the queue and cancels the other. When `environment.visible()` answers
   false, a microtask drains at the end of the reporting task instead.
   A busy runtime waits until its batch has applied. A drain whose turn
   starts a view transition stops there: the reports left behind wait for
   the next frame, which is requested at once. Size reports drain when
   their ResizeObserver callback returns: it runs after the frame drain and
   before paint, so another frame would paint the old layout once.
4. An occurrence joins the queue and drains it immediately in order when
   idle. Click commands therefore retain user activation. While busy it
   waits for the batch's ordinary drain.
5. Delivery is an ordinary turn through the event or result's existing
   entry, and removes its index entry.
6. A report that finds 4096 waiting while idle is queued, and the entries
   ahead of it are delivered early: the oldest becomes the initiating turn,
   the report takes its freed slot, and the older entries then drain. The
   report keeps its place and waits for its frame unless an occurrence
   pinned it. The number of sources can follow app data and never causes a
   poison merely because reports waited for a frame.

An occurrence arriving at a full waiting budget also drains in order. The
oldest entry becomes the initiating turn; the occurrence occupies its freed
slot and pins earlier reports before that initiating turn runs. Inputs the
initiating turn raises join the raised budget behind it. This preserves
both budgets and the order of reports raised during delivery.

An occurrence follows every report queued before it, each with its newest
value from before the occurrence, and precedes every report raised after
it joined. Entries leave in the order they joined the queue, and a
replaced report keeps its entry's place, so a source keeps the place of the
report that made its entry. Three things take a report out of this order
without delivering it: `CANCEL` of its source, a DOM report whose target
was disconnected or whose element no longer declares its handler (below),
and a poison, which discards the queue.
`Every` port messages enter ingress when their subscription's turn comes,
not when the handler emits: a report raised between emit and that turn is
delivered first. This retains the bound on port traffic; an app needing a
single order sends both values on one subscription.

A `StorageGet` callback reads storage when it runs, after the preceding
ingress and batch focus work. Its answer is then an occurrence. The native
runner likewise defers the read itself, so a queued occurrence that writes
storage before the callback is reflected in the answer.

`CANCEL` makes all waiting reports of its request or subscription dead and removes
its source index entry. Draining skips them without delivery or stale
counts. A waiting DOM report follows the
existing element and node identity checks; a new element with a recycled
id cannot replace an old element's report. Poison and unmount discard the
queue and index and cancel scheduled drains.

The frame lets reports from separate browser tasks meet before the page
draws. Hidden pages use the microtask because background timers can be
throttled; the 100 ms timer bounds waiting for a visible page given no
frames. It is a runtime liveness bound, not a mount option. There is only
one frame request and one timer, and the source index is bounded by the
ingress queue. These policies change neither engine turns nor wire bytes.

In `manualEffects` mode reports wait for `releaseReports()`. Spec runners
release after each report step unless `hold-reports` is in force, so a
step is its own frame. An occurrence inside a hold still drains reports
ahead of it and leaves the hold in force. A hold and the replacement count
belong to one document: nesting a hold, releasing without one, ending a
spec while holding or leaving the document while holding is a step error.
`manualWork` and `manualIntervals` alone leave reports on the browser's
frame schedule.

### Cost of a mounted view

A page is mounted from descriptions that are thrown away in the same turn, so
what one view allocates is what a page of them allocates. The complexity
budget below does not see it: a page grows in proportion to its views, however
much each one asks for. These rules keep the cost of one view small.

- **A name is one text and one word.** A name keeps whether it holds an ASCII
  capital, which decides if an HTML element reads it in another case. An
  ordinary name is therefore resolved without building it again. A namespace
  or a prefix is boxed, because few names have one.
- **An attribute is no wider than a fixed one, a name and a text.** Every
  form takes the room of the widest, and authors copy lists of attributes as
  they build them. A signal, a value paired with its handler and an edited
  value are boxed. A handler is not, but what the few handlers of a shown
  control hold more than the others is, so a handler is no wider than a
  fixed attribute.
- **An element keeps the list its author gave it.** Only an element with a
  paired attribute or with `EngineHost.attrs_s` gets a new list, where the pair
  is its value and its handler, and `attrs_s` is its attributes.
- **A check says what is wrong, and not where.** Only a refused element is
  given a place, by whoever mounts it. A function that describes the place
  would hold the whole description of every element that passes.
- **A site is described by two functions**, one that mounts it and one that
  answers for it without mounting: what it reads, and for a site of branches also
  which one it shows and the template of one. A build of general functions
  allocates every function of every site, so a third answer is another case of
  the second one.
- **An element's own lists are walked by position.** A `for` loop allocates
  its iterator in a build of general functions, three for each element. The
  holes and the nested sites of a row and of a branch in it are walked in the same way,
  because a `for` allocates for an empty list too.
- **A list has room for its rows before they are placed.** The number of rows
  that a site mounts with is known, and a list that grows a row at a time copies
  what it holds at each step.
- **A check walks a list only when it has to.** The handlers of an element
  are compared when it has two or more, and the reports of its children are
  collected when one of them has a range.
- **A text goes into the commands as a whole.** A loop over its bytes
  allocates an iterator in a build of general functions, so `Text.append` has none.
  It doesn't copy a short text into a list first, which `Str.to_utf8` does.
- **The commands of an element, an attribute, a text and a listener are
  written directly.** The other commands go through `emit_op`, whose `write` is a
  value that a build of general functions allocates.

The same holds for a turn that changes many rows, which passes the sites
between a row and its view:

- **The place of a child that is being called holds no function**, because a
  function allocates (`Core.vacant`).
- **A site lets go of its block before it hands it on.** While a site still needs
  the value of its layer, it holds everything it kept, its block too, and the
  write of a hole then copies the list of all its holes. The value is therefore
  moved into the context of the block, and taken from there for the next instance.

`fuzz/mount-cost` mounts a page with fewer and with more of one part, and
holds the allocations and requested bytes of each part added to a limit, in
`Scaling.mount_limits`. The limits are for a build of general functions
(`--specialize=no`, the default of `dev` and `size`). A specialized one passes
values directly that this one boxes, and is not measured. The same gate holds one turn that
writes a plain cell, in a store without a table or a selection, so that no
turn pays for a feature that its app does not use. `fuzz/row-cost` holds a row of
a list, the same row with a branch, and that branch outside a row in the same way. `fuzz/turn-cost` holds what
a state on the way to the changed text adds to a turn, and what another text beside
it adds, which is nothing. It holds the same of another drawn row, beside a turn in
one row of a list or of a view, and of another state in the body of a
`remount_on` or in a branch of a row that has up to 64 of them. A post in one row costs nothing for the other rows that have an outbox of
their own, and each post of a turn whose request finds a free slot has a limit.
A write of one row of a table tests no reader of another row, whose
branches read their own row; the 24 bytes that it asks for each are the entries of
the table, which Roc 0.1.0 copies (design.md, compiler limitations). A limit is not a known defect: a
change that lands below one lowers it. The gate prints each cost beside its
limit.

### Complexity budget

The scaling claim must hold in the data structures. N is the total mounted
tree, R the readers (holes and sites) of what a turn wrote, L the row count
of the affected `each` site, K the rows whose item or position changed, T
the rows of a table, W the rows a view draws (its window) and J the distinct
keys a turn wrote in a table.

| Operation | Budget | Forbidden |
|---|---|---|
| Apply a marked view-transition batch | Two reads of the command bytes; browser capture follows the document and each named element | claiming browser capture costs only the changed set |
| Route an event to its handler | O(path depth) | scanning nodes or sites |
| Mount or release a document key handler | One lookup by its node | visiting another handler; a limit on how many are live |
| Dispatch a document key | The host looks its chord up and asks the handlers that declare it or hear every key. The engine then routes the event | visiting a handler of other chords; scanning nodes or scopes |
| Build a pointer's zone payload | One browser hit test, then O(ancestor depth) to the nearest zone | scanning every zone or keeping a registry of zone values |
| Write a local state | O(R) evaluations, plus the blocks and rows on the path to them, all inside that state's subtree. A block or a row template of more than 32 readers visits only the readers of the write; a smaller one tests each | visiting the readers of a sibling state; work that follows the width of a block or a row; writing an index in a turn |
| Write a store cell | O(R) evaluations, plus the blocks and rows on the path to them, visited as for a local state, whatever the depth of the writer | carrying the cell through the scopes between; comparing the cell's value |
| Collect an answer that shares a turn | Its handler, plus a question to the sites that notice what the answer before it wrote: one evaluation of each site that reads it, until one finds a difference. A refresh only where one does | evaluating a hole; visiting a site that notices nothing; a question that no answer follows; a copy of what the earlier answers of the turn recorded |
| Settle collected answers | One evaluation of each reader of any of their writes, plus a walk of the path of each answer that wrote layers | work for each answer at the readers of a cell |
| Write several things in one event (`also`) | One evaluation of each reader of any of them, O(R) over them all, plus a walk of the event's path, O(path depth), for a written layer the pass did not reach | evaluating a reader of two of them twice; visiting the readers of a sibling layer at a written layer's depth |
| Apply a decision's list | O(writes), plus a check of each replacing write against the writes before it | declaring the write set apart from the list |
| Keyed selection change (`keyed`, `keyed_maybe`) | 2 rows re-evaluated, found by two lookups in the site's index | O(L) or O(W) row re-evaluation |
| A turn that writes J keys of a table read by `keyed_table` | J lookups in the site's index and at most J row evaluations when J is less than the rows drawn; otherwise O(W) evaluations that prune | a copy of the table or of an earlier set; a comparison of two sets; a pass over the table |
| Select, add or take out J keys of a table's selection | J lookups in the table, a copy of the chunks of the set they are in and of the list of chunks; at most J row evaluations when J is less than the rows drawn and few enough to be named; otherwise O(W) evaluations that prune | a pass over the table or the selection |
| A turn that writes J rows of a table with a selection | O(J), for the rows that left and those that `selectable` must judge | a pass over the table |
| Rewrite or replace a table with a selection | O(T) while a row is selected, and nothing more than without a selection otherwise | a copy of the old rows |
| `when`/`switch` flip, `remount_on` key change | O(disposed + mounted subtree) | rebuilding siblings |
| `each` list change | O(L) key and item comparisons, O(K) row evaluations and DOM commands | O(L) row re-evaluation or rebuild; O(L²) planning |
| Accept an edit of an `attr_edited` text of n bytes | Decode and compare the text, O(n); one evaluation; no command | sending the text back |
| Refresh an echoed shown property | One paired hole, in the ordinary pass or its path walk | refreshing siblings or discovering changes from DOM state |
| Re-show controls after a row move | O(shown addresses in that row), in recorded show-intent order | scanning all descendant nodes or all rows |
| Row event | O(1) to find the row (slot from the node id) | key or list scan |
| Keyed writes to a table, per table view | Per written key: two placements with the query, a search of the ordered keys and a move inside one chunk. O(W) more when a change reaches the window. O(J) row evaluations and DOM commands at most | a pass over the table; a comparison of two lists of rows; a copy of the table |
| A move of a row within a view | O(W) | O(T) |
| A write of an ordered table (`insert_at`, `move`, `remove`) | O(chunk + T/chunk) to place the key, and one log step | moving or renaming other chunks' keys; a rewrite of ranks |
| A keyed turn of an ordered table, per `ordered_view` | One lookup of the place of each key placed, O(J (chunk + T/chunk)); O(W) more when a change reaches the window; O(J) row evaluations otherwise | a pass over the table or its order; a copy of the order |
| A keyed turn of an ordered table, per `ordered_view_where` | Per key written or placed: a call of `keep` and, if placed, a removal and an insertion beside a neighbour in the table's order, or a binary search of that order if the view holds neither neighbour, O((chunk + T/chunk) log T); O(W) more when a change reaches the window | a pass over the table; a sort |
| Mount, scroll, rewrite or miss writes of an `ordered_view` | O(W + T/chunk) | O(T) |
| Change an `ordered_view_where`'s query, rewrite its table, mount it | O(T) with `keep`, in order, no sort | — |
| Change a table view's window | O(old window + new window), plus the chunk count to find the position | touching the ordered keys or the table |
| Read the keys at windows of a view's order (`view_ranges`) | O(keys returned), plus one pass over the chunks of the order for windows in ascending order; one evaluation, of the page's handler | reading the table; evaluating, creating or moving a row; an array of the whole order |
| A gesture on a view that selects rows (`row_gestures`) | O(keys selected or taken out), plus a lookup of each end of the range, O(log T), when the order changed, and one pass over the chunk ids of the order for each row that is found by its place, O(T/chunk); looking for the next row that can be selected reads the keys it passes over; `Everything` is O(T); `Activate(Focus)`, `Show`, `ToggleFocus` and a step from the last block read the keys up to the last selected row that the view shows, O(T) if it is far away or the query hides them all, when more than 16 keys are selected and the focus row is not selected or not shown; `Menu` on a selected row is a lookup of each selected key, or O(T) when more than 16 are; `Lift` is the same, and `Drop` reads the keys that were lifted and those that stand below the gap | reading the range or the table, except the selected rows and the headings around the range at the first extending step after the order, the table or the selection was changed otherwise, or at a new end; evaluating a row that did not change |
| Change a table view's query, rewrite a table whole, write more than a fixed fraction of a table's rows in one turn, mount a view | O(T) to filter, and a sort of the rows kept | — |
| End of turn | O(exact write-set words + written cell IDs), with expected constant lookup in the construction-time table-cell index; only written tables rearm | visiting every table cell, a view, or the rows of a table |
| Dispose a scope | O(scope size) | work outside the scope |
| Admit, deliver, cancel or refuse one request; let one wait, send it or drop it; a stale result | An expected O(1) lookup in the in-flight table, keyed by request id, and O(log owned) forks of the index of the requests one owner waits for, of which taking one out rebuilds the same path; what the request held is released in that turn; an exclusive key is one lookup among those in use | a pass over the in-flight table or the requests that wait; unbounded tables |
| Issue the requests of a step; dispose a scope that owns requests | O(requests issued) and O(log owned) to join them to the index; O(requests it owns) to cancel or reparent them | O(owned × in-flight) |
| Mount, rename, dispose or resolve a reference | One map lookup per affected name; duplicate checks visit only names touched by the turn | scanning all references |

`each` is honest about its cost: comparing a new list value with the site's
columns is linear in the list, as any keyed reconciliation of a list value is.
What it must never do is evaluate or rebuild unchanged rows. A list whose
rows are edited by key at a size where that comparison matters is a table,
whose writes name their rows.

A table view is honest about its costs too: a rebuild is linear in the table, and
a move is linear in the rows drawn. What it must never do is pay the table's
size for a keyed write.

Calling one Roc closure is not a constant-time guarantee for its body; reducer,
comparison, key, `keep` and `sort` costs count toward the operation's budget.

## Components

A component is a *type module*: a type, the pure operations on it, and a
view. Roc organises code around types, so the unit of composition is the
unit the language already has. A component is not a site: the engine mounts
the elements its view returns and knows nothing else about it.

- **The type is the component's state.** It is opaque to everyone else, and
  every change to it is a pure function on the type, tested with a plain
  `expect`.
- **The view is handed the cells it uses.** Shared state reaches a component
  as a props record of cells, and the view is generic over the store and
  over its context: `view : Props(st) -> Elem(ctx)` with
  `Props(st) : { story : Cell(st, Story), session : Cell(st, Session) }` and
  `where [ctx.store : () -> Engine.Reach(ctx, st)]`. The record says exactly
  which shared state the component reads and writes. Because the view names
  no store and no fixed context, it works at any depth, in a row, and in another
  application.
- **Private state stays local.** What only the component cares about is an
  `Engine.state` in its view. It needs no entry in the store, cannot be
  reached by code that has no business with it, and starts again by itself
  when its piece of the view is disposed, or when a `remount_on` around it
  changes key.
- **A feature describes its own cells.** A module exports a description of
  the cells its component needs, with a reset where they should start again,
  and the application nests it in its store.
- **Only a module that composes components imports the store.** The store's
  description names each component's type, so the store's module imports the
  components; a component that imported the store back would make the two
  import each other. The composing module (a page, the application's root)
  imports both and hands each component its cells. Passing is one level
  deep: a cell needs nothing to reach a deeper scope, so nothing is threaded
  through the scopes between.
- **Nothing is sent upward.** There is no action type and no outward
  channel. A component that must tell the rest of the application something
  writes a cell it was handed, in the same decision as its own change, or
  runs a handler or a reaction it was handed, composed with its own by
  `also`. What it needs from above arrives as ordinary values in its props:
  values, cells, an element to place, a handler.

A view has no fixed environment: it is typed over the context it is used in,
so the compiler specialises it for each context type it is mounted under.
That is what lets one view read the store and be drawn in a row with no
ceremony. Its price is code size, since a view used under many context types
is compiled for each; that cost is carried with the compiler issues (see
[Compiler Limitations](../design.md#compiler-limitations)) and the open question on
code size.

What the types do not catch: a component handed the wrong cell of the right
type compiles. A view generic over the store accepts any cell of the type it
asks for, which is what lets a component be published (Goal 2). Two cells of
one type are told apart by a spec or by a pure test of the transition, not
by the compiler.

## Platform boundary

The engine stores the application state and emits one command batch for each
successful host call. A call moves the opaque engine state and the reusable
buffers into Roc. A normal return gives those values and the complete batch
back to the host. A trap abandons the instance and publishes no commands. The
host may report diagnostics and bounded debug text separately.

The first call after the mount lets the mount's command buffer go and allocates
a new one, so a page doesn't keep the memory of its mount. Every later buffer is
kept and used again, whatever its size, so a turn never allocates more because
the batch before it was long. The host holds one buffer and the page another, for
collected answers, which write commands before the host gives a buffer again. They
change places when the answers settle. The cost is that a page that writes one very large
batch after its mount keeps that buffer until it closes. That is also so when it
mounts a loading screen first and then draws its data, and when a cold start
runs its first reactions in the acknowledgement. The `long-batch` case of
`cell-turn-scaling` holds this, and `effects-scaling` between answers.

A platform names a resource with an opaque refcounted `HostHandle`. The host
mints its box in the platform’s bounded typed heap. Roc drops the box when its
last reference goes away. The host then retires the slot and the platform
releases its object after the batch and its effects have resolved any
references to it. The platform checks the resource kind at decode. The engine
uses the box’s token for transport and resource identity.

A platform request carries its kind, operand bytes, handles, lifecycle policy
and typed result reader. An unawaited command carries only its kind, bytes and
handles. The engine schedules both, while the platform owns the meanings of
the operands and results. Each admitted request retains its reader and
issued-for value with the owning scope. A kept request reparents with both.
A platform that shares its service vocabulary with a peer frontend can unwrap
a constructed `Ask` through `EngineHost.unwrap_ask`, inspect its encoded
service request or command operands through `EngineHost.service_request_data`
and `EngineHost.service_command_data`, and feed outcomes back into its reader
through `EngineHost.service_result`.

### Admission and result delivery

A service declares disposal, supersession, eligibility for `keep_current`,
delivery and an optional exclusive key. A request with `Parts` delivery has any
number of answers, of which the last ends it. It has a slot like a one-shot and
waits for one when it is posted, where a `Subscription`, which can go on for
good, has a slot of its own kind and never waits. A one-shot with `OneShotWithProgress`
delivery may produce non-final service frames (`Services.Update`, carrying the
platform's tag, payload bytes and owned handles, beside `Answered` in
`Services.Outcome`) until its terminal result. A non-final frame keeps its
request live, bumps the progress-report counter rather than the final-delivery
counter, and is discarded as stale when its request was superseded or retired.
A site opts in at a sampling interval (`every_ms`, defaulting to 100 ms and
clamped to at least 16 ms), which the engine emits on the service command so the
host bounds reporting rate. `EngineHost.resource_with_updates`,
`EngineHost.follow_with`, `EngineHost.follow_when_with` and
`EngineHost.gather_with` fold non-final frames into a platform-chosen layer or
per-job state type while leaving `Engine.Remote`, `Engine.JobState`,
`Engine.resource` and `Engine.gather` unchanged for callers that do not opt in;
`EngineHost.with_updates` attaches a frame reaction to `watch`, `watch_latest`,
`keep_current` or `on_post`. A kept request on an updating resource is
reparented on disposal with its updates. What they would write is the retired
layer, so each is only counted as skipped. A subscription retains its route through nonterminal results.
Cancelling a route releases the engine’s ownership immediately.

The engine checks site restrictions before admission, including the ban on
subscriptions and requests answered in parts in `keep_current`. It then checks local and deployment refusal,
exclusive-key collisions and the in-flight bound, in that order. Each refusal
takes a request id and queues its answer as an ordinary follow-up without
publishing the request. At the bound a posted request waits for a slot instead
(design.md, "Bounds"). The exclusive keys of requests in flight and of those
that wait are an index, so a check never passes over either.
Admission, retained result readers, pruning and disposal use the ordinary
effect machinery for every platform.

### A gathered question

`gather` and `gather_with` ask one request per input at one `resource` site.
Their layer counts the jobs that have yet to settle. An answer finds its job by
its position, writes that job in place and lowers the count. The answer that
brings the count to zero collects the outputs, or the first failure in input
order. So an answer costs the same for any number of jobs, and a question costs
in proportion to them. A `resource` site asks its layer whether it changed, and
never compares two layers of a `gather`, because one can hold the answers of
thousands of jobs. A new question compares, since it writes every job anyway.

`fuzz/effects-scaling` holds the cost of one answer, also when all but two jobs
are done, of the last one, and of all of them in one turn. `fuzz/gathered-answers` measures no cost. It
compares the layer with a plain model that looks at every job each time.

### Boot, declarations and untargeted input

Core boot data identifies the mount root and the startup profile. The platform
owns the rest of the boot bytes and validates them while building the program.
A fixed-entry program can start by index or select from a supplied path. Its
first frame is independent of platform observations.

A platform attaches immutable sections before mounting. Section tags are unique,
are emitted in ascending order and reserve 13 and 14 for the engine. Each body
is at most 65,536 bytes. In fixed-entry programs the engine validates that every
entry named by an attached section is declared by the program.

A platform can attach one root ingress receiver to a program with a store.
Its decoder consumes a phase, bytes and handles and produces an ordinary
typed decision input. A valid input settles in one ordinary root turn.
Bootstrap acknowledgement opens entry to DOM events, results and opportunities.
A receiver requiring an initial occurrence accepts one `Initial` before any
`Later`. Ordinary turn inputs remain available while that occurrence is pending.
Invalid phases, malformed records and duplicate cell writes are contract errors.

import Web
import EntryRoutes
import Readers
import IdIndex
import PostStack
import Spelling
import Text
import Layout
import TableCore exposing [Table]
import OrderedTableCore exposing [OrderedTable]
import Sig
import FxCore
import Gestures
import Services
import View
import OrderedView
import Reconcile
import SelectionCore
import MarkupAdvice
import parser.Html as ParsedHtml
import parser.Markup

## The reactive engine behind the roc-signals web platform, written in Roc:
## the platform's internal module, which apps never import.
##
## `Engine.roc` is the authoring API over it; this module holds the
## implementation and the interfaces only the platform's hosts and test
## harnesses use: the [Program] glue the hosts call (`driver`), and mounting,
## driving and inspecting an instance directly (`mount`, `event`, `result`,
## `take_cmds`, `fx_stats`, ...). `design.md` ("Representation: Sites That
## Own Their Storage") describes the model; Appendix B specifies the command
## stream and the host protocol.

Core := [].{

	## Test-only observations of the producer's actual codecs and constructors.
	## The independent consumer vocabulary is compared outside Core; importing
	## it here would let a producer and oracle share the same numbering mistake.
	protocol_evidence : () -> { kinds : List({ code : U8, name : Str }), properties : List({ index : U8, name : Str, elements : List(Str) }), policies : List({ bit : U32, name : Str }), namespaces : List({ code : U8, name : Str }), template_nodes : List({ code : U8, name : Str }), child_containers : List({ code : U8, name : Str }) }
	protocol_evidence = || {
		paced = protocol_policy(Core.on_pointer_paced(protocol_handler({})))
		keymap = Core.const(Core.Keymap.keep([]))
		template = resolve_element(Web.Tag.from_str("template") ?? crash "internal: protocol template name", root_enclosing)
		{
			kinds: [
				{ code: text_kind.code, name: "TEXT" },
				{ code: pointer_kind(Down).code, name: "POINTER" },
				{ code: key_kind.code, name: "KEY" },
				{ code: open_kind.code, name: "OPEN_STATE" },
				{ code: scroll_kind.code, name: "SCROLL" },
				{ code: size_kind.code, name: "SIZE" },
				{ code: seen_kind.code, name: "SEEN" },
				{ code: paste_kind.code, name: "PASTE" },
				{ code: click_kind.code, name: "CLICK" },
			],
			properties: [
				{ index: Core.Prop.value.index, name: "value" },
				{ index: Core.Prop.checked.index, name: "checked" },
				{ index: Core.Prop.pointer_zone.index, name: "pointer_zone" },
				{ index: protocol_property_index(Core.element("div", [attach_key(keymap, Down, False, False, protocol_handler({}))], [])), name: "keymap_down" },
				{ index: protocol_property_index(Core.element("div", [attach_key(keymap, Up, False, False, protocol_handler({}))], [])), name: "keymap_up" },
				{ index: protocol_property_index(Core.controlled_dialog({ label: "", open: Core.const(False), on_close: protocol_handler({}), modal: Modal, attrs: [], children: [] })), name: "shown" },
				{ index: protocol_property_index(Core.controlled_popover({ label: "", open: Core.const(False), on_toggle: protocol_handler({}), dismiss: Auto, attrs: [], children: [] })), name: "popover_shown" },
				{ index: protocol_property_index(Core.unsafe_html(Web.Tag.from_str("div") ?? crash "internal: protocol wrapper name", [], Core.attr_s("title", Core.const("")))), name: "inner_html" },
			].map(
				|property| {
					row = property_row(property.index)
					if row.name != property.name {
						crash "internal: protocol property constructor disagrees with its row"
					}
					{ index: property.index, name: property.name, elements: row.elements }
				},
			),
			policies: [
				{ bit: policy_bits({ prevent: True }), name: "PREVENT" },
				{ bit: policy_bits({ stop: True }), name: "STOP" },
				{ bit: protocol_policy(Core.on_pointer_capture(protocol_handler({}))), name: "CAPTURE" },
				{ bit: paced, name: "PACED" },
				{ bit: protocol_policy(attach_key(Core.const(Core.Keymap.keep([])), Down, False, True, protocol_handler({}))), name: "DOCUMENT" },
				{ bit: protocol_policy(Core.on_seen({ ahead: True }, protocol_handler({}))).bitwise_xor(paced), name: "AHEAD" },
			],
			namespaces: [{ namespace: Html, name: "HTML" }, { namespace: Svg, name: "SVG" }, { namespace: MathML, name: "MATHML" }, { namespace: None, name: "NONE" }, { namespace: Uri("urn:protocol"), name: "URI" }].map(|row| { code: put_namespace([], row.namespace).first() ?? crash "internal: protocol namespace byte", name: row.name }),
			template_nodes: [{ elem: Core.element("div", [], []), name: "ELEMENT" }, { elem: Core.text(""), name: "TEXT" }, { elem: Core.comment(""), name: "COMMENT" }].map(|row| { code: compile_elem(plan_empty({}), row.elem, [], 0, [], " in a protocol probe", root_enclosing).tree.first() ?? crash "internal: protocol template byte", name: row.name }),
			child_containers: [{ code: checked_container(template, Children), name: "CHILDREN" }, { code: checked_container(template, TemplateContent), name: "TEMPLATE_CONTENT" }],
		}
	}

	## The context at the top of the application: the context of the [Elem] that
	## `program`'s view returns. Nested contexts ([In], [Row]) are built on top
	## of it.
	##
	## It holds one boxed handle to the program's store, of type `st` (`{}` for
	## a program without one; see [Store]). Holding the store behind `Box(st)`
	## keeps `Root(st)` pointer-sized across nested `In`, `Row` and `ViewRow`
	## environments so traversing `state`, `derive`, `resource`, `each` and
	## view sites never copies the store by value. The instance still owns the
	## store as plain data beside its sites, moves it into one `Root` box for
	## each turn, and unboxes it back from the answer so cell updates stay in
	## place. Every scope type says how it reaches the store with one method,
	## `store`, which answers a [StoreReach] built on the enclosing scope's, so
	## a cell is read and written at any depth with no `lift`.
	Root(st) := { store : Box(st) }.{

		## Evidence that this context has no enclosing row, without retaining its store.
		outside_rows : () -> OutsideRows(Root(st))
		outside_rows = || { proof: |context| context }

		## How the root reaches the store: it holds one boxed handle to it.
		store : () -> StoreReach(Root(st), st)
		store = || {
			get: |r| r.store,
			over: |r, f| match r {
				Root.({ store: held }) => Root.{ store: Box.box(f(Box.unbox(held))) }
			},
		}
	}

	## The context inside a `state` or `derive` body: a layer holding a value of
	## type `s`, nested in `outer`. Values and handlers from `outer` enter with
	## `lift`.
	In(outer, s) := { outer : outer, value : s }.{

		## A layer remains outside rows only when its enclosing context is too.
		outside_rows : () -> OutsideRows(In(outer, s))
			where [outer.outside_rows : () -> OutsideRows(outer)]
		outside_rows = || {
			Outer : outer
			_ = Outer.outside_rows()
			{ proof: |context| context }
		}

		## How this scope reaches the root store: through the enclosing one.
		store : () -> StoreReach(In(outer, s), st)
			where [outer.store : () -> StoreReach(outer, st)]
		store = || {
			## The enclosing scope's type, named so its method can be called.
			Outer : outer
			up = Outer.store()
			up_get = up.get
			up_over = up.over
			{
				get: |i| up_get(i.outer),
				over: |i, f| {
					{ outer: held, value } = i
					In.{ outer: up_over(held, f), value }
				},
			}
		}
	}

	## The context inside one row of an `each` template, nested in `outer`:
	## the row's text key and its item. Values and handlers from `outer`
	## enter with `lift_row`. A table view's row is a [ViewRow].
	Row(outer, item) := { outer : outer, key : Str, item : item }.{

		## How a row-side reader reaches this row's key and its enclosing
		## context (`select`, `lift_row`): the key is the row's text key.
		row_key : () -> KeyReach(Row(outer, item), outer, Str)
		row_key = || {
			outer: |r| r.outer,
			key: |r| r.key,
			with_key: |r, key| {
				{ outer, key: _, item } = r
				Row.{ outer, key, item }
			},
			swap: |r, f| {
				{ outer, key, item } = r
				(next, wrote) = f(outer)
				(Row.{ outer: next, key, item }, wrote)
			},
		}

		## How this scope reaches the root store: through the enclosing one.
		store : () -> StoreReach(Row(outer, item), st)
			where [outer.store : () -> StoreReach(outer, st)]
		store = || {
			## The enclosing scope's type, named so its method can be called.
			Outer : outer
			up = Outer.store()
			up_get = up.get
			up_over = up.over
			{
				get: |r| up_get(r.outer),
				over: |r, f| {
					{ outer: held, key, item } = r
					Row.{ outer: up_over(held, f), key, item }
				},
			}
		}
	}

	## The context inside one row of a table view's template, nested in
	## `outer`: the table's key of the drawn row, fixed for the row's
	## lifetime. The site finds the row by that key in an index of its own,
	## through the key's own equality and hash. Values and handlers from
	## `outer` enter with `lift_row`.
	ViewRow(outer, k) := { outer : outer, key : k }.{

		## How this scope reaches the root store: through the enclosing one.
		store : () -> StoreReach(ViewRow(outer, k), st)
			where [outer.store : () -> StoreReach(outer, st)]
		store = || {
			## The enclosing scope's type, named so its method can be called.
			Outer : outer
			up = Outer.store()
			up_get = up.get
			up_over = up.over
			{
				get: |r| up_get(r.outer),
				over: |r, f| {
					{ outer: held, key } = r
					ViewRow.{ outer: up_over(held, f), key }
				},
			}
		}

		## How a row-side reader reaches this row's key and its enclosing
		## context (`select`, `lift_row`): the key is the table's key.
		row_key : () -> KeyReach(ViewRow(outer, k), outer, k)
		row_key = || {
			outer: |r| r.outer,
			key: |r| r.key,
			with_key: |r, key| {
				{ outer, key: _ } = r
				ViewRow.{ outer, key }
			},
			swap: |r, f| {
				{ outer, key } = r
				(next, wrote) = f(outer)
				(ViewRow.{ outer: next, key }, wrote)
			},
		}
	}

	## How a row context `row` of a site nested in `outer` reaches the
	## row's key, of type `k`, and the enclosing context. [Row] and
	## [ViewRow] answer one from their `row_key` method; `In` and `Root`
	## do not, so `select` and `lift_row` compile only directly in a row.
	## `with_key` gives the same row context with another key, which is
	## how a selector asks the site for another key's row (its slot) in
	## the site's own index; `swap` runs a function of the enclosing
	## context and gives the row context back, for a lifted handler. It is
	## opaque, so no app can build one and pass another type off as a row.
	KeyReach(row, outer, k) :: { outer : (row -> outer), key : (row -> k), with_key : (row, k -> row), swap : (row, (outer -> (outer, Sig.Wrote)) -> (row, Sig.Wrote)) }

	## How a context `ctx` reaches the root store whose type is `st`: `get`
	## reads it, and `over` gives the context with a function applied to it,
	## which receives it uniquely owned. A context type answers one from its
	## `store` method, so reading and writing the store are one requirement
	## on a context: `where [ctx.store : () -> StoreReach(ctx, st)]`. The
	## method takes nothing because a `where` clause can require a method
	## of a type but not a value of it.
	StoreReach(ctx, st) :: { get : (ctx -> Box(st)), over : (ctx, (st -> st) -> ctx) }

	## The storage of the store that `tag` names: the nested pairs `st` its
	## [Cells] describe. `tag` is the type of the value given to `store_of`,
	## held nowhere, so two stores of one shape have different storage types
	## and a cell of one is a type error in a scope that reaches the other.
	Stored(tag, st) :: { st : st }

	## One cell of a root store whose type is `st`, holding an `a`. [Cells]
	## makes one for each `cell` it describes and [Store] gives them out
	## (`cells`). `cell` is the cell's position in the store,
	## which names it in a write set and gives its signature bit; `get`,
	## `modify` and `put` are the lens [Cells] generated for that position.
	## `put` replaces the value and is given the new one, because a table's
	## cell must still see the old table then. The cell
	## is valid in every context whose root holds `st`: reading or writing it
	## needs no `lift`.
	Cell(st, a) := { cell : U64, get : (st -> a), modify : (st, (a -> a) -> st), put : (st, a -> st) }.{

		## The cell's current value, readable at any depth.
		signal : Cell(st, a) -> Signal(ctx, a)
			where [ctx.store : () -> StoreReach(ctx, st)]
		signal = |c| {
			## The context's type, named so its method can be called.
			Ctx : ctx
			store_get = Ctx.store().get
			g = c.get
			{ mask: Sig.cell_bit(c.cell), read: |e| g(Box.unbox(store_get(e))), sel: NoSel }
		}

		## The cell as a [State] in the context where this is called: what a
		## component that takes a `State(ctx, a)` is given, so it cannot
		## tell a cell from a local state.
		as_state : Cell(st, a) -> State(ctx, a)
			where [ctx.store : () -> StoreReach(ctx, st)]
		as_state = |c| {
			## The context's type, named so its method can be called.
			Ctx : ctx
			reach = Ctx.store()
			store_get = reach.get
			store_over = reach.over
			g = c.get
			m = c.modify
			{ mask: Sig.cell_bit(c.cell), writes: CellAt(c.cell), get: |e| g(Box.unbox(store_get(e))), modify: |e, f| store_over(e, |st| m(st, f)) }
		}

		## A [Write] that replaces the cell with `value`, for the list a
		## decision returns (`store_handler`, `store_reaction`).
		set : Cell(st, a), a -> Write(st)
		set = |c, value| {
			put = c.put
			{ first: c.cell, count: 1, kind: Cells, apply: |st| put(st, value) }
		}

		## A [Write] that replaces the cell with `f` of it. `f` receives the
		## value uniquely owned, so a large value is changed in place, as a
		## state's reducer changes its value.
		update : Cell(st, a), (a -> a) -> Write(st)
		update = |c, f| {
			# TODO compiler: in a Boxy build something else holds the value too, so
			# `f` copies it. Write it in place once this is fixed (design.md, compiler
			# limitations: "Boxy copies a sparse write of a large value"). Until then
			# the second holder also keeps a function right that uses its value twice.
			m = c.modify
			{ first: c.cell, count: 1, kind: Cells, apply: |st| m(st, f) }
		}
	}

	## One write to the store whose storage is `st`, as a value: which cells
	## it writes (`count` of them from position `first`) and how. A decision
	## (`store_handler`, `store_reaction`) returns a list of them, and the
	## engine applies the list to the store in order and reports exactly the
	## cells it names as written. Make one with `Cell.set`, `Cell.update` or
	## a group's reset (`Cells.with_reset`).
	##
	## Each write starts from what the ones before it left. An `update` of a cell
	## that was written before computes from that, and a `set` or a reset replaces
	## it. A `Post` adds to an outbox, which nothing takes back.
	Write(st) :: { first : U64, count : U64, kind : [Cells, Post], apply : (st -> st) }

	## A handler that writes the cells `decide` names for the event's payload:
	## one pure function decides the whole transition. A cell it does not
	## name is not written, and its readers are not woken.
	store_handler : (p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> StoreReach(ctx, st)]
	store_handler = |decide| {
		## The context's type, named so its method can be called.
		Ctx : ctx
		store_over = Ctx.store().over
		{ run: |e, p| store_writes(store_over, e, decide(p)) }
	}

	## As `store_handler`, where `decide` also receives `v`, read once when
	## the event fires, before any write of this decision: every write of
	## the decision is computed from that one reading. Composed after
	## another handler (`Handler.also`), it reads what that handler left.
	store_handler_by : Signal(ctx, b), (b, p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> StoreReach(ctx, st)]
	store_handler_by = |v, decide| {
		## The context's type, named so its method can be called.
		Ctx : ctx
		store_over = Ctx.store().over
		read = v.read
		{
			run: |e, p| {
				writes = decide(read(e), p)
				store_writes(store_over, e, writes)
			},
		}
	}

	## An effect site's [Reaction] that writes the cells `decide` names for
	## the value the request was issued for and its result.
	store_reaction : (r, result -> List(Write(st))) -> Reaction(ctx, r, result)
		where [ctx.store : () -> StoreReach(ctx, st)]
	store_reaction = |decide| {
		## The context's type, named so its method can be called.
		Ctx : ctx
		store_over = Ctx.store().over
		{ run: |e, r, res| store_writes(store_over, e, decide(r, res)), progress: NoUpdates }
	}

	## As `store_reaction`, where `decide` also receives `v`, read once when
	## the result arrives, before any write of this decision.
	store_reaction_by : Signal(ctx, b), (b, r, result -> List(Write(st))) -> Reaction(ctx, r, result)
		where [ctx.store : () -> StoreReach(ctx, st)]
	store_reaction_by = |v, decide| {
		## The context's type, named so its method can be called.
		Ctx : ctx
		store_over = Ctx.store().over
		read = v.read
		{
			run: |e, r, res| {
				writes = decide(read(e), r, res)
				store_writes(store_over, e, writes)
			},
			progress: NoUpdates,
		}
	}

	## A description of cells, for [Store]: the storage `st` the cells it
	## describes start with, how many there are, `make`, which builds their
	## cells `h` given the position of the first and the lens from the
	## whole store `whole` to `st`, and `restart`, which puts every one of
	## them back to the value it was described with, each through its own
	## lens. Combine descriptions with `map2`, which is what Roc's record
	## builder (`{ a: .., b: .. }.Cells`) calls: the storage of two
	## descriptions is the pair of theirs, so a description nested in
	## another (a feature's cells inside the app's) needs no lens either.
	## `tables` lists what the root needs of each table cell among them
	## (see [TableCell]), given the same position and modifier.
	Cells(whole, st, h) := { init : st, count : U64, make : (U64, (whole -> st), (whole, (st -> st) -> whole) -> h), restart : (st -> st), tables : (U64, (whole -> st), (whole, (st -> st) -> whole) -> List(TableCell(whole))) }.{

		## Two descriptions side by side: `l`'s cells first, then `r`'s.
		map2 : Cells(whole, a, ha), Cells(whole, b, hb), (ha, hb -> hc) -> Cells(whole, (a, b), hc)
		map2 = |l, r, combine| {
			lm = l.make
			rm = r.make
			lr = l.restart
			rr = r.restart
			lt = l.tables
			rt = r.tables
			n = l.count
			{
				init: (l.init, r.init),
				count: l.count + r.count,
				make: |base, get, modify| {
					left = lm(base, |w| pair_first(get(w)), |w, f| modify(w, |(a, b)| (f(a), b)))
					right = rm(base + n, |w| pair_second(get(w)), |w, f| modify(w, |(a, b)| (a, f(b))))
					combine(left, right)
				},
				restart: |(a, b)| (lr(a), rr(b)),
				tables: |base, get, modify| lt(base, |w| pair_first(get(w)), |w, f| modify(w, |(a, b)| (f(a), b))).concat(rt(base + n, |w| pair_second(get(w)), |w, f| modify(w, |(a, b)| (a, f(b))))),
			}
		}

		## The same cells, handing out `f` of them.
		map : Cells(whole, st, h), (h -> k) -> Cells(whole, st, k)
		map = |d, f| {
			dm = d.make
			{ init: d.init, count: d.count, make: |base, get, modify| f(dm(base, get, modify)), restart: d.restart, tables: d.tables }
		}

		## The same cells, handing out `f` of them and of a [Write]
		## that starts every one of them again at the value its description
		## gave it. The write covers the description, not a list someone
		## keeps: a cell added to it later is started again by the same
		## write. Each cell is started again through its own lens, so a
		## table among them is taken as a whole rewrite and its views
		## rebuild.
		with_reset : Cells(whole, st, h), (h, Write(whole) -> k) -> Cells(whole, st, k)
		with_reset = |d, f| {
			dm = d.make
			restart = d.restart
			n = d.count
			{
				init: d.init,
				count: d.count,
				make: |base, get, modify| f(dm(base, get, modify), { first: base, count: n, kind: Cells, apply: |w| modify(w, restart) }),
				restart,
				tables: d.tables,
			}
		}
	}

	## The description of one cell starting at `init`, which is also what a
	## group's reset puts back in it.
	cell : a -> Cells(whole, a, Cell(whole, a))
	cell = |init| { init, count: 1, make: |base, get, modify| { cell: base, get, modify, put: |w, value| modify(w, |_| value) }, restart: |_| init, tables: |_, _, _| [] }

	## The description of one outbox: what a decision posts, for an `on_post` site
	## to send at the end of the turn. A group's reset keeps the posts, because
	## each stands for something that was done.
	outbox_cell : {} -> Cells(whole, Posts(a), OutboxCell(whole, a))
	outbox_cell = |_| {
		init: no_posts(),
		count: 1,
		make: |base, get, modify| { cell: base, get, modify },
		restart: |posts| posts,
		tables: |base, get, modify| [
			{
				cell: base,
				clear: |w| modify(w, |_| no_posts()),
				stamp: |w| w,
				live: |w| w,
				finish: |w| w,
				ready: |w| get(w).lists.is_empty(),
				follow: Outbox,
			},
		],
	}

	## What an outbox holds: the posts of this turn, a list for each time that
	## something posted. When the turn ends they were sent.
	Posts(a) := { lists : PostStack.PostStack(List(a)) }

	## An outbox of the store `st`. It is not a [Cell], so nothing reads it but the
	## site that sends it, and nothing replaces it.
	OutboxCell(st, a) :: { cell : U64, get : (st -> Posts(a)), modify : (st, (Posts(a) -> Posts(a)) -> st) }.{

		## A [Write] that posts `item`.
		post : OutboxCell(st, a), a -> Write(st)
		post = |{ cell: at, modify, .. }, item| { first: at, count: 1, kind: Post, apply: |st| modify(st, |posts| posted_one(posts, item)) }

		## The outbox as an [Outbox] of the context where this is called.
		as_outbox : OutboxCell(st, a) -> Outbox(ctx, a)
			where [ctx.store : () -> StoreReach(ctx, st)]
		as_outbox = |{ cell: at, get, modify }| {
			as_cell : Cell(st, Posts(a))
			as_cell = { cell: at, get, modify, put: |st, value| modify(st, |_| value) }
			outbox_of(as_cell.as_state(), at)
		}

		## What sends the posts of this outbox, for `Store.sending`.
		sent_by : OutboxCell(st, a), Sender(Root(st), a) -> StoreSender(st)
		sent_by = |box, sender| { cell: box.cell, site: (sender.here)(box.as_outbox()) }
	}

	## What sends the posts of an outbox: `on_post` and `on_post_by`. It makes its
	## site in the context `ctx`, or in the layer of an outbox made there, and `late`
	## answers what it would send for the posts of a layer that has gone, and
	## neither names the types of an answer.
	Sender(ctx, a) :: { here : (Outbox(ctx, a) -> Elem(ctx)), inside : (Outbox(In(ctx, Posts(a)), a) -> Elem(In(ctx, Posts(a)))), late : (In(ctx, Posts(a)), U64, List(U32) -> List(Late(In(ctx, Posts(a))))) }.{

		## The same sender, started afresh when `key` changes: what it has sent then
		## has the fate of a request whose site goes away.
		restarted_by : Sender(ctx, a), Signal(ctx, k) -> Sender(ctx, a)
			where [k.is_eq : k, k -> Bool]
		restarted_by = |{ here, inside, late }, key| {
			here: |box| Core.remount_on(key, || here(box)),
			inside: |box| Core.remount_on(key.lift(), || inside(box)),
			late,
		}
	}

	## The sender of one outbox of the store `st`, a site at the root.
	StoreSender(st) :: { cell : U64, site : Elem(Root(st)) }

	## An outbox as context `ctx` reaches it: the layer of a local one (`outbox`),
	## or a cell of the store (`OutboxCell.as_outbox`). `id` tells the outboxes of the
	## page apart: a cell's position, or above those a number of its own. `posts`
	## reports each write as one post.
	Outbox(ctx, a) :: { posts : State(ctx, Posts(a)), id : U64 }.{

		## A handler that posts `item`.
		post : Outbox(ctx, a), a -> HandlerOf(ctx, p)
		post = |{ posts, .. }, item| posts.update(|held| posted_one(held, item))

		## A handler that posts what `items` answers for a reading, taken when the
		## event fires, and the event's payload.
		post_by : Outbox(ctx, a), Signal(ctx, b), (b, p -> List(a)) -> HandlerOf(ctx, p)
		post_by = |box, reading, items| {
			read = reading.read
			{
				run: |env, payload| {
					value = read(env)
					post_all(box, env, items(value, payload))
				},
			}
		}

		## A [Reaction] that posts what `items` answers for the value that a request
		## was issued for and its result.
		on_result : Outbox(ctx, a), (b, result -> List(a)) -> Reaction(ctx, b, result)
		on_result = |box, items| { run: |env, value, res| post_all(box, env, items(value, res)), progress: NoUpdates }

		## Use an outbox from the enclosing context inside a layer nested in it.
		lift : Outbox(ctx, a) -> Outbox(In(ctx, t), a)
		lift = |{ posts, id }| { posts: posts.lift(), id }

		## Use an outbox from the enclosing context inside a row nested in it.
		lift_row : Outbox(ctx, a) -> Outbox(row, a)
			where [row.row_key : () -> KeyReach(row, ctx, k)]
		lift_row = |{ posts, id }| { posts: posts.lift_row(), id }
	}

	## An outbox of its own for `body`, one for each mount of the site, with what
	## sends its posts. It is a layer as a `state` is, which is emptied when the
	## posts of a turn were sent. The sender is a site of the layer, after `body`, so
	## neither is ever on the page without the other.
	outbox : Sender(ctx, a), (Outbox(In(ctx, Posts(a)), a) -> Elem(In(ctx, Posts(a)))) -> Elem(ctx)
	outbox = |sender, body| Site(
		Mount(
			|env, args, tx| {
				depth = Sig.layer(args.depth)
				(id, t1) = life_step(tx, FxCore.new_id)
				mount_layer(no_posts(), with_sender(sender, body, { depth, id }), Outbox(outbox_end(sender, { depth, id }, args.path)), env, args, t1)
			},
		),
		|d| {
			d1 = Sig.layer(d)
			layer_reads(with_sender(sender, body, { depth: d1, id: 0 }), d1)
		},
	)

	## What the root site needs of a table cell of the store `st`: the cell's
	## position, `clear` for initialization, and `finish` to rearm the next
	## writing turn without changing the retained record, and `ready` to
	## tell, for the settle check, whether it was rearmed. `stamp` gives a
	## Store value its table identity; `live` gives mounted storage an
	## identity no table read from a Store value carries.
	##
	## The cell of a selection is among them, right after its table's, because
	## it ends its turn as a table does (`selectable`). `follow` is what a cell
	## that takes part in a selection does when the writes of an event are in
	## place, before any reader sees them; it names the cell it changed. It is
	## left out while nothing is `due`.
	##
	## An outbox is among them too. The root clears it once it was sent, so that
	## it is `ready` when it holds no posts.
	TableCell(st) : { cell : U64, clear : (st -> st), stamp : (st -> st), live : (st -> st), finish : (st -> st), ready : (st -> Bool), follow : Follow(st) }

	## Whether a cell takes part in a selection, and its step if it does, or is an
	## outbox.
	Follow(st) : [Alone, Outbox, Follow({ due : (st -> Bool), step : (st -> { st : st, wrote : Sig.Wrote }) })]

	## A table cell whose rows can be selected, and the cell of its selection.
	## `lets` says which rows can be selected, and `keys_of` finds
	## the selected keys in one pass over the table. `keeps` says whether a
	## row will be selected when the writes so far are in place.
	Selectable(st, wrapped, k, v) : { rows : Cell(st, wrapped), selection : Cell(st, SelectionCore.Picks(k)), lets : (k, v -> Bool), keys_of : (wrapped, SelectionCore.Picks(k) -> List(k)), keeps : (wrapped, SelectionCore.Picks(k), k -> Bool) }

	## The description of one cell holding a [Table], starting at `start`. It
	## is an ordinary cell: a decision changes it with `Cell.update` and the
	## table's own operations (`insert`, `put`, `update`, `remove`),
	## so each write records the rows it changed, and `table_view` draws a
	## filtered, sorted window of it from those changes.
	##
	## The cell's lens guards the changes: a write that leaves any other
	## table in the cell than the one it held (a `Cell.set` of a new one,
	## another cell's, an old copy, or the reset of the cell's group) is
	## taken as a whole rewrite (`Table.kept`), so no write can leave a view
	## stale. The first modifier of a turn clears the previous writing turn's
	## changes; the root rearms that step after every reader has refreshed.
	## Other modifiers of this event keep the first earlier row per key.
	table : Table(k, v) -> Cells(whole, Table(k, v), Cell(whole, Table(k, v)))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	table = |start| Core.table_of(start, |table_data| table_data, |table_data| table_data)

	## Build the generated table lens through its public wrapper. Conversions
	## move the representation whole; the guard and bookkeeping remain here.
	table_of : Table(k, v), (Table(k, v) -> wrapped), (wrapped -> Table(k, v)) -> Cells(whole, wrapped, Cell(whole, wrapped))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	table_of = |start, wrap, unwrap| {
		init = wrap(start)
		{
			init,
			count: 1,
			make: |base, get, modify| {
				cell: base,
				get,
				modify: |w, f| modify(
					w,
					|t| {
						# `began` stays unwrapped until the call, so the modifier
						# receives the table's only reference and writes in place:
						# wrapped first and unwrapped again for `mark`, it was
						# held twice and the modifier's first write copied every
						# row (compiler behaviour; see design.md's compiler
						# limitations).
						began = TableCore.begin_changes(unwrap(t))
						before = TableCore.mark(began)
						wrap(TableCore.kept(unwrap(f(wrap(began))), before))
					},
				),
				put: |w, next| modify(w, |t| wrap(TableCore.begin_changes(unwrap(t)).replace_all(unwrap(next)))),
			},
			restart: |t| wrap(TableCore.begin_changes(unwrap(t)).replace_all(unwrap(init))),
			tables: |base, get, modify| [{ cell: base, ready: |w| TableCore.is_ready(unwrap(get(w))), clear: |w| modify(w, |t| wrap(TableCore.clear_changes(unwrap(t)))), stamp: |w| modify(w, |t| wrap(TableCore.with_id(unwrap(t), base + 1))), live: |w| modify(w, |t| wrap(TableCore.with_id(unwrap(t), base + 1 + live_ids))), finish: |w| modify(w, |t| wrap(TableCore.finish_changes(unwrap(t)))), follow: Alone }],
		}
	}

	## The description of one cell holding an [OrderedTable], starting at
	## `start`: `table_of` for a table whose keys keep the order the app
	## placed them in. Its lens guards its changes exactly as a table's,
	## through the same phase, identity and count (`OrderedTableCore`
	## delegates them to the table it holds), so a `set` of another ordered
	## table, a reset and an old copy are whole rewrites, and the root rearms
	## it at the end of each turn that wrote it. It is written out beside
	## `table_of` rather than shared through a record of functions, so the
	## modifier of a plain table keeps the exact shape the compiler writes in
	## place (see `table_of`).
	ordered_table_of : OrderedTable(k, v), (OrderedTable(k, v) -> wrapped), (wrapped -> OrderedTable(k, v)) -> Cells(whole, wrapped, Cell(whole, wrapped))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	ordered_table_of = |start, wrap, unwrap| {
		init = wrap(start)
		{
			init,
			count: 1,
			make: |base, get, modify| {
				cell: base,
				get,
				modify: |w, f| modify(
					w,
					|t| {
						began = OrderedTableCore.begin_changes(unwrap(t))
						before = OrderedTableCore.mark(began)
						wrap(OrderedTableCore.kept(unwrap(f(wrap(began))), before))
					},
				),
				put: |w, next| modify(w, |t| wrap(OrderedTableCore.begin_changes(unwrap(t)).replace_all(unwrap(next)))),
			},
			restart: |t| wrap(OrderedTableCore.begin_changes(unwrap(t)).replace_all(unwrap(init))),
			tables: |base, get, modify| [{ cell: base, ready: |w| OrderedTableCore.is_ready(unwrap(get(w))), clear: |w| modify(w, |t| wrap(OrderedTableCore.clear_changes(unwrap(t)))), stamp: |w| modify(w, |t| wrap(OrderedTableCore.with_id(unwrap(t), base + 1))), live: |w| modify(w, |t| wrap(OrderedTableCore.with_id(unwrap(t), base + 1 + live_ids))), finish: |w| modify(w, |t| wrap(OrderedTableCore.finish_changes(unwrap(t)))), follow: Alone }],
		}
	}

	## The cells of a table whose rows can be selected: `table`, which describes
	## the table's own cell and starts from a watched table (`TableCore.watch`),
	## and beside it the cell of the selection. `rows_of` gives the rows, and
	## `next` the table once its selection has followed it, given whether that
	## holds a row. A table with nothing selected records nothing for the
	## selection, and no step runs for it, so a write costs what one of a plain
	## table does.
	##
	## A row is selected while it is in the table and `selectable` lets it.
	## What the writes of an event did to the table is followed when all of
	## them are in place, and then what they asked of the selection is done,
	## so the order of the two in a decision doesn't matter. A reset gives the
	## table its first rows again and keeps the selected keys among them.
	selectable : Cells(whole, wrapped, Cell(whole, wrapped)), (wrapped -> Table(k, v)), (wrapped, Bool -> wrapped), (k, v -> Bool), { wrap : (SelectionCore.Picks(k) -> picks), unwrap : (picks -> SelectionCore.Picks(k)) } -> Cells(whole, (wrapped, picks), Selectable(whole, wrapped, k, v))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selectable = |table_cells, rows_of, next, lets, { wrap: wrap_picks, unwrap: unwrap_picks }| {
		make_table = table_cells.make
		list_tables = table_cells.tables
		restart_table = table_cells.restart
		first_of = |get| |w| pair_first(get(w))
		change_first = |modify| |w, f| modify(w, |(a, b)| (f(a), b))
		# The first row that is selected starts the table's record.
		with_record = |t, picks| if (picks.selected().len() > 0 and !TableCore.is_recorded(rows_of(t))) next(t, True) else t
		{
			init: (next(table_cells.init, False), wrap_picks(SelectionCore.Picks.none(rows_of(table_cells.init)))),
			count: 2,
			make: |base, get, modify| {
				rows: make_table(base, first_of(get), change_first(modify)),
				selection: {
					cell: base + 1,
					get: |w| unwrap_picks(pair_second(get(w))),
					modify: |w, f| modify(w, |(a, b)| (a, wrap_picks(f(unwrap_picks(b))))),
					# A gesture has worked out its rows on the table as it is now,
					# and what the app then writes must be followed.
					put: |w, value| modify(w, |(a, _)| (with_record(a, value), wrap_picks(value))),
				},
				lets,
				keys_of: |held, picks| picks.keys_in(rows_of(held)),
				keeps: |held, picks, key| {
					now = rows_of(held)
					# Only a table that this event wrote has something to follow.
					followed = if (TableCore.is_ready(now)) picks else SelectionCore.Picks.follow(picks, now, lets)
					followed.answer(now, lets).holds(now, key)
				},
			},
			restart: |(a, b)| (restart_table(a), b),
			tables: |base, get, modify| {
				stepped = |change| Follow({
					due: |w| {
						(t, picks) = get(w)
						!SelectionCore.Picks.is_idle(unwrap_picks(picks), rows_of(t))
					},
					step: |w| {
						after = modify(w, change)
						{ wrote: if (SelectionCore.Picks.is_changed(unwrap_picks(pair_second(get(after))))) Sig.one_cell(base + 1) else Sig.none, st: after }
					},
				})
				follow_table = |(t, picks)| {
					followed = SelectionCore.Picks.follow(unwrap_picks(picks), rows_of(t), lets)
					(next(t, followed.selected().len() > 0), wrap_picks(followed))
				}
				owned = |change| |w| modify(
					change(w),
					|(t, picks)| {
						mine = SelectionCore.Picks.owned_by(unwrap_picks(picks), rows_of(t))
						(t, wrap_picks(mine))
					},
				)
				list_tables(base, first_of(get), change_first(modify)).map(
					|described| {
						clear = described.clear
						{
							..described,
							# A start that was given to the table is a change of it, which the
							# selection follows before the change is forgotten.
							clear: |w| clear(if (TableCore.is_ready(rows_of(pair_first(get(w))))) w else modify(w, follow_table)),
							stamp: owned(described.stamp),
							live: owned(described.live),
							follow: stepped(follow_table),
						}
					},
				).append({
					cell: base + 1,
					# The table's own step comes first and can change the selection.
					clear: |w| modify(w, |(t, picks)| (t, wrap_picks(SelectionCore.Picks.rest(unwrap_picks(picks))))),
					stamp: |w| w,
					live: |w| w,
					finish: |w| modify(w, |(t, picks)| (t, wrap_picks(SelectionCore.Picks.rest(unwrap_picks(picks))))),
					ready: |w| {
						(t, picks) = get(w)
						unwrapped = unwrap_picks(picks)
						SelectionCore.Picks.is_ready(unwrapped) and SelectionCore.Picks.drift(unwrapped, rows_of(t), lets).is_empty()
					},
					follow: stepped(
						|(t, picks)| {
							answered = SelectionCore.Picks.answer(unwrap_picks(picks), rows_of(t), lets)
							(with_record(t, answered), wrap_picks(answered))
						},
					),
				})
			},
		}
	}

	## A program's store, built once from its [Cells]: the storage it starts
	## with, its cells, and the bookkeeping for its table cells.
	Store(st, h) := { init : st, cells : h, tables : Tables(st), senders : List(StoreSender(st)) }.{

		## The record of cells the [Cells] described.
		cells : Store(st, h) -> h
		cells = |s| s.cells

		## The same store with `c` starting at `value`, for a cell whose start
		## depends on the boot data. For a table cell, `value` is the table
		## `Table.from_list` gives. It is a start, not a write: the table's
		## changes are left empty, as it is for a table described with its
		## rows, so a pure test that applies writes after it (`after`) reads
		## those writes in the changes and nothing else.
		with_initial : Store(st, h), Cell(st, a), a -> Store(st, h)
		with_initial = |s, c, value| {
			put = c.put
			{ init: s.tables.cells.fold(put(s.init, value), |st, _, t| (t.clear)(st)), cells: s.cells, tables: s.tables, senders: s.senders }
		}

		## What the root site starts with: storage whose tables have no changes
		## and carry live identities, and its table-cell bookkeeping. Restamping
		## only here keeps pure Store values out of the live identity space.
		## A store that leaves an outbox without a sender doesn't start.
		initial : Store(st, h) -> Start(st)
		initial = |s| match sender_problem(s.tables.outboxes, s.senders) {
			Some(problem) => crash problem
			None => { st: s.tables.cells.fold(s.init, |st, _, t| (t.live)((t.clear)(st))), tables: s.tables, senders: s.senders }
		}

		## The same store with what sends its outboxes. Each has exactly one, a site
		## at the root for as long as the program runs, so an answer that comes when
		## its part of the page has gone can still post.
		sending : Store(st, h), List(StoreSender(st)) -> Store(st, h)
		sending = |{ init, cells: handles, tables, senders }, more| { init, cells: handles, tables, senders: senders.concat(more) }

		## Apply one pure turn: the writes in order, each to what the ones before
		## it left.
		## Generated table modifiers begin recording once; the live root's
		## end-of-turn lookup rearms only table cells in the exact write set.
		## Unwritten tables retain their records. The generated descriptor index
		## is built once with the store, never rediscovered by scanning tables.
		## A first modifier may reclaim its preceding writing turn's recorded
		## keys before applying its function.
		after : Store(st, h), List(Write(st)) -> Store(st, h)
		after = |{ init, cells: handles, tables, senders }, writes| {
			named = writes_cells(writes)
			sent = clear_cells(init, tables, tables.outboxes)
			{ st: next, wrote } = follow_tables(writes.fold(sent, |st, w| (w.apply)(st)), tables, named)
			{ init: end_tables(next, tables, wrote), cells: handles, tables, senders }
		}

		## What `c` holds in the store's starting storage: with `after`, what
		## a transition left in a cell.
		read : Store(st, h), Cell(st, a) -> a
		read = |s, c| (c.get)(s.init)

		## What the last `after` posted to `box`, in order.
		posted : Store(st, h), OutboxCell(st, a) -> List(a)
		posted = |s, box| (box.get)(s.init).lists.joined()
	}

	## What a root site starts with (see `Store.initial`).
	Start(st) : { st : st, tables : Tables(st), senders : List(StoreSender(st)) }

	## The start of a program without a store.
	no_store : Start({})
	no_store = { st: {}, tables: index_tables(Dict.empty()), senders: [] }

	## The store the cells `d` describe, named by `tag`: a value of a type
	## the app declares for this store and no other. Its storage is
	## `Stored(tag, st)`, so the cells of two stores whose cells have the
	## same types are still of different types. Each table among the cells
	## is given its cell's identity here.
	store_of : tag, Cells(Stored(tag, st), st, h) -> Store(Stored(tag, st), h)
	store_of = |_tag, d| {
		check_store_cells(d.count) ?? crash "resource_limit: store description has ${d.count.to_str()} cells; authored store structure must have fewer than ${live_ids.to_str()} cells to keep live and value table identities disjoint"
		m = d.make
		over = |w, f| {
			{ st: held } = w
			{ st: f(held) }
		}
		tables = (d.tables)(0, |w| w.st, over).fold(Dict.empty(), |index, descriptor| index.insert(descriptor.cell, descriptor))
		{ init: tables.fold({ st: d.init }, |st, _, t| (t.stamp)(st)), cells: m(0, |w| w.st, over), tables: index_tables(tables), senders: [] }
	}

	# Nominal rather than opaque (`::`): with the pinned compiler an opaque
	# `Signal` grows the Conduit wasm by about 220 KB at --opt=size.
	## A read-only signal of type `a`, readable in context `ctx`.
	##
	## A value records which layers it reads, so only the text, attributes and sites
	## that read a changed layer are re-evaluated. Make one with `const`,
	## `State.signal`, a [RowRef] accessor or `derive`, and transform it with `map` and
	## `map2`. A value is a recipe, not a cache: mapping functions run each time a
	## reader is re-evaluated, so they must be pure and should be cheap (`derive`
	## memoises an expensive or shared result).
	Signal(ctx, a) := { mask : Sig.Mask, read : (ctx -> a), sel : Sel(ctx) }.{

		## Transform a value with a pure function. The result reads the same layers
		## as the input; the function runs wherever the result is read, each time a
		## read layer changes.
		map : Signal(ctx, a), (a -> b) -> Signal(ctx, b)
		map = |{ mask, read, sel }, f| { mask, read: |env| f(read(env)), sel }

		## Combine two values with a pure function. The result reads the union of
		## both inputs' layers.
		map2 : Signal(ctx, a), Signal(ctx, b), (a, b -> c) -> Signal(ctx, c)
		map2 = |l, r, f| {
			lr = l.read
			rr = r.read
			m = Sig.mask_or(Sig.mask_or(l.mask, r.mask), Sig.mask_or(sel_mask(l.sel), sel_mask(r.sel)))
			{ mask: m, read: |env| f(lr(env), rr(env)), sel: NoSel }
		}

		## Use a value from the enclosing context inside a `state` or `derive` body
		## nested in it. The value keeps reading the same layers. A keyed
		## selection is a row hole's: below the row it becomes an ordinary
		## read of what the selection reads, which over-approximates.
		lift : Signal(ctx, a) -> Signal(In(ctx, s), a)
		lift = |signal| {
			read = signal.read
			{ mask: eff_mask(signal), read: |e| read(e.outer), sel: NoSel }
		}

		## Use a value from the enclosing context inside the row template of
		## an `each` or a table view nested in it. The value keeps reading the
		## same layers. A keyed selection of an enclosing row is not a
		## selection of these rows, so it becomes an ordinary read here.
		lift_row : Signal(ctx, a) -> Signal(row, a)
			where [row.row_key : () -> KeyReach(row, ctx, k)]
		lift_row = |signal| {
			## The row context's type, named so its method can be called.
			Row : row
			outer = Row.row_key().outer
			read = signal.read
			{ mask: eff_mask(signal), read: |e| read(outer(e)), sel: NoSel }
		}
	}

	## Assemble an interpolation with one reader. Preserve a lone keyed
	## selector only when every other part reads no layer or cell; otherwise
	## selection dependencies join the ordinary signature as in map2.
	join_text : List({ prefix : Str, value : Signal(ctx, Str) }), Str -> Signal(ctx, Str)
	join_text = |parts, suffix| {
		if parts.is_empty() {
			return Core.const(suffix)
		}
		var $mask = Sig.empty
		var $other_mask = Sig.empty
		var $selection_mask = Sig.empty
		var $selection_count = 0.U64
		var $selection = NoSel
		for part in parts {
			$mask = Sig.mask_or($mask, part.value.mask)
			match part.value.sel {
				NoSel => {
					$other_mask = Sig.mask_or($other_mask, part.value.mask)
				}
				Sel(mask, read) => {
					$selection_count = $selection_count + 1
					$selection_mask = Sig.mask_or($selection_mask, mask)
					$selection = Sel(mask, read)
				}
			}
		}
		keeps_selection = $selection_count == 1 and !Sig.any_bit($other_mask)
		readers = parts.map(|{ prefix, value }| { prefix, read: value.read })
		{
			mask: if (keeps_selection) $mask else Sig.mask_or($mask, $selection_mask),
			sel: if (keeps_selection) $selection else NoSel,
			read: |env| {
				var $pieces = []
				for { prefix, read } in readers {
					$pieces = $pieces.append(prefix).append(read(env))
				}
				Str.join_with($pieces.append(suffix), "")
			},
		}
	}

	## A text handler is the generic family specialised to UTF-8 text.
	Handler(ctx) : HandlerOf(ctx, Str)

	## An event handler usable in context `ctx`: what an event writes, given its
	## payload (an input's text, a checkbox's Boolean checked state or `""` for a
	## click). Make one with the [State] methods or with `store_handler`, and
	## attach it with `on`, `on_click` or an `Html` control. A handler runs once
	## per event, in the turn that delivers it.
	##
	## `run` is given the environment, the payload and the path of the site
	## that fired it (for a diagnostic), and returns the environment with its
	## writes applied and the exact set of layers and cells it wrote. The set
	## is the handler's answer, not a property known before it runs, so a
	## handler that decides what to write from what it reads (`store_handler`)
	## reports only the writes it made.
	HandlerOf(ctx, p) : CoreHandlerOf(ctx, p)

	## A handle on one `state` layer holding an `s`, usable in context `ctx`.
	##
	## Read it with `signal`; write it only through handlers (`update`, `set_value`,
	## ...) and reactions (`on_result`). A write marks the layer changed and its
	## readers refresh; equality pruning happens where the value is read (text,
	## attributes, rows, `derive`), not at the state, so a reducer that returns an
	## equal value still costs a refresh pass but emits no DOM commands. Reducers
	## receive the value uniquely owned, so list and record updates happen in place.
	##
	## `mask` is what a reader of the handle listens to and `writes` what a
	## write through it reports (`Sig.written_by`). For a state layer both name the layer; a
	## store cell seen as a state (`Cell.as_state`) names the cell, and a view
	## row's handle reads the row's layer and writes the table's cell.
	State(ctx, s) := { mask : Sig.Mask, writes : Sig.Target, get : (ctx -> s), modify : (ctx, (s -> s) -> ctx) }.{

		## The state's current value.
		signal : State(ctx, s) -> Signal(ctx, s)
		signal = |{ mask, writes: _, get, modify: _ }| { mask, read: get, sel: NoSel }

		## A handler that replaces the state with `f` of it, ignoring the event's
		## payload.
		update : State(ctx, s), (s -> s) -> HandlerOf(ctx, p)
		update = |{ mask: _, writes: wrote, get: _, modify }, f| {
			{ run: |e, _| (modify(e, f), Sig.written_by(wrote)) }
		}

		## A handler whose reducer also receives `v`, read in the handler's context
		## when the event fires (typically the row key or a row field), so a row's
		## handler needs no captured row.
		update_by : State(ctx, s), Signal(ctx, b), (s, b -> s) -> HandlerOf(ctx, p)
		update_by = |{ mask: _, writes: wrote, get: _, modify }, v, f| {
			read = v.read
			{
				run: |e, _| {
					b = read(e)
					(modify(e, |s| f(s, b)), Sig.written_by(wrote))
				},
			}
		}

		## An effect site's [Reaction] that writes this state: the reducer receives
		## the value the request was issued for and its typed result. If the state has been
		## disposed by the time a reparented result arrives, the write is skipped and
		## counted (`skipped`).
		on_result : State(ctx, s), (s, a, result -> s) -> Reaction(ctx, a, result)
		on_result = |{ mask: _, writes: wrote, get: _, modify }, f| {
			{ run: |e, a, r| (modify(e, |s| f(s, a, r)), Sig.written_by(wrote)), progress: NoUpdates }
		}

		## Reduce a sampled transfer count into this state. Reparented writes to
		## retired state are skipped in the same way as final-result writes.
		on_progress : State(ctx, s), (s, a, Transfer -> s) -> ProgressReaction(ctx, a)
		on_progress = |{ mask: _, writes: wrote, get: _, modify }, f| { run: |env, a, transfer| (modify(env, |value| f(value, a, transfer)), Sig.written_by(wrote)) }

		## A handler whose reducer receives its typed payload: text, received
		## file handles, or another kind chosen by its attach function.
		set_value : State(ctx, s), (s, p -> s) -> HandlerOf(ctx, p)
		set_value = |{ mask: _, writes: wrote, get: _, modify }, f| {
			{ run: |e, p| (modify(e, |s| f(s, p)), Sig.written_by(wrote)) }
		}

		## A handler whose reducer receives both `v`, read when the event fires, and
		## the event's payload.
		set_value_by : State(ctx, s), Signal(ctx, b), (s, b, p -> s) -> HandlerOf(ctx, p)
		set_value_by = |{ mask: _, writes: wrote, get: _, modify }, v, f| {
			read = v.read
			{
				run: |e, p| {
					b = read(e)
					(modify(e, |s| f(s, b, p)), Sig.written_by(wrote))
				},
			}
		}

		## Use state from the enclosing context inside a `state` or `derive`
		## body nested in it.
		lift : State(ctx, s) -> State(In(ctx, t), s)
		lift = |{ mask, writes, get, modify }| {
			mask,
			writes,
			get: |e| get(e.outer),
			modify: |e, f| {
				{ outer, value } = e
				In.{ outer: modify(outer, f), value }
			},
		}

		## Use state from the enclosing context inside the row template of
		## an `each` or a table view nested in it.
		lift_row : State(ctx, s) -> State(row, s)
			where [row.row_key : () -> KeyReach(row, ctx, k)]
		lift_row = |{ mask, writes, get, modify }| {
			## The row context's type, named so its method can be called.
			Row : row
			reach = Row.row_key()
			outer = reach.outer
			swap = reach.swap
			{
				mask,
				writes,
				get: |e| get(outer(e)),
				modify: |e, f| swap(e, |held| (modify(held, f), Sig.none)).0,
			}
		}
	}

	## Which drawn rows a change of a keyed selection concerns: every row, or
	## the rows of these slots.
	Marks : [All, Slots(List(U32))]

	## What a site tells a selector of its rows when the selection changed:
	## how many are drawn, and the slot of a key's row.
	Drawn(k) : { count : U64, slot : (k -> Try(U32, [Missing])) }

	## The state a [Core.Selection] keeps to learn which keys a change
	## concerns, over the enclosing context `outer`: the selected key, or the
	## version of the table it reads. It is one closure state machine per
	## selector hole, so its state is typed and owned by the site's columns,
	## and it never holds a copy of what the selection reads.
	##
	## - `observe` records the selection as `outer` holds it now, marking
	##   nothing: a site does that when it draws rows its selector did not
	##   know, which are evaluated whole.
	## - `changed` answers the keys' rows a change concerns, and the tracker
	##   observing now.
	## - `check` is the settle check: "" when the tracker is up to date with
	##   what it reads, otherwise what drifted.
	Tracker(outer, k) :: [Tracker({ observe : (outer -> Tracker(outer, k)), changed : (outer, Drawn(k) -> (Marks, Tracker(outer, k))), check : (outer -> Str) })]

	## A [Tracker] as a site holds it, over the row context `r` of its rows:
	## a site has a row context (its first drawn row's) and finds another
	## key's row from a row context with that key.
	Selector(r) :: [Selector({ observe : (r -> Selector(r)), changed : (r, Drawn(r) -> (Marks, Selector(r))), check : (r -> Str) })]

	## A keyed selection: what each drawn row of an `each` or a table view
	## sees, as a function of the row's key, read through `select`. It
	## knows which keys a change of what it reads can concern, so a change
	## re-evaluates only the rows of those keys. Make one with `keyed`,
	## `keyed_maybe` or `keyed_table`.
	##
	## `mask` is what the selection reads, `read` what a row of a key sees
	## and `tracker` how a site learns the keys a turn's change concerns.
	Selection(outer, k, v) :: { mask : Sig.Mask, read : (outer, k -> v), tracker : Tracker(outer, k) }.{

		## Use a selection from the enclosing context inside a `state` or
		## `derive` body nested in it, for the rows of a site there.
		lift : Selection(ctx, k, v) -> Selection(In(ctx, s), k, v)
		lift = |{ mask, read, tracker }| { mask, read: |e, key| read(e.outer, key), tracker: tracker_through(tracker, |e| e.outer) }

		## Use a selection from the enclosing context inside a row of an
		## `each` or a table view nested in it, for the rows of a site in
		## that row.
		lift_row : Selection(ctx, k, v) -> Selection(row, k, v)
			where [row.row_key : () -> KeyReach(row, ctx, j)]
		lift_row = |{ mask, read, tracker }| {
			## The row context's type, named so its method can be called.
			Row : row
			outer = Row.row_key().outer
			{ mask, read: |e, key| read(outer(e), key), tracker: tracker_through(tracker, outer) }
		}

		## What a drawn row sees of `selection`, as a function of its key: the
		## same reader for a row of an `each` (whose key is its text key) and
		## of a table view (the table's key). It compiles only directly in a
		## row whose key is the selection's key type.
		select : Selection(outer, k, v) -> Signal(row, v)
			where [row.row_key : () -> KeyReach(row, outer, k)]
		select = |{ mask, read, tracker }| {
			## The row context's type, named so its method can be called.
			Row : row
			reach = Row.row_key()
			outer = reach.outer
			key = reach.key
			{ mask: Sig.empty, read: |e| read(outer(e), key(e)), sel: Sel(mask, row_selector(tracker, reach)) }
		}
	}

	## `keyed(selected, yes, no)`: rows whose key equals `selected` see `yes`, all
	## others `no`. Read through `select`, a change of `selected` re-evaluates
	## exactly the previously and the newly selected rows instead of every row.
	keyed : Signal(ctx, k), v, v -> Selection(ctx, k, v)
		where [k.is_eq : k, k -> Bool]
	keyed = |signal, yes, no| {
		read = signal.read
		Core.keyed_maybe({ mask: eff_mask(signal), read: |e| Selected(read(e)), sel: NoSel }, yes, no)
	}

	## `keyed_maybe(selected, yes, no)`: like `keyed`, for a selection that
	## can name no row (`Unselected`), which a key type with no spare value
	## needs. A change re-evaluates at most the two rows it concerns.
	keyed_maybe : Signal(ctx, [Selected(k), Unselected]), v, v -> Selection(ctx, k, v)
		where [k.is_eq : k, k -> Bool]
	keyed_maybe = |signal, yes, no| {
		read = signal.read
		{
			mask: eff_mask(signal),
			read: |e, key| if (read(e) == Selected(key)) yes else no,
			tracker: one_tracker(read, Unselected),
		}
	}

	## `keyed_table(cell, see)`: each row sees `see` of what the table in
	## `cell` holds at the row's key, or `Err(Missing)`. A table of `{}`
	## rows is a set of keys (multi-selection, expanded rows); a table of
	## richer rows holds state that belongs to a key (a draft, a request's
	## progress). A turn that writes J keys of the table re-evaluates at
	## most the drawn rows of those keys, found from the table's changes:
	## no copy of the table or of an earlier set is kept to compare with.
	keyed_table : Cell(st, Table(k, a)), (Try(a, [Missing]) -> v) -> Selection(ctx, k, v)
		where [ctx.store : () -> StoreReach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	keyed_table = |source, see| {
		## The context's type, named so its method can be called.
		Ctx : ctx
		store_get = Ctx.store().get
		cell_get = source.get
		get = |e| cell_get(Box.unbox(store_get(e)))
		{
			mask: Sig.cell_bit(source.cell),
			read: |e, key| see(get(e).get(key)),
			tracker: table_tracker(get, Unknown),
		}
	}

	## Whether each row is selected, for the rows of a table whose rows can be
	## (`selectable`): what a drawn row reads through `select`. `serial_of`
	## finds a row's serial in the store. A turn that names a few keys
	## re-evaluates at most their rows.
	picked_rows : Cell(st, SelectionCore.Picks(k)), (st, k -> Try(U64, [Missing])) -> Selection(ctx, k, Bool)
		where [ctx.store : () -> StoreReach(ctx, st)]
	picked_rows = |selection, serial_of| {
		## The context's type, named so its method can be called.
		Ctx : ctx
		store_get = Ctx.store().get
		cell_get = selection.get
		{
			mask: Sig.cell_bit(selection.cell),
			read: |e, key| {
				st = Box.unbox(store_get(e))
				picks = cell_get(st)
				match serial_of(st, key) {
					Ok(serial) => SelectionCore.Picks.selected(picks).contains(serial)
					Err(Missing) => False
				}
			},
			tracker: picks_tracker(|e| cell_get(Box.unbox(store_get(e))), Unknown),
		}
	}

	## The current row of an `each` template. The template runs once per `each`
	## site, not once per row, so it reads the row through these accessors rather
	## than receiving a row value.
	RowRef(outer, item) := { depth : U64 }.{

		## The row's key. It is fixed for the row's lifetime, so it never triggers a refresh.
		key : RowRef(outer, item) -> Signal(Row(outer, item), Str)
		key = |_| { mask: Sig.empty, read: |e| e.key, sel: NoSel }

		## A projection of the row's item. It is re-evaluated only for rows whose new
		## item differs from the old one.
		field : RowRef(outer, item), (item -> a) -> Signal(Row(outer, item), a)
		field = |{ depth }, f| { mask: Sig.bit(depth), read: |e| f(e.item), sel: NoSel }

		## The row's whole item: what a handler or a reaction of the row
		## takes as its reading. Like `field`, it is re-evaluated only for
		## rows whose new item differs from the old one.
		item : RowRef(outer, item) -> Signal(Row(outer, item), item)
		item = |{ depth }| { mask: Sig.bit(depth), read: |e| e.item, sel: NoSel }

		## What this row sees of a [Selection] of text keys (`Selection.select`).
		select : RowRef(outer, item), Selection(outer, Str, v) -> Signal(Row(outer, item), v)
		select = |_, selection| selection.select()
	}

	## An attribute, event listener or focus reference on an element, in context
	## `ctx`. Make one with `attr`, `attr_s`, `attr_presence`, `class`,
	## `class_s`, `test_id`,
	## `test_id_s`, `on`, `on_click`, `ref` or `ref_s`.
	##
	## What is wider than a fixed attribute is boxed: engine/design.md, "Cost
	## of a mounted view".
	Attr(ctx) :: [Static(Web.AttrName, Str), Dyn(Web.AttrName, Box(Signal(ctx, Reading))), On(EventDecl, RoutedHandler(ctx)), KeyOn(Box({ event : EventDecl, handler : RoutedHandler(ctx), keymap : Signal(ctx, Str) })), ShownOn(Box({ property : U8, value : Signal(ctx, Str), handler : HandlerOf(ctx, Bool), showing : Str })), EditedOn(Box({ name : Web.AttrName, value : Signal(ctx, Str), event : Str, shown : (Str -> Str), handler : HandlerOf(ctx, Str) })), Several(List(Attr(ctx))), Part(Web.AttrName, { nth : U64, all : Box(Signal(ctx, Reading)) }), Property(U8, Str), PropertyV(U8, Box(Signal(ctx, Str))), Ref(Box(Signal(ctx, Str)))]

	## A piece of UI in context `ctx`: an element, a text node or a dynamic site
	## (`state`, `derive`, `resource`, `when`, `switch`, `remount_on`, `each`,
	## `table_view` or an effect site).
	## An `Elem` is a description; the engine mounts it once and afterwards updates
	## only what reads a changed layer.
	Elem(ctx) :: [
		Element({ name : Web.Tag, container : [Children, TemplateContent] }, List(Attr(ctx)), List(Elem(ctx))),
		Comment(Str),
		Placed(List([Svg]), Elem(ctx)),

		## A view's site that sets attributes of its parent element, or hears
		## an event on it.
		Reporting(Box(Reported), Elem(ctx)),
		Text(Str),
		Fragment(List(Elem(ctx))),
		TextV(Signal(ctx, Str)),

		## A dynamic site and its conservative read mask, given the depth the
		## site is mounted at (computed without mounting it).
		Site(Mount(ctx), (U64 -> Sig.Mask)),

		## A site that shows one of several branches (`when`, `switch`).
		Branching(Branches(ctx)),
	]

	## `state(init, body)` adds a state layer, starting at `init`, for the elements
	## `body` builds. There is one instance per mount of the site (so one per row
	## inside an `each` row) and it lives as long as the enclosing scope: it is
	## dropped when its branch or row is disposed, and starts again at
	## `init` if remounted. Values from the enclosing context enter `body` with
	## `lift`. Layers nest without limit: past 64 nested layers on one path a
	## write can cost a few extra evaluations, which equality pruning discards.
	state : s, (State(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
	state = |init, body| Site(
		Mount(
			|env, args, tx| {
				depth = Sig.layer(args.depth)
				mount_layer(init, body(state_handle(depth)), State(depth), env, args, tx)
			},
		),
		|d| {
			d1 = Sig.layer(d)
			layer_reads(body(state_handle(d1)), d1)
		},
	)

	## A list of items whose text keys are unique by construction, for `each`
	## and `Html.select`. Build one from outside data with `from_list` (which
	## answers `DuplicateKey(key)` rather than poisoning), keep the first item
	## of each key with `distinct`, or key by 0-based position with `by_position`.
	Rows(item) :: { items : List(item), keys : List(Str) }.{

		## Key every item with `key_of`, refusing the first key two items share.
		from_list : List(item), (item -> Str) -> Try(Rows(item), [DuplicateKey(Str)])
		from_list = |items, key_of| {
			var $seen = Dict.with_capacity(items.len())
			var $keys = List.with_capacity(items.len())
			for item in items {
				key = key_of(item)
				if $seen.contains(key) {
					return Err(DuplicateKey(key))
				}
				$seen = $seen.insert(key, {})
				$keys = $keys.append(key)
			}
			Ok({ items, keys: $keys })
		}

		## Key every item with `key_of`, keeping the first item of each key.
		distinct : List(item), (item -> Str) -> Rows(item)
		distinct = |items, key_of| {
			var $seen = Dict.with_capacity(items.len())
			var $kept = List.with_capacity(items.len())
			var $keys = List.with_capacity(items.len())
			for item in items {
				key = key_of(item)
				if !$seen.contains(key) {
					$seen = $seen.insert(key, {})
					$kept = $kept.append(item)
					$keys = $keys.append(key)
				}
			}
			{ items: $kept, keys: $keys }
		}

		## Key every item by its 0-based position in decimal (`"0"`, `"1"`, ...).
		by_position : List(item) -> Rows(item)
		by_position = |items| {
			var $keys = List.with_capacity(items.len())
			var $index = 0.U64
			while $index < items.len() {
				$keys = $keys.append($index.to_str())
				$index = $index + 1
			}
			{ items, keys: $keys }
		}

		## The rows from 0-based position `start`, at most `count` of them, each
		## with the key it has: a part of a page whose keys were checked once.
		## Only the rows that exist are given, so a part past the end is empty.
		## No key is computed or compared, and no row is copied: the part shares
		## the lists of `rows`, which stay in memory as long as it does.
		slice : Rows(item), { start : U64, count : U64 } -> Rows(item)
		slice = |rows, { start, count }| {
			items: rows.items.sublist({ start, len: count }),
			keys: rows.keys.sublist({ start, len: count }),
		}

		## The rows of `rows`, then those of `more` whose keys `rows` does not
		## have: a part of one page and a row of another, for example. Where
		## both hold a key, the row of `rows` is the one kept. So rows keyed by
		## position lose rows here: the first of `more` has the key `"0"` as
		## the first of `rows` does. Looks at every key of both, and copies
		## `rows` when it is a slice or still in use: cheap for a part and one
		## row, and as dear as the page for a whole page.
		union : Rows(item), Rows(item) -> Rows(item)
		union = |rows, more| {
			var $held = Dict.with_capacity(rows.keys.len())
			for key in rows.keys {
				$held = $held.insert(key, {})
			}
			var $items = rows.items
			var $keys = rows.keys
			var $at = 0.U64
			for key in more.keys {
				if !$held.contains(key) {
					item = more.items.get($at) ?? crash "internal: Core.Rows.union: item"
					$items = $items.append(item)
					$keys = $keys.append(key)
				}
				$at = $at + 1
			}
			{ items: $items, keys: $keys }
		}

		## The items in order, without their keys.
		to_list : Rows(item) -> List(item)
		to_list = |{ items, keys: _ }| items

		## The keys in order, without the items.
		keys : Rows(item) -> List(Str)
		keys = |{ items: _, keys: held }| held

		## The number of rows.
		len : Rows(item) -> U64
		len = |{ items, keys: _ }| items.len()

		## Structural equality on items and keys.
		is_eq : _
	}

	## `each(rows, template)` renders one row per keyed item of `rows`.
	## Rows are matched by key across updates: a surviving row is kept
	## (and moved if needed) rather than rebuilt, a row whose item is unchanged does
	## no work, and a changed item re-evaluates only that row's holes that read it.
	##
	## `template` runs once per site against a [RowRef] and must return a single
	## element. Keys are unique by construction (`Rows`). References in a template
	## are evaluated for each drawn row and must have distinct live names.
	each : Signal(ctx, Rows(item)), (RowRef(ctx, item) -> Elem(Row(ctx, item))) -> Elem(ctx)
		where [item.is_eq : item, item -> Bool]
	each = |rows, template| Site(
		Mount(
			|env, args, tx| {
				depth = Sig.layer(args.depth)
				plan = compile(template(RowRef.{ depth }), depth, args.path, "an each", args.enclosing)
				if tx.fx.startup.pending and !plan.initial_problem.is_empty() {
					crash "contract: ${plan.initial_problem} at site ${show_path(args.path)}"
				}
				if tx.fx.startup.adopting and !plan.adoption_problem.is_empty() {
					crash "contract: ${plan.adoption_problem} at site ${show_path(args.path)}"
				}
				(site, tx1) = alloc_site(tx, args.path)
				tpl = template_bytes(plan)
				tx2 = emit_op(tx1, 7, |c| put_u32(put_u32(c, site), tpl.len().to_u32_wrap()).concat(tpl))
				(anchor, tx3) = if args.sole {
					(0, tx2)
				} else {
					check_construction_text(args.enclosing.construction, { value: "", site: args.path, placement: " (row anchor)" })
					(a, t) = alloc_id(tx2)
					before = args.before
					(a, emit_text(t, { id: a, parent: args.parent, at: before }, ""))
				}
				var $om = Sig.empty
				var $sm = Sig.empty
				for h in plan.holes {
					$om = Sig.mask_or($om, h.mask)
					$sm = Sig.mask_or($sm, h.smask)
				}
				outer_mask = Sig.mask_and($om, Sig.above_bits(depth))
				smask_all = $sm
				dynamic = !plan.mounts.is_empty() or plan.holes.any(|hole| hole.kind == 5)
				cfg = { site, parent: args.parent, anchor, sole: args.sole, depth, path: args.path, source: eff_mask(rows), over: args.over, key: {}, plan, dynamic, outer_mask, sel_mask: smask_all, readers: template_readers(plan.holes, depth) }
				list = (rows.read)(env)
				(cols, tx4) = append_rows(cfg, cols_for(plan, list.items.len()), |k, it| Row.{ outer: env, key: k, item: it }, list, 0, count_evals(tx3, 1))
				# Nested sites in the template report their static reads (kreads),
				# which also covers rows mounted later.
				reads = Sig.mask_or(Sig.mask_or(Sig.mask_or(eff_mask(rows), outer_mask), smask_all), Sig.mask_and(plan.kreads, Sig.above_bits(depth)))
				# The probe's `Mounted` fact, built only while a harness records.
				mounted = if (recording(tx4)) probe_note(tx4, Mounted({ cap: args.cap, kind: Each, depth, reads: Sig.mask_or(Sig.mask_or(eff_mask(rows), outer_mask), smask_all), static: Sig.mask_or(eff_mask(rows), Sig.mask_and(elem_reads(template(RowRef.{ depth }), depth), Sig.above_bits(depth))) })) else tx4
				(each_inst(cfg, rows, no_orphans(), cols), reads, if (plan.mounts.is_empty()) mounted else acts_on(mounted, Sig.mask_or(cfg.over, cfg.source)))
			},
		),
		|d| {
			d1 = Sig.layer(d)
			Sig.mask_or(eff_mask(rows), Sig.mask_and(elem_reads(template(RowRef.{ depth: d1 }), d1), Sig.above_bits(d1)))
		},
	)

	## Which rows of a table a view shows and in what order: `keep`
	## says whether a row is in the view, and `sort` gives the value it is
	## ordered by (`s.order_relative_to`). Ties where two sort values compare
	## `Same` keep the order their keys entered the table, so the order is
	## total by construction and equal sort values never poison.
	QueryPlan(k, v, s) : { keep : k, v -> Bool, sort : k, v -> s }

	## The part of a view that is drawn: `count` rows from position
	## `start` of the view's order.
	Window : { start : U64, count : U64 }

	## Whether a view site also sets the attribute of this name on its parent
	## element to the number of rows it keeps, in decimal.
	RowCount : [Uncounted, Counted(Web.AttrName)]

	## Whether a view site also answers an event of its parent element with
	## the keys at windows of its order ([Core.view_ranges]).
	RowRanges(ctx, k, v) : [Unranged, Ranged(ViewRanges(ctx, k)), Selecting(RowGestures(ctx, k, v))]

	## The gestures of a list that selects rows, for a view of its table.
	## `read` reads an event of the parent element into a gesture. The site
	## applies it to the selection `picks` finds (`Gestures.apply`) and
	## `answered` writes what it did, and says to which place the list should
	## scroll. The attribute `answer` of the parent then holds the gesture's
	## number and that place. `cell` is the table's, which must be the view's, and
	## `chosen` the selection's.
	RowGestures(ctx, k, v) : { cell : U64, chosen : U64, order : Web.AttrName, answer : Web.AttrName, event : Str, lets : (k, v -> Bool), read : (Payload, List(U32) -> { number : U64, order : U64, gesture : Gestures.Gesture }), picks : (ctx -> SelectionCore.Picks(k)), answered : (ctx, Gestures.Done(k) -> { env : ctx, wrote : Sig.Wrote, place : [At(U64), NoPlace] }) }

	## What a gesture leaves selected: how many rows, and their keys when they
	## are asked for.
	Chosen(k) : { count : U64, keys : ({} -> List(k)) }

	## The rows that the user dragged, in the order of the list that they came
	## from, and where they go: before a row that isn't one of them, or last.
	Moved(k) : { keys : List(k), place : [First, Last, Before(k), After(k)] }

	## The gestures of a list on the rows of a selectable table. `on_change`
	## runs after a gesture that changed the selection, and can change it again
	## in the same turn. `on_activate` gets the row that a gesture opens, and
	## `on_menu` the rows that a menu is for. `on_move` gets the rows that the
	## user dropped.
	row_gestures : Selectable(st, wrapped, k, v), { event : Str, order : Web.AttrName, answer : Web.AttrName, read : (Str -> { number : U64, order : U64, gesture : Gestures.Gesture }), on_change : [NoHandler, Runs(HandlerOf(ctx, Chosen(k)))], on_activate : [NoHandler, Runs(HandlerOf(ctx, k))], on_menu : [NoHandler, Runs(HandlerOf(ctx, List(k)))], on_move : [NoHandler, Runs(HandlerOf(ctx, Moved(k)))] } -> RowGestures(ctx, k, v)
		where [ctx.store : () -> StoreReach(ctx, st)]
	row_gestures = |{ rows, selection, lets, keys_of, keeps }, { event: heard, order, answer, read, on_change, on_activate, on_menu, on_move }| {
		## The context's type, named so its methods can be called.
		Ctx : ctx
		{ get: store_get, over: store_over } = Ctx.store()
		{
			cell: rows.cell,
			chosen: selection.cell,
			order,
			answer,
			event: heard,
			lets,
			read: |payload, site| read((text_kind.decode)(payload, site)),
			picks: |env| (selection.get)(Box.unbox(store_get(env))),
			answered: |env, { picks, place, opens }| {
				# The ends of the range are kept too, which no reader sees.
				env1 = store_over(env, |st| (selection.put)(st, picks))
				changed = SelectionCore.Picks.is_changed(picks)
				wrote1 = if (changed) Sig.one_cell(selection.cell) else Sig.none
				had_focus = match (on_change, picks.ends_of()) {
					(Runs(_), Ends({ focus, .. })) if place != NoPlace and changed => {
						st = Box.unbox(store_get(env1))
						keeps((rows.get)(st), (selection.get)(st), focus.key)
					}
					_ => False
				}
				(env2, wrote2) = match on_change {
					Runs({ run }) if changed => {
						chosen = {
							count: picks.selected().len(),
							keys: |_| {
								st = Box.unbox(store_get(env1))
								keys_of((rows.get)(st), (selection.get)(st))
							},
						}
						run(env1, chosen)
					}
					_ => (env1, Sig.none)
				}
				# A row that the gesture selected and the app then refused is no place
				# to scroll to.
				kept = match (on_change, picks.ends_of()) {
					(Runs(_), Ends({ focus, .. })) if place != NoPlace and changed => {
						st = Box.unbox(store_get(env2))
						keeps((rows.get)(st), (selection.get)(st), focus.key) or !had_focus
					}
					_ => True
				}
				(env3, wrote3) = match opens {
					Row(key) => match on_activate {
						Runs({ run }) => run(env2, key)
						NoHandler => (env2, Sig.none)
					}
					MenuOf(keys) => match on_menu {
						Runs(handler) => (holding(handler).run)(env2, keys)
						NoHandler => (env2, Sig.none)
					}
					Dropped(moved) => match on_move {
						Runs(handler) => (holding(handler).run)(env2, moved)
						NoHandler => (env2, Sig.none)
					}
					NoRow => (env2, Sig.none)
				}
				{ env: env3, wrote: Sig.union(wrote1, Sig.union(wrote2, wrote3)), place: if (kept) place else NoPlace }
			},
		}
	}

	## An event of a view's parent element that the view's site answers:
	## `ask` reads the event's text into the order it was made against, the
	## windows, and the handler that takes their keys. The windows' tags stay
	## inside `ask`, so a site needs no type for them.
	ViewRanges(ctx, k) : { order : Web.AttrName, event : Str, ask : (Payload, List(U32) -> { order : U64, windows : List(Window), answer : (ctx, Try(List(List(k)), [OrderChanged]) -> (ctx, Sig.Wrote)) }) }

	## Keys at windows of a view's order, for an event that names rows by
	## position. The site sets the attribute `order` of its parent element to
	## its order's revision, listens there for `event`, and runs `on_keys`
	## with the keys at the windows `read` finds in the event's text, or with
	## `OrderChanged` when the text names another revision.
	view_ranges : { event : Str, order : Web.AttrName, read : (Str -> { order : U64, windows : List({ tag : t, window : Window }) }), on_keys : HandlerOf(ctx, Try(List({ tag : t, keys : List(k) }), [OrderChanged])) } -> ViewRanges(ctx, k)
	view_ranges = |{ event: heard, order, read, on_keys: { run } }| {
		order,
		event: heard,
		ask: |payload, site| {
			asked = read((text_kind.decode)(payload, site))
			{
				order: asked.order,
				windows: asked.windows.map(|{ window, .. }| window),
				answer: |env, found| {
					range_result = found.map_ok(|lists| List.map2(asked.windows, lists, |{ tag, .. }, keys| { tag, keys }))
					holder = [range_result]
					kept_until(holder, run(env, range_result))
				},
			}
		},
	}

	## What a `table_view` site shows of its table. `query` is plain
	## data the site can compare (a filter and an order the user chose),
	## and `plan` turns it into the [QueryPlan] that selects and orders rows;
	## `window` is the part of that order to draw. `count` and `ranges` are
	## what the site does with its parent element ([RowCount], [RowRanges]):
	## the parent must be an element the site's own block mounts. A site at
	## the top of a branch or of the page, or anywhere in a drawn row, knows
	## only an anchor, and using either there is a contract error at mount, as
	## is a reserved transport name.
	TableViewProps(ctx, q, k, v, s) := { query : Signal(ctx, q), plan : (q -> QueryPlan(k, v, s)), window : Signal(ctx, Window), count : RowCount ?? Uncounted, ranges : RowRanges(ctx, k, v) ?? Unranged }

	## What an `ordered_view` site shows of its table.
	OrderedViewProps(ctx, k, v) := { window : Signal(ctx, Window), count : RowCount ?? Uncounted, ranges : RowRanges(ctx, k, v) ?? Unranged }

	## What an `ordered_view_where` site shows of its table: the rows
	## `keep(query)` lets through.
	OrderedViewWhereProps(ctx, q, k, v) := { query : Signal(ctx, q), keep : (q -> (k, v -> Bool)), window : Signal(ctx, Window), count : RowCount ?? Uncounted, ranges : RowRanges(ctx, k, v) ?? Unranged }

	## `table_view(table, props, template)` renders one row for each
	## row of `table` in the window of a filtered, sorted view of it
	## ([TableViewProps]). The site owns the view (the ordered keys of every row
	## that passes the filter) and keeps it up to date from the table's
	## changes: a turn that wrote rows costs those rows, a search
	## and a move in the ordered keys each, whatever the size of the table.
	## No list of rows is built, kept or compared. The window's changes are
	## applied as row operations: a row that left is removed, one that
	## entered is created, one that moved is moved with its nodes and any
	## state nested in it, and one whose row was written re-evaluates its
	## holes.
	##
	## `template` runs once per site and must return a single element. It
	## is given the row's key and a handle on the row's value, a [State] of
	## the row's scope: a read is the row of that key in the table, and a
	## write is `Table.update` of that key in that table, so a row's
	## handlers cannot name another table by mistake, and a component drawn
	## over a `State` draws a row as it draws anything else. A change of
	## `query` (to an unequal value) or a whole rewrite of the table
	## rebuilds the view, in the size of the table; a change of `window`
	## costs the two windows.
	##
	## The site finds a mounted row by the table's key itself, in an index
	## it keeps through the key's `is_eq` and `to_hash`, never by a text of
	## the key.
	table_view : Cell(st, Table(k, v)), TableViewProps(ctx, q, k, v, s), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> StoreReach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool, s.order_relative_to : s, s -> [Before, Same, After]]
	table_view = |source, props, template| {
		plan = props.plan
		view_site(
			{ cell: source.cell, get: source.get, row: |depth, path| view_row_of(source, depth, path, { read: |held, key| TableCore.read_or_was(held, key), write: |held, key, f| held.update(key, f), kind: "table_view" }) },
			{
				query: props.query,
				window: props.window,
				report: view_report(props.count, props.ranges, source.cell),
				kind: "held view",
				name: "table_view",
				orphan_stamp: |held, key| TableCore.orphan_stamp(held, key),
				live_stamp: |held, key| TableCore.stamp_of(held, key),
				build: |held, q, window, site| {
					built = View.build(held, { query: plan(q), window, limit: view_chunk, site })
					{ view: built, placed: held.len() }
				},
				follow: |view, held, _asked| {
					{ view: followed, placed, reached, touched, reordered, wrote, .. } = view.follow(held)
					{ view: followed, placed, reached, touched, reordered, wrote }
				},
				draw: |view, held, { query, window, wrote }| match query {
					Same => {
						drawn = view.draw(held, { query: Same, window, wrote })
						{ view: drawn.view, changes: drawn.changes, placed: 0 }
					}
					New(q) => {
						# A changed query places every row of the table again.
						drawn = view.draw(held, { query: New(plan(q)), window, wrote })
						{ view: drawn.view, changes: drawn.changes, placed: held.len() }
					}
				},
				kept: |view| view.len(),
				place_of: |view, held, key| view.place_of(held, key),
				window_of: |view| view.window_of(),
				shown: |view| view.shown_keys(),
				keys_at: |view, _held, windows| view.keys_at(windows).keys,
				gesture: |view, held, { picks, gesture, at, lets }| Gestures.apply(picks, gesture, at, Sorted(view, held), lets),
				drift: |view, held, q, window| {
					fresh = View.build(held, { query: plan(q), window, limit: view_chunk, site: "" })
					if !TableCore.is_ready(held) {
						"its held was not rearmed when the last writing turn ended"
					} else if view.version() != TableCore.version(held) {
						"it is at version ${view.version().to_str()} of its held, which is at version ${TableCore.version(held).to_str()}"
					} else if view.window_of() != window {
						"its window is ${Str.inspect(view.window_of())} but the window's value is ${Str.inspect(window)}"
					} else if view.keys() != fresh.keys() {
						"its ordered keys are not those of a view built from scratch: ${Str.inspect(view.keys().take_first(40))} against ${Str.inspect(fresh.keys().take_first(40))} (first 40)"
					} else if view.shown_keys() != fresh.shown_keys() {
						"its window is ${Str.inspect(view.shown_keys())} but a view built from scratch shows ${Str.inspect(fresh.shown_keys())}"
					} else {
						""
					}
				},
			},
			template,
		)
	}

	## `ordered_view(table, { window }, template)` draws the rows of an
	## ordered table cell in the window of the table's own order. The table
	## holds the order, so the site keeps none: mounting, scrolling and a
	## whole rewrite cost the rows drawn, never the table. A turn that only
	## wrote rows marks the drawn rows of the keys it wrote; one that changed
	## the order looks up where each key it placed now is, and when that
	## reaches the window, changes the rows drawn once, from the window
	## before to the window after. The template is a table view's: a row's
	## key and a [State] of its row.
	ordered_view : Cell(st, OrderedTable(k, v)), OrderedViewProps(ctx, k, v), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> StoreReach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	ordered_view = |source, props, template| Core.ordered_view_site(source, { query: Core.const({}), filter: |_| Every, window: props.window }, view_report(props.count, props.ranges, source.cell), template)

	## `ordered_view_where(table, { query, keep, window }, template)` draws
	## the rows of an ordered table that `keep(query)` lets through, in the
	## table's order. The site keeps the keys it lets through, in a sequence
	## of their own: a written row enters or leaves it as `keep` answers, and
	## a key the turn placed is found its place again by a search against the
	## table's order. A change of `query` (to an unequal value), a whole
	## rewrite and changes large next to the table pass over the table.
	ordered_view_where : Cell(st, OrderedTable(k, v)), OrderedViewWhereProps(ctx, q, k, v), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> StoreReach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
	ordered_view_where = |source, props, template| {
		keep = props.keep
		Core.ordered_view_site(source, { query: props.query, filter: |q| Kept(keep(q)), window: props.window }, view_report(props.count, props.ranges, source.cell), template)
	}

	## The site of an ordered view, filtered or not: the
	## view site of every table view, over an [OrderedView].
	ordered_view_site : Cell(st, OrderedTable(k, v)), { query : Signal(ctx, q), filter : (q -> [Every, Kept((k, v -> Bool))]), window : Signal(ctx, Window) }, ViewReport(ctx, k, v), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> StoreReach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
	ordered_view_site = |source, { query, filter, window }, report, template| view_site(
		{ cell: source.cell, get: source.get, row: |depth, path| view_row_of(source, depth, path, { read: |held, key| OrderedTableCore.read_or_was(held, key), write: |held, key, f| held.update(key, f), kind: "ordered_view" }) },
		{
			query,
			window,
			report,
			kind: "ordered view",
			name: "ordered_view",
			orphan_stamp: |held, key| OrderedTableCore.orphan_stamp(held, key),
			live_stamp: |held, key| OrderedTableCore.stamp_of(held, key),
			build: |held, q, shown_window, site| OrderedView.build(held, { filter: filter(q), window: shown_window, limit: ordered_chunk, site }),
			follow: |view, held, asked| {
				{ view: followed, placed, reached, touched, reordered, wrote, .. } = view.follow(held, asked)
				{ view: followed, placed, reached, touched, reordered, wrote }
			},
			draw: |view, held, { query: asked, window: shown_window, wrote }|
				view.draw(
					held,
					{
						query: match asked {
							Same => Same
							New(q) => New(filter(q))
						},
						window: shown_window,
						wrote,
					},
				),
			kept: |view| view.len(),
			place_of: |view, held, key| view.place_of(held, key),
			window_of: |view| view.window_of(),
			shown: |view| view.shown_keys(),
			keys_at: |view, held, windows| view.keys_at(held, windows).keys,
			gesture: |view, held, { picks, gesture, at, lets }| Gestures.apply(picks, gesture, at, one_listing(Placed(view, held)), lets),
			drift: |view, held, q, shown_window| view.drift(held, filter(q), shown_window),
		},
		template,
	)

	## `when(cond, yes, no)` builds only the branch `cond` selects, and rebuilds it
	## when `cond` changes, disposing the old branch with everything it owns.
	## Because the unselected branch is never built, recursive UI can be expressed
	## directly.
	when : Signal(ctx, Bool), (() -> Elem(ctx)), (() -> Elem(ctx)) -> Elem(ctx)
	when = |cond, yes, no| {
		read = cond.read
		Branching({
			kind: When,
			mask: eff_mask(cond),
			count: 2,
			mount: |at, env, place, tx| mount_branch(if (at == 0) yes() else no(), env, place, tx),
			tell: |asked| match asked {
				Which(env) => At(Ok(if (read(env)) 0 else 1))
				About(at, question) => about_branch(if (at == 0) yes() else no(), question)
			},
		})
	}

	## An owning deferred body. Static content is an ordinary checked description;
	## only the active block owns live state and effects. Readiness is sampled by
	## Changed and again on the routed opportunity, never by the task adapter.
	placeholder : Signal(ctx, Bool), Elem(ctx), (() -> Elem(ctx)) -> Elem(ctx)
	placeholder = |ready, static, body| Site(
		Mount(
			|env, args, tx| {
				check_construction_text(args.enclosing.construction, { value: "", site: args.path, placement: " (placeholder anchor)" })
				(anchor, tx1) = alloc_id(tx)
				tx2 = emit_text(tx1, { id: anchor, parent: args.parent, at: args.before }, "")
				id = tx2.fx.startup.next
				if id == 18446744073709551615 {
					crash "resource_limit: placeholder lifetime address exhausted"
				}
				tx3 = with_fx(tx2, |effects| { ..effects, startup: { ..effects.startup, next: id + 1 } })
				(block, tx4) = mount_block(env, static, args.depth, args.path, 0, anchor, { cap: args.cap, over: args.over, enclosing: args.enclosing }, bump(count_evals(tx3, 1), w_scopes_created, 1))
				eligible = (ready.read)(env)
				tx5 = if eligible {
					ready_append(tx4, id, args.path)
				} else tx4
				reads = Sig.mask_or(eff_mask(ready), elem_reads(body(), args.depth))
				cfg = { ready, body, anchor, id, depth: args.depth, path: args.path, cap: args.cap, over: args.over, enclosing: args.enclosing }
				# The probe's `Mounted` fact, built only while a harness records.
				mounted = if (recording(tx5)) probe_note(tx5, Mounted({ cap: args.cap, kind: Placeholder, depth: args.depth, reads: Sig.mask_or(eff_mask(ready), block.reads), static: Sig.mask_or(eff_mask(ready), elem_reads(body(), args.depth)) })) else tx5
				(placeholder_inst(cfg, True, block), reads, acts_on(mounted, Sig.mask_or(args.over, eff_mask(ready))))
			},
		),
		|depth| Sig.mask_or(eff_mask(ready), elem_reads(body(), depth)),
	)

	## `switch(sel, cases, body)` builds `body(k)` for the current value `k` of
	## `sel`, and rebuilds it when `sel` changes to a different case. `cases` lists
	## every value `sel` can take, so the site listens to everything any branch
	## could read; a value outside `cases` is a contract error.
	switch : Signal(ctx, k), List(k), (k -> Elem(ctx)) -> Elem(ctx)
		where [k.is_eq : k, k -> Bool]
	switch = |sel, cases, body| {
		read = sel.read
		branch = |at| cases.get(at) ?? crash "internal: Core.switch: case"
		Branching({
			kind: Switch,
			mask: eff_mask(sel),
			count: cases.len(),
			mount: |at, env, place, tx| mount_branch(body(branch(at)), env, place, tx),
			tell: |asked| match asked {
				Which(env) => {
					now = read(env)
					At(cases.find_first_index(|case| case == now).map_err(|_| NotACase))
				}
				About(at, question) => about_branch(body(branch(at)), question)
			},
		})
	}

	## `remount_on(key, body)` builds `body()` and, whenever `key`
	## changes to a value unequal to the one the body was built for,
	## disposes it and builds it again from scratch, as `switch` does when
	## its case changes: its nodes are removed, state inside starts again at
	## its initial value, timers and subscriptions inside are cancelled, and
	## requests in flight inside are kept and delivered to this site, where
	## a write to the disposed state is skipped. This is how state that
	## belongs to one key (a draft for one message) starts again when
	## the key changes. The body takes no argument, so what it reads does
	## not depend on the key, and the site's static reads are the key's and
	## the body's. An equal key costs one evaluation of the key and a
	## refresh of what else changed; an unequal one costs disposing and
	## mounting the body. The site keeps the key the body was built for, to
	## compare, so a key should be small, such as an id.
	remount_on : Signal(ctx, k), (() -> Elem(ctx)) -> Elem(ctx)
		where [k.is_eq : k, k -> Bool]
	remount_on = |key, body| Site(
		Mount(
			|env, args, tx| {
				check_construction_text(args.enclosing.construction, { value: "", site: args.path, placement: " (branch anchor)" })
				(anchor, tx1) = alloc_id(tx)
				before = args.before
				tx2 = emit_text(tx1, { id: anchor, parent: args.parent, at: before }, "")
				k = (key.read)(env)
				(block, tx3) = mount_block(env, body(), args.depth, args.path, 0, anchor, { cap: args.cap, over: args.over, enclosing: args.enclosing }, bump(count_evals(tx2, 1), w_scopes_created, 1))
				reads = if (Sig.any_bit(args.cap)) args.cap else Sig.mask_or(eff_mask(key), block.reads)
				w = { key, body, anchor, depth: args.depth, path: args.path, cap: args.cap, over: args.over, enclosing: args.enclosing }
				# The probe's `Mounted` fact, built only while a harness records.
				mounted = if (recording(tx3)) probe_note(tx3, Mounted({ cap: args.cap, kind: Remount, depth: args.depth, reads: Sig.mask_or(eff_mask(key), block.reads), static: Sig.mask_or(eff_mask(key), elem_reads(body(), args.depth)) })) else tx3
				(remount_inst(w, Box.box(k), no_orphans(), True, block), reads, acts_on(mounted, Sig.mask_or(args.over, eff_mask(key))))
			},
		),
		|d| Sig.mask_or(eff_mask(key), elem_reads(body(), d)),
	)

	## `derive(input, body)` evaluates `input` once per change of the layers it
	## reads and gives `body` the result as a new layer. Readers inside `body` that
	## read only the derived value do no work while it is equal to the previous
	## result, so use `derive` for a value that is expensive or read in many
	## places. Values from the enclosing context enter `body` with `lift`.
	derive : Signal(ctx, a), (Signal(In(ctx, a), a) -> Elem(In(ctx, a))) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	derive = |input, body| kept_reading({ mask: eff_mask(input), first: input.read, next: |e, _| Now((input.read)(e)), equal: Old }, body)

	## A `derive` whose reading is made from the one before, which its site
	## keeps: `first` gives the first value from the context, and `next` is also
	## given the last one, which it can keep without working out another
	## (`Still`). A new value that equals the last wakes nothing. `equal`
	## says which of the two the site then keeps: the old one, so that every
	## reader has the same value also if `is_eq` leaves a part of it out, or
	## the new one, if the readers can see no such part.
	kept_reading : KeptReading(ctx, a), (Signal(In(ctx, a), a) -> Elem(In(ctx, a))) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	kept_reading = |input, body| Site(
		Mount(
			|env, args, tx| {
				depth = Sig.layer(args.depth)
				v = (input.first)(env)
				elem = body({ mask: Sig.bit(depth), read: |e| e.value, sel: NoSel })
				(block, tx1) = mount_block(In.{ outer: env, value: v }, elem, depth, args.path, args.parent, args.before, { cap: args.cap, over: Sig.mask_or(args.over, input.mask), enclosing: args.enclosing }, count_evals(tx, 1))
				# Everything the body reads except this layer, which only this
				# site changes (refreshing its block itself): a state below it
				# reports its bit upward, and the Changed pass must find it here.
				reads = Sig.mask_or(Sig.without(block.reads, Sig.own_bit(depth)), input.mask)
				# The probe's `Mounted` fact, built only while a harness records.
				mounted = if (recording(tx1)) probe_note(tx1, Mounted({ cap: args.cap, kind: Derive, depth, reads, static: Sig.mask_or(input.mask, Sig.without(elem_reads(body({ mask: Sig.bit(depth), read: |e| e.value, sel: NoSel }), depth), Sig.own_bit(depth))) })) else tx1
				(derive_inst(input, v, block, depth), reads, mounted)
			},
		),
		|d| {
			d1 = Sig.layer(d)
			Sig.mask_or(input.mask, Sig.without(elem_reads(body({ mask: Sig.bit(d1), read: |e| e.value, sel: NoSel }), d1), Sig.own_bit(d1)))
		},
	)

	## `body`, given how many of a table's selected rows `keep` of the query
	## lets through, and the key of the row if it is one. The site keeps its count and corrects it from the keys
	## that a turn wrote or selected (`SelectionCore.Picks.tally`), so a click
	## doesn't pass over the table.
	selected_in : { rows : Cell(st, wrapped), selection : Cell(st, SelectionCore.Picks(k)) }, (wrapped -> Table(k, v)), Signal(ctx, q), (q -> (k, v -> Bool)), ({ count : Signal(In(ctx, Tallied(q, k)), U64), only : Signal(In(ctx, Tallied(q, k)), [One(k), NotOne]) } -> Elem(In(ctx, Tallied(q, k)))) -> Elem(ctx)
		where [ctx.store : () -> StoreReach(ctx, st), q.is_eq : q, q -> Bool, k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selected_in = |{ rows, selection }, rows_of, query, keep, body| {
		## The context's type, named so its method can be called.
		Ctx : ctx
		store_get = Ctx.store().get
		kept_reading(
			{
				mask: Sig.mask_or(eff_mask(query), Sig.mask_or(Sig.cell_bit(rows.cell), Sig.cell_bit(selection.cell))),
				first: |env| {
					st = Box.unbox(store_get(env))
					asked = (query.read)(env)
					{ query: asked, tally: (selection.get)(st).tally(rows_of((rows.get)(st)), keep(asked), First) }
				},
				next: |env, last| {
					st = Box.unbox(store_get(env))
					picks = (selection.get)(st)
					# Whatever the turn wrote and whatever the query, nothing of
					# nothing is let through.
					was_none = SelectionCore.Tally.is_of_none(last.tally)
					if was_none and picks.is_none() and SelectionCore.Tally.is_of(last.tally, picks) {
						Still
					} else {
						asked = (query.read)(env)
						seen = if (was_none or last.query == asked) After(last.tally) else First
						Now({ query: asked, tally: picks.tally(rows_of((rows.get)(st)), keep(asked), seen) })
					}
				},
				# The readers get the count and the key, which `is_eq` compares.
				equal: New,
			},
			|kept| body({
				count: kept.map(|{ tally, .. }| SelectionCore.Tally.count_of(tally)),
				only: kept.map(|{ tally, .. }| SelectionCore.Tally.only_of(tally)),
			}),
		)
	}

	## A decision about the selected rows a view shows. `listed` finds their
	## keys, for the query, in the store as the handler finds it. Nothing is
	## worked out before the handler runs.
	handle_listed : { rows : Cell(st, wrapped), selection : Cell(st, SelectionCore.Picks(k)) }, Signal(ctx, q), (SelectionCore.Picks(k), wrapped, q -> List(k)), (Iter(k), p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> StoreReach(ctx, st)]
	handle_listed = |{ rows, selection }, query, listed, decide| {
		## The context's type, named so its methods can be called.
		Ctx : ctx
		{ get: store_get, over: store_over } = Ctx.store()
		read = query.read
		{
			run: |env, payload| {
				st = Box.unbox(store_get(env))
				keys = listed((selection.get)(st), (rows.get)(st), read(env))
				store_writes(store_over, env, decide(keys.iter(), payload))
			},
		}
	}

	## What a `selected_in` site keeps: two are equal if they count the same
	## number, and the same row if it is one.
	Tallied(q, k) := { query : q, tally : SelectionCore.Tally(k) }.{

		## Whether two readings say the same.
		is_eq : Tallied(q, k), Tallied(q, k) -> Bool
			where [k.is_eq : k, k -> Bool]
		is_eq = |a, b| SelectionCore.Tally.count_of(a.tally) == SelectionCore.Tally.count_of(b.tally) and SelectionCore.Tally.only_of(a.tally) == SelectionCore.Tally.only_of(b.tally)

		## The number, for a failure's text.
		to_inspect : Tallied(q, k) -> Str
		to_inspect = |{ tally, .. }| "${SelectionCore.Tally.count_of(tally).to_str()} selected"
	}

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

		## Animate this call's batch with unique types in first-issue order. Mount
		## and its follow-ups are ignored; an unavailable browser API applies it
		## immediately. This command has no result or in-flight slot.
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
	## and nothing that awaits a result. It is what a cleanup's plan returns
	## (`on_cleanup`): a request that awaits a result would outlive the scope
	## that asked for it, and this type has no such tag, so a cleanup that
	## asks for one does not compile. Each tag carries what the tag of the
	## same name in [Request] carries.
	Command : [
		ServiceCommand(ServiceCommand),

		## Animate this call's batch with unique types in first-issue order. Mount
		## and its follow-ups are ignored; an unavailable browser API applies it
		## immediately. This command has no result or in-flight slot.
		ViewTransition(List(Str)),
		Focus(Str),
		Blur(Str),
		SelectText(Str),
		ApplyValue(Str),
		FocusInPlace(Str),
		ScrollIntoView(Str, { block : Align, inline : Align, behavior : ScrollBehavior }),
		ScrollTo(Str, { top : Edge, left : Edge, behavior : ScrollBehavior }),
	]

	## A request paired with its own result reader. Construct one with the
	## typed request functions, or use raw when the whole Result is intended.
	Ask(output, error) :: { request : Request, read : (Result -> Try(output, error)) }.{

		## Transform a successful answer without changing the request or its errors.
		map_ok : Ask(a, e), (a -> b) -> Ask(b, e)
		map_ok = |{ request, read }, f| { request, read: |raw_result| read(raw_result).map_ok(f) }

		## Transform an error without changing the request or its answer type.
		map_err : Ask(o, a), (a -> b) -> Ask(o, b)
		map_err = |{ request, read }, f| { request, read: |raw_result| read(raw_result).map_err(f) }

		## Classify the whole typed result, for example an HTTP status as an error.
		map : Ask(a, e), (Try(a, e) -> Try(b, f)) -> Ask(b, f)
		map = |{ request, read }, f| {
			request,
			read: |raw_result| {
				answer = read(raw_result)
				holder = [answer]
				kept_until(holder, f(answer))
			},
		}

		## The request as data, for pure tests of a plan's URL, payload and policies.
		sent : Ask(o, e) -> Request
		sent = |{ request, read: _ }| request
	}

	## Internal construction for the platform's typed request modules. The
	## public Ask exposes only transformations and inspection of what it sends.
	make_ask : Request, (Result -> Try(output, error)) -> Ask(output, error)
	make_ask = |request, read| { request, read }

	## Unwrap a typed request into its raw request and result reader, so peer
	## frontends sharing platform services can dispatch an Ask without wrapping it.
	unwrap_ask : Ask(output, error) -> { request : Request, read : (Result -> Try(output, error)) }
	unwrap_ask = |{ request, read }| { request, read }

	## Deliberately keep every raw result arm for a protocol-level reaction.
	raw : Request -> Ask(Result, [])
	raw = |request| { request, read: |raw_result| Ok(raw_result) }

	## Pair an asker's request with its declared reader once, when it is asked.
	ask_of : asker, input -> Ask(output, error)
		where [asker.request : asker, input -> Request, asker.result : asker, Result -> Try(output, error)]
	ask_of = |asker, input| { request: asker.request(input), read: |raw_result| asker.result(raw_result) }

	## A command has no answer, so it fits any result type a plan shares.
	command : Command -> Ask(output, error)
	command = |value| { request: command_request(value), read: |_| crash "contract: a command received a result" }

	## An opaque service outcome, a follow-up answer or an admission refusal.
	Result : [ServiceResult(ServiceResult), Now, Refused]

	## Queue one follow-up in the same turn; it has no failure result.
	again : {} -> Ask({}, error)
	again = |_| Core.make_ask(
		Self,
		|raw_result| match raw_result {
			Now => Ok({})
			_ => crash "contract: again received a result other than Now"
		},
	)

	## A sampled transfer count. Unknown never substitutes a guessed total.
	Transfer : { direction : [Sending, Receiving], done : U64, total : [Known(U64), Unknown] }

	## A progress decision, separate from a request’s final result reaction.
	ProgressReaction(ctx, a) :: { run : (ctx, a, Transfer -> (ctx, Sig.Wrote)) }

	## Sampling interval requested by an application or platform; intervals below 16 ms use 16 ms.
	ProgressProps := { every_ms : U32 ?? 100 }

	## A platform reaction to non-final service frames, separate from a request's final result.
	UpdateReaction(ctx, a) :: { run : (ctx, a, Services.Update -> (ctx, Sig.Wrote)) }

	## Apply a pure decision’s writes for a sampled transfer count and the original item.
	store_progress : (a, Transfer -> List(Write(st))) -> ProgressReaction(ctx, a)
		where [ctx.store : () -> StoreReach(ctx, st)]
	store_progress = |decide| {
		Ctx : ctx
		store_over = Ctx.store().over
		{ run: |env, a, transfer| store_writes(store_over, env, decide(a, transfer)) }
	}

	## Apply a pure decision's writes for a non-final service frame and the original item.
	store_update : (a, Services.Update -> List(Write(st))) -> UpdateReaction(ctx, a)
		where [ctx.store : () -> StoreReach(ctx, st)]
	store_update = |decide| {
		Ctx : ctx
		store_over = Ctx.store().over
		{ run: |env, a, frame| store_writes(store_over, env, decide(a, frame)) }
	}

	## Reduce a non-final service frame into local state. Reparented writes to
	## retired state are skipped in the same way as final-result writes.
	state_update : State(ctx, s), (s, a, Services.Update -> s) -> UpdateReaction(ctx, a)
	state_update = |{ mask: _, writes: wrote, get: _, modify }, f| { run: |env, a, frame| (modify(env, |value| f(value, a, frame)), Sig.written_by(wrote)) }

	## Ask all requests at this site that support non-final frames to deliver them
	## at the requested sampling interval, using the original issued-for item.
	with_updates : Reaction(ctx, a, result), ProgressProps, UpdateReaction(ctx, a) -> Reaction(ctx, a, result)
	with_updates = |reaction, props, update_reaction| { ..reaction, progress: Reporting({ every_ms: clamp_interval(props.every_ms), run: update_reaction.run }) }

	## What an effect site does with a result: what it writes, given the value
	## the request was issued for and its typed result. Make one with `State.on_result`
	## or `store_reaction`, or use `ignore`. Like a handler's, its `run` returns
	## the set it wrote.
	Reaction(ctx, a, result) :: { run : (ctx, a, result -> (ctx, Sig.Wrote)), progress : UpdateHandler(ctx, a) }.{

		## Ask all requests at this site that support progress to sample it, using
		## the original issued-for item and ordinary turn settlement.
		with_progress : Reaction(ctx, a, result), ProgressProps, ProgressReaction(ctx, a) -> Reaction(ctx, a, result)
		with_progress = |reaction, props, progress_reaction| {
			run = progress_reaction.run
			{ ..reaction, progress: Reporting({ every_ms: clamp_interval(props.every_ms), run: |env, a, frame| run(env, a, decode_transfer_frame(frame)) }) }
		}

		## One reaction that runs `first` and then `second` on the same
		## result, as one atomic write: `second` receives the environment
		## `first` returned, so it sees `first`'s writes, and the result's
		## turn reports the union of both write sets, which settle outermost
		## first. Costs one closure call more per result.
		also : Reaction(ctx, a, result), Reaction(ctx, a, result) -> Reaction(ctx, a, result)
		also = |first, second| {
			run_first = first.run
			run_second = second.run
			{
				run: |e, a, r| {
					(e1, w1) = run_first(e, a, r)
					(e2, w2) = run_second(e1, a, r)
					(e2, Sig.union(w1, w2))
				},
				progress: combine_updates(first.progress, second.progress),
			}
		}
	}

	## A reaction that discards every result, for sites that only issue commands.
	ignore : {} -> Reaction(ctx, a, result)
	ignore = |_| { run: |e, _, _| (e, Sig.none), progress: NoUpdates }

	## `on_cleanup(name, v, plan)` runs `plan` on `v`, read in the scope's last
	## environment, when the scope this site is mounted in is disposed, and issues
	## the commands in the disposing turn. A plan returns [Command]s: a request that awaits
	## a result would outlive its owner, and the type has none, so the compiler
	## rejects it. Each run is counted by `name`. The site renders nothing and
	## reads nothing while it is live.
	on_cleanup : Str, Signal(ctx, a), (a -> List(Command)) -> Elem(ctx)
	on_cleanup = |name, v, plan| Site(
		Mount(|_env, _args, tx| (cleanup_inst(name, v, plan), Sig.empty, tx)),
		|_| Sig.empty,
	)

	## Keep the native leave warning while this site is mounted and its signal
	## is true. The turn settles all guards once; this site takes no awaited id.
	guard_leave : Signal(ctx, Bool) -> Elem(ctx)
	guard_leave = |value| Site(
		Mount(
			|env, _args, tx| {
				guarded = (value.read)(env)
				next = if (guarded) with_fx(tx, |fx| { ..fx, guard: { ..fx.guard, live: fx.guard.live + 1 } }) else tx
				(guard_inst(value, guarded), eff_mask(value), count_evals(next, 1))
			},
		),
		|_| eff_mask(value),
	)

	## A cleanup site that issues nothing and only counts its runs under `name`.
	cleanup : Str -> Elem(ctx)
	cleanup = |name| Core.on_cleanup(name, Core.const({}), |_| [])

	## `watch(v, plan, react)` issues `plan(v)` when the site mounts and again
	## whenever `v` changes to an unequal value; results go to `react`. Awaited
	## requests belong to the site: when it is disposed, its subscriptions, timers
	## and work are cancelled, and admitted `Http` and `StorageGet` requests are
	## delivered to the nearest surviving ancestor instead. At most 32 requests are
	## in flight by default (see `program_boot`); beyond that a request is answered
	## with `Refused`.
	watch : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	watch = |v, plan, react| effect(v, True, plan, replanned(plan), react, Every)

	## Keep every request, but deliver only the latest issuing step's results.
	## A reparented request must also still match the question in the surviving
	## ancestor. Older results and progress count as delivered without running
	## their readers or reactions. Subscriptions must use watch_latest instead.
	keep_current : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	keep_current = |v, plan, react| effect(v, True, plan, replanned(plan), react, Current)

	## Like `watch`, but issues only when `v` changes after mount, never for its
	## initial value.
	watch_changes : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	watch_changes = |v, plan, react| effect(v, False, plan, replanned(plan), react, Every)

	## `watch_latest(v, plan, react)` issues like `watch`, under one more rule: the site
	## owns only the requests of its current value. Before it issues for a new
	## value it cancels every awaited request it still holds from earlier values
	## (`CANCEL`, counted `cancelled`), whatever its kind, and drops their queued
	## follow-ups and refusals (counted `stale`), so within one lifetime of the
	## site a late answer for an earlier value never reaches `react`. A `plan`
	## that returns `[]` makes a change a pure cancel. Disposal follows
	## `watch`'s rules: a kept request becomes an orphan of the nearest
	## surviving ancestor, whose reaction its answer still runs after a site
	## mounted again in this one's place has issued for a newer value.
	watch_latest : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	watch_latest = |v, plan, react| Site(
		Mount(
			|env, args, tx| {
				a = (v.read)(env)
				cfg = { v, plan: |_, value| hold_asks(value, plan(value)), step: |_, old, value, path| hold_asks(value, replanned(plan)(old, value, path)), react: held_reaction(react), path: args.path, only: Every }
				(t1, owned) = issue_progress(count_evals(tx, 1), args.path, check_site_plan((cfg.plan)(env, a), { site: Latest, path: args.path }), no_waits(), progress_interval(cfg.react))
				(latest_inst(cfg, a, owned), eff_mask(v), acts_on(t1, Sig.mask_or(args.over, eff_mask(v))))
			},
		),
		|_| eff_mask(v),
	)

	## `resource(input, cfg, body)` is an asynchronous `derive`: a layer whose
	## value follows the answers to the requests issued for `input`. At mount the
	## layer starts at `cfg.pending(cfg.init, a)` and `cfg.plan(a)` is issued; when
	## `input` changes to an unequal value the site supersedes its requests as
	## `watch_latest` does, sets the layer to `cfg.pending(s, a)` in the same pass (before
	## anything below reads it) and issues again. Each result for a request the
	## site owns sets the layer to `cfg.resolve(s, a, res)`, where `a` is the value
	## the request was issued for. Readers inside `body` do no work while the
	## layer is equal to its previous value. Disposal follows `watch`'s rules; a
	## reparented answer's write to the retired layer is skipped and counted.
	resource : Signal(ctx, a), { init : s, pending : (s, a -> s), plan : (a -> List(Ask(output, error))), resolve : (s, a, Try(output, error) -> s) }, (Signal(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool, s.is_eq : s, s -> Bool]
	resource = |input, cfg, body| {
		resolve = cfg.resolve
		Core.resource_at(input, { init: cfg.init, pending: cfg.pending, plan: cfg.plan, resolve: |s, a, _at, res| resolve(s, a, res) }, body)
	}

	## `resource` whose `resolve` is also told the position, in the list
	## `plan(a)` returned, of the request a result answers: how a `gather`
	## layer knows which job answered.
	resource_at : Signal(ctx, a), { init : s, pending : (s, a -> s), plan : (a -> List(Ask(output, error))), resolve : (s, a, U64, Try(output, error) -> s) }, (Signal(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool, s.is_eq : s, s -> Bool]
	resource_at = |input, cfg, body| {
		pending = cfg.pending
		resolve = cfg.resolve
		resource_site(
			input,
			{
				init: cfg.init,
				pending: |s, a| compared(s, pending(s, a)),
				plan: cfg.plan,
				resolve: |s, a, at, res| compared(s, resolve(s, a, at, res)),
				update: NoResourceUpdate,
				value: |s| s,
			},
			body,
		)
	}

	## Configuration for a resource whose layer is chosen by the platform and
	## folds non-final service frames. `every_ms` defaults to 100 ms and is
	## clamped to at least 16 ms.
	ResourceUpdates(a, s, output, error) := {
		init : s,
		pending : (s, a -> s),
		plan : (a -> List(Ask(output, error))),
		update : (s, a, Services.Update -> s),
		every_ms : U32 ?? 100,
		resolve : (s, a, Try(output, error) -> s),
	}

	## Configuration for an indexed resource whose layer folds non-final service
	## frames per request position in `plan(a)`. `every_ms` defaults to 100 ms
	## and is clamped to at least 16 ms.
	ResourceAtUpdates(a, s, output, error) := {
		init : s,
		pending : (s, a -> s),
		plan : (a -> List(Ask(output, error))),
		update : (s, a, U64, Services.Update -> s),
		every_ms : U32 ?? 100,
		resolve : (s, a, U64, Try(output, error) -> s),
	}

	## Like `resource`, folding non-final service frames into a platform-chosen
	## layer at the configured sampling interval.
	resource_with_updates : Signal(ctx, a), ResourceUpdates(a, s, output, error), (Signal(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool, s.is_eq : s, s -> Bool]
	resource_with_updates = |input, cfg, body| {
		update = cfg.update
		resolve = cfg.resolve
		Core.resource_at_with_updates(
			input,
			{
				init: cfg.init,
				pending: cfg.pending,
				plan: cfg.plan,
				update: |s, a, _at, frame| update(s, a, frame),
				every_ms: cfg.every_ms,
				resolve: |s, a, _at, res| resolve(s, a, res),
			},
			body,
		)
	}

	## Like `resource_at`, folding non-final service frames per request position
	## in `plan(a)` into a platform-chosen layer.
	resource_at_with_updates : Signal(ctx, a), ResourceAtUpdates(a, s, output, error), (Signal(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool, s.is_eq : s, s -> Bool]
	resource_at_with_updates = |input, cfg, body| {
		fold = cfg.update
		pending = cfg.pending
		resolve = cfg.resolve
		resource_site(
			input,
			{
				init: cfg.init,
				pending: |s, a| compared(s, pending(s, a)),
				plan: cfg.plan,
				resolve: |s, a, at, res| compared(s, resolve(s, a, at, res)),
				update: FoldUpdate({ every_ms: clamp_interval(cfg.every_ms), fold: |s, a, at, frame| compared(s, fold(s, a, at, frame)) }),
				value: |s| s,
			},
			body,
		)
	}

	## What a layer following one answer holds (`Engine.Remote`): whether a
	## request for the current input is in flight, and the latest answer.
	Remote(output, error) := { request : [Idle, Pending], answer : [Unanswered, Answered(output), Failed(error)] }.{

		## Compare the pending state and latest answer structurally, for pruning
		## equal observations of a remote result.
		is_eq : _

		## The latest answer, kept while a newer request is pending, or
		## `NoAnswer` before the first answer and after a failure.
		answered : Remote(output, error) -> Try(output, [NoAnswer])
		answered = |remote| match remote.answer {
			Answered(output) => Ok(output)
			_ => Err(NoAnswer)
		}
	}

	## One job of a gathered question: still working, answered, or failed.
	JobState(output, error) : [Working, Answered(output), Failed(error)]

	## What a layer gathering the answers of several jobs holds: the
	## current question's jobs in input order, and `all`, a [Remote] of the
	## whole list, answered once every job has answered and kept while the
	## next question is pending. `working` counts the jobs that have yet to
	## answer.
	Gathered(output, error) : GatheredOf(JobState(output, error), output, error)

	## What a platform-typed `gather` holds: `jobs` in input order in the
	## platform's chosen per-job state, `all`, a [Remote] of the whole list, and
	## `working`, how many jobs have yet to settle.
	GatheredOf(job, output, error) : { all : Remote(List(output), error), jobs : List(job), working : U64 }

	## Platform-defined per-job folding for `gather_with`.
	GatherWith(input, job, output, error) := {
		pending : (input -> job),
		update : (job, input, Services.Update -> job),
		every_ms : U32 ?? 100,
		resolve : (job, input, Try(output, error) -> job),
		settled : (job -> JobState(output, error)),
	}

	## One request per input, and a layer that gathers the answers
	## (`Engine.gather`). A new list marks every job `Working` and `all`
	## `Pending`, keeping its answer; each result settles the job at its
	## position, and the last one settles `all`. An empty list is answered at
	## once with `[]`. An answer costs its own job, and the last one also the
	## list of outputs.
	gather : (input -> Ask(output, error)), Signal(ctx, List(input)), (Signal(In(ctx, Gathered(output, error)), Gathered(output, error)) -> Elem(In(ctx, Gathered(output, error)))) -> Elem(ctx)
		where [input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	gather = |ask, inputs, body| resource_site(
		inputs,
		{
			init: ungathered({}),
			pending: |gathered, asked| gathering(gathered, asked.map(|_| Working), |job| job),
			plan: |asked| asked.map(ask),
			resolve: |gathered, _, at, res| {
				job = match res {
					Ok(output) => Answered(output)
					Err(error) => Failed(error)
				}
				gathered_answer(gathered, at, gathered_job(gathered, at), job, |job_state| job_state)
			},
			update: NoResourceUpdate,
			value: gathered_value,
		},
		body,
	)

	## Like `gather`, where each job's state is a platform-chosen type that
	## folds non-final service frames per job in input order. While a newer
	## input list has working jobs, `all` retains the previous question's answer.
	gather_with : asker, GatherWith(input, job, output, error), Signal(ctx, List(input)), (Signal(In(ctx, GatheredOf(job, output, error)), GatheredOf(job, output, error)) -> Elem(In(ctx, GatheredOf(job, output, error)))) -> Elem(ctx)
		where [asker.request : asker, input -> Request, asker.result : asker, Result -> Try(output, error), input.is_eq : input, input -> Bool, job.is_eq : job, job -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	gather_with = |asker, cfg, inputs, body| {
		pending_job = cfg.pending
		update_job = cfg.update
		resolve_job = cfg.resolve
		job_state = cfg.settled
		resource_site(
			inputs,
			{
				init: ungathered({}),
				pending: |gathered, asked| gathering(gathered, asked.map(pending_job), job_state),
				plan: |asked| asked.map(|input| Core.ask_of(asker, input)),
				resolve: |gathered, asked, at, res| {
					was = gathered_job(gathered, at)
					gathered_answer(gathered, at, was, resolve_job(was, gathered_input(asked, at), res), job_state)
				},
				update: FoldUpdate({
					every_ms: clamp_interval(cfg.every_ms),
					fold: |gathered, asked, at, frame| {
						was = gathered_job(gathered, at)
						gathered_write(gathered, at, was, update_job(was, gathered_input(asked, at), frame), job_state)
					},
				}),
				value: gathered_value,
			},
			body,
		)
	}

	## `on_post(plan, react)` sends an outbox: at the end of a turn that posted to it,
	## issue `plan(item)` for each post, in order; each result reaches `react` with
	## its item. Nothing is cancelled. When every slot is taken, a request waits for
	## one and is sent in the order of the posts, where other sites are answered
	## `Refused`. A subscription never waits.
	on_post : (item -> List(Ask(output, error))), Reaction(ctx, item, Try(output, error)) -> Sender(ctx, item)
	on_post = |plan, react| sender_of(|_, item| plan(item), react)

	## `on_post` whose plan is given a reading, sampled when a post is sent. The
	## site wakes for the posts alone, and keeps the item and never the reading.
	on_post_by : Signal(ctx, reading), (reading, item -> List(Ask(output, error))), Reaction(ctx, item, Try(output, error)) -> Sender(ctx, item)
	on_post_by = |reading, plan, react| {
		read = reading.read
		sender_of(|env, item| plan(read(env), item), react)
	}

	## The `resource` configuration of a layer that follows the answer to one
	## request for its input, for anything with `request` and `result` (a
	## worker task, a preparation's task, a port call). A new input
	## marks the layer `Pending` and keeps the previous answer; each result
	## settles it as `Answered` or `Failed`. `Worker.resource` and `Port.resource`
	## are this, so the policy has one home.
	follow : asker -> { init : Remote(output, error), pending : (Remote(output, error), input -> Remote(output, error)), plan : (input -> List(Ask(output, error))), resolve : (Remote(output, error), input, Try(output, error) -> Remote(output, error)) }
		where [asker.request : asker, input -> Request, asker.result : asker, Result -> Try(output, error)]
	follow = |asker| {
		init: { request: Idle, answer: Unanswered },
		pending: |remote, _| { ..remote, request: Pending },
		plan: |input| [Core.ask_of(asker, input)],
		resolve: |_, _, res| settled_remote(res),
	}

	## Like `follow`, for an input that is sometimes not a question: `Run(i)`
	## asks about `i`, and `Skip` asks nothing and clears the answer.
	follow_when : asker -> { init : Remote(output, error), pending : (Remote(output, error), [Run(input), Skip] -> Remote(output, error)), plan : ([Run(input), Skip] -> List(Ask(output, error))), resolve : (Remote(output, error), [Run(input), Skip], Try(output, error) -> Remote(output, error)) }
		where [asker.request : asker, input -> Request, asker.result : asker, Result -> Try(output, error)]
	follow_when = |asker| {
		init: { request: Idle, answer: Unanswered },
		pending: |remote, want| match want {
			Run(_) => { ..remote, request: Pending }
			Skip => { request: Idle, answer: Unanswered }
		},
		plan: |want| match want {
			Run(input) => [Core.ask_of(asker, input)]
			Skip => []
		},
		resolve: |_, _, res| settled_remote(res),
	}

	## Platform-chosen layer transitions for `follow_with` and `follow_when_with`.
	FollowWith(input, layer, output, error) := {
		init : layer,
		pending : (layer, input -> layer),
		update : (layer, input, Services.Update -> layer),
		every_ms : U32 ?? 100,
		resolve : (layer, input, Try(output, error) -> layer),
	}

	## Like `follow`, with a platform-chosen layer type that folds non-final
	## service frames into the layer.
	follow_with : asker, FollowWith(input, layer, output, error) -> ResourceUpdates(input, layer, output, error)
		where [asker.request : asker, input -> Request, asker.result : asker, Result -> Try(output, error)]
	follow_with = |asker, cfg| {
		init: cfg.init,
		pending: cfg.pending,
		plan: |input| [Core.ask_of(asker, input)],
		update: cfg.update,
		every_ms: cfg.every_ms,
		resolve: cfg.resolve,
	}

	## Like `follow_when`, with a platform-chosen layer type that folds non-final
	## service frames when `Run(input)` is in flight.
	follow_when_with : asker, FollowWith([Run(input), Skip], layer, output, error) -> ResourceUpdates([Run(input), Skip], layer, output, error)
		where [asker.request : asker, input -> Request, asker.result : asker, Result -> Try(output, error)]
	follow_when_with = |asker, cfg| {
		init: cfg.init,
		pending: cfg.pending,
		plan: |want| match want {
			Run(input) => [Core.ask_of(asker, input)]
			Skip => []
		},
		update: cfg.update,
		every_ms: cfg.every_ms,
		resolve: cfg.resolve,
	}

	## For test platforms and harnesses: the instance's effect counters (issued,
	## delivered, stale, refused, cancelled, reparented, skipped, waited, dropped) and the
	## numbers of requests in flight and of those that wait.
	fx_stats : App(st) -> { issued : U64, delivered : U64, stale : U64, refused : U64, cancelled : U64, live : U64, reparented : U64, skipped : U64, waited : U64, dropped : U64, waiting : U64 }
	fx_stats = |App.(AppBody.({ tx, .. }))| {
		{ counts, live, waits, .. } = tx.fx.life
		{ issued: counts.issued, delivered: counts.delivered, stale: counts.stale, refused: counts.refused, cancelled: counts.cancelled, live: live.len(), reparented: counts.reparented, skipped: counts.skipped, waited: counts.waited, dropped: counts.dropped, waiting: waits.entries.len() }
	}

	## For test platforms and harnesses: the ids of the requests in flight, in issue order.
	fx_live : App(st) -> List(U64)
	fx_live = |App.(AppBody.({ tx, .. }))| FxCore.live_ids(tx.fx.life)

	## The measured mount element, retained separately from platform bytes.
	## Namespace enum aliases retain framing here but resolve by URI identity.
	MountRoot : { namespace : Web.Namespace, prefix : Web.Prefix, local : Str }

	## Empty driver boot uses an ordinary HTML div, as native and browser specs
	## do unless they explicitly choose another actual mount element.
	default_mount_root : MountRoot
	default_mount_root = { namespace: Html, prefix: Unprefixed, local: "div" }

	## Extract the two engine-owned sections from the bounded, ordered mount
	## framing. Other sections reach the platform in their original encoding.
	## An empty boot is the driver defaults, with no implicit platform facts.
	read_boot_raw : List(U8) -> Try({ adapter : List(U8), root : MountRoot, startup : StartupBoot }, Str)
	read_boot_raw = |bytes| {
		if bytes.is_empty() {
			return Ok({ adapter: [], root: Core.default_mount_root, startup: Legacy })
		}
		var $at = 0.U64
		var $before_root = 0.U64
		var $after_startup = 0.U64
		var $previous = 0.U8
		var $root = Core.default_mount_root
		var $startup = Legacy
		while $at < bytes.len() {
			tag = bytes.get($at) ? |_| "contract: missing boot section tag"
			context = match tag {
				13 => "contract: boot section 13 (mount-root)"
				14 => "contract: boot section 14 (startup)"
				_ => "contract: boot section ${tag.to_str()}"
			}
			if $at != 0 and tag <= $previous {
				return Err("${context} repeated or out of order")
			}
			length = (boot_u32(bytes, $at + 1) ? |reason| "${context} ${reason}").to_u64()
			start = $at + 5
			if length > bytes.len() - start {
				return Err("${context} truncated body")
			}
			end = start + length
			if tag == 13 {
				if length > 65_536 {
					return Err("${context} exceeds 65536 bytes")
				}
				$root = read_mount_root(bytes.sublist({ start, len: length })) ? |reason| "${context} ${reason}"
				$before_root = $at
			} else if tag == 14 {
				if $previous != 13 {
					return Err("contract: boot section 13 (mount-root) is missing")
				}
				$startup = read_startup_boot(bytes.sublist({ start, len: length })) ? |reason| "${context} ${reason}"
				$after_startup = end
			}
			$previous = tag
			$at = end
		}
		if $after_startup == 0 {
			return Err("contract: boot section 14 (startup) is missing")
		}
		prefix = bytes.take_first($before_root)
		adapter = if ($after_startup == bytes.len()) prefix else prefix.concat(bytes.drop_first($after_startup))
		Ok({ adapter, root: $root, startup: $startup })
	}

	## Private startup framing is separate from platform bytes. A concrete
	## entry is mandatory when binding; fresh entry selection may use pathname.
	StartupBoot : [Legacy, Fixed({ mode : U8, entry : U32 }), FreshPath(Str)]

	## Internal program metadata used by declarations and the build catalogue.
	StartupProfile : [Legacy, Deterministic({ paths : List(Str), fallback : [None, Some(U32)], root : MountRoot })]

	## Encode engine mount data between the sections owned by the adapter.
	## Harnesses pass prefix/suffix separately to retain ascending section order.
	write_mount_raw : List(U8), MountRoot, StartupBoot -> List(U8)
	write_mount_raw = |prefix, mount_root, startup_boot| {
		root_body = put_expanded_name([], mount_root.namespace, mount_root.prefix, mount_root.local)
		if root_body.len() > 65_536 {
			crash "contract: boot section 13 (mount-root) exceeds 65536 bytes"
		}
		startup_body = match startup_boot {
			Legacy => [0]
			Fixed({ mode, entry }) => put_u32([1, mode], entry)
			FreshPath(pathname) => put_str(put_u32([1, 0], 0xffffffff), pathname)
		}
		put_section(put_section(prefix, 13, root_body), 14, startup_body)
	}

	## A value that never changes. It reads no layer, so it never triggers a refresh.
	const : a -> Signal(ctx, a)
	const = |value| { mask: Sig.empty, read: |_| value, sel: NoSel }

	## `element(tag, attrs, children)`: an HTML element. `Html` offers typed
	## helpers for common elements and controls.
	element : Str, List(Attr(ctx)), List(Elem(ctx)) -> Elem(ctx)
	element = |tag, attrs, kids| Core.element_named(Web.Tag.from_str(tag) ?? crash "internal: invalid element name", attrs, kids)

	## Keep checked construction facts whole until the enclosing context resolves
	## raw namespace inheritance. Only Engine calls this name-preserving boundary.
	element_named : Web.Tag, List(Attr(ctx)), List(Elem(ctx)) -> Elem(ctx)
	element_named = |tag, attrs, kids| Element(
		{ name: tag, container: Children },
		held_attributes(attrs),
		kids,
	)

	## Html supplies an ordinary attribute as a signal carrier because Engine's
	## Signal wrapper is opaque. Its name is discarded here, never emitted or
	## interpreted at the host boundary. Only this constructor creates row 8,
	## always with no engine children; no public property exposes it.
	unsafe_html : Web.Tag, List(Attr(ctx)), Attr(ctx) -> Elem(ctx)
	unsafe_html = |tag, attrs, contents| Core.element_named(
		tag,
		attrs.append(
			match contents {
				Static(_, html) => Property(8, html)
				Dyn(_, value) => PropertyV(
					8,
					Box.box(
						Box.unbox(value).map(
							|presence| match one_value(presence) {
								Present(html) => html
								Absent => crash "internal: Html.unsafe_html requires present content"
							},
						),
					),
				)
				_ => crash "internal: Html.unsafe_html content carrier"
			},
		),
		[],
	)

	## The checked helper's extras must not replace its destination. Attribute
	## names are known at construction even when their values are signals.
	checked_link : Str, Web.Link, List(Attr(ctx)) -> Elem(ctx)
	checked_link = |label, destination, attrs| {
		if attrs.any(sets_destination) {
			crash "contract: Html.link destination cannot be overridden by an extra href attribute (Html.link ${Str.inspect(label)})"
		}
		Core.element("a", [Core.attr("href", destination.text())].concat(attrs), [Core.text(label)])
	}

	## Internal vocabulary construction keeps its private shown row paired with its handler.
	controlled_dialog : { label : Str, open : Signal(ctx, Bool), on_close : HandlerOf(ctx, Bool), modal : [Modal, NonModal], attrs : List(Attr(ctx)), children : List(Elem(ctx)) } -> Elem(ctx)
	controlled_dialog = |props| Core.element(
		"dialog",
		[ShownOn(Box.box({ property: 6, value: props.open.map(|open| if (!open) "hidden" else if (props.modal == Modal) "modal" else "open"), handler: props.on_close, showing: if (props.modal == Modal) "modal" else "open" })), Core.attr("aria-label", props.label)].concat(props.attrs),
		[Core.when(props.open, || Fragment(props.children), || Fragment([]))],
	)

	## A controlled popover owns one static dismissal mode and its toggle echo.
	controlled_popover : { label : Str, open : Signal(ctx, Bool), on_toggle : HandlerOf(ctx, Bool), dismiss : [Auto, Manual], attrs : List(Attr(ctx)), children : List(Elem(ctx)) } -> Elem(ctx)
	controlled_popover = |props| Core.element(
		"div",
		[Core.attr("popover", if (props.dismiss == Auto) "auto" else "manual"), ShownOn(Box.box({ property: 7, value: props.open.map(|open| if (open) "true" else "false"), handler: props.on_toggle, showing: "true" })), Core.attr("aria-label", props.label)].concat(props.attrs),
		props.children,
	)

	## Preserve an authored literal comment as data. It occupies a child position
	## but never contributes to text content, diagnostics or routing.
	comment : Str -> Elem(ctx)
	comment = |value| Comment(value)

	## An attribute that is what a control shows and the user edits, with the
	## event that reports an edit. See [Engine.attr_edited].
	attr_edited : { name : Web.AttrName, value : Signal(ctx, Str), event : Str, shown : (Str -> Str), on_edit : HandlerOf(ctx, Str) } -> Attr(ctx)
	attr_edited = |{ name, value, event: reported, shown, on_edit }| EditedOn(Box.box({ name, value, event: reported, shown, handler: on_edit }))

	## Select an HTML template's inert content fragment for its authored children.
	## The choice belongs to the description; ordinary element construction keeps
	## ordinary children, even on a template. Name validation waits for resolution.
	template_content : Elem(ctx) -> Elem(ctx)
	template_content = |elem| match elem {
		Element(description, attrs, kids) => Element({ ..description, container: TemplateContent }, attrs, kids)
		_ => crash "contract: template_content requires one element description"
	}

	## A literal fragment's finite placement requirement, checked at construction.
	## This wraps a description without allocating another reactive site.
	require_parent : Elem(ctx), List([Svg]) -> Elem(ctx)
	require_parent = |elem, allowed| Placed(allowed, elem)

	## A static text node.
	text : Str -> Elem(ctx)
	text = |s| Text(s)

	## A text node whose content follows a value; the DOM is written only when
	## the text changes.
	text_s : Signal(ctx, Str) -> Elem(ctx)
	text_s = |v| TextV(v)

	## Set literal attribute text, including empty and "false" text as present.
	## Typed Html helpers decide absence upstream. Use a property builder for
	## names a control claims.
	attr : Str, Str -> Attr(ctx)
	attr = |name, value| Core.attr_named(Web.AttrName.from_str(name) ?? crash "internal: invalid attribute name", value)

	## Preserve a checked attribute's expanded identity and exact-case intent.
	attr_named : Web.AttrName, Str -> Attr(ctx)
	attr_named = |name, value| {
		if Core.attribute_reserved(name) {
			crash "contract: attribute ${Str.inspect(name.text())} is reserved for startup transport"
		}
		Static(name, value)
	}

	## Follow a signal with an attribute, writing only when it changes. An
	## empty string or "false" keeps any attribute present. Names claimed by
	## an element property are rejected on that property's elements; use
	## `prop_s` for live control state.
	attr_s : Str, Signal(ctx, Str) -> Attr(ctx)
	attr_s = |name, v| Core.attr_named_s(Web.AttrName.from_str(name) ?? crash "internal: invalid attribute name", v)

	## Reserved no-namespace transport names never become authored attributes.
	## Names in another namespace retain their ordinary expanded identity.
	attribute_reserved : Web.AttrName -> Bool
	attribute_reserved = |name| name.namespace() == None and name.prefix() == Unprefixed and ["data-roc-frame", "data-roc-node", "data-roc-children"].contains(name.local())

	## Classify an already-resolved attribute against the element's live property
	## claims. Literal lowering uses the same policy before emission, with its own
	## source position; the oracle implements its checks independently. This
	## internal query never folds exact names or infers an attribute namespace.
	attribute_claim : Web.Tag, Web.AttrName -> [Unclaimed, Claimed(Str)]
	attribute_claim = |resolved, attribute| {
		if resolved.namespace() != Explicit(Html) {
			return Unclaimed
		}
		if property_claims(1, resolved, attribute) {
			Claimed(property_row(1).name)
		} else if property_claims(2, resolved, attribute) {
			Claimed(property_row(2).name)
		} else {
			Unclaimed
		}
	}

	## One ordinary attribute reader with an explicitly checked name.
	attr_named_s : Web.AttrName, Signal(ctx, Str) -> Attr(ctx)
	attr_named_s = |name, value| dynamic_attribute(name, value.map(|encoded| Present(encoded)))

	## Follow explicit attribute presence. `Present("")` keeps an empty
	## attribute; `Absent` alone removes it. Names claimed by control properties
	## require their property builder. The same hole and equality
	## cutoff serve both this builder and `attr_s`.
	attr_presence : Str, Signal(ctx, [Absent, Present(Str)]) -> Attr(ctx)
	attr_presence = |name, value| Core.attr_named_presence(Web.AttrName.from_str(name) ?? crash "internal: invalid attribute name", value)

	## Explicit presence shares the ordinary reader and equality cutoff while
	## retaining the complete name through static and template construction.
	attr_named_presence : Web.AttrName, Signal(ctx, [Absent, Present(Str)]) -> Attr(ctx)
	attr_named_presence = |name, value| dynamic_attribute(
		name,
		value.map(
			|presence| match presence {
				Absent => Absent
				Present(encoded) => Present(encoded)
			},
		),
	)

	## Several attributes of one element that follow one reading, which gives a
	## value for each name, in their order. A write that the reading reads
	## works it out once for all of them, and sends those that changed.
	attrs_named_s : List(Web.AttrName), Signal(ctx, List([Absent, Present(Str)])) -> Attr(ctx)
	attrs_named_s = |names, reading| {
		count = names.len()
		all = Box.box(
			reading.map(
				|values| match one_for_each(values, count) {
					Ok(even) => Each(even)
					Err(Uneven(why)) => crash why
				},
			),
		)
		var $parts = List.with_capacity(names.len())
		while $parts.len() < names.len() {
			nth = $parts.len()
			$parts = $parts.append(Part(names.get(nth) ?? crash "internal: Core.attrs_named_s: name", { nth, all }))
		}
		Several($parts)
	}

	## The same attributes with values that never change, as fixed ones and
	## without those that are absent.
	attrs_named : List(Web.AttrName), List([Absent, Present(Str)]) -> Attr(ctx)
	attrs_named = |names, given| {
		values = match one_for_each(given, names.len()) {
			Ok(even) => even
			Err(Uneven(why)) => crash why
		}
		var $fixed = List.with_capacity(names.len())
		var $nth = 0.U64
		while $nth < names.len() {
			$fixed = match part_value(values, $nth) {
				Absent => $fixed
				Present(value) => $fixed.append(Static(names.get($nth) ?? crash "internal: Core.attrs_named: name", value))
			}
			$nth = $nth + 1
		}
		Several($fixed)
	}

	## A static `class` attribute.
	class : Str -> Attr(ctx)
	class = |c| Core.attr("class", c)

	## A `class` attribute that follows a value.
	class_s : Signal(ctx, Str) -> Attr(ctx)
	class_s = |v| Core.attr_s("class", v)

	## A static `data-testid` attribute, for spec locators.
	test_id : Str -> Attr(ctx)
	test_id = |v| Core.attr("data-testid", v)

	## A `data-testid` attribute that follows a value.
	test_id_s : Signal(ctx, Str) -> Attr(ctx)
	test_id_s = |v| Core.attr_s("data-testid", v)

	## Static dispatch policies, checked by the compiler. Prevention and
	## propagation must be decided before an event's synchronous window closes.
	Policy := { prevent : Bool ?? False, stop : Bool ?? False }

	## Browser facts captured for one click. A link's href and target are authored
	## attribute text, never an absolute URL; download records attribute presence.
	Click : { ctrl : Bool, alt : Bool, shift : Bool, meta : Bool, link : [NoLink, Link({ href : Str, target : Str, download : Bool })] }

	## A pointer's state at dispatch. Its nearest zone is application text;
	## coordinates are shares of that zone's box, from 0 to 10000 inclusive.
	## Capture affects routing, while the hit-tested zone stays under the pointer.
	Pointer : {
		id : U32,
		kind : [Mouse, Pen, Touch, Other],
		button : [None, Main, Middle, Secondary, Back, Forward, Other(U8)],
		buttons : U16,
		modifiers : { shift : Bool, ctrl : Bool, alt : Bool, meta : Bool },
		primary : Bool,
		at : [Outside, In({ zone : Str, x : U16, y : U16 })],
	}

	## Type evidence for an attachment whose lifetime cannot be owned by a row.
	OutsideRows(ctx) :: { proof : (ctx -> ctx) }

	## A browser key and the declared chord that caused its handler to hear it.
	Key : { key : Str, code : Str, ctrl : Bool, alt : Bool, shift : Bool, meta : Bool, repeat : Bool, composing : Bool, heard : Chord }

	## A key with exact modifiers. Compare a payload's heard chord with the
	## declared chord rather than repeating the browser's matching rules.
	## `primary` stands for the system's shortcut modifier, which the instance
	## learns once at mount: Meta (Command) on macOS and iOS, Control elsewhere.
	Chord :: { key : Str, ctrl : Bool, alt : Bool, shift : Bool, meta : Bool, primary : Bool }.{

		## A key without held modifiers.
		plain : Str -> Chord
		plain = |key| { key, ctrl: False, alt: False, shift: False, meta: False, primary: False }

		## Require Shift with this chord.
		with_shift : Chord -> Chord
		with_shift = |chord| { ..chord, shift: True }

		## Require Control with this chord.
		with_ctrl : Chord -> Chord
		with_ctrl = |chord| { ..chord, ctrl: True }

		## Require Alt with this chord.
		with_alt : Chord -> Chord
		with_alt = |chord| { ..chord, alt: True }

		## Require Meta (Command on macOS) with this chord.
		with_meta : Chord -> Chord
		with_meta = |chord| { ..chord, meta: True }

		## Require the system's shortcut modifier with this chord: Meta
		## (Command) where the instance runs on macOS or iOS, Control
		## elsewhere, and never the other one, so Cmd+B on a Mac leaves the
		## text field's Ctrl+B to the user. The system is fixed for the
		## instance, so a keymap of primary chords never changes after mount;
		## `Boot.primary_modifier` names it for shortcut hints.
		primary : Chord -> Chord
		primary = |chord| { ..chord, primary: True }

		## Compare the logical or physical key and every modifier exactly. A
		## primary chord is its own chord: it is not equal to the Control or
		## Meta chord it is heard as, so compare a heard chord with the chord
		## the keymap declared.
		is_eq : _
	}

	## An ordered rendered filter. Explicit entries are tried before every;
	## each matching entry states whether its browser default is prevented.
	Keymap :: { entries : List({ chord : Chord, prevent : Bool, outside : Bool }), every : [NoEvery, Every(Bool)] }.{

		## Hear these chords and prevent their browser defaults.
		prevent : List(Chord) -> Keymap
		prevent = |chords| { entries: chords.map(|chord| { chord, prevent: True, outside: False }), every: NoEvery }

		## Hear these chords while preserving their browser defaults.
		keep : List(Chord) -> Keymap
		keep = |chords| { entries: chords.map(|chord| { chord, prevent: False, outside: False }), every: NoEvery }

		## Hear any remaining key, including composition, without prevention.
		every : Keymap
		every = { entries: [], every: Every(False) }

		## Preserve listed order; an anywhere every wins over an outside-text every.
		concat : Keymap, Keymap -> Keymap
		concat = |first, second| {
			entries: first.entries.concat(second.entries),
			every: match (first.every, second.every) {
				(NoEvery, other) => other
				(other, NoEvery) => other
				(Every(a), Every(b)) => Every(a and b)
			},
		}

		## Ignore this map's entries in inputs, textareas, selects and editable text.
		outside_text : Keymap -> Keymap
		outside_text = |map| {
			entries: map.entries.map(|entry| { ..entry, outside: True }),
			every: match map.every {
				NoEvery => NoEvery
				Every(_) => Every(True)
			},
		}

		## Compare the ordered entries and their prevention rules. Entry order
		## is significant when several entries match the same keyboard event.
		is_eq : _
	}

	## A keymap paired with one key event handler; prevention belongs to the map.
	KeyProps(ctx) := { keymap : Signal(ctx, Keymap), on : [Down, Up] ?? Down, stop : Bool ?? False }

	## Document shortcuts have the same declared keymap and propagation policy.
	DocumentKeyProps(ctx) := { keymap : Signal(ctx, Keymap), on : [Down, Up] ?? Down, stop : Bool ?? False }

	## Receive keys heard by the rendered map, passing other keys to ancestors.
	on_key : KeyProps(ctx), HandlerOf(ctx, Key) -> Attr(ctx)
	on_key = |props, handler| attach_key(props.keymap, props.on, props.stop, False, handler)

	## Receive document keys after this mount's element handlers. The most
	## recently mounted matching declaration wins and disposal releases it.
	on_document_key : DocumentKeyProps(ctx), HandlerOf(ctx, Key) -> Attr(ctx)
		where [ctx.outside_rows : () -> OutsideRows(ctx)]
	on_document_key = |props, handler| {
		Context : ctx
		_ = Context.outside_rows()
		attach_key(props.keymap, props.on, props.stop, True, handler)
	}

	## One typed row of the platform's payload vocabulary. Only an attach
	## function chooses a kind; applications cannot construct a decoder.
	Kind(p) :: { code : U8, decode : (Payload, List(U32) -> p) }

	## A property row fixes both the value type and its wire encoding.
	Prop(a) :: { index : U8, encode : (a -> Str) }.{

		## A control's live text, under the controlled-input rule.
		value : Prop(Str)
		value = { index: 1, encode: |content| content }

		## An input's checked state, encoded as a canonical boolean.
		checked : Prop(Bool)
		checked = { index: 2, encode: |is_checked| if (is_checked) "true" else "false" }

		## The key the pointer hit test reports for this element. Empty text
		## disables the zone; the key is never interpreted or used as identity.
		pointer_zone : Prop(Str)
		pointer_zone = { index: 3, encode: |zone| zone }
	}

	## Set a property from its typed row; ordinary attributes remain attributes.
	prop : Prop(a), a -> Attr(ctx)
	prop = |{ index, encode }, value| Property(index, encode(value))

	## Follow a signal with a property, pruning equal encoded values at its hole.
	prop_s : Prop(a), Signal(ctx, a) -> Attr(ctx)
	prop_s = |{ index, encode }, value| PropertyV(index, Box.box(value.map(encode)))

	## Listen for a text event with no synchronous browser policy.
	on : Str, Handler(ctx) -> Attr(ctx)
	on = |event_type, handler| Core.on_with(event_type, {}, handler)

	## Listen for text with static prevention and propagation policies.
	on_with : Str, Policy, Handler(ctx) -> Attr(ctx)
	on_with = |event_type, policy, handler| attach_kind(event_type, text_kind, policy_bits(policy), handler)

	## Read a checkbox's or radio's checked state as a Boolean on change.
	on_checked : HandlerOf(ctx, Bool) -> Attr(ctx)
	on_checked = |handler| attach_kind("change", open_kind, 0, handler)

	## Receive a pointer record from one of the four pointer event types.
	## Every move is an occurrence unless `on_pointer_paced` declares otherwise.
	on_pointer : [Down, Move, Up, Cancel], HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer = |pointer_type, handler| attach_kind(pointer_event(pointer_type), pointer_kind(pointer_type), 0, handler)

	## Capture the pointer on this handler's element during pointerdown,
	## before its turn can wait. A refused browser capture still dispatches.
	on_pointer_capture : HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer_capture = |handler| attach_kind("pointerdown", pointer_kind(Down), 4, handler)

	## Receive the newest waiting move per pointer at the next frame. An up
	## or another occurrence first delivers moves queued ahead of it.
	on_pointer_paced : HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer_paced = |handler| attach_kind("pointermove", pointer_kind(Move), 8, handler)

	## Text captured during a paste, or a refusal before it enters Wasm.
	Paste : [Text(Str), TooLarge]

	## Attach the bounded text-paste codec; its element prevents the native paste.
	on_paste_text : HandlerOf(ctx, Paste) -> Attr(ctx)
	on_paste_text = |handler| attach_kind("paste", paste_kind, 1, handler)

	## Follow this element's scroll offsets as a report at the next frame.
	on_scroll : HandlerOf(ctx, Layout.Scroll) -> Attr(ctx)
	on_scroll = |handler| attach_kind("scroll", scroll_kind, 8, handler)

	## Observe the element's content box until its owning scope is disposed.
	on_size : HandlerOf(ctx, Layout.Size) -> Attr(ctx)
	on_size = |handler| attach_kind("size", size_kind, 8, handler)

	## Whether visibility should also report one screen ahead of the element.
	SeenProps := { ahead : Bool ?? False }

	## Observe intersection changes, optionally before the element is on screen.
	on_seen : SeenProps, HandlerOf(ctx, Layout.Seen) -> Attr(ctx)
	on_seen = |props, handler| attach_kind("seen", seen_kind, if (props.ahead) 40 else 8, handler)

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
	ref = |name| Ref(Box.box(Core.const(name)))

	## Name this element from a signal, including a row key. An empty name
	## registers nothing; two live elements with one name are a contract error
	## checked at the end of the turn. Changing a name emits no DOM command.
	ref_s : Signal(ctx, Str) -> Attr(ctx)
	ref_s = |value| Ref(Box.box(value))

	## Receive the click's modifiers and nearest link facts captured at dispatch.
	on_click : HandlerOf(ctx, Click) -> Attr(ctx)
	on_click = |handler| Core.on_click_with({}, handler)

	## Attach a typed click with synchronous, declaration-driven prevention.
	on_click_with : Policy, HandlerOf(ctx, Click) -> Attr(ctx)
	on_click_with = |policy, handler| attach_kind("click", click_kind, policy_bits(policy), handler)

	## A platform-owned DOM event decodes only after the route finds its live
	## handler. Construction sites appear on diagnostics, as for core kinds.
	on_handles : { event : Str, kind : U8, policy : Policy, decode : (List(U8), List(Services.HostHandle) -> Try(p, Str)) }, HandlerOf(ctx, p) -> Attr(ctx)
	on_handles = |{ event: event_name, kind, policy, decode }, handler| attach_kind(
		event_name,
		{
			code: kind,
			decode: |payload, site| match payload {
				HandleEvent(record, handles) => match decode(record, handles) {
					Ok(value) => value
					Err(reason) => crash "contract: malformed platform event at site ${show_path(site)}: ${reason}"
				}
				_ => crash "contract: event payload does not match the platform event kind at site ${show_path(site)}"
			},
		},
		policy_bits(policy),
		holding(handler),
	)

	## A mounted engine instance owns its store as plain data beside its site
	## tree and turn state. No site captures the store. The host
	## holds it between calls through [Program]; test platforms and harnesses drive
	## it directly with `mount`, `event`, `result` and `take_cmds`. `programs`
	## is the program's immutable declaration catalogue.
	##
	## It is opaque, so an application cannot build or open it, and it wraps a
	## transparent body that only this module names ([AppBody]) rather than
	## being the record itself. An opaque record with a function anywhere in
	## its fields (here the root site) loses its unique hold on the store beside
	## it under `--opt=speed` and `--opt=size`, so a write of a store cell's
	## list copied the whole list through the host's box. The same instance
	## behind a transparent body is written in place. This is a compiler
	## defect, https://github.com/roc-lang/roc/issues/13081, listed in
	## design.md's compiler limitations; the body goes back into this type
	## once the compiler is fixed.
	App(st) :: AppBody(st)

	## The site tree and engine bookkeeping, separated from the store only while
	## the platform moves both parts through its single opaque host handle.
	## Opaque over a transparent body ([SitesBody]) for the reason [App] gives.
	Sites(st) :: SitesBody(st)

	## Move the store out as plain data; no site captures it.
	split : App(st) -> (st, Sites(st))
	split = |App.(AppBody.({ store, root, tx, programs }))| (unbox_root(store), Sites.(SitesBody.{ root, tx, programs }))

	## Reunite the uniquely owned store with its site tree after host transfer.
	join : st, Sites(st) -> App(st)
	join = |store, Sites.(SitesBody.({ root, tx, programs }))| App.(AppBody.{ store: Root.{ store: Box.box(store) }, root, tx, programs })

	## What a program declares beside its view, kept beside the engine root
	## (never in the turn, whose every field costs code at each site
	## that rebuilds it).
	Catalogue : { check_service : (U16, List(U8) -> Try({}, Str)) }

	## For test platforms and harnesses: mount an app under host node 0 with the
	## default in-flight bound of 32. The mount's commands wait in the instance
	## until `take_cmds`.
	mount : Elem(Root({})) -> App({})
	mount = |elem| Core.mount_with(32, elem)

	## For test platforms and harnesses: mount with an explicit in-flight effect
	## bound, running any follow-up turns the mount queued.
	mount_with : U64, Elem(Root({})) -> App({})
	mount_with = |max, elem| mount_in(max, { check_service: |_, _| Ok({}) }, {}, elem)

	## For test platforms and harnesses: mount an app whose instance holds
	## the store that starts as `start` (`Store.initial`), with an explicit
	## in-flight bound.
	mount_store : U64, Start(st), Elem(Root(st)) -> App(st)
	mount_store = |max, start, elem| mount_start(max, { check_service: |_, _| Ok({}) }, start, elem)

	## For test platforms and harnesses: deliver a DOM event to `node` and its
	## handler number with the event's payload, as one turn (plus any
	## follow-up turns). An event on a node that has since been removed is ignored.
	event : App(st), U32, U32, Str -> App(st)
	event = |inst, node, handler, payload| deliver(inst, node, handler, Ev(payload.to_utf8()))

	## Route an event's payload to its node's handler.
	deliver : App(st), U32, U32, Payload -> App(st)
	deliver = |App.(AppBody.({ store, root, tx, programs })), node, handler, payload| {
		# O(1): the route gives a static node's block path or a row's site and
		# slot (the site's path + slot). The handler number comes from the host
		# (LISTEN or the template carried it per event name), so an element
		# with several handlers reaches each one, and one a view site hears
		# for its parent names that site. A freed node id has NoRoute.
		target = match tx.routes.get(node.to_u64()) ?? NoRoute {
			NoRoute => Err(Stale)
			Route(path, _) => Ok(handler_route(path, handler))
			RowOf(site, slot) => {
				match tx.paths.get(site.to_u64()) {
					Ok(path) => if (path.is_empty()) Err(Stale) else Ok((path.append(slot), handler))
					Err(_) => Err(Stale)
				}
			}
		}
		match target {
			Err(Stale) => App.(AppBody.{ store, root, tx, programs })
			Ok((path, h)) => drain(turn(App.(AppBody.{ store, root, tx: start_batch(tx), programs }), path, h, payload))
		}
	}

	## Harness observation of the one adapter registration; no app payload.
	startup_opportunity : App(st) -> [None, Some(U64)]
	startup_opportunity = |App.(AppBody.({ tx, .. }))| tx.fx.startup.armed

	## A supplied browser-task occurrence takes the ordinary path/Fire/settle
	## turn. Generations from cancelled registrations cannot reach new owners.
	opportunity : App(st), U64 -> App(st)
	opportunity = |App.(AppBody.({ store, root, tx, programs })), generation| {
		if Core.bootstrap_gate({ pending: tx.fx.startup.pending, acknowledgement: False }) == NeedAcknowledgement {
			crash "contract: placeholder opportunity before bootstrap acknowledgement"
		}
		if tx.fx.startup.armed != Some(generation) {
			return App.(AppBody.{ store, root, tx: bump(tx, 56, 1), programs })
		}
		id = tx.fx.startup.head
		entry = tx.fx.startup.ready.get(id) ?? crash "internal: armed placeholder task without a ready owner"
		tx1 = with_fx(bump(start_batch(tx), 55, 1), |effects| { ..effects, startup: { ..effects.startup, armed: None } })
		drain(turn(App.(AppBody.{ store, root, tx: tx1, programs }), entry.path, 0, Activate(id)))
	}

	## For test platforms and harnesses: deliver an effect result for request `id`,
	## as one turn exactly like an event. An id that is not in flight is
	## dropped and counted `stale`.
	result : App(st), U64, Result -> App(st)
	result = |App.(AppBody.({ store, root, tx, programs })), id, res| {
		final_result(App.(AppBody.{ store, root, tx, programs }), Alone, { id, res, ended: False })
	}

	## Deliver platform bytes with no attachments to a mounted fixture.
	receive_service : App(st), U64, List(U8) -> App(st)
	receive_service = |instance, id, record| deliver_service(instance, Alone, { id, record, handles: [] })

	## Deliver a sampled transfer through its live request’s owning path without
	## retiring the request. An unsolicited report is a contract error.
	progress : App(st), U64, Transfer -> App(st)
	progress = |instance, id, transfer| deliver_update(instance, Alone, id, { tag: 26, payload: encode_transfer_payload(transfer), handles: [] })

	## Deliver a non-final service frame through its live request's owning path
	## without retiring the request. An unsolicited frame is a contract error.
	service_update : App(st), U64, Services.Frame -> App(st)
	service_update = |instance, id, frame| deliver_update(instance, Alone, id, frame)

	## Deliver one of several answers that arrived together. Its handler runs
	## now, and what it wrote is refreshed by the next `settle_collected`, which every
	## call of `collect` needs before any other input. Where an app could tell,
	## the answers before it are refreshed first: when they wrote something
	## that an effect site acts on, or that decides whether a site with state
	## or effects is there (design.md, "Answers that share a turn").
	collect : App(st), U64, List(U8), List(Box(U64)) -> App(st)
	collect = |instance, id, record, boxes| {
		App.(AppBody.({ store, root, tx, programs })) = instance
		if Core.bootstrap_gate({ pending: tx.fx.startup.pending, acknowledgement: False }) == NeedAcknowledgement {
			crash "contract: bootstrap acknowledgement required before platform event ingress"
		}
		waiting = noticed(App.(AppBody.{ store, root, tx, programs }))
		deliver_service(waiting, Shared, { id, record, handles: boxes.map(Services.from_box) })
	}

	## Refresh what the collected answers wrote, and hand over every command
	## since the last batch as one.
	settle_collected : App(st), List(U8), List(U8) -> (App(st), List(U8), List(U8))
	settle_collected = |instance, buf, wbuf| {
		App.(AppBody.({ store, root, tx, programs })) = settle_answers(instance)
		# A no-op collected batch starts with the single header byte `[0]`
		# (`start_batch`); keeping `tx.cmds` out of the host return avoids
		# sidelining a larger recycled `buf` across later turns.
		if tx.cmds.len() <= 1 and !tx.fx.batch.asked {
			cleared = tx.cmds.clear()
			finish(App.(AppBody.{ store, root, tx: { ..tx, cmds: emptied(tx.fx.batch.buffer, buf) }, programs }), cleared, wbuf)
		} else {
			finish(App.(AppBody.{ store, root, tx, programs }), buf, wbuf)
		}
	}

	## For test platforms and harnesses: take the commands accumulated since the
	## last call, reusing `buf` (cleared) for the next batch.
	## Finalization merges transition types into one terminal command.
	take_cmds : App(st), List(U8) -> (App(st), List(U8))
	take_cmds = |App.(AppBody.({ store, root, tx, programs })), buf| {
		{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe } = tx
		{ life, budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch, answers } = fx
		{ mounting, buffer, asked, types, seen: _ } = batch
		var $cmds = cmds
		if asked {
			$cmds = $cmds.set(0, 1) ?? crash "internal: missing batch header"
			$cmds = put_u32($cmds.append(24), types.len().to_u32_wrap())
			for name in types {
				$cmds = put_str($cmds, name)
			}
		} else if $cmds.len() == 1 {
			$cmds = $cmds.clear()
		}
		fx2 = { life, budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch: { mounting, buffer: if (buffer == Mounting) Mounted else Recycled, asked: False, types: [], seen: Dict.empty() }, answers }
		(App.(AppBody.{ store, root, tx: { cmds: emptied(buffer, buf), next, free, routes, work: add_work(work, 45, if (asked) 1 else 0), paths, site_free, observations, fx: fx2, probe }, programs }), $cmds)
	}

	## For test platforms and harnesses: how many app closures (holes, values,
	## reducers) the instance has evaluated so far.
	evals : App(st) -> U64
	evals = |App.(AppBody.({ tx, .. }))| work_get(tx.work, w_evals)

	## For test platforms and harnesses: the instance's work counters so far, in
	## the order of the host's work record (design.md, "Work assertions").
	work_counters : App(st) -> List(U64)
	work_counters = |a| {
		App.(AppBody.({ tx, .. })) = a
		var $out = []
		var $i = 0.U64
		while $i < w_count {
			$out = $out.append(work_get(tx.work, $i))
			$i = $i + 1
		}
		$out.concat(fx_counters(a)).concat([work_get(tx.work, w_service_commands), work_get(tx.work, 41), work_get(tx.work, 42), work_get(tx.work, 43), tx.fx.registered.live, work_get(tx.work, 45), work_get(tx.work, 46), work_get(tx.work, 47), work_get(tx.work, 48), work_get(tx.work, 49), work_get(tx.work, 50), work_get(tx.work, 51), work_get(tx.work, 52), work_get(tx.work, 53), work_get(tx.work, 54), work_get(tx.work, 55), work_get(tx.work, 56), work_get(tx.work, w_readers_tested), work_get(tx.work, w_branches_filled), tx.fx.life.counts.waited, tx.fx.life.counts.dropped, tx.fx.life.waits.entries.len()])
	}

	# ------------------------------------------------------------------
	# The settle check: a propagation-completeness oracle for harnesses.

	## For test platforms and harnesses: whether every reader in the instance
	## already shows what its layers imply, which is what a complete turn
	## leaves behind (design.md, "Fuzzing, walks, soak and contract tests").
	##
	## It runs one root `Changed(Check)` pass on a copy of the instance and
	## discards the copy. `Check` is its own tag, so no turn's pass, whatever
	## its mask, is taken for it. That pass re-evaluates every hole,
	## re-decides every `when` and `switch`, reconciles every `each`, re-reads
	## every `derive` and `resource` input and every effect site's watched
	## value, and reaches into every row; each of those prunes against what
	## it last emitted or holds. So on
	## a settled instance it emits nothing and changes no effect state, and a
	## reader the last turn missed shows up as the command that turn should
	## have emitted: `Err` carries the pass's commands (from opcode 1, as the
	## wire encodes them) and a note naming any change it made to the effect
	## channel without a command (a follow-up queued, a request refused).
	##
	## A view site (`table_view`) keeps its storage from its table's
	## changes instead of comparing values, so pruning alone would
	## not catch a view the turn left behind. In this pass each view site
	## also builds its view from scratch and requires the one it holds to be
	## equal to it (the ordered keys, the window, the rows drawn), at the
	## table's version, with its recording phase ready for the next turn; a
	## difference is
	## part of the note.
	##
	## The end of the turn ([TurnEnd]: focus and platform checks)
	## is not run and follow-ups do not run; a request the pass queues for it
	## is a change.
	##
	## The instance passed in is never changed: while the copy is alive it
	## shares the instance's storage, so the pass copies what it touches, and
	## once the result is dropped the instance owns its storage alone again.
	## Run it outside any region that measures allocations.
	settled : App(st) -> Try({}, { cmds : List(U8), note : Str })
	settled = |App.(AppBody.({ store, root, tx, programs: _ }))| {
		before = tx.fx
		scratch = with_fx(tx, |effects| { ..effects, batch: { ..effects.batch, mounting: False, asked: False, types: [], seen: Dict.empty() } })
		(_, _, after) = call(root, store, Changed(Check), { ..scratch, cmds: [], probe: Quiet })
		note = settle_note(before, after.fx)
		if (after.cmds.is_empty() and note.is_empty()) Ok({}) else Err({ cmds: after.cmds, note })
	}

	# ------------------------------------------------------------------
	# The probe: what a harness may see of the engine beside its commands
	# (design.md, "The probe").

	## For test platforms and harnesses: one fact of the probe. A fact is
	## read from the storage the engine tests, or noted at the call it
	## names, beside the counter that call bumps; the engine never reads one
	## back. Every field is a scalar or a text the probe made: no fact holds
	## a value of an app's types.
	##
	## Stored facts ([Core.probe_tree]) describe the site tree in document
	## order, read from the storage a pass tests. `AtSite` opens a site:
	## its kind, its layer index (`depth`), whether its layer still waits for
	## a pass (for the root: whether it holds a write set), the mask of the
	## signal it reads itself (`own`: a condition, a selector, an input, a
	## watched value) and the cap its parent gave it (`cap`, 0 for none).
	## `ValueHeld` is a layer's value as `Str.inspect` writes it.
	## `BlockReads` is what a block reports above it, `HoleHeld` one hole
	## with its mask and what it last emitted, `NodesHeld` the node ids a
	## site or a row holds, `ChildAt` opens child `index` with the reads its
	## parent tests a pass against, `RowAt` opens a drawn row with the marks
	## a pass may give it (`reads`, the row's own bit included) and the reads
	## its nested sites are tested against (`kids`), and `Close` ends a
	## child or a row. `Owns` and `Adopted` are the request ids a site owns
	## and the orphans it adopted. `Ids` (first) is the node id allocator,
	## and `Queued` (last) the follow-ups waiting and the requests in flight.
	##
	## Event facts ([Core.probe_start]) are noted while turns run, in the
	## order the engine made them: `TurnBegan` (a turn: an event, a result,
	## a follow-up or a placeholder's activation), `RootPass` (the root's pass
	## for cells, with its mask), `PassFrom` (a pass started at the site of
	## the layer at `depth`: the outermost write of an event, or an answer
	## that changed an asynchronous layer), `Joined` and `Walked` (a waiting
	## layer refreshed by joining the pass, or by the walk after it),
	## `Entered` and `EnteredRow` with `Left` (a call into child `index` of a
	## block, or into drawn row `slot` of an `each` or a table view, by a
	## pass, a walk or an event), `Evaluated` (one evaluation of hole `hole`
	## of a block, or of a row hole, on `node`, with the mask that woke it
	## and whether it kept its last value), `Derived` (a `derive` input read),
	## `Chose` (a `when`, `switch` or `remount_on` decided) and `Mounted` (a
	## site mounted in a turn: what it reads as mounted, the static reads its
	## description gives for the same depth, and the cap it was mounted
	## under, which a site in a drawn row reports for its reads).
	Fact : [
		AtSite({ kind : SiteKind, depth : U64, waiting : Bool, own : Sig.Mask, cap : Sig.Mask }),
		ValueHeld(Str),
		BlockReads(Sig.Mask),
		HoleHeld({ node : U32, mask : Sig.Mask, dirty : Bool, last : Str }),
		NodesHeld(List(U32)),
		ChildAt({ index : U64, reads : Sig.Mask }),
		RowAt({ slot : U32, node : U32, key : Str, reads : Sig.Mask, kids : Sig.Mask }),
		Close,
		Owns(List(U64)),
		Adopted(List(U64)),
		Ids({ next : U32, free : List(U32) }),
		Queued({ follow_ups : List(U64), live : List(U64) }),
		TurnBegan,
		RootPass(Sig.Mask),
		PassFrom(U64),
		Joined(U64),
		Walked(U64),
		Entered(U64),
		EnteredRow(U32),
		Left,
		Evaluated({ node : U32, hole : U64, carried : Sig.Mask, kept : Bool }),
		Derived({ depth : U64, kept : Bool }),
		Chose({ kept : Bool }),
		Mounted({ kind : SiteKind, depth : U64, reads : Sig.Mask, static : Sig.Mask, cap : Sig.Mask }),
	]

	## The kinds of site a probe names: every kind the engine mounts.
	SiteKind : [Root, Plain, State, Derive, Resource, When, Switch, Remount, Placeholder, Each, View, Effect, Latest, Cleanup, Guard]

	## For test platforms and harnesses: the site tree as the instance holds
	## it now, as stored facts in document order (see [Fact]). Like
	## `settled`, it asks a copy that is then dropped: each site answers
	## `Describe` by noting what it holds and asking its children, and
	## hands back no site, so the instance is never changed. The cost, one
	## visit of every site and a text of every layer value, every row key
	## and every hole's last value, is paid only by who asks.
	probe_tree : App(st) -> List(Fact)
	probe_tree = |App.(AppBody.({ store, root, tx, programs: _ }))| {
		start = { ..tx, cmds: [], probe: Recording([Ids({ next: tx.next, free: tx.free })]) }
		(_, _, after) = call(root, store, Describe, start)
		match after.probe {
			Recording(facts) => facts.append(Queued({ follow_ups: tx.fx.life.queue.entries.keep_if(|entry| tx.fx.life.queue.waiting.contains(entry.id)).map(|entry| entry.id), live: FxCore.live_ids(tx.fx.life) }))
			Quiet => []
		}
	}

	## For test platforms and harnesses: record the event facts of the turns
	## that follow (see [Fact]), until the instance is dropped. An instance
	## a host runs never starts recording, so each note costs it one test of
	## a tag and allocates nothing. Only a harness starts it, and only a
	## harness takes what it recorded: what it keeps between two takes grows
	## with the turns it ran, which the harness bounds.
	probe_start : App(st) -> App(st)
	probe_start = |App.(AppBody.({ store, root, tx, programs }))| App.(AppBody.{ store, root, tx: { ..tx, probe: Recording([]) }, programs })

	## For test platforms and harnesses: the event facts recorded since the
	## last take, in order, and an instance that goes on recording. An
	## instance that is not recording gives none.
	probe_take : App(st) -> (App(st), List(Fact))
	probe_take = |App.(AppBody.({ store, root, tx, programs }))| {
		{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe } = tx
		match probe {
			Recording(facts) => (App.(AppBody.{ store, root, tx: { cmds, next, free, routes, work, paths, site_free, observations, fx, probe: Recording([]) }, programs }), facts)
			Quiet => (App.(AppBody.{ store, root, tx: { cmds, next, free, routes, work, paths, site_free, observations, fx, probe: Quiet }, programs }), [])
		}
	}

	## The wire protocol version this engine speaks (design.md, Appendix B). The
	## host exports it, and the runtime refuses an instance whose version it does
	## not implement.
	protocol_version : U32
	protocol_version = 29

	## What the host drives: the protocol version, the declaration sections (read
	## before mount), mount once with the boot bytes, then one turn per
	## event or effect result. Each call returns the state, the command batch and
	## the work record, and the host lends both buffers back on the next call so
	## they are reused in place.

	## Classify a host call before it moves the instance into a turn.
	bootstrap_gate : { pending : Bool, acknowledgement : Bool } -> [Proceed, Commit, NeedAcknowledgement, DuplicateAcknowledgement]
	bootstrap_gate = |{ pending, acknowledgement }| match (pending, acknowledgement) {
		(True, True) => Commit
		(True, False) => NeedAcknowledgement
		(False, True) => DuplicateAcknowledgement
		(False, False) => Proceed
	}

	## The phase of an external occurrence, checked before a platform decodes
	## its record or any store decision runs.
	IngressPhase : [Initial, Later]

	## Classify a root occurrence against the receiver's retained phase.
	ingress_phase : [NoReceiver, Receives(IngressState)], U8 -> Try({ phase : IngressPhase, next : IngressState }, Str)
	ingress_phase = |availability, byte| match availability {
		NoReceiver => Err("no receiver registered")
		Receives(tracked) => match byte {
			0 => match tracked {
				AwaitingInitial => Ok({ phase: Initial, next: InitialReceived })
				InitialReceived => Err("duplicate Initial")
				LaterOnly => Err("unexpected Initial")
			}
			1 => match tracked {
				AwaitingInitial => Err("Later before Initial")
				LaterOnly | InitialReceived => Ok({ phase: Later, next: tracked })
			}
			_ => Err("unknown phase byte")
		}
	}

	## Attach one receiver to a program with a typed store. The typed payload
	## stays in a closure held at the store root that captures no store value.
	with_root_ingress : Program(Stored(tag, st)), { expect_initial : Bool, decode : (IngressPhase, List(U8), List(Services.HostHandle) -> Try(payload, Str)), handler : HandlerOf(Root(Stored(tag, st)), payload) } -> Program(Stored(tag, st))
	with_root_ingress = |app_program, { expect_initial, decode, handler }| {
		match app_program.ingress {
			Receive(_) => crash "contract: with_root_ingress called twice at program root ingress"
			NoIngress => {}
		}
		run_handler = holding(handler).run
		receiver = {
			phase: if (expect_initial) AwaitingInitial else LaterOnly,
			run: |env, phase, record, handles| {
				match decode(phase, record, handles) {
					Ok(payload) => run_handler(env, payload)
					Err(reason) => crash "contract: malformed record at program root ingress: ${reason}"
				}
			},
		}
		{ ..app_program, ingress: Receive(receiver) }
	}

	## The platform can check issued service requests against its bounded
	## declarations before a turn's batch is published.
	with_service_check : Program(st), (U16, List(U8) -> Try({}, Str)) -> Program(st)
	with_service_check = |app_program, check_service| {
		earlier = app_program.check_service
		{
			..app_program,
			check_service: |kind, payload| {
				earlier(kind, payload)?
				check_service(kind, payload)
			},
		}
	}

	## Validate authored attachment metadata before the declaration can be retained.
	check_declaration : Core.StartupProfile, List(Declaration), { section : U8, bytes : List(U8), entries : List(EntryRoutes.Path) } -> Try({}, Str)
	check_declaration = |startup, held, { section, bytes, entries }| {
		if section == 13 or section == 14 {
			return Err("section ${section.to_str()} is reserved for engine boot or startup")
		}
		if held.any(|existing| existing.section == section) {
			return Err("section ${section.to_str()} is already attached")
		}
		if bytes.len() > 65_536 {
			return Err("section ${section.to_str()} exceeds 65536 bytes")
		}
		match startup {
			Legacy => {}
			Deterministic({ paths, .. }) => {
				for entry in entries {
					if !paths.contains(entry.text()) {
						return Err("section ${section.to_str()} refers to undeclared entry ${Str.inspect(entry.text())}")
					}
				}
			}
		}
		Ok({})
	}

	## Attach one immutable platform section at construction. Declaration
	## references may share a path but each must be present in a fixed catalogue.
	with_declaration : Program(st), { section : U8, bytes : List(U8), entries : List(EntryRoutes.Path) } -> Program(st)
	with_declaration = |app_program, declaration| {
		match Core.check_declaration(app_program.startup, app_program.sections, declaration) {
			Ok(_) => {}
			Err(reason) => crash "contract: program declaration ${reason}"
		}
		{ ..app_program, sections: app_program.sections.append({ section: declaration.section, bytes: declaration.bytes }) }
	}

	## Record the platform's immutable budget decoder at construction. Its
	## per-instance predicate is built before any site mounts.
	with_service_budget : Program(st), (List(U8) -> Services.Budget) -> Program(st)
	with_service_budget = |app_program, configure| { ..app_program, service_budget: configure }

	## A mount recipe holding the view and store initializer, declarations and platform admissions.
	Program(st) :: {
		version : U32,
		startup : StartupProfile,
		sections : List(Declaration),
		ingress : RootIngress(st),
		service_budget : List(U8) -> Services.Budget,
		init : Catalogue, RootIngress(st), (List(U8) -> Services.Budget), List(U8) -> (App(st), List(U8), List(U8)),
		check_service : (U16, List(U8) -> Try({}, Str)),
	}

	## The host gives a platform event its staged boxes.
	handle_ingress : App(st), List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8))
	handle_ingress = |App.(AppBody.({ store, root, tx, programs })), buf, wbuf, node, handler, record, boxes| {
		if Core.bootstrap_gate({ pending: tx.fx.startup.pending, acknowledgement: False }) == NeedAcknowledgement {
			crash "contract: bootstrap acknowledgement required before platform event ingress"
		}
		check_no_answers(tx)
		fresh = App.(AppBody.{ store, root, tx: { ..tx, cmds: emptied(tx.fx.batch.buffer, buf) }, programs })
		handles = boxes.map(Services.from_box)
		if node == fx_node {
			crash "contract: the effect node takes no event with handles"
		}
		finish(deliver(fresh, node, handler, HandleEvent(record, handles)), tx.cmds, wbuf)
	}

	## Deliver the result of request `id`, or a report of its transfer, with its
	## staged boxes, as one turn. An id that is not in flight is counted stale.
	deliver_answer : App(st), List(U8), List(U8), U64, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8))
	deliver_answer = |App.(AppBody.({ store, root, tx, programs })), buf, wbuf, id, record, boxes| {
		if Core.bootstrap_gate({ pending: tx.fx.startup.pending, acknowledgement: False }) == NeedAcknowledgement {
			crash "contract: bootstrap acknowledgement required before an answer"
		}
		check_no_answers(tx)
		fresh = App.(AppBody.{ store, root, tx: { ..tx, cmds: emptied(tx.fx.batch.buffer, buf) }, programs })
		if record.first() == Ok(26) {
			if !boxes.is_empty() {
				crash "contract: transfer progress takes no handles"
			}
			finish(Core.progress(fresh, id, decode_progress(record)), tx.cmds, wbuf)
		} else {
			finish(deliver_service(fresh, Alone, { id, record, handles: boxes.map(Services.from_box) }), tx.cmds, wbuf)
		}
	}

	## Deliver an event, or a startup record on the effect node, as one turn.
	deliver_event : App(st), List(U8), List(U8), U32, U32, List(U8) -> (App(st), List(U8), List(U8))
	deliver_event = |instance, buf, wbuf, node, handler, payload| result_event(instance, buf, wbuf, node, handler, payload)

	## Deliver one untargeted occurrence to the store's root receiver.
	deliver_ingress : App(st), List(U8), List(U8), U8, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8))
	deliver_ingress = |App.(AppBody.({ store, root, tx, programs })), buf, wbuf, phase, record, handles| {
		if Core.bootstrap_gate({ pending: tx.fx.startup.pending, acknowledgement: False }) == NeedAcknowledgement {
			crash "contract: bootstrap acknowledgement required before program root ingress"
		}
		check_no_answers(tx)
		fresh = App.(AppBody.{ store, root, tx: start_batch({ ..tx, cmds: emptied(tx.fx.batch.buffer, buf) }), programs })
		finish(drain(turn(fresh, [], 0, RootIngress(phase, record, handles.map(Services.from_box)))), tx.cmds, wbuf)
	}

	## The platform's turn entry points, plus settle and liveness checks for harnesses.
	driver : Program(st) -> { version : U32, keys : () -> List(U8), init : List(U8) -> (App(st), List(U8), List(U8)), event : App(st), List(U8), List(U8), U32, U32, List(U8) -> (App(st), List(U8), List(U8)), ingress : App(st), List(U8), List(U8), U8, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8)), handles : App(st), List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8)), answer : App(st), List(U8), List(U8), U64, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8)), settled : App(st) -> Try({}, { cmds : List(U8), note : Str }), collect : App(st), U64, List(U8), List(Box(U64)) -> App(st), settle : App(st), List(U8), List(U8) -> (App(st), List(U8), List(U8)), live : App(st) -> List(U64) }
	driver = |p| {
		init = p.init
		check_service = p.check_service
		sections = p.sections
		startup = p.startup
		{
			version: p.version,
			keys: || encode_declarations(sections.append({ section: 14, bytes: startup_declaration(startup) })),
			init: |boot| init({ check_service: check_service }, p.ingress, p.service_budget, boot),
			event: Core.deliver_event,
			ingress: Core.deliver_ingress,
			handles: Core.handle_ingress,
			answer: Core.deliver_answer,
			collect: Core.collect,
			settle: Core.settle_collected,
			settled: Core.settled,
			live: Core.fx_live,
		}
	}

	## A first-frame builder without platform input.
	program : (() -> Elem(Root({}))) -> Program({})
	program = |view| Core.program_raw({}, |_| { start: Core.no_store, view: view() })

	## Describe a deterministic entry from the finite catalogue.
	program_startup : MountProps, EntryRoutes.Catalogue(route), (route -> Start(st)), (route -> Elem(Root(st))) -> Program(st)
	program_startup = |cfg, entries, start, view| Core.program_startup_raw(cfg, entries, { start, view, check: |_| {} })

	## The generic engine limit. Adapters attach their own declarations.
	MountProps := { max_inflight : U64 ?? 32 }

	## An adapter's first-frame builder receives only its boot sections.
	## These bytes are moved into the mount description construction.
	program_raw : MountProps, (List(U8) -> { start : Start(st), view : Elem(Root(st)) }) -> Program(st)
	program_raw = |cfg, build| mount_program({
		max_inflight: cfg.max_inflight,
		profile: Legacy,
		select_entry: |_| Ok(0),
		build: |input| build(input.bytes),
	})

	## Platform construction validates its opaque boot before the fixed-route
	## callbacks run. Neither the callbacks nor the catalogue see live facts.
	program_startup_raw : MountProps, EntryRoutes.Catalogue(route), { check : List(U8) -> {}, start : route -> Start(st), view : route -> Elem(Root(st)) } -> Program(st)
	program_startup_raw = |cfg, entry_catalogue, { check, start, view }| mount_program({
		max_inflight: cfg.max_inflight,
		profile: Deterministic(EntryRoutes.facts(entry_catalogue)),
		select_entry: |pathname| EntryRoutes.select(entry_catalogue, pathname).map_err(|UnknownEntry(path)| "contract: no declared initial entry for ${Str.inspect(path)} and no fallback"),
		build: |input| {
			check(input.bytes)
			route = EntryRoutes.at(entry_catalogue, input.entry)
			{ start: start(route), view: view(route) }
		},
	})

}

## Core.HandlerOf aliases this implementation. Keeping it outside Core's
## namespace separates its method binders (such as `when`) from Core's own
## operations while preserving its exact transparent representation.
CoreHandlerOf(ctx, p) := { run : (ctx, p -> (ctx, Sig.Wrote)) }.{

	## Map an incoming payload using a reading taken before this handler writes.
	from_payload_by : CoreHandlerOf(ctx, q), Core.Signal(ctx, b), (b, p -> q) -> CoreHandlerOf(ctx, p)
	from_payload_by = |{ run }, { read, .. }, convert| {
		run: |env, payload| run(env, convert(read(env), payload)),
	}

	## Convert an incoming payload and run this handler only on `Ok(q)`.
	## On `Err(_)`, skip the handler with no writes, waking no readers and
	## emitting no commands.
	filter_map : CoreHandlerOf(ctx, q), (p -> Try(q, _)) -> CoreHandlerOf(ctx, p)
	filter_map = |{ run }, convert| {
		run: |env, payload| match convert(payload) {
			Ok(mapped) => run(env, mapped)
			Err(_) => (env, Sig.none)
		},
	}

	## Convert an incoming payload using a reading taken before this handler
	## writes, and run this handler only on `Ok(q)`. On `Err(_)`, skip the
	## handler with no writes, waking no readers and emitting no commands.
	filter_map_by : CoreHandlerOf(ctx, q), Core.Signal(ctx, b), (b, p -> Try(q, _)) -> CoreHandlerOf(ctx, p)
	filter_map_by = |{ run }, { read, .. }, convert| {
		run: |env, payload| match convert(read(env), payload) {
			Ok(mapped) => run(env, mapped)
			Err(_) => (env, Sig.none)
		},
	}

	## Run this handler only when `gate` reads `True` before this handler
	## writes. When `gate` reads `False`, skip the handler with no writes,
	## waking no readers and emitting no commands.
	when : CoreHandlerOf(ctx, p), Core.Signal(ctx, Bool) -> CoreHandlerOf(ctx, p)
	when = |{ run }, { read, .. }| {
		run: |env, payload| if (read(env)) run(env, payload) else (env, Sig.none),
	}

	## Use a handler from the enclosing context inside a `state` or `derive` body
	## nested in it.
	lift : CoreHandlerOf(ctx, p) -> CoreHandlerOf(Core.In(ctx, s), p)
	lift = |{ run }| {
		run: |e, p| {
			{ outer, value } = e
			(next, wrote) = run(outer, p)
			(Core.In.{ outer: next, value }, wrote)
		},
	}

	## Use a handler from the enclosing context inside the row template
	## of an `each` or a table view nested in it.
	lift_row : CoreHandlerOf(ctx, p) -> CoreHandlerOf(row, p)
		where [row.row_key : () -> Core.KeyReach(row, ctx, k)]
	lift_row = |{ run }| {
		## The row context's type, named so its method can be called.
		Row : row
		swap = Row.row_key().swap
		{ run: |e, p| swap(e, |outer| run(outer, p)) }
	}

	## One handler that runs `first` and then `second` for the same
	## event, as one atomic write: `second` receives the environment
	## `first` returned, so it sees `first`'s writes (two writes of one
	## state compose), and the event reports the union of both write
	## sets, which one pass settles from the outermost down
	## (`Sig.at_state`). An element
	## takes one handler per event, so this is how a click writes local
	## state and also runs a decision, or a handler its owner passed
	## down. Costs one closure call more per event.
	also : CoreHandlerOf(ctx, p), CoreHandlerOf(ctx, p) -> CoreHandlerOf(ctx, p)
	also = |first, second| {
		run_first = first.run
		run_second = second.run
		{
			run: |e, p| {
				(e1, w1) = run_first(e, p)
				(e2, w2) = run_second(e1, p)
				(e2, Sig.union(w1, w2))
			},
		}
	}
}

## The engine chooses mount identity and entry before the platform builds a
## view. The raw builder never receives its own copy of the catalogue or root.
mount_program : { max_inflight : U64, profile : Core.StartupProfile, select_entry : Str -> Try(U32, Str), build : { bytes : List(U8), entry : U32 } -> { start : Core.Start(st), view : Core.Elem(Core.Root(st)) } } -> Core.Program(st)
mount_program = |{ max_inflight, profile, select_entry, build }| {
	Core.Program.(
		{
			version: Core.protocol_version,
			startup: profile,
			sections: [],
			ingress: NoIngress,
			service_budget: |_| unlimited_services,
			init: |names, ingress, configure_budget, boot| {
				empty = boot.is_empty()
				mounted = match Core.read_boot_raw(boot) {
					Ok(value) => value
					Err(message) => crash message
				}
				budget = configure_budget(mounted.adapter)
				match profile {
					Legacy => {
						if mounted.startup != Legacy {
							crash "contract: a legacy program cannot bind an annotated startup frame"
						}
						{ start, view } = build({ bytes: mounted.adapter, entry: 0 })
						finish(mount_initial(max_inflight, names, start, view, enclosing_root(mounted.root), None, ingress, budget), [], [])
					}
					Deterministic(facts) => {
						selected = if (empty) { mode: 0.U8, entry: 0.U32 } else match mounted.startup {
							Legacy => crash "contract: deterministic startup needs boot section 14 profile 1"
							Fixed(value) => value
							FreshPath(pathname) => {
								match select_entry(pathname) {
									Ok(entry) => { mode: 0, entry }
									Err(message) => crash message
								}
							}
						}
						actual_root = if (empty) facts.root else mounted.root
						if namespace_uri(actual_root.namespace) != namespace_uri(facts.root.namespace) or actual_root.prefix != facts.root.prefix or actual_root.local != facts.root.local {
							crash "contract: actual mount root differs from the declared startup root"
						}
						entry = selected.entry
						if entry.to_u64() >= facts.paths.len() {
							crash "contract: startup entry is not in the compiled catalogue"
						}
						if selected.mode == 1 {
							declared = (Web.Tag.from_str(facts.root.local) ?? crash "internal: checked entry root local name").in_namespace({ namespace: facts.root.namespace, prefix: facts.root.prefix }) ?? crash "internal: checked entry root expanded name"
							root_problem = cold_element_problem(declared, [])
							if !root_problem.is_empty() {
								crash "contract: ${root_problem} on declared mount root"
							}
						}
						{ start, view } = build({ bytes: mounted.adapter, entry })
						finish(mount_initial(max_inflight, names, start, view, enclosing_root(actual_root), Some({ mode: selected.mode, entry }), ingress, budget), [], [])
					}
				}
			},
			check_service: |_, _| Ok({}),
		},
	)
}

result_event : Core.App(st), List(U8), List(U8), U32, U32, List(U8) -> (Core.App(st), List(U8), List(U8))
result_event = |inst, buf, wbuf, node, handler, payload| {
	Core.App.(AppBody.({ store, root, tx, programs })) = inst
	acknowledgement = node == fx_node and handler == 0 and payload == [254]
	match Core.bootstrap_gate({ pending: tx.fx.startup.pending, acknowledgement }) {
		Commit => {
			pending = Core.App.(AppBody.{ store, root, tx: { ..tx, cmds: emptied(tx.fx.batch.buffer, buf) }, programs })
			return finish(complete_startup(pending), tx.cmds, wbuf)
		}
		DuplicateAcknowledgement => crash "contract: bootstrap acknowledgement is not pending"
		NeedAcknowledgement => crash "contract: bootstrap acknowledgement required before ordinary ingress"
		Proceed => {}
	}
	check_no_answers(tx)
	{ cmds: spare, next, free, routes, work, paths, site_free, observations, fx, probe } = tx
	fresh = Core.App.(AppBody.{ store, root, tx: { cmds: emptied(tx.fx.batch.buffer, buf), next, free, routes, work, paths, site_free, observations, fx, probe }, programs })
	if node == fx_node and handler == 0 and payload.first() == Ok(255) {
		if payload.len() != 9 {
			crash "contract: placeholder opportunity needs exactly one generation"
		}
		return finish(Core.opportunity(fresh, get_u64(payload, 1, "placeholder opportunity")), spare, wbuf)
	}
	if node == fx_node {
		crash "contract: the effect node takes startup records only, and an answer has an entry of its own"
	}
	finish(Core.deliver(fresh, node, handler, Ev(payload)), spare, wbuf)
}

# ------------------------------------------------------------------
# Core internals. Nothing below is visible outside this module.
#
# Command stream (little endian, u32 ids, strings are u32 length + bytes):
#   1 INST     node parent before tpl  then per template hole: text/attr/prop: str,
#              click: nothing, bind: u32 node id for the hole's placeholder
#   2 TEXT     node hole:u16 str       (row text hole)
#   3 HATTR    node hole:u16 presence:u8 [str] (row attribute hole)
#   4 MOVE     node before             (0 = append to its parent)
#   5 REMOVE   node
#   6 CLEAR    parent site             (remove all children; drop site rows)
#   7 TEMPLATE tpl len bytes
#   8 ELEM     node parent before tag  (before != 0: insert before it)
#   9 ATTR     node name value         (static or dynamic attribute)
#  10 TEXTNODE node parent before text
#  11 LISTEN   node handler event:str
#  12 SETTEXT  node text
# Node ids: one dense u32 space for every element (rows included), recycled
# through a free list; the routes table maps each to a block path or to a
# row's (site, slot). Each sites are dense u32 ids (template ids), recycled.
# Limits are memory, not bit widths (2^32 - 2 live nodes; fx_node reserved).
# Effect commands (13-18) are described before `max_timeout_ms`.

## A row-selection dependency: a structural alias, so the public `Signal` may
## carry it without exposing a private nominal type.
## A row hole's keyed selection: what it reads, and the selector that
## tells its site which rows a change of that concerns.
Sel(ctx) : [NoSel, Sel(Sig.Mask, Selector(ctx))]

## The selector of a hole with no keyed selection.
no_selector : {} -> Selector(r)
no_selector = |_| Selector({ observe: |_| no_selector({}), changed: |_, _| (Slots([]), no_selector({})), check: |_| "" })

## A selector that has recorded the selection as `probe`'s environment
## holds it now.
observe_selector : Selector(r), r -> Selector(r)
observe_selector = |Selector({ observe, .. }), probe| observe(probe)

## Adapt a tracker over the enclosing context to the rows of a site, by
## the row context's [Core.KeyReach].
row_selector : Tracker(outer, k), Core.KeyReach(row, outer, k) -> Selector(row)
row_selector = |Tracker({ observe, changed, check }), reach| {
	outer = reach.outer
	with_key = reach.with_key
	Selector({
		observe: |probe| row_selector(observe(outer(probe)), reach),
		changed: |probe, drawn| {
			find = drawn.slot
			(marks, next) = changed(outer(probe), { count: drawn.count, slot: |key| find(with_key(probe, key)) })
			(marks, row_selector(next, reach))
		},
		check: |probe| check(outer(probe)),
	})
}

## A tracker read through a nested context.
tracker_through : Tracker(outer, k), (inner -> outer) -> Tracker(inner, k)
tracker_through = |Tracker({ observe, changed, check }), up| Tracker({
	observe: |e| tracker_through(observe(up(e)), up),
	changed: |e, drawn| {
		(marks, next) = changed(up(e), drawn)
		(marks, tracker_through(next, up))
	},
	check: |e| check(up(e)),
})

## The tracker of one selected key: a change concerns the rows of the key
## it held and of the key it holds, two at most. It keeps that key, which
## is small, never a copy of anything larger.
one_tracker : (outer -> [Selected(k), Unselected]), [Selected(k), Unselected] -> Tracker(outer, k)
	where [k.is_eq : k, k -> Bool]
one_tracker = |selected, held| Tracker({
	observe: |e| one_tracker(selected, selected(e)),
	changed: |e, drawn| {
		now = selected(e)
		if now == held {
			(Slots([]), one_tracker(selected, held))
		} else {
			find = drawn.slot
			slots = [held, now].fold(
				[],
				|acc, choice| match choice {
					Selected(key) =>
						match find(key) {
							Ok(slot) => acc.append(slot)
							Err(Missing) => acc
						}
					Unselected => acc
				},
			)
			(Slots(slots), one_tracker(selected, now))
		}
	},
	check: |e| if (selected(e) == held) "" else "a keyed selection holds ${Str.inspect(held)} but reads ${Str.inspect(selected(e))}",
})

## The tracker of `picked_rows`: the version of the selection its site last
## saw, and from there the keys the selection says have changed.
picks_tracker : (outer -> SelectionCore.Picks(k)), [Unknown, Seen(U64)] -> Tracker(outer, k)
picks_tracker = |get, held| Tracker({
	observe: |e| picks_tracker(get, Seen(SelectionCore.Picks.version_of(get(e)))),
	changed: |e, drawn| {
		picks = get(e)
		marks = match held {
			Unknown => All
			Seen(seen) => match SelectionCore.Picks.changed_since(picks, { seen, most: drawn.count.minus_saturated(1) }) {
				Many => All
				Keys(keys) => {
					find = drawn.slot
					var $slots = []
					for key in keys {
						match find(key) {
							Ok(slot) => {
								$slots = $slots.append(slot)
							}
							Err(Missing) => {}
						}
					}
					Slots($slots)
				}
			}
		}
		(marks, picks_tracker(get, Seen(SelectionCore.Picks.version_of(picks))))
	},
	check: |e| {
		now = SelectionCore.Picks.version_of(get(e))
		match held {
			Unknown => "the selected rows of a table were never observed"
			Seen(seen) => if (seen == now) "" else "the selected rows were seen at change ${seen.to_str()}, and there were ${now.to_str()}"
		}
	},
})

## The tracker of a table read as a selection: it keeps the version of the
## table it is up to date with, never the table. A change at the version
## the table's changes start from concerns the keys they record, when they
## are fewer than the rows drawn; any other change (a rewrite, missed
## writes, as many keys as rows drawn) concerns every drawn row, which
## their holes then prune.
table_tracker : (outer -> Table(k, a)), [Unknown, Seen(U64)] -> Tracker(outer, k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
table_tracker = |get, held| Tracker({
	observe: |e| table_tracker(get, Seen(TableCore.version(get(e)))),
	changed: |e, drawn| {
		table = get(e)
		now = TableCore.version(table)
		marks = match held {
			Unknown => All
			Seen(seen) =>
				if seen == now {
					Slots([])
				} else if seen != TableCore.changes_start(table) {
					All
				} else {
					match TableCore.entry_changes(table) {
						Rewritten => All
						Keyed(record) =>
							if record.len() >= drawn.count {
								All
							} else {
								find = drawn.slot
								Slots(
									record.fold(
										List.with_capacity(record.len()),
										|acc, key, _| match find(key) {
											Ok(slot) => acc.append(slot)
											Err(Missing) => acc
										},
									),
								)
							}
					}
				}
		}
		(marks, table_tracker(get, Seen(now)))
	},
	check: |e| {
		table = get(e)
		match held {
			Unknown => "a keyed table selection never observed its table"
			Seen(seen) =>
				if !TableCore.is_ready(table) {
					"the table a keyed selection reads was not rearmed when its last writing turn ended"
				} else if seen != TableCore.version(table) {
					"a keyed table selection is at version ${seen.to_str()} of its table, which is at version ${TableCore.version(table).to_str()}"
				} else {
					""
				}
		}
	},
})

sel_mask : Sel(ctx) -> Sig.Mask
sel_mask = |sel| match sel {
	NoSel => Sig.empty
	Sel(m, _) => m
}

## Mask a plain block must watch for a value: its layers and its selector's.
eff_mask : Signal(ctx, a) -> Sig.Mask
eff_mask = |v| Sig.mask_or(v.mask, sel_mask(v.sel))

## `sole`: the site is the only child of `parent` and sits at its end.
## `cap` non-empty: a known superset of what the site can read; the site may
## report it instead of computing its reads (set inside each rows).
Args : { depth : U64, path : List(U32), parent : U32, reports_to : U32, before : U32, sole : Bool, cap : Sig.Mask, over : Sig.Mask, enclosing : Enclosing }

## Actual parent identity and the raw constructor's child namespace travel
## through sites, never recovered by walking the engine tree or the DOM.
Enclosing : { namespace : Web.Namespace, prefix : Web.Prefix, local : Str, raw_namespace : Web.Namespace, construction : ParsedHtml.RepairContext }

## `over` is what every enclosing `derive` reads. A `derive` doesn't know
## whether a site below it acts on its value, so that site records it. Every
## other site whose layer or scope is computed records what it reads itself
## (see [acts_on]).
Scope : { cap : Sig.Mask, over : Sig.Mask, enclosing : Enclosing }

root_enclosing : Enclosing
root_enclosing = enclosing_root({ namespace: Html, prefix: Unprefixed, local: "div" })

Mount(ctx) := [Mount((ctx, Args, Tx -> (Inst(ctx), Sig.Mask, Tx)))]

## What travels down a site path: what fires a handler (a DOM event's
## text, the files a files-kind event carries and how many were refused, or
## an effect result), or `Settle`, which fires nothing. A `Settle` follows
## the pass of an event's outermost write down the event's path, and names
## the written layers below it (`Sig.at_state`). Each of them joined that
## pass if the pass reached its site; the walk refreshes, at its own site,
## each one the pass did not reach, and stops at the deepest of them.
Payload : [RootIngress(U8, List(U8), List(Services.HostHandle)), Ev(List(U8)), HandleEvent(List(U8), List(Services.HostHandle)), Fx(Arrived), Settle(Sig.Wrote, Bool), OpenState(Bool), TextState(Str), Activate(U64)]

## Whether a payload is a `Settle` walk, and if so whether it names a
## layer below index `depth`, so that it goes on past the state site there.
finish_event : Payload, U64 -> Try([Further, Ends], [Fires])
finish_event = |payload, depth| match payload {
	Settle(left, forced) => Ok(Sig.walk_on(left, depth, forced))
	_ => Err(Fires)
}

## Whether a payload fires handlers: a `Settle` does not.
fires : Payload -> Bool
fires = |payload| match payload {
	Settle(_, _) => False
	_ => True
}

## Whether a `Settle` walk stops at a site that chooses its block (`when`,
## `switch`, `remount_on`, `placeholder`). The walk addresses the event's
## path by child positions, and such a site's positions name its current
## block. `fresh` is set when the site builds a block, at mount or when a
## refresh (the pass, or one the walk makes) changes its branch, case or
## key, and cleared by every `Fire` the walk does not stop at. So on the
## event's path it is set exactly when the turn built the block after the
## event came down: the event's own `Fire` reached this site before the
## turn's pass and walk did, and a stale mark from an earlier turn was
## cleared then. Nothing else reads it. A built block holds no
## layer the event wrote (those went with the scope disposed) and nothing
## waits in it, since it was built from the values the turn left, so the
## walk has nothing to do there. Rows of one `each` or table view share a
## template, so a slot the pass gave to a new row has the old row's
## positions down to its first such site, which is fresh; no row needs a
## mark of its own.
walk_stops : Payload, Bool -> Bool
walk_stops = |payload, fresh| fresh and !fires(payload)

## Every reader of a derived value has the same version of it, also when its
## equality leaves out a part (`Loose` compares only `a`). A change of `b`
## alone keeps the old value, so a reader that wakes later for its own cell
## must not find a newer `b` than the reader beside it shows.
expect {
	text = |id, signal| Core.element("p", [Core.attr("id", id), Core.attr_s("title", signal)], [])
	view = Core.state(
		{ a: 1.U64, b: 1.U64 },
		|pair| Core.derive(
			pair.signal().map(|{ a, b }| Loose.{ a, b }),
			|loose| Core.state(
				0.U64,
				|own| Core.element(
					"main",
					[],
					[
						Core.element("button", [Core.on("click", pair.update(|{ a, b }| { a, b: b + 1 }).lift().lift())], []),
						Core.element("button", [Core.on("click", own.update(|n| n + 1))], []),
						text("one", loose.lift().map(|{ b, .. }| b.to_str())),
						text("both", loose.lift().map2(own.signal(), |{ b, .. }, n| "${b.to_str()} ${n.to_str()}")),
					],
				),
			),
		),
	)
	(clean, _) = Core.take_cmds(Core.mount(view), [])
	(first, _) = Core.take_cmds(Core.event(clean, 2, 0, ""), [])
	(second, commands) = Core.take_cmds(Core.event(first, 3, 1, ""), [])
	Core.settled(first).is_ok() and Core.settled(second).is_ok() and commands.len() > 1
}

Loose := { a : U64, b : U64 }.{
	is_eq : Loose, Loose -> Bool
	is_eq = |x, y| x.a == y.a
}

## The branch a click left, three layers deep: the click writes the outer
## state and the inner one together, the outer state's pass switches the
## `when` to the branch of rows, and the inner state, which waited, went
## with its branch. The walk for it stops at the `when`; followed by
## position into the new branch it would reach a row with no nested
## sites as if it held the inner state's site.
expect {
	button = |outer, inner| Core.state(0.U64, |_| Core.state(0.U64, |_| Core.element("button", [Core.on("click", outer.update(|n| n + 1).lift().lift().lift().also(inner.update(|n| n + 1).lift().lift()))], [])))
	view = Core.state(0.U64, |outer| Core.element("main", [], [Core.when(outer.signal().map(|n| n > 0), || Core.each(Core.const(Core.Rows.by_position(["a"])), |_| Core.element("p", [], [])), || Core.state(0.U64, |inner| button(outer, inner)))]))
	(clean, _) = Core.take_cmds(Core.mount(view), [])
	clicked = Core.event(clean, 3, 0, "")
	(after, commands) = Core.take_cmds(clicked, [])
	!commands.drop_first(1).is_empty() and Core.settled(after).is_ok()
}

## The walk's own refresh: the click writes three nested states, and the
## pass of the outermost does not reach the middle one, since nothing below
## it reads the outermost. The walk refreshes the middle state at its site,
## which switches its `when` and disposes the innermost state with its
## branch; the walk then stops at the `when` it has just built.
expect {
	button = |top, middle, inner| Core.state(0.U64, |_| Core.state(0.U64, |_| Core.element("button", [Core.on("click", top.update(|n| n + 1).lift().lift().lift().lift().also(middle.update(|n| n + 1).lift().lift().lift()).also(inner.update(|n| n + 1).lift().lift()))], [])))
	view = Core.state(0.U64, |top| Core.element("main", [], [Core.state(0.U64, |middle| Core.when(middle.signal().map(|n| n > 0), || Core.each(Core.const(Core.Rows.by_position(["a"])), |_| Core.element("p", [], [])), || Core.state(0.U64, |inner| button(top, middle, inner))))]))
	(clean, _) = Core.take_cmds(Core.mount(view), [])
	clicked = Core.event(clean, 3, 0, "")
	(after, commands) = Core.take_cmds(clicked, [])
	!commands.drop_first(1).is_empty() and Core.settled(after).is_ok()
}

## The same through a `switch` whose case the outer write changes.
expect {
	button = |outer, inner| Core.state(0.U64, |_| Core.state(0.U64, |_| Core.element("button", [Core.on("click", outer.update(|n| n + 1).lift().lift().lift().also(inner.update(|n| n + 1).lift().lift()))], [])))
	view = Core.state(0.U64, |outer| Core.element("main", [], [Core.switch(outer.signal().map(|n| n % 3), [0, 1, 2], |k| if (k == 0) Core.state(0.U64, |inner| button(outer, inner)) else Core.each(Core.const(Core.Rows.by_position(["a"])), |_| Core.element("p", [], [])))]))
	(clean, _) = Core.take_cmds(Core.mount(view), [])
	clicked = Core.event(clean, 3, 0, "")
	(after, commands) = Core.take_cmds(clicked, [])
	!commands.drop_first(1).is_empty() and Core.settled(after).is_ok()
}

## The same through a `remount_on` whose key the outer write changes: the
## body built again holds a `when` whose branch differs from the one the
## disposed body held, and the walk stops at the `remount_on`.
expect {
	button = |outer, inner| Core.state(0.U64, |_| Core.state(0.U64, |_| Core.element("button", [Core.on("click", outer.update(|n| n + 1).lift().lift().lift().also(inner.update(|n| n + 1).lift().lift()))], [])))
	view = Core.state(0.U64, |outer| Core.element("main", [], [Core.remount_on(outer.signal(), || Core.when(outer.signal().map(|n| n > 0), || Core.each(Core.const(Core.Rows.by_position(["a"])), |_| Core.element("p", [], [])), || Core.state(0.U64, |inner| button(outer, inner))))]))
	(clean, _) = Core.take_cmds(Core.mount(view), [])
	clicked = Core.event(clean, 4, 0, "")
	(after, commands) = Core.take_cmds(clicked, [])
	!commands.drop_first(1).is_empty() and Core.settled(after).is_ok()
}

## A row's slot given to a new row in the same turn: the click in row `a`
## writes the outer state, whose pass replaces row `a` with row `b` in the
## slot `a` held, and the inner state of row `a`, which waited, went with
## its row. The new row has the old row's positions down to its `when`,
## which holds the other branch; the walk stops there, since the `when`
## was built in this turn.
expect {
	button = |outer, inner| Core.state(0.U64, |_| Core.state(0.U64, |_| Core.element("button", [Core.on("click", outer.update(|n| n + 1).lift_row().lift().lift().lift().also(inner.update(|n| n + 1).lift().lift()))], [])))
	view = Core.state(
		0.U64,
		|outer| Core.element(
			"main",
			[],
			[
				Core.each(
					outer.signal().map(|n| Core.Rows.distinct(if (n == 0) ["a"] else ["b"], |key| key)),
					|row| Core.element("div", [], [Core.when(row.field(|key| key == "b"), || Core.each(Core.const(Core.Rows.by_position(["x"])), |_| Core.element("p", [], [])), || Core.state(0.U64, |inner| button(outer, inner)))]),
				),
			],
		),
	)
	(clean, _) = Core.take_cmds(Core.mount(view), [])
	clicked = Core.event(clean, 4, 0, "")
	(after, commands) = Core.take_cmds(clicked, [])
	!commands.drop_first(1).is_empty() and Core.settled(after).is_ok()
}

## A handler in a mounted block has already fixed its payload kind. It
## decodes once at this boundary and then calls its typed handler. Few
## handlers have an echo, so it is boxed: a handler takes no more room in a
## list of attributes than a fixed attribute.
RoutedHandler(ctx) : { run : (ctx, Payload, List(U32) -> (ctx, Sig.Wrote)), echo : [NoEcho, Echo(Box(Echo)), Edit(Box({ hole : U64, shown : (Str -> Str) }))] }

## The property that a control has already changed when its event arrives,
## and the hole that holds it.
Echo : { property : U8, hole : U64, showing : Str }

EventDecl : { event : Str, kind : U8, policies : U32 }

## Live shown state is a strict flag, decoded once at its routed site.
attach_open : U8, Str, Core.HandlerOf(ctx, Bool) -> Core.Attr(ctx)
attach_open = |property, showing, { run }| On(
	{ event: if (property == 6) "close" else "toggle", kind: 5, policies: 0 },
	{ run: |env, payload, site| run(env, (open_kind.decode)(payload, site)), echo: Echo(Box.box({ property, hole: 0, showing })) },
)

## Whether an attribute, or one of several that follow one reading, is an `href`.
sets_destination : Core.Attr(ctx) -> Bool
sets_destination = |attribute| match attribute {
	Static(name, _) | Dyn(name, _) | Part(name, _) => names_destination(name)
	EditedOn(pair) => names_destination(Box.unbox(pair).name)
	Several(parts) => parts.any(sets_destination)
	_ => False
}

names_destination : Web.AttrName -> Bool
names_destination = |name| name.namespace() == None and (if (name.is_qualified()) name.local() else Spelling.ascii_lower(name.local())) == "href"

## A link refuses an `href` in each of the ways to give one: fixed, with a value
## that varies, that an edit sets, and among attributes that follow one reading
## or a constant.
expect {
	edited = |name| Core.attr_edited({ name, value: Core.const("/y"), event: "edit", shown: |sent| sent, on_edit: { run: |env, _| (env, Sig.none) } })
	given = |names, values| [Core.attrs_named(names, values), Core.attrs_named_s(names, Core.const(values))]
	[Core.attr("href", "/y"), Core.attr_s("Href", Core.const("/y")), edited("HREF")].concat(given(["title", "HREF"], [Present("Go"), Present("/y")])).all(sets_destination)
		and ![edited("value")].concat(given(["title"], [Present("Go")])).any(sets_destination)
}

## The values of attributes that follow one reading, one for each name.
one_for_each : List([Absent, Present(Str)]), U64 -> Try(List([Absent, Present(Str)]), [Uneven(Str)])
one_for_each = |values, names| if values.len() == names {
	Ok(values)
} else {
	Err(Uneven("contract: attributes that follow one reading get one value for each name (${names.to_str()} names, ${values.len().to_str()} values)"))
}

expect one_for_each([Absent, Present("a")], 2) == Ok([Absent, Present("a")])
	and [[], [Absent], [Absent, Absent, Absent]].all(|values| one_for_each(values, 2).is_err())

## An attribute with a hole of its own.
dynamic_attribute : Web.AttrName, Core.Signal(ctx, Reading) -> Core.Attr(ctx)
dynamic_attribute = |name, value| {
	if Core.attribute_reserved(name) {
		crash "contract: attribute ${Str.inspect(name.text())} is reserved for startup transport"
	}
	Dyn(name, Box.box(value))
}

## Whether an attribute is one that an element holds as several: a value paired
## with a handler, or attributes that follow one reading.
is_joined : Core.Attr(ctx) -> Bool
is_joined = |attribute| match attribute {
	KeyOn(_) | ShownOn(_) | EditedOn(_) | Several(_) => True
	_ => False
}

## How many attributes an element holds for `attribute`.
parts_of : Core.Attr(ctx) -> U64
parts_of = |attribute| match attribute {
	KeyOn(_) | ShownOn(_) | EditedOn(_) => 2
	Several(parts) => parts.len()
	_ => 1
}

## The attributes an element holds for those its author gave it: the same list
## when each is held as one, and the list that a builder made when that is all.
held_attributes : List(Core.Attr(ctx)) -> List(Core.Attr(ctx))
held_attributes = |attrs| {
	if !attrs.any(is_joined) {
		return attrs
	}
	match attrs {
		[Several(parts)] => parts
		_ => {
			var $count = 0.U64
			var $at = 0.U64
			while $at < attrs.len() {
				$count = $count + parts_of(attrs.get($at) ?? crash "internal: Core.held_attributes")
				$at = $at + 1
			}
			attrs.fold(List.with_capacity($count), taken_apart)
		}
	}
}

## `attribute` at the end of `out`: a pair as its value and its handler, and
## attributes that follow one reading as its parts, one after the other. The
## loops that evaluate them rely on that order to work the reading out once.
taken_apart : List(Core.Attr(ctx)), Core.Attr(ctx) -> List(Core.Attr(ctx))
taken_apart = |out, attribute| match attribute {
	Several(parts) => out.concat(parts)
	KeyOn(pair) => {
		{ event, handler, keymap } = Box.unbox(pair)
		out.append(PropertyV(if (event.event == "keydown") 4 else 5, Box.box(keymap))).append(On(event, handler))
	}
	ShownOn(pair) => {
		{ property, value, handler, showing } = Box.unbox(pair)
		out.append(PropertyV(property, Box.box(value))).append(attach_open(property, showing, handler))
	}
	EditedOn(pair) => {
		{ name, value, event, shown, handler: { run } } = Box.unbox(pair)
		text = Box.box(value.map(|held| Present(held)))
		edit = { run: |env, payload, site| run(env, (text_kind.decode)(payload, site)), echo: Edit(Box.box({ hole: 0, shown })) }
		out.append(Dyn(name, text)).append(On({ event, kind: text_kind.code, policies: edited_policy }, edit))
	}
	_ => out.append(attribute)
}

## Tells a host that its control shows an edit before the app hears of it, so
## that no command after the event means the edit stands.
edited_policy : U32
edited_policy = 64

## What a paired control shows once its event is reported: the hole that
## holds it, and the event as its handler takes it. `Unpaired` for a handler
## with no such hole.
echo_of : RoutedHandler(ctx), Payload, List(U32) -> [Unpaired, Shows({ hole : U64, property : U8, value : Str, reported : Payload })]
echo_of = |{ echo, .. }, payload, site| match echo {
	NoEcho => Unpaired
	Echo(boxed) => {
		{ property, hole, showing } = Box.unbox(boxed)
		open = (open_kind.decode)(payload, site)
		value = if (open) showing else if (property == 6) "hidden" else "false"
		Shows({ hole, property, value, reported: OpenState(open) })
	}
	Edit(boxed) => {
		{ hole, shown } = Box.unbox(boxed)
		text = (text_kind.decode)(payload, site)
		Shows({ hole, property: 0, value: shown(text), reported: TextState(text) })
	}
}

open_kind : Core.Kind(Bool)
open_kind = {
	code: 5,
	decode: |payload, site| match payload {
		OpenState(open) => open
		Ev([0]) => False
		Ev([1]) => True
		_ => crash "contract: event payload does not match open-state kind at site ${show_path(site)}"
	},
}

## Text events decode strictly as UTF-8 at their routed construction site.
text_kind : Core.Kind(Str)
text_kind = {
	code: 1,
	decode: |payload, site| match payload {
		TextState(text) => text
		Ev(bytes) => Str.from_utf8(bytes) ?? crash "contract: text event payload is not UTF-8 at site ${show_path(site)}"
		_ => crash "contract: event payload does not match text kind at site ${show_path(site)}"
	},
}

## Layout reports carry only their fixed record, with no staging or handles.
scroll_kind : Core.Kind(Layout.Scroll)
scroll_kind = {
	code: 6,
	decode: |payload, site| {
		pair = match payload {
			Ev(bytes) => read_layout_pair(bytes) ?? crash "contract: event payload does not match scroll kind at site ${show_path(site)}"
			_ => crash "contract: event payload does not match scroll kind at site ${show_path(site)}"
		}
		{ top: pair.first, left: pair.second }
	},
}

size_kind : Core.Kind(Layout.Size)
size_kind = {
	code: 7,
	decode: |payload, site| {
		pair = match payload {
			Ev(bytes) => read_layout_pair(bytes) ?? crash "contract: event payload does not match size kind at site ${show_path(site)}"
			_ => crash "contract: event payload does not match size kind at site ${show_path(site)}"
		}
		{ width: pair.first, height: pair.second }
	},
}

seen_kind : Core.Kind(Layout.Seen)
seen_kind = {
	code: 8,
	decode: |payload, site| match payload {
		Ev(bytes) => read_seen(bytes) ?? crash "contract: event payload does not match seen kind at site ${show_path(site)}"
		_ => crash "contract: event payload does not match seen kind at site ${show_path(site)}"
	},
}

## Two little-endian U32 fields, consumed exactly, never truncated or wrapped.
read_layout_pair : List(U8) -> Try({ first : U32, second : U32 }, [InvalidLayout])
read_layout_pair = |bytes| if bytes.len() != 8 {
	Err(InvalidLayout)
} else {
	Ok({ first: get_u32(bytes, 0, "layout report"), second: get_u32(bytes, 4, "layout report") })
}

## Intersection accepts a strict flag and a ratio in thousandths.
read_seen : List(U8) -> Try(Layout.Seen, [InvalidSeen])
read_seen = |bytes| match bytes {
	[flag, low, high] if flag <= 1 => {
		ratio = low.to_u16() + high.to_u16().shl_wrap(8)
		if ratio > 1000 {
			Err(InvalidSeen)
		} else {
			Ok({ intersecting: flag == 1, ratio_permille: ratio })
		}
	}
	_ => Err(InvalidSeen)
}

## The event tag fixes which browser event can carry this typed record.
pointer_event : [Down, Move, Up, Cancel] -> Str
pointer_event = |event| match event {
	Down => "pointerdown"
	Move => "pointermove"
	Up => "pointerup"
	Cancel => "pointercancel"
}

## One pointer decoder is selected at declaration. Cancel additionally rules
## out a hit-tested location, which the browser cannot report for cancellation.
pointer_kind : [Down, Move, Up, Cancel] -> Core.Kind(Core.Pointer)
pointer_kind = |event| {
	code: 3,
	decode: |payload, site| {
		pointer = match payload {
			Ev(bytes) => read_pointer(bytes) ?? crash "contract: event payload does not match pointer kind at site ${show_path(site)}"
			_ => crash "contract: event payload does not match pointer kind at site ${show_path(site)}"
		}
		if event == Cancel and pointer.at != Outside {
			crash "contract: pointercancel payload must be outside at site ${show_path(site)}"
		}
		pointer
	},
}

## The map and handler lower together into a private property and listener.
attach_key : Core.Signal(ctx, Core.Keymap), [Down, Up], Bool, Bool, Core.HandlerOf(ctx, Core.Key) -> Core.Attr(ctx)
attach_key = |map, phase, stop, document, handler| {
	{ run } = handler
	KeyOn(
		Box.box({
			event: { event: if (phase == Down) "keydown" else "keyup", kind: 4, policies: (if (stop) 2.U32 else 0).bitwise_or(if (document) 16 else 0) },
			handler: { run: |env, payload, site| run(env, (key_kind.decode)(payload, site)), echo: NoEcho },
			keymap: map.map(encode_keymap),
		}),
	)
}

## Serialize only through the internal attach path; apps cannot inspect this encoding.
encode_keymap : Core.Keymap -> Str
encode_keymap = |{ entries, every }| {
	pieces = entries.map(
		|{ chord, prevent, outside }| {
			{ key, ctrl, alt, shift, meta, primary } = chord
			"${if (prevent) "p" else "k"}${if (outside) "o" else "a"}${if (ctrl) "C" else "-"}${if (alt) "A" else "-"}${if (shift) "S" else "-"}${if (meta) "M" else "-"}${if (primary) "P" else "-"}${key.count_utf8_bytes().to_str()}:${key}"
		},
	)
	"${Str.join_with(pieces, "")}${
		match every {
			NoEvery => ""
			Every(outside) => if (outside) "o*" else "a*"
		}
	}"
}

key_kind : Core.Kind(Core.Key)
key_kind = {
	code: 4,
	decode: |payload, site| match payload {
		Ev(bytes) => read_key(bytes) ?? crash "contract: event payload does not match key kind at site ${show_path(site)}"
		_ => crash "contract: event payload does not match key kind at site ${show_path(site)}"
	},
}

## Validate all flags, UTF-8 fields and the exact end before exposing a key.
read_key : List(U8) -> Try(Core.Key, [InvalidKey])
read_key = |bytes| {
	flags = bytes.first() ? |_| InvalidKey
	if flags.bitwise_and(192) != 0 {
		return Err(InvalidKey)
	}
	(key, next) = boot_str(bytes, 1) ? |_| InvalidKey
	if key.is_empty() {
		return Err(InvalidKey)
	}
	(code, after) = boot_str(bytes, next) ? |_| InvalidKey
	heard = bytes.get(after) ? |_| InvalidKey
	if heard.bitwise_and(224) != 0 {
		return Err(InvalidKey)
	}
	(heard_key, end) = boot_str(bytes, after + 1) ? |_| InvalidKey
	if heard_key.is_empty() or end != bytes.len() {
		return Err(InvalidKey)
	}
	Ok({ key, code, ctrl: flags.bitwise_and(1) != 0, alt: flags.bitwise_and(2) != 0, shift: flags.bitwise_and(4) != 0, meta: flags.bitwise_and(8) != 0, repeat: flags.bitwise_and(16) != 0, composing: flags.bitwise_and(32) != 0, heard: Core.Chord.{ key: heard_key, ctrl: heard.bitwise_and(1) != 0, alt: heard.bitwise_and(2) != 0, shift: heard.bitwise_and(4) != 0, meta: heard.bitwise_and(8) != 0, primary: heard.bitwise_and(16) != 0 } })
}

## Validate a bounded pointer record before a handler observes any field.
## Browser geometry is rounded before encoding; the decoder never clamps it.
read_pointer : List(U8) -> Try(Core.Pointer, [InvalidPointer])
read_pointer = |bytes| match bytes {
	[a, b, c, d, kind_byte, button_byte, buttons_low, buttons_high, mods, primary_byte, at_byte, .. as rest] => {
		id = a.to_u32() + b.to_u32().shl_wrap(8) + c.to_u32().shl_wrap(16) + d.to_u32().shl_wrap(24)
		kind = match kind_byte {
			0 => Mouse
			1 => Pen
			2 => Touch
			3 => Other
			_ => return Err(InvalidPointer)
		}
		button = match button_byte {
			0 => None
			1 => Main
			2 => Middle
			3 => Secondary
			4 => Back
			5 => Forward
			encoded => Other(encoded - 1)
		}
		if mods > 15 or primary_byte > 1 {
			return Err(InvalidPointer)
		}
		at = match (at_byte, rest) {
			(0, []) => Outside
			(1, [x_low, x_high, y_low, y_high, .. as text]) => {
				x = x_low.to_u16() + x_high.to_u16().shl_wrap(8)
				y = y_low.to_u16() + y_high.to_u16().shl_wrap(8)
				if x > 10000 or y > 10000 {
					return Err(InvalidPointer)
				}
				(zone, end) = boot_str(text, 0) ? |_| InvalidPointer
				if zone.is_empty() or end != text.len() {
					return Err(InvalidPointer)
				}
				In({ zone, x, y })
			}
			_ => return Err(InvalidPointer)
		}
		Ok({
			id,
			kind,
			button,
			buttons: buttons_low.to_u16() + buttons_high.to_u16().shl_wrap(8),
			modifiers: { shift: mods.bitwise_and(1) != 0, ctrl: mods.bitwise_and(2) != 0, alt: mods.bitwise_and(4) != 0, meta: mods.bitwise_and(8) != 0 },
			primary: primary_byte == 1,
			at,
		})
	}
	_ => Err(InvalidPointer)
}

policy_bits : Core.Policy -> U32
policy_bits = |{ prevent, stop }| (if (prevent) 1.U32 else 0).bitwise_or(if (stop) 2 else 0)

## A codec probe constructs declarations without keeping or running app state.
protocol_handler : {} -> Core.HandlerOf(Core.Root({}), p)
protocol_handler = |_| { run: |context, _| (context, Sig.none) }

## Observe the policies the real attachment path would put on the wire.
protocol_policy : Core.Attr(ctx) -> U32
protocol_policy = |attribute| match attribute {
	On(declaration, _) => declaration.policies
	KeyOn(pair) => Box.unbox(pair).event.policies
	_ => crash "internal: protocol probe requires a listener"
}

## Read the lowered declaration the real constructor hands to mounting.
protocol_property_index : Core.Elem(Core.Root({})) -> U8
protocol_property_index = |elem| match elem {
	Element(_, attrs, _) => {
		attribute = attrs.find_first(
			|candidate| match candidate {
				Property(_, _) | PropertyV(_, _) => True
				_ => False
			},
		) ?? crash "internal: protocol probe requires a property"
		match attribute {
			Property(index, _) | PropertyV(index, _) => index
			_ => crash "internal: protocol probe found a property"
		}
	}
	_ => crash "internal: protocol probe requires an element"
}

attach_kind : Str, Core.Kind(p), U32, Core.HandlerOf(ctx, p) -> Attr(ctx)
attach_kind = |event, { code, decode }, policies, { run }| On(
	{ event, kind: code, policies },
	{ run: |env, payload, site| run(env, decode(payload, site)), echo: NoEcho },
)

## `Describe` is the probe's question ([Core.probe_tree]), a harness's and
## outside the reactive model: a site answers it by noting what it holds
## (`Core.Fact`) and asking its children. It is sent only to a copy of the
## tree that is then dropped, so a site hands back `noop` and never rebuilds
## its closure for it.
##
## `Asks(hit)` goes before an answer that shares its turn, when the answer
## before it wrote `hit`, which some site acts on. It refreshes nothing. Each
## site it reaches compares what it acts on with what it last saw, and notes in
## the turn when they differ ([Answers]): the refresh then comes before the
## next answer fires.
## Many answers write a value that is already there, such as an outbox they
## empty, and those go on sharing.
Msg := [Fire(List(U32), U64, U32, Payload), Changed(Sig.Pass), Asks(Sig.Mask), Dispose(Bool), Describe]

## Fire always hands the (possibly transformed) environment back up with
## the exact set of layers it wrote that no site below has settled yet
## (`Sig.none` when nothing was written).
Out(ctx) := [Done, Pending(ctx, Sig.Wrote), Orphaned(List(Orphan(ctx)))]

## An admitted request whose issuing site was disposed (design.md,
## "Disposal and reparenting"): it survives and reparents to the
## nearest surviving ancestor site. `run` applies its reaction in that
## ancestor's current environment: writes to states that were retired
## with the disposed scope land in a snapshot that is discarded (`skipped`
## counts them), writes to surviving states commit, and
## the write set names only surviving layers.
Orphan(ctx) : { id : U64, run : Answering(ctx) }

Answering(ctx) := [Answering((ctx, EffectInput -> Answered(ctx)))]

## What an orphan's reaction did: the environment after it, what it wrote, how many
## of its writes went to a state that has gone, and what it posted to an outbox
## that has gone. The site that adopted the orphan sends those posts, and their
## requests are orphans that it adopts too.
Answered(ctx) : { env : ctx, wrote : Sig.Wrote, skipped : U64, late : List(Late(ctx)) }

Late(ctx) : { outbox : U64, requests : List({ held : HeldRequest, run : Answering(ctx) }) }

answer_run : Answering(ctx), ctx, EffectInput -> Answered(ctx)
answer_run = |answering, env, input| match answering {
	Answering(run) => run(env, input)
}

## An answer that writes to nothing but its environment.
plain_answer : (ctx, EffectInput -> (ctx, Sig.Wrote)) -> Answering(ctx)
plain_answer = |run| Answering(
	|env, input| {
		(next, wrote) = run(env, input)
		{ env: next, wrote, skipped: 0, late: [] }
	},
)

## The orphans that one site has adopted, by id. An orphan is two words, so
## each is in a box (see `IdIndex`).
Adopted(ctx) : IdIndex.IdIndex(Box(Orphan(ctx)))

no_orphans : () -> Adopted(ctx)
no_orphans = || IdIndex.IdIndex.empty()

## Take over the requests of a scope that the site disposed.
adopts : Adopted(ctx), List(Orphan(ctx)) -> Adopted(ctx)
adopts = |adopted, orphans| adopted.add_all(orphans.map(|orphan| { key: orphan.id, value: Box.box(orphan) }))

## The orphans of a site that is itself disposed, by id.
orphans_in : Adopted(ctx) -> List(Orphan(ctx))
orphans_in = |adopted| adopted.values().map(Box.unbox)

orphans_of : Out(ctx) -> List(Orphan(ctx))
orphans_of = |out| match out {
	Orphaned(l) => l
	_ => []
}

## A site instance. `Spare` keeps the place of a child while that is called
## (`vacant`). Its list is always empty: it is there for the compiler (see `call`).
Inst(ctx) := [Inst((ctx, Msg, Tx -> (Inst(ctx), Out(ctx), Tx))), Spare(List(Inst(ctx)))]

## The site tree, the store and the turn of a [Core.App], behind its opaque
## name (see [Core.App] for why the body is a type of its own). The store
## stays in the box that the sites read it from, so that no field is a bare
## value of the open type `st`.
## TODO compiler: hold the plain store once this is fixed (design.md, compiler
## limitations: "Boxy keeps the fields of a record with an open type shared").
AppBody(st) := { root : Inst(Root(st)), store : Root(st), tx : Tx, programs : Catalogue }

## The site tree and the turn of a [Core.Sites], behind its opaque name.
SitesBody(st) := { root : Inst(Root(st)), tx : Tx, programs : Catalogue }

## A node's route: a static node's block path, or a row element's site
## and slot (resolved through the site's current path).
Route := [NoRoute, Route(List(U32), U32), RowOf(U32, U32)]

## A shown control's address on its owner: either a plain `PROP` or a row template hole.
ShownTarget : [PlainProp, RowHole(U16)]

## Changed shown addresses are consumed only by rows on the active call path.
ShownChange : [SetShown({ node : U32, target : ShownTarget, property : U8, value : Str }), DropShown(U32)]

Tx : {
	cmds : List(U8),
	next : U32,
	free : List(U32),
	routes : List(Route),
	work : Work,
	paths : List(List(U32)),
	site_free : List(U32),
	# `echo` is where the turn's edit was echoed, until its pass has settled
	# it: at a hole of a block, or in a row, whose site keeps the place.
	observations : { echo : [NoEcho, InBlock(U64), InRow], shown : List(ShownChange), shown_nodes : Dict(U32, {}) },
	fx : Fx,
	probe : Probe,
}

## Every kind of site a page mounts answers the probe's question as itself:
## a page with one of each is described with each kind, so a new kind cannot
## be mounted without a description. (`Plain`, a block site of its own, is
## not mounted by any element today.) Both kinds of view are `View` sites,
## and each describes its drawn rows.
expect {
	start = OrderedTable.from_list([{ key: 2.U64, row: "b" }, { key: 3, row: "c" }])?
	store = Core.store_of({}, { todos: Core.table(Table.from_list([{ key: 1.U64, row: "a" }])?), steps: Core.ordered_table_of(start, |t| t, |t| t) }.Cells)
	todos = store.cells().todos
	steps = store.cells().steps
	plan = |_| { keep: |_, _| Bool.True, sort: |k, _| k }
	view = Core.element(
		"main",
		[],
		[
			Core.state(
				0.U64,
				|st| Core.derive(
					st.signal(),
					|d| Core.element(
						"div",
						[],
						[
							Core.when(d.map(|x| x == 0), || Core.text("y"), || Core.text("n")),
							Core.switch(d, [0, 1], |_| Core.text("s")),
							Core.remount_on(d, || Core.text("r")),
							Core.placeholder(Core.const(False), Core.text("p"), || Core.text("q")),
							Core.each(Core.const(Core.Rows.distinct(["a"], |k| k)), |_| Core.element("p", [], [])),
							Core.resource(d, { init: 0.U64, pending: |_, a| a, plan: |_| [], resolve: |s, _, _| s }, |r| Core.text_s(r.map(|x| x.to_str()))),
							Core.watch(d, |_| [test_ask(OneShot)], Core.ignore({})),
							Core.watch_latest(d, |_| [test_ask(OneShot)], Core.ignore({})),
							Core.cleanup("probe"),
							Core.guard_leave(Core.const(False)),
						],
					),
				),
			),
			Core.table_view(todos, { query: Core.const({}), plan, window: Core.const({ start: 0, count: 10 }) }, |_, _| Core.element("p", [], [])),
			Core.ordered_view(steps, { window: Core.const({ start: 0, count: 10 }) }, |_, _| Core.element("p", [], [])),
		],
	)
	facts = Core.probe_tree(Core.mount_store(32, store.initial(), view))
	kinds = facts.keep_oks(
		|fact| match fact {
			AtSite({ kind, .. }) => Ok(kind)
			_ => Err(Other)
		},
	)
	rows = facts.keep_oks(
		|fact| match fact {
			RowAt({ key, .. }) => Ok(key)
			_ => Err(Other)
		},
	)
	[Root, State, Derive, Resource, When, Switch, Remount, Placeholder, Each, View, Effect, Latest, Cleanup, Guard].all(|kind| kinds.contains(kind))
		and kinds.keep_if(|kind| kind == View).len() == 2
		and rows == ["a", "1", "2", "3"]
}

## A harness's probe ([Core.probe_start]): `Quiet` in every instance a host
## runs, so a note costs one test of this tag and never allocates;
## `Recording` keeps the facts noted since the harness last took them.
## Nothing in the engine reads a fact back: the probe is written to and
## never decides anything (design.md, "The probe").
Probe : [Quiet, Recording(List(Core.Fact))]

## Note one fact if a harness is recording. An event fact is built from
## scalars the call site already holds, so building it allocates nothing.
## The turn's record is taken apart only to add a fact.
probe_note : Tx, Core.Fact -> Tx
probe_note = |tx, fact| match tx.probe {
	Quiet => tx
	Recording(_) => add_fact(tx, fact)
}

add_fact : Tx, Core.Fact -> Tx
add_fact = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, fact| match probe {
	Quiet => { cmds, next, free, routes, work, paths, site_free, observations, fx, probe: Quiet }
	Recording(facts) => { cmds, next, free, routes, work, paths, site_free, observations, fx, probe: Recording(facts.append(fact)) }
}

## Whether a harness is recording: a fact that costs work to build (a
## static read mask, a text) is built only then. A test of the tag, not a
## closure, so a quiet instance allocates nothing for it.
recording : Tx -> Bool
recording = |tx| match tx.probe {
	Quiet => False
	Recording(_) => True
}

## Whether a layer's site still waits for a pass.
is_waiting : [Settled, Waiting] -> Bool
is_waiting = |waits| match waits {
	Waiting => True
	Settled => False
}

## The text a hole last emitted, for `HoleHeld`.
last_text : [Absent, Present(Str)] -> Str
last_text = |last| match last {
	Absent => ""
	Present(text) => text
}

## The ids a list of orphans holds, for `Adopted`.
orphan_ids : List(Orphan(ctx)) -> List(U64)
orphan_ids = |orphans| orphans.map(|orphan| orphan.id)

## A block's answer to `Describe`: what it reports above it, its holes and
## nodes as they are stored, then each child, opened with the reads the
## block tests a pass against.
describe_block : Block(ctx), ctx, Tx -> Tx
describe_block = |{ holes, handlers: _, children, child_facts, nodes, tops: _, reads, readers: _ }, env, tx| {
	var $tx = probe_note(probe_note(tx, BlockReads(reads)), NodesHeld(nodes))
	for hole in holes {
		$tx = probe_note($tx, HoleHeld({ node: hole.node, mask: hole.mask, dirty: hole.dirty, last: last_text(hole.last) }))
	}
	var $ks = children
	var $j = 0.U64
	while $j < $ks.len() {
		{ list, prev } = $ks.replace($j, vacant({})) ?? crash "internal: Core.describe_block: child"
		(_, _, t1) = call(prev, env, Describe, probe_note($tx, ChildAt({ index: $j, reads: child_facts.get($j).map_ok(|child| child.reads) ?? Sig.empty })))
		$tx = probe_note(t1, Close)
		$ks = list
		$j = $j + 1
	}
	$tx
}

## Work counters (design.md, "Work assertions"): one `Work` record in the
## turn accumulator, cumulative over the instance. Indices 1-18
## count the commands emitted, by opcode (`MOVE` is a row moved, and 1 is an
## `INST` that creates a row); the named indices below count engine work.
w_set_value : U64
w_set_value = 19

w_set_checked : U64
w_set_checked = 20

w_evals : U64
w_evals = 21

w_rows_removed : U64
w_rows_removed = 22

w_rows_reused : U64
w_rows_reused = 23

w_rows_updated : U64
w_rows_updated = 24

w_scopes_created : U64
w_scopes_created = 25

w_scopes_disposed : U64
w_scopes_disposed = 26

w_dirty_roots : U64
w_dirty_roots = 27

w_key_hashes : U64
w_key_hashes = 28

w_key_compares : U64
w_key_compares = 29

w_turns : U64
w_turns = 30

w_cleanups : U64
w_cleanups = 31

## The number of work counters (index 0 is unused).
w_count : U64
w_count = 32

## The effect counters follow the work counters in the work record, at
## indices 32-39 (design.md, Appendix B): issued, delivered, stale, refused,
## cancelled, reparented, skipped, and the live ids (a gauge, not a count).
## They are read from the effect table when the record is written, so the
## accumulator keeps no second copy.
fx_counters : App(st) -> List(U64)
fx_counters = |Core.App.(AppBody.({ tx, .. }))| {
	{ counts, live, .. } = tx.fx.life
	[counts.issued, counts.delivered, counts.stale, counts.refused, counts.cancelled, counts.reparented, counts.skipped, live.len()]
}

## Fire-and-forget platform service commands (opcode 33).
w_service_commands : U64
w_service_commands = 40

## Readers a pass went over to find the ones a write reaches, those tested by
## their mask and those put in order from an index (design.md, "Work
## assertions"). Each loop adds its readers once, after it.
w_readers_tested : U64
w_readers_tested = 57

## Branches of a row filled in from their template. A row is an `INST` too, so
## the two counters add up to the `INST` commands.
w_branches_filled : U64
w_branches_filled = 58

## The number of counters in the work record: the work counters, the eight
## effect counters, platform service commands (40), property commands (41–42), and
## released registrations (43), live observations (44), marked batches (45),
## guard commands (46), accepted transfer progress turns (47), comments (48),
## startup and opportunity commands (49–56), readers tested (57), branches
## filled in (58), requests that waited (59) or were dropped while they waited
## (60), and those that wait now (61).
w_record_count : U64
w_record_count = w_count + 30

## The work counters as plain fields (`c01` is counter 1): bumping one
## updates a value in the accumulator and never allocates, so counting
## cannot cost an allocation or a copy on any path.
Work : { c01 : U64, c02 : U64, c03 : U64, c04 : U64, c05 : U64, c06 : U64, c07 : U64, c08 : U64, c09 : U64, c10 : U64, c11 : U64, c12 : U64, c13 : U64, c14 : U64, c15 : U64, c16 : U64, c17 : U64, c18 : U64, c19 : U64, c20 : U64, c21 : U64, c22 : U64, c23 : U64, c24 : U64, c25 : U64, c26 : U64, c27 : U64, c28 : U64, c29 : U64, c30 : U64, c31 : U64, c40 : U64, c41 : U64, c42 : U64, c43 : U64, c45 : U64, c46 : U64, c47 : U64, c48 : U64, c49 : U64, c50 : U64, c51 : U64, c52 : U64, c53 : U64, c54 : U64, c55 : U64, c56 : U64, c57 : U64, c58 : U64 }

work_zero : Work
work_zero = { c01: 0, c02: 0, c03: 0, c04: 0, c05: 0, c06: 0, c07: 0, c08: 0, c09: 0, c10: 0, c11: 0, c12: 0, c13: 0, c14: 0, c15: 0, c16: 0, c17: 0, c18: 0, c19: 0, c20: 0, c21: 0, c22: 0, c23: 0, c24: 0, c25: 0, c26: 0, c27: 0, c28: 0, c29: 0, c30: 0, c31: 0, c40: 0, c41: 0, c42: 0, c43: 0, c45: 0, c46: 0, c47: 0, c48: 0, c49: 0, c50: 0, c51: 0, c52: 0, c53: 0, c54: 0, c55: 0, c56: 0, c57: 0, c58: 0 }

## Add `n` to counter `i`; counter 0 (and any index past the last) is the
## unused sink.
add_work : Work, U64, U64 -> Work
add_work = |w, i, n| match i {
	1 => { ..w, c01: w.c01 + n }
	2 => { ..w, c02: w.c02 + n }
	3 => { ..w, c03: w.c03 + n }
	4 => { ..w, c04: w.c04 + n }
	5 => { ..w, c05: w.c05 + n }
	6 => { ..w, c06: w.c06 + n }
	7 => { ..w, c07: w.c07 + n }
	8 => { ..w, c08: w.c08 + n }
	9 => { ..w, c09: w.c09 + n }
	10 => { ..w, c10: w.c10 + n }
	11 => { ..w, c11: w.c11 + n }
	12 => { ..w, c12: w.c12 + n }
	13 => { ..w, c13: w.c13 + n }
	14 => { ..w, c14: w.c14 + n }
	15 => { ..w, c15: w.c15 + n }
	16 => { ..w, c16: w.c16 + n }
	17 => { ..w, c17: w.c17 + n }
	18 => { ..w, c18: w.c18 + n }
	19 => { ..w, c19: w.c19 + n }
	20 => { ..w, c20: w.c20 + n }
	21 => { ..w, c21: w.c21 + n }
	22 => { ..w, c22: w.c22 + n }
	23 => { ..w, c23: w.c23 + n }
	24 => { ..w, c24: w.c24 + n }
	25 => { ..w, c25: w.c25 + n }
	26 => { ..w, c26: w.c26 + n }
	27 => { ..w, c27: w.c27 + n }
	28 => { ..w, c28: w.c28 + n }
	29 => { ..w, c29: w.c29 + n }
	30 => { ..w, c30: w.c30 + n }
	31 => { ..w, c31: w.c31 + n }
	40 => { ..w, c40: w.c40 + n }
	41 => { ..w, c41: w.c41 + n }
	42 => { ..w, c42: w.c42 + n }
	43 => { ..w, c43: w.c43 + n }
	45 => { ..w, c45: w.c45 + n }
	46 => { ..w, c46: w.c46 + n }
	47 => { ..w, c47: w.c47 + n }
	48 => { ..w, c48: w.c48 + n }
	49 => { ..w, c49: w.c49 + n }
	50 => { ..w, c50: w.c50 + n }
	51 => { ..w, c51: w.c51 + n }
	52 => { ..w, c52: w.c52 + n }
	53 => { ..w, c53: w.c53 + n }
	54 => { ..w, c54: w.c54 + n }
	55 => { ..w, c55: w.c55 + n }
	56 => { ..w, c56: w.c56 + n }
	57 => { ..w, c57: w.c57 + n }
	58 => { ..w, c58: w.c58 + n }
	_ => w
}

## Counter `i` (0 for the unused index 0).
work_get : Work, U64 -> U64
work_get = |w, i| match i {
	1 => w.c01
	2 => w.c02
	3 => w.c03
	4 => w.c04
	5 => w.c05
	6 => w.c06
	7 => w.c07
	8 => w.c08
	9 => w.c09
	10 => w.c10
	11 => w.c11
	12 => w.c12
	13 => w.c13
	14 => w.c14
	15 => w.c15
	16 => w.c16
	17 => w.c17
	18 => w.c18
	19 => w.c19
	20 => w.c20
	21 => w.c21
	22 => w.c22
	23 => w.c23
	24 => w.c24
	25 => w.c25
	26 => w.c26
	27 => w.c27
	28 => w.c28
	29 => w.c29
	30 => w.c30
	31 => w.c31
	40 => w.c40
	41 => w.c41
	42 => w.c42
	43 => w.c43
	45 => w.c45
	46 => w.c46
	47 => w.c47
	48 => w.c48
	49 => w.c49
	50 => w.c50
	51 => w.c51
	52 => w.c52
	53 => w.c53
	54 => w.c54
	55 => w.c55
	56 => w.c56
	57 => w.c57
	58 => w.c58
	_ => 0
}

## A `Part` is one of several attributes that follow one reading, and takes the
## value at its place in what `read` gives. The parts of one reading are next to
## each other.
Hole(ctx) : { node : U32, mask : Sig.Mask, attr : [NoAttribute, Attribute(Web.AttrName)], reference : [NotReference, Reference(List(U32), Bool)], property : U8, part : [Whole, Part(U8)], read : (ctx -> Reading), last : [Absent, Present(Str)], dirty : Bool }

Block(ctx) : {
	holes : List(Hole(ctx)),
	handlers : List(RoutedHandler(ctx)),
	children : List(Inst(ctx)),
	# Of each child, what its subtree reads, and whether its nodes are
	# among the block's top ones.
	child_facts : List({ reads : Sig.Mask, top : Bool }),
	nodes : List(U32),
	tops : List(U32),
	reads : Sig.Mask,
	# Where the block's readers are, its holes first and then its children:
	# made once when the block has mounted (`with_readers`).
	readers : Readers,
}

## ------------------------------------------------------------------
## Attribute holes share the ordinary hole observation cache. Non-attribute
## readers always produce `Present`; absence has meaning only for attributes.
observed_text : [Absent, Present(Str)] -> Str
observed_text = |observation| match observation {
	Present(text) => text
	Absent => crash "internal: absence in a non-attribute hole"
}

## Command encoding.
put_u16 : List(U8), U16 -> List(U8)
put_u16 = |buf, v| buf.append(v.to_u8_wrap()).append(v.shr_zf_wrap(8).to_u8_wrap())

put_u32 : List(U8), U32 -> List(U8)
put_u32 = |buf, v| buf.append(v.to_u8_wrap()).append(v.shr_zf_wrap(8).to_u8_wrap()).append(v.shr_zf_wrap(16).to_u8_wrap()).append(v.shr_zf_wrap(24).to_u8_wrap())

put_u64 : List(U8), U64 -> List(U8)
put_u64 = |buf, v| put_u32(put_u32(buf, v.to_u32_wrap()), v.shr_zf_wrap(32).to_u32_wrap())

put_str : List(U8), Str -> List(U8)
put_str = |buf, s| Text.append(put_u32(buf, s.count_utf8_bytes().to_u32_wrap()), s)

## Presence is explicit on the wire, so empty text never encodes removal.
put_presence : List(U8), [Absent, Present(Str)] -> List(U8)
put_presence = |bytes, presence| match presence {
	Absent => bytes.append(0)
	Present(text) => put_str(bytes.append(1), text)
}

## Append one command: its opcode, then the operands `write` adds. The
## opcode is counted in the work counters; property commands use the
## dedicated PROP and HPROP slots (design.md, "Work assertions").
emit_op : Tx, U8, (List(U8) -> List(U8)) -> Tx
emit_op = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, op, write| { cmds: write(cmds.append(op)), next, free, routes, work: add_work(work, if (op == 21) 41 else if (op == 22) 42 else if (op == 23) 43 else if (op == 25) 46 else if (op == 26) 48 else if (op >= 28 and op <= 31) op.to_u64() + 21 else if (op >= 34) 0 else op.to_u64(), 1), paths, site_free, observations, fx, probe }

## The commands that an element, an attribute, a text node and a listener are made of.
## TODO compiler: go through `emit_op` once `fuzz/mount-cost` passes in every
## lowering ("Boxy allocates a function given to a generic function" in
## design.md's compiler limitations).
emit_element : Tx, { id : U32, parent : U32, at : U32 }, Web.Tag, U8 -> Tx
emit_element = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, { id, parent, at }, tag, container| { cmds: put_element_name(put_u32(put_u32(put_u32(cmds.append(8), id), parent), at), tag).append(container), next, free, routes, work: add_work(work, 8, 1), paths, site_free, observations, fx, probe }

emit_attribute : Tx, U32, Web.AttrName, [Absent, Present(Str)] -> Tx
emit_attribute = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, id, name, value| { cmds: put_presence(put_attribute_name(put_u32(cmds.append(9), id), name), value), next, free, routes, work: add_work(work, 9, 1), paths, site_free, observations, fx, probe }

emit_text : Tx, { id : U32, parent : U32, at : U32 }, Str -> Tx
emit_text = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, { id, parent, at }, value| { cmds: put_str(put_u32(put_u32(put_u32(cmds.append(10), id), parent), at), value), next, free, routes, work: add_work(work, 10, 1), paths, site_free, observations, fx, probe }

emit_listener : Tx, { id : U32, handler : U32 }, EventDecl -> Tx
emit_listener = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, { id, handler }, { event, kind, policies, .. }| { cmds: put_u32(put_str(put_u32(put_u32(cmds.append(11), id), handler), event).append(kind), policies), next, free, routes, work: add_work(work, 11, 1), paths, site_free, observations, fx, probe }

## Add `n` to work counter `i`.
bump : Tx, U64, U64 -> Tx
bump = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, i, n| { cmds, next, free, routes, work: add_work(work, i, n), paths, site_free, observations, fx, probe }

## One evaluation of an app closure (a hole, a condition, a list read, a
## `derive` input, a prop read, an effect site's watched value).
count_evals : Tx, U64 -> Tx
count_evals = |tx, n| bump(tx, w_evals, n)

## What a site reads to answer `Asks` is an evaluation like any other.
count_asked : Tx, Bool -> Tx
count_asked = |tx, reads| if (reads) count_evals(tx, 1) else tx

## A property's allowed elements, claimed attribute and work counter live
## beside its index. A later row extends this table, never attribute parsing.
property_row : U8 -> { name : Str, elements : List(Str), counter : U64 }
property_row = |index| match index {
	1 => { name: "value", elements: ["input", "textarea", "select", "option"], counter: w_set_value }
	2 => { name: "checked", elements: ["input"], counter: w_set_checked }
	3 => { name: "pointer_zone", elements: [], counter: 0 }
	4 => { name: "keymap_down", elements: [], counter: 0 }
	5 => { name: "keymap_up", elements: [], counter: 0 }
	6 => { name: "shown", elements: ["dialog"], counter: 0 }
	7 => { name: "popover_shown", elements: [], counter: 0 }
	8 => { name: "inner_html", elements: [], counter: 0 }
	_ => crash "internal: unknown property row ${index.to_str()}"
}

## Whether the property of row `index` stands for this attribute on the element.
property_claims : U8, Web.Tag, Web.AttrName -> Bool
property_claims = |index, element, attribute| {
	row = property_row(index)
	ordinary_attribute_is(attribute, row.name) and row.elements.contains(element.local())
}

## Only control properties have a dedicated counter; every property command
## is counted once by its opcode independently of this optional measure.
count_property : Tx, U8 -> Tx
count_property = |tx, index| {
	counter = property_row(index).counter
	if (counter == 0) tx else bump(tx, counter, 1)
}

## Allocate a static node id, reusing a freed one first.
alloc_id : Tx -> (U32, Tx)
alloc_id = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }| {
	match free.last() {
		Ok(id) => (id, { cmds, next, free: free.drop_last(1), routes, work, paths, site_free, observations, fx, probe })
		Err(_) => {
			if next >= 4294967294 {
				crash "resource_limit: node ids exhausted (4294967294 live nodes)"
			}
			(next, { cmds, next: next + 1, free, routes, work, paths, site_free, observations, fx, probe })
		}
	}
}

## The node has one more size or seen observation, to release with it. The owner
## is the element's id in a block, or the row root for one in a static template.
observe_node : Tx, U32 -> Tx
observe_node = |tx, owner| with_fx(
	tx,
	|fx| with_registrations(
		fx,
		|{ owners, live }| {
			owners: owners.update(owner, |prior| Ok((prior ?? 0) + 1)),
			live: live + 1,
		},
	),
)

## The node has a document key handler, to release with it.
hear_document_keys : Tx, U32 -> Tx
hear_document_keys = |tx, owner| with_fx(
	tx,
	|fx| with_registrations(
		fx,
		|{ owners, live }| {
			owners: owners.update(owner, |prior| Ok(prior ?? 0)),
			live,
		},
	),
)

## Release only this owner's registrations before any ancestor is detached.
## The index by owner keeps disposal proportional to its own scope.
release_node : Tx, U32 -> Tx
release_node = |tx, owner| match tx.fx.registered.owners.get(owner) {
	Err(_) => tx
	Ok(count) => with_fx(
		emit_op(tx, 23, |commands| put_u32(commands, owner)),
		|fx| with_registrations(fx, |{ owners, live }| { owners: drop_owner(owners, owner), live: live - count }),
	)
}

## Forget an owner in place, as `drop_slot` forgets a row's slot.
drop_owner : Dict(U32, U64), U32 -> Dict(U32, U64)
drop_owner = |owners, owner| owners.update(owner, |_| Err(Missing))

## Move the registration index out before modifying it, leaving no second
## holder in Fx that would make each change of a node copy the index.
with_registrations : Fx, (Registrations -> Registrations) -> Fx
with_registrations = |{ life, budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch, answers }, change| {
	{ life, budget, registered: change(registered), refs, focus, ref_pos, cleanups, guard, startup, batch, answers }
}

## Release a static node id and its route.
free_id : Tx, U32 -> Tx
free_id = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, id| {
	# Within the routes, `set` cannot fail (see `set_row_route`).
	routes2 = if (id.to_u64() < routes.len()) routes.set(id.to_u64(), NoRoute) ?? crash "internal: route" else routes
	fx2 = if ((fx.ref_pos.get(id.to_u64()) ?? []).is_empty()) fx else drop_ref(fx, id)
	# Only nodes with live shown dialog/popover state need a DropShown entry;
	# normal disposal otherwise allocates and retains a per-node shown log.
	observations2 = if observations.shown_nodes.contains(id) {
		{ echo: observations.echo, shown: observations.shown.append(DropShown(id)), shown_nodes: drop_shown_node(observations.shown_nodes, id) }
	} else {
		observations
	}
	{ cmds, next, free: free.append(id), routes: routes2, work, paths, site_free, observations: observations2, fx: fx2, probe }
}

## Drop a node id from `shown_nodes` via `Dict.update` (roc-lang/roc#13087).
drop_shown_node : Dict(U32, {}), U32 -> Dict(U32, {})
drop_shown_node = |nodes, id| nodes.update(id, |_| Err(Missing))

## Register a name with its node and construction site. The end-of-turn
## check permits a departing and an entering element to share a name while
## reconciliation is in progress. Empty names never enter either index.
add_ref : Fx, { name : Str, node : U32, path : List(U32), value_control : Bool } -> Fx
add_ref = |fx, { name, node, path, value_control }| if (name.is_empty()) fx else with_refs(
	fx,
	|refs, ref_pos, focus| {
		var $positions = ref_pos
		while $positions.len() <= node.to_u64() {
			$positions = $positions.append([])
		}
		live = refs.get(name) ?? []
		(refs.insert(name, live.append({ node, path, value_control })), $positions.set(node.to_u64(), ($positions.get(node.to_u64()) ?? []).append({ name, path })) ?? crash "internal: reference index", focus.append(CheckRef(name)))
	},
)

## Remove only this node's claim to its name. The reverse index makes node
## disposal one lookup; in a valid program the name's live list has one node.
drop_ref : Fx, U32 -> Fx
drop_ref = |fx, node| with_refs(
	fx,
	|refs, ref_pos, focus| {
		names = ref_pos.get(node.to_u64()) ?? []
		remaining = names.fold(
			refs,
			|index, owned| {
				live = (index.get(owned.name) ?? []).keep_if(|claim| claim.node != node)
				if (live.is_empty()) index.remove(owned.name) else index.insert(owned.name, live)
			},
		)
		(remaining, if (names.is_empty()) ref_pos else ref_pos.set(node.to_u64(), []) ?? crash "internal: reference index", focus)
	},
)

## A rename releases just this hole's previous name. Other references on
## the same element keep their addresses until they change or it is disposed.
drop_name : Fx, { node : U32, name : Str, path : List(U32) } -> Fx
drop_name = |fx, { node, name, path }| if (name.is_empty()) fx else with_refs(
	fx,
	|refs, ref_pos, focus| {
		live = (refs.get(name) ?? []).keep_if(|claim| claim.node != node or claim.path != path)
		names = (ref_pos.get(node.to_u64()) ?? []).keep_if(|prior| prior.path != path)
		(if (live.is_empty()) refs.remove(name) else refs.insert(name, live), ref_pos.set(node.to_u64(), names) ?? crash "internal: reference index", focus)
	},
)

## Move the reference indexes and pending checks out of the accumulator so
## updates retain one holder for each map, list and reverse-index column.
with_refs : Fx, (RefMap, List(List(RefOwned)), List(TurnEnd) -> (RefMap, List(List(RefOwned)), List(TurnEnd))) -> Fx
with_refs = |{ life, budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch, answers }, change| {
	(names, positions, checks) = change(refs, ref_pos, focus)
	{ life, budget, registered, refs: names, focus: checks, ref_pos: positions, cleanups, guard, startup, batch, answers }
}

set_route : Tx, U32, List(U32), U32 -> Tx
set_route = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, id, path, handler| {
	var $r = routes
	while $r.len() <= id.to_u64() {
		$r = $r.append(NoRoute)
	}
	# As in `set_row_route`: `set` cannot fail here, and a fallback naming
	# `$r` made every handler mounted under Boxy copy every route.
	{ cmds, next, free, routes: $r.set(id.to_u64(), Route(path, handler)) ?? crash "internal: route", work, paths, site_free, observations, fx, probe }
}

set_row_route : Tx, U32, U32, U32 -> Tx
set_row_route = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, id, site, slot| {
	var $r = routes
	while $r.len() <= id.to_u64() {
		$r = $r.append(NoRoute)
	}
	# The loop above makes `id` an index of `$r`, so `set` cannot fail. A
	# fallback naming `$r` keeps it live across `set`, which must then copy
	# every route; only a specialized build, which sees through the call,
	# avoided that, and under Boxy (`--specialize=no`) each row a site
	# placed copied the routes, so a mount was quadratic.
	{ cmds, next, free, routes: $r.set(id.to_u64(), RowOf(site, slot)) ?? crash "internal: row route", work, paths, site_free, observations, fx, probe }
}

## Allocate an each-site id (template id).
alloc_site : Tx, List(U32) -> (U32, Tx)
alloc_site = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, path| {
	match site_free.last() {
		Ok(s) => (s, { cmds, next, free, routes, work, paths: paths.set(s.to_u64(), path) ?? crash "internal: Core.alloc_site: site", site_free: site_free.drop_last(1), observations, fx, probe })
		Err(_) => {
			s = paths.len().to_u32_wrap()
			(s, { cmds, next, free, routes, work, paths: paths.append(path), site_free, observations, fx, probe })
		}
	}
}

free_site : Tx, U32 -> Tx
free_site = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, s| {
	# The site was allocated, so `set` cannot fail (see `set_row_route`).
	{ cmds, next, free, routes, work, paths: paths.set(s.to_u64(), []) ?? crash "internal: site path", site_free: site_free.append(s), observations, fx, probe }
}

## ------------------------------------------------------------------
## Blocks: the static content of one non-each site, flattened at mount.
empty_block : {} -> Block(ctx)
empty_block = |_| { holes: [], handlers: [], children: [], child_facts: [], nodes: [], tops: [], reads: Sig.empty, readers: Readers.each }

## ApplyValue can land only a value the renderer actually declared. The
## capability is retained with a reference, never a copy of the control's text.
declares_value : List(Attr(ctx)) -> Bool
declares_value = |attrs| attrs.any(
	|attribute| match attribute {
		Property(1, _) | PropertyV(1, _) => Bool.True
		_ => Bool.False
	},
)

## Initial binding needs one writer per expanded attribute, including a fixed
## and a signal writer. Prefixes do not distinguish DOM attribute identity.
## Check fresh cold construction too, before model projection can collapse
## two writes into the last value and conceal the invalid description.
initial_attribute_problem : Web.Tag, List(Core.Attr(ctx)) -> Str
initial_attribute_problem = |tag, attrs| {
	var $seen = Dict.empty()
	for attribute in attrs {
		match attribute {
			Static(name, _) | Dyn(name, _) | Part(name, _) => {
				effective = resolve_attribute(name, tag)
				key = (namespace_uri(effective.namespace()), effective.local())
				if $seen.contains(key) {
					return "deterministic startup has two writers for expanded attribute ${Str.inspect(name.text())}"
				}
				$seen = $seen.insert(key, {})
			}
			_ => {}
		}
	}
	""
}

## A retained frame cannot execute authored code, upgrade custom elements,
## clone selected content, change details-group attributes through native
## exclusivity, create a declarative shadow root, or contain an opaque HTML
## region before binding. Fresh construction after the barrier is
## ordinary DOM construction; deferred bodies therefore need no special mode.
cold_element_problem : Web.Tag, List(Core.Attr(ctx)) -> Str
cold_element_problem = |tag, attrs| {
	namespace = match tag.namespace() {
		Explicit(value) => namespace_uri(value)
		Inherit => crash "internal: unresolved cold element"
	}
	html = namespace == "http://www.w3.org/1999/xhtml"
	if html and tag.local().contains("-") {
		return "annotated startup refuses a custom HTML element; defer it or use plain mounting"
	}
	if tag.local() == "script" and ["http://www.w3.org/1999/xhtml", "http://www.w3.org/2000/svg"].contains(namespace) {
		return "annotated startup refuses script content; defer it or use plain mounting"
	}
	if html and tag.local() == "selectedcontent" {
		return "annotated startup refuses selectedcontent browser-owned cloning; defer the control or use plain mounting"
	}
	for attribute in attrs {
		match attribute {
			Static(name, _) | Dyn(name, _) | Part(name, _) => {
				effective = resolve_attribute(name, tag)
				if effective.namespace() == None and effective.prefix() == Unprefixed {
					if Spelling.ascii_lower(effective.local()).starts_with("on") {
						return "annotated startup refuses an inline handler attribute"
					}
					if html and tag.local() == "details" and effective.local() == "name" {
						return "annotated startup refuses named details groups whose native exclusivity changes authored attributes; defer the group or use plain mounting"
					}
					if html and effective.local() == "is" {
						return "annotated startup refuses custom-element upgrade via is"
					}
					if html and tag.local() == "template" and effective.local() == "shadowrootmode" {
						return "annotated startup refuses declarative shadow-root construction; defer it or use plain mounting"
					}
				}
			}
			Property(8, _) | PropertyV(8, _) => return "annotated startup refuses opaque HTML content; defer it or use plain mounting"
			_ => {}
		}
	}
	""
}

## The first event that two of an element's attributes both handle, if any.
## The runtime keeps one listener per event and element, so a second
## handler would be silently dropped: binding it is a contract error
## instead (`check_element_attrs`).
twice_handled : List(Attr(ctx)) -> Try(Str, [Distinct])
twice_handled = |attrs| {
	var $seen = []
	for a in attrs {
		match a {
			On(ev, _) => {
				if $seen.contains(ev.event) {
					return Ok(ev.event)
				}
				$seen = $seen.append(ev.event)
			}
			_ => {}
		}
	}
	Err(Distinct)
}

## Bound a diagnostic label by UTF-8 bytes without splitting a scalar. This
## runs only after a contract has failed, never while a valid element mounts.
bounded_element_hint : Str -> Str
bounded_element_hint = |text| {
	var $bytes = text.to_utf8().take_first(64)
	while Bool.True {
		match Str.from_utf8($bytes) {
			Ok(value) => return value
			Err(_) => {
				$bytes = $bytes.drop_last(1)
			}
		}
	}
}

## Find authored static text without evaluating a signal or entering a site.
## A failed element may name its first static descendant, even below wrappers.
first_static_text : Elem(ctx) -> Str
first_static_text = |elem| match elem {
	Text(text) => text.trim()
	Element(description, _, _) if description.container == TemplateContent => ""
	Element(_, _, kids) | Fragment(kids) => {
		for kid in kids {
			text = first_static_text(kid)
			if !text.is_empty() {
				return text
			}
		}
		""
	}
	Comment(_) | TextV(_) | Site(_, _) | Branching(_) => ""
	Placed(_, child) | Reporting(_, child) => first_static_text(child)
}

## Prefer explicit static addresses in a fixed order, then static text. A
## dynamic label is not observed merely to improve a contract diagnostic.
element_hint : Elem(ctx) -> Str
element_hint = |elem| {
	match elem {
		Element(_, attrs, _) => {
			for name in ["data-testid", "id", "aria-label", "name"] {
				for attr in attrs {
					match attr {
						Static(authored, value) if ordinary_attribute_is(authored, name) and !value.is_empty() => return bounded_element_hint(value)
						_ => {}
					}
				}
			}
		}
		_ => {}
	}
	bounded_element_hint(first_static_text(elem))
}

## Locate an ordinal in the static part of one block. Sites own separate
## blocks and contribute no ordinal here. Only the failure path traverses
## this tree; successful mounts carry just its root and an existing count.
static_element_path : Elem(ctx), U64 -> [Found(List(U64)), Remaining(U64)]
static_element_path = |elem, ordinal| match elem {
	Site(_, _) | Branching(_) => Remaining(ordinal)
	Placed(_, child) | Reporting(_, child) => static_element_path(child, ordinal)
	Fragment(kids) => static_child_path(kids, ordinal)
	Element(_, _, kids) => if ordinal == 0 {
		Found([])
	} else {
		static_child_path(kids, ordinal - 1)
	}
	Text(_) | Comment(_) | TextV(_) => if ordinal == 0 {
		Found([])
	} else {
		Remaining(ordinal - 1)
	}
}

## Count preceding static siblings without constructing paths for them. Only
## the successful search builds the child-index path as recursion unwinds.
static_child_path : List(Elem(ctx)), U64 -> [Found(List(U64)), Remaining(U64)]
static_child_path = |kids, ordinal| {
	var $left = ordinal
	var $index = 0.U64
	for kid in kids {
		match static_element_path(kid, $left) {
			Found(path) => return Found([$index].concat(path))
			Remaining(left) => {
				$left = left
			}
		}
		$index = $index + 1
	}
	Remaining($left)
}

## Format a position and bounded authored hint only after a failed check.
## These indices describe construction, never application or row identity.
element_place : Elem(ctx), List(U64) -> Str
element_place = |elem, path| {
	position = "/${Str.join_with(path.map(|index| index.to_str()), "/")}"
	hint = element_hint(elem)
	if hint.is_empty() {
		" (element ${position})"
	} else {
		" (element ${position}, ${Str.inspect(hint)})"
	}
}

## The block's existing static-node count identifies the rejected element.
## Resolve it only on failure, avoiding a growing path allocation per node.
static_element_place : Elem(ctx), U64, Elem(ctx) -> Str
static_element_place = |root, ordinal, elem| match static_element_path(root, ordinal) {
	Found(path) => element_place(elem, path)
	Remaining(_) => crash "internal: rejected element has no static construction position"
}

## What a check found wrong with an element: whose fault it is, and the
## words before and after where the element is, which whoever mounts it adds.
Refusal : { fault : [Contract, Internal], what : Str, then : Str }

## Stop at an element that a check refused, `place` being where it is.
refuse_element : Refusal, Str -> _
refuse_element = |{ fault, what, then }, place| match fault {
	Contract => crash "contract: ${what}${place}${then}"
	Internal => crash "internal: ${what}${place}${then}"
}

## Check an element, and answer what its children are inside.
checked_element : Enclosing, Web.Tag, List(Attr(ctx)), List(Elem(ctx)) -> Try(Enclosing, Refusal)
checked_element = |enclosing, tag, attrs, kids| {
	context = child_enclosing(enclosing, tag)?
	check_element_attrs(attrs, tag)?
	check_reports(attrs, kids, tag)?
	Ok(context)
}

## `checked_element` for an element of a row template, where a view that
## reports to its parent is refused by its site.
checked_row_element : Enclosing, Web.Tag, List(Attr(ctx)) -> Try(Enclosing, Refusal)
checked_row_element = |enclosing, tag, attrs| {
	context = child_enclosing(enclosing, tag)?
	check_element_attrs(attrs, tag)?
	Ok(context)
}

## Reject element contracts before allocating its nodes: one handler per
## bare event type (no retired suffix, an invariant `Web.EventType`
## keeps), and properties used only on their
## declared elements without duplicates or claimed ordinary attributes.
## Both plain blocks and row templates use this construction-site check.
check_element_attrs : List(Attr(ctx)), Web.Tag -> Try({}, Refusal)
check_element_attrs = |attrs, resolved| {
	tag = resolved.local()
	html = resolved.namespace() == Explicit(Html)
	controlled = attrs.any(
		|attribute| match attribute {
			PropertyV(index, _) => index == 6 or index == 7
			_ => False
		},
	)
	if controlled {
		for attribute in attrs {
			match attribute {
				On(event, _) if event.event == "beforetoggle" => return Err({ fault: Contract, what: "beforetoggle is not supported on a controlled shown element", then: "" })
				Static(name, _) | Dyn(name, _) | Part(name, _) if tag == "dialog" and (ordinary_attribute_is(resolve_attribute(name, resolved), "popover") or ordinary_attribute_is(resolve_attribute(name, resolved), "closedby")) => return Err({ fault: Contract, what: "popover and closedby are not supported on a controlled dialog", then: "" })
				Static(name, _) | Dyn(name, _) | Part(name, _) if tag == "dialog" and ordinary_attribute_is(resolve_attribute(name, resolved), "open") => return Err({ fault: Contract, what: "attribute open is owned by the controlled dialog", then: "" })
				_ => {}
			}
		}
	}
	if attrs.any(
		|attribute| match attribute {
			PropertyV(7, _) => True
			_ => False
		},
	) {
		static_popovers = attrs.keep_if(
			|attribute| match attribute {
				Static(name, _) if ordinary_attribute_is(resolve_attribute(name, resolved), "popover") => True
				_ => False
			},
		).len()
		if static_popovers != 1 or attrs.any(
			|attribute| match attribute {
				Dyn(name, _) | Part(name, _) if ordinary_attribute_is(resolve_attribute(name, resolved), "popover") => True
				_ => False
			},
		) {
			return Err({ fault: Contract, what: "the controlled popover owns one static popover declaration", then: "" })
		}
	}
	var $properties = []
	var $handlers = 0.U64
	var $at = 0.U64
	while $at < attrs.len() {
		match attrs.get($at) ?? crash "internal: check_element_attrs" {
			On(declaration, _) => {
				$handlers = $handlers + 1
				# Cannot occur: every public text handler takes a Web.EventType,
				# whose from_str and from_quote refuse these names, and the
				# platform's own handlers name neither.
				if declaration.kind == 1 and (declaration.event == "keydown" or declaration.event == "keyup") {
					return Err({ fault: Internal, what: "check_element_attrs: a text handler on ${declaration.event}", then: "; Web.EventType refuses it" })
				}
				if declaration.event.ends_with(":prevent") or declaration.event.ends_with(":files") {
					return Err({ fault: Internal, what: "check_element_attrs: a retired event suffix in \"${declaration.event}\"", then: "; Web.EventType refuses it" })
				}
			}
			Property(index, _) | PropertyV(index, _) => {
				row = property_row(index)
				if !row.elements.is_empty() and (!html or !row.elements.contains(tag)) {
					return Err({ fault: Contract, what: "property \"${row.name}\" is not allowed on <${tag}>", then: "" })
				}
				if $properties.contains(index) {
					return Err({ fault: Contract, what: "property \"${row.name}\" is declared twice on <${tag}>", then: "" })
				}
				$properties = $properties.append(index)
			}
			Static(name, _) | Dyn(name, _) | Part(name, _) => {
				effective = resolve_attribute(name, resolved)
				if Core.attribute_reserved(effective) {
					return Err({ fault: Contract, what: "attribute ${Str.inspect(name.text())} is reserved for startup transport", then: "" })
				}
				match Core.attribute_claim(resolved, effective) {
					Claimed(_) => return Err({ fault: Contract, what: "attribute \"${name.text()}\" on <${tag}> is claimed by a property", then: "; use prop or prop_s" })
					Unclaimed => {}
				}
			}
			_ => {}
		}
		$at = $at + 1
	}
	if $handlers < 2 {
		return Ok({})
	}
	match twice_handled(attrs) {
		Ok(ev) => Err({ fault: Contract, what: "two handlers for the \"${ev}\" event on one <${tag}>", then: ": an element takes one handler per event; run both from one with Handler.also" })
		Err(Distinct) => Ok({})
	}
}

## Reject an element whose view hears an event the element, or another of its
## views, already handles: one handler per event, whoever attaches it. Reject
## it too when anything else sets the attribute a view names its order in:
## the page would send back a number that is not that view's, and its ranges
## would never be answered.
check_reports : List(Attr(ctx)), List(Elem(ctx)), Web.Tag -> Try({}, Refusal)
check_reports = |attrs, kids, tag| {
	var $i = 0.U64
	var $found = False
	var $nested = False
	while $i < kids.len() and !$found {
		match kids.get($i) ?? crash "internal: Core.check_reports: child" {
			Reporting(boxed, _) => {
				if Box.unbox(boxed).ranges != Unheard {
					$found = True
				}
			}
			Fragment(_) | Placed(_, _) => {
				$nested = True
			}
			_ => {}
		}
		$i = $i + 1
	}
	if !$found and !$nested {
		return Ok({})
	}
	var $reports = []
	var $pending = kids
	while !$pending.is_empty() {
		var $next = []
		var $j = 0.U64
		while $j < $pending.len() {
			match $pending.get($j) ?? crash "internal: Core.check_reports: pending child" {
				Reporting(boxed, _) => {
					$reports = $reports.append(Box.unbox(boxed))
				}
				Fragment(children) => {
					$next = $next.concat(children)
				}
				Placed(_, child) => {
					$next = $next.append(child)
				}
				_ => {}
			}
			$j = $j + 1
		}
		$pending = $next
	}
	if !$reports.any(|report| report.ranges != Unheard) {
		return Ok({})
	}
	element = "on one <${tag.local()}>"
	var $heard = []
	var $orders = []
	var $others = []
	for attribute in attrs {
		match attribute {
			On(declaration, _) => {
				$heard = $heard.append(declaration.event)
			}
			Static(name, _) | Dyn(name, _) | Part(name, _) => {
				$others = $others.append(resolve_attribute(name, tag))
			}
			_ => {}
		}
	}
	for { count, ranges } in $reports {
		match count {
			Uncounted => {}
			Counted(name) => {
				$others = $others.append(resolve_attribute(name, tag))
			}
		}
		match ranges {
			Unheard => {}
			Heard({ event, names }) => {
				if $heard.contains(event) {
					return Err({ fault: Contract, what: "two handlers for the \"${event}\" event ${element}", then: ": a view's `ranges` handles it, so nothing else on its parent element can" })
				}
				$heard = $heard.append(event)
				$orders = $orders.concat(names.map(|name| resolve_attribute(name, tag)))
			}
		}
	}
	controlled_dialog = tag.local() == "dialog" and attrs.any(
		|attribute| match attribute {
			PropertyV(index, _) => index == 6 or index == 7
			_ => False
		},
	)
	for order in $orders {
		if controlled_dialog and ordinary_attribute_is(order, "open") {
			return Err({ fault: Contract, what: "attribute open is owned by the controlled dialog", then: "" })
		}
		match Core.attribute_claim(tag, order) {
			Claimed(_) => return Err({ fault: Contract, what: "attribute \"${order.text()}\" on <${tag.local()}> is claimed by a property", then: "; use another attribute for a view's `ranges`" })
			Unclaimed => {}
		}
		if $others.contains(order) or $orders.keep_if(|other| other == order).len() > 1 {
			return Err({ fault: Contract, what: "the attribute ${Str.inspect(order.text())} is set twice ${element}", then: ": a view's `ranges` sets it, so nothing else on its parent element can set it" })
		}
	}
	Ok({})
}

## Each refusal says what is wrong in the words before and after the place.
expect {
	says = |tag, attrs| {
		name = resolve_element(Web.Tag.from_str(tag) ?? crash "internal: Core.expect: test tag", root_enclosing)
		match checked_element(root_enclosing, name, attrs, []) {
			Ok(_) => "accepted"
			Err({ fault, what, then }) => "${Str.inspect(fault)}: ${what} HERE${then}"
		}
	}
	handler = protocol_handler({})
	[
		says("p", [Core.attr("CLASS", "a"), Core.on("click", handler)]),
		says("input", [Core.attr("VALUE", "a")]),
		says("p", [Property(1, "a")]),
		says("input", [Property(1, "a"), Property(1, "b")]),
		says("p", [Core.on("click", handler), Core.on("click", handler)]),
	]
		== [
			"accepted",
			"Contract: attribute \"VALUE\" on <input> is claimed by a property HERE; use prop or prop_s",
			"Contract: property \"value\" is not allowed on <p> HERE",
			"Contract: property \"value\" is declared twice on <input> HERE",
			"Contract: two handlers for the \"click\" event on one <p> HERE: an element takes one handler per event; run both from one with Handler.also",
		]
}

## `check_reports` inspects `Reporting` children nested inside `Fragment` and
## `Placed`, and rejects `order`/`answer` names claimed by properties or by a
## controlled dialog's `open`.
expect {
	order_name = Web.AttrName.from_str("data-order") ?? crash "internal: Core.expect: order attr"
	value_name = Web.AttrName.from_str("value") ?? crash "internal: Core.expect: value attr"
	open_name = Web.AttrName.from_str("open") ?? crash "internal: Core.expect: open attr"
	report = |names| Reporting(Box.box({ count: Uncounted, ranges: Heard({ event: "pick", names }) }), Text(""))
	say = |tag, attrs, kids| {
		name = resolve_element(Web.Tag.from_str(tag) ?? crash "internal: Core.expect: test tag", root_enclosing)
		match check_reports(attrs, kids, name) {
			Ok(_) => "ok"
			Err({ what, .. }) => what
		}
	}
	handler = protocol_handler({})
	[
		say("ul", [Core.on("pick", handler)], [Fragment([report([order_name])])]),
		say("ul", [Core.on("pick", handler)], [Placed([Svg], report([order_name]))]),
		say("select", [], [report([value_name])]),
		say("dialog", [PropertyV(6, Box.box(Core.const("false")))], [report([open_name])]),
	]
		== [
			"two handlers for the \"pick\" event on one <ul>",
			"two handlers for the \"pick\" event on one <ul>",
			"attribute \"value\" on <select> is claimed by a property",
			"attribute open is owned by the controlled dialog",
		]
}

## Mount one authored node into the block. The block is taken apart with
## `match` and put back together before anything else reads it: without
## that, `--opt=speed` builds of some programs (nightly-2026-11-30-67e986d,
## Roc 0.1.0) handed `mount_elem` its block borrowed, so every static
## node it added copied the block's node list, and an element of n static
## children cost O(n²) to mount. It is the shape roc-lang/roc#13624 records
## across modules, and `add_node` works around it the same way. The
## `CoreChildren` site of the `row-mount-scaling` gate holds it.
mount_elem : Block(ctx), ctx, Elem(ctx), Elem(ctx), U64, List(U32), U32, U32, Bool, Bool, Scope, Tx -> (Block(ctx), Tx)
mount_elem = |taken, env, root_elem, elem, depth, path, parent, before, top, sole, scope, tx| {
	block = match taken {
		{ holes, handlers, children, child_facts, nodes, tops, reads, readers } => { holes, handlers, children, child_facts, nodes, tops, reads, readers }
	}
	at = if (top) before else 0
	match elem {
		Element(authored, attrs, kids) => mount_element(block, env, root_elem, elem, authored, attrs, kids, depth, path, parent, at, top, scope, tx)
		Placed(allowed, child) => {
			check_parent(allowed, scope.enclosing, path)
			mount_elem(block, env, root_elem, child, depth, path, parent, before, top, sole, scope, tx)
		}
		Reporting(_, child) => mount_elem(block, env, root_elem, child, depth, path, parent, before, top, sole, scope, tx)
		Comment(value) => mount_comment(block, value, path, parent, at, top, scope, tx)
		Fragment(children) => children.fold((block, tx), |(held, acc), child| mount_elem(held, env, root_elem, child, depth, path, parent, at, top, sole and children.len() == 1, scope, acc))
		Text(s) => mount_text(block, s, path, parent, at, top, scope, tx)
		TextV(v) => mount_text_v(block, env, v, path, parent, at, top, scope, tx)
		Site(Mount(mount), _) => {
			k = block.children.len().to_u32_wrap()
			(inst, reads, tx1) = mount(env, { depth, path: path.append(k), parent, reports_to: if (top) 0 else parent, before: at, sole: sole and !top, cap: scope.cap, over: scope.over, enclosing: scope.enclosing }, tx)
			(add_child(block, inst, reads, top), tx1)
		}
		Branching(branches) => {
			k = block.children.len().to_u32_wrap()
			(inst, reads, tx1) = mount_branches(branches, env, { depth, path: path.append(k), parent, reports_to: if (top) 0 else parent, before: at, sole: sole and !top, cap: scope.cap, over: scope.over, enclosing: scope.enclosing }, tx)
			(add_child(block, inst, reads, top), tx1)
		}
	}
}

## The static node kinds mount in functions of their own, keeping
## `mount_elem` small: with them inline, the compiler's optimized builds
## (including nightly-2026-11-22-3350b1c) handed `mount_elem` its block shared, so each dynamic
## site appended to a copy of the block's child lists and mounting grew
## quadratically with the sites in one block.
mount_element : Block(ctx), ctx, Elem(ctx), Elem(ctx), { name : Web.Tag, container : [Children, TemplateContent] }, List(Attr(ctx)), List(Elem(ctx)), U64, List(U32), U32, U32, Bool, Scope, Tx -> (Block(ctx), Tx)
mount_element = |block, env, root_elem, elem, authored, attrs, kids, depth, path, parent, at, top, scope, tx| {
	tag = resolve_element(authored.name, scope.enclosing)
	container = checked_container(tag, authored.container)
	children_context = match checked_element(scope.enclosing, tag, attrs, kids) {
		Ok(context) => context
		Err(refusal) => refuse_element(refusal, " at site ${show_path(path)}${static_element_place(root_elem, block.nodes.len(), elem)}")
	}
	if tx.fx.startup.pending {
		problem = initial_attribute_problem(tag, attrs)
		if !problem.is_empty() {
			crash "contract: ${problem} at site ${show_path(path)}"
		}
	}
	if tx.fx.startup.adopting {
		problem = cold_element_problem(tag, attrs)
		if !problem.is_empty() {
			crash "contract: ${problem} at site ${show_path(path)}"
		}
	}
	(id, tx1) = alloc_id(tx)
	tx2 = emit_element(tx1, { id, parent, at }, tag, container)
	var $b = add_node(block, id, top)
	var $t = tx2
	value_control = declares_value(attrs)
	var $at = 0.U64
	# What the reading of the parts at hand gave.
	var $values = []
	while $at < attrs.len() {
		attr = attrs.get($at) ?? crash "internal: mount_element: attribute"
		match attr {
			Part(_, { nth, all }) if nth == 0 => {
				$values = every_value((Box.unbox(all).read)(env))
				$t = count_evals($t, 1)
			}
			_ => {}
		}
		(b2, t2) = match attr {
			Part(name, { nth, all }) => mount_part($b, { id, name: resolve_attribute(name, tag), nth, all, value: part_value($values, nth) }, $t)
			_ => mount_attr($b, env, attr, id, path, value_control, tag, $t)
		}
		$b = b2
		$t = t2
		$at = $at + 1
	}
	kid_sole = kids.len() == 1
	$at = 0
	while $at < kids.len() {
		kid = kids.get($at) ?? crash "internal: mount_element: child"
		(b3, t3) = mount_elem($b, env, root_elem, kid, depth, path, id, 0, False, kid_sole, { ..scope, enclosing: children_context }, $t)
		$b = b3
		$t = t3
		$at = $at + 1
	}
	($b, $t)
}

mount_comment : Block(ctx), Str, List(U32), U32, U32, Bool, Scope, Tx -> (Block(ctx), Tx)
mount_comment = |block, value, path, parent, at, top, scope, tx| {
	check_construction_text(scope.enclosing.construction, { value: "", site: path, placement: " (comment)" })
	(id, tx1) = alloc_id(tx)
	tx2 = emit_op(tx1, 26, |commands| put_str(put_u32(put_u32(put_u32(commands, id), parent), at), value))
	(add_node(block, id, top), tx2)
}

mount_text : Block(ctx), Str, List(U32), U32, U32, Bool, Scope, Tx -> (Block(ctx), Tx)
mount_text = |block, s, path, parent, at, top, scope, tx| {
	check_construction_text(scope.enclosing.construction, { value: s, site: path, placement: "" })
	(id, tx1) = alloc_id(tx)
	tx2 = emit_text(tx1, { id, parent, at }, s)
	(add_node(block, id, top), tx2)
}

mount_text_v : Block(ctx), ctx, Signal(ctx, Str), List(U32), U32, U32, Bool, Scope, Tx -> (Block(ctx), Tx)
mount_text_v = |block, env, v, path, parent, at, top, scope, tx| {
	mask = eff_mask(v)
	varies = Sig.any_bit(mask)
	check_text_hole(scope.enclosing.construction, { varies, site: path, placement: "" })
	(id, tx1) = alloc_id(tx)
	read = v.read
	s = read(env)
	# A hole that varies is checked for any text above. Another holds this
	# text for as long as it is mounted.
	if !varies {
		check_construction_text(scope.enclosing.construction, { value: s, site: path, placement: "" })
	}
	tx2 = emit_text(count_evals(tx1, 1), { id, parent, at }, s)
	b1 = add_node(block, id, top)
	(add_hole(b1, { node: id, mask, attr: NoAttribute, reference: NotReference, property: 0, part: Whole, read: |context| Present(read(context)), last: Present(s), dirty: False }), tx2)
}

mount_attr : Block(ctx), ctx, Attr(ctx), U32, List(U32), Bool, Web.Tag, Tx -> (Block(ctx), Tx)
mount_attr = |block, env, attr, id, path, value_control, element_name, tx| {
	match attr {
		KeyOn(_) | ShownOn(_) | EditedOn(_) | Several(_) => crash "internal: a joined declaration was not taken apart by element"
		Part(_, _) => crash "internal: a part is mounted by its element"
		Static(authored, value) => {
			name = resolve_attribute(authored, element_name)
			(block, emit_attribute(tx, id, name, Present(value)))
		}
		Dyn(authored, held) => {
			v = Box.unbox(held)
			name = resolve_attribute(authored, element_name)
			read = v.read
			value = one_value(read(env))
			tx1 = emit_attribute(count_evals(tx, 1), id, name, value)
			(add_hole(block, { node: id, mask: eff_mask(v), attr: Attribute(name), reference: NotReference, property: 0, part: Whole, read, last: value, dirty: False }), tx1)
		}
		Property(index, value) => (block, emit_op(count_property(tx, index), 21, |commands| put_str(put_u32(commands, id).append(index), value)))
		PropertyV(index, held) => {
			value = Box.unbox(held)
			encoded = (value.read)(env)
			next = shown_fact(emit_op(count_property(count_evals(tx, 1), index), 21, |commands| put_str(put_u32(commands, id).append(index), encoded)), id, PlainProp, index, encoded)
			(add_hole(block, { node: id, mask: eff_mask(value), attr: NoAttribute, reference: NotReference, property: index, part: Whole, read: |context| Present((value.read)(context)), last: Present(encoded), dirty: False }), next)
		}
		On(ev, handler) => mount_handler(block, ev, handler, id, path, tx)
		Ref(held) => {
			value = Box.unbox(held)
			ref_path = path.append(block.holes.len().to_u32_wrap())
			name = (value.read)(env)
			(add_hole(block, { node: id, mask: eff_mask(value), attr: NoAttribute, reference: Reference(ref_path, value_control), property: 0, part: Whole, read: |context| Present((value.read)(context)), last: Present(name), dirty: False }), with_fx(count_evals(tx, 1), |fx| add_ref(fx, { name, node: id, path: ref_path, value_control })))
		}
	}
}

## What a hole reads: its own value, or one for each of the attributes that
## follow one reading. The two are one type so that a hole holds one function,
## which a build of general functions allocates.
Reading : [Absent, Present(Str), Each(List([Absent, Present(Str)]))]

one_value : Reading -> [Absent, Present(Str)]
one_value = |reading| match reading {
	Absent => Absent
	Present(text) => Present(text)
	Each(_) => crash "internal: a hole of one attribute read several"
}

every_value : Reading -> List([Absent, Present(Str)])
every_value = |reading| match reading {
	Each(values) => values
	_ => crash "internal: a part of several attributes read one"
}

## One of the attributes that follow a reading, with its value from there.
mount_part : Block(ctx), { id : U32, name : Web.AttrName, nth : U64, all : Box(Signal(ctx, Reading)), value : [Absent, Present(Str)] }, Tx -> (Block(ctx), Tx)
mount_part = |block, { id, name, nth, all, value }, tx| {
	whole = Box.unbox(all)
	tx1 = emit_attribute(tx, id, name, value)
	if nth > 255 {
		crash "resource_limit: one reading produced ${nth.to_str()} attributes; at most 256 are supported"
	}
	(add_hole(block, { node: id, mask: eff_mask(whole), attr: Attribute(name), reference: NotReference, property: 0, part: Part(nth.to_u8_wrap()), read: whole.read, last: value, dirty: False }), tx1)
}

## The value for the name at `nth`, of those a reading gives several
## attributes.
part_value : List([Absent, Present(Str)]), U64 -> [Absent, Present(Str)]
part_value = |values, nth| values.get(nth) ?? crash "internal: Core.part_value"

## Whether a hole of a row marks the rows that a change of its selection
## concerns. Of attributes that follow one reading the first does, and the
## rest are evaluated with it.
leads : RHole(ctx) -> Bool
leads = |hole| match hole.part {
	Part(nth) => nth == 0
	Whole => True
}

## An event listener: its command, its route and the block's handler.
## This stays out of `mount_attr`, which runs once per attribute: with it
## inline, the compiler's optimized builds (including nightly-2026-11-22-3350b1c) handed the turn
## to `mount_attr` shared, so each attribute's command copied the whole
## command buffer and mounting grew quadratically with the page.
mount_handler : Block(ctx), EventDecl, RoutedHandler(ctx), U32, List(U32), Tx -> (Block(ctx), Tx)
mount_handler = |block, ev, handler, id, path, tx| {
	tx0 = if (ev.policies.bitwise_and(16) != 0) hear_document_keys(tx, id) else tx
	h = block.handlers.len().to_u32_wrap()
	registered = if (ev.kind == 7 or ev.kind == 8) observe_node(tx0, id) else tx0
	tx1 = emit_listener(registered, { id, handler: h }, ev)
	(add_handler(block, bind_block_echo(handler, block.holes)), set_route(tx1, id, path, h))
}

## Append a static node to the block. The block is taken apart with `match`
## rather than in the parameter pattern: with the pattern, `--opt=speed`
## builds of some programs (nightly-2026-11-27-f79ae91,
## nightly-2026-11-30-67e986d) kept the block borrowed, so every element or
## text mounted into one block copied its node list and a block of n static
## children cost O(n²) to mount. Which programs it hit moved with unrelated
## changes to the turn record; the shape is the one roc-lang/roc#13624
## records across modules. The `row-mount-scaling` gate holds it.
add_node : Block(ctx), U32, Bool -> Block(ctx)
add_node = |block, id, top| match block {
	{ holes, handlers, children, child_facts, nodes, tops, reads, readers } => { holes, handlers, children, child_facts, nodes: nodes.append(id), tops: if (top) tops.append(id) else tops, reads, readers }
}

add_hole : Block(ctx), Hole(ctx) -> Block(ctx)
add_hole = |{ holes, handlers, children, child_facts, nodes, tops, reads, readers }, hole| {
	m = hole.mask
	{ holes: holes.append(hole), handlers, children, child_facts, nodes, tops, reads: Sig.mask_or(reads, m), readers }
}

add_handler : Block(ctx), RoutedHandler(ctx) -> Block(ctx)
add_handler = |{ holes, handlers, children, child_facts, nodes, tops, reads, readers }, h| {
	{ holes, handlers: handlers.append(h), children, child_facts, nodes, tops, reads, readers }
}

add_child : Block(ctx), Inst(ctx), Sig.Mask, Bool -> Block(ctx)
add_child = |{ holes, handlers, children, child_facts, nodes, tops, reads, readers }, inst, r, top| {
	{ holes, handlers, children: children.append(inst), child_facts: child_facts.append({ reads: r, top }), nodes, tops, reads: Sig.mask_or(reads, r), readers }
}

mount_block : ctx, Elem(ctx), U64, List(U32), U32, U32, Scope, Tx -> (Block(ctx), Tx)
mount_block = |env, elem, depth, path, parent, before, scope, tx| {
	(block, mounted) = mount_elem(empty_block({}), env, elem, elem, depth, path, parent, before, True, False, scope, tx)
	(with_readers(block, depth), mounted)
}

## A mounted block with the index of its readers. Their masks never change:
## a site keeps its place and its reads whatever it shows. No pass that
## reaches the block carries a layer below its own.
with_readers : Block(ctx), U64 -> Block(ctx)
with_readers = |{ holes, handlers, children, child_facts, nodes, tops, reads, readers: _ }, depth| {
	count = holes.len()
	mask_at = |at| if (at < count) holes.get(at).map_ok(|hole| hole.mask) ?? Sig.empty else child_facts.get(at - count).map_ok(|child| child.reads) ?? Sig.empty
	readers = Readers.over(count + child_facts.len(), Sig.mask_or(Sig.upto(depth), Sig.all_cells), mask_at)
	{ holes, handlers, children, child_facts, nodes, tops, reads, readers }
}

noop : {} -> Inst(ctx)
noop = |_| Inst(
	|env, msg, tx| {
		match msg {
			Fire(_, _, _, _) => (noop({}), Pending(env, Sig.none), tx)
			_ => (noop({}), Done, tx)
		}
	},
)

## The place of a child that is being called. It holds no function, so it
## costs no allocation.
vacant : {} -> Inst(ctx)
vacant = |{}| Spare([])

## Call a site with the instance moved in, so it owns its storage and
## rebuilds its block in place. The host boxes the engine state, so a
## site's function is erased, and an erased call reads its captures
## borrowed (and a rebuilt child list is then a copy, linear in the block's
## sites, on every turn that passes through it) in two cases this avoids: a
## call in tail position is deferred, and a deferred call never hands its
## closure over, so the result is bound before it is returned; and a callee
## whose answer holds exactly one function keeps its own closure to build
## that function in, so `Inst` has the `Spare` variant with a list, which makes
## the answer hold a list of functions too. Neither half alone keeps the
## captures owned.
## TODO compiler(https://github.com/roc-lang/roc/issues/13374): bind the call
## and drop `Spare` once the pinned compiler owns an erased callee's captures
## (design.md, compiler limitations).
call : Inst(ctx), ctx, Msg, Tx -> (Inst(ctx), Out(ctx), Tx)
call = |inst, env, msg, tx| match inst {
	Inst(f) => {
		(next, out, tx1) = f(env, msg, tx)
		(next, out, tx1)
	}
	Spare(_) => crash "internal: a child was called while a call of it was running"
}

## Re-evaluate the holes that read a changed layer, then descend into the
## children whose subtrees read one: in a wide block only those its index
## names, so the width of the block costs nothing. The settle check
## (`Check`) re-evaluates every hole and descends into every child,
## whatever the masks and the index say.
refresh : Block(ctx), ctx, Sig.Pass, Tx -> (Block(ctx), Tx)
refresh = |{ holes, handlers, children, child_facts, nodes, tops, reads, readers }, env, pass, tx| {
	(all, mask) = match pass {
		Turn(m) => (Bool.False, m)
		Check => (Bool.True, Sig.every)
	}
	{ selection, steps } = if (all) { selection: Everybody, steps: 0 } else Readers.select(readers, mask)
	# The turn's echo, when it is one of this block's holes.
	owed = match tx.observations.echo {
		InBlock(at) => if (holes.get(at).map_ok(|hole| hole.dirty) ?? False) at else Readers.beyond
		_ => Readers.beyond
	}
	var $holes = holes
	var $tx = tx
	var $tested = steps
	var $evals = 0.U64
	# What the reading of several attributes gave, and the first of their
	# holes. They are next to each other and read the same layers.
	var $values = []
	var $values_of = Readers.beyond
	var $here = Readers.first(selection, owed)
	while $here.at < $holes.len() {
		at = $here.at
		hole = $holes.get(at) ?? crash "internal: Core.refresh: hole"
		if all or Sig.intersects(hole.mask, mask) or at == owed {
			{ node, mask: _, attr, reference, property, part, read, last, dirty } = hole
			again = match part {
				Whole => Bool.True
				Part(nth) => $values_of != at - nth.to_u64()
			}
			v = match part {
				Whole => one_value(read(env))
				Part(nth) => {
					if again {
						$values = every_value(read(env))
						$values_of = at - nth.to_u64()
					}
					part_value($values, nth.to_u64())
				}
			}
			kept = v == last
			if again {
				$evals = $evals + 1
			}
			t1 = if (recording($tx)) probe_note($tx, Evaluated({ node, hole: at, carried: mask, kept })) else $tx
			if kept {
				if dirty {
					$holes = $holes.set(at, { ..hole, dirty: False }) ?? crash "internal: Core.refresh: hole"
				}
				$tx = t1
			} else {
				$tx = if property != 0 {
					shown_fact(emit_op(count_property(t1, property), 21, |commands| put_str(put_u32(commands, node).append(property), observed_text(v))), node, PlainProp, property, observed_text(v))
				} else match reference {
					Reference(path, value_control) => with_fx(t1, |fx| add_ref(drop_name(fx, { node, name: observed_text(last), path }), { name: observed_text(v), node, path, value_control }))
					NotReference => match attr {
						NoAttribute => emit_op(t1, 12, |c| put_str(put_u32(c, node), observed_text(v)))
						Attribute(name) => emit_attribute(t1, node, name, v)
					}
				}
				$holes = $holes.set(at, { ..hole, last: v, dirty: False }) ?? crash "internal: Core.refresh: hole"
			}
		}
		$tested = $tested + 1
		$here = Readers.next(selection, owed, $here)
	}
	var $kids = children
	while $here.at - $holes.len() < $kids.len() {
		at = $here.at - $holes.len()
		r = child_facts.get(at).map_ok(|child| child.reads) ?? Sig.empty
		if all or Sig.intersects(r, mask) {
			{ list, prev } = $kids.replace(at, vacant({})) ?? crash "internal: Core.refresh: child"
			(next, _, t2) = call(prev, env, Changed(pass), if (recording($tx)) probe_note($tx, Entered(at)) else $tx)
			$kids = list.set(at, next) ?? crash "internal: Core.refresh: child"
			$tx = if (recording(t2)) probe_note(t2, Left) else t2
		}
		$tested = $tested + 1
		$here = Readers.next(selection, owed, $here)
	}
	({ holes: $holes, handlers, children: $kids, child_facts, nodes, tops, reads, readers }, bump(count_evals($tx, $evals), w_readers_tested, $tested))
}

## Route an event down the site path; the owning block runs the handler.
## The environment always comes back up (Pending with mask 0 if untouched).
##
## The three cases are separate functions and every site closure returns
## from each case directly: a block that is passed through unchanged on one
## path and rebuilt on another must never meet in one value, or
## --opt=speed/size treats the captured block as borrowed and copies the
## lists of every site below it (roc-lang/roc#12846).
fire_target : Block(ctx), List(U32), U64 -> [Leaf, Kid, Miss]
fire_target = |block, path, pos| {
	if pos >= path.len() {
		Leaf
	} else if (path.get(pos) ?? 0).to_u64() < block.children.len() {
		Kid
	} else {
		Miss
	}
}

## Run handler `h` of this block (the event's target is this block, the
## site at `site`). A `Settle` that reaches the block runs nothing.
fire_leaf : Block(ctx), ctx, U32, Payload, List(U32), Tx -> (Block(ctx), Out(ctx), Tx)
fire_leaf = |block, env, h, payload, site, tx| {
	if !fires(payload) {
		(b2, t2) = match payload {
			Settle(_, True) => refresh(block, env, Turn(Sig.empty), tx)
			_ => (block, tx)
		}
		return (b2, Pending(env, Sig.none), t2)
	}
	match block.handlers.get(h.to_u64()) {
		Ok(handler) => {
			(block2, prepared, tx2) = match echo_of(handler, payload, site) {
				Unpaired => (block, payload, tx)
				Shows({ hole, property, value, reported }) => {
					{ holes, handlers, children, child_facts, nodes, tops, reads, readers } = block
					{ list, prev } = holes.replace(hole, { node: 0, mask: Sig.empty, attr: NoAttribute, reference: NotReference, property: 0, part: Whole, read: |_| Absent, last: Absent, dirty: False }) ?? crash "internal: paired shown hole"
					next = { ..prev, last: Present(value), dirty: True }
					fact = shown_fact(tx, prev.node, PlainProp, property, value)
					({ holes: list.set(hole, next) ?? crash "internal: paired shown hole", handlers, children, child_facts, nodes, tops, reads, readers }, reported, { ..fact, observations: { ..fact.observations, echo: InBlock(hole) } })
				}
			}
			(next, wrote) = (handler.run)(env, prepared, site)
			(block2, Pending(next, wrote), tx2)
		}
		Err(_) => (block, Pending(env, Sig.none), tx)
	}
}

## Paired attachment makes the previous property hole the unique echo owner.
bind_block_echo : RoutedHandler(ctx), List(Hole(ctx)) -> RoutedHandler(ctx)
bind_block_echo = |handler, holes| match handler.echo {
	NoEcho => handler
	Echo(boxed) => {
		echo = Box.unbox(boxed)
		hole = holes.last() ?? crash "internal: shown handler needs its property"
		if hole.property != echo.property {
			crash "internal: shown handler and property disagree"
		}
		{ ..handler, echo: Echo(Box.box({ ..echo, hole: holes.len() - 1 })) }
	}
	Edit(boxed) => { ..handler, echo: Edit(Box.box({ ..Box.unbox(boxed), hole: holes.len() - 1 })) }
}

## The hole paired with a row's handler needs a column for what its control
## shows, also when the app's value never changes and it would have none.
keep_echo_column : List(RHole(ctx)), U64 -> (List(RHole(ctx)), U64)
keep_echo_column = |holes, ncols| {
	hole = holes.last() ?? crash "internal: paired row handler needs its hole"
	if (hole.live) (holes, ncols) else (holes.drop_last(1).append({ ..hole, live: True, col: ncols }), ncols + 1)
}

## Template handler metadata addresses its paired property directly, never by a scan.
bind_row_echo : RoutedHandler(ctx), List(RHole(ctx)) -> RoutedHandler(ctx)
bind_row_echo = |handler, holes| match handler.echo {
	NoEcho => handler
	Echo(boxed) => {
		echo = Box.unbox(boxed)
		hole = holes.last() ?? crash "internal: shown row handler needs its property"
		if hole.property != echo.property {
			crash "internal: shown row handler and property disagree"
		}
		{ ..handler, echo: Echo(Box.box({ ..echo, hole: holes.len() - 1 })) }
	}
	Edit(boxed) => { ..handler, echo: Edit(Box.box({ ..Box.unbox(boxed), hole: holes.len() - 1 })) }
}

## Forward the event to child `path[pos]`, which must exist.
fire_kid : Block(ctx), ctx, List(U32), U64, U32, Payload, Tx -> (Block(ctx), Out(ctx), Tx)
fire_kid = |block, env, path, pos, h, payload, tx| {
	k = (path.get(pos) ?? 0).to_u64()
	{ holes, handlers, children, child_facts, nodes, tops, reads, readers } = block
	{ list, prev } = children.replace(k, vacant({})) ?? crash "internal: Core.fire_kid: child"
	(next, out, tx1) = call(prev, env, Fire(path, pos + 1, h, payload), probe_note(tx, Entered(k)))
	({ holes, handlers, children: list.set(k, next) ?? crash "internal: Core.fire_kid: child", child_facts, nodes, tops, reads, readers }, out, probe_note(tx1, Left))
}

## Dispose a block's children (and its nodes); returns the orphans its
## nested sites left, typed by this block's environment.
dispose_block : Block(ctx), ctx, Bool, Tx -> (List(Orphan(ctx)), Tx)
dispose_block = |block, env, remove, tx| match block {
	{ holes: _, handlers: _, children, child_facts, nodes, tops, reads: _, readers: _ } => {
		var $tx = tx
		var $j = 0.U64
		var $ks = children
		var $orph = []
		while $j < $ks.len() {
			kid_top = child_facts.get($j).map_ok(|child| child.top) ?? False
			(list, prev) = match $ks.replace($j, vacant({})) {
				Ok(r) => (r.list, r.prev)
				Err(_) => crash "internal: Core.dispose_block: child"
			}
			(_, out, t1) = call(prev, env, Dispose(remove and kid_top), $tx)
			kid_orphans = orphans_of(out)
			if !kid_orphans.is_empty() {
				$orph = $orph.concat(kid_orphans)
			}
			$ks = list
			$tx = t1
			$j = $j + 1
		}
		for id in nodes {
			$tx = release_node($tx, id)
		}
		if remove {
			for id in tops {
				$tx = emit_op($tx, 5, |c| put_u32(c, id))
			}
		}
		for id in nodes {
			$tx = free_id($tx, id)
		}
		($orph, $tx)
	}
}

## ------------------------------------------------------------------
## Site kinds.

## After an event below a state site: take this layer's value back from
## the environment and do what `Sig.at_state` decides. A layer the event
## did not write hands the event's write set up as it is. A written layer
## with something written above it waits. A written layer with nothing
## written above it starts the event's pass: it refreshes its block, where
## the layers written below it join, and then sends the `Settle` walk down
## the event's path (`path`, `pos` and `h` are the event's) for those the
## pass did not reach.
state_settle : Block(In(ctx, s)), Layer(ctx, s), Out(In(ctx, s)), List(U32), U64, U32, Tx -> (Inst(ctx), Out(ctx), Tx)
state_settle = |block, layer, out, path, pos, h, tx| {
	depth = depth_of(layer)
	match out {
		Done => crash "internal: fire must hand the environment back"
		Orphaned(_) => crash "internal: fire must hand the environment back"
		Pending(next_inner, mask) => {
			{ outer: next_outer, value: s2 } = next_inner
			# The write set is exact: whether this layer was written, and
			# what is handed up, never depend on a shared signature bit.
			match Sig.at_state(mask, depth) {
				# An earlier answer of the same turn may have written it.
				Untouched => match waits_of(layer) {
					Settled => {
						sent = turn_sent(layer, s2, tx)
						(state_inst(emptied_layer(layer, s2, sent), block, layer_settled(layer)), Pending(next_outer, mask), forget_layer(layer, sent, tx))
					}
					Waiting => (state_inst(s2, block, layer_waiting(layer)), Pending(next_outer, mask), tx)
				}
				Starts(_) if answers_of(tx).open => (state_inst(s2, block, layer_waiting(layer)), Pending(next_outer, mask), tx)
				Waits => (state_inst(s2, block, layer_waiting(layer)), Pending(next_outer, mask), tx)
				Starts({ walk: waiting }) => {
					# Every write of the turn is in place by now, and this is the
					# outermost layer it wrote: its pass starts here.
					(b3, t3) = refresh(block, In.{ outer: next_outer, value: s2 }, Turn(Sig.bit(depth)), probe_note(bump(order_posts(tx, mask), w_dirty_roots, 1), PassFrom(depth)))
					if Sig.is_empty(waiting) or pos >= path.len() {
						sent = turn_sent(layer, s2, t3)
						(state_inst(emptied_layer(layer, s2, sent), b3, layer_settled(layer)), Pending(next_outer, Sig.none), forget_layer(layer, sent, t3))
					} else {
						# Then the walk for the written layers below it that the
						# pass did not reach: they lie on the event's path.
						(b4, settled, t4) = fire_kid(b3, In.{ outer: next_outer, value: s2 }, path, pos, h, Settle(waiting, False), t3)
						(outer, s4) = state_out(settled)
						sent = turn_sent(layer, s4, t4)
						(state_inst(emptied_layer(layer, s4, sent), b4, layer_settled(layer)), Pending(outer, Sig.none), forget_layer(layer, sent, t4))
					}
				}
			}
		}
	}
}

## A `Settle` walk at a state site. A layer that still waits was not
## reached by the pass the walk follows, so nothing in its subtree read
## what that pass carried: its readers are refreshed here, for this layer,
## and the layers written below it join as that refresh reaches them. The
## walk then goes on down the event's path while it names a layer further
## down.
state_walk : s, Block(In(ctx, s)), ctx, Layer(ctx, s), [Further, Ends], List(U32), U64, U32, Payload, Tx -> (Inst(ctx), Out(ctx), Tx)
state_walk = |s, block, env, layer, on, path, pos, h, payload, tx| {
	depth = depth_of(layer)
	match waits_of(layer) {
		Waiting => {
			(b2, t2) = refresh(block, In.{ outer: env, value: s }, Turn(Sig.bit(depth)), probe_note(bump(tx, w_dirty_roots, 1), Walked(depth)))
			state_walk_on(s, b2, env, layer, on, path, pos, h, payload, t2)
		}
		Settled => state_walk_on(s, block, env, layer, on, path, pos, h, payload, tx)
	}
}

## The rest of a `Settle` walk at a state site whose own layer is settled:
## on to the child the event's path names, if the walk names a layer
## further down.
state_walk_on : s, Block(In(ctx, s)), ctx, Layer(ctx, s), [Further, Ends], List(U32), U64, U32, Payload, Tx -> (Inst(ctx), Out(ctx), Tx)
state_walk_on = |s, block, env, layer, on, path, pos, h, payload, tx| {
	match (on, fire_target(block, path, pos)) {
		(Further, Kid) => {
			(b2, out, t2) = fire_kid(block, In.{ outer: env, value: s }, path, pos, h, payload, tx)
			(outer, s2) = state_out(out)
			sent = turn_sent(layer, s2, t2)
			(state_inst(emptied_layer(layer, s2, sent), b2, layer_settled(layer)), Pending(outer, Sig.none), forget_layer(layer, sent, t2))
		}
		(_, Leaf) => {
			(b2, t2) = match payload {
				Settle(_, True) => refresh(block, In.{ outer: env, value: s }, Turn(Sig.empty), tx)
				_ => (block, tx)
			}
			sent = turn_sent(layer, s, t2)
			(state_inst(emptied_layer(layer, s, sent), b2, layer_settled(layer)), Pending(env, Sig.none), forget_layer(layer, sent, t2))
		}
		_ => {
			sent = turn_sent(layer, s, tx)
			(state_inst(emptied_layer(layer, s, sent), block, layer_settled(layer)), Pending(env, Sig.none), forget_layer(layer, sent, tx))
		}
	}
}

## What a state site's block hands back from a fire: the outer environment
## and this layer's value.
state_out : Out(In(ctx, s)) -> (ctx, s)
state_out = |out| match out {
	Pending(inner, _) => {
		{ outer, value } = inner
		(outer, value)
	}
	Done => crash "internal: fire must hand the environment back"
	Orphaned(_) => crash "internal: fire must hand the environment back"
}

## A layer: a state, or an outbox, whose value is emptied when its posts were
## sent. Each at its absolute depth, and again while it waits (`state_inst`). A
## plain state is no larger for what an outbox needs.
Layer(ctx, s) : [State(U64), StateWaits(U64), Outbox(OutboxEnd(ctx, s)), OutboxWaits(OutboxEnd(ctx, s))]

## What the end of a turn needs of a local outbox: its `Outbox.id`, whether it
## holds posts, its value without any, and its site, which an error names. When the
## layer has gone, also what an answer that came later posted (`lower_in`).
##
## TODO compiler: remove the `Box` around this function once Roc 0.1.0 stops
## copying a state block's sites beside an unboxed function (`turn-cost` holds
## the unspecialized copy of the block beside a record depending on the state's
## type, and `design.md` compiler limitations tracks the specialized copy:
## "in a specialized build a state site's list of sites was copied while its
## layer could hold a function").
OutboxEnd(ctx, s) : Box((AskedEnd(ctx, s) -> ToldEnd(ctx, s)))

AskedEnd(ctx, s) : [Depth, Id, Holds(s), Empty, Late(In(ctx, s))]

ToldEnd(ctx, s) : [At(U64), Holding(List(U32)), HoldsNone, Emptied(s), Posted(List(Late(In(ctx, s))))]

outbox_end : Core.Sender(ctx, a), { depth : U64, id : U64 }, List(U32) -> OutboxEnd(ctx, Core.Posts(a))
outbox_end = |sender, { depth, id }, path| Box.box(
	|asked| match asked {
		Depth => At(depth)
		Id => At(id)
		Late(env) => Posted((sender.late)(env, id, path))
		Holds({ lists }) => if (lists.is_empty()) HoldsNone else Holding(path)
		Empty => Emptied(no_posts())
	},
)

ask_end : OutboxEnd(ctx, s), AskedEnd(ctx, s) -> ToldEnd(ctx, s)
ask_end = |end, asked| (Box.unbox(end))(asked)

depth_of : Layer(ctx, s) -> U64
depth_of = |layer| match layer {
	State(depth) | StateWaits(depth) => depth
	Outbox(end) | OutboxWaits(end) => match ask_end(end, Depth) {
		At(depth) => depth
		_ => crash "internal: Core.depth_of: an outbox without a depth"
	}
}

waits_of : Layer(ctx, s) -> [Settled, Waiting]
waits_of = |layer| match layer {
	State(_) | Outbox(_) => Settled
	StateWaits(_) | OutboxWaits(_) => Waiting
}

layer_settled : Layer(ctx, s) -> Layer(ctx, s)
layer_settled = |layer| match layer {
	StateWaits(depth) => State(depth)
	OutboxWaits(end) => Outbox(end)
	_ => layer
}

layer_waiting : Layer(ctx, s) -> Layer(ctx, s)
layer_waiting = |layer| match layer {
	State(depth) => StateWaits(depth)
	Outbox(end) => OutboxWaits(end)
	_ => layer
}

outbox_id : OutboxEnd(ctx, s) -> U64
outbox_id = |end| match ask_end(end, Id) {
	At(id) => id
	_ => crash "internal: Core.outbox_id: an outbox without an id"
}

## Whether this turn sent what the layer holds. It is asked when everything below
## the layer was refreshed or is gone, its sender with it, so an outbox that wasn't
## sent holds nothing.
turn_sent : Layer(ctx, s), s, Tx -> Bool
turn_sent = |layer, s, tx| match layer {
	State(_) | StateWaits(_) => False
	Outbox(end) | OutboxWaits(end) => if FxCore.is_sent(tx.fx.life.used.posts, outbox_id(end)) {
		True
	} else match ask_end(end, Holds(s)) {
		Holding(path) => crash "internal: Core.turn_sent: the outbox at site ${show_path(path)} still holds posts"
		_ => False
	}
}

emptied_layer : Layer(ctx, s), s, Bool -> s
emptied_layer = |layer, s, sent| match layer {
	Outbox(end) | OutboxWaits(end) if sent => match ask_end(end, Empty) {
		Emptied(empty) => empty
		_ => crash "internal: Core.emptied_layer: an outbox without an empty value"
	}
	_ => s
}

forget_layer : Layer(ctx, s), Bool, Tx -> Tx
forget_layer = |layer, sent, tx| match layer {
	Outbox(end) | OutboxWaits(end) if sent => with_life(tx, |life| FxCore.sent_done(life, outbox_id(end)))
	_ => tx
}

## Mount a layer's block and make its instance.
mount_layer : s, Elem(In(ctx, s)), Layer(ctx, s), ctx, Args, Tx -> (Inst(ctx), Sig.Mask, Tx)
mount_layer = |init, elem, layer, env, args, tx| {
	depth = depth_of(layer)
	(block, tx1) = mount_block(In.{ outer: env, value: init }, elem, depth, args.path, args.parent, args.before, { cap: args.cap, over: args.over, enclosing: args.enclosing }, tx)
	reads = Sig.without(block.reads, Sig.own_bit(depth))
	# The probe's `Mounted` fact, built only while a harness records.
	mounted = if (recording(tx1)) probe_note(tx1, Mounted({ cap: args.cap, kind: State, depth, reads, static: layer_reads(elem, depth) })) else tx1
	(state_inst(init, block, layer), reads, mounted)
}

## The static reads exclude the layer's own bit below depth 64: a write
## to this state starts at this site or joins a pass of an outer write
## that reaches it, so no pass from above ever carries this layer's bit.
layer_reads : Elem(In(ctx, s)), U64 -> Sig.Mask
layer_reads = |elem, depth| Sig.without(elem_reads(elem, depth), Sig.own_bit(depth))

## A state site: `s` is this layer's value at absolute depth `depth`.
## The layer is waiting (`waits_of`) from the moment an event that wrote this layer
## below another of its writes unwinds through the site (`Sig.at_state`)
## until its readers are refreshed, in the same turn: by the pass of the
## outer write, if that pass reaches the site, and otherwise by the
## `Settle` walk that follows it.
## TODO compiler: through the host's box, a Boxy build copies a large local
## state on each write; a specialized build writes it in place (design.md,
## compiler limitations: the Boxy sparse-write row, Roc 0.1.0 only).
state_inst : s, Block(In(ctx, s)), Layer(ctx, s) -> Inst(ctx)
state_inst = |s0, block0, layer0| {
	held = { s: s0, block: block0, layer: layer0 }
	Inst(
		|env, msg, tx| {
			{ s, block, layer } = held
			depth = depth_of(layer)
			match msg {
				Changed(pass) => {
					match waits_of(layer) {
						Waiting => {
							# The pass of a write above this layer has reached its
							# site: the layer joins it. Its bit is added here, so it
							# is carried in this subtree and nowhere else, and a
							# reader below of both writes is evaluated once.
							inside = In.{ outer: env, value: s }
							(b2, t2) = refresh(block, inside, Sig.joined(pass, Sig.bit(depth)), probe_note(bump(tx, w_dirty_roots, 1), Joined(depth)))
							sent = turn_sent(layer, inside.value, t2)
							(state_inst(emptied_layer(layer, inside.value, sent), b2, layer_settled(layer)), Done, forget_layer(layer, sent, t2))
						}
						Settled => if Sig.enters(pass, block.reads) {
							inside = In.{ outer: env, value: s }
							(b2, t2) = refresh(block, inside, pass, tx)
							sent = turn_sent(layer, inside.value, t2)
							(state_inst(emptied_layer(layer, inside.value, sent), b2, layer_settled(layer)), Done, forget_layer(layer, sent, t2))
						} else {
							(state_inst(s, block, layer_settled(layer)), Done, tx)
						}
					}
				}
				Fire(path, pos, h, payload) => {
					match finish_event(payload, depth) {
						Ok(on) => state_walk(s, block, env, layer, on, path, pos, h, payload, tx)
						Err(Fires) => {
							# `s` moves into the environment here and is never used again on
							# this path, so a reducer below sees it uniquely owned.
							match fire_target(block, path, pos) {
								Leaf => {
									(b2, out, t2) = fire_leaf(block, In.{ outer: env, value: s }, h, payload, path, tx)
									state_settle(b2, layer, out, path, pos, h, t2)
								}
								Kid => {
									(b2, out, t2) = fire_kid(block, In.{ outer: env, value: s }, path, pos, h, payload, tx)
									state_settle(b2, layer, out, path, pos, h, t2)
								}
								Miss => state_settle(block, layer, Pending(In.{ outer: env, value: s }, Sig.none), path, pos, h, tx)
							}
						}
					}
				}
				Asks(hit) => {
					inside = In.{ outer: env, value: s }
					(b2, t2) = ask_kids(block, inside, hit, tx)
					(state_inst(inside.value, b2, layer), Done, t2)
				}
				Describe => (noop({}), Done, describe_block(block, In.{ outer: env, value: s }, probe_note(probe_note(tx, AtSite({ kind: State, depth, waiting: is_waiting(waits_of(layer)), own: Sig.empty, cap: Sig.empty })), ValueHeld(Str.inspect(s)))))
				Dispose(remove) => {
					(orph, t2) = dispose_block(block, In.{ outer: env, value: s }, remove, tx)
					(noop({}), Orphaned(lower_layer(orph, s, layer)), forget_layer(layer, turn_sent(layer, s, t2), t2))
				}
			}
		},
	)
}

## A waiting placeholder owns its one-shot factory and readiness recipe.
## Activation consumes both: the live instance retains only its anchor and block.
Placeholder(ctx) : { ready : Signal(ctx, Bool), body : (() -> Elem(ctx)), anchor : U32, id : U64, depth : U64, path : List(U32), cap : Sig.Mask, over : Sig.Mask, enclosing : Enclosing }

## Rebuild each owned closure directly in its returning branch, preserving
## unique block ownership on the compiler's optimized paths (roc#12846).
## `fresh` is as for a site of branches ([branches_inst]): set at mount. Activation
## builds the live block in a turn of its own that writes nothing, so no
## walk follows it.
placeholder_inst : Placeholder(ctx), Bool, Block(ctx) -> Inst(ctx)
placeholder_inst = |cfg0, fresh0, block0| {
	held = { cfg: cfg0, fresh: fresh0, block: block0 }
	Inst(
		|env, msg, tx| {
			{ cfg, fresh, block } = held
			match msg {
				Changed(pass) => {
					if Sig.meets(pass, eff_mask(cfg.ready)) {
						eligible = (cfg.ready.read)(env)
						tx1 = count_evals(tx, 1)
						tx2 = if eligible {
							ready_append(tx1, cfg.id, cfg.path)
						} else ready_remove(tx1, cfg.id)
						(placeholder_inst(cfg, fresh, block), Done, tx2)
					} else (placeholder_inst(cfg, fresh, block), Done, tx)
				}
				Fire(path, pos, handler, payload) => {
					if walk_stops(payload, fresh) {
						return (placeholder_inst(cfg, fresh, block), Pending(env, Sig.none), tx)
					}
					activation = match payload {
						Activate(id) => id == cfg.id
						_ => False
					}
					if activation and pos == path.len() {
						eligible = (cfg.ready.read)(env)
						tx1 = ready_remove(count_evals(tx, 1), cfg.id)
						if eligible {
							(orphans, tx2) = dispose_block(block, env, True, bump(bump(tx1, w_scopes_disposed, 1), w_scopes_created, 1))
							# Static has no requests; keeping this assertion protects the
							# private constructor against a second effect-bearing body.
							if !orphans.is_empty() {
								crash "internal: placeholder static body owned requests"
							}
							(next, tx3) = mount_block(env, (cfg.body)(), cfg.depth, cfg.path, 0, cfg.anchor, { cap: cfg.cap, over: cfg.over, enclosing: cfg.enclosing }, tx2)
							(active_placeholder_inst(cfg.anchor, next), Pending(env, Sig.none), tx3)
						} else (placeholder_inst(cfg, False, block), Pending(env, Sig.none), tx1)
					} else match fire_target(block, path, pos) {
						Leaf => {
							(next, out, tx1) = fire_leaf(block, env, handler, payload, path, tx)
							(placeholder_inst(cfg, False, next), out, tx1)
						}
						Kid => {
							(next, out, tx1) = fire_kid(block, env, path, pos, handler, payload, tx)
							(placeholder_inst(cfg, False, next), out, tx1)
						}
						Miss => (placeholder_inst(cfg, False, block), Pending(env, Sig.none), tx)
					}
				}
				Asks(hit) => if Sig.intersects(hit, eff_mask(cfg.ready)) {
					(placeholder_inst(cfg, fresh, block), Done, answers_due(tx))
				} else {
					(b2, t2) = ask_kids(block, env, hit, tx)
					(placeholder_inst(cfg, fresh, b2), Done, t2)
				}
				Describe => (noop({}), Done, describe_block(block, env, probe_note(probe_note(tx, AtSite({ kind: Placeholder, depth: cfg.depth, waiting: False, own: eff_mask(cfg.ready), cap: cfg.cap })), NodesHeld([cfg.anchor]))))
				Dispose(remove) => {
					(orphans, tx1) = dispose_block(block, env, remove, bump(ready_remove(tx, cfg.id), w_scopes_disposed, 1))
					tx2 = if remove {
						emit_op(tx1, 5, |bytes| put_u32(bytes, cfg.anchor))
					} else tx1
					(noop({}), Orphaned(orphans), free_id(tx2, cfg.anchor))
				}
			}
		},
	)
}

## Once activated, a placeholder cannot use its factory or readiness again.
## Retaining either can retain runtime inputs beside the live site's storage,
## causing a whole input buffer to survive its first write. The single closure
## owns only the active block and its transport anchor; authored Reset handlers
## inside the block keep any input they actually need in the ordinary way.
active_placeholder_inst : U32, Block(ctx) -> Inst(ctx)
active_placeholder_inst = |anchor0, block0| {
	held = { anchor: anchor0, block: block0 }
	Inst(
		|env, msg, tx| {
			{ anchor, block } = held
			match msg {
				Changed(pass) => {
					(next, tx1) = refresh(block, env, pass, tx)
					(active_placeholder_inst(anchor, next), Done, tx1)
				}
				Fire(path, pos, handler, payload) => match fire_target(block, path, pos) {
					Leaf => {
						(next, out, tx1) = fire_leaf(block, env, handler, payload, path, tx)
						(active_placeholder_inst(anchor, next), out, tx1)
					}
					Kid => {
						(next, out, tx1) = fire_kid(block, env, path, pos, handler, payload, tx)
						(active_placeholder_inst(anchor, next), out, tx1)
					}
					Miss => (active_placeholder_inst(anchor, block), Pending(env, Sig.none), tx)
				}
				Asks(hit) => {
					(b2, t2) = ask_kids(block, env, hit, tx)
					(active_placeholder_inst(anchor, b2), Done, t2)
				}
				Describe => (noop({}), Done, describe_block(block, env, probe_note(probe_note(tx, AtSite({ kind: Placeholder, depth: 0, waiting: False, own: Sig.empty, cap: Sig.empty })), NodesHeld([anchor]))))
				Dispose(remove) => {
					(orphans, tx1) = dispose_block(block, env, remove, bump(tx, w_scopes_disposed, 1))
					tx2 = if remove {
						emit_op(tx1, 5, |bytes| put_u32(bytes, anchor))
					} else tx1
					(noop({}), Orphaned(orphans), free_id(tx2, anchor))
				}
			}
		},
	)
}

## FIFO links address live ready lifetimes through a compressed U64 radix index.
## Each index operation traverses at most two paths of 64 forks; no operation
## scans pending owners or retains a disposed owner. See IdIndex for storage costs.
ready_append : Tx, U64, List(U32) -> Tx
ready_append = |tx, id, path| with_fx(
	tx,
	|effects| {
		queue = effects.startup
		if queue.ready.contains(id) {
			effects
		} else {
			entries = if queue.tail == 0 {
				queue.ready
			} else {
				last = queue.ready.get(queue.tail) ?? crash "internal: ready tail missing"
				queue.ready.insert({ key: queue.tail, value: { ..last, next: id } })
			}
			{
				..effects,
				startup: {
					..queue,
					head: if queue.head == 0 {
						id
					} else queue.head,
					tail: id,
					ready: entries.insert({ key: id, value: { path, previous: queue.tail, next: 0 } }),
				},
			}
		}
	},
)

ready_remove : Tx, U64 -> Tx
ready_remove = |tx, id| with_fx(
	tx,
	|effects| {
		queue = effects.startup
		match queue.ready.get(id) {
			Err(_) => effects
			Ok(entry) => {
				without = queue.ready.remove(id)
				left = if entry.previous == 0 {
					without
				} else {
					previous = without.get(entry.previous) ?? crash "internal: ready previous missing"
					without.insert({ key: entry.previous, value: { ..previous, next: entry.next } })
				}
				right = if entry.next == 0 {
					left
				} else {
					next = left.get(entry.next) ?? crash "internal: ready next missing"
					left.insert({ key: entry.next, value: { ..next, previous: entry.previous } })
				}
				{
					..effects,
					startup: {
						..queue,
						head: if queue.head == id {
							entry.next
						} else queue.head,
						tail: if queue.tail == id {
							entry.previous
						} else queue.tail,
						ready: right,
					},
				}
			}
		}
	},
)

## Only at the complete call boundary: no callback can name work from a
## half-settled turn. One registration remains bounded independently of sites.
ready_arm : Tx -> Tx
ready_arm = |tx| {
	queue = tx.fx.startup
	if queue.pending {
		return tx
	}
	match queue.armed {
		Some(generation) if queue.head == 0 => {
			tx1 = with_fx(tx, |effects| { ..effects, startup: { ..effects.startup, armed: None } })
			emit_op(bump(tx1, 54, 1), 31, |bytes| put_u64(bytes.append(0), generation))
		}
		None if queue.head != 0 => {
			if queue.generation == 18446744073709551615 {
				crash "resource_limit: placeholder task generation exhausted"
			}
			generation = queue.generation + 1
			tx1 = with_fx(tx, |effects| { ..effects, startup: { ..effects.startup, armed: Some(generation), generation } })
			emit_op(bump(tx1, 53, 1), 31, |bytes| put_u64(bytes.append(1), generation))
		}
		_ => tx
	}
}

## Several branches of which a site shows one, as `when` and `switch` describe
## them. `mask` is what the choice reads. `mount` mounts one, and `tell` says
## which one the context chooses, what one reads, or its template. They are two
## functions, as a `Site` has, because a page allocates each of them for every
## site. They describe the branch themselves, because a view that holds a function which
## gives a view makes a specialized build put every reading of that program in
## a block of its own.
## `count` lists every branch, so that the site listens to everything that any
## of them could read.
Branches(ctx) : { kind : Core.SiteKind, mask : Sig.Mask, count : U64, mount : (U64, ctx, BranchPlace, Tx -> (Block(ctx), Tx)), tell : (BranchAsked(ctx) -> BranchTold(ctx)) }

BranchAsked(ctx) : [Which(ctx), About(U64, BranchQuestion)]

BranchQuestion : [ReadsAt(U64), TemplateIn(BranchTemplate)]

BranchTold(ctx) : [At(Try(U64, [NotACase])), Reads(Sig.Mask), Template(Try(Plan(ctx), [NoTemplate]))]

## Where a site of branches mounts the one it shows.
BranchPlace : { depth : U64, path : List(U32), before : U32, scope : Scope }

## What the template of a branch is made with. `branches` is how many the
## rows of its site have already.
BranchTemplate : { branches : U64, depth : U64, site : List(U32), enclosing : Enclosing }

mount_branch : Elem(ctx), ctx, BranchPlace, Tx -> (Block(ctx), Tx)
mount_branch = |elem, env, { depth, path, before, scope }, tx| mount_block(env, elem, depth, path, 0, before, scope, tx)

about_branch : Elem(ctx), BranchQuestion -> BranchTold(ctx)
about_branch = |elem, question| match question {
	ReadsAt(depth) => Reads(elem_reads(elem, depth))
	TemplateIn({ branches, depth, site, enclosing }) => Template(
		template_holes(elem, 0).map_ok(|_| compile_elem({ ..plan_empty({}), branches }, elem, [], depth, site, "", enclosing)),
	)
}

## What a mounted site of branches keeps for as long as it lives.
Branched(ctx) : { branches : Branches(ctx), anchor : U32, depth : U64, path : List(U32), cap : Sig.Mask, over : Sig.Mask, enclosing : Enclosing }

branch_at : Branches(ctx), ctx, List(U32) -> U64
branch_at = |branches, env, path| match (branches.tell)(Which(env)) {
	At(Ok(at)) => at
	At(Err(NotACase)) => crash "contract: switch value is not one of its cases at site ${show_path(path)}"
	_ => crash "internal: Core.branch_at: answer"
}

## `known`, and what every branch but `except` reads when mounted at `depth`.
branch_reads : Branches(ctx), Sig.Mask, U64, U64 -> Sig.Mask
branch_reads = |branches, known, except, depth| {
	var $reads = known
	var $at = 0.U64
	while $at < branches.count {
		if $at != except {
			$reads = match (branches.tell)(About($at, ReadsAt(depth))) {
				Reads(mask) => Sig.mask_or($reads, mask)
				_ => crash "internal: Core.branch_reads: answer"
			}
		}
		$at = $at + 1
	}
	$reads
}

mount_branches : Branches(ctx), ctx, Args, Tx -> (Inst(ctx), Sig.Mask, Tx)
mount_branches = |branches, env, args, tx| {
	check_construction_text(args.enclosing.construction, { value: "", site: args.path, placement: " (branch anchor)" })
	(anchor, tx1) = alloc_id(tx)
	tx2 = emit_text(tx1, { id: anchor, parent: args.parent, at: args.before }, "")
	at = branch_at(branches, env, args.path)
	(block, tx3) = (branches.mount)(at, env, { depth: args.depth, path: args.path, before: anchor, scope: { cap: args.cap, over: args.over, enclosing: args.enclosing } }, bump(count_evals(tx2, 1), w_scopes_created, 1))
	# Listen to the choice, this branch, and what the others would read once
	# mounted (or the cap, when the parent knows it).
	own = Sig.mask_or(branches.mask, block.reads)
	reads = if (Sig.any_bit(args.cap)) args.cap else branch_reads(branches, own, at, args.depth)
	w = { branches, anchor, depth: args.depth, path: args.path, cap: args.cap, over: args.over, enclosing: args.enclosing }
	# The probe's `Mounted` fact, built only while a harness records.
	mounted = if (recording(tx3)) probe_note(tx3, Mounted({ cap: args.cap, kind: branches.kind, depth: args.depth, reads: own, static: branch_reads(branches, branches.mask, branches.count, args.depth) })) else tx3
	(branches_inst(w, at, no_orphans(), True, block), reads, acts_on(mounted, Sig.mask_or(args.over, branches.mask)))
}

## `adopted`: orphans reparented to this site when a branch it disposed
## left admitted requests behind. `fresh`: the branch was built since the
## last event came down through this site (see [walk_stops]).
branches_inst : Branched(ctx), U64, Adopted(ctx), Bool, Block(ctx) -> Inst(ctx)
branches_inst = |w0, cur0, adopted0, fresh0, block0| {
	held = { w: w0, cur: cur0, adopted: adopted0, fresh: fresh0, block: block0 }
	Inst(
		|env, msg, tx| {
			{ w, cur, adopted, fresh, block } = held
			match msg {
				Changed(pass) => {
					if Sig.meets(pass, w.branches.mask) {
						c = branch_at(w.branches, env, w.path)
						t1 = probe_note(count_evals(tx, 1), Chose({ kept: c == cur }))
						if c == cur {
							(b2, t2) = refresh(block, env, pass, t1)
							(branches_inst(w, cur, adopted, fresh, b2), Done, t2)
						} else {
							(orph, t2) = dispose_block(block, env, True, bump(bump(t1, w_scopes_disposed, 1), w_scopes_created, 1))
							(b3, t3) = (w.branches.mount)(c, env, { depth: w.depth, path: w.path, before: w.anchor, scope: { cap: w.cap, over: w.over, enclosing: w.enclosing } }, fx_adopt(t2, w.path, orph))
							(branches_inst(w, c, adopts(adopted, orph), True, b3), Done, t3)
						}
					} else {
						(b2, t2) = refresh(block, env, pass, tx)
						(branches_inst(w, cur, adopted, fresh, b2), Done, t2)
					}
				}
				Fire(path, pos, h, payload) => {
					if walk_stops(payload, fresh) {
						return (branches_inst(w, cur, adopted, fresh, block), Pending(env, Sig.none), tx)
					}
					match leaf_fx(path, pos, payload) {
						Ok(res) => {
							(ad2, out, t2) = adopt_deliver(adopted, env, res, w.path, tx)
							(branches_inst(w, cur, ad2, False, block), out, t2)
						}
						Err(_) => {
							match fire_target(block, path, pos) {
								Leaf => {
									(b2, out, t2) = fire_leaf(block, env, h, payload, path, tx)
									(branches_inst(w, cur, adopted, False, b2), out, t2)
								}
								Kid => {
									(b2, out, t2) = fire_kid(block, env, path, pos, h, payload, tx)
									(branches_inst(w, cur, adopted, False, b2), out, t2)
								}
								Miss => (branches_inst(w, cur, adopted, False, block), Pending(env, Sig.none), tx)
							}
						}
					}
				}
				Asks(hit) => {
					reads = Sig.intersects(hit, w.branches.mask)
					asked = count_asked(tx, reads)
					if reads and branch_at(w.branches, env, w.path) != cur {
						(branches_inst(w, cur, adopted, fresh, block), Done, answers_due(asked))
					} else {
						(b2, t2) = ask_kids(block, env, hit, asked)
						(branches_inst(w, cur, adopted, fresh, b2), Done, t2)
					}
				}
				Describe => (noop({}), Done, describe_block(block, env, probe_note(probe_note(probe_note(tx, AtSite({ kind: w.branches.kind, depth: w.depth, waiting: False, own: w.branches.mask, cap: w.cap })), NodesHeld([w.anchor])), Adopted(orphan_ids(orphans_in(adopted))))))
				Dispose(remove) => {
					(orph, t1) = dispose_block(block, env, remove, bump(tx, w_scopes_disposed, 1))
					t2 = if (remove) emit_op(t1, 5, |c| put_u32(c, w.anchor)) else t1
					(noop({}), Orphaned(orphans_in(adopted).concat(orph)), free_id(t2, w.anchor))
				}
			}
		},
	)
}

## A plain block site (the root).
block_inst : Block(ctx) -> Inst(ctx)
block_inst = |block0| {
	held = { block: block0 }
	Inst(
		|env, msg, tx| {
			{ block } = held
			match msg {
				Changed(pass) => {
					(b2, t2) = refresh(block, env, pass, tx)
					(block_inst(b2), Done, t2)
				}
				Fire(path, pos, h, payload) => {
					match fire_target(block, path, pos) {
						Leaf => {
							(b2, out, t2) = fire_leaf(block, env, h, payload, path, tx)
							(block_inst(b2), out, t2)
						}
						Kid => {
							(b2, out, t2) = fire_kid(block, env, path, pos, h, payload, tx)
							(block_inst(b2), out, t2)
						}
						Miss => (block_inst(block), Pending(env, Sig.none), tx)
					}
				}
				Asks(hit) => {
					(b2, t2) = ask_kids(block, env, hit, tx)
					(block_inst(b2), Done, t2)
				}
				Describe => (noop({}), Done, describe_block(block, env, probe_note(tx, AtSite({ kind: Plain, depth: 0, waiting: False, own: Sig.empty, cap: Sig.empty }))))
				Dispose(remove) => {
					(orph, t2) = dispose_block(block, env, remove, tx)
					(noop({}), Orphaned(orph), t2)
				}
			}
		},
	)
}

## The root site owns its block, table bookkeeping and exact pending write set.
## The instance moves the store into each call's Root context and takes it back
## from Pending. The Changed pass rearms only written tables after refreshing
## readers; their last writing turn's record remains until the next write.
## The bookkeeping never changes, so it is in a box: each turn makes this
## instance twice, and would copy it each time.
## TODO compiler: through the host's box, a Boxy build copies a large store
## cell or a table's rows on each sparse write of it; a specialized build
## writes them in place (design.md, compiler limitations: the Boxy
## sparse-write row, Roc 0.1.0 only).
store_inst : Box(Tables(st)), Sig.Cells, Block(Root(st)), RootIngress(st) -> Inst(Root(st))
store_inst = |shelf0, cells0, block0, ingress0| {
	held = { shelf: shelf0, cells: cells0, block: block0, ingress: ingress0 }
	Inst(
		|env, msg, tx| {
			{ shelf, cells, block, ingress } = held
			match msg {
				Changed(pass) => {
					(b2, t2) = refresh(block, env, pass, tx)
					tables = Box.unbox(shelf)
					# The settle check (`Core.settled`) also asks every table cell,
					# drawn or not, whether its last writing turn rearmed it:
					# O(tables), which only a harness pays.
					t3 = match pass {
						Check => unrearmed(tables, Box.unbox(env.store), t2)
						Turn(_) => t2
					}
					(after, t4) = empty_sent(env, tables, t3)
					wrote = Sig.of_cells(cells)
					ended = if !Sig.reaches(wrote, tables.written) {
						after
					} else match after {
						Root.({ store: boxed }) => Root.{ store: Box.box(end_tables(Box.unbox(boxed), tables, wrote)) }
					}
					(store_inst(shelf, Sig.no_cells, b2, ingress), Pending(ended, Sig.none), t4)
				}
				Fire([], 0, 0, RootIngress(phase, record, handles)) => match ingress {
					NoIngress => match Core.ingress_phase(NoReceiver, phase) {
						Err(reason) => crash "contract: ${reason} at program root ingress"
						Ok(_) => crash "internal: a root ingress has no registered receiver"
					}
					Receive(receiver) => {
						match Core.ingress_phase(Receives(receiver.phase), phase) {
							Ok({ phase: accepted, next }) => {
								(updated, writes) = (receiver.run)(env, accepted, record, handles)
								store_settle(block, shelf, cells, Pending(updated, writes), tx, Receive({ ..receiver, phase: next }))
							}
							Err(reason) => crash "contract: ${reason} at program root ingress"
						}
					}
				}
				Fire(path, pos, h, payload) => match fire_target(block, path, pos) {
					Leaf => {
						(b2, out, t2) = fire_leaf(block, env, h, payload, path, tx)
						store_settle(b2, shelf, cells, out, t2, ingress)
					}
					Kid => {
						(b2, out, t2) = fire_kid(block, env, path, pos, h, payload, tx)
						store_settle(b2, shelf, cells, out, t2, ingress)
					}
					Miss => store_settle(block, shelf, cells, Pending(env, Sig.none), tx, ingress)
				}
				Asks(hit) => {
					(b2, t2) = ask_kids(block, env, hit, tx)
					(store_inst(shelf, cells, b2, ingress), Pending(env, Sig.none), t2)
				}
				Describe => (noop({}), Done, describe_block(block, env, probe_note(tx, AtSite({ kind: Root, depth: 0, waiting: !Sig.is_empty(Sig.of_cells(cells)), own: Sig.empty, cap: Sig.empty }))))
				Dispose(remove) => {
					(_, t2) = dispose_block(block, env, remove, tx)
					(noop({}), Orphaned([]), t2)
				}
			}
		},
	)
}

## Root ingress has one receiver beside the root block. Its phase
## advances only when the receiver decodes and fires successfully.
IngressState : [LaterOnly, AwaitingInitial, InitialReceived]

RootIngress(st) : [
	NoIngress,
	Receive({ phase : IngressState, run : (Root(st), Core.IngressPhase, List(U8), List(Services.HostHandle) -> (Root(st), Sig.Wrote)) }),
]

## The settle check's report of every table cell that its last writing
## turn left unrearmed, which a view's own check would miss for a table
## nothing draws.
unrearmed : Tables(st), st, Tx -> Tx
unrearmed = |tables, st, tx| tables.cells.fold(
	tx,
	|acc, position, table| if ((table.ready)(st)) acc else with_fx(acc, |fx| { ..fx, focus: fx.focus.append(Drift("the table cell at position ${position.to_str()} was not rearmed when its last writing turn ended")) }),
)

## Mounted table identities start above value identities. Store construction
## keeps cell positions below this boundary; a Store.read snapshot cannot
## impersonate a mounted table even when its write counts happen to match.
live_ids : U64
live_ids = 0x1_0000_0000

## Reserve disjoint table identity ranges before making any cell lens. This
## bound follows the authored store description, never table rows or input.
check_store_cells : U64 -> Try({}, [TooManyCells])
check_store_cells = |count| if (count < live_ids) Ok({}) else Err(TooManyCells)

## The largest admitted store keeps every value identity below every live
## identity; the first refused count and U64's limit cannot reach addition.
expect {
	largest = live_ids - 1
	actual = {
		empty: check_store_cells(0),
		largest: check_store_cells(largest),
		boundary: check_store_cells(live_ids),
		maximum: check_store_cells(18_446_744_073_709_551_615),
		disjoint: largest < live_ids + 1,
		last_live: largest + live_ids,
	}
	actual == { empty: Ok({}), largest: Ok({}), boundary: Err(TooManyCells), maximum: Err(TooManyCells), disjoint: True, last_live: 0x1_ffff_ffff }
}

## The store's table cells, as the root site holds them: what it needs of
## each, the signature bits of all of them, and those of the cells that take
## part in a selection, so a store without one never looks for any. `followers`
## are the same cells, to ask whether one has something to do. `outboxes` are the
## positions of the outboxes.
Tables(st) : { cells : Dict(U64, Core.TableCell(st)), written : Sig.Mask, outboxes : List(U64), following : Sig.Mask, followers : List({ cell : U64, due : (st -> Bool) }) }

index_tables : Dict(U64, Core.TableCell(st)) -> Tables(st)
index_tables = |cells| {
	cells,
	written: cells.fold(Sig.empty, |bits, position, _| Sig.mask_or(bits, Sig.cell_bit(position))),
	followers: cells.fold(
		[],
		|found, cell, { follow, .. }| match follow {
			Follow({ due, .. }) => found.append({ cell, due })
			Alone | Outbox => found
		},
	),
	outboxes: cells.fold(
		[],
		|found, cell, { follow, .. }| match follow {
			Outbox => found.append(cell)
			Alone | Follow(_) => found
		},
	),
	following: cells.fold(
		Sig.empty,
		|bits, position, { follow, .. }| match follow {
			Follow(_) => Sig.mask_or(bits, Sig.cell_bit(position))
			Alone | Outbox => bits
		},
	),
}

## The end of a turn visits the existing exact write-set words, looking up
## only their set cell IDs in the immutable generated descriptor index. This
## costs O(write-set words + written cells), not O(tables in the store). Hash
## lookup has its ordinary expected constant cost. No rows are inspected.
end_tables : st, Tables(st), Sig.Wrote -> st
end_tables = |st, tables, wrote| {
	if !Sig.reaches(wrote, tables.written) {
		st
	} else {
		# A word has at most 64 positions and a zero word needs no lookup. A
		# position that names an ordinary cell never invokes a table
		# callback, and exact positions keep tables 256 cells apart
		# independent despite their shared signature bit.
		Sig.fold_cells(
			wrote,
			st,
			|state, cell| match tables.cells.get(cell) {
				Ok(table) => (table.finish)(state)
				Err(_) => state
			},
		)
	}
}

no_posts : () -> Core.Posts(a)
no_posts = || { lists: PostStack.PostStack.empty() }

## Add a post to what an outbox holds.
posted_one : Core.Posts(a), a -> Core.Posts(a)
posted_one = |{ lists }, item| { lists: lists.push([item]) }

posted_all : Core.Posts(a), List(a) -> Core.Posts(a)
posted_all = |{ lists }, more| { lists: lists.push(more) }

## An outbox whose posts are in `posts`.
outbox_of : State(ctx, Core.Posts(a)), U64 -> Core.Outbox(ctx, a)
outbox_of = |{ mask, writes, get, modify }, id| {
	posts: {
		mask,
		writes: PostAt(
			id,
			match writes {
				CellAt(_) | PostAt(_, OfCell) => OfCell
				LayerAt(depth) | PostAt(_, OfLayer(depth)) => OfLayer(depth)
			},
		),
		get,
		modify,
	},
	id,
}

## Post what a handler or a reaction decided on, and nothing for no items.
post_all : Core.Outbox(ctx, a), ctx, List(a) -> (ctx, Sig.Wrote)
post_all = |{ posts: { writes, modify, .. }, id }, env, items| if items.is_empty() {
	(env, Sig.none)
} else {
	(modify(env, |held| posted_all(held, items)), Sig.posting(Sig.written_by(writes), { outbox: id, count: items.len() }))
}

## Why a store can't start with these senders: each of its outboxes needs one.
sender_problem : List(U64), List(Core.StoreSender(st)) -> [None, Some(Str)]
sender_problem = |outboxes, senders| outboxes.fold(
	None,
	|problem, cell| if (problem != None) problem else match senders.count_if(|sender| sender.cell == cell) {
		0 => Some("contract: the outbox in cell ${cell.to_str()} of the store has no sender, so nothing would send its posts. Add one to the list of Store.sending.")
		1 => None
		_ => Some("contract: the outbox in cell ${cell.to_str()} of the store has more than one sender. Leave one in the list of Store.sending.")
	},
)

## Clear the cells at these positions.
clear_cells : st, Tables(st), List(U64) -> st
clear_cells = |st, tables, cells| {
	var $st = st
	var $at = 0
	while $at < cells.len() {
		$st = match tables.cells.get(cells.get($at) ?? crash "internal: Core.clear_cells: position") {
			Ok({ clear, .. }) => clear($st)
			Err(_) => crash "internal: Core.clear_cells: a cell the root doesn't hold"
		}
		$at = $at + 1
	}
	$st
}

## Empty the outboxes that this turn sent. A site can't, because a refresh reads
## the store and doesn't write it. Costs nothing in a turn that sent none.
empty_sent : Root(st), Tables(st), Tx -> (Root(st), Tx)
empty_sent = |env, tables, tx| if !FxCore.has_posts(tx.fx.life.used.posts) {
	(env, tx)
} else match env {
	Root.({ store: boxed }) => {
		(sent, t1) = life_step(tx, FxCore.take_sent)
		(Root.{ store: Box.box(clear_cells(Box.unbox(boxed), tables, sent)) }, t1)
	}
}

## Once the writes of an event are in place, let the cells it wrote that take
## part in a selection follow, and name the selections that changed too, so
## their readers refresh in the same pass. Costs what `end_tables` does.
follow_tables : st, Tables(st), Sig.Wrote -> { st : st, wrote : Sig.Wrote }
follow_tables = |st, tables, wrote|
	if !Sig.reaches(wrote, tables.following) {
		{ st, wrote }
	} else {
		Sig.fold_cells(
			wrote,
			{ st, wrote },
			|{ st: state, wrote: so_far }, cell| match tables.cells.get(cell) {
				Ok({ follow: Follow({ step, .. }), .. }) => {
					{ st: after, wrote: too } = step(state)
					{ st: after, wrote: Sig.union(so_far, too) }
				}
				_ => { st: state, wrote: so_far }
			},
		)
	}

## Whether a selection has something to follow or to answer. A step answers a
## record, which a build that is not specialized allocates, and this doesn't.
any_due : st, Tables(st), Sig.Wrote -> Bool
any_due = |st, tables, wrote| {
	var $at = 0
	while $at < tables.followers.len() {
		match tables.followers.get($at) {
			Ok({ cell, due }) if Sig.has_cell(wrote, cell) and due(st) => {
				return True
			}
			_ => {}
		}
		$at = $at + 1
	}
	False
}

## After an event, return its root environment intact to the instance and
## keep only the write set for end-of-turn table rearming. The turn moves that
## store into its one Changed pass before any later input can write again.
store_settle : Block(Root(st)), Box(Tables(st)), Sig.Cells, Out(Root(st)), Tx, RootIngress(st) -> (Inst(Root(st)), Out(Root(st)), Tx)
store_settle = |block, shelf, before, out, tx, ingress| match out {
	# Answers that share a turn end their tables together.
	Pending(env, named) => {
		tables = Box.unbox(shelf)
		open = answers_of(tx).open
		due = Sig.reaches(named, tables.following) and (
			match env {
				Root.({ store }) => any_due(Box.unbox(store), tables, named)
			}
		)
		if !due {
			(store_inst(shelf, Sig.only_cells(if (open) Sig.union(Sig.of_cells(before), named) else named), block, ingress), Pending(env, named), tx)
		} else match env {
			Root.({ store: boxed }) => {
				{ st, wrote } = follow_tables(Box.unbox(boxed), tables, named)
				(store_inst(shelf, Sig.only_cells(if (open) Sig.union(Sig.of_cells(before), wrote) else wrote), block, ingress), Pending(Root.{ store: Box.box(st) }, wrote), tx)
			}
		}
	}
	_ => crash "internal: fire must hand the environment back"
}

## A handler of values that nothing else holds, such as a list of dropped files or the
## keys that a menu is for, which holds each one while the app's function runs
## (`kept_until`).
holding : Core.HandlerOf(ctx, p) -> Core.HandlerOf(ctx, p)
holding = |{ run }| {
	run: |env, payload| {
		holder = [payload]
		kept_until(holder, run(env, payload))
	},
}

## What an app's function made of a value that has just arrived, and which `holder`
## held until then. Nothing else holds such a value, so a function that uses it twice
## would get a wrong result. The holder is a list, because its length is asked for
## here, after the function. Nothing is captured, so the environment, which the function
## writes, keeps its only holder.
## TODO compiler: give the value away once this is fixed (design.md, compiler
## limitations: "a call that gets one value twice").
kept_until : List(a), b -> b
kept_until = |holder, made| if (holder.is_empty()) crash "internal: Core.kept_until: the list that holds the value is empty" else made

## The halves of a pair of store cells, for the generated lenses.
pair_first : (a, b) -> a
pair_first = |(a, _)| a

pair_second : (a, b) -> b
pair_second = |(_, b)| b

## Apply a decision's writes to the store the context reaches (through
## `store_over`, its [StoreReach]'s `over`), in order, and report the cells
## they name: the set an event wrote is what its handler did, known only
## now. An empty list touches nothing and reports nothing, so no reader is
## woken.
store_writes : (ctx, (st -> st) -> ctx), ctx, List(Core.Write(st)) -> (ctx, Sig.Wrote)
store_writes = |store_over, env, writes| {
	if writes.is_empty() {
		(env, Sig.none)
	} else {
		cells = writes_cells(writes)
		(store_over(env, |st| writes.fold(st, |acc, w| (w.apply)(acc))), cells)
	}
}

## The cells a decision's writes name, and what they post. A cell that several
## writes name was written once as far as its readers can tell.
writes_cells : List(Core.Write(st)) -> Sig.Wrote
writes_cells = |writes| {
	var $cells = Sig.none
	# `Sig.union` would copy the posts so far for each one more.
	var $posts = []
	for w in writes {
		$cells = Sig.union($cells, Sig.cells_span(w.first, w.count))
		if w.kind == Post {
			match $posts.last() {
				Ok({ outbox, count }) if outbox == w.first => {
					at = $posts.len() - 1
					$posts = $posts.set(at, { outbox, count: count + 1 }) ?? crash "internal: Core.writes_cells: last post"
				}
				_ => {
					$posts = $posts.append({ outbox: w.first, count: 1 })
				}
			}
		}
	}
	posts = $posts
	{ ..$cells, posts }
}

## ------------------------------------------------------------------
## Key index: open addressing Str key -> slot (linear probing, backward
## shift delete). `hs` holds the key hash, `vals` slot + 1 (0 = empty);
## keys are compared against the site's key column. Load factor <= 1/2.
## `by_slot[slot]` is the hash of the key the slot holds, so removing a
## row never hashes its key again.
KeyIndex : { hs : List(U64), vals : List(U32), count : U64, bits : U8, by_slot : List(U64) }

index_empty : KeyIndex
index_empty = { hs: [], vals: [], count: 0, bits: 0, by_slot: [] }

hash_str : Str -> U64
hash_str = |s| {
	var $h = 14695981039346656037.U64
	for b in s.iter_utf8() {
		$h = $h.bitwise_xor(b.to_u64()).times_wrap(1099511628211)
	}
	$h
}

bucket : U64, U8 -> U64
bucket = |h, bits| h.times_wrap(11400714819323198485).shr_zf_wrap(64 - bits)

index_find : KeyIndex, List(Str), Str, U64 -> Try(U32, [Missing])
index_find = |index, keys, key, h| index_probe(index, keys, key, h).found

## A lookup that also reports how many stored keys it compared with the
## probe in full (only entries whose hash matches are compared).
index_probe : KeyIndex, List(Str), Str, U64 -> { found : Try(U32, [Missing]), compares : U64 }
index_probe = |index, keys, key, h| {
	if index.count == 0 {
		return { found: Err(Missing), compares: 0 }
	}
	mask = ((1.U64).shl_wrap(index.bits)) - 1
	var $b = bucket(h, index.bits)
	var $n = 0.U64
	while True {
		v = index.vals.get($b) ?? 0
		if v == 0 {
			return { found: Err(Missing), compares: $n }
		}
		if (index.hs.get($b) ?? 0) == h {
			$n = $n + 1
			if (keys.get((v - 1).to_u64()) ?? "") == key {
				return { found: Ok(v - 1), compares: $n }
			}
		}
		$b = ($b + 1).bitwise_and(mask)
	}
}

raw_insert : List(U64), List(U32), U8, U64, U32 -> { hs : List(U64), vals : List(U32) }
raw_insert = |hs, vals, bits, h, slot| {
	mask = ((1.U64).shl_wrap(bits)) - 1
	var $b = bucket(h, bits)
	while (vals.get($b) ?? 0) != 0 {
		$b = ($b + 1).bitwise_and(mask)
	}
	{ hs: hs.set($b, h) ?? crash "internal: Core.raw_insert: index bucket", vals: vals.set($b, slot + 1) ?? crash "internal: Core.raw_insert: index bucket" }
}

## The table at the next size (`by_slot` is not part of it: it stays out
## of this branch so it is never treated as borrowed, roc-lang/roc#12846).
Buckets : { hs : List(U64), vals : List(U32), count : U64, bits : U8 }

grow : Buckets -> Buckets
grow = |{ hs, vals, count, bits }| {
	new_bits = if (bits == 0) 4 else bits + 1
	size = (1.U64).shl_wrap(new_bits)
	var $h = List.repeat(0.U64, size)
	var $v = List.repeat(0.U32, size)
	var $i = 0.U64
	while $i < vals.len() {
		v = vals.get($i) ?? 0
		if v != 0 {
			r = raw_insert($h, $v, new_bits, hs.get($i) ?? 0, v - 1)
			$h = r.hs
			$v = r.vals
		}
		$i = $i + 1
	}
	{ hs: $h, vals: $v, count, bits: new_bits }
}

## Insert a fresh key (the key column must already hold it at `slot`)
## whose hash is `h`. A duplicate key is a contract error, never an
## alias. Also returns the full-key comparisons the duplicate check made.
index_insert : KeyIndex, List(Str), Str, U64, U32, List(U32) -> (KeyIndex, U64)
index_insert = |index, keys, key, h, slot, path| {
	probe = index_probe(index, keys, key, h)
	match probe.found {
		Ok(_) => crash dup_key(path, key)
		Err(Missing) => {}
	}
	{ hs: hs0, vals: vals0, count: count0, bits: bits0, by_slot } = index
	table = { hs: hs0, vals: vals0, count: count0, bits: bits0 }
	grown = if ((count0 + 1) * 2 > (1.U64).shl_wrap(bits0)) grow(table) else table
	{ hs, vals, count, bits } = grown
	r = raw_insert(hs, vals, bits, h, slot)
	({ hs: r.hs, vals: r.vals, count: count + 1, bits, by_slot: put_at(by_slot, slot.to_u64(), h) }, probe.compares)
}

index_remove : KeyIndex, U32 -> KeyIndex
index_remove = |{ hs, vals, count, bits, by_slot }, slot| {
	if count == 0 {
		crash "internal: remove of missing key"
	}
	mask = ((1.U64).shl_wrap(bits)) - 1
	h = by_slot.get(slot.to_u64()) ?? crash "internal: remove of missing key"
	var $b = bucket(h, bits)
	while (vals.get($b) ?? 0) != slot + 1 {
		if (vals.get($b) ?? 0) == 0 {
			crash "internal: remove of missing key"
		}
		$b = ($b + 1).bitwise_and(mask)
	}
	var $h = hs
	var $v = vals
	var $hole = $b
	var $j = ($b + 1).bitwise_and(mask)
	while ($v.get($j) ?? 0) != 0 {
		jh = $h.get($j) ?? 0
		home = bucket(jh, bits)
		dist_home = ($j + mask + 1 - home).bitwise_and(mask)
		dist_hole = ($j + mask + 1 - $hole).bitwise_and(mask)
		if dist_home >= dist_hole {
			$h = $h.set($hole, jh) ?? crash "internal: Core.index_remove: index"
			$v = $v.set($hole, $v.get($j) ?? 0) ?? crash "internal: Core.index_remove: index"
			$hole = $j
		}
		$j = ($j + 1).bitwise_and(mask)
	}
	$v = $v.set($hole, 0) ?? crash "internal: Core.index_remove: index"
	{ hs: $h, vals: $v, count: count - 1, bits, by_slot }
}

## ------------------------------------------------------------------
## Row templates, compiled once per each site.
##
## Template encoding: node := 1 expanded-name container:u8 nattr:u8
## (expanded-name value:str)* nchild:u8 node* | 2 text:str | 3 comment:str;
## then nholes:u16, each hole := kind:u8 depth:u8 (container:u8 index:u8)*, followed by an attribute name, an event declaration
## (handler:u16 index, bare event name, payload kind and policy bits), or a
## property index for those hole kinds.
## Hole kinds: 1 text, 2 attr, 3 event, 4 bind (placeholder for a nested
## site), 5 reference (an element addressed by a minted node id), 6 property.
## A property hole's extra byte is its property index. `col` is the value
## column for text, attribute and property holes whose value can
## change (none for row-constant holes), the handler index for events and
## the mount index for binds.
## `ctl`: the work counter a property hole's updates also count in
## (`w_set_value`, `w_set_checked`), or 0; for a reference, its index
## among reference holes, after the nested-site ids in the row's bindings.
RHole(ctx) : { is_observation : Bool, evaluated : Bool, kind : U8, mask : Sig.Mask, smask : Sig.Mask, selector : Selector(ctx), part : [Whole, Part(U8)], read : (ctx -> Reading), col : U64, live : Bool, ctl : U64, value_control : Bool, property : U8 }

Plan(ctx) : {
	tree : List(U8),
	htab : List(U8),
	holes : List(RHole(ctx)),
	handlers : List(RoutedHandler(ctx)),
	mounts : List(Nested(ctx)),

	## How many branches the choices among `mounts` have, each with an entry
	## in [Cols]' `made`.
	branches : U64,
	ncols : U64,
	kreads : Sig.Mask,
	adoption_problem : Str,
	initial_problem : Str,
}

plan_empty : {} -> Plan(ctx)
plan_empty = |_| { tree: [], htab: [], holes: [], handlers: [], mounts: [], branches: 0, ncols: 0, kreads: Sig.empty, adoption_problem: "", initial_problem: "" }

put_path : List(U8), U8, List({ container : U8, index : U8 }) -> List(U8)
put_path = |buf, kind, path| path.fold(buf.append(kind).append(narrow(path.len(), "nesting depth of a hole")), |out, step| out.append(step.container).append(step.index))

## A count the template encoding carries in one byte (design.md, Appendix
## B). Beyond 255 it is a resource limit, never a wrap.
narrow : U64, Str -> U8
narrow = |n, what| if (n > 255) crash "resource_limit: a row template's ${what} is ${n.to_str()}; the template encoding allows at most 255" else n.to_u8_wrap()

## A count the template encoding carries in two bytes (design.md, Appendix
## B). Beyond 65535 it is a resource limit, never a wrap.
narrow_u16 : U64, Str -> U16
narrow_u16 = |n, what| if (n > 65_535) crash "resource_limit: a row template's ${what} is ${n.to_str()}; the template encoding allows at most 65535" else n.to_u16_wrap()

val_hole : Plan(ctx), { kind : U8, value : Signal(ctx, Reading), part : [Whole, Part(U8)], extra : List(U8), counter : U64, evaluated : Bool } -> Plan(ctx)
val_hole = |{ tree, htab, holes, handlers, mounts, branches, ncols, kreads, adoption_problem, initial_problem }, { kind, value: v, part, extra, counter, evaluated }| {
	{ mask, read, sel } = v
	(smask, selector) = match sel {
		NoSel => (Sig.empty, no_selector({}))
		Sel(m, k) => (m, k)
	}
	property = if (kind == 6) extra.last() ?? crash "internal: property row has an index" else 0
	live = Sig.any_bit(Sig.mask_or(mask, smask)) or property == 6 or property == 7
	hole = { is_observation: False, evaluated, kind, mask, smask, selector, part, read, col: if (live) ncols else 0, live, ctl: if (kind == 5) holes.keep_if(|prior| prior.kind == 5).len() else counter, value_control: kind == 5 and counter == 1, property }
	{ tree, htab: htab.concat(extra), holes: holes.append(hole), handlers, mounts, branches, ncols: if (live) ncols + 1 else ncols, kreads, adoption_problem, initial_problem }
}

compile_elem : Plan(ctx), Elem(ctx), List({ container : U8, index : U8 }), U64, List(U32), Str, Enclosing -> Plan(ctx)
compile_elem = |plan, elem, path, depth, site, placed, enclosing| {
	match elem {
		Element(authored, attrs, kids) => {
			tag = resolve_element(authored.name, enclosing)
			container = checked_container(tag, authored.container)
			children_context = match checked_row_element(enclosing, tag, attrs) {
				Ok(context) => context
				Err(refusal) => refuse_element(refusal, "${placed} at site ${show_path(site)}${element_place(elem, path.map(|step| step.index.to_u64()))}")
			}
			value_control = declares_value(attrs)
			var $nstatic = 0.U64
			for a0 in attrs {
				match a0 {
					Static(_, _) => {
						$nstatic = $nstatic + 1
					}
					_ => {}
				}
			}
			nstatic = $nstatic
			var $p = {
				..plan,
				adoption_problem: if plan.adoption_problem.is_empty() {
					cold_element_problem(tag, attrs)
				} else plan.adoption_problem,
				initial_problem: if plan.initial_problem.is_empty() {
					initial_attribute_problem(tag, attrs)
				} else plan.initial_problem,
			}
			{ tree, htab, holes, handlers, mounts, branches, ncols, kreads, adoption_problem, initial_problem } = $p
			var $tree = put_element_name(tree.append(1), tag).append(container).append(narrow(nstatic, "static attributes on one element"))
			var $htab = htab
			var $holes = holes
			var $handlers = handlers
			var $ncols = ncols
			for a in attrs {
				match a {
					KeyOn(_) | ShownOn(_) | EditedOn(_) | Several(_) => crash "internal: a joined declaration was not taken apart by element"
					Static(name, value) => {
						$tree = put_str(put_attribute_name($tree, resolve_attribute(name, tag)), value)
					}
					Dyn(name, held) => {
						v = Box.unbox(held)
						r = val_hole({ tree: [], htab: [], holes: $holes, handlers: [], mounts: [], branches: 0, ncols: $ncols, kreads: Sig.empty, adoption_problem: "", initial_problem: "" }, { kind: 2, value: v, part: Whole, extra: put_attribute_name(put_path([], 2, path), resolve_attribute(name, tag)), counter: 0, evaluated: True })
						$htab = $htab.concat(r.htab)
						$holes = r.holes
						$ncols = r.ncols
					}
					Part(name, { nth, all }) => {
						v = Box.unbox(all)
						r = val_hole({ tree: [], htab: [], holes: $holes, handlers: [], mounts: [], branches: 0, ncols: $ncols, kreads: Sig.empty, adoption_problem: "", initial_problem: "" }, { kind: 2, value: v, part: Part(narrow(nth, "attributes of one reading")), extra: put_attribute_name(put_path([], 2, path), resolve_attribute(name, tag)), counter: 0, evaluated: True })
						$htab = $htab.concat(r.htab)
						$holes = r.holes
						$ncols = r.ncols
					}
					Property(index, encoded) => {
						r = val_hole({ tree: [], htab: [], holes: $holes, handlers: [], mounts: [], branches: 0, ncols: $ncols, kreads: Sig.empty, adoption_problem: "", initial_problem: "" }, { kind: 6, value: Core.const(Present(encoded)), part: Whole, extra: put_path([], 6, path).append(index), counter: property_row(index).counter, evaluated: False })
						$htab = $htab.concat(r.htab)
						$holes = r.holes
						$ncols = r.ncols
					}
					PropertyV(index, held) => {
						value = Box.unbox(held)
						r = val_hole({ tree: [], htab: [], holes: $holes, handlers: [], mounts: [], branches: 0, ncols: $ncols, kreads: Sig.empty, adoption_problem: "", initial_problem: "" }, { kind: 6, value: value.map(|encoded| Present(encoded)), part: Whole, extra: put_path([], 6, path).append(index), counter: property_row(index).counter, evaluated: True })
						$htab = $htab.concat(r.htab)
						$holes = r.holes
						$ncols = r.ncols
					}
					On(ev, handler) => {
						bound = bind_row_echo(handler, $holes)
						match bound.echo {
							NoEcho => {}
							Echo(_) | Edit(_) => {
								(kept, width) = keep_echo_column($holes, $ncols)
								$holes = kept
								$ncols = width
							}
						}
						$htab = put_u32(put_str(put_u16(put_path($htab, 3, path), narrow_u16($handlers.len(), "event handler count")), ev.event).append(ev.kind), ev.policies)
						$holes = $holes.append({ is_observation: ev.kind == 7 or ev.kind == 8, evaluated: False, kind: 3, mask: Sig.empty, smask: Sig.empty, selector: no_selector({}), part: Whole, read: |_| Absent, col: $handlers.len(), live: False, ctl: 0, value_control: False, property: 0 })
						$handlers = $handlers.append(bound)
					}
					Ref(held) => {
						value = Box.unbox(held)
						r = val_hole({ tree: [], htab: [], holes: $holes, handlers: [], mounts: [], branches: 0, ncols: $ncols, kreads: Sig.empty, adoption_problem: "", initial_problem: "" }, { kind: 5, value: value.map(|encoded| Present(encoded)), part: Whole, extra: put_path([], 5, path), counter: if (value_control) 1 else 0, evaluated: True })
						$htab = $htab.concat(r.htab)
						$holes = r.holes
						$ncols = r.ncols
					}
				}
			}
			$tree = $tree.append(narrow(kids.len(), "children of one element"))
			$p = { tree: $tree, htab: $htab, holes: $holes, handlers: $handlers, mounts, branches, ncols: $ncols, kreads, adoption_problem, initial_problem }
			var $i = 0.U8
			for kid in kids {
				$p = compile_elem($p, kid, path.append({ container, index: $i }), depth, site, placed, children_context)
				$i = $i + 1
			}
			$p
		}
		Placed(allowed, child) => {
			check_parent(allowed, enclosing, site)
			compile_elem(plan, child, path, depth, site, placed, enclosing)
		}
		Reporting(_, child) => compile_elem(plan, child, path, depth, site, placed, enclosing)
		Comment(value) => {
			check_construction_text(enclosing.construction, { value: "", site, placement: "${placed} (comment)" })
			{ ..plan, tree: put_str(plan.tree.append(3), value) }
		}
		Fragment(_) => crash "internal: a fragment is only a dynamic branch, never a row template node"
		Text(s) => {
			check_construction_text(enclosing.construction, { value: s, site, placement: placed })
			{ tree, htab, holes, handlers, mounts, branches, ncols, kreads, adoption_problem, initial_problem } = plan
			{ tree: put_str(tree.append(2), s), htab, holes, handlers, mounts, branches, ncols, kreads, adoption_problem, initial_problem }
		}
		TextV(v) => {
			check_construction_text(enclosing.construction, { value: "", site, placement: placed })
			check_text_hole(enclosing.construction, { varies: Sig.any_bit(eff_mask(v)), site, placement: placed })
			checked = checked_text_read(v.read, { context: enclosing.construction, site, placement: placed })
			{ tree, htab, holes, handlers, mounts, branches, ncols, kreads, adoption_problem, initial_problem } = plan
			t2 = put_str(tree.append(2), "")
			val_hole({ tree: t2, htab, holes, handlers, mounts, branches, ncols, kreads, adoption_problem, initial_problem }, { kind: 1, value: { ..v.map(|encoded| Present(encoded)), read: |context| Present(checked(context)) }, part: Whole, extra: put_path([], 1, path), counter: 0, evaluated: True })
		}
		Site(m, rf) => {
			check_construction_text(enclosing.construction, { value: "", site, placement: "${placed} (nested site anchor)" })
			{ tree, htab, holes, handlers, mounts, branches, ncols, kreads, adoption_problem, initial_problem } = plan
			{ tree: put_str(tree.append(2), ""), htab: put_path(htab, 4, path), holes: holes.append(bind_hole(mounts.len())), handlers, mounts: mounts.append(Whole(mount_in_context(m, enclosing))), branches, ncols, kreads: Sig.mask_or(kreads, rf(depth)), adoption_problem, initial_problem }
		}
		Branching(choice) => {
			check_construction_text(enclosing.construction, { value: "", site, placement: "${placed} (nested site anchor)" })
			{ tree, htab, holes, handlers, mounts, branches, ncols, kreads, adoption_problem, initial_problem } = plan
			{ tree: put_str(tree.append(2), ""), htab: put_path(htab, 4, path), holes: holes.append(bind_hole(mounts.len())), handlers, mounts: mounts.append(Choice({ branches: Box.box(choice), enclosing, first: branches })), branches: branches + choice.count, ncols, kreads: Sig.mask_or(kreads, branch_reads(choice, choice.mask, choice.count, depth)), adoption_problem, initial_problem }
		}
	}
}

## The placeholder of the nested site at `at` among a template's `mounts`.
bind_hole : U64 -> RHole(ctx)
bind_hole = |at| { is_observation: False, evaluated: False, kind: 4, mask: Sig.empty, smask: Sig.empty, selector: no_selector({}), part: Whole, read: |_| Absent, col: at, live: False, ctl: 0, value_control: False, property: 0 }

## Compile an `each` row template for the each site at `site`.
compile : Elem(ctx), U64, List(U32), Str, Enclosing -> Plan(ctx)
compile = |elem, depth, site, kind, enclosing| {
	match elem {
		Element(_, _, _) => compile_elem(plan_empty({}), elem, [], depth, site, " in the row template of ${kind}", enclosing)
		Placed(allowed, child) => {
			check_parent(allowed, enclosing, site)
			compile(child, depth, site, kind, enclosing)
		}
		_ => crash "contract: ${kind} row template must be a single element at site ${show_path(site)}"
	}
}

template_bytes : Plan(ctx) -> List(U8)
template_bytes = |plan| put_u16(plan.tree, narrow_u16(plan.holes.len(), "hole count")).concat(plan.htab)

## ------------------------------------------------------------------
## The branches in a row (design.md, "A branch in a row"). A branch of a
## `when` or `switch` in a row's template has a template of its own, so that
## a row fills it in with one INST where it would describe and mount it.

## What stands at a nested site of a template. `first` is where the templates
## of a choice's branches begin among those of its rows ([Cols]' `made`).
Nested(ctx) := [Whole(Mount(ctx)), Choice({ branches : Box(Branches(ctx)), enclosing : Enclosing, first : U64 })]

## The template of one branch. A branch that no row has shown is `Unmade`,
## and `Outside` is one that no template can hold ([template_holes]), which
## each row mounts as a page does.
Made(r) := [Unmade, Outside, Made({ id : U32, plan : Plan(r), readers : Readers })]

## The nested site of one row. `Gone` stands in its place while it is out.
Kid(r) := [Gone, Plain(Inst(r)), Branch(ShownBranch(r))]

## The branch a choice shows in one row. `adopted` and `fresh` are as for a
## site of branches on a page ([branches_inst]).
ShownBranch(r) : {
	choice : { branches : Box(Branches(r)), enclosing : Enclosing, first : U64 },
	at : U64,
	adopted : Adopted(r),
	fresh : Bool,
	body : [Mounted(Block(r)), Filled(FilledBranch(r))],
}

## A branch filled in from its template: its element, the ids its template
## binds (its nested sites' and then its references'), what each hole that can
## change last showed, by column, and its own nested sites.
FilledBranch(r) : { node : U32, binds : List(U32), lasts : List([Absent, Present(Str)]), kids : List(Kid(r)) }

## What every site nested in the rows of one site mounts with.
RowScope : { depth : U64, cap : Sig.Mask, over : Sig.Mask }

## Where a nested site is: below `above`, in a row's slot or directly, and the
## text node it stands before. Its path is made only when something needs it.
Place : { above : List(U32), slot : [NoSlot, Slot(U32)], child : U32, anchor : U32 }

path_of : Place -> List(U32)
path_of = |{ above, slot, child, .. }| match slot {
	Slot(row) => above.concat([row, child])
	NoSlot => above.append(child)
}

## A nested site can read any layer below the row, which no row above it knows.
## The cells that it reads are in `kreads`: named as every cell, a write of any of
## them would take the turn into every row.
row_scope : EachCfg(r, find) -> RowScope
row_scope = |cfg| { depth: cfg.depth, cap: Sig.mask_or(cfg.plan.kreads, Sig.without(Sig.all_layer_bits, Sig.upto(cfg.depth))), over: cfg.over }

## The holes a template of `elem` would have, or why it can have none. A
## template counts an element's attributes, children and path depth in single
## bytes and its holes and row handlers in two bytes, where a page has no such
## limit. It also
## has no place for a control that reports what a person did to it, for what a
## view reports on its parent, or for a dialog that is shown, whose order the
## row keeps.
template_holes : Elem(ctx), U64 -> Try(U64, [NoTemplate])
template_holes = |elem, above| match elem {
	Element(_, attrs, kids) => {
		if kids.len() > 255 or attrs.len() > 255 or above >= 255 {
			return Err(NoTemplate)
		}
		var $holes = 0.U64
		for attr in attrs {
			match attr {
				Static(_, _) => {}
				On(event, handler) => {
					paired = match handler.echo {
						NoEcho => False
						_ => True
					}
					if paired or event.kind == 7 or event.kind == 8 or event.policies.bitwise_and(16) != 0 {
						return Err(NoTemplate)
					}
					$holes = $holes + 1
				}
				Property(index, _) | PropertyV(index, _) => {
					if index == 6 or index == 7 {
						return Err(NoTemplate)
					}
					$holes = $holes + 1
				}
				Dyn(_, _) | Part(_, _) | Ref(_) => {
					$holes = $holes + 1
				}
				KeyOn(_) | ShownOn(_) | EditedOn(_) | Several(_) => return Err(NoTemplate)
			}
		}
		for kid in kids {
			$holes = $holes + template_holes(kid, above + 1)?
		}
		if ($holes > 65_535) Err(NoTemplate) else Ok($holes)
	}
	Placed(_, child) => template_holes(child, above)
	Text(_) => Ok(0)
	TextV(_) => Ok(1)
	Comment(_) | Site(_, _) | Branching(_) if above == 0 => Err(NoTemplate)
	Comment(_) => Ok(0)
	Site(_, _) | Branching(_) => Ok(1)
	Reporting(_, _) | Fragment(_) => Err(NoTemplate)
}

## Make the template of the branch at `at` of a choice, and send it.
make_branch : ShownChoice(r), U64, List(Made(r)), RowScope, Place, Tx -> (Made(r), List(Made(r)), Tx)
make_branch = |choice, at, made, scope, place, tx| {
	index = choice.first + at
	site = path_of(place)
	plan = match (Box.unbox(choice.branches).tell)(About(at, TemplateIn({ branches: made.len(), depth: scope.depth, site, enclosing: choice.enclosing }))) {
		Template(Ok(made_now)) => made_now
		Template(Err(NoTemplate)) => return (Outside, made.set(index, Outside) ?? crash "internal: Core.make_branch: branch", tx)
		_ => crash "internal: Core.make_branch: answer"
	}
	if tx.fx.startup.pending and !plan.initial_problem.is_empty() {
		crash "contract: ${plan.initial_problem} at site ${show_path(site)}"
	}
	if tx.fx.startup.adopting and !plan.adoption_problem.is_empty() {
		crash "contract: ${plan.adoption_problem} at site ${show_path(site)}"
	}
	# No route goes through the id's path: a branch's element has its own.
	(id, tx1) = alloc_site(tx, [])
	bytes = template_bytes(plan)
	tx2 = emit_op(tx1, 7, |c| put_u32(put_u32(c, id), bytes.len().to_u32_wrap()).concat(bytes))
	entry = Made({ id, plan, readers: template_readers(plan.holes, scope.depth) })
	grown = made.concat(List.repeat(Unmade, plan.branches - made.len()))
	(entry, grown.set(index, entry) ?? crash "internal: Core.make_branch: branch", tx2)
}

ShownChoice(r) : { branches : Box(Branches(r)), enclosing : Enclosing, first : U64 }

## Release the ids of the templates with the site whose rows used them.
free_made : List(Made(r)), Tx -> Tx
free_made = |made, tx| made.fold(
	tx,
	|acc, entry| match entry {
		Made({ id, .. }) => free_site(acc, id)
		_ => acc
	},
)

## Mount one nested site of a row, or of a branch in one, before its anchor.
place_nested : Nested(r), List(Made(r)), r, RowScope, Place, Tx -> (Kid(r), Sig.Mask, List(Made(r)), Tx)
place_nested = |nested, made, env, scope, place, tx| match nested {
	Whole(Mount(mount)) => {
		(inst, reads, tx1) = mount(env, { depth: scope.depth, path: path_of(place), parent: 0, reports_to: 0, before: place.anchor, sole: False, cap: scope.cap, over: scope.over, enclosing: root_enclosing }, tx)
		(Plain(inst), reads, made, tx1)
	}
	Choice(choice) => {
		branches = Box.unbox(choice.branches)
		at = branch_in_row(branches, env, place)
		(body, made2, tx1) = show_branch(choice, at, made, env, scope, place, bump(count_evals(tx, 1), w_scopes_created, 1))
		(Branch({ choice, at, adopted: no_orphans(), fresh: True, body }), scope.cap, made2, acts_on(tx1, Sig.mask_or(scope.over, branches.mask)))
	}
}

branch_in_row : Branches(r), r, Place -> U64
branch_in_row = |branches, env, place| match (branches.tell)(Which(env)) {
	At(Ok(at)) => at
	_ => branch_at(branches, env, path_of(place))
}

show_branch : ShownChoice(r), U64, List(Made(r)), r, RowScope, Place, Tx -> ([Mounted(Block(r)), Filled(FilledBranch(r))], List(Made(r)), Tx)
show_branch = |choice, at, made, env, scope, place, tx| {
	(entry, made1, tx1) = match made.get(choice.first + at) ?? crash "internal: Core.show_branch: branch" {
		Unmade => make_branch(choice, at, made, scope, place, tx)
		known => (known, made, tx)
	}
	match entry {
		Made(_) => {
			(filled, made2, tx2) = fill_branch(choice.first + at, made1, env, scope, place, tx1)
			(Filled(filled), made2, tx2)
		}
		_ => {
			(block, tx2) = (Box.unbox(choice.branches).mount)(at, env, { depth: scope.depth, path: path_of(place), before: place.anchor, scope: { cap: scope.cap, over: scope.over, enclosing: choice.enclosing } }, tx1)
			(Mounted(block), made1, tx2)
		}
	}
}

## Fill in one branch from its template, the one at `index`: emit INST before
## the anchor, and mount its nested sites. `place_row` does the same for a row.
fill_branch : U64, List(Made(r)), r, RowScope, Place, Tx -> (FilledBranch(r), List(Made(r)), Tx)
fill_branch = |index, made, env, scope, place, tx| {
	{ id, plan, .. } = made_at(made, index)
	(node, tx0) = alloc_id(tx)
	path = if (plan.handlers.is_empty() and plan.mounts.is_empty() and !plan.holes.any(|hole| hole.kind == 5)) [] else path_of(place)
	{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe } = if (plan.handlers.is_empty()) tx0 else set_route(tx0, node, path, 0)
	var $c = put_u32(put_u32(put_u32(put_u32(cmds.append(1), node), 0), place.anchor), id)
	var $t = { cmds: [], next, free, routes, work, paths, site_free, observations, fx, probe }
	var $lasts = if (plan.ncols == 0) [] else List.with_capacity(plan.ncols)
	var $binds = []
	var $evals = 0.U64
	# What the reading of the parts at hand gave.
	var $values = []
	var $at = 0.U64
	while $at < plan.holes.len() {
		hole = plan.holes.get($at) ?? crash "internal: Core.fill_branch: hole"
		if hole.kind == 4 {
			(bid, t1) = alloc_id($t)
			$t = t1
			$c = put_u32($c, bid)
			$binds = $binds.append(bid)
		} else if hole.kind != 3 {
			worked = match hole.part {
				Whole => hole.evaluated
				Part(nth) => nth == 0
			}
			v = match hole.part {
				Whole => one_value((hole.read)(env))
				Part(nth) => {
					if worked {
						$values = every_value((hole.read)(env))
					}
					part_value($values, nth.to_u64())
				}
			}
			$evals = $evals + if (worked) 1 else 0
			$c = if hole.kind == 5 {
				(bid, t1) = alloc_id($t)
				$t = with_fx(t1, |fx1| add_ref(fx1, { name: observed_text(v), node: bid, path: path.append($at.to_u32_wrap()), value_control: hole.value_control }))
				$binds = $binds.append(bid)
				put_u32($c, bid)
			} else if hole.kind == 2 {
				put_presence($c, v)
			} else {
				$t = bump($t, hole.ctl, if (hole.ctl == 0) 0 else 1)
				put_str($c, observed_text(v))
			}
			if hole.live {
				$lasts = $lasts.append(v)
			}
		}
		$at = $at + 1
	}
	var $made = made
	var $kids = if (plan.mounts.is_empty()) [] else List.with_capacity(plan.mounts.len())
	var $tx = bump(count_evals({ ..$t, cmds: $c }, $evals), w_branches_filled, 1)
	(sites, _) = bound_ids(plan, $binds)
	var $j = 0.U64
	while $j < plan.mounts.len() {
		nested = plan.mounts.get($j) ?? crash "internal: Core.fill_branch: site"
		(kid, _, made1, t1) = place_nested(nested, $made, env, scope, { above: path, slot: NoSlot, child: $j.to_u32_wrap(), anchor: sites.get($j) ?? crash "internal: Core.fill_branch: bind" }, $tx)
		$kids = $kids.append(kid)
		$made = made1
		$tx = t1
		$j = $j + 1
	}
	({ node, binds: $binds, lasts: $lasts, kids: $kids }, $made, $tx)
}

## Bring one nested site of a row up to date.
change_kid : Kid(r), List(Made(r)), r, Sig.Pass, RowScope, Place, Tx -> (Kid(r), List(Made(r)), Tx)
change_kid = |kid, made, env, pass, scope, place, tx| match kid {
	Gone => crash "internal: Core.change_kid: site"
	Plain(inst) => {
		(next, _, tx1) = call(inst, env, Changed(pass), tx)
		(Plain(next), made, tx1)
	}
	Branch({ choice, at, adopted, fresh, body }) => {
		branches = Box.unbox(choice.branches)
		if Sig.meets(pass, branches.mask) {
			now = branch_in_row(branches, env, place)
			tx1 = probe_note(count_evals(tx, 1), Chose({ kept: now == at }))
			if now == at {
				(body2, made2, tx2) = refresh_branch(body, choice.first + at, made, env, pass, scope, place, tx1)
				(Branch({ choice, at, adopted, fresh, body: body2 }), made2, tx2)
			} else {
				(left, tx2) = dispose_branch(body, env, True, bump(bump(tx1, w_scopes_disposed, 1), w_scopes_created, 1))
				kept = if (left.is_empty()) tx2 else fx_adopt(tx2, path_of(place), left)
				(body2, made2, tx3) = show_branch(choice, now, made, env, scope, place, kept)
				(Branch({ choice, at: now, adopted: if (left.is_empty()) adopted else adopts(adopted, left), fresh: True, body: body2 }), made2, tx3)
			}
		} else {
			(body2, made2, tx2) = refresh_branch(body, choice.first + at, made, env, pass, scope, place, tx)
			(Branch({ choice, at, adopted, fresh, body: body2 }), made2, tx2)
		}
	}
}

## Evaluate the holes of a branch that read what changed, then its nested
## sites. `settle` does the same for a row's own holes.
refresh_branch : [Mounted(Block(r)), Filled(FilledBranch(r))], U64, List(Made(r)), r, Sig.Pass, RowScope, Place, Tx -> ([Mounted(Block(r)), Filled(FilledBranch(r))], List(Made(r)), Tx)
refresh_branch = |body, index, made, env, pass, scope, place, tx| match body {
	Mounted(block) => {
		(next, tx1) = refresh(block, env, pass, tx)
		(Mounted(next), made, tx1)
	}
	Filled({ node, binds, lasts, kids }) => {
		{ plan, readers, .. } = made_at(made, index)
		(all, mask) = match pass {
			Turn(m) => (Bool.False, m)
			Check => (Bool.True, Sig.every)
		}
		{ selection, steps } = if (all) { selection: Everybody, steps: 0 } else Readers.select(readers, mask)
		var $lasts = lasts
		var $tx = tx
		var $tested = steps
		var $evals = 0.U64
		# As in `settle`: what the reading of several attributes gave.
		var $values = []
		var $values_of = Readers.beyond
		var $here = Readers.first(selection, Readers.beyond)
		while $here.at < plan.holes.len() {
			at = $here.at
			hole = plan.holes.get(at) ?? crash "internal: Core.refresh_branch: hole"
			if hole.live and (all or Sig.intersects(Sig.mask_or(hole.mask, hole.smask), mask)) {
				again = match hole.part {
					Whole => Bool.True
					Part(nth) => $values_of != at - nth.to_u64()
				}
				v = match hole.part {
					Whole => one_value((hole.read)(env))
					Part(nth) => {
						if again {
							$values = every_value((hole.read)(env))
							$values_of = at - nth.to_u64()
						}
						part_value($values, nth.to_u64())
					}
				}
				old = $lasts.get(hole.col) ?? crash "internal: Core.refresh_branch: last"
				$evals = $evals + if (again) 1 else 0
				$tx = probe_note($tx, Evaluated({ node, hole: at, carried: mask, kept: v == old }))
				if v != old {
					$tx = if hole.kind == 5 {
						(_, refs) = bound_ids(plan, binds)
						id = refs.get(hole.ctl) ?? crash "internal: Core.refresh_branch: reference"
						path = path_of(place).append(at.to_u32_wrap())
						with_fx($tx, |fx| add_ref(drop_name(fx, { node: id, name: observed_text(old), path }), { name: observed_text(v), node: id, path, value_control: hole.value_control }))
					} else {
						op = if (hole.kind == 1) 2 else if (hole.kind == 6) 22 else 3
						emit_op(bump($tx, hole.ctl, if (hole.ctl == 0) 0 else 1), op, |c| if (hole.kind == 2) put_presence(put_u16(put_u32(c, node), at.to_u16_wrap()), v) else put_str(put_u16(put_u32(c, node), at.to_u16_wrap()), observed_text(v)))
					}
					$lasts = $lasts.set(hole.col, v) ?? crash "internal: Core.refresh_branch: last"
				}
			}
			$tested = $tested + 1
			$here = Readers.next(selection, Readers.beyond, $here)
		}
		var $made = made
		var $kids = kids
		if !$kids.is_empty() {
			(sites, _) = bound_ids(plan, binds)
			above = path_of(place)
			var $j = 0.U64
			while $j < $kids.len() {
				{ list, prev } = $kids.replace($j, Gone) ?? crash "internal: Core.refresh_branch: site"
				(kid, made1, tx1) = change_kid(prev, $made, env, pass, scope, { above, slot: NoSlot, child: $j.to_u32_wrap(), anchor: sites.get($j) ?? crash "internal: Core.refresh_branch: bind" }, probe_note($tx, Entered($j)))
				$kids = list.set($j, kid) ?? crash "internal: Core.refresh_branch: site"
				$made = made1
				$tx = probe_note(tx1, Left)
				$j = $j + 1
			}
			$tested = $tested + $j
		}
		(Filled({ node, binds, lasts: $lasts, kids: $kids }), $made, bump(count_evals($tx, $evals), w_readers_tested, $tested))
	}
}

made_at : List(Made(r)), U64 -> { id : U32, plan : Plan(r), readers : Readers }
made_at = |made, index| match made.get(index) {
	Ok(Made(entry)) => entry
	_ => crash "internal: Core.made_at: a branch filled in without its template"
}

## The bound ids of a filled branch: those of its nested sites and those of
## its references, each in the order of the template's holes.
bound_ids : Plan(r), List(U32) -> (List(U32), List(U32))
bound_ids = |plan, binds| {
	if plan.mounts.is_empty() {
		return ([], binds)
	}
	if plan.mounts.len() == binds.len() {
		return (binds, [])
	}
	var $sites = []
	var $refs = []
	var $at = 0.U64
	for hole in plan.holes {
		if hole.kind == 4 or hole.kind == 5 {
			id = binds.get($at) ?? crash "internal: Core.bound: id"
			if hole.kind == 4 {
				$sites = $sites.append(id)
			} else {
				$refs = $refs.append(id)
			}
			$at = $at + 1
		}
	}
	($sites, $refs)
}

## Dispose the nested site of a row whose element goes with it.
dispose_kid : Kid(r), r, Tx -> (List(Orphan(r)), Tx)
dispose_kid = |kid, env, tx| match kid {
	Gone => crash "internal: Core.dispose_kid: site"
	Plain(inst) => {
		(_, out, tx1) = call(inst, env, Dispose(False), tx)
		(orphans_of(out), tx1)
	}
	Branch({ adopted, body, .. }) => {
		(left, tx1) = dispose_branch(body, env, False, bump(tx, w_scopes_disposed, 1))
		(orphans_in(adopted).concat(left), tx1)
	}
}

dispose_branch : [Mounted(Block(r)), Filled(FilledBranch(r))], r, Bool, Tx -> (List(Orphan(r)), Tx)
dispose_branch = |body, env, remove, tx| match body {
	Mounted(block) => dispose_block(block, env, remove, tx)
	Filled({ node, binds, kids, .. }) => {
		var $tx = tx
		var $left = []
		var $kids = kids
		var $j = 0.U64
		while $j < $kids.len() {
			{ list, prev } = $kids.replace($j, Gone) ?? crash "internal: Core.dispose_branch: site"
			(orphans, tx1) = dispose_kid(prev, env, $tx)
			if !orphans.is_empty() {
				$left = $left.concat(orphans)
			}
			$kids = list
			$tx = tx1
			$j = $j + 1
		}
		var $at = 0.U64
		while $at < binds.len() {
			$tx = free_id($tx, binds.get($at) ?? crash "internal: Core.dispose_branch: id")
			$at = $at + 1
		}
		released = release_node($tx, node)
		removed = if (remove) emit_op(released, 5, |c| put_u32(c, node)) else released
		($left, free_id(removed, node))
	}
}

## What comes down a path to a nested site of a row.
Arriving : { path : List(U32), pos : U64, handler : U32, payload : Payload }

## Route an event into a nested site of a row, as [branches_inst] does for a
## site of branches on a page.
fire_nested : Kid(r), List(Made(r)), r, Arriving, Tx -> (Kid(r), Out(r), Tx)
fire_nested = |kid, made, env, arriving, tx| match kid {
	Gone => crash "internal: Core.fire_nested: site"
	Plain(inst) => {
		(next, out, tx1) = call(inst, env, Fire(arriving.path, arriving.pos, arriving.handler, arriving.payload), tx)
		(Plain(next), out, tx1)
	}
	Branch({ choice, at, adopted, fresh, body }) => {
		{ path, pos, handler, payload } = arriving
		if walk_stops(payload, fresh) {
			return (Branch({ choice, at, adopted, fresh, body }), Pending(env, Sig.none), tx)
		}
		match leaf_fx(path, pos, payload) {
			Ok(arrived) => {
				(adopted2, out, tx1) = adopt_deliver(adopted, env, arrived, path, tx)
				(Branch({ choice, at, adopted: adopted2, fresh: False, body }), out, tx1)
			}
			Err(_) => {
				(body2, out, tx1) = match body {
					Mounted(block) => {
						(block2, answered, t1) = match fire_target(block, path, pos) {
							Leaf => fire_leaf(block, env, handler, payload, path, tx)
							Kid => fire_kid(block, env, path, pos, handler, payload, tx)
							Miss => (block, Pending(env, Sig.none), tx)
						}
						(Mounted(block2), answered, t1)
					}
					Filled(filled) => {
						(filled2, answered, t1) = fire_filled(filled, choice.first + at, made, env, arriving, tx)
						(Filled(filled2), answered, t1)
					}
				}
				(Branch({ choice, at, adopted, fresh: False, body: body2 }), out, tx1)
			}
		}
	}
}

fire_filled : FilledBranch(r), U64, List(Made(r)), r, Arriving, Tx -> (FilledBranch(r), Out(r), Tx)
fire_filled = |{ node, binds, lasts, kids }, index, made, env, arriving, tx| {
	{ path, pos, handler, payload } = arriving
	if pos >= path.len() {
		match made_at(made, index).plan.handlers.get(handler.to_u64()) {
			Ok(found) if fires(payload) => {
				(next, wrote) = (found.run)(env, payload, path)
				({ node, binds, lasts, kids }, Pending(next, wrote), tx)
			}
			_ => ({ node, binds, lasts, kids }, Pending(env, Sig.none), tx)
		}
	} else {
		j = (path.get(pos) ?? 0).to_u64()
		if j < kids.len() {
			{ list, prev } = kids.replace(j, Gone) ?? crash "internal: Core.fire_filled: site"
			(kid, out, tx1) = fire_nested(prev, made, env, { path, pos: pos + 1, handler, payload }, probe_note(tx, Entered(j)))
			({ node, binds, lasts, kids: list.set(j, kid) ?? crash "internal: Core.fire_filled: site" }, out, probe_note(tx1, Left))
		} else {
			({ node, binds, lasts, kids }, Pending(env, Sig.none), tx)
		}
	}
}

## One nested site's answer to `Describe`.
describe_kid : Kid(r), List(Made(r)), r, { depth : U64, cap : Sig.Mask }, Tx -> Tx
describe_kid = |kid, made, env, scope, tx| match kid {
	Gone => crash "internal: Core.describe_kid: site"
	Plain(inst) => {
		(_, _, tx1) = call(inst, env, Describe, tx)
		tx1
	}
	Branch({ choice, at, adopted, body, .. }) => {
		branches = Box.unbox(choice.branches)
		opened = probe_note(probe_note(tx, AtSite({ kind: branches.kind, depth: scope.depth, waiting: False, own: branches.mask, cap: scope.cap })), Adopted(orphan_ids(orphans_in(adopted))))
		match body {
			Mounted(block) => describe_block(block, env, opened)
			Filled({ node, binds, lasts, kids }) => {
				{ plan, .. } = made_at(made, choice.first + at)
				var $tx = probe_note(probe_note(opened, BlockReads(scope.cap)), NodesHeld([node].concat(binds)))
				for hole in plan.holes {
					if hole.live {
						$tx = probe_note($tx, HoleHeld({ node, mask: Sig.mask_or(hole.mask, hole.smask), dirty: False, last: last_text(lasts.get(hole.col) ?? Absent) }))
					}
				}
				var $kids = kids
				var $j = 0.U64
				while $j < $kids.len() {
					{ list, prev } = $kids.replace($j, Gone) ?? crash "internal: Core.describe_kid: site"
					$tx = probe_note(describe_kid(prev, made, env, scope, probe_note($tx, ChildAt({ index: $j, reads: scope.cap }))), Close)
					$kids = list
					$j = $j + 1
				}
				$tx
			}
		}
	}
}

## ------------------------------------------------------------------
## The each site, and the rows it shares with the view site.

## Fixed per site that draws rows. `key` is how the site knows a row: for
## an `each` site, the function from an item to its text key, which the
## site's key index finds rows by; for a view site nothing (`{}`), since it
## finds a row by the table's own key in an index it keeps itself.
EachCfg(r, key) : {
	site : U32,
	parent : U32,
	anchor : U32,
	sole : Bool,
	depth : U64,

	## What chooses the rows, and what the derives above a row read.
	source : Sig.Mask,
	over : Sig.Mask,
	path : List(U32),
	key : key,
	plan : Plan(r),
	dynamic : Bool,
	outer_mask : Sig.Mask,
	sel_mask : Sig.Mask,
	# Where the readers among the template's holes are, for every row.
	readers : Readers,
}

## The live shown addresses of a row retain show-intent order. Exact command
## addresses are bounded integers, reused only after the old entry is removed.
ShownMap : {
	owners : Dict(U32, List(U64)),
	entries : Dict(U64, ShownEntry),
	first : U64,
	last : U64,
}

ShownEntry : { node : U32, target : ShownTarget, property : U8, value : Str, prev : U64, next : U64 }

shown_empty : ShownMap
shown_empty = { owners: Dict.empty(), entries: Dict.empty(), first: 0, last: 0 }

shown_address : U32, ShownTarget -> U64
shown_address = |node, target| match target {
	PlainProp => node.to_u64().shl_wrap(17).bitwise_or(65_536)
	RowHole(hole) => node.to_u64().shl_wrap(17).bitwise_or(hole.to_u64())
}

## Unlink one known entry without walking any other shown descendant.
shown_unlink : ShownMap, U64 -> ShownMap
shown_unlink = |shown, address| {
	entry = shown.entries.get(address) ?? return shown
	var $entries = shown.entries.remove(address)
	if entry.prev != 0 {
		previous = $entries.get(entry.prev) ?? crash "internal: Core.shown_unlink: shown previous link"
		$entries = $entries.insert(entry.prev, { ..previous, next: entry.next })
	}
	if entry.next != 0 {
		following = $entries.get(entry.next) ?? crash "internal: Core.shown_unlink: shown next link"
		$entries = $entries.insert(entry.next, { ..following, prev: entry.prev })
	}
	{
		..shown,
		entries: $entries,
		first: if entry.prev == 0 {
			entry.next
		} else {
			shown.first
		},
		last: if entry.next == 0 {
			entry.prev
		} else {
			shown.last
		},
	}
}

## One owner has at most the template's 65535 holes, or one plain PROP.
shown_remove : ShownMap, U32, ShownTarget -> ShownMap
shown_remove = |shown, node, target| {
	address = shown_address(node, target)
	keys = shown.owners.get(node) ?? return shown
	owners = shown.owners.remove(node)
	kept = keys.keep_if(|key| key != address)
	shown_unlink(
		{
			..shown,
			owners: if kept.is_empty() {
				owners
			} else {
				owners.insert(node, kept)
			},
		},
		address,
	)
}

shown_record : ShownMap, { node : U32, target : ShownTarget, property : U8, value : Str } -> ShownMap
shown_record = |shown, fact| {
	address = shown_address(fact.node, fact.target)
	match shown.entries.get(address) {
		Ok(entry) => { ..shown, entries: shown.entries.insert(address, { ..entry, value: fact.value }) }
		Err(_) => {
			keys = shown.owners.get(fact.node) ?? []
			owners = shown.owners.remove(fact.node).insert(fact.node, keys.append(address))
			var $entries = shown.entries
			if shown.last != 0 {
				last = $entries.get(shown.last) ?? crash "internal: Core.shown_record: shown last link"
				$entries = $entries.insert(shown.last, { ..last, next: address })
			}
			{
				owners,
				entries: $entries.insert(address, { node: fact.node, target: fact.target, property: fact.property, value: fact.value, prev: shown.last, next: 0 }),
				first: if shown.first == 0 {
					address
				} else {
					shown.first
				},
				last: address,
			}
		}
	}
}

shown_observation : Tx, U32, ShownTarget, U8, [Absent, Present(Str)] -> Tx
shown_observation = |tx, node, target, property, value| {
	if property != 6 and property != 7 {
		return tx
	}
	shown_fact(tx, node, target, property, observed_text(value))
}

shown_fact : Tx, U32, ShownTarget, U8, Str -> Tx
shown_fact = |tx, node, target, property, value| {
	if property != 6 and property != 7 {
		return tx
	}
	shown_nodes = if value == "hidden" or value == "false" {
		tx.observations.shown_nodes
	} else {
		tx.observations.shown_nodes.insert(node, {})
	}
	{ ..tx, observations: { echo: tx.observations.echo, shown: tx.observations.shown.append(SetShown({ node, target, property, value })), shown_nodes } }
}

## The shown column after the changes from `start` on, which are all of the row
## in slot `si`. Most passes show nothing, and then the column isn't written.
row_shown_since : List(ShownMap), U64, U64, Tx -> List(ShownMap)
row_shown_since = |shown, si, start, tx| {
	if start >= tx.observations.shown.len() {
		return shown
	}
	{ list, prev } = shown.replace(si, shown_empty) ?? crash "internal: Core.row_shown_since: column"
	list.set(si, shown_since(prev, start, tx)) ?? crash "internal: Core.row_shown_since: column"
}

shown_since : ShownMap, U64, Tx -> ShownMap
shown_since = |shown, start, tx| {
	var $shown = shown
	var $i = start
	while $i < tx.observations.shown.len() {
		match tx.observations.shown.get($i) ?? crash "internal: Core.shown_since: shown change" {
			DropShown(node) => {
				keys = $shown.owners.get(node) ?? []
				$shown = { ..$shown, owners: $shown.owners.remove(node) }
				for address in keys {
					$shown = shown_unlink($shown, address)
				}
			}
			SetShown(fact) => {
				$shown = if fact.value == "hidden" or fact.value == "false" {
					shown_remove($shown, fact.node, fact.target)
				} else {
					shown_record($shown, fact)
				}
			}
		}
		$i = $i + 1
	}
	$shown
}

clear_row_echo : [NoEcho, Echo({ slot : U32, hole : U64 })], U32 -> [NoEcho, Echo({ slot : U32, hole : U64 })]
clear_row_echo = |pending, slot| match pending {
	Echo(e) if e.slot == slot => NoEcho
	_ => pending
}

## Record the browser fact before invoking the one typed handler. The row's
## ordinary dirty queue settles this one hole even when no layer was written.
row_echo : Cols(r, item), Plan(r), U32, RoutedHandler(r), Payload, List(U32), Tx -> (Cols(r, item), Payload, Tx)
row_echo = |cols, plan, slot, handler, payload, path, tx| match echo_of(handler, payload, path) {
	Unpaired => (cols, payload, tx)
	Shows(echo) => {
		hole = plan.holes.get(echo.hole) ?? crash "internal: Core.row_echo: paired row shown hole"
		si = slot.to_u64()
		{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo: _, rnodes } = cols
		{ list: columns, prev: column } = lasts.replace(hole.col, []) ?? crash "internal: Core.row_echo: paired row shown column"
		lasts2 = columns.set(hole.col, column.set(si, Present(echo.value)) ?? crash "internal: Core.row_echo: paired row shown slot") ?? crash "internal: Core.row_echo: paired row shown column"
		node = rnodes.get(si) ?? crash "internal: Core.row_echo: paired row node"
		start = tx.observations.shown.len()
		t2 = shown_fact(tx, node, RowHole(echo.hole.to_u16_wrap()), echo.property, echo.value)
		shown2 = row_shown_since(shown, si, start, t2)
		dirty2 = if !Sig.any_bit(pend.get(si) ?? Sig.empty) {
			dirty.append(slot)
		} else {
			dirty
		}
		({ items, keys, order, free, index, lasts: lasts2, kids, binds, made, pend, dirty: dirty2, sels, known, kid_mask, dropped, shown: shown2, pending_echo: Echo({ slot, hole: echo.hole }), rnodes }, echo.reported, { ..t2, observations: { ..t2.observations, echo: InRow } })
	}
}

## Moving a row can remove its descendants from the browser's top layer.
## Reassert only the live shown descendants this row owns, after its MOVE.
move_row : Cols(r, item), U32, U32, Tx -> Tx
move_row = |cols, slot, before, tx| {
	node = node_of(cols, slot)
	var $tx = emit_op(tx, 4, |c| put_u32(put_u32(c, node), before))
	shown = cols.shown.get(slot.to_u64()) ?? shown_empty
	var $address = shown.first
	while $address != 0 {
		entry = shown.entries.get($address) ?? crash "internal: Core.move_row: shown move link"
		$tx = match entry.target {
			PlainProp => emit_op($tx, 21, |c| put_str(put_u32(c, entry.node).append(entry.property), entry.value))
			RowHole(hole) => emit_op($tx, 22, |c| put_str(put_u16(put_u32(c, entry.node), hole), entry.value))
		}
		$address = entry.next
	}
	$tx
}

## Typed row columns, indexed by slot (except `order`, by position, and
## `sels`, by hole). An `each` site and a view site hold the same columns.
## `keys` and `index` are an `each` site's: each row's text key and the
## index that finds a row by it. A view site's rows have an empty text key
## and are never in `index`; the site finds them by the table's key in an
## index of its own (`view_inst`).
Cols(r, item) : {
	items : List(item),
	keys : List(Str),
	order : List(U32),
	free : List(U32),
	index : KeyIndex,
	lasts : List(List([Absent, Present(Str)])),
	kids : List(List(Kid(r))),

	## The templates of the branches in the rows, each made when a row first
	## shows it ([Made]). The site's rows share them.
	made : List(Made(r)),
	binds : List(List(U32)),
	pend : List(Sig.Mask),
	dirty : List(U32),
	sels : List(Selector(r)),
	known : Bool,
	kid_mask : Sig.Mask,

	## Rows dropped since the site last took them, with the orphans their
	## nested sites left (admitted requests that outlive the row).
	dropped : List({ key : Str, item : item, orphans : List(Orphan(r)) }),

	## Each slot's shown dialog and popover addresses, in show-intent
	## order, so a move re-emits them in that order without scanning the
	## row (`move_row`). A removed row's map is emptied.
	shown : List(ShownMap),

	## The one row hole a browser echo of an open state marked this turn
	## (`row_echo`): a routed event fires one handler, so a turn echoes at
	## most once. `settle` evaluates it and clears it; removing its row
	## clears it too.
	pending_echo : [NoEcho, Echo({ slot : U32, hole : U64 })],

	## The host node id of each slot's row element (dense node ids,
	## shared with static nodes; routes map them back to site and slot),
	## or 0 for a slot that holds no row (`is_live`).
	rnodes : List(U32),
}

## The columns of a site without a row yet, with room for the `count` that it
## mounts with, so that no column grows while they are placed.
cols_for : Plan(r), U64 -> Cols(r, item)
cols_for = |plan, count| {
	nested = if (plan.mounts.is_empty()) 0 else count
	var $lasts = List.with_capacity(plan.ncols)
	while $lasts.len() < plan.ncols {
		$lasts = $lasts.append(List.with_capacity(count))
	}
	{
		items: List.with_capacity(count),
		keys: List.with_capacity(count),
		order: List.with_capacity(count),
		free: [],
		index: index_empty,
		lasts: $lasts,
		kids: List.with_capacity(nested),
		made: List.repeat(Unmade, plan.branches),
		binds: List.with_capacity(nested),
		pend: List.with_capacity(count),
		dirty: [],
		sels: plan_selectors(plan),
		known: False,
		kid_mask: Sig.empty,
		dropped: [],
		shown: List.with_capacity(count),
		pending_echo: NoEcho,
		rnodes: List.with_capacity(count),
	}
}

## Construction-site path for diagnostics: child positions from the root.
show_path : List(U32) -> Str
show_path = |path| "/${Str.join_with(path.map(|p| p.to_str()), "/")}"

## The diagnostic for a duplicate each key (design.md: duplicate keys are
## errors, not aliases).
dup_key : List(U32), Str -> Str
dup_key = |path, key| "contract: duplicate key \"${key}\" in each at site ${show_path(path)}"

## The node id of a live row.
node_of : Cols(r, item), U32 -> U32
node_of = |cols, slot| cols.rnodes.get(slot.to_u64()) ?? crash "internal: row node"

put_at : List(a), U64, a -> List(a)
put_at = |list, i, v| if (i == list.len()) list.append(v) else (list.set(i, v) ?? crash "internal: Core.put_at: column")

## Create one row of an `each` site before `before`: index its key, then
## place it. Returns the slot.
create_row : EachCfg(r, {}), Cols(r, item), (Str, item -> r), item, Str, U32, Tx -> (Cols(r, item), U32, Tx)
	where [item.is_eq : item, item -> Bool]
create_row = |cfg, cols, env, item, key, before, tx| create_row_h(cfg, cols, env, item, key, before, Err(Unhashed), tx)

## `create_row` given the key's hash when a lookup already computed it.
create_row_h : EachCfg(r, {}), Cols(r, item), (Str, item -> r), item, Str, U32, Try(U64, [Unhashed]), Tx -> (Cols(r, item), U32, Tx)
	where [item.is_eq : item, item -> Bool]
create_row_h = |cfg, cols, env, item, key, before, known_hash, tx| {
	(h, hashes) = match known_hash {
		Ok(kh) => (kh, 0)
		Err(Unhashed) => (hash_str(key), 1)
	}
	slot = next_slot(cols)
	{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes } = cols
	# The index compares with the keys of the rows it holds, never with the
	# slot this row is about to take, so the key column need not hold the
	# new key yet.
	(index2, compares) = index_insert(index, keys, key, h, slot, cfg.path)
	indexed = { items, keys, order, free, index: index2, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }
	place_row(cfg, indexed, env, item, key, before, { hashes, compares }, tx)
}

## The slot the next row placed takes: the last one freed, or a new one.
next_slot : Cols(r, item) -> U32
next_slot = |cols| match cols.free.last() {
	Ok(slot) => slot
	Err(_) => cols.items.len().to_u32_wrap()
}

## Place one row at `next_slot`: fill its columns, emit INST before
## `before` and mount its nested sites. Returns the slot. It does not touch
## the key index: the site that knows how its rows are found does that, an
## `each` site by the row's text `key` (`create_row`) and a view site by the
## table's key (`view_apply`), for which `key` is empty. `keyed` is the key
## index work to count with the row.
place_row : EachCfg(r, find), Cols(r, item), (Str, item -> r), item, Str, U32, { hashes : U64, compares : U64 }, Tx -> (Cols(r, item), U32, Tx)
place_row = |cfg, cols, env, item, key, before, keyed, tx| {
	shown_start = tx.observations.shown.len()
	{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes } = cols
	(slot, free2) = match free.last() {
		Ok(s) => (s, free.drop_last(1))
		Err(_) => (items.len().to_u32_wrap(), free)
	}
	si = slot.to_u64()
	keys2 = put_at(keys, si, key)
	items2 = put_at(items, si, item)
	pend2 = put_at(pend, si, Sig.empty)
	(node, tx0) = alloc_id(tx)
	rnodes2 = put_at(rnodes, si, node)
	row_env = env(key, item)
	{ cmds, next, free: idfree, routes, work, paths, site_free, observations, fx, probe } = set_row_route(tx0, node, cfg.site, slot)
	var $c = put_u32(put_u32(put_u32(put_u32(cmds.append(1), node), cfg.parent), before), cfg.site)
	var $lasts = lasts
	var $sels = sels
	var $ev = 0.U64
	# Control properties carried by INST count as set, like PROP would.
	var $set_value = 0.U64
	var $set_checked = 0.U64
	var $t = { cmds: [], next, free: idfree, routes, work, paths, site_free, observations, fx, probe }
	var $bound = List.repeat(0.U32, cfg.plan.mounts.len())
	var $hi = 0.U64
	# What the reading of the parts at hand gave.
	var $values = []
	while $hi < cfg.plan.holes.len() {
		hole = cfg.plan.holes.get($hi) ?? crash "internal: Core.place_row: hole"
		if hole.kind == 1 or hole.kind == 2 or hole.kind == 6 {
			worked = match hole.part {
				Whole => hole.evaluated
				Part(nth) => nth == 0
			}
			v = match hole.part {
				Whole => one_value((hole.read)(row_env))
				Part(nth) => {
					if worked {
						$values = every_value((hole.read)(row_env))
					}
					part_value($values, nth.to_u64())
				}
			}
			$t = shown_observation($t, node, RowHole($hi.to_u16_wrap()), hole.property, v)
			$ev = $ev + if (worked) 1 else 0
			if hole.ctl == w_set_value {
				$set_value = $set_value + 1
			} else if hole.ctl == w_set_checked {
				$set_checked = $set_checked + 1
			}
			$c = if (hole.kind == 2) put_presence($c, v) else put_str($c, observed_text(v))
			if hole.live {
				{ list, prev } = $lasts.replace(hole.col, []) ?? crash "internal: Core.place_row: lasts"
				$lasts = list.set(hole.col, put_at(prev, si, v)) ?? crash "internal: Core.place_row: lasts"
			}
			if leads(hole) and Sig.any_bit(hole.smask) and !known {
				$sels = $sels.set($hi, observe_selector(hole.selector, row_env)) ?? crash "internal: Core.place_row: sels"
			}
		} else if hole.kind == 5 {
			(bid, t2) = alloc_id($t)
			name = observed_text(one_value((hole.read)(row_env)))
			$t = with_fx(t2, |fx2| add_ref(fx2, { name, node: bid, path: cfg.path.concat([slot, $hi.to_u32_wrap()]), value_control: hole.value_control }))
			$c = put_u32($c, bid)
			$bound = $bound.append(bid)
			$ev = $ev + if (hole.evaluated) 1 else 0
			if hole.live {
				{ list, prev } = $lasts.replace(hole.col, []) ?? crash "internal: Core.place_row: lasts"
				$lasts = list.set(hole.col, put_at(prev, si, Present(name))) ?? crash "internal: Core.place_row: lasts"
			}
			if leads(hole) and Sig.any_bit(hole.smask) and !known {
				$sels = $sels.set($hi, observe_selector(hole.selector, row_env)) ?? crash "internal: Core.place_row: sels"
			}
		} else if hole.is_observation {
			$t = observe_node($t, node)
		} else if hole.kind == 4 {
			(bid, t2) = alloc_id($t)
			$t = t2
			$c = put_u32($c, bid)
			$bound = $bound.set(hole.col, bid) ?? crash "internal: bind index"
		}
		$hi = $hi + 1
	}
	known2 = known or Sig.any_bit(cfg.sel_mask)
	{ cmds: _, next: n3, free: f3, routes: r3, work: w3, paths: p3, site_free: sf3, observations: ob3, fx: fx3, probe: pr3 } = $t
	# One INST (a row and its scope created), its hole evaluations and the
	# key index work of the site that placed it.
	w4 = add_work(add_work(add_work(add_work(add_work(add_work(add_work(w3, 1, 1), w_evals, $ev), w_scopes_created, 1), w_key_hashes, keyed.hashes), w_key_compares, keyed.compares), w_set_value, $set_value), w_set_checked, $set_checked)
	var $tx = { cmds: $c, next: n3, free: f3, routes: r3, work: w4, paths: p3, site_free: sf3, observations: ob3, fx: fx3, probe: pr3 }
	if cfg.dynamic {
		var $insts = List.with_capacity(cfg.plan.mounts.len())
		var $km = kid_mask
		var $j = 0.U64
		var $made = made
		scope = row_scope(cfg)
		while $j < cfg.plan.mounts.len() {
			nested = cfg.plan.mounts.get($j) ?? crash "internal: Core.place_row: site"
			bid = $bound.get($j) ?? crash "internal: Core.place_row: bind"
			(kid, reads, made2, t4) = place_nested(nested, $made, row_env, scope, { above: cfg.path, slot: Slot(slot), child: $j.to_u32_wrap(), anchor: bid }, $tx)
			$insts = $insts.append(kid)
			$km = Sig.mask_or($km, reads)
			$made = made2
			$tx = t4
			$j = $j + 1
		}
		cols2 = { items: items2, keys: keys2, order, free: free2, index, lasts: $lasts, kids: put_at(kids, si, $insts), binds: put_at(binds, si, $bound), made: $made, pend: pend2, dirty, sels: $sels, known: known2, kid_mask: $km, dropped, shown: put_at(shown, si, shown_since(shown_empty, shown_start, $tx)), pending_echo, rnodes: rnodes2 }
		(cols2, slot, $tx)
	} else {
		cols2 = { items: items2, keys: keys2, order, free: free2, index, lasts: $lasts, kids, binds, made, pend: pend2, dirty, sels: $sels, known: known2, kid_mask, dropped, shown: put_at(shown, si, shown_since(shown_empty, shown_start, $tx)), pending_echo, rnodes: rnodes2 }
		(cols2, slot, $tx)
	}
}

## Remove one row of an `each` site: take its key out of the index, then
## release the row. `remove` emits REMOVE.
drop_row : EachCfg(r, find), Cols(r, item), (Str, item -> r), U32, Bool, Tx -> (Cols(r, item), Tx)
drop_row = |cfg, cols, env, slot, remove, tx| {
	{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes } = cols
	unindexed = { items, keys, order, free, index: index_remove(index, slot), lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }
	remove_row(cfg, unindexed, env, slot, remove, tx)
}

## Clear a slot's pending mark when it has one, keeping `pend` uncopied under
## Boxy (`nightly-2026-12-08-e7b92d0`): destructuring `Cols` in a separate
## parameter pattern matches `mark` and avoids touching `pend` for clean rows.
clear_mark : Cols(r, item), U32 -> Cols(r, item)
clear_mark = |cols, slot| {
	si = slot.to_u64()
	if !Sig.any_bit(cols.pend.get(si) ?? Sig.empty) {
		cols
	} else {
		clear_mark_dirty(cols, si)
	}
}

clear_mark_dirty : Cols(r, item), U64 -> Cols(r, item)
clear_mark_dirty = |{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }, si| {
	{ items, keys, order, free, index, lasts, kids, binds, made, pend: pend.set(si, Sig.empty) ?? crash "internal: row marks", dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }
}

## Release one row's storage and nested sites, and forget its node, which
## is what marks its slot as holding no row (`is_live`). `remove` emits
## REMOVE. Like `place_row`, it leaves the key index to the site.
remove_row : EachCfg(r, find), Cols(r, item), (Str, item -> r), U32, Bool, Tx -> (Cols(r, item), Tx)
remove_row = |cfg, cols0, env, slot, remove, tx| {
	{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes: nodes } = clear_mark(cols0, slot)
	si = slot.to_u64()
	key = keys.get(si) ?? crash "internal: Core.remove_row: key"
	node = nodes.get(si) ?? crash "internal: row node"
	rnodes = nodes.set(si, 0) ?? crash "internal: row node"
	# Child scopes and their registrations are disposed before the row's DOM.
	t1 = bump(bump(tx, w_rows_removed, 1), w_scopes_disposed, 1)
	if cfg.dynamic {
		{ list: kl, prev: row_kids } = kids.replace(si, []) ?? crash "internal: Core.remove_row: kids"
		{ list: bl, prev: row_binds } = binds.replace(si, []) ?? crash "internal: Core.remove_row: binds"
		item = items.get(si) ?? crash "internal: Core.remove_row: item"
		row_env = env(key, item)
		var $t = t1
		var $rk = row_kids
		var $j = 0.U64
		var $orph = []
		while $j < $rk.len() {
			{ list: rl, prev: kid } = $rk.replace($j, Gone) ?? crash "internal: Core.remove_row: kid"
			(left, t2) = dispose_kid(kid, row_env, $t)
			$orph = $orph.concat(left)
			$rk = rl
			$t = t2
			$j = $j + 1
		}
		var $at = 0.U64
		while $at < row_binds.len() {
			$t = free_id($t, row_binds.get($at) ?? crash "internal: Core.remove_row: id")
			$at = $at + 1
		}
		$t = release_node($t, node)
		$t = if (remove) emit_op($t, 5, |commands| put_u32(commands, node)) else $t
		$t = free_id($t, node)
		dropped2 = if ($orph.is_empty()) dropped else dropped.append({ key, item, orphans: $orph })
		({ items, keys, order, free: free.append(slot), index, lasts, kids: kl, binds: bl, made, pend, dirty, sels, known, kid_mask, dropped: dropped2, shown: shown.set(si, shown_empty) ?? crash "internal: row shown", pending_echo: clear_row_echo(pending_echo, slot), rnodes }, $t)
	} else {
		released = release_node(t1, node)
		removed = if (remove) emit_op(released, 5, |commands| put_u32(commands, node)) else released
		# Every per-row mark goes with the row, as in the dynamic branch: a
		# browser echo of the row's open state left pending would be settled
		# against the removed slot and address its released node.
		({ items, keys, order, free: free.append(slot), index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown: shown.set(si, shown_empty) ?? crash "internal: row shown", pending_echo: clear_row_echo(pending_echo, slot), rnodes }, free_id(removed, node))
	}
}

## The marks every row of an `each` or view site takes from a pass: the
## bits of the pass its rows read (`reads`, what the template's holes and
## nested sites read) of the layers above the site and the cells. The
## settle check marks every row with every bit, whatever the reads.
row_marks : Sig.Pass, Sig.Mask, U64 -> Sig.Mask
row_marks = |pass, reads, depth| match pass {
	Turn(mask) => Sig.mask_and(Sig.mask_and(mask, reads), Sig.above_bits(depth))
	Check => Sig.every
}

mark_all : Cols(r, item), Sig.Mask -> Cols(r, item)
mark_all = |cols, m| {
	(c0, order) = take_order(cols)
	var $c = c0
	for s in order {
		$c = mark($c, s, m)
	}
	set_order($c, order)
}

mark : Cols(r, item), U32, Sig.Mask -> Cols(r, item)
mark = |{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }, slot, m| {
	si = slot.to_u64()
	p = pend.get(si) ?? Sig.empty
	already_echo = match pending_echo {
		Echo(e) => e.slot == slot
		NoEcho => False
	}
	# The slot is live, so the `set` of its marks below cannot fail; a
	# fallback naming the column would make each row copy it under Boxy
	# (see `set_row_route`).
	dirty2 = if (!Sig.any_bit(p) and !already_echo) dirty.append(slot) else dirty
	{ items, keys, order, free, index, lasts, kids, binds, made, pend: pend.set(si, Sig.mask_or(p, m)) ?? crash "internal: row marks", dirty: dirty2, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }
}

## A kept row whose new item may differ: equal items are pruned here.
## Returns 1 when the item changed (the row is marked dirty).
keep_row_n : Cols(r, item), U32, item, Sig.Mask -> (Cols(r, item), U64)
	where [item.is_eq : item, item -> Bool]
keep_row_n = |cols, slot, item, row_bit| {
	si = slot.to_u64()
	same = match cols.items.get(si) {
		Ok(old) => old == item
		Err(_) => crash "internal: Core.keep_row_n: item"
	}
	if same {
		(cols, 0)
	} else {
		{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes } = cols
		(mark({ items: items.set(si, item) ?? crash "internal: Core.keep_row_n: item", keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }, slot, row_bit), 1)
	}
}

set_order : Cols(r, item), List(U32) -> Cols(r, item)
set_order = |{ items, keys, order: _, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }, order| {
	{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }
}

take_order : Cols(r, item) -> (Cols(r, item), List(U32))
take_order = |{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }| {
	({ items, keys, order: [], free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }, order)
}

end_ref : EachCfg(r, find) -> U32
end_ref = |cfg| if (cfg.sole) 0 else cfg.anchor

key_of_slot : Cols(r, item), U32 -> Str
key_of_slot = |cols, slot| cols.keys.get(slot.to_u64()) ?? crash "internal: Core.key_of_slot: key"

## Release every live row's node id (the DOM goes with its parent).
free_rows : Cols(r, item), Tx -> Tx
free_rows = |cols, tx| {
	var $tx = bump(tx, w_scopes_disposed, cols.order.len())
	for slot in cols.order {
		$tx = free_id(release_node($tx, node_of(cols, slot)), node_of(cols, slot))
	}
	$tx
}

## Remove every row.
clear_rows : EachCfg(r, find), Cols(r, item), (Str, item -> r), Bool, Tx -> (Cols(r, item), Tx)
clear_rows = |cfg, cols, env, dom, tx| {
	var $tx = bump(tx, w_scopes_disposed, cols.order.len())
	var $dropped = []
	if cfg.dynamic {
		var $i = 0.U64
		while $i < cols.kids.len() {
			live = if (is_live(cols, $i)) cols.items.get($i).map_err(|_| Dead) else Err(Dead)
			match live {
				Ok(item) => {
					key = cols.keys.get($i) ?? ""
					row_env = env(key, item)
					var $rk = cols.kids.get($i) ?? []
					var $j = 0.U64
					var $orph = []
					while $j < $rk.len() {
						{ list: rl, prev: kid } = $rk.replace($j, Gone) ?? crash "internal: Core.clear_rows: kid"
						(left, t2) = dispose_kid(kid, row_env, $tx)
						$orph = $orph.concat(left)
						$rk = rl
						$tx = t2
						$j = $j + 1
					}
					if !$orph.is_empty() {
						$dropped = $dropped.append({ key, item, orphans: $orph })
					}
					for b in cols.binds.get($i) ?? [] {
						$tx = free_id($tx, b)
					}
				}
				Err(Dead) => {}
			}
			$i = $i + 1
		}
	}
	for slot in cols.order {
		$tx = release_node($tx, node_of(cols, slot))
	}

	if !dom {
		{}
	} else if cfg.sole {
		$tx = emit_op($tx, 6, |c| put_u32(put_u32(c, cfg.parent), cfg.site))
	} else {
		for slot in cols.order {
			$tx = emit_op($tx, 5, |c| put_u32(c, node_of(cols, slot)))
		}
	}
	for slot in cols.order {
		$tx = free_id($tx, node_of(cols, slot))
	}
	{ sels, known, kid_mask, lasts, made, dropped: dropped0, shown: _, pending_echo: _, items: _, keys: _, order: _, free: _, index: _, kids: _, binds: _, pend: _, dirty: _, rnodes: _ } = cols
	dropped = dropped0.concat($dropped)
	ncols = lasts.len()
	({ items: [], keys: [], order: [], free: [], index: index_empty, lasts: List.repeat([], ncols), kids: [], binds: [], made, pend: [], dirty: [], sels, known, kid_mask, dropped, shown: [], pending_echo: NoEcho, rnodes: [] }, $tx)
}

## Append rows new_rows[from..] at the end of the site.
append_rows : EachCfg(r, {}), Cols(r, item), (Str, item -> r), Core.Rows(item), U64, Tx -> (Cols(r, item), Tx)
	where [item.is_eq : item, item -> Bool]
append_rows = |cfg, cols, env, rows, from, tx| {
	{ items, keys } = rows
	var $cols = cols
	var $tx = tx
	var $i = from
	before = end_ref(cfg)
	while $i < items.len() {
		item = items.get($i) ?? crash "internal: Core.append_rows: row"
		key = keys.get($i) ?? crash "internal: Core.append_rows: key"
		(c2, slot, t2) = create_row(cfg, $cols, env, item, key, before, $tx)
		(c3, order) = take_order(c2)
		$cols = set_order(c3, order.append(slot))
		$tx = t2
		$i = $i + 1
	}
	($cols, $tx)
}

## Keyed reconciliation of the site's rows against `rows`. Fast paths:
## common prefix and suffix, swapped ends, pure insertion and pure
## removal; anything else falls back to a keyed move with an LIS.
## Reconcile and count the rows kept (`rows_reused`): the old rows that
## were not removed. Every reconciliation counts, including one whose new
## list is equal to the old: the engine keeps no previous list to prune
## by (design.md, "In-place ownership").
reconcile : EachCfg(r, {}), Cols(r, item), (Str, item -> r), Core.Rows(item), Tx -> (Cols(r, item), Tx)
	where [item.is_eq : item, item -> Bool]
reconcile = |cfg, cols, env, rows, tx| {
	n_old = cols.order.len()
	w0 = change_marks(tx)
	(c2, t2) = reconcile_rows(cfg, cols, env, rows, tx)
	w2 = change_marks(t2)
	# An equal new list (nothing created, moved, removed or changed)
	# reconciled nothing and reuses nothing. The accumulator is rebuilt
	# on both paths (roc-lang/roc#12846).
	reused = if (w2 == w0) 0 else n_old - (w2.removed - w0.removed)
	(c2, bump(t2, w_rows_reused, reused))
}

## The counters a reconciliation moves when the list changed: rows
## created, moved, removed, or kept with a changed item.
change_marks : Tx -> { created : U64, moved : U64, removed : U64, updated : U64 }
change_marks = |tx| {
	w = tx.work
	{ created: w.c01, moved: w.c04, removed: work_get(w, w_rows_removed), updated: work_get(w, w_rows_updated) }
}

## Reconcile the site's rows with `rows` by the plan `Reconcile.plan`
## makes from their keys, applying each step to the columns as it comes
## (`place_step`). Emptying the list is not planned: `clear_rows` releases
## every row at once, with one `CLEAR` when the site is its parent's only
## child.
reconcile_rows : EachCfg(r, {}), Cols(r, item), (Str, item -> r), Core.Rows(item), Tx -> (Cols(r, item), Tx)
	where [item.is_eq : item, item -> Bool]
reconcile_rows = |cfg, cols, env, rows, tx| {
	{ items: list, keys } = rows
	n_old = cols.order.len()
	n_new = list.len()
	if n_new == 0 {
		if (n_old == 0) (cols, tx) else clear_rows(cfg, cols, env, True, bump(tx, w_rows_removed, n_old))
	} else {
		(c0, order) = take_order(cols)
		# What the steps read rides in the sink, so the three functions
		# capture nothing: a capture of the site's configuration costs an
		# allocation on every reconciliation.
		at = { cfg, env, list, keys, n_old, row_bit: Sig.bit(cfg.depth) }
		start = { at, cols: c0, order, tx, updated: 0, tail: 0, placed: [], created: { at: 0, slot: 0 }, hashes: [], hashed_from: 0, positions: [] }
		lists = {
			old: n_old,
			new: n_new,
			same: same_step,
			find: find_step,
		}
		match Reconcile.plan(lists, start, place_step) {
			Ok(placing) => placed_order(placing, n_old, n_new)
			Err(DuplicateKey(n)) => crash dup_key(cfg.path, keys.get(n) ?? crash "internal: Core.reconcile_rows: key")
		}
	}
}

## What a reconciliation carries while its plan's steps are applied: the
## columns, with the old order taken out of them and left as it was so
## that every old position the plan names finds its slot; the accumulator;
## and what the new order needs.
##
## The new order is written once, after the plan (`placed_order`). A kept
## row at its old position needs nothing written; nor does a row of the
## kept suffix when the list grew or shrank (`tail` of them), which shifts
## as a whole; a row created at the end of the order is appended to it at
## once. Every other kept or created row is `placed`. So an equal list, a
## suffix kept and a swap of two rows write nothing or a few slots, as
## `order` is held once and changed in place.
Placing(r, item) : {
	at : { cfg : EachCfg(r, {}), env : (Str, item -> r), list : List(item), keys : List(Str), n_old : U64, row_bit : Sig.Mask },
	cols : Cols(r, item),
	order : List(U32),
	tx : Tx,
	updated : U64,
	tail : U64,
	placed : List({ at : U64, slot : U32 }),
	created : { at : U64, slot : U32 },
	hashes : List(U64),
	hashed_from : U64,
	positions : List(U64),
}

## `Reconcile.plan`'s comparison: whether the old row at `o` holds the key
## of `keys[n]`.
same_step : Placing(r, item), U64, U64 -> Bool
	where [item.is_eq : item, item -> Bool]
same_step = |p, o, n| key_of_slot(p.cols, slot_at(p.order, o)) == (p.at.keys.get(n) ?? crash "internal: Core.same_step: key")

## `Reconcile.plan`'s lookup: the old position of the row holding `keys[n]`,
## found in the key index and counted as a reconciliation's hash and
## comparisons. The hash is kept for the row's creation, so a key
## looked up is not hashed again. The first lookup maps every live slot to
## its old position, once per reconciliation.
find_step : Placing(r, item), U64 -> (Placing(r, item), Reconcile.Found)
find_step = |placing, n| {
	{ at, cols, order, tx, updated, tail, placed, created, hashes, hashed_from: from0, positions: pos0 } = placing
	key = at.keys.get(n) ?? crash "internal: Core.find_step: key"
	h = hash_str(key)
	probe = index_probe(cols.index, cols.keys, key, h)
	(positions, hashed_from) =
		if hashes.is_empty() {
			var $pos = List.repeat(U64.highest, cols.items.len())
			var $k = 0.U64
			for s in order {
				$pos = $pos.set(s.to_u64(), $k) ?? crash "internal: slot position"
				$k = $k + 1
			}
			($pos, n)
		} else {
			(pos0, from0)
		}
	found = match probe.found {
		Ok(s) => Old(positions.get(s.to_u64()) ?? crash "internal: an indexed key has no row")
		Err(Missing) => Fresh
	}
	t2 = bump(bump(tx, w_key_hashes, 1), w_key_compares, probe.compares)
	({ at, cols, order, tx: t2, updated, tail, placed, created, hashes: hashes.append(h), hashed_from, positions }, found)
}

## Apply one step of a plan to the columns: keep a row (pruning an equal
## item), create one, drop one or move one, and note what the new order
## needs (`Placing`).
place_step : Placing(r, item), Reconcile.Step -> Placing(r, item)
	where [item.is_eq : item, item -> Bool]
place_step = |placing, step| {
	{ at, cols, order, tx, updated, tail, placed, created, hashes, hashed_from, positions } = placing
	{ cfg, env, list, keys, n_old, row_bit } = at
	match step {
		Keep(o, n) => {
			slot = slot_at(order, o)
			(c2, u) = keep_row_n(cols, slot, list.get(n) ?? crash "internal: Core.place_step: row", row_bit)
			n_new = list.len()
			if o == n {
				{ at, cols: c2, order, tx, updated: updated + u, tail, placed, created, hashes, hashed_from, positions }
			} else if n + tail + 1 == n_new and o + n_new == n + n_old {
				{ at, cols: c2, order, tx, updated: updated + u, tail: tail + 1, placed, created, hashes, hashed_from, positions }
			} else {
				{ at, cols: c2, order, tx, updated: updated + u, tail, placed: placed.append({ at: n, slot }), created, hashes, hashed_from, positions }
			}
		}
		Create(n, before) => {
			hash = if (!hashes.is_empty() and n >= hashed_from) hashes.get(n - hashed_from).map_err(|_| Unhashed) else Err(Unhashed)
			node = node_before(cfg, cols, order, created, before)
			(c2, slot, t2) = create_row_h(cfg, cols, env, list.get(n) ?? crash "internal: Core.place_step: row", keys.get(n) ?? crash "internal: Core.place_step: key", node, hash, tx)
			if n == order.len() and tail == 0 {
				{ at, cols: c2, order: order.append(slot), tx: t2, updated, tail, placed, created: { at: n, slot }, hashes, hashed_from, positions }
			} else {
				{ at, cols: c2, order, tx: t2, updated, tail, placed: placed.append({ at: n, slot }), created: { at: n, slot }, hashes, hashed_from, positions }
			}
		}
		Drop(o) => {
			(c2, t2) = drop_row(cfg, cols, env, slot_at(order, o), True, tx)
			{ at, cols: c2, order, tx: t2, updated, tail, placed, created, hashes, hashed_from, positions }
		}
		Move(o, before) => {
			t2 = move_row(cols, slot_at(order, o), node_before(cfg, cols, order, created, before), tx)
			{ at, cols, order, tx: t2, updated, tail, placed, created, hashes, hashed_from, positions }
		}
	}
}

## The slot of the row at old position `o`.
slot_at : List(U32), U64 -> U32
slot_at = |order, o| order.get(o) ?? crash "internal: old position"

## The node a placed row goes before: an old row's, the row the latest
## `Create` made, or the site's end.
node_before : EachCfg(r, find), Cols(r, item), List(U32), { at : U64, slot : U32 }, Reconcile.Before -> U32
node_before = |cfg, cols, order, created, before| match before {
	Old(o) => node_of(cols, slot_at(order, o))
	New(n) => if (created.at == n) node_of(cols, created.slot) else crash "internal: a row is placed before a row not just created"
	End => end_ref(cfg)
}

## The new order, written in place over the old one: the kept suffix
## shifted by the change of length, then every placed row at its position.
## A row kept at its own position needs nothing (`Placing`).
placed_order : Placing(r, item), U64, U64 -> (Cols(r, item), Tx)
placed_order = |{ at: _, cols, order, tx, updated, tail, placed, created: _, hashes: _, hashed_from: _, positions: _ }, n_old, n_new| {
	var $order = order
	if n_new < n_old {
		shift = n_old - n_new
		var $n = n_new - tail
		while $n < n_new {
			$order = $order.set($n, $order.get($n + shift) ?? crash "internal: Core.placed_order: order") ?? crash "internal: Core.placed_order: order"
			$n = $n + 1
		}
	} else if n_new > n_old {
		shift = n_new - n_old
		while $order.len() < n_new {
			$order = $order.append(0)
		}
		var $n = n_new
		while $n > n_new - tail {
			$n = $n - 1
			$order = $order.set($n, $order.get($n - shift) ?? crash "internal: Core.placed_order: order") ?? crash "internal: Core.placed_order: order"
		}
	}
	for p in placed {
		$order = $order.set(p.at, p.slot) ?? crash "internal: Core.placed_order: order"
	}
	if $order.len() > n_new {
		$order = $order.drop_last($order.len() - n_new)
	}
	(set_order(cols, $order), bump(tx, w_rows_updated, updated))
}

## The index of a row template's holes. The rows of a site share it.
template_readers : List(RHole(r)), U64 -> Readers
template_readers = |holes, depth| {
	mask_at = |at| match holes.get(at) {
		Ok(hole) => if (hole.live) Sig.mask_or(hole.mask, hole.smask) else Sig.empty
		Err(_) => Sig.empty
	}
	Readers.over(holes.len(), Sig.mask_or(Sig.upto(depth), Sig.all_cells), mask_at)
}

## Evaluate the marked holes of the dirty rows and forward changes to
## their nested sites. A row's marks are the bits its own layer and the
## layers above it changed by, so a turn's nested sites get a pass of
## them; the settle check (`Check`) marks every row with every bit and
## hands its nested sites the check itself. A `Settle` walk that reaches
## a row's handler settles as a turn: its rows carry their own marks.
settle : EachCfg(r, find), Cols(r, item), (Str, item -> r), Sig.Pass, Tx -> (Cols(r, item), Tx)
settle = |cfg, cols, env, pass, tx| {
	{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes } = cols
	var $lasts = lasts
	var $pend = pend
	var $kids = kids
	var $made = made
	var $shown = shown
	var $tx = tx
	scope = row_scope(cfg)
	# Hole evaluations, counted once after the loop.
	var $evals = 0.U64
	# Template holes and nested sites gone over, counted once after the loop.
	var $tested = 0.U64
	for slot in dirty {
		start = $tx.observations.shown.len()
		si = slot.to_u64()
		m = $pend.get(si) ?? Sig.empty
		# The slot is live, so `set` cannot fail; a fallback naming the column
		# would make each row copy it under Boxy (see `set_row_route`).
		$pend = $pend.set(si, Sig.empty) ?? crash "internal: row marks"
		key = keys.get(si) ?? crash "internal: Core.settle: key"
		item = items.get(si) ?? crash "internal: Core.settle: item"
		row_env = env(key, item)
		node = rnodes.get(si) ?? crash "internal: row node"
		$tx = probe_note($tx, EnteredRow(slot))
		owed = match pending_echo {
			NoEcho => Readers.beyond
			Echo(e) => if (e.slot == slot) e.hole else Readers.beyond
		}
		{ selection, steps } = if (pass == Check) { selection: Everybody, steps: 0 } else Readers.select(cfg.readers, m)
		$tested = $tested + steps
		# As in `refresh`: what the reading of several attributes gave.
		var $values = []
		var $values_of = Readers.beyond
		var $here = Readers.first(selection, owed)
		while $here.at < cfg.plan.holes.len() {
			hi = $here.at
			hole = cfg.plan.holes.get(hi) ?? crash "internal: Core.settle: hole"
			if hole.live and (hi == owed or Sig.intersects(Sig.mask_or(hole.mask, hole.smask), m)) {
				again = match hole.part {
					Whole => Bool.True
					Part(nth) => $values_of != hi - nth.to_u64()
				}
				v = match hole.part {
					Whole => one_value((hole.read)(row_env))
					Part(nth) => {
						if again {
							$values = every_value((hole.read)(row_env))
							$values_of = hi - nth.to_u64()
						}
						part_value($values, nth.to_u64())
					}
				}
				{ list, prev } = $lasts.replace(hole.col, []) ?? crash "internal: Core.settle: lasts"
				old = prev.get(si) ?? crash "internal: missing row hole observation"
				$evals = $evals + if (again) 1 else 0
				$tx = probe_note($tx, Evaluated({ node, hole: hi, carried: m, kept: v == old }))
				if v == old {
					$lasts = list.set(hole.col, prev) ?? crash "internal: Core.settle: lasts"
				} else {
					if hole.kind == 5 {
						id = (binds.get(si) ?? []).get(cfg.plan.mounts.len() + hole.ctl) ?? crash "internal: reference binding"
						$tx = with_fx($tx, |fx| add_ref(drop_name(fx, { node: id, name: observed_text(old), path: cfg.path.concat([slot, hi.to_u32_wrap()]) }), { name: observed_text(v), node: id, path: cfg.path.concat([slot, hi.to_u32_wrap()]), value_control: hole.value_control }))
					} else {
						op = if (hole.kind == 1) 2 else if (hole.kind == 6) 22 else 3
						hidx = hi.to_u16_wrap()
						$tx = shown_observation(emit_op(bump($tx, hole.ctl, 1), op, |c| if (hole.kind == 2) put_presence(put_u16(put_u32(c, node), hidx), v) else put_str(put_u16(put_u32(c, node), hidx), observed_text(v))), node, RowHole(hidx), hole.property, v)
					}
					$lasts = list.set(hole.col, prev.set(si, v) ?? crash "internal: Core.settle: lasts") ?? crash "internal: Core.settle: lasts"
				}
			}
			$tested = $tested + 1
			$here = Readers.next(selection, owed, $here)
		}
		kid_pass = match pass {
			Check => Check
			Turn(_) => Turn(m)
		}
		if cfg.dynamic and (kid_pass == Check or Sig.intersects(kid_mask, m)) {
			{ list: kl, prev: row_kids } = $kids.replace(si, []) ?? crash "internal: Core.settle: kids"
			var $rk = row_kids
			var $j = 0.U64
			while $j < $rk.len() {
				{ list: rl, prev: kid } = $rk.replace($j, Gone) ?? crash "internal: Core.settle: kid"
				anchor = (binds.get(si) ?? []).get($j) ?? crash "internal: Core.settle: bind"
				(k2, made2, t2) = change_kid(kid, $made, row_env, kid_pass, scope, { above: cfg.path, slot: Slot(slot), child: $j.to_u32_wrap(), anchor }, probe_note($tx, Entered($j)))
				$made = made2
				$rk = rl.set($j, k2) ?? crash "internal: Core.settle: kid"
				$tx = probe_note(t2, Left)
				$j = $j + 1
			}
			$tested = $tested + $j
			$kids = kl.set(si, $rk) ?? crash "internal: Core.settle: kids"
		}
		$shown = row_shown_since($shown, si, start, $tx)
		$tx = probe_note($tx, Left)
	}
	({ items, keys, order, free, index, lasts: $lasts, kids: $kids, binds, made: $made, pend: $pend, dirty: dirty.clear(), sels, known, kid_mask, dropped, shown: $shown, pending_echo: NoEcho, rnodes }, bump(count_evals($tx, $evals), w_readers_tested, $tested))
}

## A keyed selection changed: mark the rows each selector hole's change
## concerns, found by `find` in the site's own index (an `each` site's
## text keys, a view site's table keys). A single key marks at most the
## rows of the key it held and the key it holds; a table read as a
## selection marks the rows of the keys its changes record, or every row
## drawn when they are as many or it cannot tell. A site with no rows
## drawn has no row context to read the selection through, so its
## selectors start again and observe the first row placed.
select_changed : EachCfg(r, find), Cols(r, item), (Str, item -> r), (Cols(r, item), r -> Try(U32, [Missing])), Sig.Pass, Tx -> (Cols(r, item), Tx)
select_changed = |cfg, cols, env, find, pass, tx| {
	match cols.order.first() {
		Err(_) => (with_sels(cols, plan_selectors(cfg.plan), False), bump(tx, w_readers_tested, cfg.plan.holes.len()))
		Ok(s0) => {
			key0 = cols.keys.get(s0.to_u64()) ?? crash "internal: Core.select_changed: key"
			item0 = cols.items.get(s0.to_u64()) ?? crash "internal: Core.select_changed: item"
			probe = env(key0, item0)
			count = cols.order.len()
			known = cols.known
			(taken, sels) = take_sels(cols)
			var $cols = taken
			var $sels = sels
			{ selection, steps } = match pass {
				Check => { selection: Everybody, steps: 0 }
				Turn(mask) => Readers.select(cfg.readers, mask)
			}
			var $tested = steps
			var $here = Readers.first(selection, Readers.beyond)
			while $here.at < cfg.plan.holes.len() {
				hi = $here.at
				hole = cfg.plan.holes.get(hi) ?? crash "internal: Core.select_changed: hole"
				if leads(hole) and Sig.meets(pass, hole.smask) {
					if known {
						{ list, prev } = $sels.replace(hi, no_selector({})) ?? crash "internal: a selector hole without its selector"
						Selector({ changed, .. }) = prev
						held = $cols
						(marks, next) = changed(probe, { count, slot: |row| find(held, row) })
						$sels = list.set(hi, next) ?? crash "internal: a selector hole without its selector"
						$cols = match marks {
							All => mark_all($cols, hole.smask)
							Slots(slots) => slots.fold($cols, |acc, slot| mark(acc, slot, hole.smask))
						}
					} else {
						# Unknown previous selection: every row may be stale.
						$cols = mark_all($cols, hole.smask)
						$sels = $sels.set(hi, observe_selector(hole.selector, probe)) ?? crash "internal: a selector hole without its selector"
					}
				}
				$tested = $tested + 1
				$here = Readers.next(selection, Readers.beyond, $here)
			}
			(with_sels($cols, $sels, True), bump(tx, w_readers_tested, $tested))
		}
	}
}

## The settle check of a site's keyed selections: each selector that has
## observed a row must be up to date with what its selection reads. ""
## when every one is, otherwise what drifted.
select_drift : EachCfg(r, find), Cols(r, item), (Str, item -> r) -> Str
select_drift = |cfg, cols, env| {
	match cols.order.first() {
		Err(_) => ""
		Ok(s0) =>
			if !cols.known {
				""
			} else {
				key0 = cols.keys.get(s0.to_u64()) ?? crash "internal: Core.select_drift: key"
				item0 = cols.items.get(s0.to_u64()) ?? crash "internal: Core.select_drift: item"
				probe = env(key0, item0)
				var $drift = ""
				var $hi = 0.U64
				for hole in cfg.plan.holes {
					if leads(hole) and Sig.any_bit(hole.smask) and $drift.is_empty() {
						Selector({ check, .. }) = cols.sels.get($hi) ?? crash "internal: a selector hole without its selector"
						$drift = check(probe)
					}
					$hi = $hi + 1
				}
				if ($drift.is_empty()) "" else "the site at ${show_path(cfg.path)}: ${$drift}"
			}
	}
}

## The columns without their selectors, and the selectors.
take_sels : Cols(r, item) -> (Cols(r, item), List(Selector(r)))
take_sels = |{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }| {
	({ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels: [], known, kid_mask, dropped, shown, pending_echo, rnodes }, sels)
}

## The columns with these selectors, which have observed a row or not.
with_sels : Cols(r, item), List(Selector(r)), Bool -> Cols(r, item)
with_sels = |{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels: _, known: _, kid_mask, dropped, shown, pending_echo, rnodes }, sels, known| {
	{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }
}

## The drawn rows' answer to `Describe`, in drawn order: each row opened
## with the marks a pass may give it and the reads its nested sites are
## tested against, then its live holes, its nodes and its nested sites.
describe_rows : EachCfg(r, find), Cols(r, item), (Str, item -> r), Tx -> Tx
describe_rows = |cfg, cols, env, tx| {
	marks = Sig.mask_or(Sig.mask_or(Sig.mask_and(Sig.mask_or(cfg.outer_mask, cols.kid_mask), Sig.above_bits(cfg.depth)), Sig.bit(cfg.depth)), cfg.sel_mask)
	var $tx = tx
	for slot in cols.order {
		si = slot.to_u64()
		key = cols.keys.get(si) ?? ""
		item = cols.items.get(si) ?? crash "internal: Core.describe_rows: item"
		node = cols.rnodes.get(si) ?? 0
		$tx = probe_note($tx, RowAt({ slot, node, key: if (key.is_empty()) Str.inspect(item) else key, reads: marks, kids: cols.kid_mask }))
		$tx = probe_note($tx, NodesHeld([node].concat(cols.binds.get(si) ?? [])))
		var $hi = 0.U64
		for hole in cfg.plan.holes {
			if hole.live {
				last = (cols.lasts.get(hole.col) ?? []).get(si) ?? Absent
				$tx = probe_note($tx, HoleHeld({ node, mask: Sig.mask_or(hole.mask, hole.smask), dirty: False, last: last_text(last) }))
			}
			$hi = $hi + 1
		}
		row_env = env(key, item)
		var $rk = cols.kids.get(si) ?? []
		var $j = 0.U64
		while $j < $rk.len() {
			{ list, prev } = $rk.replace($j, Gone) ?? crash "internal: Core.describe_rows: kid"
			$tx = probe_note(describe_kid(prev, cols.made, row_env, { depth: cfg.depth, cap: cols.kid_mask }, probe_note($tx, ChildAt({ index: $j, reads: cols.kid_mask }))), Close)
			$rk = list
			$j = $j + 1
		}
		$tx = probe_note($tx, Close)
	}
	$tx
}

## Whether slot `si` holds a row: a row that was removed has no node
## (`remove_row`), and node 0 is the host's, never a row's.
is_live : Cols(r, item), U64 -> Bool
is_live = |cols, si| (cols.rnodes.get(si) ?? 0) != 0

## Route an event into nested site `path[pos + 1]` of row slot `si`.
## Takes the columns owned and hands back only the outer environment, so
## nothing that references the columns or the row item is alive when the
## site is rebuilt (roc-lang/roc#12846 class).
each_fire_kid : Cols(r, item), r, U64, List(U32), U64, U32, Payload, Tx -> (Cols(r, item), ctx, Sig.Wrote, Tx)
	where [r.row_key : () -> KeyReach(r, ctx, k)]
each_fire_kid = |cols, row_env, si, path, pos, h, payload, tx| {
	start = tx.observations.shown.len()
	j = (path.get(pos + 1) ?? 0).to_u64()
	{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes } = cols
	{ list: kl, prev: row_kids } = kids.replace(si, []) ?? crash "internal: Core.each_fire_kid: kids"
	if j < row_kids.len() {
		{ list: rl, prev: kid } = row_kids.replace(j, Gone) ?? crash "internal: Core.each_fire_kid: kid"
		(k2, out, t3) = fire_nested(kid, made, row_env, { path, pos: pos + 2, handler: h, payload }, probe_note(probe_note(tx, EnteredRow(si.to_u32_wrap())), Entered(j)))
		t2 = probe_note(probe_note(t3, Left), Left)
		kids2 = kl.set(si, rl.set(j, k2) ?? crash "internal: Core.each_fire_kid: kid") ?? crash "internal: Core.each_fire_kid: kids"
		(outer, m) = row_out(out)
		shown2 = row_shown_since(shown, si, start, t2)
		({ items, keys, order, free, index, lasts, kids: kids2, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown: shown2, pending_echo, rnodes }, outer, m, t2)
	} else {
		({ items, keys, order, free, index, lasts, kids: kl.set(si, row_kids) ?? crash "internal: Core.each_fire_kid: kids", binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes }, row_outer(row_env), Sig.none, tx)
	}
}

## The context a row is nested in, the row context given up.
row_outer : r -> ctx
	where [r.row_key : () -> KeyReach(r, ctx, k)]
row_outer = |row_env| {
	## The row context's type, named so its method can be called.
	R : r
	(R.row_key().outer)(row_env)
}

row_out : Out(r) -> (ctx, Sig.Wrote)
	where [r.row_key : () -> KeyReach(r, ctx, k)]
row_out = |out| match out {
	Pending(e2, m) => (row_outer(e2), m)
	Done => crash "internal: fire must hand the environment back"
	Orphaned(_) => crash "internal: fire must hand the environment back"
}

## The slot of an `each` row of the row context's text key.
each_find : Cols(Row(ctx, item), item), Row(ctx, item) -> Try(U32, [Missing])
each_find = |cols, row| index_find(cols.index, cols.keys, row.key, hash_str(row.key))

## `adopted`: orphans reparented here from removed rows.
each_inst : EachCfg(Row(ctx, item), {}), Signal(ctx, Core.Rows(item)), Adopted(ctx), Cols(Row(ctx, item), item) -> Inst(ctx)
	where [item.is_eq : item, item -> Bool]
each_inst = |cfg0, rows0, adopted0, cols0| {
	held = { cfg: cfg0, rows: rows0, adopted: adopted0, cols: cols0 }
	Inst(
		|env, msg, tx| {
			{ cfg, rows, adopted, cols } = held
			mk = |k, it| Row.{ outer: env, key: k, item: it }
			match msg {
				Changed(pass) => {
					# The settle check: a keyed selection that a turn left behind
					# is reported, and the discarded pass stops here for this site.
					drift = match pass {
						Check => select_drift(cfg, cols, mk)
						Turn(_) => ""
					}
					if !drift.is_empty() {
						return (each_inst(cfg, rows, adopted, cols), Done, with_fx(tx, |fx| { ..fx, focus: fx.focus.append(Drift(drift)) }))
					}
					# Mark existing rows first (outer layers, then the keyed selector),
					# then reconcile: rows created now are evaluated once, at creation;
					# rows removed now drop their marks. Rows settle their own layer
					# locally, so the settle check reaches into them whole.
					full = row_marks(pass, Sig.mask_or(cfg.outer_mask, cols.kid_mask), cfg.depth)
					c1 = if (Sig.any_bit(full)) mark_all(cols, full) else cols
					(c2, marked) = if (Sig.meets(pass, cfg.sel_mask)) select_changed(cfg, c1, mk, each_find, pass, tx) else (c1, tx)
					(c3, t1) = if Sig.meets(pass, eff_mask(rows)) {
						list = (rows.read)(env)
						reconcile(cfg, c2, mk, list, count_evals(marked, 1))
					} else {
						(c2, marked)
					}
					(c4, t4) = settle(cfg, c3, mk, pass, t1)
					(c5, orph) = take_dropped(c4, cfg.depth)
					(each_inst(cfg, rows, adopts(adopted, orph), c5), Done, fx_adopt(t4, cfg.path, orph))
				}
				Fire(path, pos, h, payload) => {
					slot = path.get(pos) ?? 0
					si = slot.to_u64()
					fx = leaf_fx(path, pos, payload)
					if fx.is_ok() {
						res = fx ?? crash "internal: Core.each_inst: fx"
						(ad2, out, t2) = adopt_deliver(adopted, env, res, cfg.path, tx)
						(each_inst(cfg, rows, ad2, cols), out, t2)
					} else if !is_live(cols, si) {
						# No such row any more, or a `Settle` come as far as a row's
						# handler: nothing to run.
						(each_inst(cfg, rows, adopted, cols), Pending(env, Sig.none), tx)
					} else {
						key = cols.keys.get(si) ?? crash "internal: Core.each_inst: key"
						item = cols.items.get(si) ?? crash "internal: Core.each_inst: item"
						row_env = Row.{ outer: env, key, item }
						if pos + 1 >= path.len() and !fires(payload) {
							(c2, t2) = settle(cfg, cols, mk, Turn(Sig.empty), tx)
							(each_inst(cfg, rows, adopted, c2), Pending(env, Sig.none), t2)
						} else if pos + 1 >= path.len() {
							match cfg.plan.handlers.get(h.to_u64()) {
								Ok(handler) => {
									# Rebuild the site before running the row handler: with the
									# handler call first, --opt=speed/size treats the captured
									# columns as borrowed and every later write copies them
									# (roc-lang/roc#12846).
									(c2, prepared, t2) = row_echo(cols, cfg.plan, slot, handler, payload, cfg.path, tx)
									next = each_inst(cfg, rows, adopted, c2)
									(row, wrote) = (handler.run)(row_env, prepared, cfg.path)
									{ outer, key: _, item: _ } = row
									(next, Pending(outer, wrote), t2)
								}
								Err(_) => {
									{ outer, key: _, item: _ } = row_env
									(each_inst(cfg, rows, adopted, cols), Pending(outer, Sig.none), tx)
								}
							}
						} else {
							(cols2, outer, m, t2) = each_fire_kid(cols, row_env, si, path, pos, h, payload, tx)
							(each_inst(cfg, rows, adopted, cols2), Pending(outer, m), t2)
						}
					}
				}
				Asks(hit) => {
					# A row that leaves or whose item changes takes sites with it.
					acts = !cfg.plan.mounts.is_empty() and Sig.intersects(hit, Sig.mask_or(cfg.source, cols.kid_mask))
					(each_inst(cfg, rows, adopted, cols), Done, if (acts) answers_due(tx) else tx)
				}
				Describe => (noop({}), Done, describe_rows(cfg, cols, mk, probe_note(probe_note(probe_note(tx, AtSite({ kind: Each, depth: cfg.depth, waiting: False, own: Sig.mask_or(eff_mask(rows), cfg.sel_mask), cap: Sig.empty })), NodesHeld(if (cfg.sole) [] else [cfg.anchor])), Adopted(orphan_ids(orphans_in(adopted))))))
				Dispose(remove) => {
					# Row node ids come from the shared pool: release them even when
					# nothing else needs doing for a static row set.
					(c1, t1) = if (remove or cfg.dynamic) clear_rows(cfg, cols, mk, remove, tx) else (cols, free_rows(cols, tx))
					(_, orph) = take_dropped(c1, cfg.depth)
					t2 = if !cfg.sole {
						if (remove) free_id(emit_op(t1, 5, |c| put_u32(c, cfg.anchor)), cfg.anchor) else free_id(t1, cfg.anchor)
					} else t1
					(noop({}), Orphaned(orphans_in(adopted).concat(orph)), free_site(free_made(c1.made, t2), cfg.site))
				}
			}
		},
	)
}

## ------------------------------------------------------------------
## The view site (`table_view`): rows like an `each` site's, drawn from the
## window of a view the site owns instead of from a list, and found by the
## table's key instead of by a text key.

## The chunk size of a view's ordered keys (see `Seq`).
view_chunk : U64
view_chunk = 1024

## The chunk size of a filtered ordered view's kept keys (see `PosSeq`).
ordered_chunk : U64
ordered_chunk = 512

## What a view site (`table_view`, `ordered_view`) needs of the kind of
## view it keeps, fixed per site: the query and the window, what it reports
## to its parent element, if anything, and the operations of its view (`vw`)
## on its table (`tb`). `build` makes the view at mount and
## answers how many rows it placed with the query; `follow` brings it up
## to date with the table, `draw` changes the rows drawn once, `drift` is
## the settle check against a view built from scratch. `drawn` (an
## argument of `follow`) says whether the site draws a row of a key, and
## `ranged` whether the page hears of the view's order. If it does,
## `reordered` (of the answer) says whether the order has changed anywhere. `keys_at` reads the keys at windows of that order. The
## site itself is one for every kind: its rows, its selection, its one
## change of the rows drawn and its settle check do not depend on it.
ViewParts(ctx, q, k, v, tb, vw) : {
	query : Signal(ctx, q),
	window : Signal(ctx, Core.Window),
	report : ViewReport(ctx, k, v),
	kind : Str,
	name : Str,
	orphan_stamp : (tb, k -> Try(TableCore.Stamp, [Missing])),
	live_stamp : (tb, k -> Try(TableCore.Stamp, [Missing])),
	build : (tb, q, Core.Window, Str -> { view : vw, placed : U64 }),
	follow : (vw, tb, { drawn : (k -> Bool), ranged : Bool } -> { view : vw, placed : U64, reached : Bool, touched : List(k), reordered : Bool, wrote : [NoRow, Rows(Dict(k, [Absent, Was(TableCore.Entry(v))])), EveryRow] }),
	draw : (vw, tb, { query : [Same, New(q)], window : Core.Window, wrote : [NoRow, Rows(Dict(k, [Absent, Was(TableCore.Entry(v))])), EveryRow] } -> { view : vw, changes : List([Left(k), Entered({ key : k, before : [Row(k), End] }), Moved({ key : k, before : [Row(k), End] }), Changed(k)]), placed : U64 }),
	kept : (vw -> U64),
	place_of : (vw, tb, k -> Try(U64, [Missing])),
	window_of : (vw -> Core.Window),
	shown : (vw -> List(k)),
	keys_at : (vw, tb, List(Core.Window) -> List(List(k))),
	gesture : (vw, tb, { picks : SelectionCore.Picks(k), gesture : Gestures.Gesture, at : { list : List(U32), order : U64, saw : U64 }, lets : (k, v -> Bool) } -> Try(Gestures.Done(k), [OldOrder])),
	drift : (vw, tb, q, Core.Window -> Str),
}

## Fixed per view site: the table's getter and the parts of its kind.
Shows(ctx, q, k, v, tb, vw) : { get : (ctx -> tb), parts : ViewParts(ctx, q, k, v, tb, vw) }

## The site of a view of a table cell, of any kind (see [ViewParts]).
## `source` is the cell's position, its getter, and the [State] a drawn
## row is handed.
view_site : { cell : U64, get : (st -> tb), row : (U64, List(U32) -> State(ViewRow(ctx, k), v)) }, ViewParts(ctx, q, k, v, tb, vw), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
	where [ctx.store : () -> Core.StoreReach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
view_site = |source, parts, template| reporting(
	parts.report,
	Site(
		Mount(
			|env, args, tx| {
				get = {
					## The context's type, named so its method can be called.
					Ctx : ctx
					store_get = Ctx.store().get
					cell_get = source.get
					|e| cell_get(Box.unbox(store_get(e)))
				}
				depth = Sig.layer(args.depth)
				plan = compile(template(view_key({}), (source.row)(depth, args.path)), depth, args.path, "a ${parts.kind}", args.enclosing)
				if tx.fx.startup.pending and !plan.initial_problem.is_empty() {
					crash "contract: ${plan.initial_problem} at site ${show_path(args.path)}"
				}
				if tx.fx.startup.adopting and !plan.adoption_problem.is_empty() {
					crash "contract: ${plan.adoption_problem} at site ${show_path(args.path)}"
				}
				(site, tx1) = alloc_site(tx, args.path)
				tpl = template_bytes(plan)
				tx2 = emit_op(tx1, 7, |c| put_u32(put_u32(c, site), tpl.len().to_u32_wrap()).concat(tpl))
				(anchor, tx3) = if args.sole {
					(0, tx2)
				} else {
					check_construction_text(args.enclosing.construction, { value: "", site: args.path, placement: " (row anchor)" })
					(a, t) = alloc_id(tx2)
					before = args.before
					(a, emit_text(t, { id: a, parent: args.parent, at: before }, ""))
				}
				var $om = Sig.empty
				var $sm = Sig.empty
				for h in plan.holes {
					$om = Sig.mask_or($om, h.mask)
					$sm = Sig.mask_or($sm, h.smask)
				}
				outer_mask = Sig.mask_and($om, Sig.above_bits(depth))
				smask_all = $sm
				dynamic = !plan.mounts.is_empty() or plan.holes.any(|hole| hole.kind == 5)
				cfg = { site, parent: args.parent, anchor, sole: args.sole, depth, path: args.path, source: Sig.mask_or(Sig.mask_or(Sig.cell_bit(source.cell), eff_mask(parts.query)), eff_mask(parts.window)), over: args.over, key: {}, plan, dynamic, outer_mask, sel_mask: smask_all, readers: template_readers(plan.holes, depth) }
				q = (parts.query.read)(env)
				window = (parts.window.read)(env)
				rows = get(env)
				{ view, placed } = (parts.build)(rows, q, window, show_path(args.path))
				# The query, the window, and the rows the build placed with the query.
				keys = (parts.shown)(view)
				(cols, slots, tx4) = view_enter(cfg, cols_for(plan, keys.len()), |_, key| ViewRow.{ outer: env, key }, keys, count_evals(tx3, 2 + placed))
				base_reads = Sig.mask_or(Sig.mask_or(Sig.mask_or(Sig.cell_bit(source.cell), report_reads(parts.report)), eff_mask(parts.query)), eff_mask(parts.window))
				reads = Sig.mask_or(Sig.mask_or(Sig.mask_or(base_reads, outer_mask), smask_all), Sig.mask_and(plan.kreads, Sig.above_bits(depth)))
				if args.reports_to == 0 and reports(parts.report) {
					crash "contract: a counted or ranged ${parts.kind} sets an attribute of its parent element, and the view at site ${show_path(args.path)} has none it can name: place it directly inside an element, outside any wrapper site (`state`, `derive`, `selected_in`, `outbox`, `resource`), branch, or row"
				}
				shows = { get, parts: { ..parts, report: revised(parts.report, tx4) } }
				# The probe's `Mounted` fact, built only while a harness records.
				mounted = if (recording(tx4)) probe_note(tx4, Mounted({ cap: args.cap, kind: View, depth, reads: Sig.mask_or(Sig.mask_or(base_reads, outer_mask), smask_all), static: Sig.mask_or(base_reads, Sig.mask_and(elem_reads(template(view_key({}), (source.row)(depth, [])), depth), Sig.above_bits(depth))) })) else tx4
				told = view_listen(shows, args.reports_to, args.path, view_show(shows, args.reports_to, view, rows, env, view_order(shows, args.reports_to, view_count(shows, args.reports_to, (parts.kept)(view), mounted))))
				(view_inst(cfg, shows, Box.box(q), Box.box(view), no_orphans(), cols, slots), reads, if (plan.mounts.is_empty()) told else acts_on(told, Sig.mask_or(cfg.over, cfg.source)))
			},
		),
		|d| {
			d1 = Sig.layer(d)
			Sig.mask_or(Sig.mask_or(Sig.mask_or(Sig.mask_or(Sig.cell_bit(source.cell), report_reads(parts.report)), eff_mask(parts.query)), eff_mask(parts.window)), Sig.mask_and(elem_reads(template(view_key({}), (source.row)(d1, [])), d1), Sig.above_bits(d1)))
		},
	),
)

## What a view site tells its parent element, and hears from it: nothing;
## the number of rows it keeps; or, with a number or without, the revision of
## its order, and an event that asks for keys at windows of that order. The
## last is boxed, so a site without it holds no more than it did.
ViewReport(ctx, k, v) : [Silent, Counting(Web.AttrName), Ranging(Box({ count : Core.RowCount, order : Web.AttrName, event : Str, hears : [Keys(Core.ViewRanges(ctx, k)), Rows(Core.RowGestures(ctx, k, v))], revision : U64, answered : U64 }))]

## What a view's report reads beside the rows: the selection, for the row that
## the app wants on screen ([view_show]). The rows needn't read it.
report_reads : ViewReport(ctx, k, v) -> Sig.Mask
report_reads = |report| match report {
	Ranging(boxed) => match Box.unbox(boxed).hears {
		Rows(gestures) => Sig.cell_bit(gestures.chosen)
		Keys(_) => Sig.empty
	}
	_ => Sig.empty
}

## What the parent element's checks need of a view's report.
Reported : { count : Core.RowCount, ranges : [Unheard, Heard({ event : Str, names : List(Web.AttrName) })] }

## A view's report from its props, with its attribute names, and the table
## of its gestures, checked where the view is described. `cell` is the
## table's.
view_report : Core.RowCount, Core.RowRanges(ctx, k, v), U64 -> ViewReport(ctx, k, v)
view_report = |count, ranges, cell| {
	reserved = |name| if Core.attribute_reserved(name) {
		crash "contract: attribute ${Str.inspect(name.text())} is reserved for startup transport"
	} else {}
	match count {
		Uncounted => {}
		Counted(name) => reserved(name)
	}
	match ranges {
		Unranged => match count {
			Uncounted => Silent
			Counted(name) => Counting(name)
		}
		Ranged(asked) => ranging(count, asked.order, asked.event, Keys(asked), [{ role: "order", name: asked.order }])
		Selecting(asked) => {
			if asked.order == asked.answer {
				crash "contract: a list's order and its answers cannot both be the attribute ${Str.inspect(asked.order.text())}"
			}
			if asked.cell != cell {
				crash "contract: a view shows the rows of one table, and its gestures select rows of another: give `row_gestures` the table that the view shows"
			}
			ranging(count, asked.order, asked.event, Rows(asked), [{ role: "order", name: asked.order }, { role: "answer", name: asked.answer }])
		}
	}
}

ranging : Core.RowCount, Web.AttrName, Str, [Keys(Core.ViewRanges(ctx, k)), Rows(Core.RowGestures(ctx, k, v))], List({ role : Str, name : Web.AttrName }) -> ViewReport(ctx, k, v)
ranging = |count, order, event, hears, names| {
	for { role, name } in names {
		if Core.attribute_reserved(name) {
			crash "contract: attribute ${Str.inspect(name.text())} is reserved for startup transport"
		}
		if count == Counted(name) {
			crash "contract: a view's count and its ${role} cannot both be the attribute ${Str.inspect(name.text())}"
		}
	}
	Ranging(Box.box({ count, order, event, hears, revision: 0, answered: 0 }))
}

## An ordered table has no values to sort by.
one_listing : Gestures.Listing(k, v, U64) -> Gestures.Listing(k, v, U64)
one_listing = |listing| listing

## Whether a view site needs a parent element.
reports : ViewReport(ctx, k, v) -> Bool
reports = |report| match report {
	Silent => False
	_ => True
}

## Whether the page hears of the view's order.
is_ranged : ViewReport(ctx, k, v) -> Bool
is_ranged = |report| match report {
	Ranging(_) => True
	_ => False
}

## The element of a view's site, with what it sets on its parent and hears
## from it, so the parent can refuse a second use of either
## ([check_reports]).
reporting : ViewReport(ctx, k, v), Elem(ctx) -> Elem(ctx)
reporting = |report, site| match report {
	Silent => site
	Counting(name) => Reporting(Box.box({ count: Counted(name), ranges: Unheard }), site)
	Ranging(boxed) => {
		{ count, order, event, hears, .. } = Box.unbox(boxed)
		names = match hears {
			Keys(_) => [order]
			Rows({ answer, .. }) => [order, answer]
		}
		Reporting(Box.box({ count, ranges: Heard({ event, names }) }), site)
	}
}

## The report with its order at the revision of this turn, for a view whose
## order is new. The revision is the number of the turn
## that last changed the order, so it never repeats in an instance: not for
## one view, and not for a view mounted later in the same place. The page
## sees a turn's commands only when the turn is over, so two changes in one
## turn are one.
revised : ViewReport(ctx, k, v), Tx -> ViewReport(ctx, k, v)
revised = |report, tx| match report {
	Ranging(boxed) => Ranging(Box.box({ ..Box.unbox(boxed), revision: tx.work.c30 }))
	_ => report
}

## Set a counted view's parent attribute to `count`, the number of rows its
## query keeps (one `ATTR`); nothing for a view that is not counted.
view_count : Shows(ctx, q, k, v, tb, vw), U32, U64, Tx -> Tx
view_count = |shows, parent, count, tx| {
	counted = match shows.parts.report {
		Silent => Uncounted
		Counting(name) => Counted(name)
		Ranging(boxed) => Box.unbox(boxed).count
	}
	match counted {
		Uncounted => tx
		Counted(name) => emit_attribute(tx, parent, name, Present(count.to_str()))
	}
}

## Set a ranged view's parent attribute to its order's revision (one `ATTR`);
## nothing for a view that is not ranged.
view_order : Shows(ctx, q, k, v, tb, vw), U32, Tx -> Tx
view_order = |shows, parent, tx| match shows.parts.report {
	Ranging(boxed) => {
		{ order, revision, .. } = Box.unbox(boxed)
		emit_attribute(tx, parent, order, Present(revision.to_str()))
	}
	_ => tx
}

## Tell the page the place of the row that the app wants on screen
## (`RowSelection.show`), once the view is up to date. It goes with the number
## of the last gesture answered, so a page that has sent another since leaves
## it. A row that the view does not keep has no place.
view_show : Shows(ctx, q, k, v, tb, vw), U32, vw, tb, ctx, Tx -> Tx
view_show = |shows, parent, view, table, env, tx| match shows.parts.report {
	Ranging(boxed) => {
		{ hears, answered, .. } = Box.unbox(boxed)
		match hears {
			Rows(gestures) => match SelectionCore.Picks.to_show((gestures.picks)(env)) {
				Row(key) => match (shows.parts.place_of)(view, table, key) {
					Ok(place) => emit_attribute(tx, parent, gestures.answer, Present("${answered.to_str()} ${place.to_str()}"))
					Err(Missing) => tx
				}
				NoRow => tx
			}
			Keys(_) => tx
		}
	}
	_ => tx
}

## Listen on a ranged view's parent for its event. The parent's events route
## to the block that mounts it, so the handler number names the site by its
## place in that block ([view_handlers]).
view_listen : Shows(ctx, q, k, v, tb, vw), U32, List(U32), Tx -> Tx
view_listen = |shows, parent, path, tx| match shows.parts.report {
	Ranging(boxed) => {
		at = path.last() ?? crash "internal: Core.view_listen: a site has a place in its block"
		event = Box.unbox(boxed).event
		h = view_handlers + at
		listened = emit_op(tx, 11, |c| put_u32(put_str(put_u32(put_u32(c, parent), h), event).append(text_kind.code), 0))
		set_route(listened, parent, path.drop_last(1), h)
	}
	_ => tx
}

## Handler numbers from here on are not of the routed block: `view_handlers`
## plus n is the event that the block's site n hears on its parent element.
view_handlers : U32
view_handlers = 2147483648

## Where a static node's event goes: a handler of the node's block, or the
## view site below it that hears the event.
handler_route : List(U32), U32 -> (List(U32), U32)
handler_route = |path, handler| if (handler >= view_handlers) (path.append(handler - view_handlers), 0) else (path, handler)

## A view row's key. It is fixed for the row's lifetime, so it never
## triggers a refresh.
view_key : {} -> Signal(ViewRow(ctx, k), k)
view_key = |_| { mask: Sig.empty, read: |e| e.key, sel: NoSel }

## A handle on a view row's value. A read is the row of the row's key in
## the table (`read`), and reads the row's layer: the site marks the rows
## whose value a turn wrote, so a write of one row re-evaluates that row's
## holes and no other row's. A write is an update of that key through the
## table's cell (`write`: `Table.update` or `OrderedTable.update`), so it is
## recorded like any other keyed write and reports the cell as written.
view_row_of : Cell(st, tb), U64, List(U32), { read : (tb, k -> Try(v, [Missing])), write : (tb, k, (v -> v) -> tb), kind : Str } -> State(ViewRow(ctx, k), v)
	where [ctx.store : () -> Core.StoreReach(ctx, st)]
view_row_of = |source, depth, path, { read, write, kind }| {
	## The enclosing scope's type, named so its method can be called.
	Ctx : ctx
	reach = Ctx.store()
	store_get = reach.get
	store_over = reach.over
	get = source.get
	modify = source.modify
	{
		mask: Sig.bit(depth),
		writes: CellAt(source.cell),
		get: |e| match read(get(Box.unbox(store_get(e.outer))), e.key) {
			Ok(row) => row
			Err(Missing) => crash "contract: a drawn row of the ${kind} at site ${show_path(path)} was read after its key left the table: a handler that removes a row must not read that row afterwards in the same event"
		},
		modify: |e, f| {
			{ outer, key } = e
			ViewRow.{ outer: store_over(outer, |st| modify(st, |table| write(table, key, f))), key }
		},
	}
}

## The slot of the mounted row of `key`, from the site's index of its rows
## by the table's key.
view_slot : Dict(k, U32), k -> U32
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
view_slot = |slots, key| match slots.get(key) {
	Ok(slot) => slot
	Err(_) => crash "internal: a view's window names a row that is not mounted (key ${Str.inspect(key)})"
}

## The slot of the mounted row of `key`, if the view draws it.
view_find : Dict(k, U32), k -> Try(U32, [Missing])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
view_find = |slots, key| match slots.get(key) {
	Ok(slot) => Ok(slot)
	Err(_) => Err(Missing)
}

## The node a row placed before `before` goes before.
view_before : EachCfg(r, {}), Cols(r, k), Dict(k, U32), [Row(k), End] -> U32
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
view_before = |cfg, cols, slots, before| match before {
	End => end_ref(cfg)
	Row(key) => node_of(cols, view_slot(slots, key))
}

## Place the rows of `keys`, in order, at the end of an empty view site,
## and index each by its key.
view_enter : EachCfg(r, {}), Cols(r, k), (Str, k -> r), List(k), Tx -> (Cols(r, k), Dict(k, U32), Tx)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
view_enter = |cfg, cols, env, keys, tx| {
	var $cols = cols
	var $slots = Dict.with_capacity(keys.len())
	var $tx = tx
	before = end_ref(cfg)
	for key in keys {
		(c2, slot, t2) = place_row(cfg, $cols, env, key, "", before, { hashes: 0, compares: 0 }, $tx)
		(c3, order) = take_order(c2)
		$cols = set_order(c3, order.append(slot))
		$slots = $slots.insert(key, slot)
		$tx = t2
	}
	($cols, $slots, $tx)
}

## Forget a row's slot, as `Dict.remove` would. `Dict.remove` copies the
## dictionary on every removal under Boxy (roc-lang/roc#13087), so a turn
## that removed n rows of a view was quadratic; `Dict.update` in a function
## of its own does not copy (as `TableCore.drop_key`).
drop_slot : Dict(k, U32), k -> Dict(k, U32)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
drop_slot = |slots, key| slots.update(key, |_| Err(Missing))

## Apply a window's changes to the site's rows, in order: remove a row that
## left, create one that entered, move one that moved, and mark one whose
## value was written so its holes are re-evaluated when the rows settle.
## `shown` is the window after the changes: the rows' order.
## `slots` finds each row by the table's key, and follows the rows that
## leave and enter.
view_apply : EachCfg(r, {}), Cols(r, k), Dict(k, U32), (Str, k -> r), List(k), List([Left(k), Entered({ key : k, before : [Row(k), End] }), Moved({ key : k, before : [Row(k), End] }), Changed(k)]), Tx -> (Cols(r, k), Dict(k, U32), Tx)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
view_apply = |cfg, cols, slots, env, shown, changes, tx| {
	if changes.is_empty() {
		(cols, slots, tx)
	} else {
		var $cols = cols
		var $slots = slots
		var $tx = tx
		var $placed = False
		var $written = 0.U64
		for change in changes {
			match change {
				Left(key) => {
					(c2, t2) = remove_row(cfg, $cols, env, view_slot($slots, key), True, $tx)
					$cols = c2
					$slots = drop_slot($slots, key)
					$tx = t2
					$placed = True
				}
				Entered({ key, before }) => {
					(c2, slot, t2) = place_row(cfg, $cols, env, key, "", view_before(cfg, $cols, $slots, before), { hashes: 0, compares: 0 }, $tx)
					$cols = c2
					$slots = $slots.insert(key, slot)
					$tx = t2
					$placed = True
				}
				Moved({ key, before }) => {
					slot = view_slot($slots, key)
					target = view_before(cfg, $cols, $slots, before)
					$tx = move_row($cols, slot, target, $tx)
					$placed = True
				}
				Changed(key) => {
					$cols = mark($cols, view_slot($slots, key), Sig.bit(cfg.depth))
					$written = $written + 1
				}
			}
		}
		placed = if $placed {
			(c2, _) = take_order($cols)
			found = $slots
			set_order(c2, shown.map(|key| view_slot(found, key)))
		} else {
			$cols
		}
		(placed, $slots, bump($tx, w_rows_updated, $written))
	}
}

## Whether a change of the rows drawn places a row (it entered, left or
## moved), so the site's order of rows is set again from the window.
is_placement : [Left(k), Entered({ key : k, before : [Row(k), End] }), Moved({ key : k, before : [Row(k), End] }), Changed(k)] -> Bool
is_placement = |change| match change {
	Changed(_) => False
	_ => True
}

## One evaluation for a query or a window a pass read, none for one it
## did not.
view_read : Bool -> U64
view_read = |read| if (read) 1 else 0

## The settle check of a view site (`Core.settled`): the view as the site
## holds it must be the view a build from scratch gives now, for the query
## and the window as they read now, at the table's version, with the
## recording phase ready for the next turn, and its rows must be its window. A
## difference can only come from a turn that left the view behind; it is
## answered as what to report, or "" when there is none.
view_check : EachCfg(ViewRow(ctx, k), {}), Shows(ctx, q, k, v, tb, vw), q, vw, Cols(ViewRow(ctx, k), k), tb, ctx -> Str
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
view_check = |cfg, shows, q, view, cols, table, env| {
	parts = shows.parts
	asked = (parts.query.read)(env)
	window = (parts.window.read)(env)
	drawn = cols.order.map(|slot| cols.items.get(slot.to_u64()) ?? crash "internal: a view row without its key")
	drift =
		if asked != q {
			"it was not refreshed for a change of its query"
		} else {
			viewed = (parts.drift)(view, table, asked, window)
			if !viewed.is_empty() {
				viewed
			} else if drawn != (parts.shown)(view) {
				"its rows are ${Str.inspect(drawn)} but its window is ${Str.inspect((parts.shown)(view))}"
			} else {
				""
			}
		}
	if (drift.is_empty()) "" else "the ${parts.name} at site ${show_path(cfg.path)} differs from its table: ${drift}"
}

## A view site. `slots` is the slot of each mounted row by the table's
## key: how the site finds the row a change of its window names. A view's
## row has no text key, so its context's `key` is empty. `adopted`: orphans
## reparented here from removed rows.
## TODO compiler: a Boxy build copies the columns on each write unless the
## query and the view are in boxes, because their types are open here (design.md,
## compiler limitations).
view_inst : EachCfg(ViewRow(ctx, k), {}), Shows(ctx, q, k, v, tb, vw), Box(q), Box(vw), Adopted(ctx), Cols(ViewRow(ctx, k), k), Dict(k, U32) -> Inst(ctx)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
view_inst = |cfg0, shows0, asked0, drawn0, adopted0, cols0, slots0| {
	held = { cfg: cfg0, shows: shows0, asked: asked0, drawn: drawn0, adopted: adopted0, cols: cols0, slots: slots0 }
	Inst(
		|env, msg, tx| {
			{ cfg, shows, asked, drawn, adopted, cols, slots } = held
			mk = |_, key| ViewRow.{ outer: env, key }
			match msg {
				Changed(pass) => {
					q = Box.unbox(asked)
					view = Box.unbox(drawn)
					# Whatever the pass is for, the table first: every write of the
					# turn is in place, and when none was made it is a comparison of
					# two counts. Then the query and the window, and only then the
					# rows drawn, changed once from the window before to the window
					# after, so a row drawn before and after is one row throughout,
					# whatever the event wrote. Rows created now are evaluated once,
					# at creation; then the rows settle.
					table = (shows.get)(env)
					# The settle check: a view that is not the one its table gives
					# is reported, and the pass (which is discarded) stops here for
					# this site, whose rows may name keys the table no longer has.
					drift = match pass {
						Check => {
							viewed = view_check(cfg, shows, q, view, cols, table, env)
							if (viewed.is_empty()) select_drift(cfg, cols, mk) else viewed
						}
						Turn(_) => ""
					}
					if !drift.is_empty() {
						return (view_inst(cfg, shows, Box.box(q), Box.box(view), adopted, cols, slots), Done, with_fx(tx, |fx| { ..fx, focus: fx.focus.append(Drift(drift)) }))
					}
					full = row_marks(pass, Sig.mask_or(cfg.outer_mask, cols.kid_mask), cfg.depth)
					c0 = if (Sig.any_bit(full)) mark_all(cols, full) else cols
					# A keyed selection's rows are marked before the rows drawn
					# change, as an `each` site marks them before it reconciles:
					# a row that leaves drops its mark, one that enters is
					# evaluated once, at creation, and observes the selection.
					found = slots
					(c1, marked) = if (Sig.meets(pass, cfg.sel_mask)) select_changed(cfg, c0, mk, |_, row| view_find(found, row.key), pass, tx) else (c0, tx)
					parts = shows.parts
					window = (parts.window_of)(view)
					kept = (parts.kept)(view)
					# `view` moves into `follow` and is not used again, so what it
					# keeps is changed in place.
					{ view: v1, placed, reached, touched, reordered, wrote } = (parts.follow)(view, table, { drawn: |key| found.contains(key), ranged: is_ranged(parts.report) })
					# The pass names what it brings of the query and the window. It
					# carries every write of the event that this site can read: a
					# layer written with the table joined the pass at its own site,
					# above this one (`Sig.at_state`). So the table, the query
					# and the window all arrive here together.
					names_query = pass == Check or Sig.meets(pass, eff_mask(parts.query))
					names_window = pass == Check or Sig.meets(pass, eff_mask(parts.window))
					q2 = if (names_query) (parts.query.read)(env) else q
					w2 = if (names_window) (parts.window.read)(env) else window
					draws = reached or (names_query and q2 != q) or (names_window and w2 != window)
					t1 = count_evals(marked, placed + view_read(names_query) + view_read(names_window))
					# The turn stays out of this tuple: beside a view, whose type is open,
					# its lists would stay shared (design.md, compiler limitations).
					(v2, changes, drew) = if !draws {
						(v1, touched.map(|key| Changed(key)), 0)
					} else {
						moved = (parts.draw)(v1, table, { query: if (q2 == q) Same else New(q2), window: w2, wrote })
						(moved.view, moved.changes, moved.placed)
					}
					t2 = count_evals(t1, drew)
					# The rows drawn after, in order, are needed only to order
					# the rows when one entered, left or moved. A pass that only
					# marks rows (a keyed selection, a write of drawn rows that
					# stay put) costs those rows, not a list of the window.
					shown = if (changes.any(is_placement)) (parts.shown)(v2) else []
					(c4, s4, t4) = view_apply(cfg, c1, slots, mk, shown, changes, t2)
					# A counted view's parent learns the rows its query keeps when
					# their number changed, after the rows drawn.
					t4c = if ((parts.kept)(v2) == kept) t4 else view_count(shows, cfg.parent, (parts.kept)(v2), t4)
					# A ranged view's learns of any change of the order, inside
					# the window or not, in the batch that makes it.
					(shows2, t4o) = match parts.report {
						Ranging(_) if reordered or q2 != q => {
							later = { ..shows, parts: { ..parts, report: revised(parts.report, t4c) } }
							(later, view_order(later, cfg.parent, t4c))
						}
						_ => (shows, t4c)
					}
					t4s = view_show(shows2, cfg.parent, v2, table, env, t4o)
					(c5, t5) = settle(cfg, c4, mk, pass, t4s)
					(c6, orph) = take_dropped_view(c5, cfg.depth, env, |e, key| (shows.parts.orphan_stamp)((shows.get)(e), key), |e, key| (shows.parts.live_stamp)((shows.get)(e), key))
					(view_inst(cfg, shows2, Box.box(q2), Box.box(v2), adopts(adopted, orph), c6, s4), Done, fx_adopt(t5, cfg.path, orph))
				}
				Fire(path, pos, h, payload) => {
					slot = path.get(pos) ?? 0
					si = slot.to_u64()
					fx = leaf_fx(path, pos, payload)
					if fx.is_ok() {
						res = fx ?? crash "internal: Core.view_inst: fx"
						(ad2, out, t2) = adopt_deliver(adopted, env, res, cfg.path, tx)
						(view_inst(cfg, shows, asked, drawn, ad2, cols, slots), out, t2)
					} else if pos >= path.len() and fires(payload) {
						# The site's own event, heard on its parent element. The
						# keys are read before the handler writes, of the view as
						# the last pass left it, which is the one the page shows.
						match shows.parts.report {
							Ranging(boxed) => {
								{ hears, revision, .. } = Box.unbox(boxed)
								match hears {
									Keys(ranges) => {
										next = view_inst(cfg, shows, asked, drawn, adopted, cols, slots)
										{ order, windows, answer } = (ranges.ask)(payload, cfg.path)
										found = if (order == revision) Ok((shows.parts.keys_at)(Box.unbox(drawn), (shows.get)(env), windows)) else Err(OrderChanged)
										(env2, wrote) = answer(env, found)
										(next, Pending(env2, wrote), tx)
									}
									Rows(gestures) => {
										{ number, order, gesture } = (gestures.read)(payload, cfg.path)
										did = match (shows.parts.gesture)(Box.unbox(drawn), (shows.get)(env), { picks: (gestures.picks)(env), gesture, at: { list: cfg.path, order: revision, saw: order }, lets: gestures.lets }) {
											Ok(done) => done
											Err(OldOrder) => {
												crash "contract: a gesture at site ${show_path(cfg.path)} names a place in order ${order.to_str()}, and the list has order ${revision.to_str()}: the page must send a gesture before it takes the next turn"
											}
										}
										{ env: env2, wrote, place } = (gestures.answered)(env, did)
										scroll = match place {
											At(at) => " ${at.to_str()}"
											NoPlace => ""
										}
										told = emit_attribute(tx, cfg.parent, gestures.answer, Present("${number.to_str()}${scroll}"))
										after = { ..shows, parts: { ..shows.parts, report: Ranging(Box.box({ ..Box.unbox(boxed), answered: number })) } }
										(view_inst(cfg, after, asked, drawn, adopted, cols, slots), Pending(env2, wrote), told)
									}
								}
							}
							_ => (view_inst(cfg, shows, asked, drawn, adopted, cols, slots), Pending(env, Sig.none), tx)
						}
					} else if !is_live(cols, si) {
						# No such row any more, or a `Settle` come as far as a row's
						# handler: nothing to run.
						(view_inst(cfg, shows, asked, drawn, adopted, cols, slots), Pending(env, Sig.none), tx)
					} else {
						key = cols.items.get(si) ?? crash "internal: Core.view_inst: item"
						row_env = ViewRow.{ outer: env, key }
						if pos + 1 >= path.len() and !fires(payload) {
							(c2, t2) = settle(cfg, cols, mk, Turn(Sig.empty), tx)
							(view_inst(cfg, shows, asked, drawn, adopted, c2, slots), Pending(env, Sig.none), t2)
						} else if pos + 1 >= path.len() {
							match cfg.plan.handlers.get(h.to_u64()) {
								Ok(handler) => {
									# Rebuild the site before running the row handler, as
									# an each site does (roc-lang/roc#12846).
									(c2, prepared, t2) = row_echo(cols, cfg.plan, slot, handler, payload, cfg.path, tx)
									next = view_inst(cfg, shows, asked, drawn, adopted, c2, slots)
									(row, wrote) = (handler.run)(row_env, prepared, cfg.path)
									{ outer, key: _ } = row
									(next, Pending(outer, wrote), t2)
								}
								Err(_) => {
									{ outer, key: _ } = row_env
									(view_inst(cfg, shows, asked, drawn, adopted, cols, slots), Pending(outer, Sig.none), tx)
								}
							}
						} else {
							(cols2, outer, m, t2) = each_fire_kid(cols, row_env, si, path, pos, h, payload, tx)
							(view_inst(cfg, shows, asked, drawn, adopted, cols2, slots), Pending(outer, m), t2)
						}
					}
				}
				Asks(hit) => {
					# A row that enters or leaves takes the sites in it along.
					acts = !cfg.plan.mounts.is_empty() and Sig.intersects(hit, Sig.mask_or(cfg.source, cols.kid_mask))
					(view_inst(cfg, shows, asked, drawn, adopted, cols, slots), Done, if (acts) answers_due(tx) else tx)
				}
				Describe => (noop({}), Done, describe_rows(cfg, cols, mk, probe_note(probe_note(probe_note(tx, AtSite({ kind: View, depth: cfg.depth, waiting: False, own: Sig.mask_or(eff_mask(shows.parts.query), eff_mask(shows.parts.window)), cap: Sig.empty })), NodesHeld(if (cfg.sole) [] else [cfg.anchor])), Adopted(orphan_ids(orphans_in(adopted))))))
				Dispose(remove) => {
					(c1, t1) = if (remove or cfg.dynamic) clear_rows(cfg, cols, mk, remove, tx) else (cols, free_rows(cols, tx))
					(_, orph) = take_dropped_view(c1, cfg.depth, env, |e, key| (shows.parts.orphan_stamp)((shows.get)(e), key), |e, key| (shows.parts.live_stamp)((shows.get)(e), key))
					t2 = if !cfg.sole {
						if (remove) free_id(emit_op(t1, 5, |c| put_u32(c, cfg.anchor)), cfg.anchor) else free_id(t1, cfg.anchor)
					} else t1
					(noop({}), Orphaned(orphans_in(adopted).concat(orph)), free_site(free_made(c1.made, t2), cfg.site))
				}
			}
		},
	)
}

## ------------------------------------------------------------------
## Static read masks: the layers an element tree can read when mounted at
## `depth`, computed without mounting it (nested sites report their own).
elem_reads : Elem(ctx), U64 -> Sig.Mask
elem_reads = |elem, depth| match elem {
	Element(_, attrs, kids) => {
		var $m = Sig.empty
		for a in attrs {
			match a {
				Dyn(_, v) => {
					$m = Sig.mask_or($m, eff_mask(Box.unbox(v)))
				}
				PropertyV(_, v) | Ref(v) => {
					$m = Sig.mask_or($m, eff_mask(Box.unbox(v)))
				}
				Part(_, { nth, all }) if nth == 0 => {
					$m = Sig.mask_or($m, eff_mask(Box.unbox(all)))
				}
				_ => {}
			}
		}
		for k in kids {
			$m = Sig.mask_or($m, elem_reads(k, depth))
		}
		$m
	}
	Fragment(children) => children.fold(Sig.empty, |mask, child| Sig.mask_or(mask, elem_reads(child, depth)))
	Text(_) | Comment(_) => Sig.empty
	Placed(_, child) | Reporting(_, child) => elem_reads(child, depth)
	TextV(v) => eff_mask(v)
	Site(_, rf) => rf(depth)
	Branching(branches) => branch_reads(branches, branches.mask, branches.count, depth)
}

state_handle : U64 -> State(In(ctx, s), s)
state_handle = |depth| {
	mask: Sig.bit(depth),
	writes: LayerAt(depth),
	get: |e| e.value,
	modify: |e, f| {
		{ outer, value } = e
		In.{ outer, value: f(value) }
	},
}

## ------------------------------------------------------------------
## A `remount_on` site's fixed part: its key, its body, its anchor
## and where the body mounts.
Remount(ctx, k) : { key : Signal(ctx, k), body : (() -> Elem(ctx)), anchor : U32, depth : U64, path : List(U32), cap : Sig.Mask, over : Sig.Mask, enclosing : Enclosing }

## A `remount_on` site holding the body built for key `cur`.
## `adopted`: orphans reparented to this site when a body it disposed left
## admitted requests behind; `fresh` is as for a site of branches
## ([branches_inst]). Like it, every case returns a rebuilt site
## directly (roc-lang/roc#12846).
## TODO compiler: a Boxy build copies the lists of the block on each write
## unless the key is in a box, because its type is open here (design.md,
## compiler limitations).
remount_inst : Remount(ctx, k), Box(k), Adopted(ctx), Bool, Block(ctx) -> Inst(ctx)
	where [k.is_eq : k, k -> Bool]
remount_inst = |w0, cur0, adopted0, fresh0, block0| {
	held = { w: w0, cur: cur0, adopted: adopted0, fresh: fresh0, block: block0 }
	Inst(
		|env, msg, tx| {
			{ w, cur, adopted, fresh, block } = held
			match msg {
				Changed(pass) => {
					if Sig.meets(pass, eff_mask(w.key)) {
						k = (w.key.read)(env)
						t1 = probe_note(count_evals(tx, 1), Chose({ kept: k == Box.unbox(cur) }))
						if k == Box.unbox(cur) {
							(b2, t2) = refresh(block, env, pass, t1)
							(remount_inst(w, cur, adopted, fresh, b2), Done, t2)
						} else {
							(orph, t2) = dispose_block(block, env, True, bump(bump(t1, w_scopes_disposed, 1), w_scopes_created, 1))
							(b3, t3) = mount_block(env, (w.body)(), w.depth, w.path, 0, w.anchor, { cap: w.cap, over: w.over, enclosing: w.enclosing }, fx_adopt(t2, w.path, orph))
							(remount_inst(w, Box.box(k), adopts(adopted, orph), True, b3), Done, t3)
						}
					} else {
						(b2, t2) = refresh(block, env, pass, tx)
						(remount_inst(w, cur, adopted, fresh, b2), Done, t2)
					}
				}
				Fire(path, pos, h, payload) => {
					if walk_stops(payload, fresh) {
						return (remount_inst(w, cur, adopted, fresh, block), Pending(env, Sig.none), tx)
					}
					match leaf_fx(path, pos, payload) {
						Ok(res) => {
							(ad2, out, t2) = adopt_deliver(adopted, env, res, w.path, tx)
							(remount_inst(w, cur, ad2, False, block), out, t2)
						}
						Err(_) => {
							match fire_target(block, path, pos) {
								Leaf => {
									(b2, out, t2) = fire_leaf(block, env, h, payload, path, tx)
									(remount_inst(w, cur, adopted, False, b2), out, t2)
								}
								Kid => {
									(b2, out, t2) = fire_kid(block, env, path, pos, h, payload, tx)
									(remount_inst(w, cur, adopted, False, b2), out, t2)
								}
								Miss => (remount_inst(w, cur, adopted, False, block), Pending(env, Sig.none), tx)
							}
						}
					}
				}
				Asks(hit) => {
					reads = Sig.intersects(hit, eff_mask(w.key))
					asked = count_asked(tx, reads)
					if reads and (w.key.read)(env) != Box.unbox(cur) {
						(remount_inst(w, cur, adopted, fresh, block), Done, answers_due(asked))
					} else {
						(b2, t2) = ask_kids(block, env, hit, asked)
						(remount_inst(w, cur, adopted, fresh, b2), Done, t2)
					}
				}
				Describe => (noop({}), Done, describe_block(block, env, probe_note(probe_note(probe_note(tx, AtSite({ kind: Remount, depth: w.depth, waiting: False, own: eff_mask(w.key), cap: w.cap })), NodesHeld([w.anchor])), Adopted(orphan_ids(orphans_in(adopted))))))
				Dispose(remove) => {
					(orph, t1) = dispose_block(block, env, remove, bump(tx, w_scopes_disposed, 1))
					t2 = if (remove) emit_op(t1, 5, |c| put_u32(c, w.anchor)) else t1
					(noop({}), Orphaned(orphans_in(adopted).concat(orph)), free_id(t2, w.anchor))
				}
			}
		},
	)
}

## What a derived site evaluates, at first and given what it gave last.
KeptReading(ctx, a) : { mask : Sig.Mask, first : (ctx -> a), next : (ctx, a -> [Still, Now(a)]), equal : [Old, New] }

is_news : [Still, Now(a)], a -> Bool where [a.is_eq : a, a -> Bool]
is_news = |next, v| match next {
	Still => False
	Now(v2) => v2 != v
}

derive_inst : KeptReading(ctx, a), a, Block(In(ctx, a)), U64 -> Inst(ctx)
	where [a.is_eq : a, a -> Bool]
derive_inst = |input0, v0, block0, depth0| {
	held = { input: input0, v: v0, block: block0, depth: depth0 }
	Inst(
		|env, msg, tx| {
			{ input, v, block, depth } = held
			match msg {
				Changed(pass) => {
					if Sig.meets(pass, input.mask) {
						(v2, kept) = match (input.next)(env, v) {
							Still => (v, True)
							Now(next) if next == v => (if (input.equal == Old) v else next, True)
							Now(next) => (next, False)
						}
						t1 = probe_note(count_evals(tx, 1), Derived({ depth, kept }))
						inside = In.{ outer: env, value: v2 }
						(b2, t2) = refresh(block, inside, if (kept) pass else Sig.joined(pass, Sig.bit(depth)), t1)
						(derive_inst(input, inside.value, b2, depth), Done, t2)
					} else if Sig.enters(pass, block.reads) {
						inside = In.{ outer: env, value: v }
						(b2, t2) = refresh(block, inside, pass, tx)
						(derive_inst(input, inside.value, b2, depth), Done, t2)
					} else {
						(derive_inst(input, v, block, depth), Done, tx)
					}
				}
				Fire(path, pos, h, payload) => {
					match fire_target(block, path, pos) {
						Leaf => {
							(b2, out, t2) = fire_leaf(block, In.{ outer: env, value: v }, h, payload, path, tx)
							derive_settle(input, b2, depth, out, t2)
						}
						Kid => {
							(b2, out, t2) = fire_kid(block, In.{ outer: env, value: v }, path, pos, h, payload, tx)
							derive_settle(input, b2, depth, out, t2)
						}
						Miss => (derive_inst(input, v, block, depth), Pending(env, Sig.none), tx)
					}
				}
				Asks(hit) => {
					reads = Sig.intersects(hit, input.mask)
					asked = count_asked(tx, reads)
					if reads and is_news((input.next)(env, v), v) {
						(derive_inst(input, v, block, depth), Done, answers_due(asked))
					} else {
						inside = In.{ outer: env, value: v }
						(b2, t2) = ask_kids(block, inside, hit, asked)
						(derive_inst(input, inside.value, b2, depth), Done, t2)
					}
				}
				Describe => (noop({}), Done, describe_block(block, In.{ outer: env, value: v }, probe_note(probe_note(tx, AtSite({ kind: Derive, depth, waiting: False, own: input.mask, cap: Sig.empty })), ValueHeld(Str.inspect(v)))))
				Dispose(remove) => {
					(orph, t2) = dispose_block(block, In.{ outer: env, value: v }, remove, tx)
					(noop({}), Orphaned(lower_in(orph, v, depth)), t2)
				}
			}
		},
	)
}

## A derived layer has no write handle, so an event below it can only have
## changed an outer layer (which will refresh this site) or nothing.
derive_settle : KeptReading(ctx, a), Block(In(ctx, a)), U64, Out(In(ctx, a)), Tx -> (Inst(ctx), Out(ctx), Tx)
	where [a.is_eq : a, a -> Bool]
derive_settle = |input, block, depth, out, tx| {
	match out {
		Done => crash "internal: fire must hand the environment back"
		Orphaned(_) => crash "internal: fire must hand the environment back"
		Pending(next_inner, mask) => {
			{ outer, value } = next_inner
			(derive_inst(input, value, block, depth), Pending(outer, mask), tx)
		}
	}
}

# Effects.
#
# An effect site watches a value. At mount (`watch`; `watch_changes` skips
# mount) and whenever the value changes (equality-pruned), `plan` turns
# the value into requests.
#
# - Commands are emitted into the command stream and forgotten.
# - Awaited service requests get a
#   fresh instance-wide id (issue order, from 1), are recorded in the
#   in-flight table with the issuing site's path, and are owned by that
#   site. A subscription stays in flight,
#   delivering any number of results, until the site is disposed.
# - Disposal (design.md, "Disposal and reparenting" and "Observable
#   lifetime rules"): subscriptions and scoped requests stop (CANCEL id,
#   counted `cancelled`). Kept requests reparent to a surviving ancestor site
#   (the `when`/`switch` that switched branch, or the `each` that removed
#   the row), which delivers the result by running the reaction in its
#   current environment. The disposed layers are snapshots there: writes
#   to retired states are skipped and counted (`skipped`), writes to
#   surviving states commit. A reaction writes one state, so a write is
#   skipped or committed per reaction; the snapshot of a retired layer is
#   retained until the result arrives (bounded by `max`).
# - A result enters exactly as a DOM event does: one turn that fires down
#   the owning site's path, where the site's reaction runs as a handler
#   with the value the request was issued for, then the Changed pass.
# - A result whose id is not in flight (cancelled, already delivered,
#   never issued) is dropped before any state is touched and counted in
#   `stale`. The site checks its own ownership too, so a path that a
#   disposed site's successor now occupies never receives its results.
# - The in-flight table is bounded by `max`. A request beyond it is not
#   issued (no command): it is refused, counted, and its owner receives a
#   typed `Refused` result in a follow-up turn.
# - `Self` asks for a follow-up turn with result `Now`: how an effect site
#   changes state in response to its value changing, without writing
#   during the turn that is evaluating. Follow-up ids are a separate
#   space, from 2^63, so host-visible ids stay consecutive.
# - Follow-up turns run after the current turn, in order. Each has
#   its chain depth: a follow-up queued by an external turn (a DOM event,
#   an effect result, the mount) is depth 1, one queued by a follow-up of
#   depth d is depth d + 1. A chain deeper than `FxCore.max_turns` is a contract
#   error (an effect feedback loop) naming the depth and the site; a turn
#   that fans out into many independent follow-ups is not. `FxCore.max_breadth`
#   bounds the follow-up turns of depth 2 or more of one host call, so a
#   loop that multiplies is stopped too (see `drain`).
#
# The wire carries generic service requests and commands as opcodes 32
# and 33, and cancels them by id with opcode 14. The result entry uses a
# generic answer envelope, or a fixed transfer report (tag 26, Appendix B).

## Mount `elem` with the in-flight bound `max` and the program's catalogue,
## running any follow-up turns the mount queued.
mount_in : U64, Catalogue, st, Elem(Root(st)) -> App(st)
mount_in = |max, programs, st, elem| mount_start(max, programs, { st, tables: index_tables(Dict.empty()), senders: [] }, elem)

## `mount_in` for a root whose store starts as `start`: the root
## site also takes what it needs of the store's table cells.
mount_start : U64, Catalogue, Core.Start(st), Elem(Root(st)) -> App(st)
mount_start = |max, programs, start, elem| mount_initial(max, programs, start, elem, root_enclosing, None, NoIngress, unlimited_services)

## Build a cold plan before draining its queued initial reactions.
mount_initial : U64, Catalogue, Core.Start(st), Elem(Root(st)), Enclosing, [None, Some({ mode : U8, entry : U32 })], RootIngress(st), Services.Budget -> App(st)
mount_initial = |max, programs, { st, tables, senders }, view, enclosing, cold, ingress, budget| {
	{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe } = new_tx([])
	tx0 = {
		cmds,
		next,
		free,
		routes,
		work,
		paths,
		site_free,
		observations,
		probe,
		fx: {
			..fx,
			budget,
			life: { ..fx.life, max },
			startup: {
				..fx.startup,
				pending: cold != None,
				adopting: match cold {
					Some({ mode, .. }) => mode == 1
					None => False
				},
			},
		},
	}
	tx1 = match cold {
		None => tx0
		Some({ mode, entry }) => emit_op(tx0, 28, |bytes| put_u32(bytes.append(mode), entry))
	}
	boxed = Box.box(st)
	# After the view, so a command that a post sends meets the page as the turn
	# leaves it.
	elem = if (senders.is_empty()) view else Fragment([view].concat(senders.map(|{ site, .. }| site)))
	(block, tx) = mount_block(Root.{ store: boxed }, elem, 0, [], 0, 0, { cap: Sig.empty, over: Sig.empty, enclosing }, tx1)
	initial = Core.App.(AppBody.{ store: Root.{ store: boxed }, root: store_inst(Box.box(tables), Sig.no_cells, block, ingress), tx: flush_turn(tx, programs), programs })
	match cold {
		Some(_) => {
			Core.App.(AppBody.({ store, root, tx: waiting, programs: names })) = initial
			Core.App.(AppBody.{ store, root, tx: emit_op(waiting, 29, |bytes| bytes), programs: names })
		}
		None => {
			Core.App.(AppBody.({ store, root, tx: mounted, programs: names })) = drain(initial)
			Core.App.(AppBody.{ store, root, tx: with_fx(mounted, |effects| { ..effects, batch: { ..effects.batch, mounting: False } }), programs: names })
		}
	}
}

## The runtime invokes this only after the complete cold batch and effects.
## Quiet startup still returns a correctly framed completion command.
complete_startup : App(st) -> App(st)
complete_startup = |Core.App.(AppBody.({ store, root, tx, programs }))| {
	fresh = Core.App.(AppBody.{ store, root, tx: with_fx(start_batch(tx), |effects| { ..effects, startup: { ..effects.startup, pending: False, adopting: False } }), programs })
	Core.App.(AppBody.({ store: live_store, root: live_root, tx: live_tx, programs: live_names })) = drain(fresh)
	complete = emit_op(with_fx(live_tx, |effects| { ..effects, batch: { ..effects.batch, mounting: False } }), 30, |bytes| bytes)
	Core.App.(AppBody.{ store: live_store, root: live_root, tx: complete, programs: live_names })
}

RefMap : Dict(Str, List({ node : U32, path : List(U32), value_control : Bool }))

RefOwned : { name : Str, path : List(U32) }

## The nodes that a RELEASE must name before they leave, each with the number
## of its size and seen observations, and how many of these are live in all. A
## node with only a document key handler has 0. Owners are node addresses, not
## application data or identity, and a row owns every observation in its static
## template.
Registrations : { owners : Dict(U32, U64), live : U64 }

ReadyEntry : { path : List(U32), previous : U64, next : U64 }

StartupState : { pending : Bool, adopting : Bool, next : U64, head : U64, tail : U64, ready : IdIndex.IdIndex(ReadyEntry), armed : [None, Some(U64)], generation : U64 }

startup_empty : StartupState
startup_empty = { pending: False, adopting: False, next: 1, head: 0, tail: 0, ready: IdIndex.IdIndex.empty(), armed: None, generation: 0 }

## A request that waits for a slot, as the end of a turn encodes it.
HeldRequest : { request : Request, progress_ms : U32 }

Fx : {
	## Request ids, the in-flight table, the requests that wait, the follow-up
	## queue and the effect counters: the lifecycle state machine every lifecycle decision is
	## asked of (see `FxCore`). One field, so a site that rebuilds `Fx`
	## carries one value for all of it.
	life : FxCore.Life(HeldRequest, Result),

	## A deployment bound decided once from the platform's mount facts.
	budget : Services.Budget,

	## The nodes with something to release before they leave.
	registered : Registrations,

	## Focus names and their live nodes with construction sites, and the checks awaiting the end of the
	## turn (see [TurnEnd]).
	refs : RefMap,
	focus : List(TurnEnd),

	## `ref_pos[node]`: the names the node carries, empty when it has none.
	## This reverse index makes freeing a reference node O(1).
	ref_pos : List(List(RefOwned)),

	## `on_cleanup` runs, by name, in first-run order.
	cleanups : List((Str, U64)),
	guard : { live : U64, emitted : Bool },
	startup : StartupState,

	## Types accumulated across every turn of one host call, never across calls.
	batch : TransitionBatch,

	## What answers that share a turn have written so far. Boxed, since every
	## site rebuilds `Fx`.
	answers : Box(Answers),
}

## Answers that share one turn ([Core.collect], design.md "Answers that share
## a turn").
## - `acts`: the reads that must see each answer on its own. It only grows: a
##   site adds to it when it mounts and nothing is taken away, so it can cost a
##   refresh too many and never misses one.
## - `open`: whether an answer is being fired, so that each layer it writes
##   waits for the turn's end.
## - `begun`: whether an answer has fired since the last refresh.
## - `due`: whether a site has yet to see a change in what it acts on.
## - `asks`: the cells in `acts` that the last answer wrote. The sites are asked
##   about them when another answer comes.
## - `cells`: the store cells they wrote.
## - `walks`: the path of each answer that wrote a layer, with those layers.
Answers : { acts : Sig.Mask, open : Bool, begun : Bool, due : Bool, asks : Sig.Mask, cells : Sig.Wrote, walks : List(Walk) }

Walk : { path : List(U32), waiting : Sig.Wrote }

answers_none : Answers
answers_none = { acts: Sig.empty, open: False, begun: False, due: False, asks: Sig.empty, cells: Sig.none, walks: [] }

answers_of : Tx -> Answers
answers_of = |tx| Box.unbox(tx.fx.answers)

with_answers : Tx, Answers -> Tx
with_answers = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, answers| {
	{ life, budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch, answers: _ } = fx
	{ cmds, next, free, routes, work, paths, site_free, observations, fx: { life, budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch, answers: Box.box(answers) }, probe }
}

## Record what a site must see change by change: an answer that changes some
## of `reads` is refreshed before the next one fires. An effect site records
## what it watches, a `resource` its input, and a site that builds scopes what
## it builds them from, whatever they hold: a branch that is not there yet may
## hold requests. Each adds what the derives above it read. Rows that mount
## alike add nothing after the first.
acts_on : Tx, Sig.Mask -> Tx
acts_on = |tx, reads| {
	answers = answers_of(tx)
	if (Sig.any_bit(Sig.without(reads, answers.acts))) with_answers(tx, { ..answers, acts: Sig.mask_or(answers.acts, reads) }) else tx
}

## The answer just fired needs its refresh before the next.
answers_due : Tx -> Tx
answers_due = |tx| {
	answers = answers_of(tx)
	if (answers.due) tx else with_answers(tx, { ..answers, due: True })
}

## Ask the children that read something in `hit`, which the last answer wrote,
## until one says that it has yet to see it. The refresh then comes before the
## next answer fires.
ask_kids : Block(ctx), ctx, Sig.Mask, Tx -> (Block(ctx), Tx)
ask_kids = |{ holes, handlers, children, child_facts, nodes, tops, reads, readers }, env, hit, tx| {
	{ selection, steps: _ } = Readers.select(readers, hit)
	var $kids = children
	var $tx = tx
	var $here = Readers.first(selection, Readers.beyond)
	while $here.at < holes.len() + $kids.len() and !answers_of($tx).due {
		if $here.at >= holes.len() {
			at = $here.at - holes.len()
			r = child_facts.get(at).map_ok(|child| child.reads) ?? Sig.empty
			if Sig.intersects(r, hit) {
				{ list, prev } = $kids.replace(at, vacant({})) ?? crash "internal: Core.ask_kids: child"
				(next, _, t2) = call(prev, env, Asks(hit), $tx)
				$kids = list.set(at, next) ?? crash "internal: Core.ask_kids: child"
				$tx = t2
			}
		}
		$here = Readers.next(selection, Readers.beyond, $here)
	}
	({ holes, handlers, children: $kids, child_facts, nodes, tops, reads, readers }, $tx)
}

## What the end of a turn settles, in issue order: a focus command on a named
## reference (op 1 focus, 2 blur, 3 select text), resolved then so a reference
## mounted later in the turn is found; and platform services the turn issued,
## checked against their declarations with each issuing site path.
##
## The catalogue lives in [App], not in `Fx`: every site rebuilds `Fx` as it
## threads the turn, and with the pinned compiler each inline field of
## it costs code at every one of those places (a catalogue field there grew
## every app by about 3%). Checking at the end of the turn is the same
## contract error with the same message; nothing the turn did is published,
## because the crash poisons the instance before the call returns.
##
## `Drift` is never part of a turn. A view site adds it during the
## settle check (`Core.settled`) when the view it holds is not the one its
## table gives from scratch; the check reports it, and the pass it ran in
## is discarded.
TurnEnd : [CheckRef(Str), Focus(U8, Str), ScrollIntoView(Str, { block : Align, inline : Align, behavior : ScrollBehavior }), ScrollTo(Str, { top : Edge, left : Edge, behavior : ScrollBehavior }), CheckService(U16, List(U8), List(U32)), Drift(Str)]

## Whose command buffer the host lends the engine: none while the page mounts,
## the mount's in the first call after it, and then that of an earlier turn.
LentBuffer : [Mounting, Mounted, Recycled]

TransitionBatch : { mounting : Bool, buffer : LentBuffer, asked : Bool, types : List(Str), seen : Dict(Str, {}) }

unlimited_services : Services.Budget
unlimited_services = |_| None

fx_empty : Fx
fx_empty = { life: FxCore.empty({}), budget: unlimited_services, registered: { owners: Dict.empty(), live: 0 }, refs: Dict.empty(), focus: [], ref_pos: [], cleanups: [], guard: { live: 0, emitted: False }, startup: startup_empty, batch: { mounting: True, buffer: Mounting, asked: False, types: [], seen: Dict.empty() }, answers: Box.box(answers_none) }

## Collect a request without allocating an awaited id. Removing the batch from
## its holder before updating keeps its hash set and ordered list unique.
collect_transition : Fx, List(Str) -> Fx
collect_transition = |{ life, budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch, answers }, names| {
	{ mounting, buffer, asked, types, seen } = batch
	var $types = types
	var $seen = seen
	if !mounting {
		for name in names {
			if !$seen.contains(name) {
				$seen = $seen.insert(name, {})
				$types = $types.append(name)
			}
		}
	}
	{ life, budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch: { mounting, buffer, asked: asked or !mounting, types: $types, seen: $seen }, answers }
}

## The host node id that marks an event as an effect result.
fx_node : U32
fx_node = 4294967295

## A request the site owns: its id (its ticket when it waited for a slot), whether
## it is kept on disposal, its held snapshot, its position in the plan and the step that issued it (counted for `keep_current`
## only). Typed asks keep the issued-for value and reader together in that snapshot.
Owned(a) : { id : U64, keep : Bool, a : a, at : U64, step : U64 }

## The requests that one site waits for, by id. An answer takes its own out and
## with it the value it was asked for, so a handle in it is released then.
## Each is in a box of its own, so that a step in the index stays small.
Waits(a) : IdIndex.IdIndex(Box(Owned(a)))

no_waits : () -> Waits(a)
no_waits = || IdIndex.IdIndex.empty()

## A request as the index takes it.
by_id : Owned(a) -> { key : U64, value : Box(Owned(a)) }
by_id = |entry| { key: entry.id, value: Box.box(entry) }

## Take the request that `id` answers: what it is, and the requests that
## still wait after its answer.
take_answered : Waits(a), U64, EffectInput -> Try((Owned(a), Waits(a)), [Missing])
take_answered = |waits, id, input| {
	entry = waits.get(id)?
	Ok((Box.unbox(entry), if (keeps_owned(input)) waits else waits.remove(id)))
}

wait_ids : Waits(a) -> List(U64)
wait_ids = |waits| waits.values().map(|entry| Box.unbox(entry).id)

## Every issued request keeps the value and reader chosen by its plan.
## The reader is consumed only by a final result, never a progress report.
Held(a, output, error) : { value : a, read : (Result -> Try(output, error)) }

Planned(h) : { request : Request, held : h }

hold_asks : a, List(Core.Ask(output, error)) -> List(Planned(Held(a, output, error)))
hold_asks = |value, asks| asks.map(|{ request, read }| { request, held: { value, read } })

held_reaction : Core.Reaction(ctx, a, Try(output, error)) -> Core.Reaction(ctx, Held(a, output, error), Result)
held_reaction = |reaction| {
	run = reaction.run
	{
		run: |env, held, result| {
			answer = (held.read)(result)
			holder = [answer]
			kept_until(holder, run(env, held.value, answer))
		},
		progress: match reaction.progress {
			NoUpdates => NoUpdates
			Reporting(report) => Reporting({ every_ms: report.every_ms, run: |env, held, frame| (report.run)(env, held.value, frame) })
		},
	}
}

## Whether an answer has a turn of its own, or shares one with the answers
## around it until the next [Core.settle_collected] ([Core.collect]).
Sharing : [Alone, Shared]

## Apply the lifecycle's retirement decision before reaching the owner.
final_result : App(st), Sharing, { id : U64, res : Result, ended : Bool } -> App(st)
final_result = |Core.App.(AppBody.({ store, root, tx, programs })), sharing, { id, res, ended }| {
	(route, tx1) = life_step(tx, |life| FxCore.arrive(life, id, Final({ ends: ended })))
	match route {
		Deliver({ path, owner, live }) => enter_answer(Core.App.(AppBody.{ store, root, tx: start_batch(tx1), programs }), sharing, { path, id: owner, input: Final(res, live) })
		Stale | Unasked(_) => Core.App.(AppBody.{ store, root, tx: tx1, programs })
	}
}

## Deliver a non-final service frame without retiring the request.
deliver_update : App(st), Sharing, U64, Services.Frame -> App(st)
deliver_update = |Core.App.(AppBody.({ store, root, tx, programs })), sharing, id, frame| {
	(route, tx1) = life_step(tx, |life| FxCore.arrive(life, id, Report))
	match route {
		Deliver({ path, owner, .. }) => enter_answer(Core.App.(AppBody.{ store, root, tx: start_batch(tx1), programs }), sharing, { path, id: owner, input: ServiceUpdate(frame) })
		Stale => Core.App.(AppBody.{ store, root, tx: tx1, programs })
		Unasked(path) => crash "contract: service update was not requested for effect ${id.to_str()} at site ${show_path(path)}"
	}
}

deliver_service : App(st), Sharing, { id : U64, record : List(U8), handles : List(Services.HostHandle) } -> App(st)
deliver_service = |Core.App.(AppBody.({ store, root, tx, programs })), sharing, { id, record, handles }| {
	match Services.read_answer(record, handles) {
		Ok({ ended, answer }) => {
			is_update = match tx.fx.life.live.get(id) {
				Ok(entry) => !ended and entry.answers == Once and entry.progress
				Err(_) => False
			}
			instance = Core.App.(AppBody.{ store, root, tx, programs })
			if is_update {
				deliver_update(instance, sharing, id, answer)
			} else {
				final_result(instance, sharing, { id, res: ServiceResult(Services.result(Answered(answer))), ended })
			}
		}
		Err(reason) => crash "contract: malformed service result for request ${id.to_str()}: ${Str.inspect(reason)}"
	}
}

## Fire a routed answer: as a turn of its own, or into the shared one.
enter_answer : App(st), Sharing, { path : List(U32), id : U64, input : EffectInput } -> App(st)
enter_answer = |instance, sharing, { path, id, input }| match sharing {
	Alone => drain(turn(instance, path, 0, Fx({ id, input })))
	Shared => {
		Core.App.(AppBody.({ store, root, tx, programs })) = instance
		(walks, tx1) = answer_begins(tx)
		match call(root, store, Fire(path, 0, 0, Fx({ id, input })), tx1) {
			(root2, out, tx2) => {
				(env, wrote) = root_env_answer(out)
				Core.App.(AppBody.{ store: env, root: root2, tx: answer_wrote(tx2, walks, path, wrote), programs })
			}
		}
	}
}

## Settle the answers collected so far when a site has to see what the last of
## them wrote before the next handler runs. The question waits until there is a
## next answer: a settle reads the same values, and asking before it would read
## them twice.
noticed : App(st) -> App(st)
noticed = |Core.App.(AppBody.({ store, root, tx, programs }))| {
	answers = answers_of(tx)
	hit = answers.asks
	if answers.due or !Sig.any_bit(hit) {
		waiting = Core.App.(AppBody.{ store, root, tx, programs })
		if (answers.due) settle_answers(waiting) else waiting
	} else match call(root, store, Asks(hit), with_answers(tx, { ..answers, asks: Sig.empty })) {
		(root2, out, tx2) => {
			asked = Core.App.(AppBody.{ store: root_env_answer(out).0, root: root2, tx: tx2, programs })
			if (answers_of(tx2).due) settle_answers(asked) else asked
		}
	}
}

## Open the shared turn for an answer, and take the walks out of it. The turn
## would hold the list a second time while the answer runs, and a list held
## twice is copied when `answer_wrote` adds to it.
answer_begins : Tx -> (List(Walk), Tx)
answer_begins = |tx| {
	{ acts, open: _, begun, due, asks, cells, walks } = answers_of(tx)
	tx1 = if (begun) tx else probe_note(bump(tx, w_turns, 1), TurnBegan)
	(walks, with_answers(tx1, { acts, open: True, begun: True, due, asks, cells, walks: [] }))
}

## Add what an answer wrote to what the shared turn will refresh, and put its
## walks back.
answer_wrote : Tx, List(Walk), List(U32), Sig.Wrote -> Tx
answer_wrote = |tx, walks, path, wrote| {
	{ acts, open: _, begun, due, asks: _, cells, walks: _ } = answers_of(tx)
	waiting = Sig.from(wrote, 0)
	written = Sig.cells_of(wrote)
	with_answers(
		tx,
		{
			acts,
			open: False,
			begun,
			due: due or Sig.intersects(acts, Sig.mask_of(waiting)),
			asks: Sig.mask_and(acts, Sig.mask_of(written)),
			cells: Sig.union(cells, written),
			walks: if (Sig.is_empty(waiting)) walks else walks.append({ path, waiting }),
		},
	)
}

## The rest of a shared turn: one root pass for every cell its answers wrote,
## then a walk down the path of each answer that wrote layers, in arrival
## order, then the end of the turn and its follow-ups. A walk finds the
## layers that the pass or an earlier walk refreshed already settled.
settle_answers : App(st) -> App(st)
settle_answers = |Core.App.(AppBody.({ store, root, tx, programs }))| {
	{ acts, begun, cells, walks, .. } = answers_of(tx)
	if begun {
		var $env = store
		var $root = root
		var $tx = order_posts(with_answers(tx, { ..answers_none, acts }), cells)
		if !Sig.is_empty(cells) {
			mask = Sig.mask_of(cells)
			(root2, out, tx2) = call($root, $env, Changed(Turn(mask)), probe_note(bump($tx, w_dirty_roots, Sig.count(cells)), RootPass(mask)))
			(env2, _) = root_env_answer(out)
			$root = root2
			$env = env2
			$tx = tx2
		}
		for { path, waiting } in walks {
			(root2, out, tx2) = call($root, $env, Fire(path, 0, 0, Settle(waiting, False)), $tx)
			(env2, _) = root_env_answer(out)
			$root = root2
			$env = env2
			$tx = tx2
		}
		drain(Core.App.(AppBody.{ store: $env, root: $root, tx: flush_turn($tx, programs), programs }))
	} else {
		Core.App.(AppBody.{ store, root, tx, programs })
	}
}

## Any other input ends the shared turn first, and only the host can publish
## its commands.
check_no_answers : Tx -> {}
check_no_answers = |tx| if answers_of(tx).begun {
	crash "contract: collected answers must be settled before another input"
} else {}

clamp_interval : U32 -> U32
clamp_interval = |every_ms| if (every_ms < 16) 16 else every_ms

encode_transfer_payload : Core.Transfer -> List(U8)
encode_transfer_payload = |{ direction, done, total }| {
	dir = match direction {
		Sending => 1.U8
		Receiving => 2.U8
	}
	(flag, total_bytes) = match total {
		Unknown => (0.U8, 0.U64)
		Known(value) => (1.U8, value)
	}
	put_u64(put_u64([dir], done).append(flag), total_bytes)
}

decode_transfer_payload : List(U8) -> Core.Transfer
decode_transfer_payload = |bytes| {
	if bytes.len() != 18 {
		crash "contract: transfer progress payload needs exactly 18 bytes"
	}
	direction = match bytes.get(0) {
		Ok(1) => Sending
		Ok(2) => Receiving
		_ => crash "contract: transfer progress direction must be 1 or 2"
	}
	done = get_u64(bytes, 1, "transfer progress")
	total_bytes = get_u64(bytes, 10, "transfer progress")
	total = match bytes.get(9) {
		Ok(0) if total_bytes == 0 => Unknown
		Ok(1) => Known(total_bytes)
		_ => crash "contract: transfer progress total flag must be 0 with zero total, or 1"
	}
	{ direction, done, total }
}

decode_transfer_frame : Services.Update -> Core.Transfer
decode_transfer_frame = |{ tag, payload, handles }| {
	if tag != 26 or !handles.is_empty() {
		crash "contract: transfer progress requires tag 26 with no handles"
	}
	decode_transfer_payload(payload)
}

## Decode one non-terminal transfer report from the 19-byte legacy tag-26 framing.
decode_progress : List(U8) -> Core.Transfer
decode_progress = |bytes| {
	if bytes.len() != 19 {
		crash "contract: transfer progress needs exactly 19 bytes"
	}
	decode_transfer_payload(bytes.drop_first(1))
}

## Internal input for a request’s ordinary turn. A final result carries the
## liveness decision already made at ingress; a non-final service frame keeps
## the id live.
EffectInput : [Final(Result, Bool), ServiceUpdate(Services.Frame)]

## An answer or a follow-up on its way to the site that waits for `id`.
Arrived : { id : U64, input : EffectInput }

UpdateHandler(ctx, a) : [NoUpdates, Reporting({ every_ms : U32, run : (ctx, a, Services.Update -> (ctx, Sig.Wrote)) })]

is_progress : EffectInput -> Bool
is_progress = |input| match input {
	ServiceUpdate(_) => True
	Final(_, _) => False
}

## The result ingress already decided whether the id remains live. Carry
## that fact through routing, including a terminal subscription or refusal,
## so retirement releases its reader without another in-flight lookup.
keeps_owned : EffectInput -> Bool
keeps_owned = |input| match input {
	Final(_, live) => live
	ServiceUpdate(_) => True
}

progress_interval : Core.Reaction(ctx, a, result) -> U32
progress_interval = |reaction| match reaction.progress {
	NoUpdates => 0
	Reporting(report) => report.every_ms
}

supports_progress : Request -> Bool
supports_progress = |request| match request {
	ServiceRequest(sent) => Services.request_data(sent).policy.delivery == OneShotWithProgress
	_ => False
}

count_delivery : Tx, EffectInput -> Tx
count_delivery = |tx, input| if (is_progress(input)) bump(tx, 47, 1) else fx_count(tx, Delivered)

run_reaction : Core.Reaction(ctx, a, Result), ctx, a, EffectInput, List(U32) -> (ctx, Sig.Wrote)
run_reaction = |reaction, env, a, input, site| match input {
	Final(result, _) => (reaction.run)(env, a, result)
	ServiceUpdate(frame) => match reaction.progress {
		Reporting(report) => (report.run)(env, a, frame)
		NoUpdates => crash "contract: service update requires an update reaction at site ${show_path(site)}"
	}
}

combine_updates : UpdateHandler(ctx, a), UpdateHandler(ctx, a) -> UpdateHandler(ctx, a)
combine_updates = |first, second| match (first, second) {
	(NoUpdates, report) | (report, NoUpdates) => report
	(Reporting(left), Reporting(right)) => Reporting({
		every_ms: left.every_ms.min(right.every_ms),
		run: |env, a, frame| {
			(e1, w1) = (left.run)(env, a, frame)
			(e2, w2) = (right.run)(e1, a, frame)
			(e2, Sig.union(w1, w2))
		},
	})
}

## Fixed per effect site: `plan` gives the requests for the value at
## mount, and `step` those for a change from the value last seen to a new
## one at the site's path (`plan` of the new value, except for `on_post`,
## which checks the change).
EffectCfg(ctx, a, h) : { v : Signal(ctx, a), plan : (ctx, a -> List(Planned(h))), step : (ctx, a, a, List(U32) -> List(Planned(h))), react : Reaction(ctx, h, Result), path : List(U32), only : Delivery(ctx, h) }

## `step` is the last step, which each request carries. The question reads the environment
## supplied to an orphan's eventual turn, never a captured store or context.
Delivery(ctx, h) : [Every, Current({ step : U64, question : (ctx, h -> Bool) })]

accepts_result : Delivery(ctx, h), Owned(h) -> Bool
accepts_result = |only, entry| match only {
	Every => True
	Current({ step, .. }) => entry.step == step
}

## Issue the requests of one step. Only a site that keeps the current step
## counts them.
issue_effect : EffectCfg(ctx, a, h), { tx : Tx, planned : List(Planned(h)), owned : Waits(h) } -> (EffectCfg(ctx, a, h), Tx, Waits(h))
issue_effect = |cfg, { tx, planned, owned }| {
	(only, approved, now) = match cfg.only {
		Every => (Every, planned, 0)
		Current({ step, question }) => (Current({ step: step + 1, question }), check_site_plan(planned, { site: Current, path: cfg.path }), step + 1)
	}
	(next, issued) = issue_step(tx, cfg.path, approved, owned, { progress_ms: progress_interval(cfg.react), step: now })
	({ ..cfg, only }, next, issued)
}

## Check every entry before the site mutates the table, including at a zero
## cap or when the platform already supplied a local refusal.
check_site_plan : List(Planned(h)), { site : [Latest, Current], path : List(U32) } -> List(Planned(h))
check_site_plan = |planned, { site, path }| {
	for ask in planned {
		problem = match ask.request {
			ServiceRequest(sent) => Services.site_problem(site, Services.request_data(sent).policy)
			_ => if (site == Current and answered_as(ask.request) != Once) CurrentRepeated else Allowed
		}
		match problem {
			Allowed => {}
			SupersedeForbidden => crash "contract: service request forbids supersession at site ${show_path(path)}"
			CurrentForbidden => crash "contract: service request forbids keep_current at site ${show_path(path)}"
			CurrentRepeated => crash "contract: keep_current cannot issue a request that is answered more than once at site ${show_path(path)}; use watch_latest to stop an older one"
		}
	}
	planned
}

## The `step` of a site that issues `plan` of each new value.
replanned : (a -> List(request)) -> (a, a, List(U32) -> List(request))
replanned = |plan| |_, a, _| plan(a)

with_fx : Tx, (Fx -> Fx) -> Tx
with_fx = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, f| { cmds, next, free, routes, work, paths, site_free, observations, fx: f(fx), probe }

## Change the request lifecycle (see `FxCore`) and nothing else of the turn.
with_life : Tx, (FxCore.Life(HeldRequest, Result) -> FxCore.Life(HeldRequest, Result)) -> Tx
with_life = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, f| {
	{ life, budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch, answers } = fx
	{ cmds, next, free, routes, work, paths, site_free, observations, fx: { life: f(life), budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch, answers }, probe }
}

## Ask the request lifecycle a decision that changes it, and take the
## answer out. The turn and the effect record are taken apart and put back
## together so the lifecycle is handed over uniquely and updated in place.
life_step : Tx, (FxCore.Life(HeldRequest, Result) -> (a, FxCore.Life(HeldRequest, Result))) -> (a, Tx)
life_step = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, f| {
	{ life, budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch, answers } = fx
	(answer, life2) = f(life)
	(answer, { cmds, next, free, routes, work, paths, site_free, observations, fx: { life: life2, budget, registered, refs, focus, ref_pos, cleanups, guard, startup, batch, answers }, probe })
}

fx_count : Tx, [Delivered, Stale] -> Tx
fx_count = |tx, k| with_life(
	tx,
	|life| match k {
		Delivered => FxCore.count(life, Delivered)
		Stale => FxCore.count(life, Stale)
	},
)

answered_as : Request -> FxCore.Answers
answered_as = |req| match req {
	ServiceRequest(sent) => match Services.request_data(sent).policy.delivery {
		Subscription => Endless
		Parts => Parts
		OneShot | OneShotWithProgress => Once
	}
	_ => Once
}

## A subscription is identified by its declared policy. A one-shot service
## and a same-turn follow-up may both be used from keep_current.
expect {
	[test_ask(Subscription).sent(), test_ask(Parts).sent(), test_ask(OneShot).sent(), Self].map(answered_as) == [Endless, Parts, Once, Once]
}

expect {
	ask = test_ask(OneShot)
	page = Core.keep_current(Core.const({}), |_| [ask], Core.ignore({}))
	(mounted, bytes) = Core.take_cmds(Core.mount(page), [])
	answer = put_req([32], 1, ask.sent(), 0)
	Core.fx_live(mounted) == [1] and bytes.drop_first(bytes.len() - answer.len()) == answer and Core.settled(mounted).is_ok()
}

## Requests that survive their site's disposal (design.md: an admitted
## effect reparents). Subscriptions, intervals, timers and operations on
## files on the page are scoped: disposal stops them. A platform service's
## policy specifies its lifetime.
is_kept : Request -> Bool
is_kept = |req| match req {
	ServiceRequest(sent) => Services.request_data(sent).policy.dispose == Keep
	_ => False
}

## The operands of a request (design.md, Appendix B), sent or waiting. `id` is
## its request id or its ticket's number.
put_req : List(U8), U64, Request, U32 -> List(U8)
put_req = |c, id, req, progress_ms| match req {
	ServiceRequest(sent) => {
		{ kind, payload, handles, policy, .. } = Services.request_data(sent)
		header = put_u32(put_u16(put_u64(c, id), kind), if (policy.delivery == OneShotWithProgress) progress_ms else 0)
		put_service_body(header, { payload, handles })
	}
	_ => crash "contract: an unawaited command cannot issue a request"
}

## Both service opcodes end with a token list and a length-prefixed byte
## list. Values that exceed the wire width fail before changing the batch.
put_service_body : List(U8), { payload : List(U8), handles : List(Services.HostHandle) } -> List(U8)
put_service_body = |head, { payload, handles }| {
	if handles.len() > 0xffffffff or payload.len() > 0xffffffff {
		crash "contract: service operands exceed wire width"
	}
	tokens = handles.fold(put_u32(head, handles.len().to_u32_wrap()), |bytes, handle| put_u64(bytes, handle.token()))
	body = put_u32(tokens, payload.len().to_u32_wrap())
	if (payload.is_empty()) body else body.concat(payload)
}

## Admit an awaited request. When the table is full, one that a post asked for
## waits and any other is refused.
fx_admit : Tx, List(U32), Request -> (U64, Tx)
fx_admit = |tx, path, req| fx_admit_progress(tx, path, req, { ticket: 0, progress_ms: 0, may_wait: False })

fx_admit_progress : Tx, List(U32), Request, { ticket : U64, progress_ms : U32, may_wait : Bool } -> (U64, Tx)
fx_admit_progress = |tx, path, req, { ticket: known, progress_ms, may_wait }| {
	{ exclusive, local, busy } = match req {
		ServiceRequest(sent) => {
			{ kind, payload, policy, local_refusal, .. } = Services.request_data(sent)
			refusal = match local_refusal {
				Refused(_) => local_refusal
				None => (tx.fx.budget)({ kind, payload })
			}
			{
				exclusive: policy.exclusive,
				local: match refusal {
					None => None
					Refused(reason) => Refuse(ServiceResult(Services.result(LocalRefused(reason))))
				},
				busy: ServiceResult(Services.result(Busy)),
			}
		}
		_ => { exclusive: 0, local: None, busy: Refused }
	}
	check_request_ids(tx)
	(admission, t1) = life_step(tx, |life| FxCore.admit(life, { ticket: known, path, answers: answered_as(req), progress: progress_ms > 0 and supports_progress(req), exclusive, wait: if (may_wait) Hold({ request: req, progress_ms }) else No, local, busy, full: Refused }))
	# Only an admitted request contributes an effect record to the batch.
	match admission {
		Refused(id) => (id, turn_end_later(t1, path, req))
		Waits(ticket) => (ticket, turn_end_later(t1, path, req))
		# The limit is read from the turn that goes on. Reading it from `tx` would hold
		# the tables of requests a second time through the step above, and copy them.
		Crowded(id) => {
			most = t1.fx.life.max.to_str()
			(id, emit_op(turn_end_later(t1, path, req), 37, |c| put_str(c, "The app has ${most} subscriptions open, which is the most it may have. The next one, at site ${show_path(path)}, was refused, and so is any other until one ends.")))
		}
		TooMany => crash "resource_limit: ${FxCore.max_waiting.to_str()} requests wait for a slot at site ${show_path(path)}: the app posts without end, such as a handler that posts more than once for each answer"
		Admitted(id) => {
			(id, send_request(turn_end_later(t1, path, req), id, { request: req, progress_ms }))
		}
	}
}

send_request : Tx, U64, HeldRequest -> Tx
send_request = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }, id, { request, progress_ms }| {
	cmds: put_req(cmds.append(32), id, request, progress_ms),
	next,
	free,
	routes,
	work: add_work(work, 13, 1),
	paths,
	site_free,
	observations,
	fx,
	probe,
}

## Send what waits, as far as slots are free, and give the host the requests
## that go on waiting. Each request is encoded once, by one or the other.
##
## Of a request that the host holds, the handles stay here until it is sent or
## dropped. A host lets go of a file when the instance does, so without them a
## post could name a file that the app no longer holds when its turn comes. The
## turn that sends it lets go of them, as the turn of a post that never waited
## does, and a host drains releases after it has performed the batch.
serve_waiting : Tx -> Tx
serve_waiting = |tx| {
	var $tx = tx
	var $serving = $tx.fx.life.waits.first != 0
	while $serving {
		check_request_ids($tx)
		(served, t1) = life_step($tx, |life| FxCore.serve(life, kept_of))
		$tx = match served {
			Send({ id, held: Here(request), .. }) => send_request(t1, id, request)
			Send({ id, ticket, held: WithHost(_) }) => {
				sent = emit_op(t1, 35, |c| put_u64(put_u64(c, FxCore.ticket_number(ticket)), id))
				{ ..sent, work: add_work(sent.work, 13, 1) }
			}
			Tell({ ticket, held }) => emit_op(t1, 34, |c| put_req(c, FxCore.ticket_number(ticket), held.request, held.progress_ms))
			Served => {
				$serving = False
				t1
			}
		}
	}
	$tx
}

## What the engine keeps of a request that the host holds.
kept_of : HeldRequest -> HeldRequest
kept_of = |{ request, .. }| match request {
	ServiceRequest(sent) => {
		{ kind, payload: _, handles, policy, local_refusal } = Services.request_data(sent)
		{ request: if (handles.is_empty()) Self else ServiceRequest(Services.request({ kind, payload: [], handles, policy, local_refusal })), progress_ms: 0 }
	}
	_ => { request: Self, progress_ms: 0 }
}

## Give up a request of a site and say so to the host, if it has it.
fx_give_up : Tx, U64 -> Tx
fx_give_up = |tx, owner| {
	(gave, t1) = life_step(tx, |life| FxCore.give_up(life, owner))
	match gave {
		Cancelled(id) => emit_op(t1, 14, |c| put_u64(c, id))
		Withdrawn({ with_host }) => if (with_host) emit_op(t1, 36, |c| put_u64(c, FxCore.ticket_number(owner))) else t1
		Dropped | Gone => t1
	}
}

## Refuse a request without admitting it: it takes an id but no slot, sends
## nothing and is not in the in-flight table, and its result is queued for
## the next turn as the in-flight bound's `Refused` is, counted with it.
fx_refuse : Tx, List(U32), Result -> (U64, Tx)
fx_refuse = |tx, path, res| {
	check_request_ids(tx)
	life_step(tx, |life| FxCore.refuse(life, path, res))
}

## Ids are never given twice, so an instance ends with its last one.
check_request_ids : Tx -> {}
check_request_ids = |tx| {
	if !FxCore.has_request(tx.fx.life.next) {
		crash "resource_limit: the instance issued ${FxCore.last_request.to_str()} requests, and an id is never used twice"
	}
	if !FxCore.has_ticket(tx.fx.life.inner) {
		crash "resource_limit: the instance issued ${FxCore.last_request.to_str()} internal ids, and a ticket is never used twice"
	}
}

## Queue reference resolution or a check against the platform's declarations.
turn_end_later : Tx, List(U32), Request -> Tx
turn_end_later = |tx, path, req| {
	entry = match req {
		Focus(n) => Focus(1, n)
		Blur(n) => Focus(2, n)
		SelectText(n) => Focus(3, n)
		ApplyValue(n) => Focus(4, n)
		FocusInPlace(n) => Focus(5, n)
		ScrollIntoView(n, props) => ScrollIntoView(n, props)
		ScrollTo(n, props) => ScrollTo(n, props)
		ServiceRequest(service) => CheckService(service.kind(), service.payload(), path)
		_ => Skip
	}
	match entry {
		Skip => tx
		Focus(op, n) => with_fx(tx, |fx| { ..fx, focus: fx.focus.append(Focus(op, n)) })
		ScrollIntoView(n, props) => with_fx(tx, |fx| { ..fx, focus: fx.focus.append(ScrollIntoView(n, props)) })
		ScrollTo(n, props) => with_fx(tx, |fx| { ..fx, focus: fx.focus.append(ScrollTo(n, props)) })
		CheckService(kind, payload, site) => with_fx(tx, |fx| { ..fx, focus: fx.focus.append(CheckService(kind, payload, site)) })
	}
}

## Queue a follow-up turn for `path` with result `res`.
fx_follow : Tx, U64, List(U32), Result -> (U64, Tx)
fx_follow = |tx, ticket, path, res| life_step(tx, |life| FxCore.follow(life, ticket, path, res))

## Issue a site's requests for value `a`.
issue : Tx, List(U32), List(Planned(h)), Waits(h) -> (Tx, Waits(h))
issue = |tx, path, reqs, owned| issue_progress(tx, path, reqs, owned, 0)

issue_progress : Tx, List(U32), List(Planned(h)), Waits(h), U32 -> (Tx, Waits(h))
issue_progress = |tx, path, reqs, owned, progress_ms| issue_step(tx, path, reqs, owned, { progress_ms, step: 0 })

issue_step : Tx, List(U32), List(Planned(h)), Waits(h), { progress_ms : U32, step : U64 } -> (Tx, Waits(h))
issue_step = |tx, path, reqs, owned, { progress_ms, step }| {
	var $tx = tx
	var $issued = []
	var $at = 0
	for planned in reqs {
		req = planned.request
		a = planned.held
		at = $at
		$at = $at + 1
		$tx = match issue_one($tx, path, req, { ticket: 0, progress_ms, may_wait: False }) {
			(id, t1) => {
				if is_owned(req) {
					$issued = $issued.append(by_id({ id, keep: is_kept(req), a, at, step }))
				}
				t1
			}
		}
	}
	($tx, owned.add_all($issued))
}

## Whether a site waits for an answer to a request.
is_owned : Request -> Bool
is_owned = |req| match req {
	ViewTransition(_) | Focus(_) | Blur(_) | SelectText(_) | ApplyValue(_) | FocusInPlace(_) | ScrollIntoView(_, _) | ScrollTo(_, _) | ServiceCommand(_) => False
	_ => True
}

## Issue one request, and answer the id by which its site knows it: its `ticket`
## when it was held. The id says nothing where the site waits for no answer.
issue_one : Tx, List(U32), Request, { ticket : U64, progress_ms : U32, may_wait : Bool } -> (U64, Tx)
issue_one = |tx, path, req, { ticket, progress_ms, may_wait }| match req {
	ViewTransition(types) => (0, with_fx(tx, |fx| collect_transition(fx, types)))
	# Settled at the end of the turn (see [TurnEnd]).
	Focus(_) | Blur(_) | SelectText(_) | ApplyValue(_) | FocusInPlace(_) | ScrollIntoView(_, _) | ScrollTo(_, _) => (0, turn_end_later(tx, path, req))
	Self => fx_follow(tx, ticket, path, Now)
	ServiceCommand(sent) => {
		{ kind, payload, handles } = Services.command_data(sent)
		{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe } = tx
		(
			0,
			{
				cmds: put_service_body(put_u16(cmds.append(33), kind), { payload, handles }),
				next,
				free,
				routes,
				work: add_work(work, w_service_commands, 1),
				paths,
				site_free,
				observations,
				probe,
				fx: { ..fx, focus: fx.focus.append(CheckService(kind, payload, path)) },
			},
		)
	}
	_ => fx_admit_progress(tx, path, req, { ticket, progress_ms, may_wait })
}

## Note the order of a turn's posts before the pass that takes them, when they went
## to more than one outbox. Those of one are taken in their order as it is.
order_posts : Tx, Sig.Wrote -> Tx
order_posts = |tx, { posts, .. }| if (Sig.is_mixed(posts)) with_life(tx, |life| FxCore.order_posts(life, posts)) else tx

## Issue the requests of the turn's posts, when it ends.
send_held : Tx -> Tx
send_held = |tx| if !FxCore.has_posts(tx.fx.life.used.posts) {
	tx
} else {
	(held, t1) = life_step(tx, FxCore.take_held)
	var $tx = t1
	var $at = 0
	while $at < held.len() {
		$tx = match held.get($at) {
			Ok({ ticket, path, req: Asked({ request, progress_ms }) }) => issue_one($tx, path, request, { ticket, progress_ms, may_wait: True }).1
			_ => $tx
		}
		$at = $at + 1
	}
	$tx
}

## A disposed site's requests (design.md, "Disposal and reparenting"):
## requests with a keep policy, sent or waiting, reparent to a surviving ancestor;
## subscriptions and scoped requests are stopped (CANCEL) and forgotten;
## queued follow-ups it would have received are dropped and counted stale.
fx_dispose : Tx, Reaction(ctx, a, Result), Waits(a), List(U32) -> (List(Orphan(ctx)), Tx)
fx_dispose = |tx, react, owned, site| {
	run = |env, a, input, path| run_reaction(react, env, a, input, path)
	fx_dispose_by(
		tx,
		{
			owned,
			orphan: |entry| {
				a = entry.a
				{
					id: entry.id,
					run: plain_answer(|current, input| run(current, a, input, site)),
				}
			},
		},
	)
}

## Only orphan construction varies by delivery policy; cancellation, queued
## refusal cleanup and reparenting remain the one per-kind disposal law.
fx_dispose_by : Tx, { owned : Waits(a), orphan : (Owned(a) -> Orphan(ctx)) } -> (List(Orphan(ctx)), Tx)
fx_dispose_by = |tx, { owned, orphan }| {
	var $tx = tx
	var $orph = []
	for boxed in owned.values() {
		o = Box.unbox(boxed)
		id = o.id
		if o.keep and FxCore.outstanding($tx.fx.life, id) {
			$orph = $orph.append(orphan(o))
		} else {
			$tx = fx_give_up($tx, id)
		}
	}
	($orph, $tx)
}

## Current orphans retain only their reader, issued-for value and declared
## question code. Older orphans need neither snapshot nor reader.
effect_dispose : EffectCfg(ctx, a, h), { tx : Tx, owned : Waits(h) } -> (List(Orphan(ctx)), Tx)
effect_dispose = |cfg, { tx, owned }| match cfg.only {
	Every => fx_dispose(tx, cfg.react, owned, cfg.path)
	Current({ step, question }) => {
		react = cfg.react
		path = cfg.path
		fx_dispose_by(
			tx,
			{
				owned,
				orphan: |entry| if entry.step == step {
					asked = entry.a
					{
						id: entry.id,
						run: plain_answer(|current, input| if (question(current, asked)) run_reaction(react, current, asked, input, path) else (current, Sig.none)),
					}
				} else { id: entry.id, run: plain_answer(|current, _input| (current, Sig.none)) },
			},
		)
	}
}

## A surviving site takes over orphans: their results now route to it.
fx_adopt : Tx, List(U32), List(Orphan(ctx)) -> Tx
fx_adopt = |tx, path, orphans| {
	if orphans.is_empty() {
		tx
	} else {
		ids = orphans.map(|o| o.id)
		with_life(tx, |life| FxCore.adopt(life, path, ids))
	}
}

## An effect result arriving at the site path itself (not below it).
leaf_fx : List(U32), U64, Payload -> Try(Arrived, [NotFx])
leaf_fx = |path, pos, payload| {
	if pos >= path.len() {
		match payload {
			Fx(arrived) => Ok(arrived)
			_ => Err(NotFx)
		}
	} else {
		Err(NotFx)
	}
}

## Deliver a result to an adopted orphan: its reaction runs in this
## site's current environment; writes to retired states are counted as
## skipped. An id this site does not hold is dropped and counted stale.
adopt_deliver : Adopted(ctx), ctx, Arrived, List(U32), Tx -> (Adopted(ctx), Out(ctx), Tx)
adopt_deliver = |adopted, env, { id, input: res }, path, tx| {
	match adopted.get(id) {
		Ok(boxed) => {
			run = Box.unbox(boxed).run
			kept = if (keeps_owned(res)) adopted else adopted.remove(id)
			{ env: after, wrote, skipped, late } = answer_run(run, env, res)
			(all, t1) = hold_late(kept, late, path, with_life(count_delivery(tx, res), |life| FxCore.count(life, Skipped(skipped))))
			(all, Pending(after, wrote), t1)
		}
		Err(_) => (adopted, Pending(env, Sig.none), fx_count(tx, Stale))
	}
}

## Take the posts that a reaction made to an outbox that has gone. They are sent at the
## end of the turn, in the order of all posts, and this site gets their answers.
## Only what goes on after its site has gone is asked for: the rest would be
## cancelled with the site, and counts as skipped.
hold_late : Adopted(ctx), List(Late(ctx)), List(U32), Tx -> (Adopted(ctx), Tx)
hold_late = |adopted, late, path, tx| {
	var $adopted = adopted
	var $tx = tx
	for { outbox, requests } in late {
		first = $tx.fx.life.inner
		var $reqs = List.with_capacity(requests.len())
		var $orphans = List.with_capacity(requests.len())
		var $skipped = 0
		for { held, run } in requests {
			is_answered = is_owned(held.request)
			if !is_answered or is_kept(held.request) {
				if is_answered {
					$orphans = $orphans.append({ id: first + $reqs.len(), run })
				}
				$reqs = $reqs.append(held)
			} else {
				$skipped = $skipped + 1
			}
		}
		reqs = $reqs
		skipped = $skipped
		$adopted = adopts($adopted, $orphans)
		$tx = with_life($tx, |life| FxCore.count(FxCore.hold(life, { outbox, path, reqs, counts: [reqs.len()], sent: False }), Skipped(skipped)))
	}
	($adopted, $tx)
}

## Lower orphans through a derived layer at `depth` being disposed with final value
## `v`: the layer is a discarded snapshot.
lower_in : List(Orphan(In(ctx, s))), s, U64 -> List(Orphan(ctx))
lower_in = |orphans, v, depth| lower_by(orphans, { enter: |outer| In.{ outer, value: v }, leave: |{ outer, .. }| outer, depth, posted: |_| NoOutbox })

## The same for a layer of a state or an outbox. What a reaction posts to an outbox that
## has gone is sent all the same, with the last value of each layer that has gone.
lower_layer : List(Orphan(In(ctx, s))), s, Layer(ctx, s) -> List(Orphan(ctx))
lower_layer = |orphans, v, layer| if orphans.is_empty() {
	[]
} else {
	held = emptied_layer(layer, v, True)
	lower_by(
		orphans,
		{
			enter: |outer| In.{ outer, value: held },
			leave: |{ outer, .. }| outer,
			depth: depth_of(layer),
			posted: |env| match layer {
				State(_) | StateWaits(_) => NoOutbox
				Outbox(end) | OutboxWaits(end) => match ask_end(end, Late(env)) {
					Posted(late) => Late(late)
					_ => crash "internal: Core.lower_layer: an outbox without what it would send"
				}
			},
		},
	)
}

## Lower orphans through a removed row (key and item are snapshots).
lower_row : List(Orphan(Row(ctx, item))), Str, item, U64 -> List(Orphan(ctx))
lower_row = |orphans, key, item, depth| lower_by(orphans, { enter: |outer| Row.{ outer, key, item }, leave: |{ outer, .. }| outer, depth, posted: |_| NoOutbox })

## Lower orphans through a removed view row (its key is a snapshot).
lower_view_row : List(Orphan(ViewRow(ctx, k))), k, U64 -> List(Orphan(ctx))
lower_view_row = |orphans, key, depth| lower_by(orphans, { enter: |outer| ViewRow.{ outer, key }, leave: |{ outer, .. }| outer, depth, posted: |_| NoOutbox })

## How to run an answer of a scope that has gone from the scope around it: `enter`
## makes its environment, `leave` takes the surviving one back out, `depth` is the
## layer between them, and `posted` answers what its outbox would send.
Lowering(outer, inner) : { enter : (outer -> inner), leave : (inner -> outer), depth : U64, posted : (inner -> [NoOutbox, Late(List(Late(inner)))]) }

lower_by : List(Orphan(inner)), Lowering(outer, inner) -> List(Orphan(outer))
lower_by = |orphans, how| orphans.map(|{ id, run }| { id, run: lower_run(run, how) })

lower_run : Answering(inner), Lowering(outer, inner) -> Answering(outer)
lower_run = |run, how| Answering(
	|outer, input| {
		{ env, wrote, skipped, late } = answer_run(run, (how.enter)(outer), input)
		here = !Sig.is_empty(Sig.from(wrote, how.depth))
		(all, lost) = if !here {
			(late, 0)
		} else match (how.posted)(env) {
			NoOutbox => (late, 1)
			Late(more) => (late.concat(more), 0)
		}
		{
			env: (how.leave)(env),
			wrote: Sig.below(wrote, how.depth),
			skipped: skipped + lost,
			late: all.map(|{ outbox, requests }| { outbox, requests: requests.map(|asked| { held: asked.held, run: lower_run(asked.run, how) }) }),
		}
	},
)

## An answer that runs only while `lets` says so of the environment, and counts as
## skipped otherwise, and so for all that comes of it.
answer_while : Answering(ctx), (ctx -> Bool) -> Answering(ctx)
answer_while = |run, lets| Answering(
	|env, input| if lets(env) {
		answered = answer_run(run, env, input)
		{ ..answered, late: answered.late.map(|{ outbox, requests }| { outbox, requests: requests.map(|asked| { held: asked.held, run: answer_while(asked.run, lets) }) }) }
	} else { env, wrote: Sig.none, skipped: 1, late: [] },
)

## The selectors of a template's holes, as its site's columns start them.
plan_selectors : Plan(r) -> List(Selector(r))
plan_selectors = |plan| plan.holes.map(|hole| hole.selector)

## Take a site's dropped rows and lower their orphans to the site.
take_dropped : Cols(Row(ctx, item), item), U64 -> (Cols(Row(ctx, item), item), List(Orphan(ctx)))
take_dropped = |cols, depth| {
	if cols.dropped.is_empty() {
		(cols, [])
	} else {
		{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes } = cols
		var $o = []
		for d in dropped {
			$o = $o.concat(lower_row(d.orphans, d.key, d.item, depth))
		}
		({ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped: [], shown, pending_echo, rnodes }, $o)
	}
}

## Take a view site's dropped rows and lower their orphans to the site.
## A view row's row is not part of its context (which holds the table's
## key): a read of it reads the table. Each dropped row captures the
## table lifetime stamp (epoch and entry serial) it belonged to when
## disposed: an orphan runs only while the table still holds the key with
## that exact stamp, and reads the row as the table holds it then. When the
## key has left the table, or was removed and re-inserted with a new entry
## serial (or the table was replaced whole), the orphan's reaction (or
## progress decision) does not run, its result still counts as delivered
## and the run counts once as `skipped`. This costs one lookup of the key
## per result, and nothing for a row that leaves without orphans.
take_dropped_view : Cols(ViewRow(ctx, k), k), U64, ctx, (ctx, k -> Try(TableCore.Stamp, [Missing])), (ctx, k -> Try(TableCore.Stamp, [Missing])) -> (Cols(ViewRow(ctx, k), k), List(Orphan(ctx)))
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
take_dropped_view = |cols, depth, now_env, orphan_stamp, live_stamp| {
	if cols.dropped.is_empty() {
		(cols, [])
	} else {
		{ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped, shown, pending_echo, rnodes } = cols
		var $o = []
		for d in dropped {
			row_key = d.item
			captured = orphan_stamp(now_env, row_key)
			for lowered in lower_view_row(d.orphans, row_key, depth) {
				$o = $o.append({
					id: lowered.id,
					run: answer_while(
						lowered.run,
						|env| match captured {
							Ok(expected) => live_stamp(env, row_key) == Ok(expected)
							Err(Missing) => False
						},
					),
				})
			}
		}
		({ items, keys, order, free, index, lasts, kids, binds, made, pend, dirty, sels, known, kid_mask, dropped: [], shown, pending_echo, rnodes }, $o)
	}
}

## An effect site. `initial`: also issue for the value at mount.
effect : Signal(ctx, a), Bool, (a -> List(Core.Ask(output, error))), (a, a, List(U32) -> List(Core.Ask(output, error))), Reaction(ctx, a, Try(output, error)), [Every, Current] -> Elem(ctx)
	where [a.is_eq : a, a -> Bool]
effect = |v, initial, plan, step, react, delivery| effect_reading(v, initial, |_, value| plan(value), |_, before, value, path| step(before, value, path), react, delivery)

## The plan borrows the current environment only while issuing. The site
## retains its watched value, never a reading used to construct the requests.
effect_reading : Signal(ctx, a), Bool, (ctx, a -> List(Core.Ask(output, error))), (ctx, a, a, List(U32) -> List(Core.Ask(output, error))), Reaction(ctx, a, Try(output, error)), [Every, Current] -> Elem(ctx)
	where [a.is_eq : a, a -> Bool]
effect_reading = |v, initial, plan, step, react, delivery| Site(
	Mount(
		|env, args, tx| {
			a = (v.read)(env)
			question = v.read
			cfg = {
				v,
				plan: |current, value| hold_asks(value, plan(current, value)),
				step: |current, before, value, path| hold_asks(value, step(current, before, value, path)),
				react: held_reaction(react),
				path: args.path,
				only: match delivery {
					Every => Every
					Current => Current({ step: 0, question: |current, held| question(current) == held.value })
				},
			}
			t1 = acts_on(count_evals(tx, 1), Sig.mask_or(args.over, eff_mask(v)))
			if initial {
				(cfg2, t2, owned) = issue_effect(cfg, { tx: t1, planned: (cfg.plan)(env, a), owned: no_waits() })
				(effect_inst(cfg2, a, owned), eff_mask(v), t2)
			} else {
				(effect_inst(cfg, a, no_waits()), eff_mask(v), t1)
			}
		},
	),
	|_| eff_mask(v),
)

## Fixed for an `on_post` site: the outbox, what it holds, and what to do
## with each post. Only these requests may wait for a slot, because each stands for
## something that was done once. The other sites follow a value and ask again.
PostCfg(ctx, a, h) : { id : U64, mask : Sig.Mask, posts : (ctx -> Core.Posts(a)), plan : (ctx, a -> List(Planned(h))), react : Reaction(ctx, h, Result), path : List(U32) }

post_site : Core.Outbox(ctx, item), (ctx, item -> List(Core.Ask(output, error))), Reaction(ctx, item, Try(output, error)) -> Elem(ctx)
post_site = |{ posts: { mask, get, .. }, id }, plan, react| Site(
	Mount(
		|env, args, tx| {
			cfg = { id, mask, posts: get, plan: |e, item| hold_asks(item, plan(e, item)), react: held_reaction(react), path: args.path }
			(t1, owned) = send_posts(cfg, env, no_waits(), acts_on(count_evals(tx, 1), Sig.mask_or(args.over, mask)))
			(post_inst(cfg, owned), mask, t1)
		},
	),
	|_| mask,
)

sender_of : (ctx, item -> List(Core.Ask(output, error))), Reaction(ctx, item, Try(output, error)) -> Core.Sender(ctx, item)
sender_of = |plan, react| {
	here: |box| post_site(box, plan, react),
	inside: |box| post_site(box, |{ outer, .. }, item| plan(outer, item), lifted_reaction(react)),
	late: |{ outer, value }, outbox, path| value.lists.joined().map(|item| late_post(outbox, hold_asks(item, plan(outer, item)), held_reaction(lifted_reaction(react)), path)),
}

## What a sender would do for a post, had its layer not gone.
late_post : U64, List(Planned(h)), Reaction(ctx, h, Result), List(U32) -> Late(ctx)
late_post = |outbox, planned, react, path| {
	outbox,
	requests: planned.map(
		|{ request, held }| {
			held: { request, progress_ms: progress_interval(react) },
			run: Answering(
				|env, input| {
					(next, wrote) = run_reaction(react, env, held, input, path)
					{ env: next, wrote, skipped: 0, late: [] }
				},
			),
		},
	),
}

## A reaction of the enclosing context inside a layer nested in it.
lifted_reaction : Core.Reaction(ctx, a, result) -> Core.Reaction(In(ctx, s), a, result)
lifted_reaction = |reaction| {
	run = reaction.run
	{
		run: |env, a, res| {
			{ outer, value } = env
			(after, wrote) = run(outer, a, res)
			(In.{ outer: after, value }, wrote)
		},
		progress: match reaction.progress {
			NoUpdates => NoUpdates
			Reporting(report) => Reporting({
				every_ms: report.every_ms,
				run: |env, a, frame| {
					{ outer, value } = env
					(after, wrote) = (report.run)(outer, a, frame)
					(In.{ outer: after, value }, wrote)
				},
			})
		},
	}
}

## The content of an outbox's layer: what `body` shows, then the sender.
with_sender : Core.Sender(ctx, a), (Core.Outbox(In(ctx, Core.Posts(a)), a) -> Elem(In(ctx, Core.Posts(a)))), { depth : U64, id : U64 } -> Elem(In(ctx, Core.Posts(a)))
with_sender = |sender, body, { depth, id }| {
	box = outbox_of(state_handle(depth), id)
	Fragment([body(box), (sender.inside)(box)])
}

## Plan what the outbox holds, unless its site has already in this turn: a sender
## that starts afresh sends what was posted before it goes. The requests are held
## until the turn ends (`send_held`): the order of all posts is known there. A
## site also reads the turn while the calls around it hold it too, so taking a slot here
## would copy every request that waits. The root or the layer that holds the outbox
## empties it when the pass is over (`empty_sent`, `emptied_layer`).
send_posts : PostCfg(ctx, a, h), ctx, Waits(h), Tx -> (Tx, Waits(h))
send_posts = |cfg, env, owned, tx| {
	lists = (cfg.posts)(env).lists
	if lists.is_empty() or FxCore.is_sent(tx.fx.life.used.posts, cfg.id) {
		(tx, owned)
	} else {
		items = lists.joined()
		plan = cfg.plan
		progress_ms = progress_interval(cfg.react)
		first = tx.fx.life.inner
		var $reqs = List.with_capacity(items.len())
		var $counts = List.with_capacity(items.len())
		var $issued = List.with_capacity(items.len())
		var $at = 0
		while $at < items.len() {
			planned = plan(env, items.get($at) ?? crash "internal: Core.send_posts: post")
			var $nth = 0
			while $nth < planned.len() {
				{ request, held: a } = planned.get($nth) ?? crash "internal: Core.send_posts: request"
				if is_owned(request) {
					$issued = $issued.append(by_id({ id: first + $reqs.len(), keep: is_kept(request), a, at: $nth, step: 0 }))
				}
				$reqs = $reqs.append({ request, progress_ms })
				$nth = $nth + 1
			}
			$counts = $counts.append(planned.len())
			$at = $at + 1
		}
		reqs = $reqs
		counts = $counts
		(with_life(tx, |life| FxCore.hold(life, { outbox: cfg.id, path: cfg.path, reqs, counts, sent: True })), owned.add_all($issued))
	}
}

post_inst : PostCfg(ctx, a, h), Waits(h) -> Inst(ctx)
post_inst = |cfg0, owned0| {
	held = { cfg: cfg0, owned: owned0 }
	Inst(
		|env, msg, tx| {
			{ cfg, owned } = held
			match msg {
				Changed(pass) => {
					if !Sig.meets(pass, cfg.mask) {
						(post_inst(cfg, owned), Done, tx)
					} else {
						(t1, owned2) = send_posts(cfg, env, owned, count_evals(tx, 1))
						(post_inst(cfg, owned2), Done, t1)
					}
				}
				Fire(path, pos, _, payload) => match leaf_fx(path, pos, payload) {
					Ok({ id, input }) => match take_answered(owned, id, input) {
						Ok((entry, kept)) => {
							react = cfg.react
							site = cfg.path
							next = post_inst(cfg, kept)
							(env2, wrote) = run_reaction(react, env, entry.a, input, site)
							(next, Pending(env2, wrote), count_delivery(tx, input))
						}
						Err(_) => (post_inst(cfg, owned), Pending(env, Sig.none), fx_count(tx, Stale))
					}
					Err(_) => (post_inst(cfg, owned), Pending(env, Sig.none), tx)
				}
				Asks(hit) => {
					reads = Sig.intersects(hit, cfg.mask)
					asked = count_asked(tx, reads)
					acts = reads and !(cfg.posts)(env).lists.is_empty()
					(post_inst(cfg, owned), Done, if (acts) answers_due(asked) else asked)
				}
				Describe => (noop({}), Done, probe_note(probe_note(tx, AtSite({ kind: Effect, depth: 0, waiting: False, own: cfg.mask, cap: Sig.empty })), Owns(wait_ids(owned))))
				Dispose(_) => {
					# The post was made while the site was there, so it goes out, and
					# what becomes of the request is the rule for any disposed site.
					(t1, owned2) = send_posts(cfg, env, owned, tx)
					(orph, t2) = fx_dispose(t1, cfg.react, owned2, cfg.path)
					(noop({}), Orphaned(orph), t2)
				}
			}
		},
	)
}

## An `on_cleanup` site: it holds nothing while it is live, and on disposal
## issues its plan's commands with no owner, since none awaits a result.
cleanup_inst : Str, Signal(ctx, a), (a -> List(Command)) -> Inst(ctx)
cleanup_inst = |name, v, plan| Inst(
	|env, msg, tx| {
		match msg {
			Changed(_) => (cleanup_inst(name, v, plan), Done, tx)
			Fire(_, _, _, _) => (cleanup_inst(name, v, plan), Pending(env, Sig.none), tx)
			Asks(_) => (cleanup_inst(name, v, plan), Done, tx)
			Describe => (noop({}), Done, probe_note(tx, AtSite({ kind: Cleanup, depth: 0, waiting: False, own: eff_mask(v), cap: Sig.empty })))
			Dispose(_) => {
				commands = plan((v.read)(env))
				(t1, _) = issue(bump(count_evals(tx, 1), w_cleanups, 1), [], commands.map(|command| { request: command_request(command), held: {} }), no_waits())
				(noop({}), Orphaned([]), with_fx(t1, |fx| { ..fx, cleanups: count_name(fx.cleanups, name) }))
			}
		}
	},
)

## The request that issues a command. The match is total over [Command],
## so a command added there without an arm here does not compile.
command_request : Command -> Request
command_request = |command| match command {
	ServiceCommand(sent) => ServiceCommand(sent)
	ViewTransition(types) => ViewTransition(types)
	Focus(name) => Focus(name)
	Blur(name) => Blur(name)
	SelectText(name) => SelectText(name)
	ApplyValue(name) => ApplyValue(name)
	FocusInPlace(name) => FocusInPlace(name)
	ScrollIntoView(name, props) => ScrollIntoView(name, props)
	ScrollTo(name, props) => ScrollTo(name, props)
}

count_name : List((Str, U64)), Str -> List((Str, U64))
count_name = |runs, name| match runs.find_first_index(|(n, _)| n == name) {
	Ok(i) => {
		(_, k) = runs.get(i) ?? crash "internal: cleanup"
		runs.set(i, (name, k + 1)) ?? crash "internal: cleanup"
	}
	Err(_) => runs.append((name, 1))
}

effect_inst : EffectCfg(ctx, a, h), a, Waits(h) -> Inst(ctx)
	where [a.is_eq : a, a -> Bool]
effect_inst = |cfg0, last0, owned0| {
	held = { cfg: cfg0, last: last0, owned: owned0 }
	Inst(
		|env, msg, tx| {
			{ cfg, last, owned } = held
			match msg {
				Changed(pass) => {
					if !Sig.meets(pass, eff_mask(cfg.v)) {
						(effect_inst(cfg, last, owned), Done, tx)
					} else {
						a = (cfg.v.read)(env)
						t1 = count_evals(tx, 1)
						if a == last {
							(effect_inst(cfg, last, owned), Done, t1)
						} else {
							(cfg2, t2, owned2) = issue_effect(cfg, { tx: t1, planned: (cfg.step)(env, last, a, cfg.path), owned })
							(effect_inst(cfg2, a, owned2), Done, t2)
						}
					}
				}
				Fire(path, pos, _, payload) => {
					if pos < path.len() {
						(effect_inst(cfg, last, owned), Pending(env, Sig.none), tx)
					} else {
						match payload {
							Fx(res) => effect_deliver(cfg, last, owned, env, res, tx)
							_ => (effect_inst(cfg, last, owned), Pending(env, Sig.none), tx)
						}
					}
				}
				Asks(hit) => {
					reads = Sig.intersects(hit, eff_mask(cfg.v))
					asked = count_asked(tx, reads)
					acts = reads and (cfg.v.read)(env) != last
					(effect_inst(cfg, last, owned), Done, if (acts) answers_due(asked) else asked)
				}
				Describe => (noop({}), Done, probe_note(probe_note(tx, AtSite({ kind: Effect, depth: 0, waiting: False, own: eff_mask(cfg.v), cap: Sig.empty })), Owns(wait_ids(owned))))
				Dispose(_) => {
					(orph, t2) = effect_dispose(cfg, { tx, owned })
					(noop({}), Orphaned(orph), t2)
				}
			}
		},
	)
}

effect_deliver : EffectCfg(ctx, a, h), a, Waits(h), ctx, Arrived, Tx -> (Inst(ctx), Out(ctx), Tx)
	where [a.is_eq : a, a -> Bool]
effect_deliver = |cfg, last, owned, env, { id, input: res }, tx| {
	match take_answered(owned, id, res) {
		Ok((entry, kept)) => {
			accepted = accepts_result(cfg.only, entry)
			react = cfg.react
			path = cfg.path
			next = effect_inst(cfg, last, kept)
			(env2, wrote) = if (accepted) run_reaction(react, env, entry.a, res, path) else (env, Sig.none)
			(next, Pending(env2, wrote), count_delivery(tx, res))
		}
		Err(_) => (effect_inst(cfg, last, owned), Pending(env, Sig.none), fx_count(tx, Stale))
	}
}

# Supersession (design.md, "Supersession and asynchronous layers").
#
# A `watch_latest` or `resource` site owns only the requests of its current
# value, for one lifetime of the site. Before it issues for a new value it
# gives up everything it still owns: an awaited request still in flight, of
# any kind, is stopped (CANCEL id), leaves the in-flight table and counts
# `cancelled`, so its late result is stale like any other; a follow-up still
# queued for it (a `Self` or a refusal) is dropped and counts `stale`
# (`FxCore.give_up` decides which). Supersession never reaches past the
# site's own lifetime: disposal applies the per-kind rules instead, so a
# kept request of a disposed site is an orphan of the nearest surviving
# ancestor, and a site mounted again in its place is a new scope that
# neither owns nor gives it up, though its answer may arrive after the new
# site has issued for a newer value. The effect-channel target's nested
# model holds both rules (`supersededNeverRuns`, `latestOwnsOnlyCurrent`)
# against the owned ids the probe reads (`Owns`). The work is
# an expected O(1) lookup per owned id in the in-flight table, bounded by
# its caps, and in the follow-ups waiting
# (`FollowUps`) and those without a slot (`FxCore.Waits`), whose numbers
# follow the app's data instead.

## Give up every request a superseding site owns (it then owns none).
fx_supersede : Tx, Waits(a) -> Tx
fx_supersede = |tx, owned| {
	var $tx = tx
	for boxed in owned.values() {
		$tx = fx_give_up($tx, Box.unbox(boxed).id)
	}
	$tx
}

## A `watch_latest` site: an effect site that supersedes its requests whenever
## its watched value changes. Results and disposal are an effect site's.
latest_inst : EffectCfg(ctx, a, h), a, Waits(h) -> Inst(ctx)
	where [a.is_eq : a, a -> Bool]
latest_inst = |cfg0, last0, owned0| {
	held = { cfg: cfg0, last: last0, owned: owned0 }
	Inst(
		|env, msg, tx| {
			{ cfg, last, owned } = held
			match msg {
				Changed(pass) => {
					if !Sig.meets(pass, eff_mask(cfg.v)) {
						(latest_inst(cfg, last, owned), Done, tx)
					} else {
						a = (cfg.v.read)(env)
						t1 = count_evals(tx, 1)
						if a == last {
							(latest_inst(cfg, last, owned), Done, t1)
						} else {
							next_plan = check_site_plan((cfg.plan)(env, a), { site: Latest, path: cfg.path })
							(t2, owned2) = issue_progress(fx_supersede(t1, owned), cfg.path, next_plan, no_waits(), progress_interval(cfg.react))
							(latest_inst(cfg, a, owned2), Done, t2)
						}
					}
				}
				Fire(path, pos, _, payload) => {
					match leaf_fx(path, pos, payload) {
						Ok(res) => latest_deliver(cfg, last, owned, env, res, tx)
						Err(_) => (latest_inst(cfg, last, owned), Pending(env, Sig.none), tx)
					}
				}
				Asks(hit) => {
					reads = Sig.intersects(hit, eff_mask(cfg.v))
					asked = count_asked(tx, reads)
					acts = reads and (cfg.v.read)(env) != last
					(latest_inst(cfg, last, owned), Done, if (acts) answers_due(asked) else asked)
				}
				Describe => (noop({}), Done, probe_note(probe_note(tx, AtSite({ kind: Latest, depth: 0, waiting: False, own: eff_mask(cfg.v), cap: Sig.empty })), Owns(wait_ids(owned))))
				Dispose(_) => {
					(orph, t2) = fx_dispose(tx, cfg.react, owned, cfg.path)
					(noop({}), Orphaned(orph), t2)
				}
			}
		},
	)
}

latest_deliver : EffectCfg(ctx, a, h), a, Waits(h), ctx, Arrived, Tx -> (Inst(ctx), Out(ctx), Tx)
	where [a.is_eq : a, a -> Bool]
latest_deliver = |cfg, last, owned, env, { id, input: res }, tx| {
	match take_answered(owned, id, res) {
		Ok((entry, kept)) => {
			react = cfg.react
			next = latest_inst(cfg, last, kept)
			(env2, wrote) = run_reaction(react, env, entry.a, res, cfg.path)
			(next, Pending(env2, wrote), count_delivery(tx, res))
		}
		Err(_) => (latest_inst(cfg, last, owned), Pending(env, Sig.none), fx_count(tx, Stale))
	}
}

## What a `gather` site holds. The page sees it as a [Core.GatheredOf].
## TODO compiler: `all` is in a box, or a Boxy build copies `jobs` on each
## write, because the type of `all` is open here (design.md, compiler
## limitations).
Gathering(job, output, error) : { all : Box(Core.Remote(List(output), error)), jobs : List(job), working : U64 }

gathered_value : Gathering(job, output, error) -> Core.GatheredOf(job, output, error)
gathered_value = |{ all, jobs, working }| { all: Box.unbox(all), jobs, working }

## The layer before its first question.
ungathered : {} -> Gathering(job, output, error)
ungathered = |_| { all: Box.box({ request: Idle, answer: Unanswered }), jobs: [], working: 0 }

## The layer for a new question. It keeps the last whole answer until this one
## has its own, and an empty question has it at once.
gathering : Gathering(job, output, error), List(job), (job -> Core.JobState(output, error)) -> Written(Gathering(job, output, error))
	where [job.is_eq : job, job -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
gathering = |gathered, jobs, job_state| {
	before = Box.unbox(gathered.all)
	all = if (jobs.is_empty()) { request: Idle, answer: Answered([]) } else { ..before, request: Pending }
	working = jobs.count_if(|job| works(job_state(job)))
	changed = working != gathered.working or all != before or jobs != gathered.jobs
	{ layer: { all: Box.box(all), jobs, working }, changed }
}

works : Core.JobState(output, error) -> Bool
works = |state| match state {
	Working => True
	_ => False
}

gathered_job : Gathering(job, output, error), U64 -> job
gathered_job = |{ jobs, .. }, at| jobs.get(at) ?? crash "internal: a gathered answer for job ${at.to_str()} of ${jobs.len().to_str()}"

gathered_input : List(input), U64 -> input
gathered_input = |inputs, at| inputs.get(at) ?? crash "internal: a gathered answer for input ${at.to_str()} of ${inputs.len().to_str()}"

## Change job `at` from `was` to `job`, in place, and count whether it still
## works. The count follows `job_state` alone, whatever a platform's `is_eq`
## says of the two.
gathered_write : Gathering(job, output, error), U64, job, job, (job -> Core.JobState(output, error)) -> Written(Gathering(job, output, error))
	where [job.is_eq : job, job -> Bool]
gathered_write = |gathered, at, was, job, job_state| {
	{ all, jobs, working } = gathered
	same = job == was
	before = if (works(job_state(was))) working - 1 else working
	after = if (works(job_state(job))) before + 1 else before
	written = jobs.set(at, job) ?? crash "internal: a gathered answer for job ${at.to_str()}"
	{ layer: { all, jobs: written, working: after }, changed: !same or after != working }
}

## Settle job `at`. The answer after which none works settles the whole
## question, and no other looks at the jobs beside its own.
gathered_answer : Gathering(job, output, error), U64, job, job, (job -> Core.JobState(output, error)) -> Written(Gathering(job, output, error))
	where [job.is_eq : job, job -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
gathered_answer = |gathered, at, was, job, job_state| {
	{ layer, changed } = gathered_write(gathered, at, was, job, job_state)
	if layer.working > 0 {
		return { layer, changed }
	}
	{ all: before, jobs, working } = layer
	all = collected(jobs, job_state)
	{ layer: { all: Box.box(all), jobs, working }, changed: changed or all != Box.unbox(before) }
}

## Two states of a job that a platform calls equal, whether they work or not.
TestBlindJob := { done : Bool }.{
	is_eq : TestBlindJob, TestBlindJob -> Bool
	is_eq = |_, _| True
}

# A question ends also when the platform calls a job's last state equal to the
# one before it.
expect {
	job_state = |{ done }| if (done) Answered(7.U64) else Working
	works_on = TestBlindJob.{ done: False }
	asked : Gathering(TestBlindJob, U64, Str)
	asked = gathering(ungathered({}), [works_on], job_state).layer
	{ layer, changed } = gathered_answer(asked, 0, works_on, TestBlindJob.{ done: True }, job_state)
	changed and layer.working == 0 and Box.unbox(layer.all) == { request: Idle, answer: Answered([7]) }
}

## The answer of a question whose jobs have all settled: every output in input
## order, or the first failure in input order.
collected : List(job), (job -> Core.JobState(output, error)) -> Core.Remote(List(output), error)
collected = |jobs, job_state| {
	var $outputs = List.with_capacity(jobs.len())
	for job in jobs {
		match job_state(job) {
			Answered(output) => {
				$outputs = $outputs.append(output)
			}
			Failed(error) => {
				return { request: Idle, answer: Failed(error) }
			}
			Working => crash "internal: a gathered question ended while a job works"
		}
	}
	{ request: Idle, answer: Answered($outputs) }
}

## A `follow` layer settled by one result.
settled_remote : Try(output, error) -> Core.Remote(output, error)
settled_remote = |outcome| match outcome {
	Ok(output) => { request: Idle, answer: Answered(output) }
	Err(error) => { request: Idle, answer: Failed(error) }
}

## What an answer or a frame made of a resource's layer, and whether that
## differs from what the layer was. The site never compares two layers itself,
## because one may hold the answers of thousands of jobs.
Written(s) : { layer : s, changed : Bool }

compared : s, s -> Written(s)
	where [s.is_eq : s, s -> Bool]
compared = |was, layer| { layer, changed: layer != was }

## How a resource site folds non-final service frames, if it opted in.
ResourceUpdate(s, h) : [NoResourceUpdate, FoldUpdate({ every_ms : U32, fold : (s, h, U64, Services.Update -> Written(s)) })]

resource_update_ms : ResourceUpdate(s, h) -> U32
resource_update_ms = |update| match update {
	NoResourceUpdate => 0
	FoldUpdate({ every_ms, .. }) => every_ms
}

## Shared implementation for the resources and for `gather`. The site holds a
## layer `l`, and `value` is what the page sees of it.
resource_site : Core.Signal(ctx, a), { init : l, pending : (l, a -> Written(l)), plan : (a -> List(Core.Ask(output, error))), resolve : (l, a, U64, Try(output, error) -> Written(l)), update : ResourceUpdate(l, a), value : (l -> s) }, (Core.Signal(Core.In(ctx, s), s) -> Core.Elem(Core.In(ctx, s))) -> Core.Elem(ctx)
	where [a.is_eq : a, a -> Bool]
resource_site = |input, cfg, body| {
	plan = cfg.plan
	resolve = cfg.resolve
	planned = |value| hold_asks(value, plan(value))
	held_update = match cfg.update {
		NoResourceUpdate => NoResourceUpdate
		FoldUpdate({ every_ms, fold }) => FoldUpdate({ every_ms, fold: |value, held, at, frame| fold(value, held.value, at, frame) })
	}
	every_ms = resource_update_ms(held_update)
	Site(
		Mount(
			|env, args, tx| {
				depth = Sig.layer(args.depth)
				a = (input.read)(env)
				l = (cfg.pending)(cfg.init, a).layer
				(t1, owned) = issue_progress(count_evals(tx, 1), args.path, check_site_plan(planned(a), { site: Latest, path: args.path }), no_waits(), every_ms)
				elem = body({ mask: Sig.bit(depth), read: |e| e.value, sel: NoSel })
				(block, t2) = mount_block(In.{ outer: env, value: (cfg.value)(l) }, elem, depth, args.path, args.parent, args.before, { cap: args.cap, over: args.over, enclosing: args.enclosing }, t1)
				reads = Sig.mask_or(Sig.without(block.reads, Sig.own_bit(depth)), eff_mask(input))
				rc = {
					input,
					pending: cfg.pending,
					plan: planned,
					resolve: |value, held, at, raw_result| {
						answer = (held.read)(raw_result)
						holder = [answer]
						kept_until(holder, resolve(value, held.value, at, answer))
					},
					update: held_update,
					value: cfg.value,
					path: args.path,
					depth,
				}
				(resource_inst(rc, Box.box(a), Box.box(l), owned, block, Settled), reads, acts_on(t2, Sig.mask_or(args.over, eff_mask(input))))
			},
		),
		|d| {
			d1 = Sig.layer(d)
			Sig.mask_or(eff_mask(input), Sig.without(elem_reads(body({ mask: Sig.bit(d1), read: |e| e.value, sel: NoSel }), d1), Sig.own_bit(d1)))
		},
	)
}

## Fixed per `resource` site.
ResourceCfg(ctx, a, s, l, h) : {
	input : Signal(ctx, a),
	pending : (l, a -> Written(l)),
	plan : (a -> List(Planned(h))),
	resolve : (l, h, U64, Result -> Written(l)),
	update : ResourceUpdate(l, h),
	value : (l -> s),
	path : List(U32),
	depth : U64,
}

## A `resource` site: `last` is the input its requests were issued for, `l`
## the layer. `update` and `resolve` receive the layer as its only holder, so
## `gather` writes its list in place. An app's own `resolve` doesn't: `compared`
## keeps the layer that it was given to compare it with the new one, so a write
## of a list in it is a copy.
## TODO compiler: a Boxy build copies a list of the layer on each write
## unless both are in boxes, because their types are open here (design.md,
## compiler limitations).
resource_inst : ResourceCfg(ctx, a, s, l, h), Box(a), Box(l), Waits(h), Block(In(ctx, s)), [Settled, Waiting] -> Inst(ctx)
	where [a.is_eq : a, a -> Bool]
resource_inst = |rc0, last0, l0, owned0, block0, waits0| {
	held = { rc: rc0, last: last0, l: l0, owned: owned0, block: block0, waits: waits0 }
	Inst(
		|env, msg, tx| {
			{ rc, last, l, owned, block, waits } = held
			inner = |layer| In.{ outer: env, value: (rc.value)(Box.unbox(layer)) }
			match msg {
				Changed(incoming) => {
					# An answer of this turn changed the layer: it joins the pass
					# at its own site, as a written state does.
					pass = if (is_waiting(waits)) Sig.joined(incoming, Sig.bit(rc.depth)) else incoming
					if !Sig.meets(pass, eff_mask(rc.input)) {
						if is_waiting(waits) or Sig.enters(pass, block.reads) {
							(b2, t2) = refresh(block, inner(l), pass, tx)
							(resource_inst(rc, last, l, owned, b2, Settled), Done, t2)
						} else {
							(resource_inst(rc, last, l, owned, block, Settled), Done, tx)
						}
					} else {
						a = (rc.input.read)(env)
						t1 = count_evals(tx, 1)
						if a == Box.unbox(last) {
							(b2, t2) = refresh(block, inner(l), pass, t1)
							(resource_inst(rc, last, l, owned, b2, Settled), Done, t2)
						} else {
							# Supersede, start the layer for the new input and issue,
							# all before the block below reads the layer.
							{ layer, changed } = (rc.pending)(Box.unbox(l), a)
							l2 = Box.box(layer)
							next_plan = check_site_plan((rc.plan)(a), { site: Latest, path: rc.path })
							(t2, owned2) = issue_progress(fx_supersede(t1, owned), rc.path, next_plan, no_waits(), resource_update_ms(rc.update))
							seen = if (changed) Sig.joined(pass, Sig.bit(rc.depth)) else pass
							(b3, t3) = refresh(block, inner(l2), seen, t2)
							(resource_inst(rc, Box.box(a), l2, owned2, b3, Settled), Done, t3)
						}
					}
				}
				Fire(path, pos, h, payload) => {
					if is_waiting(waits) and !fires(payload) {
						# The pass before this walk did not reach the layer.
						(b2, t2) = refresh(block, inner(l), Turn(Sig.bit(rc.depth)), probe_note(bump(tx, w_dirty_roots, 1), Walked(rc.depth)))
						return call(resource_inst(rc, last, l, owned, b2, Settled), env, Fire(path, pos, h, payload), t2)
					}
					match leaf_fx(path, pos, payload) {
						Ok(fx_input) => resource_deliver(rc, last, l, owned, block, waits, env, fx_input, tx)
						Err(_) => {
							match fire_target(block, path, pos) {
								Leaf => {
									(b2, out, t2) = fire_leaf(block, inner(l), h, payload, path, tx)
									resource_settle(rc, last, l, owned, b2, waits, out, t2)
								}
								Kid => {
									(b2, out, t2) = fire_kid(block, inner(l), path, pos, h, payload, tx)
									resource_settle(rc, last, l, owned, b2, waits, out, t2)
								}
								Miss => (resource_inst(rc, last, l, owned, block, waits), Pending(env, Sig.none), tx)
							}
						}
					}
				}
				Asks(hit) => {
					reads = Sig.intersects(hit, eff_mask(rc.input))
					asked = count_asked(tx, reads)
					if reads and (rc.input.read)(env) != Box.unbox(last) {
						(resource_inst(rc, last, l, owned, block, waits), Done, answers_due(asked))
					} else {
						(b2, t2) = ask_kids(block, inner(l), hit, asked)
						(resource_inst(rc, last, l, owned, b2, waits), Done, t2)
					}
				}
				Describe => (noop({}), Done, describe_block(block, inner(l), probe_note(probe_note(probe_note(tx, AtSite({ kind: Resource, depth: rc.depth, waiting: is_waiting(waits), own: eff_mask(rc.input), cap: Sig.empty })), ValueHeld(Str.inspect((rc.value)(Box.unbox(l))))), Owns(wait_ids(owned)))))
				Dispose(remove) => {
					# The site's own requests follow the per-kind rules; an admitted
					# one becomes an orphan. What it would write is the retired
					# layer, so it only says so, and `lower_in` skips and counts it.
					depth = rc.depth
					retired = |e| (e, Sig.one_layer(depth))
					progress = match rc.update {
						NoResourceUpdate => NoUpdates
						FoldUpdate({ every_ms, .. }) => Reporting({ every_ms, run: |e, _, _| retired(e) })
					}
					react = { run: |e, _, _| retired(e), progress }
					path = rc.path
					(mine, t1) = fx_dispose_by(
						tx,
						{
							owned,
							orphan: |entry| {
								asked = (entry.a, entry.at)
								{
									id: entry.id,
									run: plain_answer(|current, input| run_reaction(react, current, asked, input, path)),
								}
							},
						},
					)
					(orph, t2) = dispose_block(block, inner(l), remove, t1)
					(noop({}), Orphaned(lower_in(mine.concat(orph), (rc.value)(Box.unbox(l)), depth)), t2)
				}
			}
		},
	)
}

## A result or non-final update for a request the site owns updates the layer.
## An equal value changes nothing. Otherwise the site refreshes its own subtree
## now: the answer writes nothing else, so nothing above has a pass to
## run first.
resource_deliver : ResourceCfg(ctx, a, s, l, h), Box(a), Box(l), Waits(h), Block(In(ctx, s)), [Settled, Waiting], ctx, Arrived, Tx -> (Inst(ctx), Out(ctx), Tx)
	where [a.is_eq : a, a -> Bool]
resource_deliver = |rc, last, l, owned, block, waits, env, { id, input: fx_input }, tx| {
	match take_answered(owned, id, fx_input) {
		Ok((entry, kept)) => {
			{ layer, changed } = match fx_input {
				Final(res, _) => (rc.resolve)(Box.unbox(l), entry.a, entry.at, res)
				ServiceUpdate(frame) => match rc.update {
					FoldUpdate({ fold, .. }) => fold(Box.unbox(l), entry.a, entry.at, frame)
					NoResourceUpdate => crash "contract: service update delivered to a resource without an update handler at site ${show_path(rc.path)}"
				}
			}
			l2 = Box.box(layer)
			t1 = count_delivery(tx, fx_input)
			if !changed {
				(resource_inst(rc, last, l2, kept, block, waits), Pending(env, Sig.none), t1)
			} else if answers_of(t1).open {
				# The answers of this turn refresh what they changed together.
				(resource_inst(rc, last, l2, kept, block, Waiting), Pending(env, Sig.one_layer(rc.depth)), t1)
			} else {
				(b2, t2) = refresh(block, In.{ outer: env, value: (rc.value)(Box.unbox(l2)) }, Turn(Sig.bit(rc.depth)), probe_note(bump(t1, w_dirty_roots, 1), PassFrom(rc.depth)))
				(resource_inst(rc, last, l2, kept, b2, Settled), Pending(env, Sig.none), t2)
			}
		}
		Err(_) => (resource_inst(rc, last, l, owned, block, waits), Pending(env, Sig.none), fx_count(tx, Stale))
	}
}

## An asynchronous layer has no write handle, so an event below it can only
## have changed an outer layer (which will refresh this site) or nothing.
resource_settle : ResourceCfg(ctx, a, s, l, h), Box(a), Box(l), Waits(h), Block(In(ctx, s)), [Settled, Waiting], Out(In(ctx, s)), Tx -> (Inst(ctx), Out(ctx), Tx)
	where [a.is_eq : a, a -> Bool]
resource_settle = |rc, last, l, owned, block, waits, out, tx| {
	match out {
		Done => crash "internal: fire must hand the environment back"
		Orphaned(_) => crash "internal: fire must hand the environment back"
		Pending(next_inner, mask) => {
			{ outer, value: _ } = next_inner
			(resource_inst(rc, last, l, owned, block, waits), Pending(outer, mask), tx)
		}
	}
}

get_u32 : List(U8), U64, Str -> U32
get_u32 = |b, at, what| {
	b0 = (b.get(at) ?? crash "contract: truncated ${what}").to_u32()
	b1 = (b.get(at + 1) ?? crash "contract: truncated ${what}").to_u32()
	b2 = (b.get(at + 2) ?? crash "contract: truncated ${what}").to_u32()
	b3 = (b.get(at + 3) ?? crash "contract: truncated ${what}").to_u32()
	b0 + b1.shl_wrap(8) + b2.shl_wrap(16) + b3.shl_wrap(24)
}

get_u64 : List(U8), U64, Str -> U64
get_u64 = |b, at, what| get_u32(b, at, what).to_u64() + get_u32(b, at + 4, what).to_u64().shl_wrap(32)

get_str : List(U8), U64, Str -> (Str, U64)
get_str = |b, at, what| {
	n = get_u32(b, at, what).to_u64()
	bytes = b.sublist({ start: at + 4, len: n })
	if bytes.len() != n {
		crash "contract: truncated ${what}"
	}
	(Str.from_utf8(bytes) ?? crash "contract: ${what} text is not UTF-8", at + 4 + n)
}

boot_u64 : List(U8), U64 -> Try(U64, Str)
boot_u64 = |bytes, at| {
	low = boot_u32(bytes, at)?.to_u64()
	high = boot_u32(bytes, at + 4)?.to_u64()
	Ok(low + high.shl_wrap(32))
}

## Seeds cross as exactly sixteen little-endian bytes rather than a number
## converted through JavaScript's narrower integer representation.
put_u128 : List(U8), U128 -> List(U8)
put_u128 = |bytes, seed| {
	var $bytes = bytes
	var $seed = seed
	var $index = 0.U64
	while $index < 16 {
		$bytes = $bytes.append($seed.to_u8_wrap())
		$seed = $seed.shr_zf_wrap(8)
		$index = $index + 1
	}
	$bytes
}

## Read a little-endian length without trapping, including at an empty tail.
boot_u32 : List(U8), U64 -> Try(U32, Str)
boot_u32 = |bytes, at| match bytes.sublist({ start: at, len: 4 }) {
	[a, b, c, d] => Ok(a.to_u32() + b.to_u32().shl_wrap(8) + c.to_u32().shl_wrap(16) + d.to_u32().shl_wrap(24))
	_ => Err("truncated length")
}

## Text is validated within the section that owns it, never lossily repaired.
boot_str : List(U8), U64 -> Try((Str, U64), Str)
boot_str = |bytes, at| {
	count = boot_u32(bytes, at)?.to_u64()
	start = at + 4
	if count > bytes.len() - start {
		return Err("truncated text")
	}
	text = Str.from_utf8(bytes.sublist({ start, len: count })) ? |_| "text is not UTF-8"
	Ok((text, start + count))
}

## Browser flags have exactly two encodings.
boot_flag : List(U8), U64 -> Try(Bool, Str)
boot_flag = |bytes, at| match bytes.get(at) {
	Ok(0) => Ok(False)
	Ok(1) => Ok(True)
	_ => Err("expected a flag (0 or 1)")
}

## Each section consumes its body exactly, including its final field.
boot_end : List(U8), U64 -> Try({}, Str)
boot_end = |bytes, at| if (at == bytes.len()) Ok({}) else Err("unexpected trailing bytes in body")

## Length-prefix a section shared by boot and declaration encoders.
put_section : List(U8), U8, List(U8) -> List(U8)
put_section = |bytes, tag, body| put_u32(bytes.append(tag), body.len().to_u32_wrap()).concat(body)

## A routed call reserves its header before running any turn. A stale call
## leaves its recycled buffer empty and allocates no header. Scratch buffers stay empty.
start_batch : Tx -> Tx
start_batch = |{ cmds, next, free, routes, work, paths, site_free, observations, fx, probe }| {
	{ cmds: if (cmds.is_empty()) cmds.append(0) else cmds, next, free, routes, work, paths, site_free, observations, fx, probe }
}

new_tx : List(U8) -> Tx
new_tx = |cmds| { cmds: cmds.append(0), next: 1, free: [], routes: [], work: work_zero, paths: [[]], site_free: [], observations: { echo: NoEcho, shown: [], shown_nodes: Dict.empty() }, fx: fx_empty, probe: Quiet }

## One turn: fire down `path`; then the root's Changed pass for the cells
## the event wrote, which the layers it wrote with them join where the
## pass reaches their sites (`Sig.at_state`); then a `Settle` walk down
## the same path for those the pass did not reach; then the turn's focus
## commands (resolved now, so a reference mounted later in the same turn
## is found; a missing one is counted stale).
turn : App(st), List(U32), U32, Payload -> App(st)
turn = |Core.App.(AppBody.({ store, root, tx, programs })), path, h, payload| match call(root, store, Fire(path, 0, h, payload), probe_note(bump(tx, w_turns, 1), TurnBegan)) {
	(root2, out, tx2) => fired_turn(root2, out, tx2, path, h, programs)
}

## The rest of a turn, once the event has fired. The root instance comes
## in through a `match` on the answer of its call, not a destructuring
## statement: a statement left each part of the answer shared until the
## end of the function, so the root's pass read its block shared and every
## site below it copied its storage (a table view's columns, the size of
## its table) on every turn. Compiler behaviour; see design.md's compiler
## limitations.
fired_turn : Inst(Root(st)), Out(Root(st)), Tx, List(U32), U32, Catalogue -> App(st)
fired_turn = |root2, out, tx2, path, h, programs| {
	(env2, writes) = root_env_answer(out)
	force = tx2.observations.echo != NoEcho
	{ pass, walk } = Sig.at_root(writes)
	tx3 = order_posts(tx2, writes)
	match pass {
		# The root's pass is for cells (design.md, "One turn"). A turn that
		# wrote local state alone, or nothing, has nothing for it to carry:
		# it would test every hole and child of the root block against an
		# empty mask, and no table was written to rearm. Its layers settled
		# at their own sites, and the walk reaches any left waiting. Each
		# branch returns the instance itself, so the store never meets a
		# rebuilt one in a value (roc-lang/roc#12846).
		NoPass => end_written_turn(root2, env2, tx3, { path, h, waiting: walk, force }, programs)
		Cells(mask) => {
			(root3, answer3, tx4) = call(root2, env2, Changed(Turn(mask)), probe_note(bump(tx3, w_dirty_roots, Sig.count(Sig.cells_of(writes))), RootPass(mask)))
			(env3, _) = root_env_answer(answer3)
			end_written_turn(root3, env3, tx4, { path, h, waiting: walk, force }, programs)
		}
	}
}

## The rest of a turn: the walk down the event's path for the layers the
## pass did not reach and for a browser echo, then the end of the turn.
end_written_turn : Inst(Root(st)), Root(st), Tx, { path : List(U32), h : U32, waiting : Sig.Wrote, force : Bool }, Catalogue -> App(st)
end_written_turn = |root, env, tx, { path, h, waiting, force }, programs| {
	if Sig.is_empty(waiting) and !force {
		Core.App.(AppBody.{ store: env, root, tx: flush_turn(tx, programs), programs })
	} else {
		(root2, answer, tx2) = call(root, env, Fire(path, 0, h, Settle(waiting, force)), tx)
		Core.App.(AppBody.{ store: root_env_answer(answer).0, root: root2, tx: flush_turn(tx2, programs), programs })
	}
}

## The end of a turn (see [TurnEnd]): command 18 REF for each focus or
## scroll request and checks against the instance's declarations, in issue order.
##
## The posts that were held are sent first, because each may ask for such a command.
## The requests that wait are served last, once for the turn, when every
## request that it gave up has left its slot.
flush_turn : Tx, Catalogue -> Tx
flush_turn = |incoming, programs| serve_waiting(flush_checks(send_held(incoming), programs))

flush_checks : Tx, Catalogue -> Tx
flush_checks = |incoming, programs| {
	guard = incoming.fx.guard
	on = guard.live > 0
	tx = if (on == guard.emitted) incoming else emit_op(with_fx(incoming, |fx| { ..fx, guard: { live: guard.live, emitted: on } }), 25, |bytes| bytes.append(if (on) 1 else 0))
	if tx.fx.focus.is_empty() {
		{ ..tx, observations: { echo: NoEcho, shown: if (tx.observations.shown.is_empty()) tx.observations.shown else [], shown_nodes: tx.observations.shown_nodes } }
	} else {
		reqs = tx.fx.focus
		for check in reqs {
			match check {
				CheckRef(name) => match tx.fx.refs.get(name) ?? [] {
					[first, second, ..] => crash "contract: duplicate reference \"${name}\" at sites ${show_path(first.path)} and ${show_path(second.path)}"
					_ => {}
				}
				_ => {}
			}
		}
		var $tx = with_fx(tx, |fx| { ..fx, focus: [] })
		for entry in reqs {
			match entry {
				Focus(op, name) =>
					match ($tx.fx.refs.get(name) ?? []).first() {
						Ok({ node, path, value_control }) => {
							if op == 4 and !value_control {
								crash "contract: ApplyValue reference \"${name}\" is not a value control at site ${show_path(path)}"
							}
							$tx = emit_op($tx, 18, |c| put_u32(c.append(op), node))
						}
						Err(_) => {
							$tx = fx_count($tx, Stale)
						}
					}
				ScrollIntoView(name, props) => match ($tx.fx.refs.get(name) ?? []).first() {
					Ok({ node, .. }) => {
						$tx = emit_op($tx, 18, |commands| put_u32(commands.append(6), node).append(align_byte(props.block)).append(align_byte(props.inline)).append(behavior_byte(props.behavior)))
					}
					Err(_) => {
						$tx = fx_count($tx, Stale)
					}
				}
				ScrollTo(name, props) => match ($tx.fx.refs.get(name) ?? []).first() {
					Ok({ node, .. }) => {
						$tx = emit_op($tx, 18, |commands| put_edge(put_edge(put_u32(commands.append(7), node), props.top), props.left).append(behavior_byte(props.behavior)))
					}
					Err(_) => {
						$tx = fx_count($tx, Stale)
					}
				}
				CheckService(kind, payload, path) => match (programs.check_service)(kind, payload) {
					Ok(_) => {}
					Err(reason) => crash "contract: ${reason} (site ${show_path(path)})"
				}
				Drift(_) | CheckRef(_) => {}
			}
		}
		{ ..$tx, observations: { echo: NoEcho, shown: if ($tx.observations.shown.is_empty()) $tx.observations.shown else [], shown_nodes: $tx.observations.shown_nodes } }
	}
}

## Run queued follow-up turns in order, after the external turn that
## queued the first of them.
##
## What is bounded is a chain: a follow-up whose turn queues another, and
## so on. A follow-up queued by the external turn has depth 1, one queued
## by a turn of depth d has depth d + 1. Running one deeper than
## `FxCore.max_turns` is a contract error, because only a feedback loop (a
## reaction that issues again what is answered again, a refusal retried
## while the table is still full) keeps a chain going; a fan-out of
## independent follow-ups from one turn is any number of depth-one turns.
##
## Total work is bounded too. The turns of depth 1 are bounded by the
## external turn: it queued one follow-up for each request it issued past
## the in-flight bound and one for each `Self` it asked for, and nothing
## adds to them once it has returned, since whatever a follow-up's turn
## queues is deeper. Their number follows what the turn drew (a refusal for
## each of thousands of rows that fetch at mount), so they are not counted:
## a count that follows an app's data is not a loop. The turns of depth 2
## or more are counted, at most `FxCore.max_breadth(max_inflight)` per host
## call: a loop in which each follow-up queues two or more reaches that
## long before it reaches the depth bound.
##
## Which entry runs next, at what depth, and whether a bound is passed are
## `FxCore.next`'s decisions (where the depth is inferred from the ids,
## O(1) per turn); this loop runs the turn and raises the bound's error.
## It carries the store, the site tree and the turn in three variables and
## rebuilds the instance once, after it.
drain : App(st) -> App(st)
drain = |Core.App.(AppBody.({ store: store0, root: root0, tx: tx0, programs }))| {
	var $store = store0
	var $root = root0
	var $tx = tx0
	var $drain = FxCore.drain_start(tx0.fx.life)
	var $running = True
	# An empty queue is the common case, and asks the lifecycle nothing.
	while $running and !$tx.fx.life.queue.entries.is_empty() {
		at = $drain
		(step, tx1) = life_step(
			$tx,
			|life| match FxCore.next(life, at) {
				Idle(l) => (Idle, l)
				Skipped(l, d) => (Skipped(d), l)
				Run({ entry, depth: _ }, l, d) => (Run(entry, d), l)
				TooDeep(path) => crash "contract: an effect follow-up chain reached depth 65 at site ${show_path(path)}: each follow-up's turn queued another, more than 64 deep in one call (feedback loop)"
				TooBroad(path) => crash "resource_limit: the follow-up turns that follow-ups queued in one call exceeded 64 per in-flight slot (at least 4096) at site ${show_path(path)}: follow-ups are multiplying (feedback loop), or a follow-up's own turn issued far more requests than the in-flight bound admits (raise max_inflight)"
			},
		)
		$tx = tx1
		match step {
			Idle => {
				$running = False
			}
			# Dropped by supersession or disposal (and counted stale then):
			# it was never to run, so it takes no turn and no depth.
			Skipped(d) => {
				$drain = d
			}
			Run(q, d) => {
				$drain = d
				Core.App.(AppBody.({ store, root, tx: tx2, programs: _ })) = turn(Core.App.(AppBody.{ store: $store, root: $root, tx: $tx, programs }), q.path, 0, Fx({ id: q.id, input: Final(q.res, False) }))
				$store = store
				$root = root
				$tx = tx2
			}
		}
	}
	Core.App.(AppBody.{ store: $store, root: $root, tx: ready_arm($tx), programs })
}

## The turn state of an instance, for this module's tests.
tx_of : Core.App(st) -> Tx
tx_of = |Core.App.(AppBody.({ tx, .. }))| tx

## Every non-disposal root call returns the uniquely owned root environment with its writes.
root_env_answer : Out(Root(st)) -> (Root(st), Sig.Wrote)
root_env_answer = |out| match out {
	Pending(env, writes) => (env, writes)
	_ => crash "internal: root call must hand the store back"
}

unbox_root : Root(st) -> st
unbox_root = |env| match env {
	Root.({ store }) => Box.unbox(store)
}

## The last call's command buffer, cleared for the next batch. The mount's is
## let go, whatever its size, and every later one is kept (engine/design.md,
## "Platform boundary").
emptied : LentBuffer, List(U8) -> List(U8)
emptied = |lent, buf| if (lent == Mounted) [] else buf.clear()

## Hand over the command batch and write the work record into `wbuf`. `buf`
## takes the batch's place. It is empty, and an entry that wrote its batch into the
## host's buffer gives the page's own: answers collected before the next settle
## have no other to write to.
finish : App(st), List(U8), List(U8) -> (App(st), List(U8), List(U8))
finish = |inst, buf, wbuf| {
	(a2, cmds) = Core.take_cmds(inst, buf)
	w = work_bytes(a2, wbuf)
	(a2, cmds, w)
}

## The work record (design.md, Appendix B): `count:u32 (counter:u64)*`
## in `w_` index order followed by the effect counters (`fx_counters`),
## then `n:u32 (name:str runs:u64)*` for the cleanups that have run.
## Written into `buf`, which is cleared first.
work_bytes : App(st), List(U8) -> List(U8)
work_bytes = |Core.App.(AppBody.({ tx, .. })), buf| {
	counters = tx.work
	var $b = put_u32(buf.clear(), w_record_count.to_u32_wrap())
	var $i = 0.U64
	while $i < w_count {
		$b = put_u64($b, work_get(counters, $i))
		$i = $i + 1
	}
	fx = tx.fx
	{ counts, live, waits, .. } = fx.life
	$b = put_u64(put_u64(put_u64(put_u64($b, counts.issued), counts.delivered), counts.stale), counts.refused)
	$b = put_u64(put_u64(put_u64(put_u64($b, counts.cancelled), counts.reparented), counts.skipped), live.len())
	$b = put_u64(put_u64(put_u64($b, work_get(counters, w_service_commands)), work_get(counters, 41)), work_get(counters, 42))
	$b = put_u64(put_u64(put_u64($b, work_get(counters, 43)), fx.registered.live), work_get(counters, 45))
	$b = put_u64($b, work_get(counters, 46))
	$b = put_u64($b, work_get(counters, 47))
	$b = put_u64($b, work_get(counters, 48))
	var $startup_counter = 49.U64
	while $startup_counter <= w_branches_filled {
		$b = put_u64($b, work_get(counters, $startup_counter))
		$startup_counter = $startup_counter + 1
	}
	$b = put_u64(put_u64(put_u64($b, counts.waited), counts.dropped), waits.entries.len())
	runs = tx.fx.cleanups
	$b = put_u32($b, runs.len().to_u32_wrap())
	for (name, k) in runs {
		$b = put_u64(put_str($b, name), k)
	}
	$b
}

# ------------------------------------------------------------------
# The settle check (`Core.settled`).

## What a settle pass changed in the effect channel besides commands, or ""
## when it changed nothing: a request refused at the bound or a follow-up
## queued emits no command, so the check compares the counters too.
settle_note : Fx, Fx -> Str
settle_note = |a, b| {
	drifts = b.focus.keep_oks(
		|entry| match entry {
			Drift(what) => Ok(what)
			_ => Err(NotDrift)
		},
	)
	pairs = [
		("live leave guards", a.guard.live, b.guard.live),
		("issued", a.life.counts.issued, b.life.counts.issued),
		("refused", a.life.counts.refused, b.life.counts.refused),
		("stale", a.life.counts.stale, b.life.counts.stale),
		("cancelled", a.life.counts.cancelled, b.life.counts.cancelled),
		("in flight", FxCore.live_count(a.life), FxCore.live_count(b.life)),
		("waiting", a.life.waits.entries.len(), b.life.waits.entries.len()),
		("queued follow-ups", a.life.queue.waiting.len(), b.life.queue.waiting.len()),
		("end-of-turn focus requests and platform checks", a.focus.len(), b.focus.len() - drifts.len()),
	]
	changed = pairs.keep_if(|(_, x, y)| x != y).map(|(name, x, y)| "${name} ${x.to_str()} -> ${y.to_str()}")
	invalid = if (!a.startup.ready.is_valid() or !b.startup.ready.is_valid()) ["invalid placeholder ready index"] else []
	Str.join_with(drifts.concat(changed).concat(invalid).concat(if (a.startup.ready != b.startup.ready) ["placeholder ready owners changed"] else []).concat(if (b.batch.asked) ["view transition requested by settle check"] else []), ", ")
}

## The breadth bound does not count the follow-ups an external turn queued
## itself. A mount that asks for 4200 timers with 4 slots is refused 4196
## times, more follow-up turns than the bound of 4096, and every refusal
## reaches its reaction; a follow-up each of the first 100 reactions asks for
## is depth 2, and those are well within the bound.
expect {
	elem = Core.state(
		0.U64,
		|seen| Core.element(
			"div",
			[],
			[
				Core.watch(Core.const({}), |_| List.repeat(test_ask(OneShot), 4200), seen.on_result(|n, _, _| n + 1)),
				Core.watch(seen.signal(), |n| if (n >= 1 and n <= 100) [Core.again({})] else [], Core.ignore({})),
			],
		),
	)
	stats = Core.fx_stats(Core.mount_with(4, elem))
	[stats.issued, stats.refused, stats.delivered, stats.live] == [4, 4196, 4296, 4]
}

## A cleanup's commands issue the requests of the same tags, carrying the
## same values, in the plan's order.
expect {
	commands : List(Core.Command)
	commands = [Focus("f"), Blur("g"), SelectText("h"), ApplyValue("v"), FocusInPlace("f"), Core.scroll_into_view("s", {}), ScrollTo("s", { top: End, left: Px(7), behavior: Instant })]
	requests : List(Core.Request)
	requests = [Focus("f"), Blur("g"), SelectText("h"), ApplyValue("v"), FocusInPlace("f"), Core.scroll_into_view("s", {}), ScrollTo("s", { top: End, left: Px(7), behavior: Instant })]
	commands.map(command_request) == requests
}

## A disposed scope's cleanup issues its commands in the disposing turn, in
## the plan's order and before the branch that replaces its scope is built,
## and counts one run under its name.
expect {
	elem = Core.state(
		Bool.True,
		|st|
			Core.element(
				"div",
				[],
				[
					Core.when(st.signal(), || Core.on_cleanup("closing", Core.const("a"), |name| [ServiceCommand(Services.command({ kind: 100, handles: [], payload: name.to_utf8() })), ServiceCommand(Services.command({ kind: 101, handles: [], payload: [1, 2] }))]), || Core.text("")),
					Core.watch(Core.const({}), |_| [Core.again({})], st.on_result(|_, _, _| Bool.False)),
				],
			),
	)
	(taken, cmds) = Core.take_cmds(mount_in(32, { check_service: |_, _| Ok({}) }, {}, elem), [])
	mounted = put_str(put_str(put_u32(put_u32(put_u32([8], 1), 0), 0).append(0), ""), "div").append(0).concat(put_str(put_u32(put_u32(put_u32([10], 2), 1), 0), ""))
	cleaned = put_service_body(put_u16([33], 100), { handles: [], payload: [97] }).concat(put_service_body(put_u16([33], 101), { handles: [], payload: [1, 2] }))
	replaced = put_str(put_u32(put_u32(put_u32([10], 3), 0), 2), "")
	cmds == [0].concat(mounted).concat(cleaned).concat(replaced) and tx_of(taken).fx.cleanups == [("closing", 1)]
}

## Closing a writing turn retains its changes and rearms exactly its table
## cells, leaving a table that only shares a signature bit (256 apart) or sits
## in another cell word (64 apart) untouched.
expect {
	changed = |table| match table.changes() {
		Keyed(record) => record.len()
		Rewritten => 0
	}
	edited = TableCore.begin_changes(Table.from_list([{ key: 1.U64, row: "a" }])?).update(1, |row| "${row}!")
	tables = {
		cells: Dict.empty()
			.insert(6, { cell: 6, clear: |(a, b)| (TableCore.clear_changes(a), b), stamp: |st| st, live: |st| st, finish: |(a, b)| (TableCore.finish_changes(a), b), ready: |_| True, follow: Alone })
			.insert(262, { cell: 262, clear: |(a, b)| (a, TableCore.clear_changes(b)), stamp: |st| st, live: |st| st, finish: |(a, b)| (a, TableCore.finish_changes(b)), ready: |_| True, follow: Alone }),
		written: Sig.cell_bit(6),
		following: Sig.empty,
		followers: [],
		outboxes: [],
	}
	(first, second) = end_tables((edited, edited), tables, Sig.one_cell(262))
	(untouched, _) = end_tables((edited, edited), tables, Sig.one_layer(6))
	actual = { changes: (changed(first), changed(second), changed(untouched)), ready: (TableCore.is_ready(first), TableCore.is_ready(second), TableCore.is_ready(untouched)) }
	actual == { changes: (1, 1, 1), ready: (False, True, False) }
}

## Exact write-set iteration invokes each selected callback once, including
## cells 64 and 256 apart, and never invokes an unwritten or merely aliased cell.
expect {
	index = Dict.empty()
		.insert(6.U64, { cell: 6, clear: |st| st, stamp: |st| st, live: |st| st, finish: |(a, b)| (a + 1, b), ready: |_| True, follow: Alone })
		.insert(70, { cell: 70, clear: |st| st, stamp: |st| st, live: |st| st, finish: |(a, b)| (a, b + 1), ready: |_| True, follow: Alone })
		.insert(262, { cell: 262, clear: |st| st, stamp: |st| st, live: |st| st, finish: |_| crash "internal: Core.expect: an unwritten table finalizer was invoked", ready: |_| True, follow: Alone })
	tables = { cells: index, written: Sig.mask_or(Sig.cell_bit(6), Sig.cell_bit(70)), following: Sig.empty, followers: [], outboxes: [] }
	wrote = Sig.union(Sig.one_cell(6), Sig.one_cell(70))
	{
		selected: end_tables((0.U64, 0.U64), tables, Sig.union(wrote, wrote)),
		ordinary: end_tables((0.U64, 0.U64), tables, Sig.one_cell(518)),
		empty: end_tables((0.U64, 0.U64), tables, Sig.none),
	} == { selected: (1, 1), ordinary: (0, 0), empty: (0, 0) }
}

## Each pure after is one turn: the decision can read the preceding inverse,
## but its first modifier sees an empty new record. Two updates keep the first
## earlier row, unrelated writes retain it, and the next writing turn replaces it.
expect {
	store = Core.store_of({}, { items: Core.table(Table.from_list([{ key: 1.U64, row: 10.U64 }, { key: 2, row: 20 }])?), note: Core.cell(0.U64) }.Core.Cells)
	cells = store.cells()
	first = store.after([cells.items.update(|table| table.put(1, 11))])
	preceding = first.read(cells.items).inverse()?
	second = first.after([
		cells.items.update(
			|table| {
				seen = match table.inverse() {
					Ok(undo) => undo.len()
					Err(Rewritten) => 999
				}
				table.put(1, seen)
			},
		),
		cells.items.update(|table| table.update(1, |row| row + 1).update(2, |row| row + 1)),
	])
	unrelated = second.after([cells.note.set(7)]).after([])
	third = unrelated.after([cells.items.update(|table| table.update(2, |row| row + 1))])
	{
		preceding,
		inside_first: second.read(cells.items).get(1)?,
		second: second.read(cells.items).changes(),
		unrelated: unrelated.read(cells.items).changes(),
		third: third.read(cells.items).changes(),
		ready: TableCore.is_ready(third.read(cells.items)),
	} == {
		preceding: [Put(1, 10)],
		inside_first: 1,
		second: Keyed(Dict.empty().insert(1, Was(11)).insert(2, Was(20))),
		unrelated: Keyed(Dict.empty().insert(1, Was(11)).insert(2, Was(20))),
		third: Keyed(Dict.empty().insert(2, Was(21))),
		ready: True,
	}
}

## An ordered table cell is a table cell: a pure turn records its rows and
## its order, the next turn can undo both from the inverse it reads, the
## root's rearming leaves it ready, and a `set` of another ordered table is
## a whole rewrite.
expect {
	start = OrderedTable.from_list([{ key: 1.U64, row: "a" }, { key: 2, row: "b" }, { key: 3, row: "c" }])?
	store = Core.store_of({}, { steps: Core.ordered_table_of(start, |t| t, |t| t), note: Core.cell(0.U64) }.Core.Cells)
	cells = store.cells()
	moved = store.after([cells.steps.update(|table| table.move(3, First).insert_at(4, "d", After(1)).update(2, |row| "${row}!"))])
	undo = moved.read(cells.steps).inverse()?
	undone = moved.after([cells.steps.update(|table| table.apply(undo))])
	replaced = undone.after([cells.steps.set(start)])
	keys = |table| table.to_list().map(|e| e.key)
	actual = {
		moved: keys(moved.read(cells.steps)),
		row: moved.read(cells.steps).get(2)?,
		changed: match moved.read(cells.steps).changes() {
			Keyed(record) => record.len()
			Rewritten => 999
		},
		undone: undone.read(cells.steps).to_list(),
		ready: OrderedTableCore.is_ready(undone.read(cells.steps)),
		replaced: replaced.read(cells.steps).changes() == Rewritten,
	}
	actual == { moved: [3, 1, 4, 2], row: "b!", changed: 2, undone: start.to_list(), ready: True, replaced: True }
}

## A reset and its refinements are one pure turn. The rewrite remains whole
## through the refinements; a later keyed writing turn starts its own record.
expect {
	description = { items: Core.table(Table.from_list([{ key: 1.U64, row: 10.U64 }])?), count: Core.cell(0.U64) }.Core.Cells.with_reset(|cells, reset| { cells, reset })
	store = Core.store_of({}, description)
	group = store.cells()
	cells = group.cells
	changed = store.after([cells.items.update(|table| table.put(1, 11)), cells.count.set(5)])
	refined = changed.after([group.reset, cells.items.update(|table| table.update(1, |row| row + 2)), cells.items.update(|table| table.insert(2, 20)), cells.count.set(7)])
	later = refined.after([cells.items.update(|table| table.put(1, 13))])
	{
		rows: refined.read(cells.items).to_list().sort_with(|a, b| if (a.key < b.key) Before else if (a.key > b.key) After else Same),
		count: refined.read(cells.count),
		refined: refined.read(cells.items).changes(),
		later: later.read(cells.items).changes(),
		ready: TableCore.is_ready(refined.read(cells.items)),
	} == {
		rows: [{ key: 1, row: 12 }, { key: 2, row: 20 }],
		count: 7,
		refined: Rewritten,
		later: Keyed(Dict.empty().insert(1, Was(12))),
		ready: True,
	}
}

## Each write of a list starts from what the ones before it left, whether they
## set the cell, change it or start its group again. A table that was replaced
## on the way is a whole rewrite, whose next writing turn has its own record.
expect {
	rows = |numbers| Table.from_list(numbers.map(|n| { key: n, row: n * 10 })) ?? Table.empty({})
	placed = |numbers| OrderedTable.from_list(numbers.map(|n| { key: n, row: n * 10 })) ?? OrderedTable.empty({})
	description = { items: Core.table(rows([1.U64, 2])), steps: Core.ordered_table_of(placed([1.U64, 2]), |table| table, |table| table), count: Core.cell(1.U64) }.Core.Cells.with_reset(|cells, reset| { cells, reset })
	store = Core.store_of({}, description)
	{ cells, reset } = store.cells()
	set = |numbers, n| [cells.items.set(rows(numbers)), cells.steps.set(placed(numbers)), cells.count.set(n)]
	add = |key| [cells.items.update(|table| table.put(key, 0)), cells.steps.update(|table| table.insert_at(key, 0, First)), cells.count.update(|n| n * 10 + key)]
	sorted = |table| table.to_list().sort_with(|a, b| if (a.key < b.key) Before else if (a.key > b.key) After else Same).map(|{ key, .. }| key)
	left = |writes| {
		after = store.after(writes.join())
		next = after.after([cells.items.update(|table| table.remove(1)), cells.steps.update(|table| table.remove(1))])
		{
			items: sorted(after.read(cells.items)),
			steps: after.read(cells.steps).to_list().map(|{ key, .. }| key),
			count: after.read(cells.count),
			whole: after.read(cells.items).changes() == Rewritten and after.read(cells.steps).changes() == Rewritten,
			next: next.read(cells.items).changes() == Keyed(Dict.empty().insert(1, Was(10))),
		}
	}
	actual = [
		[set([1, 5], 5), set([1, 6], 6)],
		[add(3), set([1, 7], 7)],
		[add(3), set([1, 7], 7), add(8)],
		[add(3), [reset]],
		[set([1, 5], 5), [reset], add(4)],
		[[reset], set([1, 9], 9), [reset]],
	].map(left)
	actual == [
		{ items: [1, 6], steps: [1, 6], count: 6, whole: True, next: True },
		{ items: [1, 7], steps: [1, 7], count: 7, whole: True, next: True },
		{ items: [1, 7, 8], steps: [8, 1, 7], count: 78, whole: True, next: True },
		{ items: [1, 2], steps: [1, 2], count: 1, whole: True, next: True },
		{ items: [1, 2, 4], steps: [4, 1, 2], count: 14, whole: True, next: True },
		{ items: [1, 2], steps: [1, 2], count: 1, whole: True, next: True },
	]
}

## A pure turn writing one table leaves another table's last writing record
## intact. Boot initialization still clears both records without a write.
expect {
	store = Core.store_of({}, { left: Core.table(Table.from_list([{ key: 1.U64, row: 10.U64 }])?), right: Core.table(Table.from_list([{ key: 1.U64, row: 20.U64 }])?), note: Core.cell(0.U64) }.Core.Cells)
	cells = store.cells()
	both = store.after([cells.left.update(|table| table.put(1, 11)), cells.right.update(|table| table.put(1, 21))])
	left = both.after([cells.left.update(|table| table.put(1, 12))])
	initialized = left.with_initial(cells.note, 7)
	{
		left: left.read(cells.left).changes(),
		right: left.read(cells.right).changes(),
		left_ready: TableCore.is_ready(left.read(cells.left)),
		right_ready: TableCore.is_ready(left.read(cells.right)),
		initialized: (initialized.read(cells.left).changes(), initialized.read(cells.right).changes()),
	} == {
		left: Keyed(Dict.empty().insert(1, Was(11))),
		right: Keyed(Dict.empty().insert(1, Was(20))),
		left_ready: True,
		right_ready: True,
		initialized: (Keyed(Dict.empty()), Keyed(Dict.empty())),
	}
}

## A chained pure snapshot cannot impersonate a mounted table whose next
## record starts at the same count. Loading it remains a whole rewrite.
expect {
	store = Core.store_of({}, Core.table(Table.from_list([{ key: 1.U64, row: 10.U64 }, { key: 2, row: 20 }])?))
	cell = store.cells()
	snapshot = store.after([cell.update(|table| table.put(1, 11))]).after([cell.update(|table| table.put(2, 21))]).read(cell)
	live = (cell.modify)(store.initial().st, |table| table.put(1, 111))
	ended = store.tables.cells.fold(live, |st, _, descriptor| (descriptor.finish)(st))
	before = TableCore.mark((cell.get)(ended))
	loaded = (cell.get)((cell.modify)(ended, |_| snapshot))
	{
		matching_start: TableCore.mark(snapshot).start == before.version,
		disjoint: TableCore.mark(snapshot).id != before.id,
		loaded: loaded.changes(),
		row: loaded.get(1)?,
		identity: TableCore.mark(loaded).id,
	} == { matching_start: True, disjoint: True, loaded: Rewritten, row: 11, identity: before.id }
}

## Two histories of one pure store can reach one write count with different
## rows. A table read from one, under the cell's identity and at the count the
## other's turn starts from, is still not the table the other's modifier
## received: the cell stores it as a whole rewrite, so its changes never
## describe a turn that began with other rows.
expect {
	store = Core.store_of({}, Core.table(Table.empty({})))
	cell = store.cells()
	kept = store.after([cell.update(|table| table.insert(0.U64, "a"))]).after([cell.update(|table| table)]).read(cell)
	other = store.after([cell.update(|table| table.insert(0, "b"))])
	held = other.after([cell.update(|_| kept.put(0, "a"))]).read(cell)
	{
		same_count: (TableCore.mark(kept).id, TableCore.mark(kept).start) == (TableCore.mark(other.read(cell)).id, TableCore.version(other.read(cell))),
		began: other.read(cell).get(0)?,
		now: held.get(0)?,
		changes: held.changes(),
	} == { same_count: True, began: "b", now: "a", changes: Rewritten }
}

## A row's `item` reads the whole item and listens to the row's layer, as a
## `field` of it does.
expect {
	row : RowRef({}, { name : Str, count : U64 })
	row = RowRef.{ depth: 3 }
	whole = row.item()
	part = row.field(|it| it.count)
	env = Row.{ outer: {}, key: "k", item: { name: "a", count: 7 } }
	((whole.read)(env), (part.read)(env), whole.mask == part.mask, whole.mask == Sig.bit(3)) == ({ name: "a", count: 7 }, 7, Bool.True, Bool.True)
}

## An element may handle many events, but each one once: the second handler
## for an event is what mounting refuses, whatever lies between them.
expect {
	h : Handler({})
	h = { run: |e, _| (e, Sig.none) }
	distinct : List(Attr({}))
	distinct = [Core.on("click", h), Core.attr("class", "x"), Core.on("input", h), Ref(Box.box(Core.const("r")))]
	twice : List(Attr({}))
	twice = [Core.on("click", h), Core.on("input", h), Core.attr_presence("title", Core.const(Present("t"))), Core.on("click", h)]
	(twice_handled(distinct), twice_handled(twice)) == (Err(Distinct), Ok("click"))
}

## A name is a map address, while disposal removes only that node's claim.
## Replacing a row in one turn may temporarily hold two claims; the check
## after reconciliation sees just the surviving element. Empty names hold none.
expect {
	first = add_ref(fx_empty, { name: "field", node: 1, path: [0], value_control: False })
	two = add_ref(first, { name: "field", node: 2, path: [1], value_control: False })
	kept = drop_ref(two, 1)
	empty = add_ref(kept, { name: "", node: 3, path: [2], value_control: False })
	actual = {
		claims: (two.refs.get("field") ?? []).len(),
		kept: kept.refs.get("field"),
		empty: empty.refs.len(),
		retired: kept.ref_pos.get(1),
	}
	actual == {
		claims: 2,
		kept: Ok([{ node: 2, path: [1], value_control: False }]),
		empty: 1,
		retired: Ok([]),
	}
}

## A reference template hole has no extra bytes and carries its own node id
## at INST, while a handler on that element still belongs to its row root.
expect {
	row : Elem(Row(Root({}), Str))
	row = Core.element("button", [Core.ref_s(Core.const("cell"))], [])
	plan = compile(row, 1, [0], "an each", root_enclosing)
	actual = { bytes: template_bytes(plan), kind: plan.holes.first().map_ok(|hole| hole.kind), columns: plan.ncols }
	actual == {
		bytes: put_str(put_str([1, 0], ""), "button").concat([0, 0, 0, 1, 0, 5, 0]),
		kind: Ok(5),
		columns: 0,
	}
}

## Renaming and reordering row references preserves their nodes. A name may
## transfer between rows during the pass, and disposing a row frees its
## reference id for the row that replaces it; no retired name stays reachable.
expect {
	view = Core.state(
		[{ key: "a", name: "first" }, { key: "b", name: "second" }],
		|state| Core.element(
			"div",
			[Core.on("click", state.update(|_| [{ key: "b", name: "first" }, { key: "c", name: "third" }]))],
			[
				Core.each(state.signal().map(|items| Core.Rows.distinct(items, |item| item.key)), |row| Core.element("button", [Core.ref_s(row.field(|item| item.name))], [])),
			],
		),
	)
	before = Core.mount(view)
	old = (tx_of(before).fx.refs.get("second") ?? []).first()?.node
	old_next = tx_of(before).next
	updated = Core.event(before, 1, 0, "")
	actual = {
		first: (tx_of(updated).fx.refs.get("first") ?? []).first()?.node,
		recycled: tx_of(updated).next == old_next,
		retired: tx_of(updated).fx.refs.contains("second"),
		count: tx_of(updated).fx.refs.len(),
		settled: Core.settled(updated).is_ok(),
	}
	actual == { first: old, recycled: Bool.True, retired: Bool.False, count: 2, settled: Bool.True }
}

## Two names on one element may swap in one turn. Each reference owns its
## own claim, so renaming the second does not remove the first's new name.
expect {
	one = add_ref(fx_empty, { node: 1, name: "a", path: [0], value_control: False })
	two = add_ref(one, { node: 1, name: "b", path: [1], value_control: False })
	first = add_ref(drop_name(two, { node: 1, name: "a", path: [0] }), { node: 1, name: "b", path: [0], value_control: False })
	second = add_ref(drop_name(first, { node: 1, name: "b", path: [1] }), { node: 1, name: "a", path: [1], value_control: False })
	actual = { a: second.refs.get("a"), b: second.refs.get("b"), after_disposal: drop_ref(second, 1).refs.len() }
	actual == { a: Ok([{ node: 1, path: [1], value_control: False }]), b: Ok([{ node: 1, path: [0], value_control: False }]), after_disposal: 0 }
}

## Typed declarations encode the bare event, payload kind and policy bits.
## Property commands use their own opcodes and count by property index,
## leaving the existing evaluation counters untouched.
expect {
	handler : Handler(Root({}))
	handler = { run: |env, _payload| (env, Sig.none) }
	mounted = Core.mount(
		Core.element(
			"input",
			[
				Core.prop(Core.Prop.value, "draft"),
				Core.prop(Core.Prop.checked, Bool.True),
				Core.on_with("change", { prevent: Bool.True, stop: Bool.True }, handler),
			],
			[],
		),
	)
	(_, commands) = Core.take_cmds(mounted, [])
	element = put_str(put_str(put_u32(put_u32(put_u32([8], 1), 0), 0).append(0), ""), "input").append(0)
	value = put_str(put_u32([21], 1).append(1), "draft")
	checked = put_str(put_u32([21], 1).append(2), "true")
	listen = put_u32(put_str(put_u32(put_u32([11], 1), 0), "change").append(1), 3)
	actual = { bytes: commands, value: work_get(tx_of(mounted).work, 19), checked: work_get(tx_of(mounted).work, 20), properties: work_get(tx_of(mounted).work, 41), evaluations: work_get(tx_of(mounted).work, 21) }
	actual == { bytes: [0].concat(element).concat(value).concat(checked).concat(listen), value: 1, checked: 1, properties: 2, evaluations: 0 }
}

## A row property hole declares its property index once in the template.
## Its INST value is encoded separately, so later HPROP commands need only
## the row and the hole's position.
expect {
	row : Elem(Row(Root({}), Str))
	row = Core.element("input", [Core.attr("type", "checkbox"), Core.prop_s(Core.Prop.checked, Core.const(Bool.True))], [])
	plan = compile(row, 1, [0], "an each", root_enclosing)
	element = put_str(put_str([1, 0], ""), "input").concat([0, 1])
	attribute = put_str(put_str(element.append(3), ""), "type")
	expected = put_str(attribute, "checkbox").concat([0, 1, 0, 6, 0, 2])
	template_bytes(plan) == expected
}

## A keyed table read as a selection by a table view's rows wakes only the
## drawn rows of the keys a turn wrote: one row for a key in the window, no
## row for a key outside it, and every drawn row (pruned at their holes)
## for a rewrite of the selection table. A key written in the table and
## the window moved in one event changes the rows drawn once: the rows that
## enter are evaluated once, at creation (with the window's one reading),
## and the selected key that was not drawn marks nothing.
expect {
	start = Table.from_list([0.U64, 1, 2, 3, 4, 5, 6, 7, 8, 9].map(|key| { key, row: "row ${key.to_str()}" }))?
	store = Core.store_of({}, { items: Core.table(start), picked: Core.table(Table.empty({})), window: Core.cell({ start: 0, count: 4 }) }.Cells)
	cells = store.cells()
	replaced = Table.from_list([{ key: 0.U64, row: {} }])?
	picked = Core.keyed_table(cells.picked, |held| if (held.is_ok()) "on" else "off")
	decide = |payload| match payload {
		"in" => [cells.picked.update(|table| table.insert(2, {}))]
		"out" => [cells.picked.update(|table| table.insert(8, {}))]
		"two" => [cells.picked.update(|table| table.insert(1, {}).insert(3, {}))]
		"whole" => [cells.picked.set(replaced)]
		"scroll" => [cells.picked.update(|table| table.remove(3).insert(4, {})), cells.window.set({ start: 2, count: 4 })]
		_ => []
	}
	view = Core.element(
		"div",
		[Core.on("input", Core.store_handler(|payload| decide(payload)))],
		[
			Core.table_view(
				cells.items,
				{
					query: Core.const({}),
					plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key },
					window: cells.window.signal(),
				},
				|_key, _row| Core.element("p", [Core.class_s(picked.select())], []),
			),
		],
	)
	mounted = Core.mount_store(32, store.initial(), view)
	counts = |instance| { evals: Core.evals(instance), attrs: Core.work_counters(instance).get(3) ?? 0, inst: Core.work_counters(instance).get(1) ?? 0, removed: Core.work_counters(instance).get(5) ?? 0 }
	report = |before, after| {
		(was, now) = (counts(before), counts(after))
		{ evals: now.evals - was.evals, attrs: now.attrs - was.attrs, inst: now.inst - was.inst, removed: now.removed - was.removed, settled: Core.settled(after).is_ok() }
	}
	one = Core.event(mounted, 1, 0, "in")
	out = Core.event(one, 1, 0, "out")
	two = Core.event(out, 1, 0, "two")
	whole = Core.event(two, 1, 0, "whole")
	scrolled = Core.event(whole, 1, 0, "scroll")
	actual =
		\\one: ${Str.inspect(report(mounted, one))}
		\\out: ${Str.inspect(report(one, out))}
		\\two: ${Str.inspect(report(out, two))}
		\\whole: ${Str.inspect(report(two, whole))}
		\\scrolled: ${Str.inspect(report(whole, scrolled))}
	expected =
		\\one: { attrs: 1, evals: 1, inst: 0, removed: 0, settled: True }
		\\out: { attrs: 0, evals: 0, inst: 0, removed: 0, settled: True }
		\\two: { attrs: 2, evals: 2, inst: 0, removed: 0, settled: True }
		\\whole: { attrs: 4, evals: 4, inst: 0, removed: 0, settled: True }
		\\scrolled: { attrs: 0, evals: 3, inst: 2, removed: 2, settled: True }
	actual == expected
}

## An ordered view changes its rows by the turn's writes alone: a move in
## the window is one MOVE, a write of a drawn row one evaluation and one
## TEXT, a move outside the window nothing, an insert in the window one INST
## (and the row it pushes out one REMOVE), and the inverse of that turn the
## reverse. A filtered view of the same cell (even keys, two drawn) asks
## `keep` once of each key a turn wrote or placed, the one evaluation each
## turn counts beside the rows' holes, and moves its own row once.
expect {
	start = OrderedTable.from_list([0.U64, 1, 2, 3, 4, 5, 6, 7].map(|key| { key, row: "row ${key.to_str()}" }))?
	store = Core.store_of({}, { items: Core.ordered_table_of(start, |t| t, |t| t), query: Core.cell(0.U64) }.Cells)
	cells = store.cells()
	decide = |table, payload| match payload {
		"move" => [cells.items.update(|held| held.move(2, First))]
		"value" => [cells.items.update(|held| held.update(1, |row| "${row}!"))]
		"outside" => [cells.items.update(|held| held.move(7, Before(5)))]
		"insert" => [cells.items.update(|held| held.insert_at(10, "row 10", After(0)))]
		"undo" =>
			match table.inverse() {
				Ok(writes) => [cells.items.update(|held| held.apply(writes))]
				Err(Rewritten) => []
			}
		"odd" => [cells.query.set(1)]
		_ => []
	}
	row = |_key, held| Core.element("p", [], [Core.text_s(held.signal())])
	view = Core.element(
		"div",
		[Core.on("input", Core.store_handler_by(cells.items.signal(), |table, payload| decide(table, payload)))],
		[
			Core.element("section", [], [Core.ordered_view(cells.items, { window: Core.const({ start: 0, count: 4 }) }, row)]),
			Core.element("aside", [], [Core.ordered_view_where(cells.items, { query: cells.query.signal(), keep: |q| |key, _| key % 2 == q, window: Core.const({ start: 0, count: 2 }) }, row)]),
		],
	)
	mounted = Core.mount_store(32, store.initial(), view)
	counts = |instance| {
		work = Core.work_counters(instance)
		{ evals: Core.evals(instance), inst: work.get(1) ?? 0, text: work.get(2) ?? 0, moves: work.get(4) ?? 0, removed: work.get(5) ?? 0 }
	}
	report = |before, after| {
		(was, now) = (counts(before), counts(after))
		{ evals: now.evals - was.evals, inst: now.inst - was.inst, text: now.text - was.text, moves: now.moves - was.moves, removed: now.removed - was.removed, settled: Core.settled(after).is_ok() }
	}
	moved = Core.event(mounted, 1, 0, "move")
	valued = Core.event(moved, 1, 0, "value")
	outside = Core.event(valued, 1, 0, "outside")
	inserted = Core.event(outside, 1, 0, "insert")
	undone = Core.event(inserted, 1, 0, "undo")
	odd = Core.event(undone, 1, 0, "odd")
	actual =
		\\moved: ${Str.inspect(report(mounted, moved))}
		\\valued: ${Str.inspect(report(moved, valued))}
		\\outside: ${Str.inspect(report(valued, outside))}
		\\inserted: ${Str.inspect(report(outside, inserted))}
		\\undone: ${Str.inspect(report(inserted, undone))}
		\\odd: ${Str.inspect(Core.settled(odd).is_ok())}
	expected =
		\\moved: { evals: 1, inst: 0, moves: 2, removed: 0, settled: True, text: 0 }
		\\valued: { evals: 2, inst: 0, moves: 0, removed: 0, settled: True, text: 1 }
		\\outside: { evals: 1, inst: 0, moves: 0, removed: 0, settled: True, text: 0 }
		\\inserted: { evals: 2, inst: 1, moves: 0, removed: 1, settled: True, text: 0 }
		\\undone: { evals: 1, inst: 1, moves: 0, removed: 1, settled: True, text: 0 }
		\\odd: True
	actual == expected
}

## One selected key over an `each` and a table view: a change marks the
## row it leaves and the row it selects, in either site, and a selection of
## no key marks only the row it leaves.
expect {
	start = Table.from_list([1.U64, 2, 3].map(|key| { key, row: {} }))?
	store = Core.store_of({}, { items: Core.table(start), focus: Core.cell(Unselected) }.Cells)
	cells = store.cells()
	focused = Core.keyed_maybe(cells.focus.signal(), "focus", "")
	named = Core.keyed(
		cells.focus.signal().map(
			|held| match held {
				Selected(key) => key.to_str()
				Unselected => ""
			},
		),
		"focus",
		"",
	)
	decide = |payload| match payload {
		"two" => [cells.focus.set(Selected(2))]
		"three" => [cells.focus.set(Selected(3))]
		_ => [cells.focus.set(Unselected)]
	}
	view = Core.element(
		"div",
		[Core.on("input", Core.store_handler(|payload| decide(payload)))],
		[
			Core.table_view(
				cells.items,
				{ query: Core.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key }, window: Core.const({ start: 0, count: 10 }) },
				|_key, _row| Core.element("p", [Core.class_s(focused.select())], []),
			),
			Core.element("ul", [], [Core.each(Core.const(Core.Rows.distinct(["1", "2", "3"], |key| key)), |row| Core.element("li", [Core.class_s(row.select(named))], []))]),
		],
	)
	mounted = Core.mount_store(32, store.initial(), view)
	counts = |instance| { evals: Core.evals(instance), attrs: Core.work_counters(instance).get(3) ?? 0 }
	report = |before, after| {
		(was, now) = (counts(before), counts(after))
		{ evals: now.evals - was.evals, attrs: now.attrs - was.attrs, settled: Core.settled(after).is_ok() }
	}
	two = Core.event(mounted, 1, 0, "two")
	three = Core.event(two, 1, 0, "three")
	none = Core.event(three, 1, 0, "none")
	actual =
		\\two: ${Str.inspect(report(mounted, two))}
		\\three: ${Str.inspect(report(two, three))}
		\\none: ${Str.inspect(report(three, none))}
	expected =
		\\two: { attrs: 2, evals: 2, settled: True }
		\\three: { attrs: 4, evals: 4, settled: True }
		\\none: { attrs: 2, evals: 2, settled: True }
	actual == expected
}

## A table view names references from its typed key signal. A keyed removal
## retires just that drawn row's name and preserves the other row's address.
expect {
	store = Core.store_of({}, Core.table(Table.from_list([{ key: 1.U64, row: "a" }, { key: 2, row: "b" }])?))
	cell = store.cells()
	view = Core.element(
		"div",
		[Core.on("click", Core.store_handler(|_| [cell.update(|table| table.remove(1))]))],
		[
			Core.table_view(
				cell,
				{
					query: Core.const({}),
					plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key },
					window: Core.const({ start: 0, count: 18446744073709551615 }),
				},
				|key, _row| Core.element("button", [Core.ref_s(key.map(|value| "key-${value.to_str()}"))], []),
			),
		],
	)
	before = Core.mount_store(32, store.initial(), view)
	kept = (tx_of(before).fx.refs.get("key-2") ?? []).first()?.node
	after = Core.event(before, 1, 0, "")
	actual = { removed: tx_of(after).fx.refs.contains("key-1"), kept: (tx_of(after).fx.refs.get("key-2") ?? []).first()?.node, settled: Core.settled(after).is_ok() }
	actual == { removed: Bool.False, kept, settled: Bool.True }
}

## A turn whose mask has every bit set is a turn, not the settle check: the
## view site it reaches follows the table the turn wrote and draws one row
## fewer, the root rearms the table, and the instance is settled
## afterwards. No typed app reaches this mask (one event
## would have to write 64 cells and 64 layers whose indices differ modulo
## 64), so the turn's root pass is sent with it directly.
expect {
	store = Core.store_of({}, Core.table(Table.from_list([{ key: 1.U64, row: "a" }, { key: 2, row: "b" }])?))
	cell = store.cells()
	view = Core.element(
		"div",
		[Core.on("click", Core.store_handler(|_| [cell.update(|table| table.remove(1))]))],
		[
			Core.table_view(
				cell,
				{
					query: Core.const({}),
					plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key },
					window: Core.const({ start: 0, count: 18446744073709551615 }),
				},
				|key, _row| Core.element("button", [Core.ref_s(key.map(|value| "key-${value.to_str()}"))], []),
			),
		],
	)
	(before, _) = Core.take_cmds(Core.mount_store(32, store.initial(), view), [])
	path = match tx_of(before).routes.get(1) ?? NoRoute {
		Route(route, _) => route
		_ => crash "internal: Core.expect: the clicked element has a route"
	}
	every_turn = |Core.App.(AppBody.({ store: start, root, tx, programs }))| {
		(root2, out, tx2) = call(root, start, Fire(path, 0, 0, Ev([])), bump(start_batch(tx), w_turns, 1))
		(env2, _) = root_env_answer(out)
		(root3, answer3, tx3) = call(root2, env2, Changed(Turn(Sig.every)), tx2)
		Core.App.(AppBody.{ store: root_env_answer(answer3).0, root: root3, tx: flush_turn(tx3, programs), programs })
	}
	after = every_turn(before)
	(_, commands) = Core.take_cmds(after, [])
	actual = { removed: tx_of(after).fx.refs.contains("key-1"), kept: tx_of(after).fx.refs.contains("key-2"), emitted: !commands.is_empty(), settled: Core.settled(after).is_ok() }
	actual == { removed: Bool.False, kept: Bool.True, emitted: Bool.True, settled: Bool.True }
}

## Empty text and absence have distinct attribute command operands. A
## repeated observation prunes the write, while each transition evaluates
## the signal once and leaves the engine settled.
expect {
	view = Core.state(
		Absent,
		|state| Core.element(
			"div",
			[
				Core.on("click", state.set_value(|_, payload| if (payload == "remove") Absent else Present(payload))),
				Core.attr_presence("title", state.signal()),
			],
			[],
		),
	)
	(mounted, _) = Core.take_cmds(Core.mount(view), [])
	(empty, empty_commands) = Core.take_cmds(Core.event(mounted, 1, 0, ""), [])
	(same, same_commands) = Core.take_cmds(Core.event(empty, 1, 0, ""), [])
	(named, named_commands) = Core.take_cmds(Core.event(same, 1, 0, "name"), [])
	(absent, absent_commands) = Core.take_cmds(Core.event(named, 1, 0, "remove"), [])
	prefix = put_str(put_str(put_u32([0, 9], 1).append(3), ""), "title")
	actual = {
		empty: empty_commands,
		same: same_commands,
		named: named_commands,
		absent: absent_commands,
		evaluations: work_get(tx_of(absent).work, 21) - work_get(tx_of(mounted).work, 21),
		settled: Core.settled(absent).is_ok(),
	}
	actual == { empty: put_str(prefix.append(1), ""), same: [], named: put_str(prefix.append(1), "name"), absent: prefix.append(0), evaluations: 4, settled: Bool.True }
}

## Pointer bytes retain the browser's button, modifier and zone facts without
## sharing a codec with the runtime or the independent DOM oracle.
expect {
	pointer_bytes = [120, 86, 52, 18, 1, 3, 3, 0, 15, 1, 1, 196, 9, 16, 39].concat(put_str([], "lane:a"))
	pointer = read_pointer(pointer_bytes)?
	pointer == {
		id: 0x12345678,
		kind: Pen,
		button: Secondary,
		buttons: 3,
		modifiers: { shift: Bool.True, ctrl: Bool.True, alt: Bool.True, meta: Bool.True },
		primary: Bool.True,
		at: In({ zone: "lane:a", x: 2500, y: 10000 }),
	}
}

## A pointer's no-button and outside cases have one exact encoding. Invalid
## flags, unknown kinds, bad locations, fractions and UTF-8 are rejected.
expect {
	outside = [1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0]
	point = [1, 0, 0, 0, 0, 1, 1, 0, 0, 1, 1]
	invalid = [
		[],
		outside.drop_last(1),
		outside.append(0),
		outside.set(4, 4)?,
		outside.set(8, 16)?,
		outside.set(9, 2)?,
		outside.set(10, 2)?,
		point.concat([17, 39, 0, 0]).concat(put_str([], "z")),
		point.concat([0, 0, 0, 0]).concat(put_str([], "")),
		point.concat([0, 0, 0, 0, 1, 0, 0, 0, 255]),
	]
	decoded = read_pointer(outside)?
	{ at: decoded.at, button: decoded.button, rejected: invalid.map(|bytes| read_pointer(bytes).is_err()) } == {
		at: Outside,
		button: None,
		rejected: List.repeat(Bool.True, invalid.len()),
	}
}

## Keymaps encode ordered explicit chords before a single merged every entry.
expect {
	ctrl_k = Core.Chord.plain("k").with_ctrl()
	map = Core.Keymap.prevent([ctrl_k]).outside_text().concat(Core.Keymap.keep([ctrl_k])).concat(Core.Keymap.every.outside_text()).concat(Core.Keymap.every)
	encode_keymap(map) == "poC----1:kkaC----1:ka*"
}

## A primary chord keeps its own wire flag, after the four explicit
## modifiers, for the runtime to resolve against the instance's system.
expect encode_keymap(Core.Keymap.keep([Core.Chord.plain("b").primary(), Core.Chord.plain("b").with_shift().primary()])) == "ka----P1:bka--S-P1:b"

## Key decoding preserves browser facts and the declared chord independently.
expect {
	payload = put_str(put_str(put_str([49], "л"), "KeyK").append(1), "k")
	key = read_key(payload)?
	(key.key, key.code, key.ctrl, key.repeat, key.composing, key.heard == Core.Chord.plain("k").with_ctrl()) == ("л", "KeyK", True, True, True, True)
}

## A key heard through a primary chord decodes as that declared chord, not
## as the Control or Meta chord the system resolved it to.
expect {
	payload = put_str(put_str(put_str([8], "b"), "KeyB").append(16), "b")
	key = read_key(payload)?
	(key.meta, key.heard == Core.Chord.plain("b").primary(), key.heard == Core.Chord.plain("b").with_meta()) == (True, True, False)
}

## Unknown flags, empty browser keys, truncation and trailing bytes are refused.
expect {
	valid = put_str(put_str(put_str([0], "Escape"), "Escape").append(0), "Escape")
	bad_flags = valid.set(0, 64)?
	bad_heard = put_str(put_str(put_str([0], "Escape"), "Escape").append(32), "Escape")
	empty = put_str(put_str(put_str([0], ""), "Escape").append(0), "Escape")
	[read_key(bad_flags).is_err(), read_key(bad_heard).is_err(), read_key(empty).is_err(), read_key(valid.drop_last(1)).is_err(), read_key(valid.append(0)).is_err()] == [True, True, True, True, True]
}

## An empty declared chord is valid data that no browser key can produce.
expect encode_keymap(Core.Keymap.prevent([Core.Chord.plain("")]).concat(Core.Keymap.every)) == "pa-----0:a*"

## A heard chord cannot be empty: neither a declared empty entry nor every
## can have matched it to a valid browser key.
expect read_key(put_str(put_str(put_str([0], "Escape"), "").append(0), "")).is_err()

## A program has no limit on document key handlers. Each node that has some is
## released once with all of them, also one that hears both a key's press and
## its release and is observed as well, and the others stay as they are.
expect {
	keys = Core.const(Core.Keymap.keep([Core.Chord.plain("a")]))
	mounted = Core.mount(
		Core.state(
			0.U64,
			|n| {
				both = |_| Core.element("span", [Core.on_document_key({ keymap: keys }, n.update(|v| v + 1)), Core.on_document_key({ keymap: keys, on: Up }, n.update(|v| v + 1)), Core.on_size(n.update(|v| v))], [])
				part = |parity| Core.when(n.signal().map(|v| v % 2 == parity), || Core.element("div", [], (0.U64).until(40).map(both).collect()), || Core.text(""))
				Core.element("main", [], [Core.element("button", [Core.on("click", n.update(|v| v + 1))], []), part(0), part(1), both({})])
			},
		),
	)
	counted = |eng| (eng, Core.work_counters(eng).get(43) ?? 0, Core.work_counters(eng).get(44) ?? 0)
	(first, none, live) = counted(Core.event(mounted, 2, 0, ""))
	(_, released, left) = counted(Core.event(first, 2, 0, ""))
	(none, live, released, left) == (40, 41, 80, 41)
}

## Serialized work retains RELEASE at counter 43 and starts the cleanup table
## after all 62 counters, including a multibyte cleanup name and its run count.
expect {
	mounted = Core.mount(
		Core.state(
			True,
			|visible| Core.element(
				"main",
				[],
				[
					Core.element("button", [Core.on("click", visible.update(|_| False))], []),
					Core.when(visible.signal(), || Core.element("div", [Core.on_document_key({ keymap: Core.const(Core.Keymap.keep([Core.Chord.plain("Escape")])) }, visible.update(|value| value))], [Core.cleanup("doc-λ")]), || Core.text("")),
				],
			),
		),
	)
	disposed = Core.event(mounted, 2, 0, "")
	bytes = work_bytes(disposed, [255, 255])
	count = get_u32(bytes, 0, "work record").to_u64()
	counters = Core.work_counters(disposed)
	var $decoded = []
	var $i = 0.U64
	while $i < count {
		$decoded = $decoded.append(get_u64(bytes, 4 + $i * 8, "work counter"))
		$i = $i + 1
	}
	cleanup_at = 4 + count * 8
	names = get_u32(bytes, cleanup_at, "cleanup count")
	(name, after_name) = get_str(bytes, cleanup_at + 4, "cleanup name")
	runs = get_u64(bytes, after_name, "cleanup runs")
	{ count, counters_match: $decoded == counters, released: $decoded.get(43), names, name, runs, consumed: after_name + 8 == bytes.len() } == {
		count: 62,
		counters_match: True,
		released: Ok(1),
		names: 1,
		name: "doc-λ",
		runs: 1,
		consumed: True,
	}
}

## Alignments use one closed wire byte; malformed bytes are the decoder's responsibility.
align_byte : Core.Align -> U8
align_byte = |alignment| match alignment {
	Start => 0
	Center => 1
	End => 2
	Nearest => 3
}

## Preserve the browser's three distinct scroll behaviors on the wire.
behavior_byte : Core.ScrollBehavior -> U8
behavior_byte = |behavior| match behavior {
	Auto => 0
	Instant => 1
	Smooth => 2
}

## Encode an axis without reading browser layout into the engine.
put_edge : List(U8), Core.Edge -> List(U8)
put_edge = |bytes, edge| match edge {
	Keep => bytes.append(0)
	Start => bytes.append(1)
	End => bytes.append(2)
	Px(offset) => put_u32(bytes.append(3), offset)
}

## A cleanup's scroll command has the same precise request tag and defaults.
expect {
	command : Core.Command
	command = Core.scroll_into_view("problem", {})
	command_request(command) == ScrollIntoView("problem", { block: Nearest, inline: Nearest, behavior: Auto })
}

## An ignored browser close revisits a constant shown hole through the
## ordinary path settlement, without manufacturing a state write.
expect {
	handler = { run: |env, _| (env, Sig.none) }
	mounted = Core.mount(Core.controlled_dialog({ label: "Settings", open: Core.const(True), on_close: handler, modal: Modal, attrs: [], children: [] }))
	before = Core.evals(mounted)
	(clean, _) = Core.take_cmds(mounted, [])
	closed = Core.event(clean, 1, 0, Str.from_utf8([0]) ?? crash "internal: Core.expect: UTF8")
	(_, commands) = Core.take_cmds(closed, [])
	commands.drop_first(1) == put_str(put_u32([21], 1).append(6), "modal") and Core.evals(closed) == before + 1 and Core.settled(closed).is_ok()
}

## Row-constant shown properties own a cache column and use the same echo
## settlement even though their declared read signature is empty.
expect {
	handler = { run: |env, _| (env, Sig.none) }
	mounted = Core.mount(Core.element("main", [], [Core.each(Core.const(Core.Rows.distinct(["a"], |key| key)), |_| Core.controlled_popover({ label: "Help", open: Core.const(True), on_toggle: handler, dismiss: Manual, attrs: [], children: [] }))]))
	before = Core.evals(mounted)
	(clean, _) = Core.take_cmds(mounted, [])
	closed = Core.event(clean, 2, 0, Str.from_utf8([0]) ?? crash "internal: Core.expect: UTF8")
	(_, commands) = Core.take_cmds(closed, [])
	commands.drop_first(1) == put_str(put_u16(put_u32([22], 2), 0), "true") and Core.evals(closed) == before + 1 and Core.settled(closed).is_ok()
}

## A row with no nested sites whose toggle handler removes the row itself
## ("dismiss deletes"): the browser's echo marks the row's shown hole, and
## the removal takes the mark with the row, so REMOVE is the only command
## and nothing addresses the released node.
expect {
	view = Core.state(["a", "b"], |rows| Core.element("main", [], [Core.each(rows.signal().map(|items| Core.Rows.distinct(items, |key| key)), |_| Core.controlled_popover({ label: "Help", open: Core.const(True), on_toggle: rows.update(|list| list.drop_first(1)).lift_row(), dismiss: Auto, attrs: [], children: [] }))]))
	(clean, _) = Core.take_cmds(Core.mount(view), [])
	closed = Core.event(clean, 2, 0, Str.from_utf8([0]) ?? crash "internal: Core.expect: UTF8")
	(_, commands) = Core.take_cmds(closed, [])
	commands.drop_first(1) == put_u32([5], 2) and Core.settled(closed).is_ok()
}

## The same for a table view's row whose toggle removes its key from the
## table through the table's cell.
expect {
	store = Core.store_of({}, Core.table(Table.from_list([{ key: 1.U64, row: "a" }, { key: 2, row: "b" }])?).map(|c| { todos: c }))
	todos = store.cells().todos
	plan = |_| { keep: |_, _| Bool.True, sort: |k, _| k }
	view = Core.element("main", [], [Core.table_view(todos, { query: Core.const({}), plan, window: Core.const({ start: 0, count: 10 }) }, |key, _| Core.controlled_popover({ label: "Help", open: Core.const(True), on_toggle: Core.store_handler_by(key, |k, _| [todos.update(|t| t.remove(k))]), dismiss: Auto, attrs: [], children: [] }))])
	(clean, _) = Core.take_cmds(Core.mount_store(32, store.initial(), view), [])
	closed = Core.event(clean, 2, 0, Str.from_utf8([0]) ?? crash "internal: Core.expect: UTF8")
	(_, commands) = Core.take_cmds(closed, [])
	commands.drop_first(1) == put_u32([5], 2) and Core.settled(closed).is_ok()
}

## A table view's row whose key left the table while its requests were in
## flight: the requests reparent to the view site, and their progress and
## results then find no row to read. Each counts as delivered (progress as
## progress) and as skipped, its reaction does not run, the instance is not
## poisoned and the view stays settled. A row that only left the window
## still reads the row the table holds.
expect {
	store = Core.store_of({}, { todos: Core.table(Table.from_list([{ key: 1.U64, row: "a" }, { key: 2, row: "b" }])?), seen: Core.cell(0.U64), win: Core.cell({ start: 0.U64, count: 10.U64 }) }.Core.Cells)
	todos = store.cells().todos
	seen = store.cells().seen
	win = store.cells().win
	plan = |_| { keep: |_, _| Bool.True, sort: |k, _| k }
	counted = Core.store_reaction(|_, _| [seen.update(|n| n + 1)])
	page = |row_part| Core.element(
		"main",
		[],
		[
			Core.element("button", [Core.on("click", Core.store_handler(|_| [todos.update(|t| t.remove(1))]))], []),
			Core.element("button", [Core.on("click", Core.store_handler(|_| [win.set({ start: 1, count: 10 })]))], []),
			Core.table_view(todos, { query: Core.const({}), plan, window: win.signal() }, |_, row| Core.element("p", [], [row_part(row)])),
		],
	)
	ok = ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] })))
	answered = |row_part, button, report| {
		dropped = Core.event(Core.mount_store(32, store.initial(), page(row_part)), button, button - 2, "")
		reported = if (report) Core.progress(dropped, 1, { direction: Receiving, done: 1, total: Known(2) }) else dropped
		done = Core.result(reported, 1, ok)
		(st, _) = Core.split(done)
		stats = Core.fx_stats(done)
		{ seen: (seen.get)(st), delivered: stats.delivered, skipped: stats.skipped, reparented: stats.reparented, progress: Core.work_counters(done).get(47) ?? 0, settled: Core.settled(done).is_ok() }
	}
	current = |row| Core.keep_current(row.signal(), |_| [test_ask(OneShotWithProgress)], counted.with_progress({}, Core.store_progress(|_, _| [seen.update(|n| n + 10)])))
	reading = |row| Core.watch(row.signal(), |_| [test_ask(OneShotWithProgress)], Core.store_reaction_by(row.signal(), |r, _, _| [seen.update(|n| n + 1 + r.count_utf8_bytes())]))
	answered(current, 2, True) == { seen: 0, delivered: 1, skipped: 2, reparented: 1, progress: 1, settled: True }
		and answered(reading, 2, False) == { seen: 0, delivered: 1, skipped: 1, reparented: 1, progress: 0, settled: True }
		and answered(current, 3, True) == { seen: 11, delivered: 1, skipped: 0, reparented: 1, progress: 1, settled: True }
		and answered(reading, 3, False) == { seen: 2, delivered: 1, skipped: 0, reparented: 1, progress: 0, settled: True }
}

## A table view whose rows have equal sort values orders ties by table entry
## serial without poisoning: `put`/`update` preserves order, remove+reinsert
## (across turns or in one turn) assigns a fresh serial and moves the row to
## the end of its tie group, and `Core.settled` passes at every step.
expect {
	store = Core.store_of({}, Core.table(Table.from_list([{ key: "c", row: 1.U64 }, { key: "a", row: 1 }, { key: "b", row: 1 }])?).map(|c| { items: c }))
	items = store.cells().items
	plan = |_| { keep: |_, _| Bool.True, sort: |_, score| score }
	view = Core.element(
		"main",
		[
			Core.on(
				"input",
				Core.store_handler(
					|payload| match payload {
						"edit" => [items.update(|t| t.put("a", 1).update("c", |n| n))]
						"add" => [items.update(|t| t.insert("d", 1))]
						"cycle" => [items.update(|t| t.remove("c").insert("c", 1))]
						"drop-a" => [items.update(|t| t.remove("a"))]
						"add-a" => [items.update(|t| t.insert("a", 1))]
						_ => []
					},
				),
			),
		],
		[
			Core.table_view(
				items,
				{ query: Core.const({}), plan, window: Core.const({ start: 0, count: 10 }) },
				|key, row| Core.element("li", [], [Core.text_s(key.map2(row.signal(), |k, v| "${k}:${v.to_str()}"))]),
			),
		],
	)
	m0 = Core.mount_store(32, store.initial(), view)
	m1 = Core.event(m0, 1, 0, "edit")
	m2 = Core.event(m1, 1, 0, "add")
	m3 = Core.event(m2, 1, 0, "cycle")
	m4 = Core.event(m3, 1, 0, "drop-a")
	m5 = Core.event(m4, 1, 0, "add-a")
	{
		mount: Core.settled(m0).is_ok(),
		edit: Core.settled(m1).is_ok(),
		add: Core.settled(m2).is_ok(),
		cycle: Core.settled(m3).is_ok(),
		drop: Core.settled(m4).is_ok(),
		reinsert: Core.settled(m5).is_ok(),
	} == {
		mount: True,
		edit: True,
		add: True,
		cycle: True,
		drop: True,
		reinsert: True,
	}
}

## Reading a drawn row after a keyed removal in the same turn falls back to the
## earlier row recorded in the turn's changes (`Was(row)`), so both an `also`
## handler chain that removes its own row and then reads it, and an `on_cleanup`
## over the removed row's signal, succeed without poisoning (in both
## `table_view` and `ordered_view`).
expect {
	ordered0 = OrderedTable.from_list([{ key: 1.U64, row: "alpha" }, { key: 2, row: "beta" }])?
	store = Core.store_of(
		{},
		{
			todos: Core.table(Table.from_list([{ key: 1.U64, row: "first" }, { key: 2, row: "second" }])?),
			steps: Core.ordered_table_of(ordered0, |t| t, |t| t),
			toast: Core.cell(""),
		}.Core.Cells,
	)
	todos = store.cells().todos
	steps = store.cells().steps
	toast = store.cells().toast
	plan = |_| { keep: |_, _| Bool.True, sort: |k, _| k }
	cleanup_cmd = |label| [ServiceCommand(Services.command({ kind: 100, handles: [], payload: label.to_utf8() }))]
	table_page = Core.element(
		"main",
		[],
		[
			Core.table_view(
				todos,
				{ query: Core.const({}), plan, window: Core.const({ start: 0, count: 10 }) },
				|key, row| Core.element(
					"button",
					[
						Core.on(
							"click",
							Core.store_handler_by(key, |k, _| [todos.update(|t| t.remove(k))])
								.also(Core.store_handler_by(row.signal(), |r, _| [toast.set("deleted:${r}")])),
						),
					],
					[Core.on_cleanup("row-gone", row.signal(), cleanup_cmd)],
				),
			),
		],
	)
	ordered_page = Core.element(
		"main",
		[],
		[
			Core.ordered_view(
				steps,
				{ window: Core.const({ start: 0, count: 10 }) },
				|key, row| Core.element(
					"button",
					[
						Core.on(
							"click",
							Core.store_handler_by(key, |k, _| [steps.update(|t| t.remove(k))])
								.also(Core.store_handler_by(row.signal(), |r, _| [toast.set("ordered:${r}")])),
						),
					],
					[Core.on_cleanup("ordered-gone", row.signal(), cleanup_cmd)],
				),
			),
		],
	)
	(t_clean, _) = Core.take_cmds(Core.mount_store(32, store.initial(), table_page), [])
	t_after = Core.event(t_clean, 2, 0, "")
	(t_st, _) = Core.split(t_after)
	(_, t_cmds) = Core.take_cmds(t_after, [])
	(o_clean, _) = Core.take_cmds(Core.mount_store(32, store.initial(), ordered_page), [])
	o_after = Core.event(o_clean, 2, 0, "")
	(o_st, _) = Core.split(o_after)
	(_, o_cmds) = Core.take_cmds(o_after, [])
	{
		table_toast: (toast.get)(t_st),
		table_settled: Core.settled(t_after).is_ok(),
		table_cleanup_count: Core.work_counters(t_after).get(w_cleanups) ?? 0,
		table_cleanups: tx_of(t_after).fx.cleanups,
		table_cmd_has_row: Str.from_utf8_lossy(t_cmds).contains("first"),
		ordered_toast: (toast.get)(o_st),
		ordered_settled: Core.settled(o_after).is_ok(),
		ordered_cleanup_count: Core.work_counters(o_after).get(w_cleanups) ?? 0,
		ordered_cleanups: tx_of(o_after).fx.cleanups,
		ordered_cmd_has_row: Str.from_utf8_lossy(o_cmds).contains("alpha"),
	} == {
		table_toast: "deleted:first",
		table_settled: True,
		table_cleanup_count: 1,
		table_cleanups: [("row-gone", 1)],
		table_cmd_has_row: True,
		ordered_toast: "ordered:alpha",
		ordered_settled: True,
		ordered_cleanup_count: 1,
		ordered_cleanups: [("ordered-gone", 1)],
		ordered_cmd_has_row: True,
	}
}

## An orphaned request of a table view row (and an ordered view row) captures
## the row's lifetime stamp (table epoch and entry serial): if the key is
## removed and later re-inserted with the same key (a fresh entry serial) —
## whether deleted directly, scrolled out then deleted and re-inserted, or
## removed and re-inserted in the same turn while leaving the window — the
## orphan's `row.on_result` reaction is skipped so it never overwrites the new
## row. When the key stays at the same entry serial (updated in place after
## scrolling out), the orphan still runs.
expect {
	store = Core.store_of(
		{},
		{
			todos: Core.table(Table.from_list([{ key: 1.U64, row: "v1" }, { key: 2, row: "keep" }])?),
			win: Core.cell({ start: 0.U64, count: 10.U64 }),
		}.Core.Cells,
	)
	todos = store.cells().todos
	win = store.cells().win
	plan = |_| { keep: |_, _| Bool.True, sort: |k, _| k }
	page = Core.element(
		"main",
		[
			Core.on(
				"input",
				Core.store_handler(
					|payload| match payload {
						"remove" => [todos.update(|t| t.remove(1))]
						"reinsert" => [todos.update(|t| t.insert(1, "fresh"))]
						"scroll" => [win.set({ start: 1, count: 10 })]
						"edit" => [todos.update(|t| t.update(1, |r| "${r}-edited"))]
						"cycle-out" => [todos.update(|t| t.remove(1).insert(1, "cycled")), win.set({ start: 1, count: 10 })]
						_ => []
					},
				),
			),
		],
		[
			Core.table_view(
				todos,
				{ query: Core.const({}), plan, window: win.signal() },
				|_, row| Core.element(
					"p",
					[],
					[Core.watch(row.signal(), |_| [test_ask(OneShotWithProgress)], row.on_result(|r, _, _| "${r}-saved"))],
				),
			),
		],
	)
	ok = ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] })))
	run_case = |steps| {
		var $inst = Core.mount_store(32, store.initial(), page)
		for step in steps {
			$inst = Core.event($inst, 1, 0, step)
		}
		done = Core.result($inst, 1, ok)
		(st, _) = Core.split(done)
		stats = Core.fx_stats(done)
		{ row1: (todos.get)(st).get(1), delivered: stats.delivered, skipped: stats.skipped, settled: Core.settled(done).is_ok() }
	}
	# 1. Removed then re-inserted with same key: orphan dropped, "fresh" untouched.
	c1 = run_case(["remove", "reinsert"])
	# 2. Scrolled out, then removed and re-inserted: orphan dropped, "fresh" untouched.
	c2 = run_case(["scroll", "remove", "reinsert"])
	# 3. Same-turn remove+reinsert while leaving window: orphan dropped, "cycled" untouched.
	c3 = run_case(["cycle-out"])
	# 4. Scrolled out, updated in place (same serial): orphan runs on the same row.
	c4 = run_case(["scroll", "edit"])
	c1 == { row1: Ok("fresh"), delivered: 1, skipped: 1, settled: True }
		and c2 == { row1: Ok("fresh"), delivered: 1, skipped: 1, settled: True }
		and c3 == { row1: Ok("cycled"), delivered: 1, skipped: 1, settled: True }
		and c4 == { row1: Ok("v1-edited-saved"), delivered: 1, skipped: 0, settled: True }
}

## A derive equality cutoff cannot strand the echoed hole below it. Its
## input and the dirty hole are each observed once, after the handler write.
expect {
	view = Core.state(0.U64, |counter| Core.derive(counter.signal().map(|n| n % 2 == 0), |open| Core.controlled_dialog({ label: "Settings", open, on_close: counter.update(|n| n + 2).lift(), modal: Modal, attrs: [], children: [] })))
	mounted = Core.mount(view)
	before = Core.evals(mounted)
	(clean, _) = Core.take_cmds(mounted, [])
	closed = Core.event(clean, 1, 0, Str.from_utf8([0]) ?? crash "internal: Core.expect: UTF8")
	(_, commands) = Core.take_cmds(closed, [])
	commands.drop_first(1) == put_str(put_u32([21], 1).append(6), "modal") and Core.evals(closed) == before + 2 and Core.settled(closed).is_ok()
}

## When a close handler accepts the browser fact, equality prunes the shown
## write while the dialog's one content scope is disposed in the same turn.
expect {
	view = Core.state(True, |open| Core.controlled_dialog({ label: "Settings", open: open.signal(), on_close: open.set_value(|_, value| value), modal: Modal, attrs: [], children: [Core.text("content")] }))
	mounted = Core.mount(view)
	before = Core.evals(mounted)
	(clean, _) = Core.take_cmds(mounted, [])
	closed = Core.event(clean, 1, 0, Str.from_utf8([0]) ?? crash "internal: Core.expect: UTF8")
	(_, commands) = Core.take_cmds(closed, [])
	commands.drop_first(1) == put_u32([5], 3) and Core.evals(closed) == before + 2 and Core.settled(closed).is_ok()
}

## Moving a row reasserts the shown template descendants of that row at
## their HPROP addresses, immediately after each MOVE in stream order.
expect {
	handler = { run: |env, _| (env, Sig.none) }
	view = Core.state(["a", "b", "c"], |rows| Core.element("main", [Core.on("click", rows.update(|_| ["c", "b", "a"]))], [Core.each(rows.signal().map(|items| Core.Rows.distinct(items, |key| key)), |_| Core.element("article", [Core.attr_presence("title", Core.const(Absent))], [Core.controlled_popover({ label: "Help", open: Core.const(True), on_toggle: handler, dismiss: Manual, attrs: [], children: [] })]))]))
	mounted = Core.mount(view)
	(clean, _) = Core.take_cmds(mounted, [])
	moved = Core.event(clean, 1, 0, "")
	(_, commands) = Core.take_cmds(moved, [])
	expected = put_u32(put_u32([4], 4), 2).concat(put_str(put_u16(put_u32([22], 4), 1), "true")).concat(put_u32(put_u32([4], 2), 0)).concat(put_str(put_u16(put_u32([22], 2), 1), "true"))
	commands.drop_first(1) == expected and Core.settled(moved).is_ok()
}

## Two written layers meet below a derive before the echoed property is
## observed. The browser fact is not reconciled against a half-written pair.
expect {
	view = Core.state(0.U64, |outer| Core.derive(outer.signal(), |derived| Core.state(0.U64, |inner| Core.controlled_popover({ label: "Help", open: derived.lift().map2(inner.signal(), |a, b| a == b), on_toggle: outer.update(|n| n + 1).lift().lift().also(inner.update(|n| n + 1)), dismiss: Manual, attrs: [], children: [] }))))
	mounted = Core.mount(view)
	before = Core.evals(mounted)
	(clean, _) = Core.take_cmds(mounted, [])
	closed = Core.event(clean, 1, 0, Str.from_utf8([0]) ?? crash "internal: Core.expect: UTF8")
	(_, commands) = Core.take_cmds(closed, [])
	commands.drop_first(1) == put_str(put_u32([21], 1).append(7), "true") and Core.evals(closed) == before + 2 and Core.settled(closed).is_ok()
}

## Reversing the derive's direction still observes the two writes once.
expect {
	view = Core.state(0.U64, |outer| Core.state(0.U64, |inner| Core.derive(inner.signal(), |derived| Core.controlled_popover({ label: "Help", open: outer.signal().lift().lift().map2(derived, |a, b| a == b), on_toggle: outer.update(|n| n + 1).lift().lift().also(inner.update(|n| n + 1).lift()), dismiss: Manual, attrs: [], children: [] }))))
	mounted = Core.mount(view)
	before = Core.evals(mounted)
	(clean, _) = Core.take_cmds(mounted, [])
	closed = Core.event(clean, 1, 0, Str.from_utf8([0]) ?? crash "internal: Core.expect: UTF8")
	(_, commands) = Core.take_cmds(closed, [])
	commands.drop_first(1) == put_str(put_u32([21], 1).append(7), "true") and Core.evals(closed) == before + 2 and Core.settled(closed).is_ok()
}

## Disposing a nested shown node removes its address from the owning row.
## Recycled ids used by the closed branch must not receive a later re-show.
expect {
	handler = { run: |env, _| (env, Sig.none) }
	view = Core.state(
		{ phase: 0.U64, rows: ["a", "b"] },
		|st| Core.element(
			"main",
			[
				Core.on(
					"click",
					st.update(
						|s| {
							phase: s.phase + 1,
							rows: if s.phase == 0 {
								s.rows
							} else {
								["b", "a"]
							},
						},
					),
				),
			],
			[
				Core.each(
					st.signal().map(|s| Core.Rows.distinct(s.rows, |key| key)),
					|_| Core.element(
						"article",
						[],
						[
							Core.when(st.signal().map(|s| s.phase == 0).lift_row(), || Core.controlled_popover({ label: "Help", open: Core.const(True), on_toggle: handler, dismiss: Manual, attrs: [], children: [] }), || Core.text("closed")),
						],
					),
				),
			],
		),
	)
	mounted = Core.mount(view)
	closed = Core.event(mounted, 1, 0, "")
	(clean, _) = Core.take_cmds(closed, [])
	moved = Core.event(clean, 1, 0, "")
	(_, commands) = Core.take_cmds(moved, [])
	commands.len() == 19 and commands.get(0) == Ok(0) and commands.get(1) == Ok(4) and commands.get(10) == Ok(4) and Core.settled(moved).is_ok()
}

## Reopened template addresses and nested plain owners share one row order.
## Grouping by owner would move the last popover ahead of the nested one.
expect {
	handler = { run: |env, _| (env, Sig.none) }
	view = Core.state(
		{ phase: 0.U64, rows: ["a", "b"] },
		|st| Core.element(
			"main",
			[
				Core.on(
					"click",
					st.update(
						|s| {
							phase: s.phase + 1,
							rows: if s.phase == 0 {
								s.rows
							} else {
								["b", "a"]
							},
						},
					),
				),
			],
			[
				Core.each(
					st.signal().map(|s| Core.Rows.distinct(s.rows, |key| key)),
					|row| Core.element(
						"article",
						[],
						[
							Core.controlled_popover({ label: "First", open: Core.const(True), on_toggle: handler, dismiss: Manual, attrs: [Core.ref_s(row.key().map(|key| "first-${key}"))], children: [] }),
							Core.state({}, |_| Core.controlled_popover({ label: "Nested", open: Core.const(True), on_toggle: handler.lift(), dismiss: Manual, attrs: [Core.ref_s(row.key().lift().map(|key| "nested-${key}"))], children: [] })),
							Core.controlled_popover({ label: "Last", open: st.signal().map(|s| s.phase != 0).lift_row(), on_toggle: handler, dismiss: Manual, attrs: [], children: [] }),
						],
					),
				),
			],
		),
	)
	opened = Core.event(Core.mount(view), 1, 0, "")
	first_nested = ((tx_of(opened).fx.refs.get("nested-b") ?? []).first() ?? crash "internal: Core.expect: nested b").node
	second_nested = ((tx_of(opened).fx.refs.get("nested-a") ?? []).first() ?? crash "internal: Core.expect: nested a").node
	first = ((tx_of(opened).fx.refs.get("first-a") ?? []).first() ?? crash "internal: Core.expect: first a").node
	(c0, _) = Core.take_cmds(opened, [])
	echoed = Core.event(c0, first, 0, Str.from_utf8([1]) ?? crash "internal: Core.expect: UTF8")
	(clean, echo_commands) = Core.take_cmds(echoed, [])
	moved = Core.event(clean, 1, 0, "")
	(_, commands) = Core.take_cmds(moved, [])
	var $ok = echo_commands.is_empty() and commands.len() == 107
	var $at = 1.U64
	for nested in [first_nested, second_nested] {
		row_node = get_u32(commands, $at + 1, "moved row")
		$ok = $ok and commands.get($at) == Ok(4) and commands.get($at + 9) == Ok(22) and commands.get($at + 24) == Ok(21) and commands.get($at + 38) == Ok(22) and get_u32(commands, $at + 10, "first shown") == row_node and get_u32(commands, $at + 25, "nested shown") == nested and get_u32(commands, $at + 39, "last shown") == row_node and commands.get($at + 14) == Ok(0) and commands.get($at + 15) == Ok(0) and commands.get($at + 43) == Ok(4) and commands.get($at + 44) == Ok(0)
		$at = $at + 53
	}
	$ok and Core.settled(moved).is_ok()
}

## Layout records consume exactly two words; offsets keep the whole U32 range.
expect {
	pair = read_layout_pair([0, 0, 0, 0, 255, 255, 255, 255])?
	{ pair, short: read_layout_pair([0]).is_err(), extra: read_layout_pair(List.repeat(0, 9)).is_err() } == { pair: { first: 0, second: 4_294_967_295 }, short: True, extra: True }
}

## Intersection accepts both endpoints and refuses unknown flags, ratios
## beyond a thousand, truncation and trailing bytes.
expect {
	low = read_seen([0, 0, 0])?
	high = read_seen([1, 232, 3])?
	{ low, high, invalid: [[2, 0, 0], [1, 233, 3], [1, 0], [0, 0, 0, 0]].map(|bytes| read_seen(bytes).is_err()) } == {
		low: { intersecting: False, ratio_permille: 0 },
		high: { intersecting: True, ratio_permille: 1000 },
		invalid: [True, True, True, True],
	}
}

## Two observation kinds on one element share one RELEASE owner, while
## their gauge counts each observation and returns to zero on disposal.
expect {
	mounted = Core.mount(
		Core.state(
			True,
			|visible| Core.element(
				"main",
				[],
				[
					Core.element("button", [Core.on("click", visible.update(|_| False))], []),
					Core.when(visible.signal(), || Core.element("div", [Core.on_size(visible.update(|value| value)), Core.on_seen({}, visible.update(|value| value))], []), || Core.text("")),
				],
			),
		),
	)
	before = Core.work_counters(mounted).get(44)?
	closed = Core.event(mounted, 2, 0, "")
	{ before, after: Core.work_counters(closed).get(44)?, releases: Core.work_counters(closed).get(43)? } == { before: 2, after: 0, releases: 1 }
}

## Mount and its follow-ups never mark; later turns merge requests from
## all effect sites, including empty type lists, into one terminal marker.
expect {
	view = Core.state(
		0.U64,
		|st| Core.element(
			"button",
			[Core.on("click", st.update(|n| n + 1))],
			[
				Core.watch(st.signal(), |_| [ViewTransition(["shelf", "books", "shelf"]), ViewTransition([])].map(Core.command), Core.ignore({})),
				Core.watch(st.signal(), |_| [ViewTransition(["books", "detail"])].map(Core.command), Core.ignore({})),
			],
		),
	)
	(mounted, first) = Core.take_cmds(Core.mount(view), [])
	(changed, commands) = Core.take_cmds(Core.event(mounted, 1, 0, ""), [])
	(idle, empty) = Core.take_cmds(changed, [])
	want = put_str(put_str(put_str(put_u32([1, 24], 3), "shelf"), "books"), "detail")
	first.get(0) == Ok(0) and commands == want and empty.is_empty() and Core.work_counters(mounted).get(45) == Ok(0) and Core.work_counters(idle).get(45) == Ok(1) and Core.fx_stats(idle).issued == 0 and Core.settled(idle).is_ok()
}

## One guard owns just its last Boolean, so a flip or disposal adjusts the
## instance count in constant work. Publication waits for the turn to finish.
guard_inst : Signal(ctx, Bool), Bool -> Inst(ctx)
guard_inst = |value, last| Inst(
	|env, msg, tx| match msg {
		Changed(pass) => {
			if !Sig.meets(pass, eff_mask(value)) {
				(guard_inst(value, last), Done, tx)
			} else {
				on = (value.read)(env)
				next = if (on == last) tx else with_fx(tx, |fx| { ..fx, guard: { ..fx.guard, live: if (on) fx.guard.live + 1 else fx.guard.live - 1 } })
				(guard_inst(value, on), Done, count_evals(next, 1))
			}
		}
		Fire(_, _, _, _) => (guard_inst(value, last), Pending(env, Sig.none), tx)
		Asks(_) => (guard_inst(value, last), Done, tx)
		Describe => (noop({}), Done, probe_note(tx, AtSite({ kind: Guard, depth: 0, waiting: False, own: eff_mask(value), cap: Sig.empty })))
		Dispose(_) => (noop({}), Orphaned([]), if (last) with_fx(tx, |fx| { ..fx, guard: { ..fx.guard, live: fx.guard.live - 1 } }) else tx)
	},
)

paste_kind : Core.Kind(Core.Paste)
paste_kind = {
	code: 9,
	decode: |payload, site| match payload {
		Ev([0, .. as bytes]) => Text(Str.from_utf8(bytes) ?? crash "contract: paste text is not UTF-8 at site ${show_path(site)}")
		Ev([1]) => TooLarge
		_ => crash "contract: malformed paste-text payload at site ${show_path(site)}"
	},
}

## A guard takes no node id or awaited slot, and only a changed aggregate emits.
expect {
	mounted = Core.mount(Core.guard_leave(Core.const(True)))
	(state, commands) = Core.take_cmds(mounted, [])
	(idle, empty) = Core.take_cmds(state, [])
	{ commands, empty, pending: Core.fx_live(idle), count: Core.work_counters(idle).get(46), settled: Core.settled(idle).is_ok() } == { commands: [0, 25, 1], empty: [], pending: [], count: Ok(1), settled: True }
}

## Replacing one true guard with another within a turn never toggles the warning.
expect {
	initial = Core.mount(Core.state(True, |selected| Core.element("main", [], [Core.element("button", [Core.on("click", selected.update(|on| !on))], []), Core.when(selected.signal(), || Core.guard_leave(Core.const(True)), || Core.guard_leave(Core.const(True)))])))
	(ready, _) = Core.take_cmds(initial, [])
	changed = Core.event(ready, 2, 0, "")
	(settled, commands) = Core.take_cmds(changed, [])
	{ guards: tx_of(settled).fx.guard.live, commands: Core.work_counters(settled).get(46), settled: Core.settled(settled).is_ok(), nonempty: !commands.is_empty() } == { guards: 1, commands: Ok(1), settled: True, nonempty: False }
}

## False signals and scope disposal remove exactly their own guard contribution.
expect {
	initial = Core.mount(Core.state(True, |on| Core.element("main", [], [Core.element("button", [Core.on("click", on.update(|value| !value))], []), Core.guard_leave(on.signal()), Core.when(on.signal(), || Core.guard_leave(Core.const(True)), || Core.text(""))])))
	(ready, _) = Core.take_cmds(initial, [])
	changed = Core.event(ready, 2, 0, "")
	{ guards: tx_of(changed).fx.guard.live, emitted: tx_of(changed).fx.guard.emitted, commands: Core.work_counters(changed).get(46), pending: Core.fx_live(changed), settled: Core.settled(changed).is_ok() } == { guards: 0, emitted: False, commands: Ok(2), pending: [], settled: True }
}

## A normal reading is not evaluated at mount or for a reading-only write;
## posting samples its settled value and retains the small marker alone.
expect {
	store = Core.store_of({}, { out: Core.outbox_cell({}), value: Core.cell(0.U64) }.Core.Cells)
	cells = store.cells()
	view = Core.element(
		"main",
		[],
		[
			Core.element("button", [Core.on("click", Core.store_handler(|_| [cells.value.set(1)]))], []),
			Core.element("button", [Core.on("click", Core.store_handler(|_| [cells.out.post(7.U64), cells.value.set(2)]))], []),
		],
	)
	sends = [cells.out.sent_by(Core.on_post_by(cells.value.signal().map(|value| if (value == 2) value else crash "internal: Core.expect: reading sampled without a post"), |value, item| [Core.command(ServiceCommand(Services.command({ kind: 100, payload: "${value.to_str()}:${item.to_str()}".to_utf8(), handles: [] })))], Core.ignore({})))]
	(ready, _) = Core.take_cmds(Core.mount_store(32, store.sending(sends).initial(), view), [])
	(changed, empty) = Core.take_cmds(Core.event(ready, 2, 0, ""), [])
	(sent, commands) = Core.take_cmds(Core.event(changed, 3, 1, ""), [])
	{ empty, commands, settled: Core.settled(sent).is_ok() } == { empty: [], commands: put_service_body(put_u16([0, 33], 100), { payload: [50, 58, 55], handles: [] }), settled: True }
}

## Progress keeps an admitted id live after disposal, while both progress and
## final writes to a retired local state are skipped and counted separately.
expect {
	mounted = Core.mount(
		Core.state(
			True,
			|shown| Core.element(
				"main",
				[],
				[
					Core.element("button", [Core.on("click", shown.update(|_| False))], []),
					Core.when(
						shown.signal(),
						|| Core.state(
							0.U64,
							|local| Core.watch(
								Core.const({}),
								|_| [test_ask(OneShotWithProgress)],
								local.on_result(|value, _, _| value + 1).with_progress({}, local.on_progress(|value, _, _| value + 1)),
							),
						),
						|| Core.text(""),
					),
				],
			),
		),
	)
	first = Core.progress(mounted, 1, { direction: Receiving, done: 1, total: Known(2) })
	hidden = Core.event(first, 2, 0, "")
	reported = Core.progress(hidden, 1, { direction: Receiving, done: 2, total: Known(2) })
	answered = Core.result(reported, 1, ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] }))))
	stats = Core.fx_stats(answered)
	{ live_after_report: Core.fx_live(reported), live_after_answer: Core.fx_live(answered), progress: Core.work_counters(answered).get(47), delivered: stats.delivered, skipped: stats.skipped, reparented: stats.reparented, settled: Core.settled(answered).is_ok() } == {
		live_after_report: [1],
		live_after_answer: [],
		progress: Ok(2),
		delivered: 1,
		skipped: 2,
		reparented: 1,
		settled: True,
	}
}

## A posted transfer reports against its original item, without passing a
## progress payload to the final-result reaction.
expect {
	store = Core.store_of({}, { box: Core.outbox_cell({}), count: Core.cell(0.U64) }.Core.Cells)
	cells = store.cells()
	view = Core.element(
		"main",
		[],
		[
			Core.element("button", [Core.on("click", Core.store_handler(|_| [cells.box.post(9.U64)]))], []),
			Core.text_s(cells.count.signal().map(U64.to_str)),
		],
	)
	sends = [cells.box.sent_by(Core.on_post(|_| [test_ask(OneShotWithProgress)], Core.ignore({}).with_progress({}, Core.store_progress(|item, transfer| [cells.count.set(item + transfer.done)]))))]
	mounted = Core.mount_store(32, store.sending(sends).initial(), view)
	(clean, _) = Core.take_cmds(mounted, [])
	posted = Core.event(clean, 2, 0, "")
	(before, _) = Core.take_cmds(posted, [])
	reported = Core.progress(before, 1, { direction: Sending, done: 41, total: Unknown })
	(after, commands) = Core.take_cmds(reported, [])
	{ commands, pending: Core.fx_live(after), reports: Core.work_counters(after).get(47), final: Core.fx_stats(after).delivered } == {
		commands: [0, 12, 3, 0, 0, 0, 2, 0, 0, 0, '5', '0'],
		pending: [1],
		reports: Ok(1),
		final: 0,
	}
}

## What the tests below post: a request that is stopped with its site, or kept.
post_ask : [Keep, Cancel] -> Core.Ask({}, [Refused])
post_ask = |dispose| Core.make_ask(
	ServiceRequest(Services.request({ kind: 9, payload: [], handles: [], policy: { dispose, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }, local_refusal: None })),
	|result| match result {
		ServiceResult(_) => Ok({})
		_ => Err(Refused)
	},
)

## Run steps on a page whose buttons post the next number, once or twice, start
## the sender afresh, or do both in one turn. A step gives its commands. `log` has
## the numbers whose answers came.
Posting : [Post, Twice, Restart, PostRestart, Answer(U64)]

posting : [Keep, Cancel], U64, List(Posting) -> { steps : List(List(U8)), log : List(U64), stats : { issued : U64, refused : U64, cancelled : U64, live : U64, waited : U64, dropped : U64, waiting : U64 }, settled : Bool, kept : List(U64) }
posting = |dispose, max, steps| {
	store = Core.store_of({}, { log: Core.cell([]), round: Core.cell(0.U64), upcoming: Core.cell(1.U64), box: Core.outbox_cell({}) }.Core.Cells)
	cells = store.cells()
	restart = cells.round.update(|round| round + 1)
	post = |number| [cells.upcoming.set(number + 1), cells.box.post(number)]
	posts = |writes| Core.on("click", Core.store_handler_by(cells.upcoming.signal(), |number, _| writes(number)))
	sender = Core.on_post(|_| [post_ask(dispose)], Core.store_reaction(|item, _| [cells.log.update(|log| log.append(item))])).restarted_by(cells.round.signal())
	view = Core.element(
		"main",
		[],
		[
			Core.element("button", [posts(post)], []),
			Core.element("button", [posts(|number| [cells.box.post(number), cells.box.post(number + 1), cells.upcoming.set(number + 2)])], []),
			Core.element("button", [Core.on("click", Core.store_handler(|_| [restart]))], []),
			Core.element("button", [posts(|number| post(number).append(restart))], []),
		],
	)
	(clean, _) = Core.take_cmds(Core.mount_store(max, store.sending([cells.box.sent_by(sender)]).initial(), view), [])
	var $page = clean
	var $commands = []
	for step in steps {
		after = match step {
			Post => Core.event($page, 2, 0, "")
			Twice => Core.event($page, 3, 1, "")
			Restart => Core.event($page, 4, 2, "")
			PostRestart => Core.event($page, 5, 3, "")
			Answer(id) => Core.result($page, id, ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] }))))
		}
		(taken, bytes) = Core.take_cmds(after, [])
		$page = taken
		$commands = $commands.append(bytes)
	}
	(st, _) = Core.split($page)
	{ issued, refused, cancelled, live, waited, dropped, waiting, .. } = Core.fx_stats($page)
	{ steps: $commands, log: (cells.log.get)(st), stats: { issued, refused, cancelled, live, waited, dropped, waiting }, settled: Core.settled($page).is_ok(), kept: (cells.box.get)(st).lists.joined() }
}

## Every post of a turn is sent in it, in order and once, and the outbox is empty
## afterwards.
expect {
	seen = posting(Keep, 8, [Twice, Restart, Post, Answer(2), Answer(1), Answer(3)])
	request = |id| put_req([32], id, post_ask(Keep).sent(), 0)
	seen.steps.get(0) == Ok([0].concat(request(1)).concat(request(2))) and seen.steps.get(2) == Ok([0].concat(request(3))) and seen.log == [2, 1, 3] and seen.stats.issued == 3 and seen.kept == [] and seen.settled
}

## A sender that starts afresh in the turn of a post sends it once when it is kept.
## One that is stopped with its site isn't sent, and stops what runs.
expect {
	kept = posting(Keep, 8, [PostRestart, Answer(1)])
	stopped = posting(Cancel, 8, [Post, PostRestart, Post])
	(kept.log, kept.stats.issued, kept.kept, kept.settled) == ([1], 1, [], True) and (stopped.stats.issued, stopped.stats.cancelled, stopped.stats.live, stopped.kept, stopped.settled) == (2, 1, 1, [], True)
}

## A store doesn't start while an outbox has no sender, or has two.
expect {
	store = Core.store_of({}, { first: Core.outbox_cell({}), count: Core.cell(0.U64), second: Core.outbox_cell({}) }.Core.Cells)
	cells = store.cells()
	numbers = cells.first.sent_by(Core.on_post(|_| [post_ask(Keep)], Core.store_reaction(|item, _| [cells.count.set(item)])))
	words = cells.second.sent_by(Core.on_post(|_| [post_ask(Keep)], Core.store_reaction(|item, _| [cells.count.set(Str.count_utf8_bytes(item))])))
	problem = |senders| match sender_problem(store.tables.outboxes, senders) {
		None => "none"
		Some(text) => text
	}
	problem([words, numbers]) == "none" and problem([numbers]).contains("the outbox in cell 2 of the store has no sender") and problem([numbers, words, numbers]).contains("the outbox in cell 0 of the store has more than one")
}

## An answer can come when the part of the page that asked has gone, and what it
## posts still goes out: the store's senders live as long as the program.
expect {
	store = Core.store_of({}, { shown: Core.cell(True), log: Core.cell([]), late: Core.outbox_cell({}) }.Core.Cells)
	cells = store.cells()
	part = || Core.outbox(
		Core.on_post(|_| [post_ask(Keep)], Core.store_reaction(|item, _| [cells.late.post(item + 1), cells.late.post(item + 2)])),
		|asking| Core.element("button", [Core.on("click", asking.post(10.U64))], []),
	)
	view = Core.element("main", [], [Core.element("button", [Core.on("click", Core.store_handler(|_| [cells.shown.set(False)]))], []), Core.when(cells.shown.signal(), part, || Core.text(""))])
	sends = [cells.late.sent_by(Core.on_post(|_| [post_ask(Keep)], Core.store_reaction(|item, _| [cells.log.update(|log| log.append(item))])))]
	answered = |page, id| Core.result(page, id, ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] }))))
	(clean, _) = Core.take_cmds(Core.mount_store(8, store.sending(sends).initial(), view), [])
	asked = Core.event(clean, 4, 0, "")
	gone = Core.event(asked, 2, 0, "")
	late = answered(gone, 1)
	last = answered(answered(late, 2), 3)
	(st, _) = Core.split(last)
	([asked, gone, late].map(|page| Core.fx_stats(page).issued), (cells.log.get)(st), Core.settled(last).is_ok()) == ([1, 1, 3], [11, 12], True)
}

## A local outbox follows the same rules. Of two mounts each sends only its own
## posts, and joined to a state's handler it reads what that wrote. A post from a
## layer or a row below it goes out, and so does one of the turn in which the part
## goes away.
expect {
	store = Core.store_of({}, { log: Core.cell([]), page: Core.cell(True) }.Core.Cells)
	cells = store.cells()
	button = |handler| Core.element("button", [Core.on("click", handler)], [])
	leave = Core.store_handler(|_| [cells.page.set(False)])
	part = |name| Core.state(
		1.U64,
		|own| Core.outbox(
			Core.on_post(|_| [post_ask(Keep)], Core.store_reaction(|item, _| [cells.log.update(|log| log.append((name, item)))])),
			|box| {
				state = own.lift()
				Core.element(
					"main",
					[],
					[
						button(state.update(|n| n + 1).also(box.post_by(state.signal(), |n, _| [n, n * 10]))),
						button(box.post(7).also(leave)),
						Core.state({}, |_| button(box.lift().post(8))),
						Core.each(Core.const(Core.Rows.by_position([9.U64])), |_| button(box.lift_row().post(9))),
					],
				)
			},
		),
	)
	view = Core.when(cells.page.signal(), || Core.element("div", [], [part("a"), part("b")]), || Core.text(""))
	(clean, _) = Core.take_cmds(Core.mount_store(32, store.initial(), view), [])
	press = |page, node, handler| Core.event(page, node, handler, "")
	walk = |events| {
		var $page = clean
		for step in events {
			$page = step($page)
		}
		issued = Core.fx_stats($page).issued
		for id in (1.U64).to(issued) {
			$page = Core.result($page, id, ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] }))))
		}
		(st, _) = Core.split($page)
		((cells.log.get)(st), Core.settled($page).is_ok())
	}
	# The nodes of part a and part b, and the handler of each in its block.
	both = walk([|page| press(page, 4, 0), |page| press(page, 10, 0), |page| press(page, 4, 0)])
	below = walk([|page| press(page, 6, 0), |page| press(page, 14, 0)])
	leaving = walk([|page| press(page, 11, 1)])
	(both, below, leaving) == (([("a", 2), ("a", 20), ("b", 2), ("b", 20), ("a", 3), ("a", 30)], True), ([("a", 8), ("b", 9)], True), ([("b", 7)], True))
}

## Every post of a turn is sent in the order in which they were made, whichever outbox
## it went to and wherever that is on the page.
expect {
	store = Core.store_of({}, { log: Core.cell([]), out: Core.outbox_cell({}) }.Core.Cells)
	cells = store.cells()
	noted = |name| Core.on_post(|_| [post_ask(Keep)], Core.store_reaction(|item, _| [cells.log.update(|log| log.append((name, item)))]))
	outside = cells.out.as_outbox().lift().lift()
	view = Core.outbox(
		noted("outer"),
		|outer| Core.outbox(
			noted("inner"),
			|inner| {
				above = outer.lift()
				all = inner.post(1.U64).also(outside.post(2)).also(above.post(3)).also(inner.post(4)).also(above.post(5)).also(outside.post(6))
				two = above.post(7).also(inner.post(8))
				Core.element("main", [], [Core.element("button", [Core.on("click", all)], []), Core.element("button", [Core.on("click", two)], [])])
			},
		),
	)
	(clean, _) = Core.take_cmds(Core.mount_store(4, store.sending([cells.out.sent_by(noted("store"))]).initial(), view), [])
	asked = Core.event(Core.event(clean, 2, 0, ""), 3, 1, "")
	answered = (1.U64).to(8).fold(asked, |page, id| Core.result(page, id, ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] })))))
	(st, _) = Core.split(answered)
	{ issued, waited, live, .. } = Core.fx_stats(answered)
	((cells.log.get)(st), issued, waited, live, Core.settled(answered).is_ok()) == ([("inner", 1), ("store", 2), ("outer", 3), ("inner", 4), ("outer", 5), ("store", 6), ("outer", 7), ("inner", 8)], 8, 4, 0, True)
}

## A part of the page that has gone still sends what its answers post, in the order of
## all posts and with the last values that it had. A request that is stopped with its
## part has no answer, and a late post that asks for such a request sends nothing.
expect {
	closing = |first_ask, late_ask| {
		store = Core.store_of({}, { shown: Core.cell(True), word: Core.cell("old"), log: Core.cell([]), out: Core.outbox_cell({}) }.Core.Cells)
		cells = store.cells()
		noted = |name| Core.store_reaction(|item, _| [cells.log.update(|log| log.append((name, item)))])
		words = |own| own.signal().map2(cells.word.signal(), |mine, shared| "${mine} ${shared}")
		part = || Core.state(
			"first",
			|own| Core.outbox(
				Core.on_post_by(words(own), |read, _| if (read == "last new") [post_ask(late_ask)] else [], noted("late")),
				|outer| Core.outbox(
					Core.on_post(
						|_| [post_ask(first_ask)],
						outer.on_result(|item, _| [item + 1]).also(cells.out.as_outbox().on_result(|item, _| [item + 2])).also(outer.on_result(|item, _| [item + 3, item + 4])),
					),
					|inner| Core.element("button", [Core.on("click", inner.post(10.U64).also(own.lift().lift().update(|_| "last")))], []),
				),
			),
		)
		leave = Core.store_handler(|_| [cells.shown.set(False), cells.word.set("new")])
		view = Core.element("main", [], [Core.element("button", [Core.on("click", leave)], []), Core.when(cells.shown.signal(), part, || Core.text(""))])
		(clean, _) = Core.take_cmds(Core.mount_store(2, store.sending([cells.out.sent_by(Core.on_post(|_| [post_ask(Keep)], noted("store")))]).initial(), view), [])
		gone = Core.event(Core.event(clean, 4, 0, ""), 2, 0, "")
		answered = (1.U64).to(5).fold(gone, |page, id| if (Core.fx_stats(page).issued < id) page else Core.result(page, id, ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] })))))
		(st, _) = Core.split(answered)
		{ issued, skipped, live, waiting, .. } = Core.fx_stats(answered)
		{ log: (cells.log.get)(st), counts: (issued, skipped, live, waiting), settled: Core.settled(answered).is_ok() }
	}
	(closing(Keep, Keep), closing(Keep, Cancel), closing(Cancel, Keep)) == (
		{ log: [("late", 11), ("store", 12), ("late", 13), ("late", 14)], counts: (5, 0, 0, 0), settled: True },
		{ log: [("store", 12)], counts: (2, 3, 0, 0), settled: True },
		{ log: [], counts: (1, 0, 0, 0), settled: True },
	)
}

## Answers that share a turn send their posts in the order in which they arrived, not
## in that of the page. So do those whose part of the page has gone, and those that
## wait for a slot.
expect {
	run_case = |leave, shared, max| {
		store = Core.store_of({}, { shown: Core.cell(True), log: Core.cell([]), first: Core.outbox_cell({}), second: Core.outbox_cell({}) }.Core.Cells)
		cells = store.cells()
		noted = || Core.on_post(|_| [post_ask(Keep)], Core.store_reaction(|item, _| [cells.log.update(|log| log.append(item))]))
		first = || cells.first.as_outbox()
		second = || cells.second.as_outbox()
		asks = |react| Core.watch(Core.const(1.U64), |_| [post_ask(Keep)], react)
		part = || Core.outbox(
			noted(),
			|own| Core.element(
				"p",
				[],
				[
					asks(first().on_result(|_, _| [1.U64]).also(second().on_result(|_, _| [2])).also(own.on_result(|_, _| [3]))),
					asks(second().on_result(|_, _| [4]).also(first().on_result(|_, _| [5]))),
					asks(own.on_result(|_, _| [6]).also(first().on_result(|_, _| [7])).also(own.on_result(|_, _| [8]))),
				],
			),
		)
		view = Core.element("main", [], [Core.element("button", [Core.on("click", Core.store_handler(|_| [cells.shown.set(False)]))], []), Core.when(cells.shown.signal(), part, || Core.text(""))])
		(clean, _) = Core.take_cmds(Core.mount_store(max, store.sending([cells.second.sent_by(noted()), cells.first.sent_by(noted())]).initial(), view), [])
		begun = if (leave) Core.event(clean, 2, 0, "") else clean
		done = |page, id| Core.result(page, id, ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] }))))
		record = [32, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]
		asked = if (shared) Core.settle_collected([1.U64, 2, 3].fold(begun, |page, id| Core.collect(page, id, record, [])), [], []).0 else [1.U64, 2, 3].fold(begun, done)
		last = (4.U64).to(11).fold(asked, done)
		(st, _) = Core.split(last)
		{ log: (cells.log.get)(st), issued: Core.fx_stats(asked).issued, waited: Core.fx_stats(asked).waited, settled: Core.settled(last).is_ok() }
	}
	sent = { log: [1.U64, 2, 3, 4, 5, 6, 7, 8], issued: 11, waited: 0, settled: True }
	cases = [run_case(False, False, 32), run_case(False, True, 32), run_case(True, False, 32), run_case(True, True, 32), run_case(True, True, 3)]
	cases == [sent, sent, sent, sent, { ..sent, issued: 6, waited: 7 }]
}

## A late answer of a row sends its posts, when the row left the window of a table view or
## left a list. When the key has left the table, or another row has it, the
## answer is skipped, and so is the answer of a post that was sent before.
expect {
	run_case = |shows, steps| {
		start = Table.from_list([{ key: 1.U64, row: 1.U64 }, { key: 2, row: 2 }]) ?? crash "internal: Core.expect: table"
		store = Core.store_of({}, { items: Core.table(start), window: Core.cell({ start: 0, count: 4 }), list: Core.cell(["a", "b"]), log: Core.cell([]) }.Core.Cells)
		cells = store.cells()
		row = || Core.element(
			"p",
			[],
			[
				Core.outbox(
					Core.on_post(|_| [post_ask(Keep)], Core.store_reaction(|item, _| [cells.log.update(|log| log.append(item))])),
					|box| Core.watch(Core.const(1.U64), |_| [post_ask(Keep)], box.on_result(|_, _| [10.U64, 20])),
				),
			],
		)
		button = |writes| Core.element("button", [Core.on("click", Core.store_handler(|_| writes))], [])
		view = Core.element(
			"main",
			[],
			[
				button([cells.window.set({ start: 0, count: 1 }), cells.list.set(["a"])]),
				button([cells.items.update(|t| t.remove(2))]),
				button([cells.items.update(|t| t.remove(2).insert(2, 3))]),
				match shows {
					View => Core.table_view(cells.items, { query: Core.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key }, window: cells.window.signal() }, |_, _| row())
					Each => Core.each(cells.list.signal().map(|list| Core.Rows.by_position(list)), |_| row())
				},
			],
		)
		(clean, _) = Core.take_cmds(Core.mount_store(32, store.initial(), view), [])
		last = steps.fold(
			clean,
			|page, step| match step {
				Leave => Core.event(page, 2, 0, "")
				Remove => Core.event(page, 3, 1, "")
				Replace => Core.event(page, 4, 2, "")
				Answer(id) => Core.result(page, id, ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] }))))
			},
		)
		(st, _) = Core.split(last)
		{ log: (cells.log.get)(st), skipped: Core.fx_stats(last).skipped, settled: Core.settled(last).is_ok() }
	}
	all = [Answer(2), Answer(3), Answer(4)]
	sent = { log: [10, 20], skipped: 0, settled: True }
	none = { log: [], skipped: 1, settled: True }
	[run_case(View, all), run_case(View, [Leave].concat(all)), run_case(Each, all), run_case(Each, [Leave].concat(all))] == [sent, sent, sent, sent]
		and [run_case(View, [Remove, Answer(2)]), run_case(View, [Leave, Replace, Answer(2)])] == [none, none]
		and run_case(View, [Leave, Answer(2), Answer(3), Remove, Answer(4)]) == { log: [10], skipped: 1, settled: True }
}

## The posts of two outboxes of the store are sent in the order of all of them.
## A post that a reaction makes goes out at the end of the turn of its answer. A reset takes nothing back, before or after the post.
expect {
	store = Core.store_of({}, { boxes: { early: Core.outbox_cell({}), late: Core.outbox_cell({}), count: Core.cell(0.U64) }.Core.Cells.with_reset(|boxes, reset| { boxes, reset }), log: Core.cell([]) }.Core.Cells)
	cells = store.cells()
	{ boxes, reset } = cells.boxes
	writes = [boxes.late.post(1.U64), boxes.early.post(2.U64), reset, boxes.late.post(3), boxes.count.update(|n| n + 1)]
	log = |item| cells.log.update(|all| all.append(item))
	view = Core.element(
		"main",
		[],
		[
			Core.element("button", [Core.on("click", Core.store_handler(|_| writes))], []),
		],
	)
	sends = [
		boxes.early.sent_by(Core.on_post(|_| [post_ask(Keep)], Core.store_reaction(|item, _| if (item == 2) [log(item), boxes.early.post(4), boxes.early.post(5)] else [log(item)]))),
		boxes.late.sent_by(Core.on_post(|_| [post_ask(Keep)], Core.store_reaction(|item, _| [log(item)]))),
	]
	answered = |page, id| Core.result(page, id, ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] }))))
	(clean, _) = Core.take_cmds(Core.mount_store(8, store.sending(sends).initial(), view), [])
	first = Core.event(clean, 2, 0, "")
	second = answered(first, 2)
	issued = [Core.fx_stats(first).issued, Core.fx_stats(second).issued]
	last = [1, 3, 4, 5].fold(second, answered)
	(st, _) = Core.split(last)
	pure = store.after(writes)
	later = pure.after([boxes.early.post(6)])
	issued == [3, 5] and (cells.log.get)(st) == [2, 1, 3, 4, 5] and Core.settled(last).is_ok() and (pure.posted(boxes.early), pure.posted(boxes.late), later.posted(boxes.early), later.posted(boxes.late)) == ([2], [1, 3], [6], [])
}

## A post that waits keeps the handles that it names, and not its payload, until
## the turn that sends it. The app may let go of the file meanwhile.
expect {
	ask = |handles| Core.make_ask(ServiceRequest(Services.request({ kind: 9, payload: [1, 2, 3], handles, policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }, local_refusal: None })), |_| Ok({}))
	served = |tx| serve_waiting(tx)
	held = |tx| tx.fx.life.waits.entries.values().map(
		|entry| match entry.held {
			WithHost({ request: ServiceRequest(sent), .. }) => {
				{ payload, handles, .. } = Services.request_data(sent)
				{ payload, tokens: handles.map(|handle| handle.token()) }
			}
			_ => { payload: [], tokens: [] }
		},
	)
	fresh = with_life(new_tx([]), |life| { ..life, max: 1 })
	(first, t1) = fx_admit_progress(fresh, [0], ask([]).sent(), { ticket: 0, progress_ms: 0, may_wait: True })
	(_, t2) = fx_admit_progress(t1, [0], ask([Services.from_box(Box.box(7.U64))]).sent(), { ticket: 0, progress_ms: 0, may_wait: True })
	(_, t3) = fx_admit_progress(t2, [0], ask([]).sent(), { ticket: 0, progress_ms: 0, may_wait: True })
	waiting = served(t3)
	(_, t4) = life_step(waiting, |life| FxCore.arrive(life, first, Final({ ends: True })))
	(held(waiting), held(served(t4))) == ([{ payload: [], tokens: [7] }, { payload: [], tokens: [] }], [{ payload: [], tokens: [] }])
}

## A post that finds no slot goes to the host once, waits, and is sent by its
## ticket when an answer frees a slot. Every post is answered, in order.
expect {
	seen = posting(Keep, 1, [Post, Post, Post, Answer(1), Answer(2), Answer(3)])
	request = |op, id| put_req([0, op], id, post_ask(Keep).sent(), 0)
	send = |ticket, id| put_u64(put_u64([0, 35], ticket), id)
	seen == {
		steps: [request(32, 1), request(34, 2), request(34, 3), send(2, 2), send(3, 3), []],
		log: [1, 2, 3],
		stats: { issued: 3, refused: 0, cancelled: 0, live: 0, waited: 2, dropped: 0, waiting: 0 },
		settled: True,
		kept: [],
	}
}

## When the part of the page that posted goes away, a kept request goes on
## waiting and is answered where a part remains.
expect {
	seen = posting(Keep, 1, [Post, Post, Restart, Answer(1), Answer(2)])
	seen.log == [1, 2] and seen.stats == { issued: 2, refused: 0, cancelled: 0, live: 0, waited: 1, dropped: 0, waiting: 0 } and seen.settled
}

## A request that isn't kept is dropped, and the host hears of it. The slot
## that the same turn frees goes to nobody.
expect {
	seen = posting(Cancel, 1, [Post, Post, Restart])
	bytes = seen.steps.last() ?? []
	seen.log == [] and seen.stats == { issued: 1, refused: 0, cancelled: 1, live: 0, waited: 1, dropped: 1, waiting: 0 } and seen.settled and Str.inspect(bytes).contains("14, 1, 0, 0, 0, 0, 0, 0, 0, 36, 2, 0, 0, 0, 0, 0, 0, 0")
}

## The first subscription over the limit is refused with a sentence that names
## its site, and later ones without.
expect {
	page = Core.element("main", [], (0.U64).until(4).map(|_| Core.watch(Core.const({}), |_| [test_ask(Subscription)], Core.ignore({}))).fold([], |all, one| all.append(one)))
	(taken, bytes) = Core.take_cmds(Core.mount_with(2, page), [])
	text = Str.from_utf8_lossy(bytes)
	stats = Core.fx_stats(taken)
	(stats.live, stats.refused) == (2, 2) and text.split_on("subscriptions open").len() == 2 and text.contains("The app has 2 subscriptions open")
}

## Composed progress handlers write the same local state in operand order and
## settle their store writes together, as exactly one counted progress turn.
expect {
	store = Core.store_of({}, Core.cell(0.U64))
	cell = store.cells()
	view = Core.state(
		1.U64,
		|local| Core.element(
			"main",
			[],
			[
				Core.text_s(Core.Signal.map2(local.signal(), cell.signal(), |value, shared| "${value.to_str()}/${shared.to_str()}")),
				Core.watch(
					Core.const({}),
					|_| [test_ask(OneShotWithProgress)],
					Core.ignore({}).with_progress({ every_ms: 300 }, local.on_progress(|value, _, _| value + 1))
						.also(Core.ignore({}).with_progress({ every_ms: 100 }, local.on_progress(|value, _, _| value * 2)))
						.also(Core.ignore({}).with_progress({ every_ms: 200 }, Core.store_progress(|_, transfer| [cell.set(transfer.done)]))),
				),
			],
		),
	)
	(before, mount) = Core.take_cmds(Core.mount_store(32, store.initial(), view), [])
	(after, commands) = Core.take_cmds(Core.progress(before, 1, { direction: Receiving, done: 9, total: Unknown }), [])
	{ interval: mount.sublist({ start: mount.len() - 12, len: 4 }), commands, writes: Core.work_counters(after).get(27), progress: Core.work_counters(after).get(47), delivered: Core.fx_stats(after).delivered, settled: Core.settled(after).is_ok() } == {
		interval: [100, 0, 0, 0],
		commands: [0, 12, 2, 0, 0, 0, 3, 0, 0, 0, '4', '/', '9'],
		writes: Ok(2),
		progress: Ok(1),
		delivered: 0,
		settled: True,
	}
}

## Typed timeouts distinguish a positive duration from the wire's zero sentinel.

## Mapping an ask preserves its request and transforms its typed answer.
expect {
	ask = test_ask(OneShot)
	Core.Ask.({ request, read }) = ask.map_ok(|_| 3.U64).map_err(Str.inspect).map(|answer| answer.map_ok(|length| length + 1))
	ok = ServiceResult(Services.result(Answered({ tag: 1, payload: [], handles: [] })))
	{ same: request == ask.sent(), answers: [read(ok), read(Refused)] } == { same: True, answers: [Ok(4), Err("Refused")] }
}

test_ask : [OneShot, Parts, Subscription, OneShotWithProgress] -> Core.Ask({}, [Refused])
test_ask = |delivery| Core.make_ask(
	ServiceRequest(Services.request({ kind: 1, payload: [], handles: [], policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery, exclusive: 0 }, local_refusal: None })),
	|result| match result {
		ServiceResult(_) => Ok({})
		Refused => Err(Refused)
		_ => crash "internal: Core.test_ask: the fixture received an unexpected result"
	},
)

## Diagnostic bounds preserve whole UTF-8 scalars and never exceed 64 bytes.
expect {
	{ ascii: bounded_element_hint(Str.repeat("x", 100)), paired: bounded_element_hint(Str.repeat("é", 40)), cut: bounded_element_hint("x${Str.repeat("é", 40)}") } == {
		ascii: Str.repeat("x", 64),
		paired: Str.repeat("é", 32),
		cut: "x${Str.repeat("é", 31)}",
	}
}

## Payload conversion reads the arriving environment before the target handler
## writes it, and preserves that handler's exact write set.
expect {
	handler : Core.HandlerOf({ count : U64 }, U64)
	handler = { run: |env, amount| ({ count: env.count + amount }, { ..Sig.one_layer(1), cells: 4 }) }
	reading : Core.Signal({ count : U64 }, U64)
	reading = { mask: Sig.bit(0), read: |env| env.count, sel: NoSel }
	mapped = handler.from_payload_by(reading, |before, text| before + (U64.from_str(text) ?? 0))
	(after, wrote) = (mapped.run)({ count: 10 }, "2")
	after.count == 22 and wrote.lo == 2 and wrote.cells == 4
}

## An interpolation without varying parts is the same no-read recipe as const.
expect {
	joined = Core.join_text([], "fixed")
	{ mask: joined.mask, selection: sel_mask(joined.sel), text: (joined.read)(0.U64) } == { mask: Sig.empty, selection: Sig.empty, text: "fixed" }
}

## One keyed selection survives beside a row key, which reads no layer but
## remains different for each row. Each part contributes its own text once.
expect {
	chosen : Core.Signal(Str, Str)
	chosen = { mask: Sig.empty, read: |key| key, sel: Sel(Sig.bit(3), no_selector({})) }
	key : Core.Signal(Str, Str)
	key = { mask: Sig.empty, read: |value| "key-${value}", sel: NoSel }
	joined = Core.join_text([{ prefix: "pick ", value: chosen }, { prefix: "/", value: key }], ".")
	{ mask: joined.mask, selection: sel_mask(joined.sel), text: (joined.read)("A") } == { mask: Sig.empty, selection: Sig.bit(3), text: "pick A/key-A." }
}

## A second selected part or another part's ordinary dependency folds the
## selection dependencies into the mask, matching Core.Signal.map2.
expect {
	selected : Core.Signal(U64, Str)
	selected = { mask: Sig.empty, read: |value| value.to_str(), sel: Sel(Sig.bit(3), no_selector({})) }
	other : Core.Signal(U64, Str)
	other = { mask: Sig.bit(1), read: |value| value.to_str(), sel: NoSel }
	two = Core.join_text([{ prefix: "", value: selected }, { prefix: "", value: selected }], "")
	mixed = Core.join_text([{ prefix: "", value: selected }, { prefix: "", value: other }], "")
	{ two_mask: two.mask, two_selection: sel_mask(two.sel), mixed_mask: mixed.mask, mixed_selection: sel_mask(mixed.sel), text: (mixed.read)(3) } == { two_mask: Sig.bit(3), two_selection: Sig.empty, mixed_mask: Sig.mask_or(Sig.bit(3), Sig.bit(1)), mixed_selection: Sig.empty, text: "33" }
}

## Resolve raw construction once, using finite inherited facts. Explicit
## expanded names already carry their identity and are never reclassified.
resolve_element : Web.Tag, Enclosing -> Web.Tag
resolve_element = |name, enclosing| match name.namespace() {
	Explicit(_) => name
	Inherit => {
		namespace = if (name.local() == "svg") Svg else enclosing.raw_namespace
		if namespace == Html {
			name.lowered().in_namespace({ namespace: Html }) ?? crash "internal: unprefixed HTML name"
		} else {
			# A colon in a raw name is local text, never a prefix (reference.md,
			# "Browser names and methods"). A name the foreign empty-node factory
			# cannot keep is left unresolved, and child_enclosing, which has the
			# site, refuses it as a contract error.
			name.in_namespace({ namespace: namespace }) ?? name
		}
	}
}

## Descendants inherit the raw API's SVG/foreignObject rule. Actual parent
## identity stays available separately for literal placement checks.
child_enclosing : Enclosing, Web.Tag -> Try(Enclosing, Refusal)
child_enclosing = |parent, name| {
	if name.namespace() == Inherit {
		refusal = match name.in_namespace({ namespace: parent.raw_namespace }) {
			Err(NotATag(note)) => note
			Ok(_) => crash "internal: construction requires a resolved name"
		}
		return Err({ fault: Contract, what: "raw <${name.text()}> cannot be created under <${parent.local}>: ${refusal}; write the name in lowercase starting with a letter, or qualify it with Web.Tag.in_namespace", then: "" })
	}
	construction = match ParsedHtml.RepairContext.child(
		parent.construction,
		construction_name({
			namespace: match name.namespace() {
				Explicit(value) => value
				Inherit => crash "internal: construction requires a resolved name"
			},
			prefix: name.prefix(),
			local: name.local(),
		}),
	) {
		Ok(context) => context
		Err(InvalidConstruction(error)) => return Err({ fault: Contract, what: "${construction_problem(error.problem)}", then: "" })
	}
	namespace = match name.namespace() {
		Explicit(value) => value
		Inherit => crash "internal: child context requires a resolved element"
	}
	Ok({ namespace, prefix: name.prefix(), local: name.local(), raw_namespace: if (namespace == Svg and name.local() != "foreignObject") Svg else Html, construction })
}

## Raw attributes follow HTML's ASCII name folding. Explicit qualification
## preserves parser-provided case, even when its namespace is None.
resolve_attribute : Web.AttrName, Web.Tag -> Web.AttrName
resolve_attribute = |name, element| {
	if name.is_qualified() {
		return name
	}
	read = if (element.namespace() == Explicit(Html)) name.lowered() else name
	read.in_namespace({ namespace: None }) ?? crash "internal: ordinary raw attribute name"
}

## Only ordinary unnamespaced attributes can claim a control's HTML names.
ordinary_attribute_is : Web.AttrName, Str -> Bool
ordinary_attribute_is = |name, expected| name.namespace() == None and name.prefix() == Unprefixed and name.local() == expected

## A compact namespace tag followed by an exact URI for extensions. URI
## identity, not a catalogue entry or prefix, identifies the namespace.
put_namespace : List(U8), Web.Namespace -> List(U8)
put_namespace = |bytes, namespace| match namespace {
	Html => bytes.append(0)
	Svg => bytes.append(1)
	MathML => bytes.append(2)
	None => bytes.append(3)
	Uri(value) => put_str(bytes.append(4), value)
}

## Element and attribute names share framing, not construction semantics.
## Empty prefix means no prefix; a local colon remains local data.
put_expanded_name : List(U8), Web.Namespace, Web.Prefix, Str -> List(U8)
put_expanded_name = |bytes, namespace, prefix, local| {
	placed = put_namespace(bytes, namespace)
	prefixed = match prefix {
		Unprefixed => put_u32(placed, 0)
		Prefix(value) => put_str(placed, value)
	}
	put_str(prefixed, local)
}

## The emitted element name is resolved before this boundary; no receiver
## chooses a namespace, prefix or case from an ancestor or tag spelling.
put_element_name : List(U8), Web.Tag -> List(U8)
put_element_name = |bytes, name| match name.namespace() {
	Explicit(namespace) => put_expanded_name(bytes, namespace, name.prefix(), name.local())
	Inherit => crash "internal: unresolved element reached the command stream"
}

## Attribute identity and exact case are likewise decided before encoding.
put_attribute_name : List(U8), Web.AttrName -> List(U8)
put_attribute_name = |bytes, name| put_expanded_name(bytes, name.namespace(), name.prefix(), name.local())

## Literal fragment requirements inspect one retained context, never a parent
## chain. A foreignObject's HTML child context does not admit SVG fragments.
check_parent : List([Svg]), Enclosing, List(U32) -> {}
check_parent = |allowed, enclosing, site| {
	if allowed.contains(Svg) and enclosing.raw_namespace == Svg {
		return {}
	}
	crash "contract: SVG markup fragment requires an SVG enclosing context at site ${show_path(site)}"
}

## A template retains each nested site's finite context once. The row mount
## supplies routing and lifetime arguments while this wrapper supplies facts.
mount_in_context : Mount(ctx), Enclosing -> Mount(ctx)
mount_in_context = |Mount(mount), enclosing| Mount(|env, args, tx| mount(env, { ..args, enclosing }, tx))

## Root identity decoding follows actual DOM facts, not factory-specific
## validate-and-extract restrictions. In particular xmlns and local colons can
## already exist without prefixes, including at an externally supplied root.
read_mount_root : List(U8) -> Try(Core.MountRoot, Str)
read_mount_root = |bytes| {
	code = bytes.first() ? |_| "missing namespace kind"
	(namespace, prefix_at) = match code {
		0 => (Html, 1)
		1 => (Svg, 1)
		2 => (MathML, 1)
		3 => (None, 1)
		4 => {
			(uri, next) = boot_str(bytes, 1)?
			if uri.is_empty() {
				return Err("explicit namespace URI is empty")
			}
			(Uri(uri), next)
		}
		_ => return Err("unknown namespace kind")
	}
	(prefix_text, local_at) = boot_str(bytes, prefix_at)?
	(local, end) = boot_str(bytes, local_at)?
	if end != bytes.len() {
		return Err("trailing root bytes")
	}
	_ = Web.Tag.from_str(local).map_err(|NotATag(message)| message)?
	prefix = if prefix_text.is_empty() {
		Unprefixed
	} else {
		if prefix_text.to_utf8().any(|unit| unit == ':' or unit == 0 or unit == '/' or unit == '>' or is_mount_space(unit)) {
			return Err("invalid namespace prefix")
		}
		if namespace == None {
			return Err("namespace prefix without namespace")
		}
		if prefix_text == "xml" and namespace_uri(namespace) != "http://www.w3.org/XML/1998/namespace" {
			return Err("xml prefix requires XML namespace")
		}
		if prefix_text == "xmlns" and namespace_uri(namespace) != "http://www.w3.org/2000/xmlns/" {
			return Err("xmlns prefix requires XMLNS namespace")
		}
		Prefix(prefix_text)
	}
	Ok({ namespace, prefix, local })
}

## ASCII whitespace is forbidden in a DOM prefix; other punctuation may occur.
is_mount_space : U8 -> Bool
is_mount_space = |unit| [9.U8, 10, 12, 13, 32].contains(unit)

## Namespace URI equality makes named and explicit URI representations aliases.
namespace_uri : Web.Namespace -> Str
namespace_uri = |namespace| match namespace {
	Html => "http://www.w3.org/1999/xhtml"
	Svg => "http://www.w3.org/2000/svg"
	MathML => "http://www.w3.org/1998/Math/MathML"
	None => ""
	Uri(value) => value
}

## Actual root identity is preserved; only raw child construction uses the
## legacy SVG/foreignObject rule. MathML does not become a raw tag inference.
enclosing_root : Core.MountRoot -> Enclosing
enclosing_root = |root| {
	namespace = match namespace_uri(root.namespace) {
		"http://www.w3.org/1999/xhtml" => Html
		"http://www.w3.org/2000/svg" => Svg
		"http://www.w3.org/1998/Math/MathML" => MathML
		"" => None
		other => Uri(other)
	}
	{ namespace, prefix: root.prefix, local: root.local, raw_namespace: if (namespace == Svg and root.local != "foreignObject") Svg else Html, construction: ParsedHtml.RepairContext.from_parent({ parent: construction_name(root) }) }
}

## A root section carries only engine mount facts and is independent of
## opaque platform sections.
expect {
	root = { namespace: Svg, prefix: Unprefixed, local: "svg" }
	adapter = put_section([], 1, put_str([], "/route"))
	Core.read_boot_raw(Core.write_mount_raw(adapter, root, Legacy)) == Ok({ root, startup: Legacy, adapter })
}

## Existing roots can contain identities which NS creation factories cannot
## reconstruct. Root decoding checks facts rather than imposing factory limits.
expect {
	roots = [{ namespace: Uri("urn:entry"), prefix: Unprefixed, local: "xmlns" }, { namespace: Svg, prefix: Unprefixed, local: "h:div" }]
	roots.all(|root| Core.read_boot_raw(Core.write_mount_raw([], root, Legacy)).map_ok(|value| value.root) == Ok(root))
}

## The raw namespace rule depends on measured root context. The fixed byte
## position is the ELEM namespace operand, independently asserted here.
expect {
	program = Core.driver(Core.program(|| Core.element("path", [], [])))
	roots = [{ namespace: Svg, prefix: Unprefixed, local: "svg" }, { namespace: Svg, prefix: Unprefixed, local: "foreignObject" }, { namespace: MathML, prefix: Unprefixed, local: "math" }]
	actual = roots.map(
		|root| {
			(state, commands, _) = (program.init)(Core.write_mount_raw([], root, Legacy))
			if Core.settled(state).is_err() {
				crash "internal: Core.expect: root-context program did not settle"
			}
			commands.get(14)
		},
	)
	actual == [Ok(1), Ok(0), Ok(0)]
}

## Reserved prefixes cannot misstate their namespace, while the local name
## xmlns without a prefix remains a valid existing custom-namespace root.
expect {
	invalid = { namespace: Uri("urn:entry"), prefix: Prefix("xmlns"), local: "entry" }
	valid = { namespace: Uri("urn:entry"), prefix: Unprefixed, local: "xmlns" }
	Core.read_boot_raw(Core.write_mount_raw([], invalid, Legacy)).is_err() and Core.read_boot_raw(Core.write_mount_raw([], valid, Legacy)).is_ok()
}

## Container intent is checked after namespace inheritance resolves. This is
## construction policy, never inferred by the browser from an element's tag.
checked_container : Web.Tag, [Children, TemplateContent] -> U8
checked_container = |name, container| {
	if container == Children {
		return 0
	}
	if container == TemplateContent and name.namespace() == Explicit(Html) and name.local() == "template" {
		return 1
	}
	crash "contract: template content requires an HTML template element"
}

## Ordinary and parsed template descriptions differ only by the decided child
## container operand; no second scope, route or emitted fragment node is added.
expect {
	view = || Core.element("template", [], [Core.text("inert")])
	ordinary = Core.driver(Core.program(view))
	parsed = Core.driver(Core.program(|| Core.template_content(view())))
	(raw_state, raw_commands, raw_work) = (ordinary.init)([])
	(parsed_state, parsed_commands, parsed_work) = (parsed.init)([])
	var $changed = 0.U64
	var $index = 0.U64
	while $index < raw_commands.len() {
		if raw_commands.get($index) != parsed_commands.get($index) {
			$changed = $changed + 1
		}
		$index = $index + 1
	}
	$changed == 1 and raw_commands.len() == parsed_commands.len() and raw_work == parsed_work and Core.settled(raw_state).is_ok() and Core.settled(parsed_state).is_ok()
}

## A colon in a raw SVG name stays local text with no prefix, as the reference
## says. A name SVG's empty-node factory cannot keep stays unresolved, which
## child_enclosing refuses with the construction site.
expect {
	svg = child_enclosing(root_enclosing, resolve_element(Web.Tag.from_str("svg")?, root_enclosing))?
	locals = ["xlink:x", "xml:foo", "xmlns:foo"].map(|text| resolve_element(Web.Tag.from_str(text) ?? crash "internal: Core.expect: test: raw name", svg))
	refused = [":foo", "Xlink:x", "_a:b"].map(|text| resolve_element(Web.Tag.from_str(text) ?? crash "internal: Core.expect: test: raw name", svg))
	locals.all(|name| name.namespace() == Explicit(Svg) and name.prefix() == Unprefixed and name.local().contains(":")) and refused.all(|name| name.namespace() == Inherit)
}

## Semantic control claims use the actual encoded attribute identity. Raw HTML
## names fold once; explicitly qualified and namespaced spellings remain exact.
expect {
	input = resolve_element(Web.Tag.from_str("input")?, root_enclosing)
	raw = Web.AttrName.from_str("VALUE")?
	exact = raw.in_namespace({ namespace: None })?
	namespaced = raw.in_namespace({ namespace: Uri("urn:attribute"), prefix: Prefix("a") })?
	ordinary_attribute_is(resolve_attribute(raw, input), "value") and !ordinary_attribute_is(resolve_attribute(exact, input), "value") and !ordinary_attribute_is(resolve_attribute(namespaced, input), "value")
}

## Case-preserved uppercase attributes are distinct from the lower-case names
## owned by controlled dialog state, including dynamic attribute declarations.
expect {
	open = Web.AttrName.from_str("OPEN")?.in_namespace({ namespace: None })?
	popover = Web.AttrName.from_str("PoPoVeR")?.in_namespace({ namespace: None })?
	close : HandlerOf(Root({}), Bool)
	close = { run: |env, _| (env, Sig.none) }
	program = Core.driver(Core.program(|| Core.controlled_dialog({ label: "Exact attributes", open: Core.const(False), on_close: close, modal: Modal, attrs: [Core.attr_named(open, ""), Core.attr_named_s(popover, Core.const("manual"))], children: [] })))
	(state, _, _) = (program.init)([])
	Core.settled(state).is_ok()
}

## Literal and ordinary construction share property claims only after explicit
## resolution. Exact uppercase and namespaced attributes are separate identities.
expect {
	element = resolve_element(Web.Tag.from_str("input")?, root_enclosing)
	raw = Web.AttrName.from_str("VALUE")?
	exact = raw.in_namespace({ namespace: None })?
	foreign = raw.in_namespace({ namespace: Uri("urn:attr"), prefix: Prefix("a") })?
	Core.attribute_claim(element, resolve_attribute(raw, element)) == Claimed("value") and Core.attribute_claim(element, exact) == Unclaimed and Core.attribute_claim(element, foreign) == Unclaimed
}

## Translate expanded identity without recovering a prefix from local text.
construction_name : { namespace : Web.Namespace, prefix : Web.Prefix, local : Str } -> Markup.Name
construction_name = |name| {
	uri = namespace_uri(name.namespace)
	{
		local: name.local,
		namespace: if (uri.is_empty()) NoNamespace else Uri(uri),
		prefix: match name.prefix {
			Unprefixed => Unprefixed
			Prefix(value) => Prefix(value)
		},
	}
}

## Keep the parser's rule and the shared wording; the boundary adds its site.
construction_advice : _ -> Str
construction_advice = |repair| MarkupAdvice.construction(
	repair.rule,
	{
		parent: "<${repair.parent.local}>",
		child: match repair.child {
			Element(name) => "<${name.local}>"
			Text => "text"
		},
	},
)

## Distinguish a proven parser repair from missing attribute evidence. Both
## remain contained construction diagnostics; neither guesses a legal case.
construction_problem : ParsedHtml.RepairProblem -> Str
construction_problem = |problem| match problem {
	Repair(detail) => construction_advice(detail)
	Unsupported({ parent, child, reason: AttributeDependentTableInput }) => MarkupAdvice.unsupported_table_input({ parent: "<${parent.local}>", child: "<${child.local}>" })
}

## Only restricted table text scans the new value. No earlier value is held.
check_construction_text : ParsedHtml.RepairContext, { value : Str, site : List(U32), placement : Str } -> {}
check_construction_text = |context, { value, site, placement }| match ParsedHtml.RepairContext.text(context, value) {
	Ok(_) => {}
	Err(InvalidConstruction(error)) => crash "contract: ${construction_problem(error.problem)}${placement} at site ${show_path(site)}"
}

## A text hole that reads something that can change (a layer, a cell, a
## row) can come to hold text, so in a context that admits no text (inside
## `<table>`, `<tbody>`, `<tr>`, ...) the hole itself is refused when it
## mounts, whatever it holds then: the rule follows the program's shape,
## not its data. The probe is one non-whitespace text; a constant hole
## keeps the value check of `checked_text_read`.
check_text_hole : ParsedHtml.RepairContext, { varies : Bool, site : List(U32), placement : Str } -> {}
check_text_hole = |context, { varies, site, placement }|
	if !varies {
		{}
	} else {
		match ParsedHtml.RepairContext.text(context, "x") {
			Ok(_) => {}
			Err(InvalidConstruction(error)) => crash "contract: ${construction_problem(error.problem)}; a text hole here can hold text, whatever it holds now${placement} at site ${show_path(site)}"
		}
	}

## Text holes retain finite enclosing facts beside their existing reader,
## never an element description or another copy of application storage.
checked_text_read : (ctx -> Str), { context : ParsedHtml.RepairContext, site : List(U32), placement : Str } -> (ctx -> Str)
checked_text_read = |read, facts| |environment| {
	value = read(environment)
	check_construction_text(facts.context, { value, site: facts.site, placement: facts.placement })
	value
}

## Expanded-name aliases reach the parser with one URI identity and exact
## local/prefix data. Construction never splits a colon-bearing local name.
expect {
	construction_name({ namespace: Uri("http://www.w3.org/1999/xhtml"), prefix: Prefix("h"), local: "DIV" }) == { namespace: Uri("http://www.w3.org/1999/xhtml"), prefix: Prefix("h"), local: "DIV" }
}

## Each sibling resumes the parent's bounded context. A nested paragraph
## restriction persists through a span, while a button scope ends it.
expect {
	paragraph = ParsedHtml.RepairContext.child(root_enclosing.construction, construction_name({ namespace: Html, prefix: Unprefixed, local: "p" }))?
	span = ParsedHtml.RepairContext.child(paragraph, construction_name({ namespace: Html, prefix: Unprefixed, local: "span" }))?
	button = ParsedHtml.RepairContext.child(paragraph, construction_name({ namespace: Html, prefix: Unprefixed, local: "button" }))?
	block = construction_name({ namespace: Html, prefix: Unprefixed, local: "div" })
	{
		nested: ParsedHtml.RepairContext.child(span, block).is_err(),
		outside: ParsedHtml.RepairContext.child(root_enclosing.construction, block).is_ok(),
		button_scope: ParsedHtml.RepairContext.child(button, block).is_ok(),
	} == { nested: True, outside: True, button_scope: True }
}

## Restricted table text accepts HTML whitespace only, including the empty
## anchor; a nonbreaking space is content which the parser would relocate.
expect {
	table = ParsedHtml.RepairContext.from_parent({ parent: construction_name({ namespace: Html, prefix: Unprefixed, local: "table" }) })
	{
		empty: ParsedHtml.RepairContext.text(table, "").is_ok(),
		space: ParsedHtml.RepairContext.text(table, " \t\r\n").is_ok(),
		content: ParsedHtml.RepairContext.text(table, "row").is_err(),
		nbsp: ParsedHtml.RepairContext.text(table, "\u(00A0)").is_err(),
	} == { empty: True, space: True, content: True, nbsp: True }
}

## Real mounting accepts sibling paragraphs, parser-defined table delegation
## and unknown raw names without adding an authoring-vocabulary restriction.
expect {
	view = Core.element(
		"main",
		[],
		[
			Core.element("p", [], [Core.element("span", [], [Core.text("one")])]),
			Core.element("div", [], [Core.text("sibling")]),
			Core.element("table", [], [Core.element("tbody", [], [Core.element("tr", [], [Core.element("td", [], [Core.text("cell")])])]), Core.element("script", [], [Core.text("let answer = 42;")]), Core.template_content(Core.element("template", [], [Core.element("p", [], [Core.text("inert")])]))]),
			Core.element("raw-unknown", [], [Core.text("available")]),
		],
	)
	Core.settled(Core.mount(view)).is_ok()
}

## A text hole directly in a table that can change is refused when it is
## constructed, whatever it holds: only whitespace there now (a row's
## item) is no promise about later (the construction-text-hole and
## construction-row-text-hole fixtures pin the refusal while compiling). A
## constant whitespace hole there is legal and settles like any other.
expect {
	view = Core.state(
		False,
		|changed| Core.element(
			"main",
			[],
			[
				Core.element("button", [Core.on("click", changed.update(|value| !value))], []),
				Core.element("table", [], [Core.text_s(Core.const(" "))]),
			],
		),
	)
	(before, _) = Core.take_cmds(Core.mount(view), [])
	after = Core.event(before, 2, 0, "")
	Core.settled(after).is_ok()
}

## A deferred branch keeps the context at its site; a legal table section
## can mount after an earlier empty branch and preserve the settled guard.
expect {
	view = Core.state(
		False,
		|shown| Core.element(
			"main",
			[],
			[
				Core.element("button", [Core.on("click", shown.update(|value| !value))], []),
				Core.element("table", [], [Core.when(shown.signal(), || Core.element("tbody", [], [Core.element("tr", [], [Core.element("td", [], [Core.text("later")])])]), || Core.text(""))]),
			],
		),
	)
	(before, _) = Core.take_cmds(Core.mount(view), [])
	Core.settled(Core.event(before, 2, 0, "")).is_ok()
}

## An effect-only site emits no child node, so placing it in a void element
## does not trigger the rule for anchors or authored text children.
expect Core.settled(Core.mount(Core.element("input", [], [Core.guard_leave(Core.const(False))]))).is_ok()

## The parser's total boundary seed preserves raw and explicitly qualified
## identities independently from source-authoring canonicalization.
expect {
	roots : List(Core.MountRoot)
	roots = [
		{ namespace: None, prefix: Unprefixed, local: "mount" },
		{ namespace: Uri("urn:mount"), prefix: Prefix("m"), local: "mount" },
		{ namespace: Html, prefix: Prefix("h"), local: "DIV" },
		{ namespace: Html, prefix: Unprefixed, local: "template" },
		{ namespace: Svg, prefix: Unprefixed, local: "h:div" },
	]
	roots.all(|root| ParsedHtml.RepairContext.child(enclosing_root(root).construction, construction_name({ namespace: Html, prefix: Unprefixed, local: "raw-unknown" })).is_ok())
}

## Unsupported attribute-dependent table inputs stay distinct from a proven
## repair. The ordinary constructor boundary adds its path to this wording.
expect {
	parent = construction_name({ namespace: Html, prefix: Unprefixed, local: "table" })
	child = construction_name({ namespace: Html, prefix: Unprefixed, local: "input" })
	construction_problem(Unsupported({ parent, child, reason: AttributeDependentTableInput })) == "<input> inside <table>: attribute-dependent table input is outside the name-only construction check"
}

## Raw HTML math and explicit HTML below SVG remain ordinary live DOM
## construction; no parser policy silently supplies another namespace.
expect {
	svg = Web.Tag.from_str("g")?.in_namespace({ namespace: Svg })?
	html = Web.Tag.from_str("div")?.in_namespace({ namespace: Html, prefix: Prefix("h") })?
	view = Core.element("main", [], [Core.element("math", [], [Core.text("raw HTML")]), Core.element_named(svg, [], [Core.element_named(html, [], [Core.text("explicit HTML")])])])
	Core.settled(Core.mount(view)).is_ok()
}

click_kind : Core.Kind(Core.Click)
click_kind = {
	code: 10,
	decode: |payload, site| match payload {
		Ev(bytes) => read_click(bytes) ?? crash "contract: malformed click payload at site ${show_path(site)}"
		_ => crash "contract: malformed click payload at site ${show_path(site)}"
	},
}

## Click strings are strict UTF-8 and all fields consume their exact framing.
read_click : List(U8) -> Try(Core.Click, [InvalidClick])
read_click = |bytes| {
	flags = bytes.first() ? |_| InvalidClick
	if flags > 15 {
		return Err(InvalidClick)
	}
	link = match bytes.get(1) ? |_| InvalidClick {
		0 if bytes.len() == 2 => NoLink
		1 => {
			(href, after_href) = boot_str(bytes, 2) ? |_| InvalidClick
			(target, after_target) = boot_str(bytes, after_href) ? |_| InvalidClick
			download = bytes.get(after_target) ? |_| InvalidClick
			if download > 1 or after_target + 1 != bytes.len() {
				return Err(InvalidClick)
			}
			Link({ href, target, download: download == 1 })
		}
		_ => return Err(InvalidClick)
	}
	Ok({ ctrl: flags.bitwise_and(1) != 0, alt: flags.bitwise_and(2) != 0, shift: flags.bitwise_and(4) != 0, meta: flags.bitwise_and(8) != 0, link })
}

## Typed clicks preserve authored facts and reject malformed flags and framing.
expect {
	plain = read_click([15, 0])?
	control = read_click([1, 0])?
	linked = read_click(put_str(put_str([0, 1], "../a"), "_blank").append(1))?
	plain == { ctrl: True, alt: True, shift: True, meta: True, link: NoLink } and
		control == { ctrl: True, alt: False, shift: False, meta: False, link: NoLink } and
			linked.link == Link({ href: "../a", target: "_blank", download: True }) and
				[[], [0], [16, 0], [0, 2], [0, 0, 0], [0, 1], put_str(put_str([0, 1], ""), "").append(2), put_str(put_str([0, 1], ""), "").concat([0, 0])].all(|bytes| read_click(bytes).is_err())
}

## Validate private startup boot framing before entry indexing or construction.
read_startup_boot : List(U8) -> Try(Core.StartupBoot, Str)
read_startup_boot = |bytes| match bytes {
	[0] => Ok(Legacy)
	[1, mode, ..] if mode <= 1 => {
		entry = boot_u32(bytes, 2)?
		if entry != 0xffffffff {
			boot_end(bytes, 6)?
			return Ok(Fixed({ mode, entry }))
		}
		if mode != 0 {
			return Err("binding requires a concrete entry")
		}
		(pathname, end) = boot_str(bytes, 6)?
		boot_end(bytes, end)?
		if !pathname.starts_with("/") or pathname.contains("?") or pathname.contains("#") {
			return Err("fresh entry selection needs a pathname without a query or fragment")
		}
		Ok(FreshPath(pathname))
	}
	_ => Err("invalid profile, mode, length or trailing bytes")
}

Declaration : { section : U8, bytes : List(U8) }

## The order of attachment does not alter the declarations a host reads.
encode_declarations : List(Declaration) -> List(U8)
encode_declarations = |sections| sections
	.sort_with(|left, right| if (left.section < right.section) Before else if (left.section > right.section) After else Same)
	.fold([], |bytes, section| put_section(bytes, section.section, section.bytes))

## Only paths, root and fallback cross as declarations. No route value
## is serialized. The root and path byte budgets bound this metadata section.
startup_declaration : Core.StartupProfile -> List(U8)
startup_declaration = |profile| match profile {
	Legacy => [0]
	Deterministic({ paths, root, fallback }) => {
		root_bytes = put_expanded_name([], root.namespace, root.prefix, root.local)
		if root_bytes.len() > 65536 {
			crash "resource_limit: declared startup mount identity exceeds 65536 bytes"
		}
		out = paths.fold(put_u32([1].concat(root_bytes), paths.len().to_u32_wrap()), put_str)
		put_u32(
			out,
			match fallback {
				None => 0xffffffff
				Some(index) => index
			},
		)
	}
}

## Cold construction publishes its frame before any queued Self reaction.
## A quiet acknowledgement is still a complete framed protocol batch.
expect {
	entry = EntryRoutes.make({}, [{ path: EntryRoutes.Path.from_str("/")?, route: "home" }])
	program = Core.driver(Core.program_startup({}, entry, |_| Core.no_store, |_| Core.text("cold")))
	(mounted, cold, _) = (program.init)([])
	(_, ack, _) = (program.event)(mounted, [], [], fx_node, 0, [254])
	cold == [0, 28, 0, 0, 0, 0, 0].concat(put_str(put_u32(put_u32(put_u32([10], 1), 0), 0), "cold")).append(29) and ack == [0, 30]
}

## One task replaces one FIFO owner; nested bodies become eligible only
## after their parent mounts. A cancelled old generation cannot activate it.
expect {
	inner = || Core.placeholder(Core.const(True), Core.text("inner waiting"), || Core.text("inner active"))
	first = Core.placeholder(Core.const(True), Core.text("first waiting"), inner)
	second = Core.placeholder(Core.const(True), Core.text("second waiting"), || Core.text("second active"))
	mounted = Core.mount_store(0, Core.no_store, Fragment([first, second]))
	g1 = match Core.startup_opportunity(mounted) {
		Some(value) => value
		None => crash "internal: Core.expect: expected initial task"
	}
	(a1, _) = Core.take_cmds(mounted, [])
	a2 = Core.opportunity(a1, g1)
	q2 = (tx_of(a2)).fx.startup
	g2 = match Core.startup_opportunity(a2) {
		Some(value) => value
		None => crash "internal: Core.expect: expected next task"
	}
	# first's nested site appends behind the second existing owner.
	owner2 = q2.ready.get(q2.head)?
	g2_before = Core.work_counters(a2).get(55)?
	a3 = Core.opportunity(a2, g1)
	g3_before = Core.work_counters(a3).get(55)?
	(a4, _) = Core.take_cmds(a3, [])
	a5 = Core.opportunity(a4, g2)
	q5 = (tx_of(a5)).fx.startup
	{ first_left: q2.ready.len(), second_path: owner2.path, nested_left: q5.ready.len(), delivered: g2_before, after_stale: g3_before, stale: Core.work_counters(a5).get(56)?, settled: Core.settled(a5).is_ok() } == {
		first_left: 2,
		second_path: [1],
		nested_left: 1,
		delivered: 1,
		after_stale: 1,
		stale: 1,
		settled: True,
	}
}

## Cold admission uses expanded identities; foreign same-local attributes and
## SVG hyphenated names remain ordinary. Row plans carry the same early refusal.
expect {
	resolve = |text| resolve_element(Web.Tag.from_str(text) ?? crash "internal: Core.expect: test tag", root_enclosing)
	plain = cold_element_problem(resolve("div"), []).is_empty()
	custom = !cold_element_problem(resolve("x-control"), []).is_empty()
	selected = !cold_element_problem(resolve("selectedcontent"), []).is_empty()
	script = !cold_element_problem(resolve("script"), []).is_empty()
	inline = !cold_element_problem(resolve("div"), [Core.attr("onclick", "x()")]).is_empty()
	shadow = !cold_element_problem(resolve("template"), [Core.attr("shadowrootmode", "open")]).is_empty()
	details = !cold_element_problem(resolve("details"), [Core.attr("name", "group")]).is_empty()
	foreign_name = Web.AttrName.from_str("onclick")?.in_namespace({ namespace: Uri("urn:app") })?
	foreign_ok = cold_element_problem(resolve("div"), [Core.attr_named(foreign_name, "data")]).is_empty()
	row = compile(Core.element("selectedcontent", [], []), 1, [], "an each", root_enclosing)
	{ plain, custom, selected, script, inline, shadow, details, foreign_ok, template_refusal: !row.adoption_problem.is_empty() } == { plain: True, custom: True, selected: True, script: True, inline: True, shadow: True, details: True, foreign_ok: True, template_refusal: True }
}

## Closed service command bytes and monotonic generations are checked against
## independent golden bytes, separately from runtime's opcode role binding.
expect {
	armed = ready_arm(ready_append(new_tx([]), 7, [3]))
	cancelled = ready_arm(ready_remove(armed, 7))
	rearmed = ready_arm(ready_append(cancelled, 8, [4]))
	armed.cmds == [0, 31, 1, 1, 0, 0, 0, 0, 0, 0, 0] and
		cancelled.cmds == armed.cmds.concat([31, 0, 1, 0, 0, 0, 0, 0, 0, 0]) and
			rearmed.cmds == cancelled.cmds.concat([31, 1, 2, 0, 0, 0, 0, 0, 0, 0]) and
				work_get(rearmed.work, 52) == 3 and work_get(rearmed.work, 53) == 2 and work_get(rearmed.work, 54) == 1
}

## Initial attribute identity uses URI and local name, including HTML folding;
## two prefixes do not create two writers. Other namespaces remain distinct.
expect {
	tag = resolve_element(Web.Tag.from_str("div")?, root_enclosing)
	folded = initial_attribute_problem(tag, [Core.attr("DATA-X", "one"), Core.attr_s("data-x", Core.const("two"))])
	name = Web.AttrName.from_str("same")?
	left = name.in_namespace({ namespace: Uri("urn:app"), prefix: Prefix("a") })?
	right = name.in_namespace({ namespace: Uri("urn:app"), prefix: Prefix("b") })?
	other = name.in_namespace({ namespace: Uri("urn:other"), prefix: Prefix("b") })?
	aliases = initial_attribute_problem(tag, [Core.attr_named(left, "one"), Core.attr_named(right, "two")])
	distinct = initial_attribute_problem(tag, [Core.attr_named(left, "one"), Core.attr_named(other, "two")])
	plan = compile(Core.element("div", [Core.attr("data-x", "one"), Core.attr("data-x", "two")], []), 1, [], "an each", root_enclosing)
	!folded.is_empty() and !aliases.is_empty() and distinct.is_empty() and !plan.initial_problem.is_empty()
}

## Boot starts with one Initial occurrence when requested. Ordinary turns have
## no phase to advance, and a second Initial or an invalid byte is rejected.
expect {
	actual = {
		initial: Core.ingress_phase(Receives(AwaitingInitial), 0),
		premature: Core.ingress_phase(Receives(AwaitingInitial), 1),
		repeated: Core.ingress_phase(Receives(InitialReceived), 0),
		optional: Core.ingress_phase(Receives(LaterOnly), 0),
		first_later: Core.ingress_phase(Receives(LaterOnly), 1),
		following: Core.ingress_phase(Receives(InitialReceived), 1),
		unknown: Core.ingress_phase(Receives(InitialReceived), 255),
	}
	actual == {
		initial: Ok({ phase: Initial, next: InitialReceived }),
		premature: Err("Later before Initial"),
		repeated: Err("duplicate Initial"),
		optional: Err("unexpected Initial"),
		first_later: Ok({ phase: Later, next: LaterOnly }),
		following: Ok({ phase: Later, next: InitialReceived }),
		unknown: Err("unknown phase byte"),
	}
}

## A fresh pathname is self-contained and an annotated entry is still exactly
## its concrete index. Old, truncated and extra operands are not accepted.
expect {
	prefix = put_u32([1, 0], 0xffffffff)
	fresh = put_str(prefix, "/tasks")
	bound = put_u32([1, 1], 2)
	read_startup_boot(fresh) == Ok(FreshPath("/tasks")) and
		read_startup_boot(bound) == Ok(Fixed({ mode: 1, entry: 2 })) and
			[prefix, fresh.drop_last(1), fresh.append(0), put_str(prefix, "/tasks?q=live"), put_str(put_u32([1, 1], 0xffffffff), "/tasks")].all(|record| read_startup_boot(record).is_err())
}

## Attachment order does not affect transport order. Shared valid entry paths
## are legal, and duplicate, reserved, oversized and missing references fail
## before a program can hold them.
expect {
	path = EntryRoutes.Path.from_str("/open")?
	absent = EntryRoutes.Path.from_str("/absent")?
	profile = Deterministic({ paths: ["/open"], fallback: None, root: Core.default_mount_root })
	attached = [{ section: 15, bytes: [5] }]
	valid = { section: 16, bytes: [6], entries: [path, path] }
	checks = [
		Core.check_declaration(profile, attached, valid),
		Core.check_declaration(profile, attached, { ..valid, section: 13 }),
		Core.check_declaration(profile, attached, { ..valid, section: 14 }),
		Core.check_declaration(profile, attached, { ..valid, section: 15 }),
		Core.check_declaration(profile, attached, { ..valid, bytes: List.repeat(0, 65_537) }),
		Core.check_declaration(profile, attached, { ..valid, entries: [absent] }),
	]
	actual = checks.map(|checked| checked.is_ok())
	actual == [True, False, False, False, False, False] and
		encode_declarations([{ section: 16, bytes: [6] }, { section: 1, bytes: [] }].concat(attached)) ==
			put_section(put_section(put_section([], 1, []), 15, [5]), 16, [6])
}

## The engine cares only about structural framing and its own sections. An
## adapter receives unknown bodies either side unchanged, including empty
## bodies and bytes that would be invalid text in the platform's codec.
expect {
	before = put_section([], 4, [])
	tail = put_section([], 15, [255, 127, 0])
	root = put_expanded_name([], Html, Unprefixed, "div")
	core = put_section(put_section([], 13, root), 14, [0])
	mixed = before.concat(core).concat(tail)
	actual = {
		valid: Core.read_boot_raw(mixed)?,
		core: Core.read_boot_raw(core)?,
		bad: [before, mixed.drop_last(1), before.concat(core).concat(before)].all(|bytes| Core.read_boot_raw(bytes).is_err()),
	}
	actual == {
		valid: { adapter: before.concat(tail), root: Core.default_mount_root, startup: Legacy },
		core: { adapter: [], root: Core.default_mount_root, startup: Legacy },
		bad: True,
	}
}

## An ordinary click may settle between bootstrap acknowledgement and Initial.
## Root occurrences then update the same cell in order and count as full turns.
expect {
	store = Core.store_of({}, Core.cell(0.U64))
	cell = store.cells()
	entries = EntryRoutes.make({}, [{ path: EntryRoutes.Path.from_str("/")?, route: {} }])
	view = |_| Core.element("button", [Core.on("click", Core.store_handler(|_| [cell.update(|value| value + 1)]))], [Core.text_s(cell.signal().map(|value| value.to_str()))])
	plain = Core.program_startup_raw({}, entries, { check: |_| {}, start: |_| store.initial(), view })
	receiver = {
		expect_initial: True,
		decode: |phase, record, handles| match (phase, record, handles) {
			(Initial, [increment], []) | (Later, [increment], []) => Ok(increment.to_u64())
			_ => Err("one byte and no handles required")
		},
		handler: Core.store_handler(|increment| [cell.update(|value| value + increment)]),
	}
	driver = Core.driver(Core.with_root_ingress(plain, receiver))
	(cold, _, _) = (driver.init)([])
	(committed, _, _) = (driver.event)(cold, [], [], fx_node, 0, [254])
	(clicked, _, _) = (driver.event)(committed, [], [], 1, 0, [])
	(first, _, _) = (driver.ingress)(clicked, [], [], 0, [5], [])
	(later, _, _) = (driver.ingress)(first, [], [], 1, [7], [])
	{ value: (cell.get)(Core.split(later).0), turns: Core.work_counters(later).get(w_turns)?, dirty: Core.work_counters(later).get(w_dirty_roots)?, settled: Core.settled(later).is_ok() } == { value: 13, turns: 3, dirty: 3, settled: True }
}

## Platform mount limits are consulted before the cap. An ask's local
## refusal takes priority and neither outcome emits command bytes.
expect {
	policy = { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }
	fixture = Core.program_raw(
		{ max_inflight: 0 },
		|_| {
			plan = |_| [None, Refused([9])].map(
				|local_refusal|
					Core.make_ask(
						ServiceRequest(Services.request({ kind: 900, payload: [1, 2], handles: [], policy, local_refusal })),
						|raw| match raw {
							ServiceResult(answer) => match Services.outcome(answer) {
								LocalRefused(reason) => {
									expected = match local_refusal {
										Refused(bytes) => bytes
										None => [7]
									}
									if reason != expected {
										crash "internal: Core.expect: bad test service refusal"
									}
									Ok({})
								}
								_ => crash "internal: Core.expect: expected local service refusal"
							}
							_ => crash "internal: Core.expect: admission cap ran before the platform budget"
						},
					),
			)
			{ start: Core.no_store, view: Core.watch(Core.const({}), plan, Core.ignore({})) }
		},
	)
	budgeted = Core.with_service_budget(
		fixture,
		|adapter| {
			if adapter != put_section([], 200, [1]) {
				crash "internal: Core.expect: test service budget did not receive opaque platform boot bytes"
			}
			|{ kind, payload }| if (kind == 900 and payload.len() > 1) Refused([7]) else None
		},
	)
	root_record = put_expanded_name([], Html, Unprefixed, "div")
	boot = put_section(put_section(put_section([], 13, root_record), 14, [0]), 200, [1])
	(mounted, commands, _) = (Core.driver(budgeted).init)(boot)
	counters = Core.fx_stats(mounted)
	{ commands, issued: counters.issued, refused: counters.refused, delivered: counters.delivered, settled: Core.settled(mounted).is_ok() } ==
		{ commands: [], issued: 0, refused: 2, delivered: 2, settled: True }
}

## Private test asker for non-final service frame `expect` tests.
TestFrameAsker := [Live].{
	request : TestFrameAsker, Str -> Core.Request
	request = |_, input| ServiceRequest(
		Services.request({
			kind: 400,
			payload: input.to_utf8(),
			handles: [],
			policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShotWithProgress, exclusive: 0 },
			local_refusal: None,
		}),
	)

	result : TestFrameAsker, Core.Result -> Try(Str, Str)
	result = |_, raw| match raw {
		ServiceResult(answer) => match Services.outcome(answer) {
			Answered({ tag: 1, payload, handles: [] }) => Ok(Str.from_utf8(payload) ?? "bad-utf8")
			Answered({ tag: 2, payload, handles: [] }) => Err(Str.from_utf8(payload) ?? "bad-utf8")
			Refused => Err("refused")
			_ => crash "internal: TestFrameAsker.result: test frame asker received unexpected service outcome"
		}
		Refused => Err("refused")
		_ => crash "internal: TestFrameAsker.result: test frame asker received unrelated result"
	}
}

test_envelope : { kind : [Final, NonFinal], tag : U16, payload : List(U8), handles : U32 } -> List(U8)
test_envelope = |{ kind, tag, payload, handles }| {
	final_byte = match kind {
		Final => 1
		NonFinal => 0
	}
	head = [32, final_byte, tag.to_u8_wrap(), tag.shr_wrap(8).to_u8_wrap()]
	put_u32(put_u32(head, handles), payload.len().to_u32_wrap()).concat(payload)
}

## A resource over a platform-chosen layer folds two non-final service frames
## and one final frame in order, keeping the request live on non-final frames
## and retiring it on the final frame.
expect {
	show_layer = |layer| {
		req = match layer.request {
			Idle => "idle"
			Waiting(code) => "wait:${code.to_str()}"
			Running => "run"
		}
		ans = match layer.answer {
			Unanswered => "none"
			Answered(text) => "ok:${text}"
			Failed(err) => "err:${err}"
		}
		"${req}|${ans}"
	}
	fold_update = |layer, _input, frame| match frame {
		{ tag: 10, payload: [code], handles: [] } => { ..layer, request: Waiting(code) }
		{ tag: 11, payload: [], handles: [] } => { ..layer, request: Running }
		_ => crash "internal: Core.expect: unexpected update frame"
	}
	settle_answer = |_, _, res| match res {
		Ok(text) => { request: Idle, answer: Answered(text) }
		Err(err) => { request: Idle, answer: Failed(err) }
	}
	cfg = Core.follow_with(
		TestFrameAsker.Live,
		{
			init: { request: Idle, answer: Unanswered },
			pending: |layer, _| { ..layer, request: Waiting(0.U8) },
			update: fold_update,
			every_ms: 1,
			resolve: settle_answer,
		},
	)
	view = Core.resource_with_updates(Core.const("job-1"), cfg, |layer| Core.text_s(layer.map(show_layer)))
	(m0, mount_cmds) = Core.take_cmds(Core.mount(view), [])
	# Sampling interval below 16 ms is clamped to 16 ms on the emitted FX command.
	fx_header = put_u32(put_u16(put_u64([32], 1), 400), 16)
	(s1, c1) = Core.take_cmds(Core.receive_service(m0, 1, test_envelope({ kind: NonFinal, tag: 10, payload: [2], handles: 0 })), [])
	(s2, c2) = Core.take_cmds(Core.receive_service(s1, 1, test_envelope({ kind: NonFinal, tag: 11, payload: [], handles: 0 })), [])
	(s3, c3) = Core.take_cmds(Core.receive_service(s2, 1, test_envelope({ kind: Final, tag: 1, payload: "done".to_utf8(), handles: 0 })), [])
	stats = Core.fx_stats(s3)
	text_cmd = |text| put_str(put_u32([0, 12], 1), text)
	{
		clamped: mount_cmds.sublist({ start: 1, len: fx_header.len() }) == fx_header,
		live_after_u1: Core.fx_live(s1),
		live_after_u2: Core.fx_live(s2),
		live_after_final: Core.fx_live(s3),
		c1_ok: c1 == text_cmd("wait:2|none"),
		c2_ok: c2 == text_cmd("run|none"),
		c3_ok: c3 == text_cmd("idle|ok:done"),
		progress: Core.work_counters(s3).get(47),
		delivered: stats.delivered,
		settled: Core.settled(m0).is_ok() and Core.settled(s1).is_ok() and Core.settled(s2).is_ok() and Core.settled(s3).is_ok(),
	} == {
		clamped: True,
		live_after_u1: [1],
		live_after_u2: [1],
		live_after_final: [],
		c1_ok: True,
		c2_ok: True,
		c3_ok: True,
		progress: Ok(2),
		delivered: 1,
		settled: True,
	}
}

## While a newer request is Waiting or Running, the layer preserves the previous
## answer; updates for a superseded request are discarded as stale.
expect {
	show_layer = |layer| {
		req = match layer.request {
			Idle => "idle"
			Waiting(code) => "wait:${code.to_str()}"
			Running => "run"
		}
		ans = match layer.answer {
			Unanswered => "none"
			Answered(text) => "ok:${text}"
			Failed(err) => "err:${err}"
		}
		"${req}|${ans}"
	}
	cfg = Core.follow_with(
		TestFrameAsker.Live,
		{
			init: { request: Idle, answer: Unanswered },
			pending: |layer, _| { ..layer, request: Waiting(0.U8) },
			update: |layer, _, frame| match frame {
				{ tag: 10, payload: [code], handles: [] } => { ..layer, request: Waiting(code) }
				{ tag: 11, payload: [], handles: [] } => { ..layer, request: Running }
				_ => layer
			},
			resolve: |_, _, res| match res {
				Ok(text) => { request: Idle, answer: Answered(text) }
				Err(err) => { request: Idle, answer: Failed(err) }
			},
		},
	)
	view = Core.state(
		"a",
		|input| Core.element(
			"main",
			[],
			[
				Core.element("button", [Core.on("click", input.set_value(|_, next| next))], []),
				Core.resource_with_updates(input.signal(), cfg, |layer| Core.text_s(layer.map(show_layer))),
			],
		),
	)
	(m0, _) = Core.take_cmds(Core.mount(view), [])
	(a1, _) = Core.take_cmds(Core.receive_service(m0, 1, test_envelope({ kind: Final, tag: 1, payload: "first".to_utf8(), handles: 0 })), [])
	# Start second request ("b"): previous answer ("first") stays while Waiting and Running.
	(b0, cb0) = Core.take_cmds(Core.event(a1, 2, 0, "b"), [])
	(b1, cb1) = Core.take_cmds(Core.receive_service(b0, 2, test_envelope({ kind: NonFinal, tag: 10, payload: [3], handles: 0 })), [])
	(b2, cb2) = Core.take_cmds(Core.receive_service(b1, 2, test_envelope({ kind: NonFinal, tag: 11, payload: [], handles: 0 })), [])
	# Supersede request 2 with request 3 ("c").
	(c0, cc0) = Core.take_cmds(Core.event(b2, 2, 0, "c"), [])
	# Late update for superseded request 2 is discarded as stale and emits nothing.
	(stale_u, c_stale) = Core.take_cmds(Core.receive_service(c0, 2, test_envelope({ kind: NonFinal, tag: 10, payload: [9], handles: 0 })), [])
	# Duplicate equal update on live request 3 prunes with zero commands.
	(eq_u, c_eq) = Core.take_cmds(Core.receive_service(stale_u, 3, test_envelope({ kind: NonFinal, tag: 10, payload: [0], handles: 0 })), [])
	(done, c_done) = Core.take_cmds(Core.receive_service(eq_u, 3, test_envelope({ kind: Final, tag: 1, payload: "third".to_utf8(), handles: 0 })), [])
	text_cmd = |text| put_str(put_u32([0, 12], 3), text)
	text_in = |cmds, text| {
		needle = put_str(put_u32([12], 3), text)
		cmds.drop_first(cmds.len() - needle.len()) == needle
	}
	stats = Core.fx_stats(done)
	{
		b0_ok: text_in(cb0, "wait:0|ok:first"),
		b1_ok: cb1 == text_cmd("wait:3|ok:first"),
		b2_ok: cb2 == text_cmd("run|ok:first"),
		c0_ok: text_in(cc0, "wait:0|ok:first"),
		stale_empty: c_stale == [],
		eq_pruned: c_eq == [],
		done_ok: c_done == text_cmd("idle|ok:third"),
		stale: stats.stale,
		cancelled: stats.cancelled,
		delivered: stats.delivered,
		settled: Core.settled(b2).is_ok() and Core.settled(stale_u).is_ok() and Core.settled(done).is_ok(),
	} == {
		b0_ok: True,
		b1_ok: True,
		b2_ok: True,
		c0_ok: True,
		stale_empty: True,
		eq_pruned: True,
		done_ok: True,
		stale: 1,
		cancelled: 1,
		delivered: 2,
		settled: True,
	}
}

## gather_with folds non-final frames per job into a platform-chosen per-job
## state in input order, retains the previous gathered answer during a newer
## question, and discards updates for superseded jobs.
expect {
	show_job = |job| match job {
		Waiting(code) => "W${code.to_str()}"
		Running => "R"
		Answered(text) => "A:${text}"
		Failed(err) => "F:${err}"
	}
	show_gathered = |g| {
		jobs = Str.join_with(g.jobs.map(show_job), ",")
		req = if (g.all.request == Idle) "idle" else "pending"
		ans = match g.all.answer {
			Unanswered => "none"
			Answered(items) => "ok:${Str.join_with(items, "+")}"
			Failed(err) => "err:${err}"
		}
		"${req}|${ans}|${jobs}"
	}
	cfg = Core.GatherWith.(
		{
			pending: |_| Waiting(0.U8),
			update: |job, _, frame| match frame {
				{ tag: 10, payload: [code], handles: [] } => Waiting(code)
				{ tag: 11, payload: [], handles: [] } => Running
				_ => job
			},
			resolve: |_, _, res| match res {
				Ok(text) => Answered(text)
				Err(err) => Failed(err)
			},
			settled: |job| match job {
				Answered(text) => Answered(text)
				Failed(err) => Failed(err)
				_ => Working
			},
		},
	)
	view = Core.state(
		["a", "b"],
		|inputs| Core.element(
			"main",
			[],
			[
				Core.element("button", [Core.on("click", inputs.update(|_| ["x", "y"]))], []),
				Core.gather_with(TestFrameAsker.Live, cfg, inputs.signal(), |g| Core.text_s(g.map(show_gathered))),
			],
		),
	)
	(m0, _) = Core.take_cmds(Core.mount(view), [])
	# Job 1 (id 2) starts running; job 0 (id 1) waits with reason 2.
	(g1, cg1) = Core.take_cmds(Core.receive_service(m0, 2, test_envelope({ kind: NonFinal, tag: 11, payload: [], handles: 0 })), [])
	(g2, cg2) = Core.take_cmds(Core.receive_service(g1, 1, test_envelope({ kind: NonFinal, tag: 10, payload: [2], handles: 0 })), [])
	# Job 1 finishes before job 0; `all` stays pending until job 0 answers too.
	(g3, cg3) = Core.take_cmds(Core.receive_service(g2, 2, test_envelope({ kind: Final, tag: 1, payload: "B".to_utf8(), handles: 0 })), [])
	(g4, cg4) = Core.take_cmds(Core.receive_service(g3, 1, test_envelope({ kind: Final, tag: 1, payload: "A".to_utf8(), handles: 0 })), [])
	# Switch inputs to ["x", "y"] (ids 3, 4): previous answer "A+B" is preserved.
	(n0, _) = Core.take_cmds(Core.event(g4, 2, 0, ""), [])
	(n1, cn1) = Core.take_cmds(Core.receive_service(n0, 3, test_envelope({ kind: NonFinal, tag: 11, payload: [], handles: 0 })), [])
	# Stale update for old id 1 is discarded.
	(n_stale, cn_stale) = Core.take_cmds(Core.receive_service(n1, 1, test_envelope({ kind: NonFinal, tag: 10, payload: [7], handles: 0 })), [])
	(n2, _) = Core.take_cmds(Core.receive_service(n_stale, 4, test_envelope({ kind: Final, tag: 2, payload: "boom".to_utf8(), handles: 0 })), [])
	(n3, cn3) = Core.take_cmds(Core.receive_service(n2, 3, test_envelope({ kind: Final, tag: 1, payload: "X".to_utf8(), handles: 0 })), [])
	text_cmd = |text| put_str(put_u32([0, 12], 3), text)
	{
		g1_ok: cg1 == text_cmd("pending|none|W0,R"),
		g2_ok: cg2 == text_cmd("pending|none|W2,R"),
		g3_ok: cg3 == text_cmd("pending|none|W2,A:B"),
		g4_ok: cg4 == text_cmd("idle|ok:A+B|A:A,A:B"),
		n1_ok: cn1 == text_cmd("pending|ok:A+B|R,W0"),
		stale_empty: cn_stale == [],
		n3_ok: cn3 == text_cmd("idle|err:boom|A:X,F:boom"),
		stale: Core.fx_stats(n3).stale,
		settled: Core.settled(g4).is_ok() and Core.settled(n1).is_ok() and Core.settled(n3).is_ok(),
	} == {
		g1_ok: True,
		g2_ok: True,
		g3_ok: True,
		g4_ok: True,
		n1_ok: True,
		stale_empty: True,
		n3_ok: True,
		stale: 1,
		settled: True,
	}
}

## Kept requests on resource_with_updates reparent their update handler on
## disposal (skipping retired layer writes) and non-final frames carry handles
## intact through handle_ingress.
expect {
	cfg = Core.follow_with(
		TestFrameAsker.Live,
		{
			init: 0.U64,
			pending: |n, _| n,
			update: |n, _, frame| n + (frame.handles.first().map_ok(Services.HostHandle.token) ?? 1),
			resolve: |n, _, _| n + 100,
		},
	)
	view = Core.state(
		True,
		|shown| Core.element(
			"main",
			[],
			[
				Core.element("button", [Core.on("click", shown.update(|_| False))], []),
				Core.when(shown.signal(), || Core.resource_with_updates(Core.const("k"), cfg, |n| Core.text_s(n.map(|x| x.to_str()))), || Core.text("gone")),
			],
		),
	)
	program = Core.program_raw({}, |_| { start: Core.no_store, view })
	drv = Core.driver(program)
	(m0, _, _) = (drv.init)([])
	# Non-final frame carrying a minted handle arrives via handle_ingress.
	(m1, cmds1, _) = (drv.answer)(m0, [], [], 1, test_envelope({ kind: NonFinal, tag: 10, payload: [], handles: 1 }), [Box.box(42.U64)])
	# Dispose the `when` branch while request 1 is still live; it reparents.
	(hidden, _, _) = (drv.event)(m1, [], [], 2, 0, [])
	(orphan_u, _, _) = (drv.answer)(hidden, [], [], 1, test_envelope({ kind: NonFinal, tag: 10, payload: [], handles: 0 }), [])
	(orphan_f, _, _) = (drv.answer)(orphan_u, [], [], 1, test_envelope({ kind: Final, tag: 1, payload: "ok".to_utf8(), handles: 0 }), [])
	stats = Core.fx_stats(orphan_f)
	{
		handle_text: cmds1 == put_str(put_u32([0, 12], 4), "42"),
		live_after_orphan_u: Core.fx_live(orphan_u),
		live_after_orphan_f: Core.fx_live(orphan_f),
		reparented: stats.reparented,
		skipped: stats.skipped,
		delivered: stats.delivered,
		progress: Core.work_counters(orphan_f).get(47),
		settled: Core.settled(orphan_f).is_ok(),
	} == {
		handle_text: True,
		live_after_orphan_u: [1],
		live_after_orphan_f: [],
		reparented: 1,
		skipped: 2,
		delivered: 1,
		progress: Ok(2),
		settled: True,
	}
}

## Non-final service frames on watch_latest and keep_current discard superseded
## and older-step updates while delivering current-step updates.
expect {
	store = Core.store_of({}, { step: Core.cell(0.U64), seen: Core.cell(0.U64) }.Core.Cells)
	cells = store.cells()
	view = Core.element(
		"main",
		[],
		[
			Core.element("button", [Core.on("click", Core.store_handler(|_| [cells.step.update(|n| n + 1)]))], []),
			Core.watch_latest(
				cells.step.signal(),
				|step| [Core.ask_of(TestFrameAsker.Live, step.to_str())],
				Core.with_updates(Core.ignore({}), { every_ms: 50 }, Core.store_update(|step, frame| [cells.seen.update(|n| n + (step + 1) * 10 + (frame.payload.first() ?? 0).to_u64())])),
			),
			Core.keep_current(
				cells.step.signal(),
				|step| [Core.ask_of(TestFrameAsker.Live, step.to_str())],
				Core.with_updates(Core.ignore({}), { every_ms: 50 }, Core.store_update(|step, frame| [cells.seen.update(|n| n + (step + 1) * 100 + (frame.payload.first() ?? 0).to_u64())])),
			),
		],
	)
	m0 = Core.mount_store(32, store.initial(), view)
	# Step 0 issues id 1 (watch_latest) and id 2 (keep_current).
	# Advance to step 1: cancels id 1, keeps id 2 as an older step, issues id 3 and id 4.
	m1 = Core.event(m0, 2, 0, "")
	# Update for superseded id 1 is stale; update for older-step id 2 is ignored without running;
	# updates for current ids 3 and 4 run!
	m2 = Core.receive_service(m1, 1, test_envelope({ kind: NonFinal, tag: 10, payload: [5], handles: 0 }))
	m3 = Core.receive_service(m2, 2, test_envelope({ kind: NonFinal, tag: 10, payload: [6], handles: 0 }))
	m4 = Core.receive_service(m3, 3, test_envelope({ kind: NonFinal, tag: 10, payload: [7], handles: 0 }))
	m5 = Core.receive_service(m4, 4, test_envelope({ kind: NonFinal, tag: 10, payload: [8], handles: 0 }))
	{
		seen: (cells.seen.get)(Core.split(m5).0),
		live: Core.fx_live(m5),
		stale: Core.fx_stats(m5).stale,
		cancelled: Core.fx_stats(m5).cancelled,
		settled: Core.settled(m5).is_ok(),
	} == {
		seen: (2 * 10 + 7) + (2 * 100 + 8),
		live: [2, 3, 4],
		stale: 1,
		cancelled: 1,
		settled: True,
	}
}

WideStoreTag := [WideStoreTag]

## A store with 256 cells keeps every cell's read signature distinct: writing
## cell 10, 74, 34, 98 or 200 wakes only its own reader (zero mod-64 false
## positives), and a local-only state site is never entered by an unrelated
## store-cell pass while still settling both local writes and `also` writes.
expect {
	four = |_| { a: Core.cell(0.U64), b: Core.cell(0.U64), c: Core.cell(0.U64), d: Core.cell(0.U64) }.Core.Cells.map(|h| [h.a, h.b, h.c, h.d])
	sixteen = |_| { a: four({}), b: four({}), c: four({}), d: four({}) }.Core.Cells.map(|h| h.a.concat(h.b).concat(h.c).concat(h.d))
	sixty_four = |_| { a: sixteen({}), b: sixteen({}), c: sixteen({}), d: sixteen({}) }.Core.Cells.map(|h| h.a.concat(h.b).concat(h.c).concat(h.d))
	all_256 = { a: sixty_four({}), b: sixty_four({}), c: sixty_four({}), d: sixty_four({}) }.Core.Cells.map(|h| h.a.concat(h.b).concat(h.c).concat(h.d))
	store = Core.store_of(WideStoreTag.WideStoreTag, all_256)
	cs = store.cells()
	at = |i| cs.get(i) ?? crash "internal: Core.expect: wide store cell"
	c10 = at(10)
	c34 = at(34)
	c74 = at(74)
	c98 = at(98)
	c138 = at(138)
	c200 = at(200)
	c202 = at(202)
	c255 = at(255)
	inc = |n| n + 1
	btn = |h| Core.element("button", [Core.on("click", h)], [])
	show = |sig| Core.element("p", [], [Core.text_s(sig.map(U64.to_str))])
	view = Core.element(
		"div",
		[],
		[
			btn(Core.store_handler(|_| [c10.update(inc)])),
			btn(Core.store_handler(|_| [c74.update(inc)])),
			btn(Core.store_handler(|_| [c34.update(inc)])),
			btn(Core.store_handler(|_| [c98.update(inc)])),
			btn(Core.store_handler(|_| [c200.update(inc)])),
			show(c10.signal()),
			show(c34.signal()),
			show(c138.signal()),
			show(c200.signal()),
			show(c202.signal()),
			show(c255.signal()),
			Core.state(0.U64, |s| Core.element("section", [], [btn(s.update(inc)), btn(s.update(inc).also(Core.store_handler(|_| [c10.update(inc)]))), show(s.signal())])),
			Core.state(0.U64, |_| Core.element("section", [], [show(c74.signal())])),
			Core.state(0.U64, |_| Core.element("section", [], [show(c98.signal())])),
		],
	)
	mounted = Core.mount_store(32, store.initial(), view)
	# Node IDs in mount order: 1=div, 2=btn(c10, h=0), 3=btn(c74, h=1), 4=btn(c34, h=2),
	# 5=btn(c98, h=3), 6=btn(c200, h=4), 7..18 = 6×(p+text),
	# 19=section(local), 20=btn(local, h=0), 21=btn(local+c10, h=1), 22=p, 23=text.
	click = |inst, node, h| {
		started = Core.probe_start(inst)
		before = Core.evals(started)
		after = Core.event(started, node, h, "")
		(after2, facts) = Core.probe_take(after)
		entered = facts.keep_oks(
			|fact| match fact {
				Entered(i) => Ok(i)
				_ => Err(Other)
			},
		)
		(after2, Core.evals(after2) - before, entered, Core.settled(after2).is_ok())
	}
	(a1, e10, ent10, s10) = click(mounted, 2, 0)
	(a2, e74, ent74, s74) = click(a1, 3, 1)
	(a3, e34, ent34, s34) = click(a2, 4, 2)
	(a4, e98, ent98, s98) = click(a3, 5, 3)
	(a5, e200, ent200, s200) = click(a4, 6, 4)
	(a6, elocal, _, slocal) = click(a5, 20, 0)
	(a7, ealso, _, salso) = click(a6, 21, 1)
	# Child 0 is the local-only state site, child 1 wraps c74, child 2 wraps c98.
	# Writing c10, c34 or c200 enters NO child site at all; writing c74 enters only child 1; writing c98 enters only child 2.
	{
		evals: (e10, e74, e34, e98, e200, elocal, ealso),
		entered: (ent10, ent74, ent34, ent98, ent200),
		settled: (s10, s74, s34, s98, s200, slocal, salso, Core.settled(a7).is_ok()),
		local_reads_empty: elem_reads(Core.state(0.U64, |s| Core.text_s(s.signal().map(U64.to_str))), 0) == Sig.empty,
	} == {
		evals: (1, 1, 1, 1, 1, 1, 2),
		entered: ([], [1], [], [2], []),
		settled: (True, True, True, True, True, True, True, True),
		local_reads_empty: True,
	}
}

## Rows.from_list rejects the first duplicate key, distinct keeps the first
## item per key, and by_position keys items by 0-based decimal index.
expect {
	items = [{ id: "a", n: 1.U64 }, { id: "b", n: 2 }, { id: "a", n: 3 }, { id: "c", n: 4 }, { id: "b", n: 5 }]
	built = Core.Rows.from_list([{ id: "a", n: 1.U64 }, { id: "b", n: 2 }], |x| x.id)
	dup = Core.Rows.from_list(items, |x| x.id)
	kept = Core.Rows.distinct(items, |x| x.id)
	pos = Core.Rows.by_position(["x", "x", "y"])
	same_items_diff_keys = Core.Rows.by_position(["a", "b"]) == Core.Rows.distinct(["a", "b"], |s| s)
	{
		built_list: built.map_ok(Core.Rows.to_list),
		built_len: built.map_ok(Core.Rows.len),
		dup,
		kept_list: kept.to_list(),
		kept_len: kept.len(),
		pos_list: pos.to_list(),
		pos_len: pos.len(),
		same_items_diff_keys,
		self_eq: kept == Core.Rows.distinct(items, |x| x.id),
	} == {
		built_list: Ok([{ id: "a", n: 1 }, { id: "b", n: 2 }]),
		built_len: Ok(2),
		dup: Err(DuplicateKey("a")),
		kept_list: [{ id: "a", n: 1 }, { id: "b", n: 2 }, { id: "c", n: 4 }],
		kept_len: 3,
		pos_list: ["x", "x", "y"],
		pos_len: 3,
		same_items_diff_keys: False,
		self_eq: True,
	}
}

## A part of keyed rows holds the items at its positions with the keys they
## had, and is as long as the rows allow for any start and count.
expect {
	page = Core.Rows.from_list(["one", "two", "three", "four"], |word| "key-${word}")?
	part = |words| Core.Rows.distinct(words, |word| "key-${word}")
	most = 18446744073709551615.U64
	[
		page.slice({ start: 0, count: 4 }) == page,
		page.slice({ start: 0, count: most }) == page,
		page.slice({ start: 1, count: 2 }) == part(["two", "three"]),
		page.slice({ start: 3, count: 2 }) == part(["four"]),
		page.slice({ start: 3, count: most }) == part(["four"]),
		page.slice({ start: 1, count: 3 }).slice({ start: 1, count: 1 }) == part(["three"]),
		page.slice({ start: 1, count: 0 }) == part([]),
		page.slice({ start: 4, count: 1 }) == part([]),
		page.slice({ start: most, count: most }) == part([]),
		part([]).slice({ start: 0, count: 1 }) == part([]),
		Core.Rows.by_position(["x", "x"]).slice({ start: 1, count: 1 }) == Core.Rows.from_list(["x"], |_| "1")?,
	].all(|held| held)
}

## A union has the rows of the first, then those of the second whose keys the
## first lacks, in their order. Its keys are in the order of its rows.
expect {
	item = |id, text| { id, text }
	rows = |items| Core.Rows.distinct(items, |x| x.id)
	new = rows([item("b", "new"), item("c", "new")])
	old = rows([item("a", "old"), item("b", "old"), item("d", "old")])
	{
		both: new.union(old),
		keys: new.union(old).keys(),
		between: new.slice({ start: 0, count: 1 }).union(old.slice({ start: 2, count: 1 })).union(new.slice({ start: 1, count: 1 })).keys(),
		none: rows([]).union(old) == old and old.union(rows([])) == old,
		same: new.union(new) == new,
	} == {
		both: rows([item("b", "new"), item("c", "new"), item("a", "old"), item("d", "old")]),
		keys: ["b", "c", "a", "d"],
		between: ["b", "d", "c"],
		none: True,
		same: True,
	}
}

## A list that grows from a part of a page to the whole page keeps the rows
## it drew and creates only the others, on both sides of them.
expect {
	page = Core.Rows.distinct(["a", "b", "c", "d", "e"], |key| key)
	view = Core.state(
		{ start: 1.U64, count: 2.U64 },
		|drawn| Core.element(
			"ul",
			[Core.on("click", drawn.update(|_| { start: 0, count: 5 }))],
			[Core.each(drawn.signal().map(|part| page.slice(part)), |row| Core.element("li", [], [Core.text_s(row.key())]))],
		),
	)
	mounted = Core.mount(view)
	grown = Core.event(mounted, 1, 0, "")
	count = |instance, index| Core.work_counters(instance).get(index) ?? 0
	turned = |index| count(grown, index) - count(mounted, index)
	{
		mounted: count(mounted, 1),
		created: turned(1),
		moved: turned(4),
		removed: turned(w_rows_removed),
		reused: turned(w_rows_reused),
		settled: Core.settled(grown).is_ok(),
	} == { mounted: 2, created: 3, moved: 0, removed: 0, reused: 2, settled: True }
}

## Core.each reconciles keyed Rows by key, including equal items whose keys change.
expect {
	first = Core.Rows.from_list(["same"], |_| "a")?
	second = Core.Rows.from_list(["same"], |_| "b")?
	view = Core.state(
		first,
		|rows| Core.element(
			"ul",
			[Core.on("click", rows.update(|_| second))],
			[Core.each(rows.signal(), |row| Core.element("li", [Core.attr_s("data-key", row.key())], [Core.text_s(row.item())]))],
		),
	)
	mounted = Core.mount(view)
	(clean, _) = Core.take_cmds(mounted, [])
	updated = Core.event(clean, 1, 0, "")
	(after, cmds) = Core.take_cmds(updated, [])
	# Replacing key "a" with key "b" removes row "a" and creates row "b", even though both items equal "same".
	{
		created: Core.work_counters(after).get(1) ?? 0,
		removed: Core.work_counters(after).get(w_rows_removed) ?? 0,
		cmds_nonempty: !cmds.drop_first(1).is_empty(),
		settled: Core.settled(after).is_ok(),
	} == {
		created: 2,
		removed: 1,
		cmds_nonempty: True,
		settled: True,
	}
}

## ------------------------------------------------------------------
## An attribute paired with the event that edits it.

## What one edit from `held` to `typed` is answered with, when the handler
## stores `f(held, typed)`: in a block, inside a `when`, and in a row.
edited_turns : (Str, Str -> Str), Str, Str -> List({ value : List(U8), evals : U64, settled : Bool })
edited_turns = |f, held, typed| {
	name = Web.AttrName.from_str("value") ?? crash "internal: Core.edited_turns: name"
	pair = |value, on_edit| Core.element("ui-field", [Core.attr_edited({ name, value, event: "input", shown: |sent| sent, on_edit })], [])
	field = |text| pair(text.signal(), text.set_value(f))
	pages = [
		{ view: Core.state(held, |text| Core.element("main", [], [field(text)])), node: 2 },
		{ view: Core.state(held, |text| Core.element("main", [], [Core.when(Core.const(True), || field(text), || Core.text(""))])), node: 3 },
		{ view: Core.state(held, |text| Core.element("main", [], [Core.each(Core.const(Core.Rows.distinct(["a"], |key| key)), |_| pair(text.signal().lift_row(), text.set_value(f).lift_row()))])), node: 2 },
	]
	pages.map(
		|{ view, node }| {
			(clean, _) = Core.take_cmds(Core.mount(view), [])
			after = Core.event(clean, node, 0, typed)
			(_, commands) = Core.take_cmds(after, [])
			{ value: commands.drop_first(1), evals: Core.evals(after) - Core.evals(clean), settled: Core.settled(after).is_ok() }
		},
	)
}

## An edit the app stores as typed is answered with nothing, however long.
expect {
	long = Str.repeat("x", 64000)
	[("a", "ab"), ("", Str.repeat("x", 1000)), ("", long), (long, "")].all(|(held, typed)| edited_turns(|_, sent| sent, held, typed).all(|answer| answer == { value: [], evals: 1, settled: True }))
}

## An edit the app changes, and one it refuses, are answered with one
## command that holds the app's text, also when that text did not change.
expect {
	sent = |answers, text| answers.all(|{ value, evals, settled }| !value.is_empty() and value.take_last(text.count_utf8_bytes()) == text.to_utf8() and evals == 1 and settled)
	sent(edited_turns(|_, typed| typed.trim(), "a", "a "), "a")
		and sent(edited_turns(|held, _| held, "old", "old!"), "old")
		and sent(edited_turns(|_, typed| "${typed}?", "a", "ab"), "ab?")
}

## An event that carries more than the text its control shows. The app counts
## the edits beside the text: a count alone sends nothing, and a text it
## changes is sent, whatever else the value holds.
expect {
	name = Web.AttrName.from_str("value")?
	after_line = |sent| sent.split_first("\n").map_ok(|{ after, .. }| after) ?? ""
	answer = |change| {
		view = Core.state({ text: "first", count: 0.U64 }, |held| Core.element("main", [], [Core.element("ui-field", [Core.attr_edited({ name, value: held.signal().map(|{ text, .. }| text), event: "edit", shown: after_line, on_edit: held.set_value(|{ count, .. }, sent| { text: change(after_line(sent)), count: count + 1 }) })], [])]))
		(clean, _) = Core.take_cmds(Core.mount(view), [])
		(after, commands) = Core.take_cmds(Core.event(clean, 2, 0, "2,2\nab"), [])
		(Str.from_utf8_lossy(commands.drop_first(1).take_last(2)), Core.settled(after).is_ok())
	}
	(answer(|text| text), answer(|_| "AB")) == (("", True), ("AB", True))
}

## A row's field whose value never changes still sends it back after an edit.
expect {
	name = Web.AttrName.from_str("value")?
	row = |_| Core.element("ui-field", [Core.attr_edited({ name, value: Core.const("fixed"), event: "input", shown: |sent| sent, on_edit: { run: |env, _| (env, Sig.none) } })], [])
	(clean, _) = Core.take_cmds(Core.mount(Core.element("main", [], [Core.each(Core.const(Core.Rows.distinct(["a"], |key| key)), row)])), [])
	(after, commands) = Core.take_cmds(Core.event(clean, 2, 0, "typed"), [])
	commands.take_last(5) == "fixed".to_utf8() and Core.settled(after).is_ok()
}

## A row template with more than 255 dynamic holes (305 holes across a
## 19-column grid row plus a control cell) encodes its 16-bit LE hole count
## and emits 16-bit LE hole indices in TEXT, HATTR and HPROP without wrapping.
expect {
	columns = |tick, col| {
		# 19 columns x 16 holes (1 class_s + 15 text_s) = 304 holes.
		# Only column 0's class (hole 0) and column 16's class/first text
		# (holes 256 and 257) depend on `tick`; all other holes read the row.
		class_sig = if (col == 0 or col == 16) tick.map(|n| "c${col.to_str()}-${n.to_str()}") else Core.const("c${col.to_str()}")
		var $spans = []
		var $sub = 0.U64
		while $sub < 15 {
			text_sig = if (col == 16 and $sub == 0) tick.map(|n| "v${n.to_str()}") else Core.const("s")
			$spans = $spans.append(Core.element("span", [], [Core.text_s(text_sig)]))
			$sub = $sub + 1
		}
		Core.element("td", [Core.class_s(class_sig)], $spans)
	}
	view = Core.state(
		0.U64,
		|tick| Core.element(
			"div",
			[Core.on("click", tick.update(|n| n + 1))],
			[
				Core.element(
					"table",
					[],
					[
						Core.element(
							"tbody",
							[],
							[
								Core.each(
									Core.const(Core.Rows.distinct(["r0"], |k| k)),
									|_| {
										lifted = tick.signal().lift_row()
										var $cells = []
										var $col = 0.U64
										while $col < 19 {
											$cells = $cells.append(columns(lifted, $col))
											$col = $col + 1
										}
										# Hole 304: dynamic checkbox property past the U8 boundary.
										check_cell = Core.element("td", [], [Core.element("input", [Core.attr("type", "checkbox"), Core.prop_s(Core.Prop.checked, lifted.map(|n| n > 0))], [])])
										Core.element("tr", [], $cells.append(check_cell))
									},
								),
							],
						),
					],
				),
			],
		),
	)
	mounted = Core.mount(view)
	(clean, mount_cmds) = Core.take_cmds(mounted, [])
	updated = Core.event(clean, 1, 0, "")
	(after, update_cmds) = Core.take_cmds(updated, [])
	# Node 1=div, 2=table, 3=tbody, 4=row tr (each is sole child of tbody).
	row_id = 4.U32
	expected_updates = [0.U8]
		.concat(put_presence(put_u16(put_u32([3], row_id), 0), Present("c0-1")))
		.concat(put_presence(put_u16(put_u32([3], row_id), 256), Present("c16-1")))
		.concat(put_str(put_u16(put_u32([2], row_id), 257), "v1"))
		.concat(put_str(put_u16(put_u32([22], row_id), 304), "true"))
	!mount_cmds.is_empty() and update_cmds == expected_updates and Core.settled(clean).is_ok() and Core.settled(after).is_ok()
}

## A row template with more than 255 event handlers (266 handlers across
## nested groups) encodes 16-bit LE handler indices and routes events above 255.
expect {
	view = Core.state(
		0.U64,
		|count| Core.element(
			"div",
			[],
			[
				Core.each(
					Core.const(Core.Rows.distinct(["r0"], |k| k)),
					|_| {
						var $groups = []
						var $g = 0.U64
						while $g < 19 {
							var $buttons = []
							var $b = 0.U64
							while $b < 14 {
								delta = $g * 14 + $b + 1
								$buttons = $buttons.append(Core.element("button", [Core.on("click", count.update(|n| n + delta).lift_row())], []))
								$b = $b + 1
							}
							$groups = $groups.append(Core.element("div", [], $buttons))
							$g = $g + 1
						}
						Core.element("section", [Core.attr_s("data-sum", count.signal().map(U64.to_str).lift_row())], $groups)
					},
				),
			],
		),
	)
	(clean, _) = Core.take_cmds(Core.mount(view), [])
	# Node 1=div, 2=row section (each is sole child of div); handler 265 adds 266 to count (hole 0 is data-sum).
	(after, cmds) = Core.take_cmds(Core.event(clean, 2, 265, ""), [])
	expected = [0.U8].concat(put_presence(put_u16(put_u32([3], 2), 0), Present("266")))
	cmds == expected and Core.settled(after).is_ok()
}

## HandlerOf.filter_map, filter_map_by and when return (env, Sig.none) when
## skipped and preserve the inner handler's write set when accepted.
expect {
	handler : Core.HandlerOf({ count : U64, enabled : Bool }, U64)
	handler = { run: |env, amount| ({ ..env, count: env.count + amount }, { ..Sig.one_layer(1), cells: 4 }) }
	count_sig : Core.Signal({ count : U64, enabled : Bool }, U64)
	count_sig = { mask: Sig.bit(0), read: |env| env.count, sel: NoSel }
	enabled_sig : Core.Signal({ count : U64, enabled : Bool }, Bool)
	enabled_sig = { mask: Sig.bit(0), read: |env| env.enabled, sel: NoSel }

	fm = handler.filter_map(|text| U64.from_str(text))
	fmb = handler.filter_map_by(
		count_sig,
		|before, text| match U64.from_str(text) {
			Ok(n) if n > before => Ok(n - before)
			_ => Err(Skipped)
		},
	)
	gated = fm.when(enabled_sig)

	base = { count: 10, enabled: False }
	(fm_skip_env, fm_skip_wrote) = (fm.run)(base, "bad")
	(fm_ok_env, fm_ok_wrote) = (fm.run)(base, "5")
	(fmb_skip_env, fmb_skip_wrote) = (fmb.run)(base, "8")
	(fmb_ok_env, fmb_ok_wrote) = (fmb.run)(base, "14")
	(when_skip_env, when_skip_wrote) = (gated.run)(base, "5")
	(when_ok_env, when_ok_wrote) = (gated.run)({ count: 10, enabled: True }, "5")

	expected_wrote = { ..Sig.one_layer(1), cells: 4 }
	{
		fm_skip: fm_skip_env == base and fm_skip_wrote == Sig.none,
		fm_ok: fm_ok_env.count == 15 and fm_ok_wrote == expected_wrote,
		fmb_skip: fmb_skip_env == base and fmb_skip_wrote == Sig.none,
		fmb_ok: fmb_ok_env.count == 14 and fmb_ok_wrote == expected_wrote,
		when_skip: when_skip_env == base and when_skip_wrote == Sig.none,
		when_ok: when_ok_env.count == 15 and when_ok_wrote == expected_wrote,
	} == {
		fm_skip: True,
		fm_ok: True,
		fmb_skip: True,
		fmb_ok: True,
		when_skip: True,
		when_ok: True,
	}
}

## Local State handlers wrapped with filter_map, filter_map_by and when leave
## state unchanged, wake 0 readers and emit 0 DOM commands when skipped, and
## update normally when accepted.
expect {
	view = Core.state(
		False,
		|gate| Core.state(
			10.U64,
			|total| Core.element(
				"div",
				[
					Core.on("toggle", gate.update(|on| !on).lift()),
					Core.on("fm", total.set_value(|n, add| n + add).filter_map(|text| U64.from_str(text))),
					Core.on(
						"fmb",
						total.set_value(|n, add| n + add).filter_map_by(
							total.signal(),
							|cur, text| match U64.from_str(text) {
								Ok(v) if v > cur => Ok(v - cur)
								_ => Err(TooSmall)
							},
						),
					),
					Core.on("gated", total.update(|n| n + 1).when(gate.signal().lift())),
				],
				[Core.text_s(total.signal().map(U64.to_str))],
			),
		),
	)
	(m0, _) = Core.take_cmds(Core.mount(view), [])
	fire = |inst, handler, payload| {
		before = Core.evals(inst)
		after = Core.event(inst, 1, handler, payload)
		(clean, cmds) = Core.take_cmds(after, [])
		(clean, Core.evals(clean) - before, cmds.drop_first(1), Core.settled(clean).is_ok())
	}
	# Skip filter_map, filter_map_by and when: 0 evals, 0 DOM commands.
	(m1, e1, c1, s1) = fire(m0, 1, "not-a-number")
	(m2, e2, c2, s2) = fire(m1, 2, "5")
	(m3, e3, c3, s3) = fire(m2, 3, "")
	# Accept filter_map (+5 -> 15), accept filter_map_by (22 -> +7 -> 22), toggle gate True, accept when (+1 -> 23).
	(m4, e4, c4, s4) = fire(m3, 1, "5")
	(m5, e5, c5, s5) = fire(m4, 2, "22")
	(m6, e6, c6, s6) = fire(m5, 0, "")
	(_m7, e7, c7, s7) = fire(m6, 3, "")
	text_cmd = |text| put_str(put_u32([12], 2), text)
	{
		skips: (e1, c1.is_empty(), e2, c2.is_empty(), e3, c3.is_empty()),
		toggle_no_total_eval: (e6, c6.is_empty()),
		accepts: (e4, c4 == text_cmd("15"), e5, c5 == text_cmd("22"), e7, c7 == text_cmd("23")),
		settled: s1 and s2 and s3 and s4 and s5 and s6 and s7,
	} == {
		skips: (0, True, 0, True, 0, True),
		toggle_no_total_eval: (0, True),
		accepts: (1, True, 1, True, 1, True),
		settled: True,
	}
}

FilterMapStoreTag := [FilterMapStoreTag]

## Store handlers wrapped with filter_map, filter_map_by and when leave store
## cells unchanged, wake 0 readers, enter 0 child sites and emit 0 DOM commands
## when skipped, and apply writes normally when accepted.
expect {
	store = Core.store_of(FilterMapStoreTag.FilterMapStoreTag, { total: Core.cell(10.U64), open: Core.cell(False) }.Core.Cells)
	cells = store.cells()
	add_to_total = Core.store_handler(|delta| [cells.total.update(|n| n + delta)])
	view = Core.element(
		"div",
		[
			Core.on("toggle", Core.store_handler(|_| [cells.open.update(|on| !on)])),
			Core.on("fm", add_to_total.filter_map(|text| U64.from_str(text))),
			Core.on(
				"fmb",
				add_to_total.filter_map_by(
					cells.total.signal(),
					|cur, text| match U64.from_str(text) {
						Ok(v) if v > cur => Ok(v - cur)
						_ => Err(Ignored)
					},
				),
			),
			Core.on("gated", Core.store_handler(|_| [cells.total.update(|n| n + 1)]).when(cells.open.signal())),
		],
		[
			Core.text_s(cells.total.signal().map(U64.to_str)),
			Core.state(0.U64, |_| Core.element("p", [], [Core.text_s(cells.total.signal().map(U64.to_str))])),
		],
	)
	(m0, _) = Core.take_cmds(Core.mount_store(32, store.initial(), view), [])
	fire = |inst, handler, payload| {
		started = Core.probe_start(inst)
		before = Core.evals(started)
		after = Core.event(started, 1, handler, payload)
		(after2, facts) = Core.probe_take(after)
		(clean, cmds) = Core.take_cmds(after2, [])
		entered = facts.keep_oks(
			|fact| match fact {
				Entered(i) => Ok(i)
				_ => Err(Other)
			},
		)
		(clean, Core.evals(clean) - before, entered, cmds.drop_first(1), Core.settled(clean).is_ok())
	}
	(m1, e1, ent1, c1, s1) = fire(m0, 1, "bad")
	(m2, e2, ent2, c2, s2) = fire(m1, 2, "10")
	(m3, e3, ent3, c3, s3) = fire(m2, 3, "")
	total_after_skips = (cells.total.get)(Core.split(m3).0)
	(m4, e4, ent4, c4, s4) = fire(m3, 1, "5")
	(m5, e5, ent5, c5, s5) = fire(m4, 2, "20")
	(m6, _, _, _, s6) = fire(m5, 0, "")
	(m7, e7, ent7, c7, s7) = fire(m6, 3, "")
	total_after_accepts = (cells.total.get)(Core.split(m7).0)
	{
		skips_zero_work: (e1, ent1, c1.is_empty(), e2, ent2, c2.is_empty(), e3, ent3, c3.is_empty()),
		total_after_skips,
		accepts_work: (e4, ent4, !c4.is_empty(), e5, ent5, !c5.is_empty(), e7, ent7, !c7.is_empty()),
		total_after_accepts,
		settled: s1 and s2 and s3 and s4 and s5 and s6 and s7,
	} == {
		skips_zero_work: (0, [], True, 0, [], True, 0, [], True),
		total_after_skips: 10,
		accepts_work: (2, [0], True, 2, [0], True, 2, [0], True),
		total_after_accepts: 21,
		settled: True,
	}
}

## filter_map, filter_map_by and when compose cleanly with lift and lift_row.
expect {
	view = Core.state(
		0.U64,
		|picked| Core.state(
			True,
			|allow| Core.element(
				"div",
				[],
				[
					Core.element(
						"button",
						[
							Core.on("toggle", allow.update(|on| !on)),
							Core.on("pick", picked.set_value(|_, v| v).filter_map(|text| U64.from_str(text)).lift().when(allow.signal())),
						],
						[],
					),
					Core.text_s(picked.signal().map(U64.to_str).lift()),
					Core.element(
						"ul",
						[],
						[
							Core.each(
								Core.const(Core.Rows.distinct([{ id: 10.U64, locked: True }, { id: 25.U64, locked: False }], |item| item.id.to_str())),
								|row| Core.element(
									"li",
									[
										Core.on(
											"click",
											picked.set_value(|_, v| v).lift().lift_row().filter_map_by(
												row.item(),
												|item, _| if (item.locked) Err(Locked) else Ok(item.id),
											),
										),
									],
									[Core.text_s(row.key())],
								),
							),
						],
					),
				],
			),
		),
	)
	(m0, _) = Core.take_cmds(Core.mount(view), [])
	# Node 1=div, 2=button (h0=toggle, h1=pick), 3=text(picked), 4=ul, 5=row 0 (locked, id 10), 6=row 1 (unlocked, id 25).
	fire = |inst, node, handler, payload| {
		before = Core.evals(inst)
		after = Core.event(inst, node, handler, payload)
		(clean, cmds) = Core.take_cmds(after, [])
		(clean, Core.evals(clean) - before, cmds.drop_first(1), Core.settled(clean).is_ok())
	}
	# Row 0 is locked: filter_map_by over row.item() skips the lifted outer handler (0 evals, 0 cmds).
	(m1, e_locked, c_locked, s1) = fire(m0, 5, 0, "")
	# Row 1 is unlocked: writes 25 to outer picked state.
	(m2, e_unlocked, c_unlocked, s2) = fire(m1, 6, 0, "")
	# Button pick with invalid text skips via filter_map.
	(m3, e_bad, c_bad, s3) = fire(m2, 2, 1, "nope")
	# Toggle allow False, then valid text "99" skips via when.
	(m4, _, _, s4) = fire(m3, 2, 0, "")
	(m5, e_gated, c_gated, s5) = fire(m4, 2, 1, "99")
	# Toggle allow True, then valid text "99" writes 99.
	(m6, _, _, s6) = fire(m5, 2, 0, "")
	(_m7, e_ok, c_ok, s7) = fire(m6, 2, 1, "99")
	text_cmd = |text| put_str(put_u32([12], 3), text)
	{
		locked_skip: (e_locked, c_locked.is_empty()),
		unlocked_accept: (e_unlocked, c_unlocked == text_cmd("25")),
		bad_skip: (e_bad, c_bad.is_empty()),
		gated_skip: (e_gated, c_gated.is_empty()),
		lifted_accept: (e_ok, c_ok == text_cmd("99")),
		settled: s1 and s2 and s3 and s4 and s5 and s6 and s7,
	} == {
		locked_skip: (0, True),
		unlocked_accept: (1, True),
		bad_skip: (0, True),
		gated_skip: (0, True),
		lifted_accept: (1, True),
		settled: True,
	}
}

## In first.also(second.filter_map_by(sig, f)) and first.also(second.when(gate)),
## the second handler observes first's write; when second skips, Sig.union(w1, Sig.none)
## preserves first's write cleanly without waking second's readers.
expect {
	view = Core.state(
		0.U64,
		|steps| Core.state(
			0.U64,
			|accepted| {
				inc_steps = steps.update(|n| n + 1).lift()
				record_even = accepted.set_value(|_, v| v).filter_map_by(
					steps.signal().lift(),
					|step_after_first, payload| if step_after_first % 2 == 0 {
						U64.from_str(payload).map_ok(|n| step_after_first * 10 + n)
					} else {
						Err(OddStep)
					},
				)
				bump_on_three = accepted.update(|n| n + 100).when(steps.signal().map(|n| n == 3).lift())
				Core.element(
					"div",
					[
						Core.on("step", inc_steps.also(record_even)),
						Core.on("check3", inc_steps.also(bump_on_three)),
					],
					[
						Core.text_s(steps.signal().map(U64.to_str).lift()),
						Core.text_s(accepted.signal().map(U64.to_str)),
					],
				)
			},
		),
	)
	(m0, _) = Core.take_cmds(Core.mount(view), [])
	# Node 1=div, 2=text(steps), 3=text(accepted).
	fire = |inst, handler, payload| {
		before = Core.evals(inst)
		after = Core.event(inst, 1, handler, payload)
		(clean, cmds) = Core.take_cmds(after, [])
		(clean, Core.evals(clean) - before, cmds.drop_first(1), Core.settled(clean).is_ok())
	}
	# Turn 1: steps 0->1 (odd), so record_even skips -> only steps reader wakes (1 eval, only node 2 updates).
	(m1, e1, c1, s1) = fire(m0, 0, "7")
	# Turn 2: steps 1->2 (even), record_even sees step=2 and writes 2*10+7=27 -> both readers wake (2 evals).
	(m2, e2, c2, s2) = fire(m1, 0, "7")
	# Turn 3: check3 bumps steps 2->3, bump_on_three observes steps==3 and adds 100 -> 127 (2 evals).
	(m3, e3, c3, s3) = fire(m2, 1, "")
	# Turn 4: check3 bumps steps 3->4, bump_on_three observes steps==4 (False) and skips -> only steps wakes (1 eval).
	(_m4, e4, c4, s4) = fire(m3, 1, "")
	text_cmd = |node, text| put_str(put_u32([12], node), text)
	{
		turn1_skip_second: (e1, c1 == text_cmd(2, "1")),
		turn2_both_write: (e2, c2 == text_cmd(2, "2").concat(text_cmd(3, "27"))),
		turn3_when_sees_first: (e3, c3 == text_cmd(2, "3").concat(text_cmd(3, "127"))),
		turn4_when_skips: (e4, c4 == text_cmd(2, "4")),
		settled: s1 and s2 and s3 and s4,
	} == {
		turn1_skip_second: (1, True),
		turn2_both_write: (2, True),
		turn3_when_sees_first: (2, True),
		turn4_when_skips: (1, True),
		settled: True,
	}
}

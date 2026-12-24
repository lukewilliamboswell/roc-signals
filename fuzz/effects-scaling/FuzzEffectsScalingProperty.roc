import star.Fuzz
import star.Target
import star.Star
import engine.Core
import engine.Engine
import engine.EngineHost
import harness.EngineTurn

## A turn of the effect channel costs what `engine/design.md` budgets for
## it, whatever else the page holds. The page is a store, `k` holders (each
## a `watch` site whose one request is in flight from mount), a site that
## admits a request on a click (`watch_changes`), one that cancels its
## request on a click (`watch_latest`, whose empty plan is a pure cancel),
## a document key handler, and `n` unrelated rows of an `each`, each a
## scope with a text hole and a reference. Each measured turn is one of:
##
## - `admit`: one more request admitted with k in flight;
## - `deliver`: the result of one holder's request, which retires its id
##   and runs its reaction (a write of a cell one text reads);
## - `cancel`: the cancelling site's request superseded and cancelled;
## - `stale`: a result for an id never issued, dropped and counted;
## - `tick`: a message of one of k live subscriptions (an interval's tick
##   is one), which keeps its id;
## - `refuse`: one more request at a full in-flight table, refused without
##   a slot and answered `Refused` in a follow-up turn of the same call;
## - `dispose`: the scope owning k requests kept on disposal
##   (`dispose: Keep`) disposed, each request reparented to the nearest
##   surviving ancestor;
## - `remove`: the same scope disposed with requests that are cancelled then;
## - `supersede`: a new value of the site that owns k requests of the latest
##   value, which cancels them all;
## - `oldest`, `newest`, `between`: the answer of the first, the last or one
##   in the middle of the k requests that one site owns, or that one
##   ancestor adopted from a scope disposed before the turn;
## - `next-to-last`: the answer of the last job but one of a `gather`, when all
##   before it have answered. It costs what any answer does, so none may read
##   or collect the jobs that are done;
## - `last`: the answer after which none of the k jobs of one `gather` works;
## - `together`: all k answers, collected into one turn, whatever each of them
##   writes: a cell, a layer of its own site or the layer that all share;
## - `focus`: a `Focus` command naming one reference among n;
## - `key`: a document key delivered with n rows mounted.
##
## Along `Flight` each holder is a site with one request, and along `Layers` a
## `resource`, so each answer writes a layer of its own. Along `Watched`
## (`watch`), `Latest` (`watch_latest`), `Kept` (`keep_current`), `Resource`,
## `Gathered` (`gather`) and `Adopted` one owner holds all k, so the turn also has to find and take
## the request among those its owner still waits for.
##
## Along `Waiting` one `on_post` site posted k requests and the cap is 8, so
## nearly all of them wait for a slot. `admit` is then one more post, which waits
## behind them, `deliver` an answer that lets the first of them go, `dispose`
## leaves them all waiting for an ancestor, and `remove` drops them. `mix` is a turn
## that makes k posts by turns to two outboxes, `posts` one that makes them all to
## one outbox in one decision, a write each, and `late` the answer that comes
## after its part of the page has gone and posts k times to the outbox there. Along
## `Flight`, `posts` is k answers that arrive together, and the reaction of each posts
## once. The sender reads the outbox, so each of them settles before the next.
##
## The other axes are two. Along `Flight`, k grows (n is 8), with the
## program's in-flight cap raised above it (`max_inflight`, a per-program
## setting; `refuse` sets it to exactly the requests live, so the table is
## full): the in-flight table is keyed by request id, so every turn but
## `dispose` finds, retires or refuses its one request in expected O(1)
## (`engine/design.md`'s budget, "Effect result lookup"), and `dispose` is
## O(scope size) ("Dispose a scope"), the scope here owning k requests.
## Along `Sites`, n grows (k is 16, under the default cap of 32, `refuse`
## 17): the readers of what each turn writes are the same at every n, so
## every turn is O(changed): a route is O(path depth), a reference one map
## lookup ("Mount, rename, dispose or resolve a reference"), and a document
## key is routed as any other event.
##
## The property measures each turn at a size and four times it: the same
## commands (where k grows, `admit` and `cancel` name a request id that
## follows k, and are not compared), no more retained and at most a fixed
## 64 more bytes requested (216 where one owner holds all k: see `slack`).
## `dispose`, `remove` and `supersede` handle k requests, `last` gives k
## outputs, `together` takes k answers, `mix`, `posts` and `late` send k posts, and they stay linear in them (`linear!`, and `even!` for `posts`). What the readers of answered and cancelled requests held
## is released in the same turn (`releases!`). At both sizes the effect counters move by exactly what the turn did
## (`dispose` reparents exactly k). The workloads fit retired instructions
## over five sizes against the budget's class.
Op : [Admit, Deliver, Cancel, Stale, Tick, Refuse, Dispose, Remove, Supersede, Focus, Key, Oldest, Newest, Between, NextToLast, Last, Together, Mix, Posts, Late]

Axis : [Flight, Layers, Sites, Watched, Latest, Kept, Resource, Gathered, Adopted, Waiting]

Input : { op : Op, axis : Axis, size : U64 }

EffectsRoom := [EffectsRoom]

store = Engine.store(EffectsRoom.EffectsRoom, { asked: Engine.cell(0.U64), stop: Engine.cell(Bool.False), show: Engine.cell(Bool.True), got: Engine.cell(0.U64), asks: Engine.cell(Bool.True), focus: Engine.cell(0.U64), drawn: Engine.cell(Bool.False), left: Engine.outbox_cell({}), right: Engine.outbox_cell({}) }.Engine.Cells)

cells = store.cells()

started = |keep| store.sending([cells.left, cells.right].map(|box| box.sent_by(Engine.on_post(|_| [ask(Bool.False, keep)], counted({})))))

## The page's shape: `holders` requests in flight from mount, subscriptions
## or one-shots kept on disposal, `rows` unrelated rows, the cap, and the
## bytes that the reader of each holder's request keeps, as it would a file.
Shape : { holders : U64, owner : [Each, EachResource, Watch, WatchLatest, KeepCurrent, InResource, InGather, OnPost], rows : U64, sub : Bool, keep : Bool, posts : Bool, cap : U64, weight : U64 }

## A request of the test platform's service 1000, which this harness
## answers itself: an answer with tag 1 and no payload.
ask : Bool, Bool -> Engine.Ask(U64, [Refused])
ask = |sub, keep| weighed(sub, keep, [])

weighed : Bool, Bool, List(U8) -> Engine.Ask(U64, [Refused])
weighed = |sub, keep, kept_bytes| EngineHost.service_ask(
	{
		kind: 1000,
		payload: [],
		handles: [],
		policy: { dispose: if (keep) Keep else Cancel, supersede: Cancel, keep_current: Allow, delivery: if (sub) Subscription else OneShot, exclusive: 0 },
		local_refusal: None,
	},
	|outcome| match outcome {
		Answered({ tag: 1, payload: [], handles: [] }) => Ok(if (kept_bytes.first() == Ok(9)) 2 else 1)
		Refused => Err(Refused)
		_ => crash "effects-scaling: the test service answered with an unexpected outcome"
	},
)

## The final answer (or, with `final` false, a subscription's message) the
## host stages for a request of service 1000.
answer : Bool -> List(U8)
answer = |final| [32, if (final) 1 else 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]

## Every reaction counts its result in `got`, which one text reads.
counted = |_| Engine.react(|_, _| [cells.got.update(|g| g + 1)])

posted = |_| Engine.react(|_, _| [cells.left.post(1.U64)])

button = |id, writes| Engine.element("button", [Engine.test_id(id), Engine.on("click", Engine.does(writes))], [])

holding : Shape -> Engine.Ask(U64, [Refused])
holding = |shape| weighed(shape.sub, shape.keep, List.repeat(1.U8, shape.weight))

holder = |shape, index| Engine.watch(Engine.const(index), |_| [holding(shape)], if (shape.posts) posted({}) else counted({}))

## The holders' requests: a site for each, or all of them at one site.
held_by = |shape| {
	asks = |on| if (!on) [] else (0.U64).until(shape.holders).fold(List.with_capacity(shape.holders), |acc, _| acc.append(holding(shape)))
	match shape.owner {
		Each => (0.U64).until(shape.holders).fold(List.with_capacity(shape.holders), |acc, i| acc.append(holder(shape, i)))
		EachResource => (0.U64).until(shape.holders).map(|index| Engine.resource(Engine.const(index), { init: 0.U64, pending: |held, _| held, plan: |_| [holding(shape)], resolve: |held, _, _| held + 1 }, |held| Engine.text_s(held.map(U64.to_str)))).collect()
		Watch => [Engine.watch(cells.asks.signal(), asks, counted({}))]
		WatchLatest => [Engine.watch_latest(cells.asks.signal(), asks, counted({}))]
		KeepCurrent => [Engine.keep_current(cells.asks.signal(), asks, counted({}))]
		InResource => [Engine.resource(cells.asks.signal(), { init: 0.U64, pending: |held, _| held, plan: asks, resolve: |held, _, _| held + 1 }, |held| Engine.text_s(held.map(U64.to_str)))]
		OnPost => [
			Engine.outbox(
				Engine.on_post(|count| (0.U64).until(count).fold(List.with_capacity(count), |acc, _| acc.append(holding(shape))), counted({})),
				|box| Engine.outbox(
					Engine.on_post(|_| [holding(shape)], box.on_result(|count, _| List.repeat(1, count))),
					|asking| {
						posts = |name, handler| Engine.element("button", [Engine.test_id(name), Engine.on("click", handler)], [])
						Engine.element("p", [], [posts("fill", box.lift().post(shape.holders)), posts("post", box.lift().post(1)), posts("ask", asking.post(shape.holders))])
					},
				),
			),
		]
		InGather => {
			inputs = |on| if (on) (0.U64).until(shape.holders).collect() else []
			[Engine.gather(|_| holding(shape), cells.asks.signal().map(inputs), |held| Engine.text_s(held.map(|now| now.working.to_str())))]
		}
	}
}

names : U64 -> List(Str)
names = |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, i| acc.append("r${i.to_str()}"))

program : Shape -> Engine.Program(_)
program = |shape| Engine.program_store(
	{ max_inflight: shape.cap },
	|| started(shape.keep),
	|| Engine.element(
		"div",
		[],
		[
			button("admit", [cells.asked.update(|a| a + 1)]),
			button("cancel", [cells.stop.set(Bool.True)]),
			button("dispose", [cells.show.set(Bool.False)]),
			button("supersede", [cells.asks.set(Bool.False)]),
			button("mix", (0.U64).until(shape.holders).map(|at| if (at % 2 == 0) cells.left.post(1.U64) else cells.right.post(1.U64)).collect()),
			button("posts", List.repeat(cells.left.post(1.U64), shape.holders)),
			button("focus", [cells.focus.update(|f| f + 1)]),
			Engine.element("p", [Engine.test_id("keys"), Engine.on_document_key({ keymap: Engine.const(Engine.Keymap.keep([Engine.Chord.plain("k")])) }, Engine.does([cells.got.update(|g| g + 1)]))], [Engine.text_s(cells.got.signal().map(U64.to_str))]),
			Engine.watch_changes(cells.asked.signal(), |a| if (a == 0) [] else [ask(Bool.False, Bool.False)], counted({})),
			Engine.when(
				cells.show.signal(),
				|| Engine.element("div", [], held_by(shape)),
				|| Engine.text(""),
			),
			Engine.watch_latest(cells.stop.signal(), |stopped| if (stopped) [] else [ask(Bool.False, Bool.False)], counted({})),
			Engine.watch_changes(cells.focus.signal(), |f| [Engine.command(Focus("r${f.to_str()}"))], Engine.ignore({})),
			Engine.element("ul", [], [Engine.each(Engine.const(Engine.Rows.distinct(names(shape.rows), |s| s)), |row| Engine.element("li", [Engine.ref_s(row.key())], [Engine.text_s(row.key())]))]),
		],
	),
)

## The page of one op at `size` along `axis`, before its measured turn.
shape_of : Op, Axis, U64 -> Shape
shape_of = |op, axis, size| {
	(holders, rows) = match axis {
		Flight | Layers | Watched | Latest | Kept | Resource | Gathered | Adopted | Waiting => (size, 8)
		Sites => (16, size)
	}
	sub = op == Tick
	keep = op == Dispose or op == Late or (axis == Adopted and op != Remove)
	owner = match axis {
		Watched => Watch
		Latest => WatchLatest
		Kept => KeepCurrent
		Resource => InResource
		Gathered => InGather
		Waiting => OnPost
		Layers => EachResource
		Flight | Sites | Adopted => Each
	}
	# The holders and the cancelling site are live after mount; a refusal
	# needs the table exactly full, every other op room for two admissions.
	cap = if (op == Refuse) holders + 1 else if (axis == Sites) 32 else if (axis == Waiting) 8 else holders + 8
	{ holders, owner, rows, sub, keep, posts: op == Posts and axis == Flight, cap, weight: 0 }
}

## The key the document handler hears: `k`, no modifiers.
key_record : List(U8)
key_record = put_str(put_str(put_str([0], "k"), "KeyK").append(0), "k")

put_str : List(U8), Str -> List(U8)
put_str = |bytes, text| {
	utf8 = text.to_utf8()
	n = utf8.len()
	bytes.concat([n.to_u8_wrap(), (n // 256).to_u8_wrap(), (n // 65536).to_u8_wrap(), (n // 16777216).to_u8_wrap()]).concat(utf8)
}

## A request id that no page issues.
never_issued : U64
never_issued = 2000000000

## The id of the holder in the middle of the in-flight table.
middle : EngineTurn.Mounted(st) -> U64
middle = |at| {
	live = Core.fx_live(at.page)
	live.get(live.len() // 2) ?? crash "effects-scaling: no request in flight"
}

## The id of the first holder, for a warm-up result.
first : EngineTurn.Mounted(st) -> U64
first = |at| Core.fx_live(at.page).first() ?? crash "effects-scaling: no request in flight"

## The id of the last of the `holders` requests. The cancelling site's own
## request, issued after them at mount, is the one behind it.
newest : EngineTurn.Mounted(st) -> U64
newest = |at| {
	live = Core.fx_live(at.page)
	live.get(live.len() - 2) ?? crash "effects-scaling: no request in flight"
}

## Mount the page of `op` at `size` along `axis`, warm it up as a session
## would have (an earlier turn of the same kind), and aim at the measured
## turn.
mounted : Op, Axis -> (U64 -> EngineTurn.Mounted(_))
mounted = |op, axis| weighing(op, axis, 0)

weighing : Op, Axis, U64 -> (U64 -> EngineTurn.Mounted(_))
weighing = |op, axis, weight| |size| {
	page = program({ ..shape_of(op, axis, size), weight })
	match op {
		Admit if axis == Waiting => EngineTurn.mount(page, { before: ["fill", "post"], aimed: "post" })
		Dispose | Remove if axis == Waiting => EngineTurn.mount(page, { before: ["fill"], aimed: "dispose" })
		Cancel if axis == Waiting => EngineTurn.mount(page, { before: ["fill"], aimed: "cancel" })
		Deliver if axis == Waiting => {
			at = EngineTurn.mount(page, { before: ["fill"], aimed: "post" })
			warm = EngineTurn.turn(EngineTurn.result(at, newest(at), answer(Bool.True)))
			EngineTurn.result(warm, newest(warm), answer(Bool.True))
		}
		Mix => EngineTurn.mount(page, { before: [], aimed: "mix" })
		Posts if axis == Waiting => EngineTurn.mount(page, { before: [], aimed: "posts" })
		Late => {
			at = EngineTurn.mount(page, { before: ["ask", "dispose"], aimed: "admit" })
			EngineTurn.result(at, Core.fx_live(at.page).last() ?? crash "effects-scaling: no request in flight", answer(Bool.True))
		}
		Admit | Refuse => EngineTurn.mount(page, { before: ["admit"], aimed: "admit" })
		Cancel => EngineTurn.mount(page, { before: ["admit"], aimed: "cancel" })
		Dispose | Remove => EngineTurn.mount(page, { before: [], aimed: "dispose" })
		Supersede => EngineTurn.mount(page, { before: [], aimed: "supersede" })
		Focus => EngineTurn.mount(page, { before: ["focus"], aimed: "focus" })
		Key => EngineTurn.mount_on(page, { before: ["admit"], aimed: "keys", event: "keydown", payload: key_record })
		Stale => {
			at = EngineTurn.result(EngineTurn.mount(page, { before: [], aimed: "admit" }), never_issued, answer(Bool.True))
			EngineTurn.turn(at)
		}
		Oldest | Newest | Between => {
			at = EngineTurn.mount(page, { before: if (axis == Adopted) ["dispose"] else [], aimed: "admit" })
			warm = EngineTurn.turn(EngineTurn.result(at, middle(at), answer(Bool.True)))
			id = match op {
				Oldest => first(warm)
				Newest => newest(warm)
				_ => middle(warm)
			}
			EngineTurn.result(warm, id, answer(Bool.True))
		}
		NextToLast | Last => {
			at = EngineTurn.mount(page, { before: [], aimed: "admit" })
			jobs = Core.fx_live(at.page).take_first(if (op == Last) size else size - 1)
			warm = jobs.drop_last(1).fold(at, |held, id| EngineTurn.turn(EngineTurn.result(held, id, answer(Bool.True))))
			EngineTurn.result(warm, jobs.last() ?? crash "effects-scaling: no request in flight", answer(Bool.True))
		}
		Together | Posts => {
			at = EngineTurn.mount(page, { before: [], aimed: "admit" })
			EngineTurn.answers(at, Core.fx_live(at.page).take_first(size), answer(Bool.True))
		}
		Deliver | Tick => {
			final = op == Deliver
			at = EngineTurn.mount(page, { before: [], aimed: "admit" })
			warm = EngineTurn.turn(EngineTurn.result(at, first(at), answer(final)))
			EngineTurn.result(warm, middle(warm), answer(final))
		}
	}
}

## What the measured turn must do to the effect counters, at any size.
Counts : { issued : U64, delivered : U64, stale : U64, refused : U64, cancelled : U64, live : U64, reparented : U64, skipped : U64, waited : U64, dropped : U64, waiting : U64 }

expected : Op, Shape, Counts -> Counts
expected = |op, shape, c| match op {
	Admit if shape.owner == OnPost => { ..c, waited: c.waited + 1, waiting: c.waiting + 1 }
	Deliver if shape.owner == OnPost => { ..c, delivered: c.delivered + 1, issued: c.issued + 1, waiting: c.waiting - 1 }
	Cancel if shape.owner == OnPost => { ..c, cancelled: c.cancelled + 1, issued: c.issued + 1, waiting: c.waiting - 1 }
	Remove if shape.owner == OnPost => { ..c, cancelled: c.cancelled + 7, live: c.live - 7, dropped: c.dropped + c.waiting, waiting: 0 }
	# One of the 8 slots is the cancelling site's.
	Posts if shape.posts => { ..c, delivered: c.delivered + shape.holders, issued: c.issued + shape.holders }
	Mix | Posts => { ..c, issued: c.issued + 7, live: c.live + 7, waited: c.waited + shape.holders - 7, waiting: c.waiting + shape.holders - 7 }
	Late => { ..c, delivered: c.delivered + 1, issued: c.issued + 7, live: c.live + 6, waited: c.waited + shape.holders - 7, waiting: c.waiting + shape.holders - 7 }
	Admit => { ..c, issued: c.issued + 1, live: c.live + 1 }
	Deliver | Oldest | Newest | Between | NextToLast | Last => { ..c, delivered: c.delivered + 1, live: c.live - 1 }
	Together => { ..c, delivered: c.delivered + shape.holders, live: c.live - shape.holders }
	Cancel => { ..c, cancelled: c.cancelled + 1, live: c.live - 1 }
	Stale => { ..c, stale: c.stale + 1 }
	Tick => { ..c, delivered: c.delivered + 1 }
	Refuse => { ..c, refused: c.refused + 1, delivered: c.delivered + 1 }
	Dispose => { ..c, reparented: c.reparented + shape.holders }
	Remove | Supersede => { ..c, cancelled: c.cancelled + shape.holders, live: c.live - shape.holders }
	Focus | Key => c
}

## Crash unless the turn moves the effect counters by exactly `expected`.
counts_hold : Op, Axis, U64 -> {}
counts_hold = |op, axis, size| {
	page = mounted(op, axis)(size)
	before = Core.fx_stats(page.page)
	after = Core.fx_stats(EngineTurn.turn(page).page)
	want = expected(op, shape_of(op, axis, size), before)
	if after != want {
		crash "${label(op, axis)}: counters ${Str.inspect(after)} after the turn at ${size.to_str()}, expected ${Str.inspect(want)}"
	}
	{}
}

op_name : Op -> Str
op_name = |op| match op {
	Admit => "admit"
	Deliver => "deliver"
	Cancel => "cancel"
	Stale => "stale"
	Tick => "tick"
	Refuse => "refuse"
	Dispose => "dispose"
	Remove => "remove"
	Supersede => "supersede"
	Focus => "focus"
	Key => "key"
	Oldest => "oldest"
	Newest => "newest"
	Between => "between"
	NextToLast => "next-to-last"
	Last => "last"
	Together => "together"
	Mix => "mix"
	Posts => "posts"
	Late => "late"
}

axis_name : Axis -> Str
axis_name = |axis| match axis {
	Flight => "in-flight"
	Layers => "layers"
	Sites => "sites"
	Watched => "watched"
	Latest => "latest"
	Kept => "kept"
	Resource => "resource"
	Gathered => "gathered"
	Adopted => "adopted"
	Waiting => "waiting"
}

label : Op, Axis -> Str
label = |op, axis| "effects-scaling ${op_name(op)}-${axis_name(axis)}"

## A page whose requests each write a cell that an effect site watches through a
## `map` whose value has the size of the page, as an app that maps a table does.
## The site plans nothing. A click on `draw` writes a text of 32 bytes for each of `size`.
watching : U64 -> Engine.Program(_)
watching = |size| Engine.program_store(
	{ max_inflight: 8 },
	|| started(Bool.False),
	|| Engine.element(
		"div",
		[],
		[
			button("admit", [cells.asked.update(|a| a + 1)]),
			button("draw", [cells.drawn.update(|on| !on)]),
			Engine.text_s(cells.drawn.signal().map(|on| Str.repeat(if (on) "x" else "y", 32 * size))),
			Engine.text_s(cells.got.signal().map(U64.to_str)),
			Engine.watch(Engine.const(0.U64), |_| List.repeat(ask(Bool.False, Bool.False), 4), counted({})),
			Engine.watch_changes(cells.got.signal().map(|got| names(size).append(got.to_str())), |_| [], Engine.ignore({})),
		],
	),
)

## One answer that shares its turn with no other costs what it does in a turn of
## its own: the same evaluations, and at most 1,024 more bytes, whatever the
## size. The record of what the turn's answers wrote is boxed three times, at
## the start and the end of the answer and at the settle, for 576 bytes. The
## rest is two masks and this harness's own loop.
## A question to the sites that no answer follows would evaluate the map again,
## and the engine counts what a question reads.
alone! : U64 => {}
alone! = |size| {
	aim = |shares| {
		at = EngineTurn.mount(watching(size), { before: [], aimed: "admit" })
		id = first(at)
		if (shares) EngineTurn.answers(at, [id], answer(Bool.True)) else EngineTurn.result(at, id, answer(Bool.True))
	}
	own = EngineTurn.work(aim(Bool.False))
	shared = EngineTurn.work(aim(Bool.True))
	if own.evals == 0 or shared != own {
		crash "effects-scaling alone: work differs at ${size.to_str()}: ${Str.inspect(shared)} for one collected answer, ${Str.inspect(own)} in a turn of its own"
	}
	own_bytes = measured!(aim(Bool.False)).requested_bytes
	shared_bytes = measured!(aim(Bool.True)).requested_bytes
	if shared_bytes > own_bytes + 1024 {
		crash "effects-scaling alone: bytes grew: one collected answer at ${size.to_str()} requested ${shared_bytes.to_str()} bytes, ${own_bytes.to_str()} in a turn of its own"
	}
	{}
}

## A turn that draws a long text requests no more after answers that were collected.
## They write their commands into a buffer of the page's own, and the settle hands
## that to the host for the one that the host held. A page that let one of the two
## go would grow it again in each such turn.
draws! : U64 => {}
draws! = |size| {
	after = |answered| {
		at = EngineTurn.mount(watching(size), { before: ["draw", "draw"], aimed: "draw" })
		click = at.event
		settled = |was| { ..EngineTurn.turn(EngineTurn.answers(was, [first(was)], answer(Bool.True))), event: click }
		var $page = at
		if answered {
			# The buffers of the mount can still be held here, so these rounds replace them,
			# and each of the two that are left has held such a text.
			for _ in 0.U64..<3 {
				$page = EngineTurn.turn(settled($page))
			}
			$page = settled($page)
		}
		$page
	}
	own = measured!(after(Bool.False)).requested_bytes
	mixed = measured!(after(Bool.True)).requested_bytes
	if mixed > own {
		crash "effects-scaling draws: bytes grew: a turn at ${size.to_str()} requested ${mixed.to_str()} bytes after a collected answer, ${own.to_str()} after none"
	}
	{}
}

test! : Input => Fuzz.Outcome
test! = |{ op, axis: drawn, size }| {
	# Only `watch_latest`, `resource` and `gather` give up what they wait for when
	# their value changes, and only a `gather` ends. `keep_current`
	# and `gather` take no subscription.
	axis = match (op, drawn) {
		(NextToLast, _) => Gathered
		(Last, _) => Gathered
		(Together, Flight) => Flight
		(Together, Layers) => Layers
		(Together, Watched) => Watched
		(Together, Resource) => Resource
		(Together, _) => Gathered
		(_, Layers) => Resource
		(Supersede, Resource) => Resource
		(Supersede, Gathered) => Gathered
		(Supersede, _) => Latest
		(Tick, Kept) => Watched
		(Tick, Gathered) => Watched
		(Admit, Waiting) => Waiting
		(Deliver, Waiting) => Waiting
		(Cancel, Waiting) => Waiting
		(Dispose, Waiting) => Waiting
		(Remove, Waiting) => Waiting
		(Mix, _) => Waiting
		(Posts, Flight) => Flight
		(Posts, _) => Waiting
		(Late, _) => Waiting
		(_, Waiting) => Flight
		_ => drawn
	}
	counts_hold(op, axis, size)
	counts_hold(op, axis, 4 * size)
	if op == Together and axis == Flight {
		alone!(size)
		alone!(4 * size)
		draws!(size)
		draws!(4 * size)
	}
	if op == Oldest or op == Newest or op == Between or op == NextToLast or op == Last {
		releases!(op, axis, { size: size.min(64), requests: 1 })
	} else if (op == Remove or op == Supersede) and axis != Sites or op == Together {
		releases!(op, axis, { size: size.min(64), requests: size.min(64) })
	}
	if op == Posts {
		even!(label(op, axis), size, mounted(op, axis))
	} else if op == Dispose or op == Remove or op == Supersede or op == Last or op == Together or op == Mix or op == Late {
		linear!(label(op, axis), size, mounted(op, axis))
	} else {
		# A `gather` shows how many jobs work.
		commands = if (axis == Gathered or axis == Waiting or axis != Sites and (op == Admit or op == Cancel)) Any else Same
		EngineTurn.gate!({ name: label(op, axis), n: size, setup: mounted(op, axis), bytes: Flat(slack(axis)), commands })
	}
}

## The bytes that a turn may request beyond those at a quarter of the size.
## An owner finds and takes a request through the forks above it in an index
## (`IdIndex`), of 72 bytes each. Four times the requests put two more forks
## on that path, or three: an id whose neighbours are not in the tree has a
## shorter path than most, and just below a power of two that can be the
## smaller page's alone.
slack : Axis -> U64
slack = |axis| match axis {
	Watched | Latest | Kept | Resource | Gathered | Adopted | Waiting => 216
	Flight | Layers | Sites => 64
}

## Crash unless the turn releases what the readers of the requests that it
## answers or cancels held, whatever else their owner still waits for. An
## app's reader can hold a file or a database.
releases! : Op, Axis, { size : U64, requests : U64 } => {}
releases! = |op, axis, { size, requests }| {
	weight = 16384.U64
	stats = measured!(weighing(op, axis, weight)(size))
	if stats.exit_live_bytes + requests * weight - weight // 2 > stats.entry_live_bytes {
		crash "${label(op, axis)}: retained a request that it ended at ${size.to_str()}: ${stats.entry_live_bytes.to_str()} bytes live before the turn and ${stats.exit_live_bytes.to_str()} after"
	}
	{}
}

## A turn whose budget is linear in the size: at 4n it must request, and
## leave retained, less than six times the bytes it did at n, beside 256 bytes
## a request (the scope that a turn removes gives back a fixed amount, which
## at a small n hides what its orphans keep; list growth
## steps in `dispose_block`'s orphan list put linear work in 4–6×, as in
## `row-mount-scaling` and `table-write-scaling`, while a quadratic turn
## requests about sixteen times; the `bench` workload holds instructions to
## `Linear` across 128..2,048). The failures name the rules the scaling
## task's known-defect markers match.
linear! : Str, U64, (U64 -> EngineTurn.Mounted(st)) => Fuzz.Outcome
linear! = |name, n, setup| {
	small = measured!(setup(n))
	large = measured!(setup(4 * n))
	if kept(large) >= 6 * kept(small) + 256 * 4 * n {
		crash "${name}: retained ${kept(large).to_str()} bytes after a turn at ${(4 * n).to_str()} against ${kept(small).to_str()} at ${n.to_str()}, beyond Below(6)"
	}
	if large.requested_bytes >= 6 * small.requested_bytes {
		crash "${name}: bytes grew: a turn at ${(4 * n).to_str()} requested ${large.requested_bytes.to_str()} bytes against ${small.requested_bytes.to_str()} at ${n.to_str()}, beyond Below(6)"
	}
	Fuzz.keep
}

## A turn of `k` posts costs the same for each, however many there are. The other
## work of a post hides a list that each of them copies from `linear!` until
## there are many, so a post may cost at most a quarter more at four times the size.
even! : Str, U64, (U64 -> EngineTurn.Mounted(st)) => Fuzz.Outcome
even! = |name, n, setup| {
	small = measured!(setup(n)).requested_bytes
	large = measured!(setup(4 * n)).requested_bytes
	if large > 5 * small {
		crash "${name}: bytes grew: a turn at ${(4 * n).to_str()} requested ${large.to_str()} bytes against ${small.to_str()} at ${n.to_str()}, beyond Below(5)"
	}
	linear!(name, n, setup)
}

## One measured turn; the page it leaves is released after the measurement.
measured! : EngineTurn.Mounted(st) => Star.Stats
measured! = |m| {
	measurement = Star.start_measure!("turn")
	after = EngineTurn.turn(m)
	stats = measurement.finish!()
	if after.buf.len() == 0 {
		crash "${label(Dispose, Flight)}: the disposal drew nothing"
	} else stats
}

kept : Star.Stats -> U64
kept = |stats| if (stats.exit_live_bytes > stats.entry_live_bytes) stats.exit_live_bytes - stats.entry_live_bytes else 0

## The ops measured along each axis: k requests in flight, n unrelated sites.
cases : List((Op, Axis))
cases = [Admit, Deliver, Cancel, Stale, Tick, Refuse, Dispose].map(|op| (op, Flight)).concat([Admit, Deliver, Cancel, Stale, Tick, Refuse, Focus, Key].map(|op| (op, Sites))).concat(owned_cases).concat(ended_cases)

## One owner of k requests: its oldest, its newest and one between them are
## answered. With several workers most answers are between: they overtake others.
owned_cases : List((Op, Axis))
owned_cases = [(Oldest, Watched), (Newest, Watched), (Between, Watched), (Oldest, Latest), (Newest, Latest), (Between, Latest), (Oldest, Kept), (Newest, Kept), (Between, Kept), (Oldest, Resource), (Newest, Resource), (Between, Resource), (Oldest, Gathered), (Newest, Gathered), (Between, Gathered), (Oldest, Adopted), (Newest, Adopted), (Between, Adopted)]

## One owner of k requests is disposed or gets a new value.
ended_cases : List((Op, Axis))
ended_cases = [Watched, Latest, Kept, Resource, Gathered].map(|axis| [(Dispose, axis), (Remove, axis)]).join().concat([(Remove, Flight), (Posts, Flight), (Supersede, Latest), (Supersede, Resource), (Supersede, Gathered), (NextToLast, Gathered), (Last, Gathered)]).concat([Flight, Layers, Watched, Resource, Gathered].map(|axis| (Together, axis))).concat([Admit, Deliver, Cancel, Dispose, Remove, Mix, Posts, Late].map(|op| (op, Waiting)))

## Example sizes: small along `Flight`, where every holder is a site that
## mounts and a request in flight, and larger along `Sites`. `together` takes
## more answers, because the bytes of each hide a small copy for every
## earlier one until there are many, and `posts` makes more for the same reason.
example_size : Op, Axis -> U64
example_size = |op, axis| match axis {
	_ if op == Together or op == Posts => 256
	Flight | Layers | Watched | Latest | Kept | Resource | Gathered | Adopted | Waiting => 64
	Sites => 256
}

## The posts at 64 too. The turns of one owner also at the ends of the range, 16 and 64, and 1,024
## and 4,096 requests, and where four times as many add most forks (`slack`).
ends : List({ op : Op, axis : Axis, size : U64 })
ends = [16, 62, 1024].fold([], |all, size| all.concat(owned_cases.map(|(op, axis)| { op, axis, size }))).concat([Waiting, Flight].map(|axis| { op: Posts, axis, size: 64 }))

fuzz_target = Fuzz.target_with!({
	name: "effects-scaling",
	examples: cases.map(|(op, axis)| Fuzz.example({ name: "${op_name(op)}-${axis_name(axis)}", revision: "1", make: || { op, axis, size: example_size(op, axis) } })).concat(ends.map(|input| Fuzz.example({ name: "${op_name(input.op)}-${axis_name(input.axis)}-${input.size.to_str()}", revision: "1", make: || input }))),
	generator: {
		op: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 18 {
				0 => Admit
				1 => Deliver
				2 => Cancel
				3 => Stale
				4 => Tick
				5 => Refuse
				6 => Oldest
				7 => Newest
				8 => Between
				9 => Remove
				10 => Supersede
				11 => Last
				12 => NextToLast
				13 => Together
				14 => Mix
				15 => Late
				16 => Posts
				_ => Dispose
			},
		),
		axis: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 10 {
				0 => Flight
				1 => Sites
				2 => Watched
				3 => Latest
				4 => Kept
				5 => Resource
				6 => Gathered
				7 => Layers
				8 => Waiting
				_ => Adopted
			},
		),
		size: Fuzz.u64_in(8, 128),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## The sizes a workload sweeps.
sizes : Axis -> List(U64)
sizes = |axis| match axis {
	Flight | Layers | Watched | Latest | Kept | Resource | Gathered | Adopted | Waiting => [128, 256, 512, 1024, 2048]
	Sites => EngineTurn.sizes
}

## The ceiling of each turn's retired instructions, from the budget.
growth : Op, Axis -> Target.Growth
growth = |op, axis| match op {
	Admit | Deliver | Cancel if axis == Waiting => Logarithmic
	Dispose | Remove | Supersede | Last | Together | Mix | Posts | Late => Linear
	Oldest | Newest | Between | NextToLast => Logarithmic
	_ => Constant
}

bench_workloads : List(Target)
bench_workloads = cases.map(|(op, axis)| EngineTurn.workload({ name: "effects ${op_name(op)}-${axis_name(axis)}", cases: sizes(axis), setup: mounted(op, axis), max_growth: growth(op, axis) }))

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzEffectsScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

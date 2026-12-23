import engine.Core
import engine.EngineHost
import engine.EntryRoutes
import engine.TableCore exposing [Table]
import pf.Dom
import star.Fuzz
import star.Model
import star.Star

## Exercise a fixed-start program through its ordinary driver calls. The
## model keeps its own store, pending ids, ready state and turn counts.
Input : { entry : U8, events : List(U8) }

Event : [Click, Clear, Incoming(U8), Answer, Opportunity]

ModelState : {
	initial_seen : Bool,
	count : U64,
	row : U64,
	handles : List(U64),
	ready : Bool,
	built : Bool,
	open : Bool,
	next : U64,
	pending : List(U64),
	waiting : U64,
	tickets : U64,
	answers : U64,
	turns : U64,
	dirty : U64,
}

Harness(st) := { page : EngineHost.App(st), dom : Dom.Model, model : ModelState, correct_store : Bool }.{
	# Model.apply checks every transition. Equality is used only for its
	# test for a resting state after the generated path.
	is_eq : Harness(st), Harness(st) -> Bool
	is_eq = |before, after| before.model == after.model and before.correct_store == after.correct_store
}

IncomingData : { delta : U64, handles : List(EngineHost.HostHandle) }

decode_ingress : EngineHost.IngressPhase, List(U8), List(EngineHost.HostHandle) -> Try(IncomingData, Str)
decode_ingress = |phase, bytes, handles| match bytes {
	[] if phase == Initial and handles.is_empty() => Ok({ delta: 0, handles })
	[delta, count] if count.to_u64() == handles.len() and handles.all(|held| (held.token() // 65536) % 256 == 1) => Ok({ delta: delta.to_u64(), handles })
	_ => Err("test platform record disagrees with the staged handles")
}

service : U64 -> Core.Ask({}, [Refused])
service = |delta| EngineHost.service_ask(
	{
		kind: 900,
		payload: [delta.to_u8_wrap()],
		handles: [],
		policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
		local_refusal: None,
	},
	|outcome| match outcome {
		Answered({ tag: 1, payload: [], handles: [] }) => Ok({})
		Refused => Err(Refused)
		_ => crash "contract: malformed synthetic service result"
	},
)

effect_node : U32
effect_node = 4294967295

## Entry 1 can arrive by index or by the pathname carried in section 14.
boot : U8 -> { bytes : List(U8), entry : U8 }
boot = |mode| match mode % 3 {
	0 => { bytes: [], entry: 0 }
	1 => {
		root_record = [13, 12, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0].concat("div".to_utf8())
		{ bytes: root_record.concat([14, 6, 0, 0, 0, 1, 0, 1, 0, 0, 0]), entry: 1 }
	}
	_ => {
		root_record = [13, 12, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0].concat("div".to_utf8())
		{ bytes: root_record.concat([14, 15, 0, 0, 0, 1, 0, 255, 255, 255, 255, 5, 0, 0, 0]).concat("/note".to_utf8()), entry: 1 }
	}
}

locator : Dom.Model, Str -> U64
locator = |dom, label| Dom.find(dom, dom.root, |node| Dom.attr_of(node, "data-test") == label) ?? crash "root ingress fixture lost ${label}"

click : EngineHost.Driver(st), Harness(st), Str -> (EngineHost.App(st), List(U8), List(U8))
click = |driver, { page, dom, .. }, label| {
	button = Dom.target(dom, locator(dom, label), "click", True) ?? crash "fixture lost its event route"
	(driver.event)(page, [], [], button.node, button.handler, [])
}

advance : { driver : EngineHost.Driver(st), check : (EngineHost.App(st), ModelState -> Bool), harness : Harness(st), event : Event } -> Harness(st)
advance = |{ driver, check, harness, event }| {
	{ page, dom, model, .. } = harness
	{ next_page: after_page, frame: batch, expected: oracle } = match event {
		Click => {
			(next_page, frame, _) = click(driver, harness, "make-ready")
			{ next_page, frame, expected: { ..model, count: model.count + 3, open: !model.open, ready: True, turns: model.turns + 1, dirty: model.dirty + 3 } }
		}
		Clear => {
			(next_page, frame, _) = click(driver, harness, "clear")
			{ next_page, frame, expected: { ..model, handles: [], turns: model.turns + 1, dirty: model.dirty + 1 } }
		}
		Opportunity => match Core.startup_opportunity(page) {
			None => { next_page: page, frame: [], expected: model }
			Some(generation) => {
				(next_page, frame) = Core.take_cmds(Core.opportunity(page, generation), [])
				{ next_page, frame, expected: { ..model, built: True, turns: model.turns + 1 } }
			}
		}
		Answer => {
			id = model.pending.first() ?? 0
			(next_page, frame, _) = (driver.answer)(page, [], [], id, [32, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0], [])
			# The slot goes to the first post that waits, which takes its id only now.
			sent = if (model.waiting > 0) 1 else 0
			left = model.pending.drop_first(1)
			expected = if (id == 0) model else { ..model, pending: if (sent == 1) left.append(model.next) else left, next: model.next + sent, waiting: model.waiting - sent, answers: model.answers + 1, turns: model.turns + 1, dirty: model.dirty + 1 }
			{ next_page, frame, expected }
		}
		Incoming(value) => {
			first = !model.initial_seen
			count = (value % 4).to_u64()
			empty = first and value == 0
			base = (model.turns + 1) * 16777216 + 65536
			var $tokens = []
			for i in (0.U64).until(count) {
				$tokens = $tokens.append(base + i)
			}
			record = if (empty) [] else [value, count.to_u8_wrap()]
			(next_page, frame, _) = (driver.ingress)(page, [], [], if (first) 0 else 1, record, $tokens.map(Box.box))
			if frame.first() != Ok(1) {
				crash "root occurrence did not mark its view transition"
			}
			waits = if (model.pending.len() >= 4) 1 else 0
			expected = {
				..model,
				initial_seen: True,
				count: model.count + value.to_u64(),
				row: value.to_u64(),
				handles: $tokens,
				ready: value % 2 == 0,
				next: model.next + 1 - waits,
				pending: if (waits == 0) model.pending.append(model.next) else model.pending,
				waiting: model.waiting + waits,
				tickets: model.tickets + 3,
				turns: model.turns + 1,
				dirty: model.dirty + 5,
			}
			{ next_page, frame, expected }
		}
	}
	applied = Dom.apply_full(dom, batch)
	match event {
		Incoming(value) => {
			focus = applied.fx.any(
				|cmd| match cmd {
					Ref({ action: Focus(1), .. }) => True
					_ => False
				},
			)
			issued = applied.fx.keep_if(
				|cmd| match cmd {
					ServiceAsk(_) | ServiceWait(_) => True
					_ => False
				},
			)
			request = |id| { id, kind: 900, progress_ms: 0, tokens: [], payload: [value] }
			# Each of a post's three requests takes a ticket, whether or not it waits.
			want = if (model.pending.len() < 4) ServiceAsk(request(model.next)) else ServiceWait(request(model.tickets + 3))
			if !focus or issued != [want] {
				crash "root occurrence did not settle its named focus and outbox work: focus ${Str.inspect(focus)}, ${Str.inspect(issued)}, expected ${Str.inspect(want)}"
			}
		}
		_ => {}
	}
	Harness.{ page: after_page, dom: applied.dom, model: oracle, correct_store: check(after_page, oracle) }
}

run : Input -> {}
run = |{ entry, events }| {
	empty_handles : List(EngineHost.HostHandle)
	empty_handles = []
	rows = Table.from_list([{ key: 1.U64, row: 0.U64 }]) ?? crash "fixture table has a duplicate key"
	store = Core.store_of(
		{},
		{
			count: Core.cell(0.U64),
			ready: Core.cell(False),
			open: Core.cell(False),
			held: Core.cell(empty_handles),
			rows: Core.table(rows),
			posts: Core.outbox_cell({}),
			answers: Core.cell(0.U64),
		}.Core.Cells,
	)
	cells = store.cells()
	sender = cells.posts.sent_by(
		Core.on_post(
			|delta| [Core.command(ViewTransition(["open"])), Core.command(Focus("open")), service(delta)],
			Core.store_reaction(|_, _| [cells.answers.update(|value| value + 1)]),
		),
	)
	element = |_| {
		reply = Core.store_reaction(|_, _| [cells.answers.update(|value| value + 1)])
		initial_job = Core.watch(Core.const(0.U64), |value| [service(value)], reply)
		Core.element(
			"main",
			[],
			[
				Core.element("button", [Core.attr("data-test", "make-ready"), Core.ref("open"), Core.on("click", Core.store_handler(|_| [cells.count.update(|value| value + 3), cells.ready.set(True), cells.open.update(|old| !old)]))], []),
				Core.element("button", [Core.attr("data-test", "clear"), Core.on("click", Core.store_handler(|_| [cells.held.set([])]))], []),
				Core.element("span", [Core.attr("data-test", "count")], [Core.text_s(cells.count.signal().map(U64.to_str))]),
				Core.element("span", [Core.attr("data-test", "ready")], [Core.placeholder(cells.ready.signal(), Core.text("waiting"), || Core.text("ready"))]),
				Core.when(cells.open.signal(), || Core.controlled_dialog({ label: "Ingress", open: Core.const(True), on_close: Core.store_handler(|_| [cells.open.set(False)]), modal: Modal, attrs: [Core.attr("data-test", "dialog")], children: [] }), || Core.text("")),
				Core.element(
					"div",
					[Core.attr("data-test", "rows")],
					[Core.table_view(cells.rows, { query: Core.const({}), window: Core.const({ start: 0, count: 5 }), plan: |_| { keep: |_, _| True, sort: |key, _| key } }, |_, row| Core.element("span", [], [Core.text_s(row.signal().map(U64.to_str))]))],
				),
				initial_job,
			],
		)
	}
	entries = EntryRoutes.make({}, [{ path: EntryRoutes.Path.from_str("/") ?? crash "fixture path", route: 0.U8 }, { path: EntryRoutes.Path.from_str("/note") ?? crash "fixture path", route: 1 }])
	program = Core.program_startup_raw(
		{ max_inflight: 4 },
		entries,
		{ check: |_| {}, start: |route| store.with_initial(cells.count, route.to_u64()).sending([sender]).initial(), view: element },
	)
	driver = Core.driver(
		Core.with_root_ingress(
			program,
			{
				expect_initial: True,
				decode: decode_ingress,
				handler: Core.store_handler(
					|{ delta, handles }| [
						cells.count.update(|value| value + delta),
						cells.ready.set(delta % 2 == 0),
						cells.rows.update(|current| current.put(1, delta)),
						cells.held.set(handles),
						cells.posts.post(delta),
					],
				),
			},
		),
	)
	start = boot(entry)
	(cold, initial_frame, _) = (driver.init)(start.bytes)
	initial = Dom.apply_full(Dom.new({}), initial_frame)
	(ready, committed, _) = (driver.event)(cold, [], [], effect_node, 0, [254])
	dom = Dom.apply_full(initial.dom, committed).dom
	check = |page, expected| {
		(state_data, _) = Core.split(page)
		(cells.count.get)(state_data) == expected.count and
			(cells.ready.get)(state_data) == expected.ready and
				(cells.open.get)(state_data) == expected.open and
					(cells.rows.get)(state_data).get(1) == Ok(expected.row) and
						(cells.held.get)(state_data).map(EngineHost.HostHandle.token) == expected.handles and
							(cells.answers.get)(state_data) == expected.answers
	}
	first = {
		initial_seen: False,
		count: start.entry.to_u64(),
		row: 0,
		handles: [],
		ready: False,
		built: False,
		open: False,
		next: 2,
		pending: [1],
		waiting: 0,
		tickets: 0,
		answers: 0,
		turns: 0,
		dirty: 0,
	}
	machine = {
		init: Harness.{ page: ready, dom, model: first, correct_store: check(ready, first) },
		enabled: |_| [Click, Clear, Answer, Opportunity],
		step: |harness, event| advance({ driver, check, harness, event }),
		rules: [
			Model.always("store writes agree with the reference and settle", |{ page, correct_store, .. }| correct_store and Core.settled(page).is_ok()),
			Model.always(
				"pending requests, readiness and turn counters agree",
				|{ page, model, .. }| {
					work = Core.work_counters(page)
					actual = { pending: Core.fx_live(page), waiting: work.get(61), turns: work.get(30), dirty: work.get(27), ready: Core.startup_opportunity(page) != None }
					expected = { pending: model.pending, waiting: Ok(model.waiting), turns: Ok(model.turns), dirty: Ok(model.dirty), ready: model.ready and !model.built }
					if actual != expected {
						crash "root ingress work ${Str.inspect(actual)} expected ${Str.inspect(expected)}"
					}
					True
				},
			),
			Model.always(
				"the independently applied DOM agrees with the reference",
				|{ dom: picture, model, .. }| {
					Dom.text_of(picture, locator(picture, "count")) == model.count.to_str() and
						Dom.text_of(picture, locator(picture, "rows")) == model.row.to_str() and
							Dom.text_of(picture, locator(picture, "ready")) == (if (model.built) "ready" else "waiting") and
								Dom.find(picture, picture.root, |node| Dom.attr_of(node, "data-test") == "dialog").is_ok() == model.open
				},
			),
		],
	}
	path = events.take_first(48).map(
		|byte| match byte % 7 {
			0 => Click
			1 => Clear
			2 => Answer
			3 => Opportunity
			_ => Incoming(byte // 7)
		},
	)
	ran = Model.apply(machine, path)
	if ran.verdict != Completed {
		crash "root ingress violated ${Str.inspect(ran.verdict)} after ${Str.inspect(ran.trace)}"
	}
	{}
}

test! : List(U8) => Fuzz.Outcome
test! = |bytes| {
	input = { entry: bytes.first() ?? 0, events: bytes.drop_first(1) }
	measurement = Star.start_measure!("root ingress and retained handles")
	run(input)
	{ entry_live_allocs, entry_live_bytes, exit_live_allocs, exit_live_bytes, .. } = measurement.finish!()
	if entry_live_allocs != exit_live_allocs or entry_live_bytes != exit_live_bytes {
		crash "root-ingress allocation balance changed for ${Str.inspect(input)}"
	}
	Fuzz.keep
}

FuzzRootIngressProperty := [].{
	target = Fuzz.target_with!({
		name: "root-ingress",
		generator: Fuzz.raw_bytes,
		examples: [
			Fuzz.saved({ name: "acknowledge-then-ordinary-work-before-empty-initial", revision: "1", bytes: [0, 0, 2, 3, 4, 11, 1] }),
			Fuzz.saved({ name: "fixed-entry-index", revision: "1", bytes: [1, 4, 3, 2] }),
			Fuzz.saved({ name: "pathname-modal-handle-and-wait-at-the-cap", revision: "1", bytes: [2, 0, 25, 18, 11, 18, 4, 3, 2, 1, 0] }),
		],
		test!,
		show: Str.inspect,
	})
}

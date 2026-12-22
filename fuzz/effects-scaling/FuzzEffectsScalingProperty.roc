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
## - `oldest`, `newest`: the answer of the first or the last of the k
##   requests that one site owns (`watch` and `watch_latest`), or that one
##   ancestor adopted from a scope disposed before the turn;
## - `focus`: a `Focus` command naming one reference among n;
## - `key`: a document key delivered with n rows mounted.
##
## Along `Flight` each holder is a site with one request. Along `Watched`,
## `Latest` and `Adopted` one owner holds all k, so the turn also has to find
## and take the request among those its owner still waits for.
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
## lookup ("Mount, rename, dispose or resolve a reference"), a document key
## O(live document-key handlers), at most 32.
##
## The property measures each turn at a size and four times it: the same
## commands (where k grows, `admit` and `cancel` name a request id that
## follows k, and are not compared), no more retained and at most a fixed
## 64 more bytes requested; `dispose` requests and retains less than five
## times as many bytes at 4k (its orphans are carried to the ancestor). At
## both sizes the effect counters move by exactly what the turn did
## (`dispose` reparents exactly k). The workloads fit retired instructions
## over five sizes against the budget's class.
Op : [Admit, Deliver, Cancel, Stale, Tick, Refuse, Dispose, Focus, Key, Oldest, Newest]

Axis : [Flight, Sites, Watched, Latest, Adopted]

Input : { op : Op, axis : Axis, size : U64 }

EffectsRoom := [EffectsRoom]

store = Engine.store(EffectsRoom.EffectsRoom, { asked: Engine.cell(0.U64), stop: Engine.cell(Bool.False), show: Engine.cell(Bool.True), got: Engine.cell(0.U64), focus: Engine.cell(0.U64) }.Engine.Cells)

cells = store.cells()

## The page's shape: `holders` requests in flight from mount, subscriptions
## or one-shots kept on disposal, `rows` unrelated rows, and the cap.
Shape : { holders : U64, owner : [Each, Watch, WatchLatest], rows : U64, sub : Bool, keep : Bool, cap : U64 }

## A request of the test platform's service 1000, which this harness
## answers itself: an answer with tag 1 and no payload.
ask : Bool, Bool -> Engine.Ask(U64, [Refused])
ask = |sub, keep| EngineHost.service_ask(
	{
		kind: 1000,
		payload: [],
		handles: [],
		policy: { dispose: if (keep) Keep else Cancel, supersede: Cancel, keep_current: Allow, delivery: if (sub) Subscription else OneShot, exclusive: 0 },
		local_refusal: None,
	},
	|outcome| match outcome {
		Answered({ tag: 1, payload: [], handles: [] }) => Ok(1)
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

button = |id, writes| Engine.element("button", [Engine.test_id(id), Engine.on("click", Engine.does(writes))], [])

holder = |shape, index| Engine.watch(Engine.const(index), |_| [ask(shape.sub, shape.keep)], counted({}))

## The holders' requests: a site for each, or all of them at one site.
held_by = |shape| {
	asks = |_| (0.U64).until(shape.holders).fold(List.with_capacity(shape.holders), |acc, _| acc.append(ask(shape.sub, shape.keep)))
	match shape.owner {
		Each => (0.U64).until(shape.holders).fold(List.with_capacity(shape.holders), |acc, i| acc.append(holder(shape, i)))
		Watch => [Engine.watch(Engine.const(0.U64), asks, counted({}))]
		WatchLatest => [Engine.watch_latest(Engine.const(0.U64), asks, counted({}))]
	}
}

names : U64 -> List(Str)
names = |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, i| acc.append("r${i.to_str()}"))

program : Shape -> Engine.Program(_)
program = |shape| Engine.program_store(
	{ max_inflight: shape.cap },
	|| store,
	|| Engine.element(
		"div",
		[],
		[
			button("admit", [cells.asked.update(|a| a + 1)]),
			button("cancel", [cells.stop.set(Bool.True)]),
			button("dispose", [cells.show.set(Bool.False)]),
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
		Flight | Watched | Latest | Adopted => (size, 8)
		Sites => (16, size)
	}
	sub = op == Tick
	keep = op == Dispose or axis == Adopted
	owner = match axis {
		Watched => Watch
		Latest => WatchLatest
		Flight | Sites | Adopted => Each
	}
	# The holders and the cancelling site are live after mount; a refusal
	# needs the table exactly full, every other op room for two admissions.
	cap = if (op == Refuse) holders + 1 else if (axis == Sites) 32 else holders + 8
	{ holders, owner, rows, sub, keep, cap }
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

## A request id far below the follow-up space that no page issues.
never_issued : U32
never_issued = 2000000000

## The id of the holder in the middle of the in-flight table.
middle : EngineTurn.Mounted(st) -> U32
middle = |at| {
	live = Core.fx_live(at.page)
	live.get(live.len() // 2) ?? crash "effects-scaling: no request in flight"
}

## The id of the first holder, for a warm-up result.
first : EngineTurn.Mounted(st) -> U32
first = |at| Core.fx_live(at.page).first() ?? crash "effects-scaling: no request in flight"

## The id of the last of the `holders` requests. The cancelling site's own
## request, issued after them at mount, is the one behind it.
newest : EngineTurn.Mounted(st) -> U32
newest = |at| {
	live = Core.fx_live(at.page)
	live.get(live.len() - 2) ?? crash "effects-scaling: no request in flight"
}

## Mount the page of `op` at `size` along `axis`, warm it up as a session
## would have (an earlier turn of the same kind), and aim at the measured
## turn.
mounted : Op, Axis -> (U64 -> EngineTurn.Mounted(_))
mounted = |op, axis| |size| {
	page = program(shape_of(op, axis, size))
	match op {
		Admit | Refuse => EngineTurn.mount(page, { before: ["admit"], aimed: "admit" })
		Cancel => {
			# Warm up the command buffer from mount with one no-op stale result
			# so the measured turn starts at steady-state buffer length.
			at = EngineTurn.mount(page, { before: [], aimed: "cancel" })
			warm = EngineTurn.turn(EngineTurn.result(at, never_issued, answer(Bool.True)))
			{ ..at, page: warm.page, buf: warm.buf, wbuf: warm.wbuf }
		}
		Dispose => EngineTurn.mount(page, { before: [], aimed: "dispose" })
		Focus => EngineTurn.mount(page, { before: ["focus"], aimed: "focus" })
		Key => EngineTurn.mount_on(page, { before: ["admit"], aimed: "keys", event: "keydown", payload: key_record })
		Stale => {
			at = EngineTurn.result(EngineTurn.mount(page, { before: [], aimed: "admit" }), never_issued, answer(Bool.True))
			EngineTurn.turn(at)
		}
		Oldest | Newest => {
			at = EngineTurn.mount(page, { before: if (axis == Adopted) ["dispose"] else [], aimed: "admit" })
			warm = EngineTurn.turn(EngineTurn.result(at, middle(at), answer(Bool.True)))
			EngineTurn.result(warm, if (op == Oldest) first(warm) else newest(warm), answer(Bool.True))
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
Counts : { issued : U64, delivered : U64, stale : U64, refused : U64, cancelled : U64, live : U64, reparented : U64, skipped : U64 }

expected : Op, Shape, Counts -> Counts
expected = |op, shape, c| match op {
	Admit => { ..c, issued: c.issued + 1, live: c.live + 1 }
	Deliver | Oldest | Newest => { ..c, delivered: c.delivered + 1, live: c.live - 1 }
	Cancel => { ..c, cancelled: c.cancelled + 1, live: c.live - 1 }
	Stale => { ..c, stale: c.stale + 1 }
	Tick => { ..c, delivered: c.delivered + 1 }
	Refuse => { ..c, refused: c.refused + 1, delivered: c.delivered + 1 }
	Dispose => { ..c, reparented: c.reparented + shape.holders }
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
	Focus => "focus"
	Key => "key"
	Oldest => "oldest"
	Newest => "newest"
}

axis_name : Axis -> Str
axis_name = |axis| match axis {
	Flight => "in-flight"
	Sites => "sites"
	Watched => "watched"
	Latest => "latest"
	Adopted => "adopted"
}

label : Op, Axis -> Str
label = |op, axis| "effects-scaling ${op_name(op)}-${axis_name(axis)}"

test! : Input => Fuzz.Outcome
test! = |{ op, axis, size }| {
	counts_hold(op, axis, size)
	counts_hold(op, axis, 4 * size)
	if op == Dispose {
		linear!(label(op, axis), size, mounted(op, axis))
	} else {
		commands = if (axis != Sites and (op == Admit or op == Cancel)) Any else Same
		EngineTurn.gate!({ name: label(op, axis), n: size, setup: mounted(op, axis), bytes: Flat(64), commands })
	}
}

## A turn whose budget is linear in the size: at 4n it must request, and
## leave retained, less than six times the bytes it did at n (list growth
## steps in `dispose_block`'s orphan list put linear work in 4–6×, as in
## `row-mount-scaling` and `table-write-scaling`, while a quadratic turn
## requests about sixteen times; the `bench` workload holds instructions to
## `Linear` across 128..2,048). The failures name the rules the scaling
## task's known-defect markers match.
linear! : Str, U64, (U64 -> EngineTurn.Mounted(st)) => Fuzz.Outcome
linear! = |name, n, setup| {
	small = measured!(setup(n))
	large = measured!(setup(4 * n))
	if kept(large) >= 6 * kept(small) + 64 {
		crash "${name}: retained ${kept(large).to_str()} bytes after a turn at ${(4 * n).to_str()} against ${kept(small).to_str()} at ${n.to_str()}, beyond Below(6)"
	}
	if large.requested_bytes >= 6 * small.requested_bytes {
		crash "${name}: bytes grew: a turn at ${(4 * n).to_str()} requested ${large.requested_bytes.to_str()} bytes against ${small.requested_bytes.to_str()} at ${n.to_str()}, beyond Below(6)"
	}
	Fuzz.keep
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
cases = [Admit, Deliver, Cancel, Stale, Tick, Refuse, Dispose].map(|op| (op, Flight)).concat([Admit, Deliver, Cancel, Stale, Tick, Refuse, Focus, Key].map(|op| (op, Sites))).concat(owned_cases)

## One owner of k requests: its oldest and its newest are answered.
owned_cases : List((Op, Axis))
owned_cases = [(Oldest, Watched), (Newest, Watched), (Oldest, Latest), (Newest, Latest), (Oldest, Adopted), (Newest, Adopted)]

## Example sizes: small along `Flight`, where every holder is a site that
## mounts and a request in flight, and larger along `Sites`.
example_size : Axis -> U64
example_size = |axis| match axis {
	Flight | Watched | Latest | Adopted => 64
	Sites => 256
}

## The turns of one owner also at the ends of the range: 16 and 64, and
## 1,024 and 4,096 requests.
ends : List({ op : Op, axis : Axis, size : U64 })
ends = [16, 1024].fold([], |all, size| all.concat(owned_cases.map(|(op, axis)| { op, axis, size })))

fuzz_target = Fuzz.target_with!({
	name: "effects-scaling",
	examples: cases.map(|(op, axis)| Fuzz.example({ name: "${op_name(op)}-${axis_name(axis)}", revision: "1", make: || { op, axis, size: example_size(axis) } })).concat(ends.map(|input| Fuzz.example({ name: "${op_name(input.op)}-${axis_name(input.axis)}-${input.size.to_str()}", revision: "1", make: || input }))),
	generator: {
		op: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 9 {
				0 => Admit
				1 => Deliver
				2 => Cancel
				3 => Stale
				4 => Tick
				5 => Refuse
				6 => Oldest
				7 => Newest
				_ => Dispose
			},
		),
		axis: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 5 {
				0 => Flight
				1 => Sites
				2 => Watched
				3 => Latest
				_ => Adopted
			},
		),
		size: Fuzz.u64_in(8, 128),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## The sizes a workload sweeps: a factor of 16, doubling.
sizes : Axis -> List(U64)
sizes = |axis| match axis {
	Flight | Watched | Latest | Adopted => [128, 256, 512, 1024, 2048]
	Sites => [1536, 3072, 6144, 12288, 24576]
}

## The ceiling of each turn's retired instructions, from the budget.
growth : Op, Axis -> Target.Growth
growth = |op, axis| match (axis, op) {
	(Flight, Dispose) => Linear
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

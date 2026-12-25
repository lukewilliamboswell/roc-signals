import star.Bench
import star.Fuzz
import star.Star
import star.Target
import engine.Core
import engine.Engine
import engine.EngineHost
import pf.Dom

## One turn of a mounted program, driven as the host drives it: the page is
## mounted by the program's driver, its first batch is applied to the
## `Dom.roc` oracle to find the controls by test id, and each turn is the
## driver's `event` with the instance and both buffers moved in, so the
## instance a turn receives is uniquely held, as the host's box holds it.
##
## A scaling gate builds an app-like program at a size n (a store with real
## cells and tables, a table view, handlers that write through generated
## lenses), names the control whose click is the turn it measures, and
## either holds that turn's allocator traffic at n against 4n (`gate!`,
## `gate_work!`, `cycle!`, a property's fixed examples, cheap enough for
## every `fuzz-smoke`), or sweeps it over sizes and fits its retired
## instructions (`workload`, the local `scaling` task's `bench`).
EngineTurn := [].{

	## A mounted page, the command and work buffers of its last turn, and
	## the control the next turn clicks. `buf` holds the last turn's
	## commands until the next turn reuses it.
	Mounted(st) : {
		page : EngineHost.App(st),
		buf : List(U8),
		wbuf : List(U8),
		node : U32,
		handler : U32,
		event : EngineHost.App(st), List(U8), List(U8), U32, U32, List(U8) -> (EngineHost.App(st), List(U8), List(U8)),
		answer : EngineHost.App(st), List(U8), List(U8), U64, List(U8), List(Box(U64)) -> (EngineHost.App(st), List(U8), List(U8)),
		request : [NoRequest, Request({ id : U64, record : List(U8) })],
	}

	## Mount `program`, click each control of `before` once in order (to
	## reach a steady state: a warm-up keyed write leaves the table's changes
	## holding one earlier row, as any later turn finds them), and aim at the
	## control `aimed`. Controls are found by `data-testid`; a missing one is
	## a broken gate, not a finding.
	mount : Engine.Program(st), { before : List(Str), aimed : Str } -> Mounted(st)
	mount = |program, { before, aimed }| EngineTurn.mount_on(program, { before, aimed, event: "click", payload: [] })

	## Mount and warm up as `mount` does, and aim at the handler of the
	## control `aimed` for the DOM event `event` (`"keydown"` for a key
	## handler, a document key handler included), whose record each turn
	## delivers is `payload`, in the encoding the host stages for that
	## event's kind.
	mount_on : Engine.Program(st), { before : List(Str), aimed : Str, event : Str, payload : List(U8) } -> Mounted(st)
	mount_on = |program, { before, aimed, event, payload }| {
		driver = EngineHost.driver(program)
		(page, cmds, wbuf) = (driver.init)([])
		var $dom = Dom.apply(Dom.new({}), cmds)
		# The commands of the mount grow with the page. The engine lets go of
		# them in its first call after the mount and starts a new buffer, so the
		# setup lets go of them here, and no measured turn pays for that.
		var $mounted = { page, buf: [], wbuf, node: 0, handler: 0, event: driver.event, answer: driver.answer, request: NoRequest }
		for id in before {
			$mounted = aim($mounted, $dom, id, "click")
			$mounted = EngineTurn.turn($mounted)
			$dom = Dom.apply($dom, $mounted.buf)
		}
		with_payload(aim($mounted, $dom, aimed, event), payload)
	}

	## Aim a mounted page at a result for request `id` instead of a
	## control: each turn delivers `record` (a service answer, in the
	## envelope `Services.read_answer` reads) as the host delivers an
	## effect result. The turn calls the driver's entry itself: a closure around it held
	## the page through the call in a general build (design.md, compiler limitations).
	## The request ids a page holds in flight are `Core.fx_live(page)`.
	result : Mounted(st), U64, List(U8) -> Mounted(st)
	result = |mounted, id, record| { ..mounted, request: Request({ id, record }) }

	## Aim a mounted page at answers that arrive together: each turn collects
	## `record` for every request of `ids`, in their order, and settles once.
	answers : Mounted(st), List(U64), List(U8) -> Mounted(st)
	answers = |mounted, ids, record| {
		..mounted,
		request: NoRequest,
		event: |page, buf, wbuf, _, _, _| EngineHost.settle_answers(ids.fold(page, |held, id| EngineHost.collect_answer(held, id, record, [])), buf, wbuf),
	}

	## One click of the aimed control: one whole turn (route, fire, settle,
	## the `Changed` pass, end of turn). The commands are left in `buf`.
	turn : Mounted(st) -> Mounted(st)
	turn = |{ page, buf, wbuf, node, handler, event, answer, request }| {
		(next, cmds, next_wbuf) = match request {
			Request({ id, record }) => answer(page, buf, wbuf, id, record, [])
			NoRequest => event(page, buf, wbuf, node, handler, [])
		}
		{ page: next, buf: cmds, wbuf: next_wbuf, node, handler, event, answer, request }
	}

	## What a turn did that the engine counts (design.md, "Work
	## assertions"): the app closures it evaluated (`derived_calls_into_roc`),
	## the rows it created (`INST`), removed, reused, updated and moved
	## (`MOVE`), and the scopes it created and disposed.
	Work : {
		evals : U64,
		rows_created : U64,
		rows_removed : U64,
		rows_reused : U64,
		rows_updated : U64,
		rows_moved : U64,
		scopes_created : U64,
		scopes_disposed : U64,
	}

	## Run one turn of `mounted` outside any measurement and return its
	## work counters; the page is dropped after.
	work : Mounted(st) -> Work
	work = |mounted| {
		before = Core.work_counters(mounted.page)
		after = Core.work_counters(EngineTurn.turn(mounted).page)
		delta = |i| (after.get(i) ?? 0) - (before.get(i) ?? 0)
		{
			evals: delta(21),
			rows_created: delta(1),
			rows_removed: delta(22),
			rows_reused: delta(23),
			rows_updated: delta(24),
			rows_moved: delta(4),
			scopes_created: delta(25),
			scopes_disposed: delta(26),
		}
	}

	## Crash, naming `name` and the rule `evaluations`, unless one turn of
	## the page `setup` mounts at `n` and at `4n` evaluates exactly
	## `expected` of that size app closures: a constant where the turn's
	## readers do not follow the size, the size itself where each unit of it
	## is a reader the turn wrote.
	evaluated : { name : Str, n : U64, setup : U64 -> Mounted(st), expected : U64 -> U64 } -> {}
	evaluated = |{ name, n, setup, expected }| {
		small = EngineTurn.work(setup(n)).evals
		large = EngineTurn.work(setup(4 * n)).evals
		if small != expected(n) or large != expected(4 * n) {
			crash "${name}: evaluations: a turn evaluated ${small.to_str()} closures at ${n.to_str()} and ${large.to_str()} at ${(4 * n).to_str()}, not ${expected(n).to_str()} and ${expected(4 * n).to_str()}"
		}
		{}
	}

	## The readers that the page's turns have tested since it mounted.
	readers : Mounted(st) -> U64
	readers = |mounted| Core.work_counters(mounted.page).get(57) ?? 0

	## Crash, naming `name` and the rule `readers tested`, unless one turn of
	## the page `setup` mounts at `n` and at `4n` goes over exactly
	## `expected` of that size readers (`readers_tested`). A pass that tests
	## readers and evaluates none allocates nothing, so only this count and
	## the instructions show it.
	tested : { name : Str, n : U64, setup : U64 -> Mounted(st), expected : U64 -> U64 } -> {}
	tested = |{ name, n, setup, expected }| {
		count = |size| {
			page = setup(size)
			before = EngineTurn.readers(page)
			EngineTurn.readers(EngineTurn.turn(page)) - before
		}
		small = count(n)
		large = count(4 * n)
		if small != expected(n) or large != expected(4 * n) {
			crash "${name}: readers tested: a turn tested ${small.to_str()} readers at ${n.to_str()} and ${large.to_str()} at ${(4 * n).to_str()}, not ${expected(n).to_str()} and ${expected(4 * n).to_str()}"
		}
		{}
	}

	## What the engine counted for one turn of the aimed control: the
	## change in all of its work counters (`Core.work_counters`) and the
	## probe's event facts the turn noted (each pass, each child and row
	## entered, each hole evaluated). A pass over rows that allocates
	## nothing escapes `gate!`'s byte rule but still shows here when it
	## evaluates or enters what it passes over.
	Counted : { work : List(U64), facts : List(Core.Fact) }

	## Count one turn of a mounted page (see `Counted`). Recording the probe
	## allocates its facts, so this turn is never one `gate!` measures.
	counted : Mounted(st) -> Counted
	counted = |mounted| {
		before = Core.work_counters(mounted.page)
		after = EngineTurn.turn({ ..mounted, page: Core.probe_start(mounted.page) })
		(page, facts) = Core.probe_take(after.page)
		{ work: List.map2(Core.work_counters(page), before, |now, was| now - was), facts }
	}

	## Count the turn of a page mounted at `n` and at `4n` and require the
	## same counts and the same facts, as a turn whose budget is
	## independent of the table's size must give. A failure crashes with a
	## message that starts `${name}: counts differ` and names the first
	## counter (its index in the work record) or fact that differs; no
	## known compiler defect excuses it.
	counts! : { name : Str, n : U64, setup : U64 -> Mounted(st) } => Fuzz.Outcome
	counts! = |{ name, n, setup }| {
		small = EngineTurn.counted(setup(n))
		large = EngineTurn.counted(setup(4 * n))
		at_sizes = "at ${n.to_str()} rows and at ${(4 * n).to_str()}"
		match first_difference(small.work, large.work) {
			Ok(index) => crash "${name}: counts differ: work counter ${index.to_str()} is ${(small.work.get(index) ?? 0).to_str()} and ${(large.work.get(index) ?? 0).to_str()} ${at_sizes}"
			Err(Equal) => {}
		}
		match first_difference(small.facts, large.facts) {
			Ok(index) => crash "${name}: counts differ: ${small.facts.len().to_str()} and ${large.facts.len().to_str()} probe facts ${at_sizes}; fact ${index.to_str()} is ${Str.inspect(small.facts.get(index))} and ${Str.inspect(large.facts.get(index))}"
			Err(Equal) => {}
		}
		Fuzz.keep
	}

	## The sizes a workload sweeps by default: a factor of 4, doubling. Each
	## run mounts the page again, which costs thousands of times the turn, so
	## the largest is no larger than a scan of the rows needs to show.
	## Each is a multiple of 768, the rows a table view's ordered keys hold
	## per chunk when built whole (three quarters of the engine's 1,024), so
	## the chunk a turn writes holds the same entries at every size. A cost
	## of the chunk (a move inside it, which `engine/design.md` budgets) is
	## then the same at every size rather than following T mod 768 and
	## reading as growth in T.
	sizes : List(U64)
	sizes = [1536, 3072, 6144]

	## A `bench` workload of one turn on a page `setup` mounts at each size.
	## The mounted page is handed to the turn uniquely held
	## (`Bench.in_place`), so a turn that copies what it writes shows as the
	## copy, not as the runner's hold. `max_growth` is the ceiling of the
	## turn's retired instructions, the budget `engine/design.md` states for
	## it; `bench --fail-on=super-linear` also fails any super-linear finding.
	workload : { name : Str, cases : List(U64), setup : U64 -> Mounted(st), max_growth : Target.Growth } -> Target
	workload = |{ name, cases, setup, max_growth }| Bench.in_place({ name, cases, setup, update: EngineTurn.turn, max_growth })

	## The rule a gate holds a turn's requested bytes to between n and 4n:
	## `Flat(slack)`, at most `slack` more bytes at 4n (work independent of
	## the size); `Below(ratio)`, fewer than `ratio` times the bytes at 4n
	## (linear work, where a quadratic turn requests about 16 times); a turn
	## that requests nothing at 4n meets either.
	Bytes : [Flat(U64), Below(U64)]

	## The rule a gate holds a turn's commands to: `Same`, the same bytes at
	## n and 4n (the turn draws the same change at any size); `Any`, not
	## compared here.
	Commands : [Same, Any]

	## Measure the turn of a page mounted at `n` and at `4n` (outside the
	## measurement) and hold it to `bytes` and `commands`; the turn must
	## also leave no more live than it found beyond what it allocated at n,
	## so a turn whose retained bytes grow with the page fails. A failure
	## crashes with a message that starts `${name}:` and names the rule:
	## `commands differ`, `retained`, or `bytes grew` (the scaling task's
	## known-defect markers match on it).
	gate! : { name : Str, n : U64, setup : U64 -> Mounted(st), bytes : Bytes, commands : Commands } => Fuzz.Outcome
	gate! = |{ name, n, setup, bytes, commands }| {
		held!({ name, n, setup, bytes, retains: Flat(64), commands })
		Fuzz.keep
	}

	## `gate!`, with the bytes the turn may leave live held to `retains`
	## rather than to a fixed 64 more at 4n (a turn that mounts a subtree
	## keeps it: `Below(5)`), and the turn's work, counted on a separate
	## unmeasured mount so the measured page stays untouched before its
	## turn, equal to `work(n)` at n and `work(4 * n)` at 4n. A failure
	## crashes with `${name}: work differs`.
	gate_work! : { name : Str, n : U64, setup : U64 -> Mounted(st), bytes : Bytes, retains : Bytes, commands : Commands, work : U64 -> Work } => Fuzz.Outcome
	gate_work! = |{ name, n, setup, bytes, retains, commands, work: expected }| {
		for size in [n, 4 * n] {
			got = EngineTurn.work(setup(size))
			want = expected(size)
			if got != want {
				crash "${name}: work differs at ${size.to_str()}: ${Str.inspect(got)}, expected ${Str.inspect(want)}"
			}
		}
		held!({ name, n, setup, bytes, retains, commands })
		Fuzz.keep
	}

	## `turns` clicks of the aimed control leave exactly as many live
	## allocations and live bytes as they found, at n and at 4n: a subtree
	## mounted and disposed again (a `when` shown and hidden, a row added
	## and removed), or one remounted, leaks nothing. One warm-up cycle runs
	## first without `Dom.apply` (whose parsed strings can keep seamless
	## slices into an earlier command buffer) so the command buffer and free
	## node ids hold their steady-state capacity before measurement starts.
	## A failure crashes with `${name}: leaked`.
	cycle! : { name : Str, n : U64, setup : U64 -> Mounted(st), turns : U64 } => Fuzz.Outcome
	cycle! = |{ name, n, setup, turns }| {
		for size in [n, 4 * n] {
			{ mounted, stats } = cycled_stats!(setup, size, turns)
			if stats.exit_live_allocs != stats.entry_live_allocs or stats.exit_live_bytes != stats.entry_live_bytes {
				# Consume the whole `mounted` record after `finish!` so scalarized
				# `--opt=speed` builds keep `page`, `buf` and `wbuf` live across `finish!`.
				last_bytes = mounted.buf.len()
				next_bytes = EngineTurn.turn(mounted).buf.len()
				crash "${name}: leaked: ${turns.to_str()} turns at ${size.to_str()} (the last drew ${last_bytes.to_str()} command bytes, next ${next_bytes.to_str()}) left ${stats.exit_live_allocs.to_str()} allocations of ${stats.exit_live_bytes.to_str()} bytes live against ${stats.entry_live_allocs.to_str()} of ${stats.entry_live_bytes.to_str()}"
			}
		}
		Fuzz.keep
	}
}

## Measure the turn at n and 4n and hold it to `bytes`, `retains` and
## `commands`.
held! : { name : Str, n : U64, setup : U64 -> EngineTurn.Mounted(st), bytes : EngineTurn.Bytes, retains : EngineTurn.Bytes, commands : EngineTurn.Commands } => {}
held! = |{ name, n, setup, bytes, retains, commands }| {
	small = measured!(setup(n))
	large = measured!(setup(4 * n))
	if commands == Same and small.cmds != large.cmds {
		crash "${name}: commands differ: ${small.cmds.len().to_str()} bytes at ${n.to_str()} rows, ${large.cmds.len().to_str()} at ${(4 * n).to_str()}"
	}
	kept = match retains {
		Flat(slack) => retained(large.stats) > retained(small.stats) + slack
		Below(ratio) => retained(large.stats) > 0 and retained(large.stats) >= retained(small.stats) * ratio
	}
	if kept {
		crash "${name}: retained ${retained(large.stats).to_str()} bytes after a turn at ${(4 * n).to_str()} rows against ${retained(small.stats).to_str()} at ${n.to_str()}"
	}
	requested = large.stats.requested_bytes
	before = small.stats.requested_bytes
	over = match bytes {
		Flat(slack) => requested > before + slack
		Below(ratio) => requested > 0 and requested >= before * ratio
	}
	if over {
		crash "${name}: bytes grew: a turn at ${(4 * n).to_str()} rows requested ${requested.to_str()} bytes against ${before.to_str()} at ${n.to_str()}, beyond ${Str.inspect(bytes)}"
	}
	{}
}

## Aim the page at the handler of the control with test id `id` for `event`.
aim : EngineTurn.Mounted(st), Dom.Model, Str, Str -> EngineTurn.Mounted(st)
aim = |mounted, dom, id, event| {
	control = Dom.by_attr(dom, "data-testid", id) ?? crash "EngineTurn: no control with test id ${id}"
	found = Dom.target(dom, control, event, Bool.True) ?? crash "EngineTurn: the control ${id} has no ${event} handler"
	{ ..mounted, node: found.node, handler: found.handler }
}

## Deliver `payload` as the record of every turn of the page. The driver's
## `event` is wrapped rather than a field added, so a page aimed at a
## click (an empty record) is the record `mount` always built.
with_payload : EngineTurn.Mounted(st), List(U8) -> EngineTurn.Mounted(st)
with_payload = |mounted, payload| if (payload.is_empty()) mounted else {
	inner = mounted.event
	{ ..mounted, event: |page, buf, wbuf, node, handler, _| inner(page, buf, wbuf, node, handler, payload) }
}

## One measured turn of a uniquely held page; the page is dropped after.
measured! : EngineTurn.Mounted(st) => { cmds : List(U8), stats : Star.Stats }
measured! = |mounted| {
	measurement = Star.start_measure!("turn")
	after = EngineTurn.turn(mounted)
	stats = measurement.finish!()
	{ cmds: after.buf, stats }
}

## Warm up one cycle without `Dom.apply`, then measure one cycle and return the
## whole mounted value beside its stats so neither Boxy (by borrowing an entry
## parameter) nor specialized `--opt=speed` (by scalarizing and dropping unused
## fields before `finish!`) perturbs the live allocation count.
cycled_stats! : (U64 -> EngineTurn.Mounted(st)), U64, U64 => { mounted : EngineTurn.Mounted(st), stats : Star.Stats }
cycled_stats! = |setup, size, turns| {
	var $mounted = setup(size)
	var $warm = turns
	while $warm > 0 {
		$mounted = EngineTurn.turn($mounted)
		$warm = $warm - 1
	}
	measurement = Star.start_measure!("cycle")
	var $left = turns
	while $left > 0 {
		$mounted = EngineTurn.turn($mounted)
		$left = $left - 1
	}
	stats = measurement.finish!()
	{ mounted: $mounted, stats }
}

## The bytes a measured region left live beyond those it found.
retained : Star.Stats -> U64
retained = |stats| if (stats.exit_live_bytes > stats.entry_live_bytes) stats.exit_live_bytes - stats.entry_live_bytes else 0

## The first index where two lists differ, the shorter one's length when
## one is a prefix of the other, or `Equal`.
first_difference : List(a), List(a) -> Try(U64, [Equal]) where [a.is_eq : a, a -> Bool]
first_difference = |left, right| {
	var $i = 0.U64
	while $i < left.len().min(right.len()) {
		if left.get($i) != right.get($i) {
			return Ok($i)
		}
		$i = $i + 1
	}
	if (left.len() == right.len()) Err(Equal) else Ok($i)
}

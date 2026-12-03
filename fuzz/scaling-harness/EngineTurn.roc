import star.Bench
import star.Fuzz
import star.Star
import star.Target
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
## either holds that turn's allocator traffic at n against 4n (`gate!`, a
## property's fixed examples, cheap enough for every `fuzz-smoke`), or
## sweeps it over sizes and fits its retired instructions (`workload`, the
## local `scaling` task's `bench`).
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
	}

	## Mount `program`, click each control of `before` once in order (to
	## reach a steady state: a warm-up keyed write leaves the table's changes
	## holding one earlier row, as any later turn finds them), and aim at the
	## control `aimed`. Controls are found by `data-testid`; a missing one is
	## a broken gate, not a finding.
	mount : Engine.Program(st), { before : List(Str), aimed : Str } -> Mounted(st)
	mount = |program, { before, aimed }| {
		driver = EngineHost.driver(program)
		(page, cmds, wbuf) = (driver.init)([])
		var $dom = Dom.apply(Dom.new({}), cmds)
		var $mounted = { page, buf: cmds, wbuf, node: 0, handler: 0, event: driver.event }
		for id in before {
			$mounted = aim($mounted, $dom, id)
			$mounted = EngineTurn.turn($mounted)
			$dom = Dom.apply($dom, $mounted.buf)
		}
		aim($mounted, $dom, aimed)
	}

	## One click of the aimed control: one whole turn (route, fire, settle,
	## the `Changed` pass, end of turn). The commands are left in `buf`.
	turn : Mounted(st) -> Mounted(st)
	turn = |{ page, buf, wbuf, node, handler, event }| {
		(next, cmds, next_wbuf) = event(page, buf, wbuf, node, handler, [])
		{ page: next, buf: cmds, wbuf: next_wbuf, node, handler, event }
	}

	## The sizes a workload sweeps by default: a factor of 16, doubling.
	## Each is a multiple of 768, the rows a table view's ordered keys hold
	## per chunk when built whole (three quarters of the engine's 1,024), so
	## the chunk a turn writes holds the same entries at every size. A cost
	## of the chunk (a move inside it, which `engine/design.md` budgets) is
	## then the same at every size rather than following T mod 768 and
	## reading as growth in T.
	sizes : List(U64)
	sizes = [1536, 3072, 6144, 12288, 24576]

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
	## (linear work, where a quadratic turn requests about 16 times).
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
		small = measured!(setup(n))
		large = measured!(setup(4 * n))
		if commands == Same and small.cmds != large.cmds {
			crash "${name}: commands differ: ${small.cmds.len().to_str()} bytes at ${n.to_str()} rows, ${large.cmds.len().to_str()} at ${(4 * n).to_str()}"
		}
		if retained(large.stats) > retained(small.stats) + 64 {
			crash "${name}: retained ${retained(large.stats).to_str()} bytes after a turn at ${(4 * n).to_str()} rows against ${retained(small.stats).to_str()} at ${n.to_str()}"
		}
		requested = large.stats.requested_bytes
		before = small.stats.requested_bytes
		over = match bytes {
			Flat(slack) => requested > before + slack
			Below(ratio) => requested >= before * ratio
		}
		if over {
			crash "${name}: bytes grew: a turn at ${(4 * n).to_str()} rows requested ${requested.to_str()} bytes against ${before.to_str()} at ${n.to_str()}, beyond ${Str.inspect(bytes)}"
		}
		Fuzz.keep
	}
}

## Aim the page at the control with test id `id`.
aim : EngineTurn.Mounted(st), Dom.Model, Str -> EngineTurn.Mounted(st)
aim = |mounted, dom, id| {
	control = Dom.by_attr(dom, "data-testid", id) ?? crash "EngineTurn: no control with test id ${id}"
	found = Dom.target(dom, control, "click", Bool.True) ?? crash "EngineTurn: the control ${id} has no click handler"
	{ ..mounted, node: found.node, handler: found.handler }
}

## One measured turn of a uniquely held page; the page is dropped after.
measured! : EngineTurn.Mounted(st) => { cmds : List(U8), stats : Star.Stats }
measured! = |mounted| {
	measurement = Star.start_measure!("turn")
	after = EngineTurn.turn(mounted)
	stats = measurement.finish!()
	{ cmds: after.buf, stats }
}

## The bytes a measured region left live beyond those it found.
retained : Star.Stats -> U64
retained = |stats| if (stats.exit_live_bytes > stats.entry_live_bytes) stats.exit_live_bytes - stats.entry_live_bytes else 0

import star.Fuzz
import star.Model
import Kernel exposing [Alpha, Prog]
import Meaning
import Incremental exposing [Bug]
import Rules exposing [Sim, Verdict]
import Programs

## What a turn means, as a machine: a program is mounted, then its buttons
## are clicked, and after every step the incremental algorithm
## (`Incremental`) must keep every rule of `Rules` against the reference
## (`Meaning`, the page from scratch) and the second specification of the
## work a turn may do (`Work`). Nothing here imports the engine: this target
## holds the design's algorithm to the meaning of a turn, and the structure
## target holds the engine and its own value and count models to the same
## kernel.
##
## The same machine checks three ways:
## - every program and every click sequence of a small world, under
##   `roc test` (`small_world`): hand-written programs for each ordering and
##   identity gap a turn can open, at two signature abstractions, exact and
##   aliasing, and every tiny program the kernel's generator makes;
## - each known-bad algorithm of `Incremental.bugs` as a mutant of the
##   machine, which the same search must kill (`check_mutants`), so the
##   rules are known to be strong enough to see each defect;
## - under a fuzzer, programs decoded from bytes by the kernel's generator
##   at its wide bounds, at one of three abstractions, clicked for as long
##   as the bytes last (`target`).

## Mount a program under an abstraction, or click the k-th live button of
## the reference's page (modulo the buttons there are).
Event : [Mount({ alpha : Alpha, prog : Prog }), Click(U64)]

## Before the mount, or a mounted program beside the reference, with the
## verdict of the last step.
Session : [Unmounted, Mounted({ alpha : Alpha, prog : Prog, sim : Sim, verdict : Verdict })]

verdict_of : Session -> Verdict
verdict_of = |session| match session {
	Unmounted => { broken: 0, evaluations: 0, writes: 0, removed: 0, created: 0 }
	Mounted(run) => run.verdict
}

## The live buttons of the reference's page.
buttons : Prog, Meaning.World -> List(Kernel.Ident)
buttons = |prog, world| Meaning.buttons_of(Meaning.view(prog, world))

## The turn machine of one algorithm, whose mounts are `mounts`.
machine : Bug, List({ alpha : Alpha, prog : Prog }) -> Model.Machine(Session, Event)
machine = |bug, mounts| {
	init: Unmounted,
	enabled: |session| match session {
		Unmounted => mounts.map(|m| Mount(m))
		Mounted(run) => buttons(run.prog, run.sim.world).map_with_index(|_, k| Click(k))
	},
	step: |session, event| match (session, event) {
		(_, Mount({ alpha, prog })) => {
			mounted = Rules.mount({ alpha, bug }, prog)
			Mounted({ alpha, prog, sim: mounted.sim, verdict: mounted.verdict })
		}
		(Mounted(run), Click(k)) => {
			live = buttons(run.prog, run.sim.world)
			match live.get(k % live.len().max(1)) {
				Ok(ev) => {
					stepped = Rules.step({ alpha: run.alpha, bug }, run.prog, run.sim, ev)
					Mounted({ ..run, sim: stepped.sim, verdict: stepped.verdict })
				}
				Err(_) => session
			}
		}
		(Unmounted, Click(_)) => session
	},
	rules: Rules.tags.map(|tag| Model.always("a turn keeps ${Rules.name(tag)}", |session| verdict_of(session).broken.bitwise_and(Rules.bit(tag)) == 0)).concat([
		Model.sometimes("a click writes two things", |session| verdict_of(session).writes >= 2),
		Model.sometimes("a turn removes and creates a scope", |session| verdict_of(session).removed > 0 and verdict_of(session).created > 0),
	]),
}

# ------------------------------------------------------------- the small world

read : U64 -> Kernel.Expr
read = |i| Rd(Layer(i))

## A click's write of a layer: add 1.
inc : U64 -> Kernel.Write
inc = |i| { at: Layer(i), value: Add(read(i), Lit(1)) }

## A state at 0 with a text of itself and a button that adds 1, at layer `i`.
counter : U64 -> Kernel.Node
counter = |i| State(0, [Show(read(i)), Bump([inc(i)])])

## Hand-written programs, one for each way a turn can go wrong.
scenarios : List(Prog)
scenarios = [
	# A `When` on two layers one click writes, with local state in the branch.
	[State(0, [State(0, [When(Eq(read(0), read(1)), [counter(2)], []), Bump([inc(0), inc(1)])])])],
	# An `Each` on two layers one click writes, with local state in each row.
	[State(1, [State(0, [Each(Add(read(0), read(1)), [counter(3)]), Bump([inc(0), { at: Layer(1), value: Add(read(1), Lit(-1)) }])])])],
	# A `When` on an outer layer and a `Derive` of an inner one, both written.
	[State(0, [State(0, [Derive(read(1), [When(Eq(read(0), read(2)), [counter(3)], [])]), Bump([inc(0), inc(1)])])])],
	# A `When` on an inner layer and a `Derive` of an outer one, both written.
	[State(0, [Derive(read(0), [State(0, [When(Eq(read(1), read(2)), [counter(3)], []), Bump([inc(0), inc(2)])])])])],
	# Rows kept across a list change, and a key removed and inserted again.
	[State(1, [Each(read(0), [counter(2)]), Bump([inc(0)])])],
	# An inner written layer the outer write's pass does not reach: the walk.
	[State(0, [State(0, [Show(read(1)), Bump([inc(0), inc(1)])])])],
	# A `Derive` that recomputes an equal value, with a reader of it alone.
	[State(0, [Derive(Mod(read(0), Lit(2)), [Show(read(1))]), Bump([{ at: Layer(0), value: Add(read(0), Lit(2)) }])])],
	# A reader of two states, each written by a click of its own.
	[State(0, [State(0, [Show(Add(read(0), read(1))), Bump([inc(1)])])])],
	# A reader of an outer layer and of a `Derive` of an inner one, both written.
	[State(0, [State(0, [Derive(read(1), [Show(Add(read(0), read(2)))]), Bump([inc(0), inc(1)])])])],
].map(|body| { cells: [0, 0], body })

## The tiny world: every program of at most five sites, three deep and two
## to a block, over one cell.
tiny : Programs.Bounds
tiny = { depth: 3, length: 2, fuel: 5, cells: 1, menu: 3, kinds: 7, inits: 1, amounts: 1, own: Own }

exact : Alpha
exact = Kernel.exact

## An abstraction that aliases: two layer bits and one cell bit.
aliasing : Alpha
aliasing = { lm: 2, cm: 1 }

## The small world's mounts: the hand-written programs at both
## abstractions.
small_world : List({ alpha : Alpha, prog : Prog })
small_world = [exact, aliasing].join_map(|alpha| scenarios.map(|prog| { alpha, prog }))

## Each known-bad algorithm as a mutant of the design's machine.
mutants : List({ alpha : Alpha, prog : Prog }) -> List(Model.Mutant(Session, Event))
mutants = |mounts| Incremental.bugs.map(|bug| { name: Incremental.bug_name(bug), machine: machine(bug, mounts) })

## The design's algorithm keeps every rule over every click sequence of up
## to four clicks of each hand-written program, at both abstractions, and
## every known-bad algorithm breaks one.
expect {
	report = Model.check_mutants(machine(AsDesigned, small_world), mutants(small_world), { depth: 5, key: |session| session })
	if !report.all_killed {
		crash Model.explain_mutants(report)
	}
	Bool.True
}

## The first 2,000 programs the count through the tiny world reaches keep
## every rule over every pair of clicks, at both abstractions. A goal this
## world leaves unreached is the hand-written programs' to reach (above);
## only a broken rule fails here.
expect {
	world = [exact, aliasing].join_map(|alpha| Programs.every(tiny, 2000).map(|prog| { alpha, prog }))
	match Model.check(machine(AsDesigned, world), { depth: 3 }).verdict {
		Holds(_) | Unreached(_) => Bool.True
		broken => crash Str.inspect(broken)
	}
}

# ---------------------------------------------------------------- the fuzzer

## The abstraction a fuzzer's byte picks: exact, aliasing, or the engine's.
alpha_of : U8 -> Alpha
alpha_of = |b| match b % 3 {
	0 => exact
	1 => aliasing
	_ => { lm: 64, cm: 64 }
}

## Bytes as events: the first picks the abstraction, the second how many of
## the following bytes are the generator's digits, and every byte after
## those is a click. Every input decodes, an empty one to nothing.
decode : List(U8) -> List(Event)
decode = |bytes| match bytes {
	[a, n, .. as rest] => {
		count = (n % 96).to_u64()
		digits = rest.take_first(count).map(|b| b.to_u64())
		[Mount({ alpha: alpha_of(a), prog: Programs.decode(Programs.wide, digits).prog })].concat(rest.drop_first(count).map(|b| Click(b.to_u64())))
	}
	_ => []
}

## Inputs reaching programs of every kind of site, at each abstraction.
seeded : List({ name : Str, bytes : List(U8) })
seeded = {
	var $out = []
	for seed in 0.U64..<12 {
		var $bytes = [seed.to_u8_wrap(), 64]
		for i in 0.U64..<84 {
			$bytes = $bytes.append(((seed * 2654435761 + i * 40503 + 12345) // 7).to_u8_wrap())
		}
		$out = $out.append({ name: "seeded-${seed.to_str()}", bytes: $bytes })
	}
	$out
}

fuzz_target = Model.apply_target({
	name: "turns",
	machine: machine(AsDesigned, []),
	decode,
	examples: seeded.map(|example| Fuzz.example({ name: example.name, revision: "1", make: || example.bytes })),
})

## The property the standalone app and the suite share.
FuzzTurnsProperty := [].{
	target = fuzz_target
}

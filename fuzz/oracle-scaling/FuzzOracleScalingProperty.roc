import star.Fuzz
import star.Star
import engine.Core
import pf.Dom
import pf.Scm

## The native spec runner's own work over a page or a spec of n parts costs
## allocator traffic in proportion to n: applying the first render's
## commands of n children to the `Dom.roc` oracle, rendering the model they
## build as a diagnostic and as a picture checked by parsing it back (the
## prerendered first page), and parsing a `.scm` spec of n steps. Each is
## measured at n and at 4n. The 4n case must request less than five times
## the bytes of the n case (a quadratic one requests about sixteen times),
## keep nothing it allocates, and give an output that grows by the same
## amount for every part: every child applies to and renders as the same
## nodes, and every step parses to one step.
##
## The repository builds this target in the development, shipping and both
## speed lowerings (`Targets.lowered_suites`).
Work : [Apply, Diagnostic, Picture, Parse]

Input : { work : Work, count : U64 }

## The first render's commands of n children of one width, built outside
## the measurement.
commands : U64 -> List(U8)
commands = |n| {
	(_, cmds) = Core.take_cmds(Core.mount(Core.element("ul", [], (0.U64).until(n).fold(List.with_capacity(n), |acc, k| acc.append(Core.element("li", [Core.class("c${(1000000 + k).to_str()}")], [Core.text("row")]))))), [])
	cmds
}

## A spec of n + 1 steps of one width: a spec holds at least one.
spec_text : U64 -> Str
spec_text = |n| {
	steps = (0.U64).until(n + 1).fold(
		"",
		|acc, k| acc.concat(" (click (role button :name \"Go ${(1000000 + k).to_str()}\"))\n"),
	)
	"(test \"oracle-scaling\"\n (steps\n${steps}))\n"
}

## Rendering limits no case reaches.
limits : Dom.RenderLimits
limits = { max_bytes: 1073741824, max_nodes: 16777216, max_depth: 1024 }

## The physical nodes of the mount root's contents rendered in `mode`.
rendered : Dom.Model, [Diagnostic, Picture] -> U64
rendered = |dom, mode| match Dom.render(dom, { root: 0, scope: Contents, mode, limits }) {
	Ok(picture) => picture.physical.len()
	Err(problem) => crash "oracle-scaling: the model was not rendered: ${Str.inspect(problem)}"
}

## The size of the work's output: nodes applied or rendered, or steps parsed.
run : Work, List(U8), Dom.Model, Str -> U64
run = |work, cmds, dom, text| match work {
	Apply => Dom.apply(Dom.new({}), cmds).nodes.len()
	Diagnostic => rendered(dom, Diagnostic)
	Picture => rendered(dom, Picture)
	Parse => match Scm.parse(text) {
		Ok(spec) => spec.steps.len()
		Err(problem) => crash "oracle-scaling: the spec was refused: ${Str.inspect(problem)}"
	}
}

measured! : Input, Str => { len : U64, stats : Star.Stats }
measured! = |{ work, count }, label| {
	cmds = if (work == Apply) commands(count) else []
	dom = if (work == Diagnostic or work == Picture) Dom.apply(Dom.new({}), commands(count)) else Dom.new({})
	text = if (work == Parse) spec_text(count) else ""
	{ value: len, stats } = Star.measure!(label, || run(work, cmds, dom, text))
	# The work drops the commands or the text it was handed and keeps
	# nothing of a render, so it may leave less live than it found, never
	# more.
	if stats.exit_live_allocs > stats.entry_live_allocs or stats.exit_live_bytes > stats.entry_live_bytes {
		crash "oracle-scaling: ${Str.inspect(work)} of ${count.to_str()} parts kept allocations past its return: ${Str.inspect(stats)}"
	}
	{ len, stats }
}

## The ratio the 4n case's requested bytes must stay below.
bound : U64
bound = 5

test! : Input => Fuzz.Outcome
test! = |input| {
	empty = measured!({ ..input, count: 0 }, "empty")
	small = measured!(input, "small")
	large = measured!({ ..input, count: input.count * 4 }, "large")
	if large.len - empty.len != 4 * (small.len - empty.len) {
		crash "oracle-scaling: ${Str.inspect(input.work)} of ${(input.count * 4).to_str()} parts gave ${large.len.to_str()}, which does not grow by the same amount per part as ${small.len.to_str()} for ${input.count.to_str()}"
	}
	if large.stats.requested_bytes >= small.stats.requested_bytes * bound {
		crash "oracle-scaling ${Str.inspect(input.work)}: bytes grew: ${(input.count * 4).to_str()} parts requested ${large.stats.requested_bytes.to_str()} bytes, at least ${bound.to_str()} times the ${small.stats.requested_bytes.to_str()} of ${input.count.to_str()}"
	}
	Fuzz.keep
}

works : List(Work)
works = [Apply, Diagnostic, Picture, Parse]

fuzz_target = Fuzz.target_with!({
	name: "oracle-scaling",
	examples: works.map(|work| [50.U64, 250, 1000].map(|count| Fuzz.example({ name: "${Str.inspect(work)}-${count.to_str()}", revision: "1", make: || { work, count } }))).join(),
	generator: {
		work: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 4 {
				0 => Apply
				1 => Diagnostic
				2 => Picture
				_ => Parse
			},
		),
		count: Fuzz.u64_in(1, 1000),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## The same property and saved inputs used by the standalone app and suite.
FuzzOracleScalingProperty := [].{
	target = fuzz_target
}

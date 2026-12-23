## The engine scaling gates' lowerings and known compiler defects, and how a
## gate's run is judged against them.
##
## A gate is a roc-star property (its fixed examples hold a turn's
## allocator traffic at n and 4n) or a `bench` workload (a sweep of sizes
## whose retired instructions are fitted against its declared
## `max_growth`). Each must pass in every lowering an app may ship, so each
## is built in all of `lowerings`. Where a compiler the repository builds
## with copies what a gate writes, the gate cannot pass in that build, and
## the copy is a compiler defect, not the engine's: `known_defects` names it
## for exactly that compiler and those lowerings, the run prints an `XFAIL`
## line naming the defect, and the run fails when the defect no longer
## shows (`XPASS`), so its entry is removed with the fix. An entry can
## excuse one wrong value in place of copies (`Excuse`). Nothing else is
## excused: a failure of another rule, of another subject, or in another
## build fails the run. A defect is listed in design.md's compiler
## limitations before it is listed here.
Scaling := [].{

	## How one build is lowered: its label, as `Targets.lowered_suites`
	## names it, and the flags that select it.
	Lowering : { label : Str, flags : List(Str) }

	## Every lowering an app may ship, the shipping build first.
	lowerings : List(Lowering)
	lowerings = [
		{ label: "size", flags: ["--opt=size"] },
		{ label: "dev", flags: ["--opt=dev"] },
		{ label: "speed-specialize-no", flags: ["--opt=speed", "--specialize=no"] },
		{ label: "speed", flags: ["--opt=speed", "--specialize=yes"] },
	]

	## The suite the `scaling` task builds: the gates' properties and their
	## workloads.
	suite : Str
	suite = "fuzz/suites/EngineBench.roc"

	## The suites of the gates' properties, which `fuzz-smoke` builds in every
	## lowering. They are three by what a gate drives, so that no build holds
	## the programs of all of them: values and codecs, turns of a page, and
	## views that mount, move and go.
	gates : List(Str)
	gates = ["fuzz/suites/FuzzScalingData.roc", "fuzz/suites/FuzzScalingTurns.roc", "fuzz/suites/FuzzScalingViews.roc"]

	## A compiler defect that makes the named subjects copy what they write
	## in some builds. `compiler` is the exact `roc version` label;
	## `suites` the suite apps whose builds show it (a copy that follows
	## whole-program ownership can show in one suite and not in another
	## built from the same source);
	## `subjects` are workloads by name and property examples by the prefix
	## of their failure message (`<member> <case>`); `defect` names the
	## design.md row and its upstream issue. `excuses` says which failure the
	## defect accounts for.
	Known : { compiler : Str, suites : List(Str), lowerings : List(Str), subjects : List(Str), excuses : Excuse, defect : Str }

	## The failure of a subject that a known defect accounts for.
	## `Allocations` is the crash of an allocation rule (`retained`, `bytes
	## grew`), whatever its numbers. `Rows` is a wrong value: the whole message
	## of the crash after `<subject>: `, so another wrong value still fails.
	## An entry with `Rows` names one subject in one lowering.
	Excuse : [Allocations, Rows(Str)]

	known_defects : List(Known)
	known_defects = [
		{
			compiler: "0.1.0",
			suites: [Scaling.suite, "fuzz/suites/FuzzScalingTurns.roc"],
			lowerings: ["size", "dev", "speed-specialize-no"],
			subjects: keyed_turn(["put", "update", "remove", "insert-at-end", "update-outside-window"]),
			excuses: Allocations,
			defect: "design.md compiler limitations, \"Boxy copies a sparse write of a large value (Roc 0.1.0 only)\": a keyed write of a table copies its rows under Boxy; fixed after 0.1.0",
		},
		{
			compiler: "0.1.0",
			suites: [Scaling.suite, "fuzz/suites/FuzzScalingTurns.roc"],
			lowerings: ["size", "dev", "speed-specialize-no"],
			subjects: ordered_turn_examples.map(|op| "ordered-turn-scaling ${op}").concat(ordered_turn_examples.drop_if(|op| op == "move-near").map(|op| "ordered-turn ${op}")),
			excuses: Allocations,
			defect: "design.md compiler limitations, \"Boxy copies a sparse write of a large value (Roc 0.1.0 only)\": a keyed write of an ordered table in an engine turn copies its rows, and a move within a chunk its chunk list, under Boxy; fixed after 0.1.0",
		},
		{
			compiler: "0.1.0",
			suites: [Scaling.suite, "fuzz/suites/FuzzScalingTurns.roc"],
			lowerings: ["size", "dev", "speed-specialize-no"],
			subjects: ["cell-turn-scaling list-cell", "cell-turn-scaling fan-out", "cell-turn list-cell"],
			excuses: Allocations,
			defect: "design.md compiler limitations, \"Boxy copies a sparse write of a large value (Roc 0.1.0 only)\": a turn copies, and retains, a cell's written list, or costs bytes for each reader of a cell, under Boxy; fixed after 0.1.0",
		},
		{
			compiler: "0.1.0",
			suites: [Scaling.suite, "fuzz/suites/FuzzScalingViews.roc"],
			lowerings: ["size", "dev", "speed-specialize-no"],
			subjects: [
				"view-window-scaling move",
				"view-query-scaling together-kept",
				"table-reclaim-scaling after-many-t",
				"table-reclaim-scaling after-one",
				"view-window move",
				"view-query together-kept",
				"table-reclaim after-many-t",
				"table-reclaim after-one",
			],
			excuses: Allocations,
			defect: "design.md compiler limitations, \"Boxy copies a sparse write of a large value (Roc 0.1.0 only)\": a table-view turn copies and retains the table rows or ordered keys under Boxy; fixed after 0.1.0",
		},
		{
			compiler: "0.1.0",
			suites: [Scaling.suite, "fuzz/suites/FuzzScalingViews.roc"],
			lowerings: ["size", "dev", "speed-specialize-no"],
			subjects: [
				"each-turn-scaling append",
				"dispose-scaling view-row-windowed",
				"dispose view-row-windowed",
			],
			excuses: Allocations,
			defect: "design.md compiler limitations, \"Boxy copies a sparse write of a large value (Roc 0.1.0 only)\": an `each` or disposal turn copies and retains the cell list, row columns, free-id list or table rows under Boxy; fixed after 0.1.0",
		},
		{
			compiler: "nightly-2026-12-09-43f9ac8",
			suites: ["fuzz/suites/FuzzScalingData.roc"],
			lowerings: ["size", "speed-specialize-no"],
			subjects: ["oracle-scaling Picture"],
			excuses: Allocations,
			defect: "design.md compiler limitations, https://github.com/roc-lang/roc/issues/13725: pre-ARC ScopedGvn causes MarkupHtml.parse_source to copy quadratically under --opt=size and --opt=speed --specialize=no",
		},
		{
			compiler: "0.1.0",
			suites: ["fuzz/suites/FuzzScalingData.roc"],
			lowerings: ["size", "speed-specialize-no"],
			subjects: ["Records", "Texts"].map(|s| "port-json-scaling ${s} encode"),
			excuses: Allocations,
			defect: "design.md compiler limitations, https://github.com/roc-lang/roc/issues/13667: a derived encode of refcounted items copies its output under Boxy",
		},
		{
			compiler: "0.1.0",
			suites: ["fuzz/suites/FuzzScalingData.roc"],
			lowerings: ["size", "speed-specialize-no"],
			subjects: ["Insert", "Put", "Replace", "Update", "Remove"].map(|op| "table-write-scaling Texts-${op}"),
			excuses: Allocations,
			defect: "design.md compiler limitations, \"a caller keeps its hold on what it gives to a call (Roc 0.1.0)\" (`one-value-twice` in roc-native-macos's UPSTREAM_COMPILER_BUGS.md): each write of a table copies its rows when the caller holds the text of the row",
		},
		{
			compiler: "0.1.0",
			suites: ["fuzz/suites/FuzzScalingData.roc"],
			lowerings: ["dev"],
			subjects: ["table-versions Keyed-Put-WithRecord"],
			excuses: Rows("the kept table of 8 rows changed, now 8 with [{ key: 4, row: \"row number 4 after it was written\" }]"),
			defect: "design.md compiler limitations, \"a call that gets one value twice (Roc 0.1.0)\" (`one-value-twice` in roc-native-macos's UPSTREAM_COMPILER_BUGS.md): a function that gets a record and its table changes the one that it reads",
		},
		{
			compiler: "0.1.0",
			suites: ["fuzz/suites/FuzzScalingTurns.roc"],
			lowerings: ["size", "speed-specialize-no"],
			subjects: ["deliver-in-flight", "tick-in-flight", "next-to-last-gathered"].concat(["watched", "latest", "kept", "resource", "gathered", "adopted"].map(|axis| ["oldest", "newest", "between"].map(|op| "${op}-${axis}")).join()).map(|case| "effects-scaling ${case}"),
			excuses: Allocations,
			defect: "design.md compiler limitations, \"a caller keeps its hold on what it gives to a call (Roc 0.1.0)\" (`one-value-twice` in roc-native-macos's UPSTREAM_COMPILER_BUGS.md): an answer copies the table of the requests in flight",
		},
	]

	## The known defects of `subject` in one build.
	expected : List(Known), { compiler : Str, suite : Str, lowering : Str, subject : Str } -> List(Known)
	expected = |defects, { compiler, suite: entry, lowering, subject }| defects.keep_if(|k| k.compiler == compiler and k.suites.contains(entry) and k.lowerings.contains(lowering) and k.subjects.contains(subject))

	## The known defects of a property member's examples in one build: those
	## whose subjects start with the member's name.
	expected_for_member : List(Known), { compiler : Str, suite : Str, lowering : Str, member : Str } -> List({ subject : Str, excuses : Excuse, defect : Str })
	expected_for_member = |defects, { compiler, suite: entry, lowering, member }|
		defects
			.keep_if(|k| k.compiler == compiler and k.suites.contains(entry) and k.lowerings.contains(lowering))
			.map(|k| k.subjects.keep_if(|s| s.starts_with("${member} ")).map(|subject| { subject, excuses: k.excuses, defect: k.defect }))
			.join()

	## What a run of a gate came to: `notes` are the `XFAIL` lines to print,
	## `problems` fail the run.
	Verdict : { notes : List(Str), problems : List(Str) }

	## Judge a property's fixed-example check. `log` is its report's
	## `run.log` (one `[roc crashed] <subject>: <rule>: ...` line per failed
	## example) and `report` its `report.json`. A crash of a known subject by
	## what its entry excuses is expected (see `Excuse`); any other
	## crash, a failed example that did not crash, or a known subject that
	## no longer fails is a problem.
	judge_check : { member : Str, build : Str, code : I32, log : Str, report : Str, known : List({ subject : Str, excuses : Excuse, defect : Str }) } -> Verdict
	judge_check = |{ member, build, code, log, report, known }| {
		crashes = log.split_on("\n").keep_if(|line| line.starts_with("[roc crashed] ")).map(|line| line.drop_prefix("[roc crashed] "))
		failed = report.split_on("\"outcome\":\"failed\"").len() - 1
		excused = |line| known.any(
			|k| match k.excuses {
				Allocations => line.starts_with("${k.subject}: retained") or line.starts_with("${k.subject}: bytes grew")
				Rows(message) => line == "${k.subject}: ${message}"
			},
		)
		unexpected = crashes.drop_if(excused).map(|line| "${member} (${build}): ${line}")
		gone = known.drop_if(|k| crashes.any(|line| line.starts_with("${k.subject}: "))).map(|k| "XPASS ${k.subject} (${build}) no longer shows its known defect; remove its entry from Scaling.known_defects and design.md: ${k.defect}")
		silent = if code != 0 and failed > crashes.len() {
			["${member} (${build}): ${(failed - crashes.len()).to_str()} examples failed without a crash; see its report"]
		} else if code != 0 and crashes.is_empty() {
			["${member} (${build}): check exited ${code.to_str()} with no failed example; see its report"]
		} else {
			[]
		}
		notes = crashes.keep_if(excused).map(|line| "XFAIL ${line} (${build}): known defect: ${defect_of(known, line)}")
		{ notes, problems: unexpected.concat(gone).concat(silent) }
	}

	## The most one more part of a view may cost to mount, for the
	## gates `mount-cost` and `row-cost`, or to meet in a turn, for `turn-cost`
	## (engine/design.md, "Cost of a mounted view"). Each is
	## the cost measured in the builds it judges, raised to a whole number: a
	## page's lists grow with its parts, which adds a fraction to each.
	## `turn` is not mounted: it is one more turn that writes a plain cell.
	MountLimit : { gate : Str, part : Str, general : Limit, specialized : Limit }

	## `NotMeasured` is for a part that no build of that kind has measured. The
	## gate prints its cost and holds it to nothing, and a run that has the gate
	## names the part at its end. It goes when the cost is known.
	Limit : [AtMost(MountCost), NotMeasured]

	MountCost : { allocs : U64, bytes : U64 }

	mount_limits : List(MountLimit)
	mount_limits = [
		{ gate: "mount-cost", part: "element", general: AtMost({ allocs: 1, bytes: 385 }), specialized: AtMost({ allocs: 0, bytes: 185 }) },
		{ gate: "mount-cost", part: "attribute", general: AtMost({ allocs: 0, bytes: 121 }), specialized: AtMost({ allocs: 0, bytes: 121 }) },
		{ gate: "mount-cost", part: "fixed-text", general: AtMost({ allocs: 0, bytes: 369 }), specialized: AtMost({ allocs: 0, bytes: 185 }) },
		{ gate: "mount-cost", part: "read-text", general: AtMost({ allocs: 6, bytes: 1363 }), specialized: AtMost({ allocs: 2, bytes: 907 }) },
		{ gate: "mount-cost", part: "handler", general: AtMost({ allocs: 7, bytes: 700 }), specialized: AtMost({ allocs: 3, bytes: 436 }) },
		{ gate: "mount-cost", part: "state", general: AtMost({ allocs: 11, bytes: 1044 }), specialized: NotMeasured },
		{ gate: "mount-cost", part: "outbox", general: AtMost({ allocs: 30, bytes: 2915 }), specialized: NotMeasured },
		{ gate: "mount-cost", part: "turn", general: AtMost({ allocs: 9, bytes: 1224 }), specialized: AtMost({ allocs: 1, bytes: 24 }) },
		{ gate: "row-cost", part: "row", general: AtMost({ allocs: 2, bytes: 978 }), specialized: AtMost({ allocs: 1, bytes: 570 }) },
		{ gate: "row-cost", part: "row-with-branch", general: AtMost({ allocs: 4, bytes: 1710 }), specialized: AtMost({ allocs: 3, bytes: 1302 }) },
		{ gate: "row-cost", part: "branch", general: AtMost({ allocs: 12, bytes: 2030 }), specialized: AtMost({ allocs: 7, bytes: 4100 }) },
		{ gate: "turn-cost", part: "turn-state", general: AtMost({ allocs: 1, bytes: 296 }), specialized: AtMost({ allocs: 0, bytes: 0 }) },
		{ gate: "turn-cost", part: "turn-listed", general: AtMost({ allocs: 0, bytes: 0 }), specialized: AtMost({ allocs: 0, bytes: 0 }) },
		{ gate: "turn-cost", part: "turn-viewed", general: AtMost({ allocs: 0, bytes: 0 }), specialized: AtMost({ allocs: 0, bytes: 0 }) },
		{ gate: "turn-cost", part: "turn-remounted", general: AtMost({ allocs: 0, bytes: 0 }), specialized: AtMost({ allocs: 0, bytes: 0 }) },
		{ gate: "turn-cost", part: "turn-filled", general: AtMost({ allocs: 0, bytes: 0 }), specialized: NotMeasured },
		{ gate: "turn-cost", part: "turn-written", general: AtMost({ allocs: 0, bytes: 24 }), specialized: NotMeasured },
		{ gate: "turn-cost", part: "turn-outboxes", general: AtMost({ allocs: 0, bytes: 0 }), specialized: NotMeasured },
		{ gate: "turn-cost", part: "turn-post", general: AtMost({ allocs: 9, bytes: 1937 }), specialized: NotMeasured },
		{ gate: "turn-cost", part: "turn-post-dropped", general: AtMost({ allocs: 8, bytes: 1512 }), specialized: NotMeasured },
		{ gate: "turn-cost", part: "turn-post-moved", general: AtMost({ allocs: 16, bytes: 4586 }), specialized: NotMeasured },
		{ gate: "turn-cost", part: "turn-changed", general: AtMost({ allocs: 0, bytes: 0 }), specialized: NotMeasured },
		{ gate: "turn-cost", part: "turn-several", general: AtMost({ allocs: 1, bytes: 240 }), specialized: NotMeasured },
		{ gate: "turn-cost", part: "turn-beside", general: AtMost({ allocs: 0, bytes: 0 }), specialized: AtMost({ allocs: 0, bytes: 0 }) },
	]

	## The parts of these gates that a build is held to no limit for, as the end
	## of a run names them.
	not_measured : List(Str), List(MountLimit) -> List(Str)
	not_measured = |ran, limits| limits.keep_if(|{ gate, .. }| ran.contains(gate)).map(
		|{ gate, part, general, specialized }| {
			line = |kind, limit| if (limit == NotMeasured) ["NOT MEASURED ${gate} ${part}: ${kind} builds are held to no limit yet; set it in Scaling.roc from the cost that such a build prints"] else []
			line("general", general).concat(line("specialized", specialized))
		},
	).join()

	## Judge what each part of a view costs to mount in the build `lowering`,
	## from the `report.json` of the gate `gate`: the difference of its
	## two regions `mount <part> <count>` over the difference of their
	## counts. The notes give each part's cost beside its limit, so a limit
	## can follow a cost down.
	judge_mount : { gate : Str, lowering : Str, build : Str, report : Str } -> Verdict
	judge_mount = |{ gate, lowering, build, report }| mount_limits.keep_if(|limit| limit.gate == gate).fold(
		{ notes: [], problems: [] },
		|verdict, { part, general, specialized, .. }| {
			limit = if (lowering == "speed") specialized else general
			match mounts_of(report, part) {
				[few, many] if many.count > few.count => {
					added = many.count - few.count
					allocs = many.allocs.to_i64_wrap() - few.allocs.to_i64_wrap()
					bytes = many.bytes.to_i64_wrap() - few.bytes.to_i64_wrap()
					cost = "${gate} ${part} (${build}): ${each_of(allocs, added)} allocations and ${each_of(bytes, added)} bytes each"
					(over, line) = match limit {
						AtMost(most) => (allocs > (most.allocs * added).to_i64_wrap() or bytes > (most.bytes * added).to_i64_wrap(), "${cost}, of at most ${most.allocs.to_str()} and ${most.bytes.to_str()}")
						NotMeasured => (Bool.False, "${cost}, with no limit yet")
					}
					if over {
						{ ..verdict, problems: verdict.problems.append(line) }
					} else {
						{ ..verdict, notes: verdict.notes.append(line) }
					}
				}
				_ => { ..verdict, problems: verdict.problems.append("${gate} ${part} (${build}): its two mounts are not in the report") }
			}
		},
	)

	## Judge one `bench` workload's run (`bench WORKLOAD --fail-on=max-growth,super-linear`)
	## from its exit status and its report text. The instructions' ceiling
	## is the workload's `max_growth`, judged by `bench`; requested bytes,
	## which `bench` reports but does not hold to it, must grow no faster
	## than the same ceiling, since a copy shows in bytes long before
	## `memcpy` shows in instructions. A workload in `per_row_bounds` is
	## also held to its growth per row, against `reference`, the report
	## text of `per_row_reference` in the same build (see `PerRow`). A
	## known defect of its allocations must show in the bytes and excuses the
	## instructions' ceiling; a failed case is never excused, so an entry for a
	## wrong value (`Rows`) says nothing here.
	judge_bench : { workload : Str, build : Str, code : I32, output : Str, reference : Str, known : List(Known) } -> Verdict
	judge_bench = |{ workload, build, code, output, reference, known }| {
		block = Scaling.block_of(output, workload)
		per_row = Scaling.per_row_over({ block, bound: Scaling.per_row_bound(workload), reference: Scaling.block_of(reference, per_row_reference) })
		copying = Scaling.bytes_over(block) or !per_row.bytes.is_empty()
		failed_case = block.contains("FAILED")
		label = "${workload} (${build})"
		if failed_case {
			return { notes: [], problems: ["${label}: a case failed; see its report"] }
		}
		match known.find_first(|k| k.excuses == Allocations) {
			Ok(k) =>
				if copying {
					{ notes: ["XFAIL ${label}: requested bytes ${Scaling.growth_line(block, "requested bytes")}; known defect: ${k.defect}"], problems: [] }
				} else {
					{ notes: [], problems: ["XPASS ${label} no longer shows its known defect in requested bytes; remove its entry from Scaling.known_defects and design.md: ${k.defect}"] }
				}
			Err(_) => {
				instructions = if (code != 0) ["${label}: bench exited ${code.to_str()}: instructions ${Scaling.growth_line(block, "instructions")}; ${Scaling.verdict_line(block)}"] else []
				bytes = if (Scaling.bytes_over(block)) ["${label}: requested bytes ${Scaling.growth_line(block, "requested bytes")}, over ${Scaling.ceiling_name(block)}"] else []
				curve = if (straight.contains(workload)) Scaling.straight_over(block) else []
				rows = per_row.instructions.concat(per_row.bytes).concat(curve).map(|line| "${label}: ${line}")
				{ notes: [], problems: instructions.concat(bytes).concat(rows) }
			}
		}
	}

	## A workload whose budget grows with the table through passes over
	## its chunk ids, O(chunk + T/chunk) a write with a fixed chunk: linear
	## in T, so its `max_growth` is `Linear`, but with a slope no class
	## states and that a pass over the rows shares the class of. What tells
	## them apart is the slope: a pass over the chunk ids costs what one id
	## costs over the 384 rows a chunk holds, and a pass over the rows at
	## least what a key costs, every row. What a key or an id costs depends
	## on the lowering (a closure under Boxy costs many times one in a
	## specialized build), so the slope is held against the slope of
	## `per_row_reference`, one pass over the keys of an ordered table's
	## order measured in the same build: a workload of `writes` writes must
	## grow less than a quarter of that pass a write, which a few passes
	## over chunk ids a write stay far under and one more pass over the
	## rows does not. Requested bytes must grow less than one byte a row,
	## which a copy of the chunk list (24 bytes for 384 rows) stays under
	## and a copy of the table or the order (8 bytes a row or more) does not.
	PerRow : { subjects : List(Str), writes : F64 }

	per_row_bounds : List(PerRow)
	per_row_bounds = [
		{
			subjects: ["insert-front", "insert-middle", "insert-end", "move-near", "move-far", "remove"].map(|op| "ordered-write ${op}"),
			writes: 32,
		},
		{
			subjects: ["insert-front", "insert-middle", "insert-end", "move-near", "move-far", "move-outside", "remove", "update-drawn", "replace-drawn", "where-insert-front", "where-move-far", "scroll", "mount"].map(|op| "ordered-turn ${op}"),
			writes: 1,
		},
	]

	## The workload a `PerRow` bound is measured against: one pass over the
	## keys of an ordered table's order.
	per_row_reference : Str
	per_row_reference = "ordered-write pass"

	## The bound per row of a workload, if it has one.
	per_row_bound : Str -> Try(PerRow, [Unbounded])
	per_row_bound = |workload| match per_row_bounds.find_first(|b| b.subjects.contains(workload)) {
		Ok(bound) => Ok(bound)
		Err(_) => Err(Unbounded)
	}

	## What a workload's growth per row breaks of its bound: lines for its
	## instructions and for its requested bytes, each empty when within it
	## or when it has no bound. The growth is read from the smallest and
	## largest case of `bench`'s table, the workload's (`block`) and the
	## reference's (`reference`).
	per_row_over : { block : Str, bound : Try(PerRow, [Unbounded]), reference : Str } -> { instructions : List(Str), bytes : List(Str) }
	per_row_over = |{ block, bound, reference }| match bound {
		Err(Unbounded) => { instructions: [], bytes: [] }
		Ok({ writes, .. }) =>
			match (Scaling.case_slopes(block), Scaling.case_slopes(reference)) {
				(Ok(slopes), Ok(pass)) => {
					allowed = writes * pass.instructions / 4
					{
						instructions: if (slopes.instructions > allowed) ["instructions grow ${F64.to_str(slopes.instructions)} a row of the table, over ${F64.to_str(allowed)}: a quarter of a pass over the keys (${F64.to_str(pass.instructions)} a row) for each of ${F64.to_str(writes)} writes"] else [],
						bytes: if (slopes.bytes > 1) ["requested bytes grow ${F64.to_str(slopes.bytes)} a row of the table, over 1: a copy"] else [],
					}
				}
				(Err(Unreadable), _) => { instructions: ["its cases could not be read for their growth per row"], bytes: [] }
				(_, Err(Unreadable)) => { instructions: ["no growth per row of ${per_row_reference} in this build to hold it against"], bytes: [] }
			}
	}

	## The growth per unit of size of a workload's instructions and
	## requested bytes from its smallest to its largest case, read from
	## the case lines of `bench`'s table (`size runs instructions ±MAD time
	## ±MAD allocs bytes peak`).
	case_slopes : Str -> Try({ instructions : F64, bytes : F64 }, [Unreadable])
	case_slopes = |block| {
		cases = cases_of(block)
		match (cases.first(), cases.last()) {
			(Ok(small), Ok(large)) if large.size > small.size => {
				span = large.size - small.size
				Ok({ instructions: (large.instructions - small.instructions) / span, bytes: (large.bytes - small.bytes) / span })
			}
			_ => Err(Unreadable)
		}
	}

	## Workloads whose budget is linear in T and forbids a sort (a filtered
	## view's change of query: O(T) with `keep`, in order, no sort). A sort
	## of the rows adds n log n, which over a sweep of a factor of 64 a
	## linear fit absorbs, a fixed part beside it hiding the curve; but its
	## growth per row rises with T, where a linear cost's stays level. So
	## the growth per row over the upper half of the sweep (by its middle
	## case) must stay within 5% of the growth over the lower half: a sort
	## alone raises it by about a third from 1,536-12,288 to 12,288-98,304
	## rows, and a linear cost leaves it within a percent.
	straight : List(Str)
	straight = ["ordered-turn query"]

	## What a workload in `straight` breaks of it, or nothing.
	straight_over : Str -> List(Str)
	straight_over = |block| {
		cases = cases_of(block)
		match (cases.first(), cases.get(cases.len() // 2), cases.last()) {
			(Ok(small), Ok(middle), Ok(large)) if small.size < middle.size and middle.size < large.size => {
				lower = (middle.instructions - small.instructions) / (middle.size - small.size)
				upper = (large.instructions - middle.instructions) / (large.size - middle.size)
				if (upper > lower * 1.05) ["instructions grow ${F64.to_str(upper)} a row from ${F64.to_str(middle.size)} rows on against ${F64.to_str(lower)} below it: a cost that curves upward, as a sort does"] else []
			}
			_ => ["its cases could not be read for their growth per row"]
		}
	}

	## The lines of `bench`'s report for one workload: from its header line
	## to the next workload's header or the end of the report.
	block_of : Str, Str -> Str
	block_of = |output, workload| {
		lines = output.split_on("\n")
		header = |line| line.starts_with("${workload}  (")
		after = lines.drop_first(lines.find_first_index(header) ?? lines.len())
		rest = after.drop_first(1)
		end = rest.find_first_index(|line| line.contains("  (workload, ") or line.contains("  (scenario")) ?? rest.len()
		Str.join_with(after.take_first(1).concat(rest.take_first(end)), "\n")
	}

	## The growth `bench` fitted for one metric (`instructions`,
	## `requested bytes`), or `not reported`.
	growth_line : Str, Str -> Str
	growth_line = |block, metric|
		match block.split_on("\n").find_first(|line| line.trim().starts_with("${metric} ")) {
			Ok(line) => line.trim().drop_prefix(metric).trim()
			Err(_) => "not reported"
		}

	## `bench`'s verdict on the workload's `max_growth`.
	verdict_line : Str -> Str
	verdict_line = |block| block.split_on("\n").find_first(|line| line.trim().starts_with("max_growth ")).map_ok(Str.trim) ?? "no max_growth verdict"

	## The workload's declared ceiling, as `bench` prints it.
	ceiling_name : Str -> Str
	ceiling_name = |block| match verdict_line(block).drop_prefix("max_growth ").split_on(":").first() {
		Ok(name) => name
		Err(_) => "Unlimited"
	}

	## Whether requested bytes grow faster than the declared ceiling beyond
	## doubt: `bench`'s class for them, or the lower end of its range, is
	## above it. A step or an irregular cost is not judged.
	bytes_over : Str -> Bool
	bytes_over = |block| match (class_rank(growth_line(block, "requested bytes")), ceiling_rank(ceiling_name(block))) {
		(Ok(rank), Ok(ceiling)) => rank > ceiling
		_ => False
	}

	## A table of every workload's growth, one row per workload and build.
	table : List({ build : Str, workload : Str, block : Str, verdict : Str }) -> Str
	table = |rows| {
		head = "| build | workload | instructions | requested bytes | verdict |\n|---|---|---|---|---|"
		body = rows.map(|r| "| ${r.build} | ${r.workload} | ${short(growth_line(r.block, "instructions"))} | ${short(growth_line(r.block, "requested bytes"))} | ${r.verdict} |")
		Str.join_with([head].concat(body), "\n")
	}
}

## The regions `mount <part> <count>` of a report's first example that has
## them, in order.
mounts_of : Str, Str -> List({ count : U64, allocs : U64, bytes : U64 })
mounts_of = |report, part| match report.split_on("\"observations\":").find_first(|example| example.contains("\"name\":\"mount ${part} ")) {
	Err(_) => []
	Ok(example) => {
		observed = example.split_on("\"diagnostics\":").first() ?? ""
		observed.split_on("\"name\":\"mount ${part} ").drop_first(1).fold(
			[],
			|found, region| match (U64.from_str(region.split_on("\"").first() ?? ""), number_after(region, "\"allocs\":"), number_after(region, "\"requested_bytes\":")) {
				(Ok(count), Ok(allocs), Ok(bytes)) => found.append({ count, allocs, bytes })
				_ => found
			},
		)
	}
}

## The whole number that follows `name` in `text`.
number_after : Str, Str -> Try(U64, [NotThere])
number_after = |text, name| match text.split_on(name).get(1) {
	Ok(rest) => U64.from_str(rest.split_on(",").first() ?? "").map_err(|_| NotThere)
	Err(_) => Err(NotThere)
}

## `total` over `count`, to one decimal.
each_of : I64, U64 -> Str
each_of = |total, count| {
	tenths = total * 10 // count.to_i64_wrap()
	"${(tenths // 10).to_str()}.${(tenths.abs() % 10).to_str()}"
}

## The case lines of `bench`'s table, smallest first.
cases_of : Str -> List({ size : F64, instructions : F64, bytes : F64 })
cases_of = |block| block.split_on("\n").fold(
	[],
	|acc, line| match case_of(line) {
		Ok(case) => acc.append(case)
		Err(NotACase) => acc
	},
)

## One case line of `bench`'s table: its size, instructions and
## requested bytes, with their units read.
case_of : Str -> Try({ size : F64, instructions : F64, bytes : F64 }, [NotACase])
case_of = |line| {
	words = line.split_on(" ").drop_if(Str.is_empty)
	size = F64.from_str(words.first() ?? "") ? |_| NotACase
	# The instructions are a number, then a unit unless the next word is
	# their spread (`±`).
	(instructions, after_instructions) = scaled(words, 2) ? |_| NotACase
	# Then the spread, the time and its unit, the time's spread and the
	# allocations; the bytes follow with their unit.
	(bytes, _) = scaled(words, after_instructions + 5) ? |_| NotACase
	Ok({ size, instructions, bytes })
}

## The number at `at` with the unit after it, if any, and the index after
## them.
scaled : List(Str), U64 -> Try((F64, U64), [NotANumber])
scaled = |words, at| {
	value = F64.from_str(words.get(at) ?? "") ? |_| NotANumber
	factor = match words.get(at + 1) ?? "" {
		"k" => Ok(1000.0)
		"M" => Ok(1000000.0)
		"G" => Ok(1000000000.0)
		"B" => Ok(1.0)
		"KiB" => Ok(1024.0)
		"MiB" => Ok(1048576.0)
		"GiB" => Ok(1073741824.0)
		_ => Err(NoUnit)
	}
	match factor {
		Ok(f) => Ok((value * f, at + 2))
		Err(NoUnit) => Ok((value, at + 1))
	}
}

## The ordered-turn gate's turns whose writes Roc 0.1.0's Boxy copies:
## every keyed write.
ordered_turn_examples : List(Str)
ordered_turn_examples = ["insert-front", "insert-middle", "insert-end", "move-near", "move-far", "move-outside", "remove", "update-drawn", "replace-drawn", "where-insert-front", "where-move-far"]

keyed_turn : List(Str) -> List(Str)
keyed_turn = |ops| ops.map(|op| "keyed-turn-scaling ${op}").concat(ops.map(|op| "keyed-turn ${op}"))

defect_of : List({ subject : Str, excuses : Excuse, defect : Str }), Str -> Str
defect_of = |known, line| match known.find_first(|k| line.starts_with("${k.subject}: ")) {
	Ok(k) => k.defect
	Err(_) => ""
}

## A growth line's class up to its first `:` or `;`.
short : Str -> Str
short = |line| line.split_on(":").first() ?? line

## How fast a growth class grows, as `bench` names it: 0 constant, 1 log n,
## 2 linear, 3 n log n, 4 quadratic, 5 cubic; `n^k` is placed by its
## exponent, and `between A and B` by A. A step or an irregular cost has no
## rank.
class_rank : Str -> Try(F64, [Unranked])
class_rank = |line| {
	class = short(line).trim()
	if class.starts_with("between ") {
		class_rank(class.drop_prefix("between ").split_on(" and ").first() ?? "")
	} else if class.starts_with("n^") {
		if class.contains("(linear)") {
			Ok(2)
		} else {
			match F64.from_str(class.drop_prefix("n^").split_on(" ").first() ?? "") {
				Ok(k) if k < 0.05 => Ok(1)
				Ok(k) if k < 1 => Ok(1 + k)
				Ok(k) => Ok(2 * k)
				Err(_) => Err(Unranked)
			}
		}
	} else if class.starts_with("constant") {
		Ok(0)
	} else if class.starts_with("log n") {
		Ok(1)
	} else if class.starts_with("linear") {
		Ok(2)
	} else if class.starts_with("n log n") {
		Ok(3)
	} else if class.starts_with("quadratic") {
		Ok(4)
	} else if class.starts_with("cubic") {
		Ok(5)
	} else {
		Err(Unranked)
	}
}

## A declared `max_growth` on the same scale as `class_rank`.
ceiling_rank : Str -> Try(F64, [Unranked])
ceiling_rank = |name| match name {
	"Constant" => Ok(0)
	"Logarithmic" => Ok(1)
	"Linear" => Ok(2)
	"NLogN" => Ok(3)
	"Quadratic" => Ok(4)
	"Cubic" => Ok(5)
	_ => Err(Unranked)
}

## A copy is over a logarithmic ceiling, a log-sized cost is within it,
## and a range is placed by its lower end.
expect class_rank("linear: 16 B per unit of size") == Ok(2)
expect class_rank("between log n and cubic: 1.2 M fixed") == Ok(1)
expect class_rank("n^0.23 (sub-linear): 257.2 k growing") == Ok(1.23)
expect class_rank("n^1.03 (linear): 195.3 KiB growing") == Ok(2)
expect class_rank("n^1.3 (super-linear): 400.0 KiB growing") == Ok(2.6)
expect class_rank("a step between n=1000 and n=2000") == Err(Unranked)

expect {
	block = "keyed-turn put  (workload, 5 cases)\n    instructions     constant\n    requested bytes  linear: 16 B per unit of size\n  max_growth Logarithmic: within"
	Scaling.bytes_over(block) and Scaling.ceiling_name(block) == "Logarithmic"
}

## A report's block ends at the next workload.
expect {
	output = "a  (workload, 2 cases)\n    instructions     linear\nb  (workload, 2 cases)\n    instructions     constant\n"
	Scaling.growth_line(Scaling.block_of(output, "b"), "instructions") == "constant" and Scaling.growth_line(Scaling.block_of(output, "a"), "instructions") == "linear"
}

## A known subject's allocation failure is expected; another subject's, or
## another rule's, is a problem; a known subject that passes is an XPASS.
expect {
	known = [{ subject: "g remove", excuses: Allocations, defect: "d" }, { subject: "g put", excuses: Allocations, defect: "d" }]
	log = "[roc crashed] g remove: bytes grew: x\n[roc crashed] g update: commands differ: y\n"
	report = "{\"outcome\":\"failed\"},{\"outcome\":\"failed\"}"
	v = Scaling.judge_check({ member: "g", build: "size", code: 1, log, report, known })
	v.notes.len() == 1 and v.problems == ["g (size): g update: commands differ: y", "XPASS g put (size) no longer shows its known defect; remove its entry from Scaling.known_defects and design.md: d"]
}

## A failed example that did not crash is never excused.
expect {
	known = [{ subject: "g remove", excuses: Allocations, defect: "d" }]
	v = Scaling.judge_check({ member: "g", build: "size", code: 1, log: "[roc crashed] g remove: retained 9\n", report: "\"outcome\":\"failed\" \"outcome\":\"failed\"", known })
	v.problems == ["g (size): 1 examples failed without a crash; see its report"]
}

## An entry for a wrong value excuses that value and no other one, and a rule
## about allocations doesn't excuse a wrong value.
expect {
	judged = |excuses, message| Scaling.judge_check({ member: "g", build: "dev", code: 1, log: "[roc crashed] g keep: ${message}\n", report: "\"outcome\":\"failed\"", known: [{ subject: "g keep", excuses, defect: "d" }] })
	wrong = Rows("the kept table changed: [3]")
	excused = judged(wrong, "the kept table changed: [3]")
	excused.problems.is_empty() and excused.notes.len() == 1 and [judged(wrong, "the kept table changed: [3, 4]"), judged(wrong, "bytes grew: 9"), judged(Allocations, "the kept table changed: [3]")].all(|v| v.problems.len() == 1 and v.notes.is_empty())
}

## A known workload passes only while its bytes still show the copy. An entry for
## a wrong value excuses no workload.
expect {
	k = { compiler: "c", suites: ["s"], lowerings: ["size"], subjects: ["w"], excuses: Allocations, defect: "d" }
	copying = "w  (workload, 5 cases)\n    instructions     constant\n    requested bytes  linear: 16 B\n  max_growth Logarithmic: within"
	flat = "w  (workload, 5 cases)\n    instructions     constant\n    requested bytes  constant\n  max_growth Logarithmic: within"
	judged = |output, known| Scaling.judge_bench({ workload: "w", build: "size", code: 0, output, reference: "", known }).problems.len()
	value = { ..k, excuses: Rows("wrong") }
	judged(copying, [k]) == 0 and judged(flat, [k]) == 1 and judged(copying, []) == 1 and judged(copying, [value]) == 1 and judged(flat, [value]) == 0
}

## A case line is read with its units; a bound per row, against a pass
## over the keys, fails another pass over the rows and passes a pass over
## chunk ids.
expect {
	block =
		\\w  (workload, 2 cases)
		\\  case            runs    instructions ±MAD            time ±MAD    allocs       bytes   peak live
		\\  1536              50         57.0 k ±0.0%        6.00 us ±0.7%        10     7.1 KiB     5.6 KiB
		\\  98304             50         65.8 k ±0.0%        7.46 us ±1.1%        10     7.1 KiB     5.6 KiB
	scan =
		\\w  (workload, 2 cases)
		\\  1536              50        990 ±0.0%        6.00 us ±0.7%        10     896 B     5.6 KiB
		\\  98304             50         1.20 M ±0.0%        7.46 us ±1.1%        10     1.5 MiB     5.6 KiB
	pass =
		\\ordered-write pass  (workload, 2 cases)
		\\  1536              50         10.0 k ±0.0%        6.00 us ±0.7%        10     896 B     5.6 KiB
		\\  98304             50        978.0 k ±0.0%        7.46 us ±1.1%        10     896 B     5.6 KiB
	bound = Ok({ subjects: ["w"], writes: 1 })
	within = Scaling.per_row_over({ block, bound, reference: pass })
	over = Scaling.per_row_over({ block: scan, bound, reference: pass })
	(within == { instructions: [], bytes: [] }, over.instructions.len(), over.bytes.len()) == (Bool.True, 1, 1)
}

## A linear cost is straight; one with a sort beside it curves upward.
expect {
	line = |size, instructions| "  ${size}  50  ${instructions} M ±0.0%  1.00 us ±0.1%  10  1.0 KiB  1.0 KiB"
	linear = Str.join_with([line("1536", "20.00"), line("12288", "125.39"), line("98304", "972.22")], "\n")
	sorting = Str.join_with([line("1536", "42.96"), line("12288", "366.39"), line("98304", "3250.0")], "\n")
	(Scaling.straight_over(linear), Scaling.straight_over(sorting).len()) == ([], 1)
}

## A part's cost is the difference of its two mounts over the parts added.
## A cost over the limit of its build fails, and a cost within it is a note.
expect {
	region = |name, allocs, bytes| "{\"id\":2,\"parent_id\":1,\"name\":\"${name}\",\"stats\":{\"allocs\":${allocs},\"reallocs\":0,\"requested_bytes\":${bytes},\"exit_live_bytes\":0}}"
	report = "\"observations\":[${region("$property", "9", "9")},${region("mount element 32", "100", "1000")},${region("mount element 64", "132", "12200")}],\"diagnostics\":{\"regions\":[${region("mount element 32", "100", "1000")}]}"
	general = Scaling.judge_mount({ gate: "mount-cost", lowering: "dev", build: "dev", report })
	specialized = Scaling.judge_mount({ gate: "mount-cost", lowering: "speed", build: "speed", report })
	general.notes == ["mount-cost element (dev): 1.0 allocations and 350.0 bytes each, of at most 1 and 385"] and specialized.notes.is_empty() and specialized.problems.first() == Ok("mount-cost element (speed): 1.0 allocations and 350.0 bytes each, of at most 0 and 185")
}

## A part that the report does not measure is a problem, not a pass.
expect {
	v = Scaling.judge_mount({ gate: "turn-cost", lowering: "dev", build: "dev", report: "" })
	v.notes.is_empty() and v.problems.len() == Scaling.mount_limits.keep_if(|limit| limit.gate == "turn-cost").len()
}

## A part without a measurement is named with the kind of build, and only when
## its gate ran.
expect {
	cost = AtMost({ allocs: 1, bytes: 1 })
	limits = [{ gate: "g", part: "held", general: cost, specialized: cost }, { gate: "g", part: "open", general: cost, specialized: NotMeasured }]
	named = Scaling.not_measured(["f", "g"], limits)
	named.len() == 1 and (named.first() ?? "").starts_with("NOT MEASURED g open: specialized builds") and Scaling.not_measured(["f"], limits).is_empty()
}

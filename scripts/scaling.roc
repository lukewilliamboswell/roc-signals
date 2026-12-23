#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	roc: "0.1.0",
}

import cli.OsStr
import cli.Path
import src/Checks
import src/CompilerProfile
import src/Proc
import src/Scaling
import src/SpecSuite

## The `scaling` task, run on a contributor's machine and never in CI:
## `scaling.roc -- [--smoke] [--lowering LABEL]... [GATE...]`.
##
## Builds `fuzz/suites/EngineBench.roc` once per lowering (`size`, `dev`,
## `speed-specialize-no`, `speed`; default all four, one at a time, with
## `--debug` so `bench` can name the functions that grow), with the `roc`
## on PATH. In each build it checks every gate property's fixed examples
## (a turn's requested bytes at n and 4n, its commands, what it retains)
## and, unless `--smoke`, runs every `bench` workload with
## `--fail-on=max-growth,super-linear`, holding its retired instructions to
## its `max_growth` and its requested bytes to the same ceiling. `GATE`
## names workloads or properties to run instead of all of them. Known
## compiler defects (`Scaling.known_defects`) print `XFAIL` and fail the
## task once they no longer show. The task ends with a table of every
## workload's growth, to paste into a pull request; `bench`'s own reports
## stay under `.build/scaling/<lowering>/`.
main! = |raw_args| {
	args = raw_args.map(OsStr.display).drop_if(|a| a == "--")
	var $smoke = False
	var $labels = []
	var $names = []
	var $i = 0.U64
	while $i < args.len() {
		a = args.get($i) ?? ""
		if a == "--smoke" {
			$smoke = True
		} else if a == "--lowering" {
			$i = $i + 1
			label = args.get($i) ?? ""
			if !Scaling.lowerings.any(|l| l.label == label) {
				Proc.warn!("unknown lowering ${label}; lowerings are ${Str.join_with(Scaling.lowerings.map(|l| l.label), ", ")}")
				return Err(Exit(2))
			}
			$labels = $labels.append(label)
		} else if a.starts_with("--") {
			Proc.warn!("unknown option ${a}; usage: scaling [--smoke] [--lowering LABEL]... [GATE...]")
			return Err(Exit(2))
		} else {
			$names = $names.append(a)
		}
		$i = $i + 1
	}
	o = Checks.options!({ filter: "*" })?
	chosen = if ($labels.is_empty()) Scaling.lowerings else Scaling.lowerings.keep_if(|l| $labels.contains(l.label))
	var $problems = []
	var $rows = []
	for lowering in chosen {
		found = Checks.hold!($problems, lowering!(o, lowering, { smoke: $smoke, names: $names }))?
		$problems = $problems.concat(found.problems)
		$rows = $rows.concat(found.rows)
	}
	if !$rows.is_empty() {
		Proc.note!("== scaling growth (${o.nightly})\n${Scaling.table($rows)}")
	}
	Checks.finish!("scaling", $problems)
}

## Build the suite in one lowering, then run its gates there.
lowering! : SpecSuite.Options, Scaling.Lowering, { smoke : Bool, names : List(Str) } => Try({ problems : List(Str), rows : List({ build : Str, workload : Str, block : Str, verdict : Str }) }, _)
lowering! = |o, { label, flags }, { smoke, names }| {
	dir = "${o.build_dir}/scaling/${label}"
	SpecSuite.fresh_dir!(dir)?
	exe = "${dir}/engine-bench"
	build = "${label}, ${o.nightly}"
	Proc.note!("== scaling: building ${Scaling.suite} (${build})")
	# Roc 0.1.0 `--opt=speed --debug` emits DWARF on larger EngineBench builds
	# that crashes roc-star 0.9.0's `perf.symbols.Builder.finish` (EXC_BAD_ACCESS
	# at 0x38); `nightly-2026-11-30-67e986d` passes with `--debug`. Omitting
	# `--debug` on 0.1.0 speed alone keeps the exact instruction, byte and
	# growth measurements without DWARF line numbers.
	debug_flags = if o.nightly == "0.1.0" and label == "speed" {
		Proc.note!("SKIP --debug on 0.1.0 speed: DWARF crashes roc-star perf.symbols.Builder.finish on large speed builds (fixed in nightly-2026-11-30-67e986d)")
		[]
	} else {
		["--debug"]
	}
	built = Proc.merged!({ program: o.compiler, args: ["build"].concat(flags).concat(CompilerProfile.build_cache(o.nightly).flags).concat(debug_flags).concat([Scaling.suite, "--output=${exe}"]), cwd: o.root })?
	if built.code != 0 {
		return Ok({ problems: ["scaling (${build}): build exited ${built.code.to_str()}: ${Str.from_utf8_lossy(built.stdout).trim()}"], rows: [] })
	}
	inventory = Str.from_utf8_lossy(Proc.capture!({ program: exe, args: ["--list-targets"], cwd: o.root })?).trim().split_on("\n").drop_if(Str.is_empty)
	workloads = inventory.keep_if(|line| line.ends_with("\tbench workload")).map(|line| line.drop_suffix("\tbench workload"))
	properties = inventory.drop_if(|line| line.contains("\t"))
	unknown = names.drop_if(|n| workloads.contains(n) or properties.contains(n))
	if !unknown.is_empty() {
		return Ok({ problems: ["scaling: no gate named ${Str.join_with(unknown, ", ")}; gates are ${Str.join_with(properties.concat(workloads), ", ")}"], rows: [] })
	}
	selected = |list| if (names.is_empty()) list else list.keep_if(|n| names.contains(n))
	var $problems = []
	for member in selected(properties) {
		report = "${dir}/${member}/report"
		SpecSuite.fresh_dir!("${dir}/${member}")?
		code = Proc.status!({ program: exe, args: ["--target=${member}", "check", "--timeout=1800", "--report-dir=${report}"], cwd: "${dir}/${member}" })?
		log = Path.read_utf8!(Path.utf8("${report}/run.log")) ?? ""
		json = Path.read_utf8!(Path.utf8("${report}/report.json")) ?? ""
		known = Scaling.expected_for_member(Scaling.known_defects, { compiler: o.nightly, suite: Scaling.suite, lowering: label, member })
		verdict = Scaling.judge_check({ member, build, code, log, report: json, known })
		for note in verdict.notes {
			Proc.note!(note)
		}
		outcome = if !verdict.problems.is_empty() {
			"FAIL"
		} else if !verdict.notes.is_empty() {
			"XFAIL"
		} else {
			"pass"
		}
		Proc.note!("== scaling ${member} (${build}): ${outcome}")
		$problems = $problems.concat(verdict.problems)
	}
	var $rows = []
	if !smoke {
		# A workload held to a growth per row is judged against the reference
		# pass measured in this build, so the reference runs first whenever
		# one of them is selected (`Scaling.PerRow`).
		chosen = selected(workloads)
		bounded = chosen.any(|w| Scaling.per_row_bound(w).is_ok())
		in_order = if bounded and workloads.contains(Scaling.per_row_reference) {
			[Scaling.per_row_reference].concat(chosen.drop_if(|w| w == Scaling.per_row_reference))
		} else {
			chosen
		}
		var $reference = ""
		for workload in in_order {
			out = "${dir}/bench/${workload.replace_each(" ", "-")}"
			known = Scaling.expected(Scaling.known_defects, { compiler: o.nightly, suite: Scaling.suite, lowering: label, subject: workload })
			first = bench!(o, exe, workload, out)?
			# A turn's retired instructions drift by a few percent from one
			# process to the next and from case to case, with the allocator's
			# heap (the same binary measured 1.92 M to 2.05 M for one turn);
			# a step of 2% at the largest size alone fits as linear. A
			# regression repeats in every run, so an instruction failure is
			# measured again and holds only if it repeats.
			first_verdict = Scaling.judge_bench({ workload, build, code: first.code, output: first.output, reference: $reference, known })
			(ran, verdict) = if first_verdict.problems.is_empty() {
				(first, first_verdict)
			} else {
				Proc.note!("== scaling ${workload} (${build}): over in one run; measuring again")
				again = bench!(o, exe, workload, out)?
				(again, Scaling.judge_bench({ workload, build, code: again.code, output: again.output, reference: $reference, known }))
			}
			output = ran.output
			if workload == Scaling.per_row_reference {
				$reference = output
			}
			for note in verdict.notes {
				Proc.note!(note)
			}
			outcome = if !verdict.problems.is_empty() {
				"FAIL"
			} else if !verdict.notes.is_empty() {
				"XFAIL"
			} else {
				"pass"
			}
			Proc.note!("== scaling ${workload} (${build}): ${outcome}; see ${out}/bench.log")
			$problems = $problems.concat(verdict.problems)
			$rows = $rows.append({ build, workload, block: Scaling.block_of(output, workload), verdict: outcome })
		}
	}
	Ok({ problems: $problems, rows: $rows })
}

## Run one `bench` workload, keeping its report under `out`. Every run mounts
## its page again, and a turn retires nearly the same instructions in each, so
## three runs a size tell its growth. Sampling the CPU for functions would mount
## the page hundreds of times.
bench! : SpecSuite.Options, Str, Str, Str => Try({ code : I32, output : Str }, _)
bench! = |o, exe, workload, out| {
	ran = Proc.merged!({ program: exe, args: ["bench", workload, "--fail-on=max-growth,super-linear", "--min-runs=3", "--max-runs=3", "--min-time=0", "--time=10", "--no-cpu", "--source-dir=${o.root}", "--output=${out}"], cwd: o.root })?
	output = Str.from_utf8_lossy(ran.stdout)
	Path.write_utf8!(Path.utf8("${out}/bench.log"), output)?
	Ok({ code: ran.code, output })
}

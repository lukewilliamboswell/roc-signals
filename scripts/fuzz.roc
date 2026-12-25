#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	roc: "0.1.0",
}

import cli.OsStr
import cli.Path
import src/Checks
import src/FuzzPlan
import src/Proc
import src/SpecSuite
import src/Targets
import src/Walks

## The `fuzz` task, a campaign, run on a contributor's machine and never
## in CI: `fuzz.roc -- [--time SECONDS | --walks COUNT] [--timeout SECONDS]
## [TARGET...]`
## (default: every roc-star target, 600 seconds of exploration each, and a
## 300-second timeout per input: an app target's inputs are whole sessions,
## leak-checked, and take seconds each). Each target is built instrumented
## and explores (roc-star `explore`; its fixed examples are `check`'s and
## `check-slow`'s job) from its corpus under `.fuzz-out/<target>/corpus`,
## kept between campaigns on that machine, and writes its roc-star report,
## findings included, to `.fuzz-out/<target>/report`. A target that does
## not build, or finds a failure, fails the task; reduce a finding to a
## `Fuzz.saved` example beside the target so every replay keeps it fixed.
##
## `--walks COUNT` runs that many random sessions on development builds, the
## same ones each time. It is for a target whose generator takes a seed and
## then a length first. It prints how many sessions ran, with the target's
## examples, and how many of them reached each goal of the target. It fails
## when most were rejected or a goal was never reached.
##
## Targets not named are printed as `SKIP` lines, and the run ends with one
## line accounting for every registered target (`FuzzPlan`).
main! = |raw_args| {
	args = raw_args.map(OsStr.display).drop_if(|a| a == "--")
	var $time = "600"
	var $has_time = Bool.False
	var $timeout = "300"
	var $walks = Err(NoWalks)
	var $names = []
	var $i = 0.U64
	while $i < args.len() {
		a = args.get($i) ?? ""
		if a == "--time" {
			$i = $i + 1
			$time = args.get($i) ?? ""
			$has_time = Bool.True
		} else if a == "--walks" {
			$i = $i + 1
			$walks = Ok(args.get($i) ?? "")
		} else if a == "--timeout" {
			$i = $i + 1
			$timeout = args.get($i) ?? ""
		} else if Targets.fuzz_targets.any(|t| t.name == a) {
			$names = $names.append(a)
		} else {
			Proc.warn!("unknown argument ${a}; targets are ${Str.join_with(Targets.fuzz_targets.map(|t| t.name), ", ")}")
			return Err(Exit(2))
		}
		$i = $i + 1
	}
	if $has_time and $walks.is_ok() {
		Proc.warn!("--time and --walks cannot be combined")
		return Err(Exit(2))
	}
	if (U64.from_str($time) ?? 0) == 0 or (U64.from_str($timeout) ?? 0) == 0 {
		Proc.warn!("--time and --timeout take a positive number of seconds, got ${$time} and ${$timeout}")
		return Err(Exit(2))
	}
	if $walks.is_ok() and (U64.from_str($walks ?? "") ?? 0) == 0 {
		Proc.warn!("--walks takes a positive number of inputs, got ${$walks ?? ""}")
		return Err(Exit(2))
	}
	o = Checks.options!({ filter: "*" })?
	selection = if ($names.is_empty()) Every else Named($names)
	# Published roc-star supplies the pure targets' native link inputs.
	problems = FuzzPlan.run!(
		Targets.fuzz_targets,
		selection,
		|selected| match $walks {
			Ok(count) => walks!({ ..o, fuzz_opt: "dev" }, selected, { count: U64.from_str(count) ?? 0, timeout: $timeout })
			Err(NoWalks) => campaign!(o, selected, { time: $time, timeout: $timeout })
		},
	)?
	Checks.finish!("fuzz", problems)
}

## Build the selected targets instrumented and explore each one that
## built. One outcome per target: the failed builds', then the campaigns'.
campaign! : SpecSuite.Options, List(Targets.Fuzz), { time : Str, timeout : Str } => Try(List(FuzzPlan.Outcome), _)
campaign! = |o, selected, limits| {
	built = Targets.build_fuzz_all!(o, selected)?
	var $outcomes = built.keep_if(|b| !b.problems.is_empty())
	for t in selected {
		if built.any(|b| b.name == t.name and b.problems.is_empty()) {
			found = Checks.hold!($outcomes.map(|outcome| outcome.problems).join(), explore!(o, t, limits))?
			$outcomes = $outcomes.append({ name: t.name, problems: found })
		}
	}
	Ok($outcomes)
}

## Explore one target from its kept corpus into a fresh report. A target
## that finds a failure is a problem; one that cannot be started aborts the
## campaign, after the findings of the targets before it are printed.
explore! : SpecSuite.Options, Targets.Fuzz, { time : Str, timeout : Str } => Try(List(Str), _)
explore! = |o, t, { time, timeout }| {
	out = "${o.root}/.fuzz-out/${t.name}"
	Path.create_all!(Path.utf8("${out}/corpus"))?
	report = "${out}/report"
	if Path.exists!(Path.utf8(report))? {
		Path.delete_all!(Path.utf8(report))?
	}
	Proc.note!("== fuzz ${t.name} (${time} s)")
	code = Proc.status!({ program: Targets.exe_of(o, t), args: ["--target=${t.name}", "explore", "${out}/corpus", "--time=${time}", "--timeout=${timeout}", "--report-dir=${report}", "--print-final-stats"], cwd: out })?
	Ok(if (code == 0) [] else ["fuzz ${t.name}: exited with ${code.to_str()}; see ${report}"])
}

## Try random inputs on the plain builds that `fuzz-smoke -- --dev` replays.
walks! : SpecSuite.Options, List(Targets.Fuzz), { count : U64, timeout : Str } => Try(List(FuzzPlan.Outcome), _)
walks! = |o, selected, { count, timeout }| {
	{ outcomes, ready, .. } = Targets.smoke_builds!(o, selected)?
	var $outcomes = outcomes
	for t in ready {
		dir = "${o.build_dir}/fuzz-walks/${t.name}"
		SpecSuite.fresh_dir!("${dir}/corpus")?
		for walk in 1.U64..=count {
			Path.write_bytes!(Path.utf8("${dir}/corpus/walk-${walk.to_str()}"), Walks.input(walk))?
		}
		if Path.exists!(Path.utf8("${dir}/report"))? {
			Path.delete_all!(Path.utf8("${dir}/report"))?
		}
		code = Proc.status!({ program: Targets.smoke_exe_of(o, t), args: ["--target=${t.name}", "explore", "${dir}/corpus", "--runs=${count.to_str()}", "--time=0", "--timeout=${timeout}", "--report-dir=${dir}/report"], cwd: dir })?
		problems = match Path.read_utf8!(Path.utf8("${dir}/report/report.json")) {
			Ok(text) => {
				{ line, problems: found } = Walks.judge(t.name, code, text)
				Proc.note!(line)
				failed = Walks.session(Path.read_bytes!(Path.utf8("${dir}/report/original-input.bin")) ?? [])
				found.map(|problem| if (problem.ends_with("a walk failed")) "${problem}${failed}; see ${dir}/report" else "${problem}; see ${dir}/report")
			}
			Err(_) => ["fuzz ${t.name}: exited with ${code.to_str()} and wrote no report"]
		}
		$outcomes = $outcomes.append({ name: t.name, problems })
	}
	Ok($outcomes)
}

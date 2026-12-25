#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	parser: "https://github.com/lukewilliamboswell/roc-parser/releases/download/8.0.0/QPjv6NUUjYwRwr35Xfj1pjfTLRMre7ZnWq2zyQpxs7M.tar.zst",
	roc: "0.1.0",
}

import cli.OsStr
import src/Checks
import src/Proc
import src/ToolCheck

## One scenario of the `signals.roc` tool's end-to-end check
## (`ToolCheck.scenarios`), run from the dry run's copy of the tool that
## `check`'s release stage made: `tool_check.roc SCENARIO`. `check` builds
## this script once and runs every scenario as its own process, in
## parallel (`ToolCheck.run!`); run it by hand to repeat one. Its problems
## are printed as `FAIL` lines and fail it.
main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	match raw_args.map(OsStr.display).drop_if(|arg| arg == "--") {
		[name] if ToolCheck.scenarios.contains(name) => {
			o = Checks.options!({ filter: "*" })?
			problems = ToolCheck.scenario!(o, name)?
			Checks.finish!("signals.roc ${name}", problems)
		}
		_ => {
			Proc.warn!("usage: tool_check.roc SCENARIO, one of ${Str.join_with(ToolCheck.scenarios, ", ")}")
			Err(Exit(2))
		}
	}
}

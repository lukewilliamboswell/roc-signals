#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	parser: "https://github.com/lukewilliamboswell/roc-parser/releases/download/8.0.0/QPjv6NUUjYwRwr35Xfj1pjfTLRMre7ZnWq2zyQpxs7M.tar.zst",
	roc: "0.1.0",
}

import src/Checks
import src/Proc

## Check declaration and default-mount fixtures without rebuilding app runners.
## Expected failures must name their rule; constant crashes must also name the
## fixture's own declaration. Must-compile cases keep unreachable code legal.
main! = |_args| {
	options = Checks.options!({ filter: "*" })?
	problems = Checks.key_type_errors!(options)?
	for problem in problems {
		Proc.warn!(problem)
	}
	if !problems.is_empty() {
		return Err(Exit(1))
	}
	Proc.note!("Compile fixtures passed")
	Ok({})
}

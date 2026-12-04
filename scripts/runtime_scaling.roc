#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import src/Checks
import src/SpecSuite
import src/Targets

## The `runtime-scaling` task, run on a contributor's machine and never in
## CI: the browser runtime's and the Wasm host's work for a batch, counted
## at large sizes (`Targets.runtime_scaling!`). `check` runs the same
## guards at small sizes.
main! = |_args| {
	o = Checks.options!({ filter: "*" })?
	SpecSuite.build_web_platform!(o)?
	Checks.finish!("runtime-scaling", Targets.runtime_scaling!(o)?)
}

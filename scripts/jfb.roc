#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import src/Checks
import src/SpecSuite
import src/Targets

## The `jfb` task: build the js-framework-benchmark app
## (benchmarks/js-framework-benchmark/roc-signals-keyed/dist) `--opt=speed`,
## as the benchmark measures it, and check its keyed operations in Chrome.
main! = |_args| {
	o = Checks.options!({ filter: "*" })?
	SpecSuite.build_web_platform!(o)?
	Checks.finish!("jfb", Targets.jfb!(o, Measured)?)
}

## The engine's scaling workloads and the gates they belong to, built by the
## local `scaling` task in each lowering and never in CI: each gate's
## property (its fixed examples are the task's `--smoke`, and `fuzz-smoke`
## replays them through `FuzzScaling.roc`) and its `bench` workloads, whose
## retired instructions are fitted against their declared `max_growth`.
app [target] {
	p0: "../keyed-turn-scaling/fuzz-package.roc",
	p1: "../ordered-write-scaling/fuzz-package.roc",
	p2: "../ordered-turn-scaling/fuzz-package.roc",
	p3: "../cell-turn-scaling/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzKeyedTurnScalingProperty
import p1.FuzzOrderedWriteScalingProperty
import p2.FuzzOrderedTurnScalingProperty
import p3.FuzzCellTurnScalingProperty

target = Star.suite(
	[
		FuzzKeyedTurnScalingProperty.target,
		FuzzOrderedWriteScalingProperty.target,
		FuzzOrderedTurnScalingProperty.target,
		FuzzCellTurnScalingProperty.target,
	]
		.concat(FuzzKeyedTurnScalingProperty.workloads)
		.concat(FuzzOrderedWriteScalingProperty.workloads)
		.concat(FuzzOrderedTurnScalingProperty.workloads)
		.concat(FuzzCellTurnScalingProperty.workloads),
)

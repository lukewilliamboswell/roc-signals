## The engine's scaling workloads and the gates they belong to, built by the
## local `scaling` task in each lowering and never in CI: each gate's
## property (its fixed examples are the task's `--smoke`, and `fuzz-smoke`
## replays them through `FuzzScaling.roc`) and its `bench` workloads, whose
## retired instructions are fitted against their declared `max_growth`.
app [target] {
	p0: "../keyed-turn-scaling/fuzz-package.roc",
	p1: "../ordered-write-scaling/fuzz-package.roc",
	p10: "../each-turn-scaling/fuzz-package.roc",
	p11: "../dispose-scaling/fuzz-package.roc",
	p12: "../row-width-scaling/fuzz-package.roc",
	p13: "../document-key-scaling/fuzz-package.roc",
	p2: "../ordered-turn-scaling/fuzz-package.roc",
	p3: "../cell-turn-scaling/fuzz-package.roc",
	p4: "../view-window-scaling/fuzz-package.roc",
	p5: "../view-query-scaling/fuzz-package.roc",
	p6: "../view-selection-scaling/fuzz-package.roc",
	p7: "../table-reclaim-scaling/fuzz-package.roc",
	p8: "../effects-scaling/fuzz-package.roc",
	p9: "../boot-scaling/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzKeyedTurnScalingProperty
import p1.FuzzOrderedWriteScalingProperty
import p2.FuzzOrderedTurnScalingProperty
import p3.FuzzCellTurnScalingProperty
import p4.FuzzViewWindowScalingProperty
import p5.FuzzViewQueryScalingProperty
import p6.FuzzViewSelectionScalingProperty
import p7.FuzzTableReclaimScalingProperty
import p8.FuzzEffectsScalingProperty
import p9.FuzzBootScalingProperty
import p10.FuzzEachTurnScalingProperty
import p11.FuzzDisposeScalingProperty
import p12.FuzzRowWidthScalingProperty
import p13.FuzzDocumentKeyScalingProperty

target = Star.suite(
	[
		FuzzKeyedTurnScalingProperty.target,
		FuzzOrderedWriteScalingProperty.target,
		FuzzOrderedTurnScalingProperty.target,
		FuzzCellTurnScalingProperty.target,
		FuzzViewWindowScalingProperty.target,
		FuzzViewQueryScalingProperty.target,
		FuzzViewSelectionScalingProperty.target,
		FuzzTableReclaimScalingProperty.target,
		FuzzEffectsScalingProperty.target,
		FuzzBootScalingProperty.target,
		FuzzEachTurnScalingProperty.target,
		FuzzDisposeScalingProperty.target,
		FuzzRowWidthScalingProperty.target,
		FuzzDocumentKeyScalingProperty.target,
	]
		.concat(FuzzKeyedTurnScalingProperty.workloads)
		.concat(FuzzOrderedWriteScalingProperty.workloads)
		.concat(FuzzOrderedTurnScalingProperty.workloads)
		.concat(FuzzCellTurnScalingProperty.workloads)
		.concat(FuzzViewWindowScalingProperty.workloads)
		.concat(FuzzViewQueryScalingProperty.workloads)
		.concat(FuzzViewSelectionScalingProperty.workloads)
		.concat(FuzzTableReclaimScalingProperty.workloads)
		.concat(FuzzEffectsScalingProperty.workloads)
		.concat(FuzzBootScalingProperty.workloads)
		.concat(FuzzEachTurnScalingProperty.workloads)
		.concat(FuzzDisposeScalingProperty.workloads)
		.concat(FuzzRowWidthScalingProperty.workloads)
		.concat(FuzzDocumentKeyScalingProperty.workloads),
)

## Independently selectable properties sharing one native build.
app [target] {
	p0: "../row-mount-scaling/fuzz-package.roc",
	p1: "../mount-cost/fuzz-package.roc",
	p2: "../row-width-scaling/fuzz-package.roc",
	p3: "../view-window-scaling/fuzz-package.roc",
	p4: "../view-query-scaling/fuzz-package.roc",
	p5: "../view-selection-scaling/fuzz-package.roc",
	p6: "../table-reclaim-scaling/fuzz-package.roc",
	p7: "../each-turn-scaling/fuzz-package.roc",
	p8: "../dispose-scaling/fuzz-package.roc",
	p9: "../row-cost/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzRowMountScalingProperty
import p1.FuzzMountCostProperty
import p2.FuzzRowWidthScalingProperty
import p3.FuzzViewWindowScalingProperty
import p4.FuzzViewQueryScalingProperty
import p5.FuzzViewSelectionScalingProperty
import p6.FuzzTableReclaimScalingProperty
import p7.FuzzEachTurnScalingProperty
import p8.FuzzDisposeScalingProperty
import p9.FuzzRowCostProperty

target = Star.suite([
	FuzzRowMountScalingProperty.target,
	FuzzMountCostProperty.target,
	FuzzRowWidthScalingProperty.target,
	FuzzViewWindowScalingProperty.target,
	FuzzViewQueryScalingProperty.target,
	FuzzViewSelectionScalingProperty.target,
	FuzzTableReclaimScalingProperty.target,
	FuzzEachTurnScalingProperty.target,
	FuzzDisposeScalingProperty.target,
	FuzzRowCostProperty.target,
])

## Independently selectable properties sharing one native build.
app [target] {
	p0: "../row-mount-scaling/fuzz-package.roc",
	p1: "../table-write-scaling/fuzz-package.roc",
	p10: "../table-reclaim-scaling/fuzz-package.roc",
	p11: "../effects-scaling/fuzz-package.roc",
	p12: "../wire-encode-scaling/fuzz-package.roc",
	p13: "../port-json-scaling/fuzz-package.roc",
	p14: "../boot-scaling/fuzz-package.roc",
	p15: "../each-turn-scaling/fuzz-package.roc",
	p16: "../dispose-scaling/fuzz-package.roc",
	p17: "../row-width-scaling/fuzz-package.roc",
	p18: "../mount-cost/fuzz-package.roc",
	p19: "../settle-scaling/fuzz-package.roc",
	p2: "../oracle-scaling/fuzz-package.roc",
	p20: "../follow-scaling/fuzz-package.roc",
	p21: "../replaced-turn-scaling/fuzz-package.roc",
	p22: "../table-walk-scaling/fuzz-package.roc",
	p23: "../table-versions/fuzz-package.roc",
	p24: "../document-key-scaling/fuzz-package.roc",
	p3: "../keyed-turn-scaling/fuzz-package.roc",
	p4: "../ordered-write-scaling/fuzz-package.roc",
	p5: "../ordered-turn-scaling/fuzz-package.roc",
	p6: "../cell-turn-scaling/fuzz-package.roc",
	p7: "../view-window-scaling/fuzz-package.roc",
	p8: "../view-query-scaling/fuzz-package.roc",
	p9: "../view-selection-scaling/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzRowMountScalingProperty
import p1.FuzzTableWriteScalingProperty
import p2.FuzzOracleScalingProperty
import p3.FuzzKeyedTurnScalingProperty
import p4.FuzzOrderedWriteScalingProperty
import p5.FuzzOrderedTurnScalingProperty
import p6.FuzzCellTurnScalingProperty
import p7.FuzzViewWindowScalingProperty
import p8.FuzzViewQueryScalingProperty
import p9.FuzzViewSelectionScalingProperty
import p10.FuzzTableReclaimScalingProperty
import p11.FuzzEffectsScalingProperty
import p12.FuzzWireEncodeScalingProperty
import p13.FuzzPortJsonScalingProperty
import p14.FuzzBootScalingProperty
import p15.FuzzEachTurnScalingProperty
import p16.FuzzDisposeScalingProperty
import p17.FuzzRowWidthScalingProperty
import p18.FuzzMountCostProperty
import p19.FuzzSettleScalingProperty
import p20.FuzzFollowScalingProperty
import p21.FuzzReplacedTurnScalingProperty
import p22.FuzzTableWalkScalingProperty
import p23.FuzzTableVersionsProperty
import p24.FuzzDocumentKeyScalingProperty

target = Star.suite([
	FuzzRowMountScalingProperty.target,
	FuzzTableWriteScalingProperty.target,
	FuzzOracleScalingProperty.target,
	FuzzKeyedTurnScalingProperty.target,
	FuzzOrderedWriteScalingProperty.target,
	FuzzOrderedTurnScalingProperty.target,
	FuzzCellTurnScalingProperty.target,
	FuzzViewWindowScalingProperty.target,
	FuzzViewQueryScalingProperty.target,
	FuzzViewSelectionScalingProperty.target,
	FuzzTableReclaimScalingProperty.target,
	FuzzEffectsScalingProperty.target,
	FuzzWireEncodeScalingProperty.target,
	FuzzPortJsonScalingProperty.target,
	FuzzBootScalingProperty.target,
	FuzzEachTurnScalingProperty.target,
	FuzzDisposeScalingProperty.target,
	FuzzRowWidthScalingProperty.target,
	FuzzMountCostProperty.target,
	FuzzSettleScalingProperty.target,
	FuzzFollowScalingProperty.target,
	FuzzReplacedTurnScalingProperty.target,
	FuzzTableWalkScalingProperty.target,
	FuzzTableVersionsProperty.target,
	FuzzDocumentKeyScalingProperty.target,
])

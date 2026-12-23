## Independently selectable properties sharing one native build.
app [target] {
	p0: "../keyed-turn-scaling/fuzz-package.roc",
	p1: "../ordered-turn-scaling/fuzz-package.roc",
	p2: "../cell-turn-scaling/fuzz-package.roc",
	p3: "../replaced-turn-scaling/fuzz-package.roc",
	p4: "../effects-scaling/fuzz-package.roc",
	p5: "../document-key-scaling/fuzz-package.roc",
	p6: "../boot-scaling/fuzz-package.roc",
	p7: "../turn-cost/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzKeyedTurnScalingProperty
import p1.FuzzOrderedTurnScalingProperty
import p2.FuzzCellTurnScalingProperty
import p3.FuzzReplacedTurnScalingProperty
import p4.FuzzEffectsScalingProperty
import p5.FuzzDocumentKeyScalingProperty
import p6.FuzzBootScalingProperty
import p7.FuzzTurnCostProperty

target = Star.suite([
	FuzzKeyedTurnScalingProperty.target,
	FuzzOrderedTurnScalingProperty.target,
	FuzzCellTurnScalingProperty.target,
	FuzzReplacedTurnScalingProperty.target,
	FuzzEffectsScalingProperty.target,
	FuzzDocumentKeyScalingProperty.target,
	FuzzBootScalingProperty.target,
	FuzzTurnCostProperty.target,
])

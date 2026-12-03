## Independently selectable properties sharing one native build.
app [target] {
	p0: "../row-mount-scaling/fuzz-package.roc",
	p1: "../table-write-scaling/fuzz-package.roc",
	p2: "../oracle-scaling/fuzz-package.roc",
	p3: "../keyed-turn-scaling/fuzz-package.roc",
	p4: "../ordered-write-scaling/fuzz-package.roc",
	p5: "../ordered-turn-scaling/fuzz-package.roc",
	p6: "../cell-turn-scaling/fuzz-package.roc",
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

target = Star.suite([
	FuzzRowMountScalingProperty.target,
	FuzzTableWriteScalingProperty.target,
	FuzzOracleScalingProperty.target,
	FuzzKeyedTurnScalingProperty.target,
	FuzzOrderedWriteScalingProperty.target,
	FuzzOrderedTurnScalingProperty.target,
	FuzzCellTurnScalingProperty.target,
])

## Independently selectable properties sharing one native build.
app [target] {
	p0: "../row-mount-scaling/fuzz-package.roc",
	p1: "../table-write-scaling/fuzz-package.roc",
	p2: "../oracle-scaling/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzRowMountScalingProperty
import p1.FuzzTableWriteScalingProperty
import p2.FuzzOracleScalingProperty

target = Star.suite([
	FuzzRowMountScalingProperty.target,
	FuzzTableWriteScalingProperty.target,
	FuzzOracleScalingProperty.target,
])

## Independently selectable properties sharing one native build.
app [target] {
	p0: "../table-write-scaling/fuzz-package.roc",
	p1: "../table-walk-scaling/fuzz-package.roc",
	p2: "../table-versions/fuzz-package.roc",
	p3: "../ordered-write-scaling/fuzz-package.roc",
	p4: "../follow-scaling/fuzz-package.roc",
	p5: "../settle-scaling/fuzz-package.roc",
	p6: "../oracle-scaling/fuzz-package.roc",
	p7: "../wire-encode-scaling/fuzz-package.roc",
	p8: "../port-json-scaling/fuzz-package.roc",
	p9: "../update-values/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzTableWriteScalingProperty
import p1.FuzzTableWalkScalingProperty
import p2.FuzzTableVersionsProperty
import p3.FuzzOrderedWriteScalingProperty
import p4.FuzzFollowScalingProperty
import p5.FuzzSettleScalingProperty
import p6.FuzzOracleScalingProperty
import p7.FuzzWireEncodeScalingProperty
import p8.FuzzPortJsonScalingProperty
import p9.FuzzUpdateValuesProperty

target = Star.suite([
	FuzzTableWriteScalingProperty.target,
	FuzzTableWalkScalingProperty.target,
	FuzzTableVersionsProperty.target,
	FuzzOrderedWriteScalingProperty.target,
	FuzzFollowScalingProperty.target,
	FuzzSettleScalingProperty.target,
	FuzzOracleScalingProperty.target,
	FuzzWireEncodeScalingProperty.target,
	FuzzPortJsonScalingProperty.target,
	FuzzUpdateValuesProperty.target,
])

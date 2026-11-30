## Independently selectable properties sharing one native build.
app [target] {
	p0: "../row-mount-scaling/fuzz-package.roc",
	p1: "../table-write-scaling/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0-rc1/47WEERg4Tv2vSQ2YZhenqkxy2TEE38sJpfUkX1UgsRR8.tar.zst",
}

import star.Star
import p0.FuzzRowMountScalingProperty
import p1.FuzzTableWriteScalingProperty

target = Star.suite([
	FuzzRowMountScalingProperty.target,
	FuzzTableWriteScalingProperty.target,
])

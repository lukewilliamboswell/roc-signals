## Independently selectable properties sharing one native build.
app [target] {
	p0: "fuzz/structure/fuzz-package.roc",
	p1: "fuzz/dom/fuzz-package.roc",
	p2: "fuzz/markup/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0-rc1/47WEERg4Tv2vSQ2YZhenqkxy2TEE38sJpfUkX1UgsRR8.tar.zst",
}

import star.Star
import p0.FuzzStructureProperty
import p1.FuzzDomProperty
import p2.FuzzMarkupProperty

target = Star.suite([
	FuzzStructureProperty.target,
	FuzzDomProperty.target,
	FuzzMarkupProperty.target,
])

## Independently selectable properties sharing one native build.
app [target] {
	p0: "../dom/fuzz-package.roc",
	p1: "../markup/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzDomProperty
import p1.FuzzMarkupProperty

target = Star.suite([
	FuzzDomProperty.target,
	FuzzMarkupProperty.target,
])

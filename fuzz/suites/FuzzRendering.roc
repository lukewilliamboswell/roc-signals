## Independently selectable properties sharing one native build.
app [target] {
	p0: "../structure/fuzz-package.roc",
	p1: "../dom/fuzz-package.roc",
	p2: "../markup/fuzz-package.roc",
	p3: "../block-readers/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzStructureProperty
import p1.FuzzDomProperty
import p2.FuzzMarkupProperty
import p3.FuzzBlockReadersProperty

target = Star.suite([
	FuzzStructureProperty.target,
	FuzzDomProperty.target,
	FuzzMarkupProperty.target,
	FuzzBlockReadersProperty.target,
])

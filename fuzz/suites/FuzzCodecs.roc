## Independently selectable properties sharing one native build.
app [target] {
	p0: "../wire/fuzz-package.roc",
	p1: "../port-json/fuzz-package.roc",
	p2: "../boot/fuzz-package.roc",
	p3: "../result-readers/fuzz-package.roc",
	p4: "../crypto/fuzz-package.roc",
	p5: "../block-readers/fuzz-package.roc",
	p6: "../edited-fields/fuzz-package.roc",
	p7: "../branch-templates/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzWireProperty
import p1.FuzzPortJsonProperty
import p2.FuzzBootProperty
import p3.FuzzResultReadersProperty
import p4.FuzzCryptoProperty
import p5.FuzzBlockReadersProperty
import p6.FuzzEditedFieldsProperty
import p7.FuzzBranchTemplatesProperty

target = Star.suite([
	FuzzWireProperty.target,
	FuzzPortJsonProperty.target,
	FuzzBootProperty.target,
	FuzzResultReadersProperty.target,
	FuzzCryptoProperty.target,
	FuzzBlockReadersProperty.target,
	FuzzEditedFieldsProperty.target,
	FuzzBranchTemplatesProperty.target,
])

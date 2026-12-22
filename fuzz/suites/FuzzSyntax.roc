## Independently selectable properties sharing one native build.
app [target] {
	p0: "../links/fuzz-package.roc",
	p1: "../base64/fuzz-package.roc",
	p10: "../reconcile/fuzz-package.roc",
	p11: "../fx-admission/fuzz-package.roc",
	p12: "../file-type/fuzz-package.roc",
	p13: "../table-write-matrix/fuzz-package.roc",
	p14: "../selection-algebra/fuzz-package.roc",
	p15: "../ordered-place-matrix/fuzz-package.roc",
	p16: "../ordered-table-changes/fuzz-package.roc",
	p17: "../turns/fuzz-package.roc",
	p18: "../selected-rows/fuzz-package.roc",
	p2: "../scm-parse/fuzz-package.roc",
	p3: "../protocol-facts/fuzz-package.roc",
	p4: "../url/fuzz-package.roc",
	p5: "../names/fuzz-package.roc",
	p6: "../masks/fuzz-package.roc",
	p7: "../table-changes/fuzz-package.roc",
	p8: "../view-follow/fuzz-package.roc",
	p9: "../fx-core/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzLinksProperty
import p1.FuzzBase64Property
import p2.FuzzScmParseProperty
import p3.FuzzProtocolFactsProperty
import p4.FuzzUrlProperty
import p5.FuzzNamesProperty
import p6.FuzzMasksProperty
import p7.FuzzTableChangesProperty
import p8.FuzzViewFollowProperty
import p9.FuzzFxCoreProperty
import p10.FuzzReconcileProperty
import p11.FuzzFxAdmissionProperty
import p12.FuzzFileTypeProperty
import p13.FuzzTableWriteMatrixProperty
import p14.FuzzSelectionAlgebraProperty
import p15.FuzzOrderedPlaceMatrixProperty
import p16.FuzzOrderedTableChangesProperty
import p17.FuzzTurnsProperty
import p18.FuzzSelectedRowsProperty

target = Star.suite([
	FuzzLinksProperty.target,
	FuzzBase64Property.target,
	FuzzScmParseProperty.target,
	FuzzProtocolFactsProperty.target,
	FuzzUrlProperty.target,
	FuzzNamesProperty.target,
	FuzzMasksProperty.target,
	FuzzTableChangesProperty.target,
	FuzzViewFollowProperty.target,
	FuzzFxCoreProperty.target,
	FuzzReconcileProperty.target,
	FuzzFxAdmissionProperty.target,
	FuzzFileTypeProperty.target,
	FuzzTableWriteMatrixProperty.target,
	FuzzSelectionAlgebraProperty.target,
	FuzzOrderedPlaceMatrixProperty.target,
	FuzzOrderedTableChangesProperty.target,
	FuzzTurnsProperty.target,
	FuzzSelectedRowsProperty.target,
])

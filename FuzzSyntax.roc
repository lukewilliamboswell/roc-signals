## Independently selectable properties sharing one native build.
app [target] {
	p0: "fuzz/links/fuzz-package.roc",
	p1: "fuzz/base64/fuzz-package.roc",
	p10: "fuzz/reconcile/fuzz-package.roc",
	p11: "fuzz/fx-admission/fuzz-package.roc",
	p12: "fuzz/file-type/fuzz-package.roc",
	p2: "fuzz/scm-parse/fuzz-package.roc",
	p3: "fuzz/protocol-facts/fuzz-package.roc",
	p4: "fuzz/url/fuzz-package.roc",
	p5: "fuzz/names/fuzz-package.roc",
	p6: "fuzz/masks/fuzz-package.roc",
	p7: "fuzz/table-changes/fuzz-package.roc",
	p8: "fuzz/view-follow/fuzz-package.roc",
	p9: "fuzz/fx-core/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0-rc1/47WEERg4Tv2vSQ2YZhenqkxy2TEE38sJpfUkX1UgsRR8.tar.zst",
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
])

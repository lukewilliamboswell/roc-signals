## Independently selectable properties sharing one native build.
app [target] {
	p0: "../startup-placeholders/fuzz-package.roc",
	p1: "../table-view/fuzz-package.roc",
	p2: "../../tests/apps/effects/fuzz-package.roc",
	p3: "../../tests/apps/controls/fuzz-package.roc",
	p4: "../keyed-selection/fuzz-package.roc",
	p5: "../ordered-view/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0-rc1/47WEERg4Tv2vSQ2YZhenqkxy2TEE38sJpfUkX1UgsRR8.tar.zst",
}

import star.Star
import p0.FuzzStartupPlaceholdersProperty
import p1.FuzzTableViewProperty
import p2.FuzzFxChannelProperty
import p3.FuzzControlsProperty
import p4.FuzzKeyedSelectionProperty
import p5.FuzzOrderedViewProperty

target = Star.suite([
	FuzzStartupPlaceholdersProperty.target,
	FuzzTableViewProperty.target,
	FuzzFxChannelProperty.target,
	FuzzControlsProperty.target,
	FuzzKeyedSelectionProperty.target,
	FuzzOrderedViewProperty.target,
])

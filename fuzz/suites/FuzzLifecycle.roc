## Independently selectable properties sharing one native build.
app [target] {
	p0: "../startup-placeholders/fuzz-package.roc",
	p1: "../table-view/fuzz-package.roc",
	p2: "../../tests/apps/effects/fuzz-package.roc",
	p3: "../../tests/apps/controls/fuzz-package.roc",
	p4: "../keyed-selection/fuzz-package.roc",
	p5: "../ordered-view/fuzz-package.roc",
	p6: "../view-ranges/fuzz-package.roc",
	p7: "../selectable-table/fuzz-package.roc",
	p8: "../selection-gestures/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Star
import p0.FuzzStartupPlaceholdersProperty
import p1.FuzzTableViewProperty
import p2.FuzzFxChannelProperty
import p3.FuzzControlsProperty
import p4.FuzzKeyedSelectionProperty
import p5.FuzzOrderedViewProperty
import p6.FuzzViewRangesProperty
import p7.FuzzSelectableTableProperty
import p8.FuzzSelectionGesturesProperty

target = Star.suite([
	FuzzStartupPlaceholdersProperty.target,
	FuzzTableViewProperty.target,
	FuzzFxChannelProperty.target,
	FuzzControlsProperty.target,
	FuzzKeyedSelectionProperty.target,
	FuzzOrderedViewProperty.target,
	FuzzViewRangesProperty.target,
	FuzzSelectableTableProperty.target,
	FuzzSelectionGesturesProperty.target,
])

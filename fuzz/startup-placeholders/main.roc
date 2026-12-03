app [target] {
	engine: "../../engine/main-fuzz.roc",
	pf: "../../platform/main-fuzz.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import FuzzStartupPlaceholdersProperty

target = FuzzStartupPlaceholdersProperty.target

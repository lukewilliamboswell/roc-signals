app [target] {
	cbor: "https://github.com/lukewilliamboswell/roc-cbor/releases/download/0.6.4-rc.1/32L5k5DXadhmQePQrTHxBbc2hnjPCMgB8mHp7xEDvcX.tar.zst",
	engine: "../../engine/main-fuzz.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import FuzzWireProperty

target = FuzzWireProperty.target

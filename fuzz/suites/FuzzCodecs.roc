## Independently selectable properties sharing one native build.
app [target] {
	p0: "../wire/fuzz-package.roc",
	p1: "../port-json/fuzz-package.roc",
	p2: "../boot/fuzz-package.roc",
	p3: "../result-readers/fuzz-package.roc",
	p4: "../crypto/fuzz-package.roc",
	p5: "../wire-encode-scaling/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0-rc1/47WEERg4Tv2vSQ2YZhenqkxy2TEE38sJpfUkX1UgsRR8.tar.zst",
}

import star.Star
import p0.FuzzWireProperty
import p1.FuzzPortJsonProperty
import p2.FuzzBootProperty
import p3.FuzzResultReadersProperty
import p4.FuzzCryptoProperty
import p5.FuzzWireEncodeScalingProperty

target = Star.suite([
	FuzzWireProperty.target,
	FuzzPortJsonProperty.target,
	FuzzBootProperty.target,
	FuzzResultReadersProperty.target,
	FuzzCryptoProperty.target,
	FuzzWireEncodeScalingProperty.target,
])

## Independently selectable properties sharing one native build.
app [target] {
	p0: "fuzz/wire/fuzz-package.roc",
	p1: "fuzz/port-json/fuzz-package.roc",
	p2: "fuzz/boot/fuzz-package.roc",
	p3: "fuzz/result-readers/fuzz-package.roc",
	p4: "fuzz/crypto/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0-rc1/47WEERg4Tv2vSQ2YZhenqkxy2TEE38sJpfUkX1UgsRR8.tar.zst",
}

import star.Star
import p0.FuzzWireProperty
import p1.FuzzPortJsonProperty
import p2.FuzzBootProperty
import p3.FuzzResultReadersProperty
import p4.FuzzCryptoProperty

target = Star.suite([
	FuzzWireProperty.target,
	FuzzPortJsonProperty.target,
	FuzzBootProperty.target,
	FuzzResultReadersProperty.target,
	FuzzCryptoProperty.target,
])

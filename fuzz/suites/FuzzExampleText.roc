## Independently selectable properties sharing one native build.
app [target] {
	p0: "../../examples/csv-converter/fuzz-package.roc",
	p1: "../../examples/markdown-editor/fuzz-package.roc",
	p2: "../../examples/conduit/fuzz-package.roc",
	p3: "../../examples/field-notes/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0-rc1/47WEERg4Tv2vSQ2YZhenqkxy2TEE38sJpfUkX1UgsRR8.tar.zst",
}

import star.Star
import p0.FuzzCsvConverterProperty
import p1.FuzzMarkdownEditorProperty
import p1.FuzzMarkdownHtmlProperty
import p2.FuzzConduitProperty
import p3.FuzzFieldNotesProperty

target = Star.suite([
	FuzzCsvConverterProperty.target,
	FuzzMarkdownEditorProperty.target,
	FuzzMarkdownHtmlProperty.target,
	FuzzConduitProperty.target,
	FuzzFieldNotesProperty.target,
])

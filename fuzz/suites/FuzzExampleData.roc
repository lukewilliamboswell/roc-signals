## Independently selectable properties sharing one native build.
app [target] {
	p0: "../../examples/form-builder/fuzz-package.roc",
	p1: "../../examples/kanban-board/fuzz-package.roc",
	p2: "../../examples/data-grid/fuzz-package.roc",
	p3: "../../examples/spreadsheet-lite/fuzz-package.roc",
	p4: "../../examples/log-explorer/fuzz-package.roc",
	p5: "../../examples/million-row-explorer/fuzz-package.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0-rc1/47WEERg4Tv2vSQ2YZhenqkxy2TEE38sJpfUkX1UgsRR8.tar.zst",
}

import star.Star
import p0.FuzzFormBuilderProperty
import p1.FuzzKanbanBoardProperty
import p2.FuzzDataGridProperty
import p3.FuzzSpreadsheetLiteProperty
import p4.FuzzLogExplorerProperty
import p4.FuzzLogScrollMapProperty
import p5.FuzzMillionRowExplorerAggregatesProperty

target = Star.suite([
	FuzzFormBuilderProperty.target,
	FuzzKanbanBoardProperty.target,
	FuzzDataGridProperty.target,
	FuzzSpreadsheetLiteProperty.target,
	FuzzLogExplorerProperty.target,
	FuzzLogScrollMapProperty.target,
	FuzzMillionRowExplorerAggregatesProperty.target,
])

app [main] {
	dev: "../../../cli/store-reload/main.roc",
	pf: platform "../../../platform/main.roc",
}

import pf.Engine
import dev.StoreReload
import Score

store = Engine.store(Score.Scoreboard, Engine.Cells.map2(Engine.cell(40.U32), Engine.cell(10.U32), |bonus, count| { bonus, count }))

main : Engine.Program
main = {
	{ count, bonus } = store.cells()
	StoreReload.program({
		start: |_| store,
		view: |_| Score.number_view({ count, bonus, factor: 3 }),
		cells: [StoreReload.u32("scoreboard.bonus", bonus), StoreReload.u32("scoreboard.count", count)],
	})
}

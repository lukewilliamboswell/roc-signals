app [main] {
	dev: "../../../cli/store-reload/main.roc",
	pf: platform "../../../platform/main.roc",
}

import pf.Engine
import dev.StoreReload
import Score

main : Engine.Program
main = {
	{ count, bonus } = Score.before.cells()
	StoreReload.program({
		start: |_| Score.before,
		view: |_| Score.number_view({ count, bonus, factor: 2 }),
		cells: [StoreReload.u32("scoreboard.count", count), StoreReload.u32("scoreboard.bonus", bonus)],
	})
}

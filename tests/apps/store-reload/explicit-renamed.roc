app [main] {
	dev: "../../../cli/store-reload/main.roc",
	pf: platform "../../../platform/main.roc",
}

import pf.Engine
import dev.StoreReload
import Score

main : Engine.Program
main = {
	{ score, bonus } = Score.after_rename.cells()
	StoreReload.program({
		start: |_| Score.after_rename,
		view: |_| Score.number_view({ count: score.points, bonus: bonus.amount, factor: 3 }),
		cells: [StoreReload.u32("score.amount", score.points), StoreReload.u32("bonus.amount", bonus.amount)],
	})
}

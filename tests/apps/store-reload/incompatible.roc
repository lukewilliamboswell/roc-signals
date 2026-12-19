app [main] {
	dev: "../../../cli/store-reload/main.roc",
	pf: platform "../../../platform/main.roc",
}

import pf.Engine
import dev.StoreReload
import Score

store = Engine.store(
	Score.Scoreboard,
	{
		count: Engine.cell("fresh"),
		bonus: Engine.cell(40.U32),
	}.Engine.Cells,
)

main : Engine.Program
main = {
	{ count, bonus } = store.cells()
	StoreReload.program({
		start: |_| store,
		view: |_| Score.view({
			count: count.signal(),
			bonus: bonus.signal(),
			result: Engine.const("text counter"),
			add: Engine.does([count.set("edited")]),
			boost: Engine.does([bonus.update(|value| value + 1)]),
		}),
		cells: [StoreReload.str("scoreboard.count", count), StoreReload.u32("scoreboard.bonus", bonus)],
	})
}

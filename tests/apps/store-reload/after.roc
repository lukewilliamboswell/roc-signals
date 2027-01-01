app [main] {
	dev: "../../../cli/store-reload/main.roc",
	pf: platform "../../../platform/main.roc",
}

import pf.Engine
import dev.StoreReload
import Score

store = Engine.store(Score.Scoreboard, Engine.Cells.map2(Engine.cell(40.U32), Engine.cell(10.U32), |bonus, count| { score: { amount: count }, bonus: { amount: bonus } }))

main : Engine.Program
main = StoreReload.program_derived({
	store,
	view: |{ score, bonus }| Score.number_view({ count: score.amount, bonus: bonus.amount, factor: 3 }),
})

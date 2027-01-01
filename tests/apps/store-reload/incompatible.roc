app [main] {
	dev: "../../../cli/store-reload/main.roc",
	pf: platform "../../../platform/main.roc",
}

import pf.Engine
import dev.StoreReload
import Score

fresh : Str
fresh = "fresh"

store = Engine.store(
	Score.Scoreboard,
	{
		score: Engine.cell(fresh).map(|cell| { amount: cell }),
		bonus: Engine.cell(40.U32).map(|cell| { amount: cell }),
	}.Engine.Cells,
)

main : Engine.Program
main = StoreReload.program_derived({
	store,
	view: |{ score, bonus }| Score.view({
		count: score.amount.signal(),
		bonus: bonus.amount.signal(),
		result: Engine.const("text counter"),
		add: Engine.does([score.amount.set("edited")]),
		boost: Engine.does([bonus.amount.update(|value| value + 1)]),
	}),
})

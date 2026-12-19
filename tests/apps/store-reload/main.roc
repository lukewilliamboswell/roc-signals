app [main] { pf: platform "../../../platform/main.roc" }

import pf.Engine
import Score

main : Engine.Program
main = Engine.program_store(
	{},
	|_| Score.before,
	|_| {
		{ score, bonus } = Score.before.cells()
		Score.number_view({ count: score.amount, bonus: bonus.amount, factor: 2 })
	},
)

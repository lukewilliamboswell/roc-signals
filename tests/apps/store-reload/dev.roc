app [main] {
	dev: "../../../cli/store-reload/main.roc",
	pf: platform "../../../platform/main.roc",
}

import pf.Engine
import dev.StoreReload
import Score

main : Engine.Program
main = StoreReload.program_derived({
	store: Score.before,
	view: |{ score, bonus }| Score.number_view({ count: score.amount, bonus: bonus.amount, factor: 2 }),
})

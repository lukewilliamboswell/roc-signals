app [main] {
	dev: "../../../cli/store-reload/main.roc",
	pf: platform "../../../platform/main.roc",
}

import pf.Engine
import dev.StoreReload
import Score

main : Engine.Program
main = StoreReload.program_derived({
	store: Score.after_rename,
	view: |{ score, bonus }| Score.number_view({ count: score.points, bonus: bonus.amount, factor: 3 }),
})

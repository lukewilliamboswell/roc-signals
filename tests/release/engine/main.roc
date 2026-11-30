app [main] { engine: "https://example.invalid/0.8.0-rc1/ENGINE.tar.zst", pf: platform "./platform.roc" }

import engine.Engine
import engine.EngineHost
import Fixture

main : Engine.Program({})
main = Fixture.program

expect {
	driver = EngineHost.driver(main)
	(state, commands, work) = (driver.init)([])
	(store, sites) = EngineHost.split(state)
	(next, changed, next_work) = (driver.event)(EngineHost.join(store, sites), commands, work, 1, 0, "typed".to_utf8())
	typed = Str.from_utf8_lossy(changed).contains("typed")
	(_, received, _) = (driver.handles)(next, changed, next_work, 1, 1, [1], [Box.box(731.U64)])
	driver.version == 24 and Str.from_utf8_lossy((driver.keys)()).contains("fixture") and typed and Str.from_utf8_lossy(received).contains("731")
}

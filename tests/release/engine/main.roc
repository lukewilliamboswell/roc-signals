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
	policy : EngineHost.ServicePolicy
	policy = { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }
	ask = EngineHost.service_ask(
		{ kind: 42, payload: [7], handles: [], policy, local_refusal: None },
		|outcome| match outcome {
			Answered({ tag: 43, payload: [n], handles: [] }) => Ok(n)
			Refused => Err(Refused)
			_ => Err(Bad)
		},
	)
	unwrapped = EngineHost.unwrap_ask(ask)
	ask_ok = match unwrapped.request {
		ServiceRequest(req) => {
			data = EngineHost.service_request_data(req)
			data.kind == 42 and data.payload == [7] and (unwrapped.read)(EngineHost.service_result(Answered({ tag: 43, payload: [9], handles: [] }))) == Ok(9) and (unwrapped.read)(EngineHost.service_result(Refused)) == Err(Refused)
		}
		_ => Bool.False
	}
	cmd_ok = match EngineHost.unwrap_ask(Engine.command(EngineHost.service_command({ kind: 44, payload: [5], handles: [] }))).request {
		ServiceCommand(cmd) => {
			data = EngineHost.service_command_data(cmd)
			data.kind == 44 and data.payload == [5]
		}
		_ => Bool.False
	}
	driver.version == 28 and Str.from_utf8_lossy((driver.keys)()).contains("fixture") and typed and Str.from_utf8_lossy(received).contains("731") and ask_ok and cmd_ok
}

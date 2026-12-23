import engine.Core
import engine.EngineHost
import engine.Services
import star.Fuzz

## The reference encoder writes little-endian fields independently of Core.
little_endian : U64, U64 -> List(U8)
little_endian = |number, width| {
	var $remaining = number
	var $bytes = []
	for _ in (0.U64).until(width) {
		$bytes = $bytes.append(($remaining % 256).to_u8_wrap())
		$remaining = $remaining // 256
	}
	$bytes
}

read_little_endian : List(U8) -> U64
read_little_endian = |bytes| {
	var $place = 1.U64
	var $number = 0.U64
	for octet in bytes {
		$number = $number + $place * octet.to_u64()
		$place = $place * 256
	}
	$number
}

answer : List(U8), U64 -> List(U8)
answer = |bytes, count| [32, 1, 1, 4].concat(little_endian(count, 4)).concat(little_endian(bytes.len(), 4)).concat(bytes)

check_answer : List(U8), List(EngineHost.HostHandle) -> {}
check_answer = |bytes, handles| {
	header = bytes.take_first(12)
	framed =
		header.len() == 12 and
			header.first() == Ok(32) and
				(header.get(1) == Ok(0) or header.get(1) == Ok(1)) and
					read_little_endian(header.sublist({ start: 4, len: 4 })) == handles.len() and
						read_little_endian(header.sublist({ start: 8, len: 4 })) == bytes.len() - 12
	match Services.read_answer(bytes, handles) {
		Ok(decoded) => {
			expected = {
				ended: header.get(1) == Ok(1),
				answer: {
					tag: read_little_endian(header.sublist({ start: 2, len: 2 })).to_u16_wrap(),
					payload: bytes.drop_first(12),
					handles,
				},
			}
			if !framed or decoded != expected {
				crash "a service answer differs from its framed fields"
			}
		}
		Err(_) => if framed {
			crash "a complete service answer was rejected"
		}
	}
	{}
}

## A real service plan emits one command and one awaited request. Its framed
## tokens, count, payload and progress interval match the reference bytes.
check_commands : List(U8), List(EngineHost.HostHandle) -> {}
check_commands = |bytes, handles| {
	policy = { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShotWithProgress, exclusive: 0 }
	view = Core.state(
		{},
		|unit| {
			reader : EngineHost.ServiceOutcome -> Try({}, [])
			reader = |_| Ok({})
			request = EngineHost.service_ask({ kind: 1025, payload: bytes, handles, policy, local_refusal: None }, reader)
			command = Core.command(EngineHost.service_command({ kind: 1026, payload: bytes, handles }))
			reaction = Core.ignore({}).with_progress({ every_ms: 17 }, unit.on_progress(|_, _, _| {}))
			Core.watch(Core.const({}), |_| [command, request], reaction)
		},
	)
	(mounted, commands) = Core.take_cmds(Core.mount(view), [])
	body = handles.fold(little_endian(handles.len(), 4), |encoded, handle| encoded.concat(little_endian(handle.token(), 8))).concat(little_endian(bytes.len(), 4)).concat(bytes)
	expected = [0, 33, 2, 4].concat(body).concat([32]).concat(little_endian(1, 8)).concat([1, 4, 17, 0, 0, 0]).concat(body)
	if commands != expected or Core.fx_live(mounted) != [1] or Core.settled(mounted).is_err() {
		crash "service command or request differs from its reference framing or lifecycle"
	}
	{}
}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	count = (bytes.first() ?? 0).to_u64() % 5
	var $handles = []
	for index in (0.U64).until(count) {
		$handles = $handles.append(EngineHost.handle_from_box(Box.box(16777216 + 65536 + index)))
	}
	complete = answer(bytes, count)
	check_answer(bytes, $handles)
	check_answer(complete, $handles)
	check_answer(complete.drop_last(1), $handles)
	check_answer(complete.append(0), $handles)
	check_answer(complete, $handles.append(EngineHost.handle_from_box(Box.box(16842756))))
	check_commands(bytes, $handles)
	Fuzz.keep
}

FuzzServiceWireProperty := [].{
	target = Fuzz.target_with({
		name: "service-wire",
		generator: Fuzz.list(Fuzz.u8, 256),
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || [] }),
			Fuzz.example({ name: "four-handles-and-bytes", revision: "1", make: || [4, 128, 0, 255, 17] }),
			Fuzz.example({ name: "invalid-flag", revision: "1", make: || [32, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0] }),
		],
		test,
		show: Str.inspect,
	})
}

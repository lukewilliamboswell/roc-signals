import engine.EngineHost
import FileInternal
import PortWire
import WebServiceWire
import engine.Engine exposing [Elem, In, Signal]
import PortJson
import PortRegistry

## Typed ports: services the page's JavaScript supplies, for what the
## platform does not model itself (IndexedDB, a save-file picker, a socket).
##
## A port has a namespaced name (`"example.org/notes/list"`) and one of three
## shapes:
##
## - a [Command] sends a value to JavaScript and forgets it;
## - a [Call] sends a value and awaits one answer, like an HTTP request;
## - a [Subscription] sends an argument and receives any number of messages
##   until its site is disposed or the JavaScript ends it.
##
## Keep a module's ports in one annotated record, using constructors such as
## `Port.call({ name })`. `Port.registrations` derives every entry for
## `Program.with_ports`, so a port in that record cannot be left out. Use
## those same values wherever the app sends on them, with their own types.
## The page passes one handler per registered port in the `ports` option of
## `mountRocEngineApp`, and the runtime refuses to mount a page whose
## handlers do not match the registrations.
##
## Values cross as JSON in the `PortJson` format, derived from their types:
## the JavaScript receives and answers plain data (objects, arrays, strings,
## numbers, booleans and `null`), with `Wire.Bytes` as a `Uint8Array` and an
## `FileInternal.File` as the browser's own `File`, carried beside the text rather
## than encoded in it. Anything a port's JavaScript answers is checked
## against the type the app expects; an answer that does not fit is the
## typed `Undecodable` error, never a crash. A value whose containers nest
## more than 512 deep is not sent: a call or a subscription answers
## `TooDeep`, and a command is reported to the page's console and its
## `onPortFault`.
##
## Everything goes through the effect channel. A call or a subscription is
## an awaited request: it counts against the in-flight bound, is answered
## `Refused` beyond it, and its answers are ordinary result turns. A call
## survives its site's disposal and is answered to the nearest surviving
## ancestor, as an HTTP request is; a subscription is stopped by disposal.
## Under `Engine.watch_latest` or `Engine.resource` a newer value stops the older
## value's calls, and the JavaScript sees its `AbortSignal` abort.
Port := [].{

	# Format hooks do not resolve through a re-exported alias on ce942d6:
	# https://github.com/roc-lang/roc/issues/13022 . Keep this public format
	# concrete; catalogue mutation still belongs to the internal registry.
	## The format used to derive a record of ports. It visits fixed fields,
	## including nested records, and rejects fields that are ordinary data.
	## It is not for apps to name: `Port.registrations` derives through it.
	## It and its hooks are public because format derivation cannot resolve
	## a format's hooks through a public alias
	## (https://github.com/roc-lang/roc/issues/13022; design.md, compiler
	## limitations).
	Registering :: [Records].{

		## Keep each record field's authored name in the derived walk.
		rename_field : Registering, Str -> Str
		rename_field = |_, name| name

		## Visit every field of a record in derivation order. Nested records
		## retain their full field path when an invalid field is reported.
		encode_record : Walk, U64, (Walk, (Walk, Str, (Walk -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)
		encode_record = |walk, count, write_fields| PortRegistry.record(walk, count, write_fields)

		## Refuse a data field of type Str when deriving port registrations.
		encode_str : Str, Walk -> Try(Walk, [])
		encode_str = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type Bool when deriving port registrations.
		encode_bool : Bool, Walk -> Try(Walk, [])
		encode_bool = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type U8 when deriving port registrations.
		encode_u8 : U8, Walk -> Try(Walk, [])
		encode_u8 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type I8 when deriving port registrations.
		encode_i8 : I8, Walk -> Try(Walk, [])
		encode_i8 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type U16 when deriving port registrations.
		encode_u16 : U16, Walk -> Try(Walk, [])
		encode_u16 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type I16 when deriving port registrations.
		encode_i16 : I16, Walk -> Try(Walk, [])
		encode_i16 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type U32 when deriving port registrations.
		encode_u32 : U32, Walk -> Try(Walk, [])
		encode_u32 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type I32 when deriving port registrations.
		encode_i32 : I32, Walk -> Try(Walk, [])
		encode_i32 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type U64 when deriving port registrations.
		encode_u64 : U64, Walk -> Try(Walk, [])
		encode_u64 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type I64 when deriving port registrations.
		encode_i64 : I64, Walk -> Try(Walk, [])
		encode_i64 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type U128 when deriving port registrations.
		encode_u128 : U128, Walk -> Try(Walk, [])
		encode_u128 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type I128 when deriving port registrations.
		encode_i128 : I128, Walk -> Try(Walk, [])
		encode_i128 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type F32 when deriving port registrations.
		encode_f32 : F32, Walk -> Try(Walk, [])
		encode_f32 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type F64 when deriving port registrations.
		encode_f64 : F64, Walk -> Try(Walk, [])
		encode_f64 = |_value, walk| PortRegistry.reject(walk)

		## Refuse a data field of type Dec when deriving port registrations.
		encode_dec : Dec, Walk -> Try(Walk, [])
		encode_dec = |_value, walk| PortRegistry.reject(walk)

		## Reject a list field rather than registering only some of its items.
		encode_list : Walk, U64, (Walk, (Walk, (Walk -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)
		encode_list = |walk, _count, _write_items| PortRegistry.reject(walk)

		## Reject tuples: names in a port record identify its declared fields.
		encode_tuple : Walk, U64, (Walk, (Walk, (Walk -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)
		encode_tuple = |walk, _count, _write_items| PortRegistry.reject(walk)

		## Reject ordinary tag values: a port record declares fixed port fields.
		encode_tag : Walk, Str, U64, (Walk, (Walk, (Walk -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)
		encode_tag = |walk, _name, _count, _write_payloads| PortRegistry.reject(walk)

		## Reject dictionary fields rather than interpreting data keys as ports.
		encode_dict : Walk, U64, (Walk, (Walk, (Walk -> Try(Walk, err)), (Walk -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)
		encode_dict = |walk, _count, _write_entries| PortRegistry.reject(walk)

		## Reject byte payloads: the record declares ports, not their messages.
		encode_bytes : Registering, List(U8), Walk -> Try(Walk, [])
		encode_bytes = |_, _bytes, walk| PortRegistry.reject(walk)

		## Reject File payloads: a port value carries its declared message type.
		encode_file : Registering, FileInternal.File, Walk -> Try(Walk, [])
		encode_file = |_, _file, walk| PortRegistry.reject(walk)
	}

	## The state passed through registration derivation. A record's derived
	## encoder uses this type; Port.registrations starts and finishes the walk.
	## It is not for apps to name; it is public because `Registering`'s hooks
	## name it (https://github.com/roc-lang/roc/issues/13022).
	Walk : PortRegistry.Walk

	## Derive every declaration from one record of named ports, including
	## nested records. The catalogue permits at most 64 ports, unique names
	## of 1 to 128 UTF-8 bytes, and Every bounds of 1 to 1024. Invalid records
	## are contract errors here, at compile time for a top-level constant.
	registrations : ports -> List(PortRegistry.Registration)
		where [ports.encoder_for : Registering -> (ports, Walk -> Try(Walk, []))]
	registrations = |ports| match PortRegistry.collect(ports, Registering.Records) {
		Ok(declarations) => declarations
		Err(message) => crash message
	}

	## Why a port request has no value for the app.
	##
	## - `Refused`: the in-flight bound turned the request away.
	## - `Timeout`: the call's `timeout` expired.
	## - `Threw(message)`: the JavaScript threw or rejected, or answered with
	##   something that is not JSON data (a `Map`, a function, a cycle).
	## - `TooLarge`: the answer was larger than the page's `maxPortBytes`,
	##   or carried more files than the instance can hold.
	## - `Closed`: the JavaScript ended the subscription.
	## - `Undecodable(why)`: the answer is JSON data, but not of the type the
	##   app declared; `why` names the port and the place.
	## - `TooDeep`: the value sent nests containers (lists, sets, tuples,
	##   records, dictionaries and tags with a payload) more than 512 deep,
	##   the bound a message keeps both ways; nothing was sent, and nothing
	##   counted against the in-flight bound.
	##
	## `Threw`, `Closed` and `TooDeep` end a subscription (a subscription
	## refused as `TooDeep` never started); every other error reports one
	## message and the subscription goes on.
	Error : [Refused, Timeout, Threw(Str), TooLarge, Closed, Undecodable(Str), TooDeep]

	## How a subscription's messages wait while the app is busy: `Latest`
	## keeps only the newest undelivered one, for a value whose newest state
	## is all that matters (a revision number, a status); `Every(n)` keeps up
	## to `n` (1 to 1024) in order, and the JavaScript's `emit` returns
	## `false` and takes nothing beyond them.
	Delivery : PortRegistry.Delivery

	## A port that sends an `output` to JavaScript and expects nothing back.
	## Make one with `command`.
	Command(output) :: { name : Str, encode : (output -> Try(PortJson.Message, [TooDeep])) }.{

		## A command that sends `value`, for an effect site's plan or the
		## plan of an `on_cleanup`: its type is the one tag it returns, so
		## it fits a list of `Engine.Request`s and a list of
		## `Engine.Command`s alike. The JavaScript's `command` handler
		## receives it after the turn's DOM changes are applied. A failure
		## there is reported to the console and the page's `onPortFault`;
		## the app learns nothing of it. A value nested past the bound is not
		## sent, and is reported the same way.
		send : Command(output), output -> [ServiceCommand(Engine.ServiceCommand)]
		send = |p, value| match (p.encode)(value) {
			Ok(message) => {
				sent = PortWire.sent(p.name, message)
				EngineHost.service_command({ kind: PortWire.command, payload: sent.payload, handles: sent.handles })
			}
			Err(TooDeep) => EngineHost.service_command({ kind: PortWire.unsent, payload: WebServiceWire.put_str([], p.name), handles: [] })
		}

		## The name its JavaScript handler and runtime monitor use.
		name : Command(output) -> Str
		name = |p| p.name

		## Let a derived port record read this port's declaration. This hook
		## keeps its existing name and options; it creates no port or codec.
		## It is not for apps to call: `Port.registrations` reaches it through
		## derivation, which needs it as a public method of the port's type.
		encoder_for : Registering -> (Command(output), Walk -> Try(Walk, []))
		encoder_for = |_format| |p, walk| Ok(PortRegistry.append(walk, PortRegistry.declaration(p.name, Command)))
	}

	## A port that sends an `input` to JavaScript and awaits one `output`.
	## Make one with `call`.
	Call(input, output) :: { name : Str, timeout_ms : U32, encode : (input -> Try(PortJson.Message, [TooDeep])), decode : (PortJson.Message -> Try(output, Str)) }.{

		## Ask the call and retain its declared result reader with this input.
		ask : Call(input, output), input -> Engine.Ask(output, Error)
		ask = |port, input| {
			port_name = port.name
			decode = port.decode
			encoded = port_payload(port_name, (port.encode)(input))
			EngineHost.service_ask(
				{
					kind: PortWire.call,
					payload: WebServiceWire.put_u32(encoded.payload, port.timeout_ms),
					handles: encoded.handles,
					policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
					local_refusal: encoded.refusal,
				},
				|outcome| answer_of(port_name, decode, outcome),
			)
		}

		## The raw request that calls JavaScript with `value`, for the asker
		## protocol and pure tests. The value is encoded now; `ask` retains
		## this request with its reader for a typed effect plan. A value
		## nested past the bound is not sent: the request is refused, and its
		## result is `TooDeep`.
		request : Call(input, output), input -> Engine.Request
		request = |port, input| port.ask(input).sent()

		## Read a raw result through the call's declared protocol: JavaScript's
		## answer as an `output`, or why there is none. A result
		## that is not from a port request is a contract error.
		result : Call(input, output), Engine.Result -> Try(output, Error)
		result = |p, res| answer_of(p.name, p.decode, as_service(p.name, res))

		## The name its JavaScript handler and runtime monitor use.
		name : Call(input, output) -> Str
		name = |p| p.name

		## Let a derived port record read this port's declaration. This hook
		## keeps its existing name and options; it creates no port or codec.
		## It is not for apps to call: `Port.registrations` reaches it through
		## derivation, which needs it as a public method of the port's type.
		encoder_for : Registering -> (Call(input, output), Walk -> Try(Walk, []))
		encoder_for = |_format| |p, walk| Ok(PortRegistry.append(walk, PortRegistry.declaration(p.name, Call)))
	}

	## A port that sends an `arg` to JavaScript once and receives any number
	## of `msg`s. Make one with `subscription`.
	Subscription(arg, msg) :: { name : Str, delivery : Delivery, encode : (arg -> Try(PortJson.Message, [TooDeep])), decode : (PortJson.Message -> Try(msg, Str)) }.{

		## Subscribe with the reader of each message. A subscription deliberately
		## has no request/result protocol for single-answer resource layers.
		ask : Subscription(arg, msg), arg -> Engine.Ask(msg, Error)
		ask = |port, arg| {
			port_name = port.name
			decode = port.decode
			encoded = port_payload(port_name, (port.encode)(arg))
			EngineHost.service_ask(
				{
					kind: PortWire.subscribe,
					payload: encoded.payload,
					handles: encoded.handles,
					policy: { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 },
					local_refusal: encoded.refusal,
				},
				|outcome| answer_of(port_name, decode, outcome),
			)
		}

		## The raw subscription request, for protocol inspection and pure tests.
		## Use `ask` to pair it with its message reader in a typed plan.
		## The JavaScript's `subscribe` handler receives `arg` and an `emit`
		## function; each message it emits is a result turn for the site.
		## Disposing the site, or a `watch_latest` site moving to a new value,
		## calls the unsubscribe function the handler returned. An argument
		## nested past the bound is not sent: the subscription is refused,
		## and its one result is `TooDeep`.
		subscribe : Subscription(arg, msg), arg -> Engine.Request
		subscribe = |port, arg| port.ask(arg).sent()

		## Read one raw subscription result, or why there is no message.
		## After `Closed` or `Threw` no more messages come.
		## A result that is not from a port request is a contract error.
		message : Subscription(arg, msg), Engine.Result -> Try(msg, Error)
		message = |p, res| answer_of(p.name, p.decode, as_service(p.name, res))

		## The name its JavaScript handler and runtime monitor use.
		name : Subscription(arg, msg) -> Str
		name = |p| p.name

		## Let a derived port record read this port's declaration. This hook
		## keeps its existing name and options; it creates no port or codec.
		## It is not for apps to call: `Port.registrations` reaches it through
		## derivation, which needs it as a public method of the port's type.
		encoder_for : Registering -> (Subscription(arg, msg), Walk -> Try(Walk, []))
		encoder_for = |_format| |p, walk| Ok(PortRegistry.append(walk, PortRegistry.declaration(p.name, Subscription(p.delivery))))
	}

	## What `command` is told about a command port: its `name`, namespaced
	## (`"example.org/notes/log"`) and unique among the program's ports.
	CommandProps := { name : Str }

	## The command port a props record describes:
	## `Port.command({ name: "example.org/notes/log" })`. Its value type must
	## be `PortJson.Sendable`, which records, tag unions, lists, numbers,
	## strings, `Bool`, `Wire.Bytes` and `FileInternal.File` are.
	command : CommandProps -> Command(output) where [output.PortJson.Sendable]
	command = |CommandProps.({ name })| { name, encode: |value| PortJson.encode(value) }

	## What `call` is told about a call port.
	##
	## - `name`: namespaced and unique among the program's ports.
	## - `timeout`: `Ms(ms)` answers `Timeout` when the JavaScript has not
	##   answered `ms` milliseconds after the request was performed, and
	##   aborts its `AbortSignal`; the platform caps it at ten minutes.
	##   `Unlimited`, the default, waits for the JavaScript. `Ms(0)` is a
	##   contract error; a finite timeout is at least one millisecond.
	CallProps := {
		name : Str,
		timeout : [Unlimited, Ms(U32)] ?? Unlimited,
	}

	## The call port a props record describes:
	## `Port.call({ name: "example.org/notes/list", timeout: Ms(5000) })`,
	## which sends an `input` and answers an `output`. A call whose
	## JavaScript answers nothing useful (it stores a value, say) declares
	## `{}` as its answer, which `undefined` and `null` both decode to.
	call : CallProps -> Call(input, output) where [input.PortJson.Sendable, output.PortJson.Sendable]
	call = |CallProps.({ name, timeout })| {
		name,
		timeout_ms: match timeout {
			Unlimited => 0
			Ms(0) => crash "contract: a timeout of Ms(0) would be read as no timeout; write Unlimited for none"
			Ms(value) => value.min(600000)
		},
		encode: |value| PortJson.encode(value),
		decode: |message| PortJson.decode(message).map_err(PortJson.describe),
	}

	## What `subscription` is told about a subscription port: its `name`,
	## and how its messages wait while the app is busy (`delivery`, see
	## [Delivery]). Both are required: a subscription always says how much
	## it lets wait.
	SubscriptionProps := {
		name : Str,
		delivery : Delivery,
	}

	## The subscription port a props record describes:
	## `Port.subscription({ name: "example.org/notes/changed", delivery: Latest })`,
	## which sends an `arg` when it subscribes and receives `msg`s.
	subscription : SubscriptionProps -> Subscription(arg, msg) where [arg.PortJson.Sendable, msg.PortJson.Sendable]
	subscription = |SubscriptionProps.({ name, delivery })| { name, delivery, encode: |value| PortJson.encode(value), decode: |message| PortJson.decode(message).map_err(PortJson.describe) }

	## `resource(call, input, body)` gives `body` a signal holding the call's
	## answer for `input`, an `Engine.Remote(output, Port.Error)`, as
	## `Worker.resource` does for a worker task: the call for the first input
	## is made at mount, and when `input` changes to an unequal value the
	## older call is stopped (its `AbortSignal` aborts) and one for the new
	## value is made in the same turn, so an answer for an old input is never
	## shown and the app keeps no request serial.
	resource : Call(input, output), Signal(ctx, input), (Signal(In(ctx, Engine.Remote(output, Error)), Engine.Remote(output, Error)) -> Elem(In(ctx, Engine.Remote(output, Error)))) -> Elem(ctx)
		where [input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool]
	resource = |port, input, body| Engine.resource(input, EngineHost.follow(port), body)

	## Like `resource`, for an input that is sometimes not a question: `Run(i)`
	## makes the call with `i`, and `Skip` stops any call and clears the
	## answer.
	resource_when : Call(input, output), Signal(ctx, [Run(input), Skip]), (Signal(In(ctx, Engine.Remote(output, Error)), Engine.Remote(output, Error)) -> Elem(In(ctx, Engine.Remote(output, Error)))) -> Elem(ctx)
		where [input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool]
	resource_when = |port, input, body| Engine.resource(input, EngineHost.follow_when(port), body)
}

## A refused message keeps only its port name for the declaration check.
port_payload : Str, Try(PortJson.Message, [TooDeep]) -> { payload : List(U8), handles : List(EngineHost.HostHandle), refusal : [None, Refused(List(U8))] }
port_payload = |name, encoded| match encoded {
	Ok(message) => {
		bytes = PortWire.sent(name, message)
		{ payload: bytes.payload, handles: bytes.handles, refusal: None }
	}
	Err(TooDeep) => { payload: WebServiceWire.put_str([], name), handles: [], refusal: Refused([]) }
}

as_service : Str, Engine.Result -> EngineHost.ServiceOutcome
as_service = |name, raw| EngineHost.service_outcome(raw) ?? crash "contract: port ${Str.inspect(name)} received an unrelated result"

## A typed port receives checked transport first and classifies wrong JSON
## for its application type as an ordinary Undecodable failure.
answer_of : Str, (PortJson.Message -> Try(a, Str)), EngineHost.ServiceOutcome -> Try(a, Port.Error)
answer_of = |name, decode, outcome| match outcome {
	Answered({ tag: 14, payload, handles }) => {
		message = PortWire.answer(payload, handles) ?? crash "contract: malformed port answer at ${Str.inspect(name)}"
		decode(message).map_err(|why| Undecodable("port ${Str.inspect(name)}: ${why}"))
	}
	Answered({ tag: 15, payload: [1, .. as text], handles: [] }) => Err(Threw(Str.from_utf8(text) ?? crash "contract: a port error is not UTF-8"))
	Answered({ tag: 15, payload: [2], handles: [] }) => Err(TooLarge)
	Answered({ tag: 15, payload: [3], handles: [] }) => Err(Closed)
	Answered({ tag: 7, payload: [], handles: [] }) => Err(Timeout)
	LocalRefused([]) => Err(TooDeep)
	Refused => Err(Refused)
	_ => crash "contract: port ${Str.inspect(name)} was given a result that is not from a port request"
}

## Call and subscription payloads keep their exact name, argument and
## timeout, while a command remains a one-tag member of both plan types.
expect {
	load : Port.Call({ id : Str }, {})
	load = Port.call({ name: "test/load", timeout: Ms(1000) })
	ticks : Port.Subscription({ every_ms : U32 }, U64)
	ticks = Port.subscription({ name: "test/ticks", delivery: Every(8) })
	note : Port.Command({ text : Str })
	note = Port.command({ name: "test/note" })
	requests : List(Engine.Request)
	requests = [load.request({ id: "n1" }), ticks.subscribe({ every_ms: 50 }), note.send({ text: "a" })]
	commands : List(Engine.Command)
	commands = [note.send({ text: "b" }), Focus("t")]
	match (requests, commands) {
		([ServiceRequest(first), ServiceRequest(second), ServiceCommand(_)], [ServiceCommand(_), Focus("t")]) =>
			{ call: first.kind(), subscription: second.kind(), name: PortWire.read_name(first.payload())?, timeout: first.payload().drop_first(first.payload().len() - 4) } ==
				{ call: 9, subscription: 10, name: "test/load", timeout: [232, 3, 0, 0] }
		_ => False
	}
}

## A well-framed answer may still fail its application type; closure and
## refusal stay different typed outcomes.
expect {
	reply = |text| Answered({ tag: 14, payload: WebServiceWire.put_str([], text).concat([0, 0, 0, 0, 0, 0, 0, 0]), handles: [] })
	decode_text : PortJson.Message -> Try(Str, Str)
	decode_text = |message| PortJson.decode(message).map_err(PortJson.describe)
	good = answer_of("test/get", decode_text, reply(Str.inspect("answer")))
	bad = answer_of("test/get", decode_text, reply("5"))
	closed = answer_of("test/get", decode_text, Answered({ tag: 15, payload: [3], handles: [] }))
	refused = answer_of("test/get", decode_text, Refused)
	{ good, bad: bad.is_err(), closed, refused } == { good: Ok("answer"), bad: True, closed: Err(Closed), refused: Err(Refused) }
}

## Registration derives nested fields in field order and preserves each port's
## existing name, shape and delivery policy without changing its codecs.
expect {
	ports : { load : Port.Call({}, Str), commands : { remove : Port.Command({ id : Str }), put : Port.Command(Str) }, events : Port.Subscription({}, U64) }
	ports = {
		load: Port.call({ name: "test/load" }),
		commands: { remove: Port.command({ name: "test/remove" }), put: Port.command({ name: "test/put" }) },
		events: Port.subscription({ name: "test/events", delivery: Every(4) }),
	}
	declarations = PortRegistry.collect(ports, Port.Registering.Records)?
	encoded = |entries| (PortRegistry.registry(entries) ?? crash "fixture port catalogue").bytes
	{
		declarations: encoded(declarations),
		names: [ports.load.name(), ports.commands.put.name(), ports.events.name()],
	} == {
		declarations: encoded([PortRegistry.declaration("test/put", Command), PortRegistry.declaration("test/remove", Command), PortRegistry.declaration("test/events", Subscription(Every(4))), PortRegistry.declaration("test/load", Call)]),
		names: ["test/load", "test/put", "test/events"],
	}
}

## Invalid catalogues are returned by the internal collector, so their
## diagnostics are tested without weakening the public compile-time crash.
expect {
	one : Port.Command({})
	one = Port.command({ name: "test/same" })
	empty : Port.Command({})
	empty = Port.command({ name: "" })
	unbounded : Port.Subscription({}, Str)
	unbounded = Port.subscription({ name: "test/events", delivery: Every(0) })
	{
		duplicate: PortRegistry.collect({ first: one, nested: { second: one } }, Port.Registering.Records).map_ok(|_| {}),
		empty: PortRegistry.collect({ empty: empty }, Port.Registering.Records).map_ok(|_| {}),
		bound: PortRegistry.collect({ events: unbounded }, Port.Registering.Records).map_ok(|_| {}),
	} == {
		duplicate: Err("contract: port \"test/same\" is declared twice"),
		empty: Err("contract: a program declares a port named \"\"; a port name is 1 to 128 bytes"),
		bound: Err("contract: port \"test/events\" delivers Every(0); a subscription keeps 1 to 1024 undelivered messages"),
	}
}

## A chain of one-payload tags, each one JSON object deep.
Link := [Link(Link), End].{
	parser_for : _
	encoder_for : _
	is_eq : _
}

## At its nesting bound a port encodes normally. Past it the awaited
## services do not admit a message, and read a typed TooDeep refusal.
expect {
	links = |count| (0.U64).until(count).fold(Link.End, |inner, _| Link.Link(inner))
	accepted = port_payload("test/depth", PortJson.encode(links(512)))
	rejected = port_payload("test/depth", PortJson.encode(links(513)))
	decode_nat : PortJson.Message -> Try(U64, Str)
	decode_nat = |message| PortJson.decode(message).map_err(PortJson.describe)
	{
		sent: accepted.payload.len() > rejected.payload.len(),
		accepted: accepted.refusal,
		rejected: rejected.refusal,
		name: PortWire.read_name(rejected.payload)?,
		read: answer_of("test/depth", decode_nat, LocalRefused([])),
	} == { sent: True, accepted: None, rejected: Refused([]), name: "test/depth", read: Err(TooDeep) }
}

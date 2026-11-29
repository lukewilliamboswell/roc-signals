import engine.Port as SharedPort
import Engine exposing [Elem, In, Signal]
import PortJson

## The Web platform’s Port API forwards to the shared engine package.
Port := [].{

	## The format used to derive a record of ports. It visits fixed fields,
	## including nested records, and rejects fields that are ordinary data.
	## It is not for apps to name: `Port.registrations` derives through it.
	## It and its hooks are public because format derivation cannot resolve
	## a format's hooks through a public alias
	## (https://github.com/roc-lang/roc/issues/13022; design.md, compiler
	## limitations).
	Registering : SharedPort.Registering

	## The state passed through registration derivation. A record's derived
	## encoder uses this type; Port.registrations starts and finishes the walk.
	## It is not for apps to name; it is public because `Registering`'s hooks
	## name it (https://github.com/roc-lang/roc/issues/13022).
	Walk : SharedPort.Walk

	## Derive every declaration from one record of named ports, including
	## nested records. The catalogue permits at most 64 ports, unique names
	## of 1 to 128 UTF-8 bytes, and Every bounds of 1 to 1024. Invalid records
	## are contract errors here, at compile time for a top-level constant.
	registrations : ports -> List(Engine.PortRegistration)
		where [ports.encoder_for : Registering -> (ports, Walk -> Try(Walk, []))]
	registrations = SharedPort.registrations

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
	Error : SharedPort.Error

	## How a subscription's messages wait while the app is busy: `Latest`
	## keeps only the newest undelivered one, for a value whose newest state
	## is all that matters (a revision number, a status); `Every(n)` keeps up
	## to `n` (1 to 1024) in order, and the JavaScript's `emit` returns
	## `false` and takes nothing beyond them.
	Delivery : SharedPort.Delivery

	## A port that sends an `output` to JavaScript and expects nothing back.
	## Make one with `command`.
	Command(output) : SharedPort.Command(output)

	## A port that sends an `input` to JavaScript and awaits one `output`.
	## Make one with `call`.
	Call(input, output) : SharedPort.Call(input, output)

	## A port that sends an `arg` to JavaScript once and receives any number
	## of `msg`s. Make one with `subscription`.
	Subscription(arg, msg) : SharedPort.Subscription(arg, msg)

	## What `command` is told about a command port: its `name`, namespaced
	## (`"example.org/notes/log"`) and unique among the program's ports.
	CommandProps : SharedPort.CommandProps

	## The command port a props record describes:
	## `Port.command({ name: "example.org/notes/log" })`. Its value type must
	## be `PortJson.Sendable`, which records, tag unions, lists, numbers,
	## strings, `Bool`, `Wire.Bytes` and `Engine.File` are.
	command : CommandProps -> Command(output) where [output.PortJson.Sendable]
	command = SharedPort.command

	## What `call` is told about a call port.
	##
	## - `name`: namespaced and unique among the program's ports.
	## - `timeout`: `Ms(ms)` answers `Timeout` when the JavaScript has not
	##   answered `ms` milliseconds after the request was performed, and
	##   aborts its `AbortSignal`; the platform caps it at ten minutes.
	##   `Unlimited`, the default, waits for the JavaScript. `Ms(0)` is a
	##   contract error; a finite timeout is at least one millisecond.
	CallProps : SharedPort.CallProps

	## The call port a props record describes:
	## `Port.call({ name: "example.org/notes/list", timeout: Ms(5000) })`,
	## which sends an `input` and answers an `output`. A call whose
	## JavaScript answers nothing useful (it stores a value, say) declares
	## `{}` as its answer, which `undefined` and `null` both decode to.
	call : CallProps -> Call(input, output) where [input.PortJson.Sendable, output.PortJson.Sendable]
	call = SharedPort.call

	## What `subscription` is told about a subscription port: its `name`,
	## and how its messages wait while the app is busy (`delivery`, see
	## [Delivery]). Both are required: a subscription always says how much
	## it lets wait.
	SubscriptionProps : SharedPort.SubscriptionProps

	## The subscription port a props record describes:
	## `Port.subscription({ name: "example.org/notes/changed", delivery: Latest })`,
	## which sends an `arg` when it subscribes and receives `msg`s.
	subscription : SubscriptionProps -> Subscription(arg, msg) where [arg.PortJson.Sendable, msg.PortJson.Sendable]
	subscription = SharedPort.subscription

	## `resource(call, input, body)` gives `body` a signal holding the call's
	## answer for `input`, an `Engine.Remote(output, Port.Error)`, as
	## `Worker.resource` does for a worker task: the call for the first input
	## is made at mount, and when `input` changes to an unequal value the
	## older call is stopped (its `AbortSignal` aborts) and one for the new
	## value is made in the same turn, so an answer for an old input is never
	## shown and the app keeps no request serial.
	resource : Call(input, output), Signal(ctx, input), (Signal(In(ctx, Engine.Remote(output, Error)), Engine.Remote(output, Error)) -> Elem(In(ctx, Engine.Remote(output, Error)))) -> Elem(ctx)
		where [input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool]
	resource = SharedPort.resource

	## Like `resource`, for an input that is sometimes not a question: `Run(i)`
	## makes the call with `i`, and `Skip` stops any call and clears the
	## answer.
	resource_when : Call(input, output), Signal(ctx, [Run(input), Skip]), (Signal(In(ctx, Engine.Remote(output, Error)), Engine.Remote(output, Error)) -> Elem(In(ctx, Engine.Remote(output, Error)))) -> Elem(ctx)
		where [input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool]
	resource_when = SharedPort.resource_when

}

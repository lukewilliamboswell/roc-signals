import Core
import SignalCore

HandlerCore := [].{

	## Carries the handler's typed context and event payload across the authoring boundary.
	HandlerOf(ctx, p) :: { h : Core.HandlerOf(ctx, p) }.{

		## Convert an incoming payload using a signal read when the event arrives,
		## before this handler applies any writes. The signal keeps its context.
		from_payload_by : HandlerOf(ctx, q), SignalCore.Value(ctx, b), (b, p -> q) -> HandlerOf(ctx, p)
		from_payload_by = |{ h }, reading, convert| { h: h.from_payload_by(SignalCore.to_core(reading), convert) }

		## Convert an incoming payload and run this handler only on `Ok(q)`.
		## On `Err(_)`, skip the handler without writing any state, waking any
		## readers, or emitting any commands.
		filter_map : HandlerOf(ctx, q), (p -> Try(q, _)) -> HandlerOf(ctx, p)
		filter_map = |{ h }, convert| { h: h.filter_map(convert) }

		## Convert an incoming payload using a signal read when the event arrives,
		## before this handler applies any writes, and run this handler only on
		## `Ok(q)`. On `Err(_)`, skip the handler without writing any state,
		## waking any readers, or emitting any commands.
		filter_map_by : HandlerOf(ctx, q), SignalCore.Value(ctx, b), (b, p -> Try(q, _)) -> HandlerOf(ctx, p)
		filter_map_by = |{ h }, reading, convert| { h: h.filter_map_by(SignalCore.to_core(reading), convert) }

		## Run this handler only when `gate` reads `True` when the event arrives,
		## before this handler applies any writes. When `gate` reads `False`,
		## skip the handler without writing any state, waking any readers, or
		## emitting any commands.
		when : HandlerOf(ctx, p), SignalCore.Value(ctx, Bool) -> HandlerOf(ctx, p)
		when = |{ h }, gate| { h: h.when(SignalCore.to_core(gate)) }

		## Use a handler from the enclosing context inside a `state` or `derive` body
		## nested in it.
		lift : HandlerOf(ctx, p) -> HandlerOf(Core.In(ctx, s), p)
		lift = |{ h }| { h: h.lift() }

		## Use a handler from the enclosing context inside the row template
		## of an `each` or a table view nested in it.
		lift_row : HandlerOf(ctx, p) -> HandlerOf(row, p)
			where [row.row_key : () -> Core.KeyReach(row, ctx, k)]
		lift_row = |{ h }| { h: h.lift_row() }

		## `first.also(second)` is one handler that runs `first` and then
		## `second` for the same event, as one atomic transition. `second`
		## sees what `first` wrote, so two writes of one state compose, and
		## what they wrote is observed together once the event settles: no
		## text, branch or effect site ever sees one new value beside the
		## other's old one. An element takes one handler per event (a second one is a
		## contract error), so this is how a click writes local state and
		## also runs a decision, or a handler its owner passed down:
		##
		## ```
		## Engine.on_click(open.update(|_| False).also(picked.lift()))
		## ```
		##
		## It costs one closure call more per event.
		also : HandlerOf(ctx, p), HandlerOf(ctx, p) -> HandlerOf(ctx, p)
		also = |first, second| { h: first.h.also(second.h) }
	}

	## Adapt an engine handler to the authoring type inside the engine package.
	wrap : Core.HandlerOf(ctx, p) -> HandlerOf(ctx, p)
	wrap = |handler| HandlerOf.({ h: handler })

	## Give a host adapter the engine handler without exposing its runner on the authoring type.
	unwrap : HandlerOf(ctx, p) -> Core.HandlerOf(ctx, p)
	unwrap = |HandlerOf.({ h })| h
}

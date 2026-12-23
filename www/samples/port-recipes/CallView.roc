import pf.Engine
import pf.Html
import pf.Port

## A call posted in the button's turn, with a small marker and a send-time
## reading. Each instance owns its pending state and decodes its own port.
CallView := [].{
	Props(ctx, input, output) : { label : Str, test_id : Str, port : Port.Call(input, output), argument : Engine.Signal(ctx, input), show : (output -> Str) }

	view : Props(ctx, input, output) -> Engine.Elem(ctx)
	view = |props| Engine.state(
		{ pending: False, text: "Not requested" },
		|state| Engine.outbox(
			Engine.on_post_by(
				props.argument.lift(),
				|argument, _| [props.port.ask(argument)],
				state.on_result(
					|_, _, result| {
						text = match result {
							Ok(value) => (props.show)(value)
							Err(error) => "Unavailable: ${Str.inspect(error)}"
						}
						{ pending: False, text }
					},
				),
			),
			|calling| {
				shown = state.lift().signal()
				call = state.lift().update(|_| { pending: True, text: "Waiting…" }).also(calling.post({}))
				Html.div(
					"recipe-call",
					[
						Html.button(props.label, [Html.disabled(shown.map(|s| s.pending))], call),
						Html.p_s(shown.map(|s| s.text), [Engine.test_id(props.test_id)]),
					],
				)
			},
		),
	)
}

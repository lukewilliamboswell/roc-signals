import pf.Engine
import pf.Html
import pf.Port

## A command deliberately has no answer. The browser's state subscription,
## when there is one, says what actually happened; failures go to onPortFault.
CommandView := [].{
	view : { label : Str, port : Port.Command(input), argument : Engine.Signal(ctx, input) } -> Engine.Elem(ctx)
	view = |props| Engine.outbox(
		Engine.on_post_by(props.argument, |argument, _| [Engine.command(props.port.send(argument))], Engine.ignore({})),
		|sending| Html.div("recipe-command", [Html.button(props.label, [], sending.post({}))]),
	)
}

import pf.Engine exposing [Elem, Signal]
import Styles

## Small pieces of view the article page's components share. Each works in
## any context.
Parts := [].{

	button : Str, Str, Engine.HandlerOf(ctx, Engine.Click) -> Elem(ctx)
	button = |label, cls, h| Engine.element("button", [Engine.attr("type", "button"), Engine.class(cls), Engine.on_click(h)], [Engine.text(label)])

	button_s : Signal(ctx, Str), Str, Engine.HandlerOf(ctx, Engine.Click) -> Elem(ctx)
	button_s = |label, cls, h| Engine.element("button", [Engine.attr("type", "button"), Engine.class(cls), Engine.on_click(h)], [Engine.text_s(label)])

	textarea : Str, Signal(ctx, Str), Engine.Handler(ctx) -> Elem(ctx)
	textarea = |name, v, h| Engine.element("textarea", [Engine.attr("aria-label", name), Engine.class(Styles.field), Engine.prop_s(Engine.Prop.value, v), Engine.on("input", h)], [])

	## A list of error lines, absent while there are none.
	error_list : Signal(ctx, List(Str)) -> Elem(ctx)
	error_list = |errors| Engine.element(
		"div",
		[],
		[
			Engine.when(
				errors.map(|l| !l.is_empty()),
				|| Engine.element("ul", [Engine.class(Styles.error_list)], [Engine.each(errors.map(Engine.Rows.by_position), |row| Engine.element("li", [], [Engine.text_s(row.item())]))]),
				|| Engine.text(""),
			),
		],
	)
}

import Core
import Engine
import SignalCore
import Web

## Checked construction operations for a platform's markup vocabulary.
## The engine resolves names and lowers descriptions through its ordinary sites.
EngineMarkup := [].{

	## Mount the static description until the owning scope gets an opportunity.
	placeholder : Engine.Signal(ctx, Bool), Engine.Elem(ctx), (() -> Engine.Elem(ctx)) -> Engine.Elem(ctx)
	placeholder = |ready, static, body| Core.placeholder(SignalCore.to_core(ready), static, body)

	## Build a link whose extra attributes cannot replace its destination.
	checked_link : Str, Web.Link, List(Engine.Attr(ctx)) -> Engine.Elem(ctx)
	checked_link = Core.checked_link

	## Build an opaque HTML wrapper with no engine-owned children. Content is
	## trusted by the caller and written through the engine's property hole.
	unsafe_html : Web.Tag, List(Engine.Attr(ctx)), Engine.Signal(ctx, Str) -> Engine.Elem(ctx)
	unsafe_html = |tag, attrs, html| Core.unsafe_html(tag, attrs, Engine.attr_s("title", html))

	## Whether an attribute name belongs to the annotated startup transport.
	attribute_reserved : Web.AttrName -> Bool
	attribute_reserved = Core.attribute_reserved

	## Which property claims an attribute on the resolved element, if any.
	attribute_claim : Web.Tag, Web.AttrName -> [Unclaimed, Claimed(Str)]
	attribute_claim = Core.attribute_claim

	## An authored comment, without an engine transport role.
	comment : Str -> Engine.Elem(ctx)
	comment = Core.comment

	## Direct this template element's authored children into its content fragment.
	template_content : Engine.Elem(ctx) -> Engine.Elem(ctx)
	template_content = Core.template_content

	## Refuse a literal placed outside its required parent context.
	require_parent : Engine.Elem(ctx), List([Svg]) -> Engine.Elem(ctx)
	require_parent = Core.require_parent
}

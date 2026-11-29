import engine.Web as SharedWeb

## The Web platform’s Web API forwards to the shared engine package.
Web := [].{

	## A link destination whose explicit scheme is HTTP, HTTPS, mailto or tel,
	## or a relative reference. This checks scheme policy only: it establishes
	## no hostname validity, reachability or trustworthiness. Raw attributes and
	## unsafe HTML remain explicit unchecked paths.
	Link : SharedWeb.Link

	## An explicit element or attribute namespace. Uri keeps extension namespaces
	## available without adding them to the platform's vocabulary. An empty URI
	## has the DOM's no-namespace meaning.
	Namespace : SharedWeb.Namespace

	## An expanded name's prefix. It is separate from its local name: a colon in
	## an unqualified HTML name does not establish a namespace or prefix.
	Prefix : SharedWeb.Prefix

	## Explicit expanded-name construction. The local name stays on the checked
	## receiver; omitting prefix preserves an unprefixed identity, even if that
	## local text itself contains a colon.
	NameProps : SharedWeb.NameProps

	## An element name. Computed text checks DOM grammar; literals also use the
	## parser's HTML and SVG vocabulary. Raw names inherit construction context;
	## in_namespace supplies explicit namespace, prefix and local identity.
	Tag : SharedWeb.Tag

	## An attribute name, unnamespaced until explicitly qualified. Its text alone
	## never supplies a prefix or namespace.
	AttrName : SharedWeb.AttrName

	## An open event type for a text handler (`on`, `on_with`): any nonempty
	## name without a retired suffix that a text handler can hear. There is
	## no known-event vocabulary, so a custom name (`"x:y"`) is one. One rule
	## serves a literal, checked while compiling, and a computed name, so an
	## event type the app holds never fails at mount.
	EventType : SharedWeb.EventType

	## A Fetch method token, excluding the three methods Fetch refuses.
	Method : SharedWeb.Method

	## A method that carries a request body, for `File.upload`: a Fetch
	## method (`Method`'s rules) other than `GET` and `HEAD` in any ASCII
	## case, which carry none and so cannot send a file. A literal
	## (`method: "PUT"`) is checked while compiling.
	UploadMethod : SharedWeb.UploadMethod

}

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
	Method :: Str.{

		## Validate Fetch's grammar and forbidden methods, preserving original case.
		from_str : Str -> Try(Method, [NotAMethod(Str)])
		from_str = |spelling| {
			if !is_method(spelling) {
				return Err(NotAMethod("${Str.inspect(spelling)} is not an HTTP method: a method is one or more token characters"))
			}
			if ["CONNECT", "TRACE", "TRACK"].contains(ascii_upper(spelling)) {
				return Err(NotAMethod("the browser refuses to send a ${ascii_upper(spelling)} request"))
			}
			Ok(Method.(spelling))
		}

		## Reject a lower-case spelling Fetch would preserve rather than normalize.
		## Computed methods still use from_str, which applies only Fetch's rules.
		from_quote : Str -> Try(Method, [BadQuotedBytes(Str)])
		from_quote = |spelling| {
			method = Method.from_str(spelling).map_err(|NotAMethod(note)| BadQuotedBytes(note))?
			upper = ascii_upper(spelling)
			if spelling.to_utf8().any(|byte| byte >= 'a' and byte <= 'z') and !["DELETE", "GET", "HEAD", "OPTIONS", "POST", "PUT"].contains(upper) {
				Err(BadQuotedBytes("write ${Str.inspect(upper)}: the browser upper-cases only DELETE, GET, HEAD, OPTIONS, POST and PUT"))
			} else Ok(method)
		}

		## Recover the exact authored spelling for a boundary or an application log.
		text : Method -> Str
		text = |Method.(spelling)| spelling

		## Names are equal exactly when their retained text is equal.
		is_eq : _
	}

	## A method that carries a request body, for `File.upload`: a Fetch
	## method (`Method`'s rules) other than `GET` and `HEAD` in any ASCII
	## case, which carry none and so cannot send a file. A literal
	## (`method: "PUT"`) is checked while compiling.
	UploadMethod :: Str.{

		## A computed method, `NotAMethod` when it is not one Fetch sends, or
		## `NoBody` for `GET` and `HEAD`, whose requests carry no body.
		from_str : Str -> Try(UploadMethod, [NotAMethod(Str), NoBody(Str)])
		from_str = |spelling| {
			_ = Method.from_str(spelling)?
			upper = ascii_upper(spelling)
			if ["GET", "HEAD"].contains(upper) {
				return Err(NoBody("${upper} carries no body, so it cannot upload a file"))
			}
			Ok(UploadMethod.(spelling))
		}

		## A literal method, checked while compiling by `Method`'s literal
		## rule and the body rule of `from_str`.
		from_quote : Str -> Try(UploadMethod, [BadQuotedBytes(Str)])
		from_quote = |spelling| {
			_ = Method.from_quote(spelling)?
			match UploadMethod.from_str(spelling) {
				Ok(method) => Ok(method)
				Err(NotAMethod(note)) | Err(NoBody(note)) => Err(BadQuotedBytes(note))
			}
		}

		## The exact spelling sent.
		text : UploadMethod -> Str
		text = |UploadMethod.(spelling)| spelling

		## Methods are equal exactly when their retained text is equal.
		is_eq : _
	}
}

is_method : Str -> Bool
is_method = |text| !text.is_empty() and text.to_utf8().all(|byte| (byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or "!#$%&'*+-.^_`|~".to_utf8().contains(byte))

ascii_upper : Str -> Str
ascii_upper = |text| Str.from_utf8(text.to_utf8().map(|byte| if (byte >= 'a' and byte <= 'z') byte - 32 else byte)) ?? crash "internal: Web.ascii_upper: ASCII case conversion preserves UTF-8"

## Computed methods preserve spellings that a literal would reject.
expect Web.Method.from_quote("patch").is_err() and Web.Method.from_str("patch").map_ok(|method| method.text()) == Ok("patch")

## Ordinary method spellings that Fetch normalizes remain legal literals;
## forbidden methods are refused in every case, through either constructor.
expect {
	{
		lower_get: Web.Method.from_quote("get")?.text(),
		mixed_post: Web.Method.from_quote("PoSt")?.text(),
		computed_trace: Web.Method.from_str("tRaCe").is_err(),
		literal_connect: Web.Method.from_quote("connect").is_err(),
		empty: Web.Method.from_str("").is_err(),
		space: Web.Method.from_str("GE T").is_err(),
	} == { lower_get: "get", mixed_post: "PoSt", computed_trace: True, literal_connect: True, empty: True, space: True }
}

## An upload method carries a body: GET and HEAD are refused in any case,
## computed or literal, and any other method keeps its spelling.
expect {
	{
		get: Web.UploadMethod.from_str("get"),
		head: Web.UploadMethod.from_quote("HeAd").is_err(),
		trace: Web.UploadMethod.from_str("TRACE").is_err(),
		put: Web.UploadMethod.from_quote("PUT")?.text(),
		custom: Web.UploadMethod.from_str("propfind")?.text(),
	} == { get: Err(NoBody("GET carries no body, so it cannot upload a file")), head: True, trace: True, put: "PUT", custom: "propfind" }
}

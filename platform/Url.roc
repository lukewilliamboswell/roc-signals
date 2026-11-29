import engine.Url as SharedUrl

## A checked web address or root-relative reference.
Url :: SharedUrl.{

	## A reason a URL or relative reference could not be parsed.
	##
	## This error set describes this module's strict HTTP/HTTPS subset. Inputs
	## that browsers might repair, such as missing authority slashes or
	## backslashes, are rejected instead.
	ParseErr : SharedUrl.ParseErr

	## Parse a dynamic HTTP(S) or root-relative URL without repairing unsafe text.
	##
	## A single leading slash keeps the page-relative origin. A normalized relative
	## path starting with // is refused as MissingScheme because its text would
	## mean an authority reference. This includes some possible browser pathnames.
	## An explicit host is
	## lowercased, default ports are removed, dot path segments are normalized,
	## and non-ASCII path, query, and fragment bytes are percent-encoded.
	parse : Str -> Try(Url, ParseErr)
	parse = |input| SharedUrl.parse(input).map_ok(|value| Url.(value))

	## Convert a quoted literal to a URL using the same validation as parse.
	##
	## Roc calls this automatically when a quoted literal is expected to have
	## type Url. A rejected literal reports a descriptive BadQuotedBytes error.
	from_quote : Str -> Try(Url, [BadQuotedBytes(Str)])
	from_quote = |input| SharedUrl.from_quote(input).map_ok(|value| Url.(value))

	## Parse a URL from a string value supplied by a generic encoding.
	parser_for : encoding -> (state -> Try({ value : Url, rest : state }, err))
		where [
			encoding.parse_str : encoding, state -> Try({ value : Str, rest : state }, err),
			encoding.invalid_value : encoding, state -> err,
		]
	parser_for = |encoding| {
		parse_encoded = SharedUrl.parser_for(encoding)
		|state| {
			parsed = parse_encoded(state)?
			Ok({ value: Url.(parsed.value), rest: parsed.rest })
		}
	}

	## Encode a URL as its canonical string through a generic encoding.
	encoder_for : encoding -> (Url, state -> Try(state, err))
		where [
			encoding.encode_str : Str, state -> Try(state, err),
		]
	encoder_for = |encoding| {
		encode = SharedUrl.encoder_for(encoding)
		|Url.(url), state| encode(url, state)
	}

	## Serialize the URL in a stable normalized ASCII form.
	##
	## Scheme and DNS host names are lowercase, default ports are omitted,
	## paths are absolute, and IPv6 addresses use eight unpadded groups.
	to_str : Url -> Str
	to_str = |Url.(url)| SharedUrl.to_str(url)

	## Render a URL for debugging and test failures.
	to_inspect : Url -> Str
	to_inspect = |Url.(url)| SharedUrl.to_inspect(url)

	## Compare URLs by their canonical serialized representation, including origin.
	is_eq : Url, Url -> Bool
	is_eq = |Url.(left), Url.(right)| left == right

	## Hash URLs consistently with canonical equality.
	to_hash : Url, Hasher -> Hasher
	to_hash = |Url.(url), hasher| url.to_hash(hasher)

	## Identify a page-relative URL or the explicit HTTP(S) origin it names.
	## No origin is invented when a URL starts with a single slash.
	## IPv6 host text omits brackets; serialization supplies them around the host.
	origin : Url -> [Relative, Absolute({ scheme : [Http, Https], host : Str, port : [None, Some(U16)] })]
	origin = |Url.(url)| SharedUrl.origin(url)

	## Return HTTP origin-form path and query, discarding the origin and fragment.
	## A valid absolute path may start with //; that output would mean another
	## authority if used as a browser fetch URL. Pass an absolute URL's to_str()
	## when fetching its origin, rather than using request_target() as a conversion.
	request_target : Url -> Str
	request_target = |Url.(url)| SharedUrl.request_target(url)

	## Read decoded path segments without splitting a slash encoded inside a name.
	## The root has no segments; other empty segments, including a trailing one,
	## are retained. Construction already validated every escaped UTF-8 byte.
	path_segments : Url -> List(Str)
	path_segments = |Url.(url)| SharedUrl.path_segments(url)

	## A supplied name cannot be empty or a dot segment that URL parsing removes.
	SegmentErr : SharedUrl.SegmentErr

	## Return the absolute percent-encoded path, always beginning with slash.
	path : Url -> Str
	path = |Url.(url)| SharedUrl.path(url)

	## Return the percent-encoded query without its leading question mark.
	##
	## None and Some("") distinguish no query from a present empty query.
	query : Url -> [None, Some(Str)]
	query = |Url.(url)| SharedUrl.query(url)

	## Return the percent-encoded fragment without its leading hash.
	##
	## None and Some("") distinguish no fragment from a present empty fragment.
	fragment : Url -> [None, Some(Str)]
	fragment = |Url.(url)| SharedUrl.fragment(url)

	## Return this URL without its fragment. HTTP never transmits fragments.
	without_fragment : Url -> Url
	without_fragment = |Url.(url)| Url.(SharedUrl.without_fragment(url))

	## Resolve a strict relative reference or absolute web URL against this URL.
	##
	## Root-relative, path-relative, query-only, and fragment-only references
	## preserve the base origin. An authority reference needs an absolute base
	## to supply its scheme; a relative base refuses it with MissingScheme.
	resolve : Url, Str -> Try(Url, ParseErr)
	resolve = |Url.(url), reference| SharedUrl.resolve(url, reference).map_ok(|value| Url.(value))

	## Append unencoded path segments.
	##
	## Each list item is one segment, so slash characters inside an item are
	## percent-encoded rather than treated as separators.
	append_path_segments : Url, List(Str) -> Try(Url, SegmentErr)
	append_path_segments = |Url.(url), segments| SharedUrl.append_path_segments(url, segments).map_ok(|value| Url.(value))

	## Append one application/x-www-form-urlencoded query pair.
	##
	## Existing parameters, ordering, duplicate names, and the fragment are
	## preserved.
	append_query_param : Url, Str, Str -> Url
	append_query_param = |Url.(url), key, value| Url.(SharedUrl.append_query_param(url, key, value))

	## Decode the query into ordered name/value pairs.
	##
	## Plus signs decode as spaces, percent escapes decode as UTF-8 bytes,
	## parameters without equals receive an empty value, and duplicates remain.
	## Empty separator fields are skipped; an explicit = keeps its empty pair.
	## query() still returns the original encoded component unchanged.
	query_pairs : Url -> List((Str, Str))
	query_pairs = |Url.(url)| SharedUrl.query_pairs(url)

	## Replace or remove the query.
	##
	## Some("") produces a present empty query. The supplied query may contain
	## Unicode but must otherwise already obey URL query syntax.
	with_query : Url, [None, Some(Str)] -> Try(Url, ParseErr)
	with_query = |Url.(url), new_query| SharedUrl.with_query(url, new_query).map_ok(|value| Url.(value))

	## Replace or remove the fragment.
	##
	## Some("") produces a present empty fragment. Unicode is percent-encoded.
	with_fragment : Url, [None, Some(Str)] -> Try(Url, ParseErr)
	with_fragment = |Url.(url), new_fragment| SharedUrl.with_fragment(url, new_fragment).map_ok(|value| Url.(value))

}

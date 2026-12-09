## The little HTTP the development server speaks: which file a request asks
## for, and the bytes of a response. Only `GET` and `HEAD` of files and one
## event stream; every response closes its connection.
Http :: [].{

	## What a request asks the development server for:
	##
	## - `Page`: the app's page, with the reload script added;
	## - `Runtime(name)`: one of the platform's runtime files;
	## - `Module`: the app's development build, `app.wasm`;
	## - `Events`: the stream that tells the page to reload or shows an error;
	## - `File(path)`: one of the app's own files, by its relative path;
	## - `Refused`: a path that leaves the app's directory or names a
	##   hidden file;
	## - `Unsupported`: a method other than `GET` or `HEAD`, or no request.
	Route : [Page, Runtime(Str), Module, Events, File(Str), Refused, Unsupported]

	## The request method the development server accepts.
	Method : [Get, Head]

	## The state of the `Range` header across a request's header lines.
	## More than one `Range` header is treated as multi-range and ignored.
	RangeHeader : [Absent, Present(Str), Ignored]

	## One parsed single byte range (`bytes=start-end`, `bytes=start-`,
	## `bytes=-suffix`).
	ByteRange : [
		Closed({ start : U64, end : U64 }),
		Open(U64),
		Suffix(U64),
	]

	## The outcome of bounded single byte range parsing.
	ParsedRange : [NoRange, Single(ByteRange), Ignored]

	## How a static file response should be sent for a resource length.
	RangeResolution : [
		Full,
		Partial({ start : U64, end : U64 }),
		Unsatisfiable,
	]

	## The maximum length of a `Range` header value considered for single-range
	## parsing. Longer values are ignored cleanly without retaining them.
	max_range_header_bytes : U64
	max_range_header_bytes = 64

	## The path of the event stream the reload script listens to.
	events_path = "/__signals/events"

	## The method on a request line, when it is `GET` or `HEAD`.
	method : Str -> Try(Method, [Unsupported])
	method = |line|
		match line.split_on(" ") {
			["GET", ..] => Ok(Get)
			["HEAD", ..] => Ok(Head)
			_ => Err(Unsupported)
		}

	## Route a request line such as `GET /index.html HTTP/1.1`.
	route : Str, List(Str) -> Route
	route = |line, runtime_names|
		match line.split_on(" ") {
			[request_method, target, ..] if request_method == "GET" or request_method == "HEAD" => {
				path = target.split_on("?").first() ?? target
				if path == "/" or path == "/index.html" {
					Page
				} else if path == Http.events_path {
					Events
				} else if path == "/app.wasm" {
					Module
				} else {
					match decode(path.drop_prefix("/")) {
						Ok(relative) if runtime_names.contains(relative) => Runtime(relative)
						Ok(relative) if is_safe(relative) => File(relative)
						_ => Refused
					}
				}
			}
			_ => Unsupported
		}

	## Record one request header line if its name is `Range` (ASCII
	## case-insensitive). Over-bound or repeated `Range` headers are ignored.
	collect_range_header : RangeHeader, Str -> RangeHeader
	collect_range_header = |current, raw_line| {
		line = raw_line.drop_suffix("\r")
		bytes = line.to_utf8()
		var $colon = bytes.len()
		var $index = 0
		while $index < bytes.len() and $colon == bytes.len() {
			if (bytes.get($index) ?? 0) == ':' {
				$colon = $index
			}
			$index = $index + 1
		}
		if $colon != 5 or !is_ascii_lower_eq(bytes.sublist({ start: 0, len: 5 }), "range") {
			current
		} else {
			match current {
				Absent => {
					trimmed = trim_ows(bytes.sublist({ start: 6, len: bytes.len() - 6 }))
					if trimmed.len() > Http.max_range_header_bytes {
						Ignored
					} else {
						match Str.from_utf8(trimmed) {
							Ok(value) => Present(value)
							Err(_) => Ignored
						}
					}
				}
				Present(_) | Ignored => Ignored
			}
		}
	}

	## Bounded parser for a single HTTP byte range (`bytes=start-end`,
	## `bytes=start-`, `bytes=-suffix`). Malformed, multi-range, reversed,
	## unknown-unit or over-bound headers are ignored per RFC 9110.
	parse_range : Str -> ParsedRange
	parse_range = |raw| {
		trimmed = trim_ows(raw.to_utf8())
		if trimmed.len() < 7 or trimmed.len() > Http.max_range_header_bytes {
			return Ignored
		}
		if !is_ascii_lower_eq(trimmed.sublist({ start: 0, len: 6 }), "bytes=") {
			return Ignored
		}
		spec = trimmed.sublist({ start: 6, len: trimmed.len() - 6 })
		var $dash = spec.len()
		var $index = 0
		while $index < spec.len() {
			byte = spec.get($index) ?? 0
			if byte == '-' {
				if $dash != spec.len() {
					return Ignored
				}
				$dash = $index
			} else if byte < '0' or byte > '9' {
				return Ignored
			}
			$index = $index + 1
		}
		if $dash == spec.len() {
			return Ignored
		}
		first_bytes = spec.sublist({ start: 0, len: $dash })
		last_bytes = spec.sublist({ start: $dash + 1, len: spec.len() - $dash - 1 })
		if first_bytes.is_empty() and last_bytes.is_empty() {
			Ignored
		} else if first_bytes.is_empty() {
			match parse_u64_digits(last_bytes) {
				Ok(suffix) => Single(Suffix(suffix))
				Err(_) => Ignored
			}
		} else if last_bytes.is_empty() {
			match parse_u64_digits(first_bytes) {
				Ok(start) => Single(Open(start))
				Err(_) => Ignored
			}
		} else {
			match (parse_u64_digits(first_bytes), parse_u64_digits(last_bytes)) {
				(Ok(start), Ok(end)) if start <= end => Single(Closed({ start, end }))
				_ => Ignored
			}
		}
	}

	## Parse the collected `Range` header state of a request.
	parse_range_header : RangeHeader -> ParsedRange
	parse_range_header = |header|
		match header {
			Absent => NoRange
			Present(value) => Http.parse_range(value)
			Ignored => Ignored
		}

	## Resolve a parsed byte range against the total byte length of a file.
	resolve_range : ParsedRange, U64 -> RangeResolution
	resolve_range = |parsed, total|
		match parsed {
			NoRange | Ignored => Full
			Single(range) =>
				if total == 0 {
					Unsatisfiable
				} else {
					last_byte = total - 1
					match range {
						Closed({ start, end }) =>
							if start >= total {
								Unsatisfiable
							} else {
								clamped = if (end > last_byte) last_byte else end
								Partial({ start, end: clamped })
							}
						Open(start) =>
							if start >= total {
								Unsatisfiable
							} else {
								Partial({ start, end: last_byte })
							}
						Suffix(suffix) =>
							if suffix == 0 {
								Unsatisfiable
							} else {
								start = if (suffix >= total) 0 else total - suffix
								Partial({ start, end: last_byte })
							}
					}
				}
		}

	## A complete response that closes the connection.
	response : { status : [Found, Missing, NotAllowed], content_type : Str, body : List(U8) } -> List(U8)
	response = |{ status, content_type: body_type, body }|
		Http.response_for({ method: Get, status, content_type: body_type, body })

	## A response for `GET` or `HEAD` that closes the connection. `HEAD` keeps
	## the exact status and `content-length` with an empty body.
	response_for : { method : Method, status : [Found, Missing, NotAllowed], content_type : Str, body : List(U8) } -> List(U8)
	response_for = |{ method: request_method, status, content_type: body_type, body }| {
		line = match status {
			Found => "200 OK"
			Missing => "404 Not Found"
			NotAllowed => "405 Method Not Allowed"
		}
		head = "HTTP/1.1 ${line}\r\ncontent-type: ${body_type}\r\ncontent-length: ${body.len().to_str()}\r\ncache-control: no-store\r\nconnection: close\r\n\r\n"
		match request_method {
			Get => head.to_utf8().concat(body)
			Head => head.to_utf8()
		}
	}

	## A static file response for `GET` or `HEAD`, advertising `accept-ranges:
	## bytes` and serving `206 Partial Content` or `416 Range Not Satisfiable`
	## for a parsed single byte range.
	file_response : { method : Method, content_type : Str, body : List(U8), range : ParsedRange } -> List(U8)
	file_response = |{ method: request_method, content_type: body_type, body, range }| {
		total = body.len()
		match Http.resolve_range(range, total) {
			Full => {
				head = "HTTP/1.1 200 OK\r\ncontent-type: ${body_type}\r\naccept-ranges: bytes\r\ncontent-length: ${total.to_str()}\r\ncache-control: no-store\r\nconnection: close\r\n\r\n"
				match request_method {
					Get => head.to_utf8().concat(body)
					Head => head.to_utf8()
				}
			}
			Partial({ start, end }) => {
				length = end - start + 1
				head = "HTTP/1.1 206 Partial Content\r\ncontent-type: ${body_type}\r\naccept-ranges: bytes\r\ncontent-range: bytes ${start.to_str()}-${end.to_str()}/${total.to_str()}\r\ncontent-length: ${length.to_str()}\r\ncache-control: no-store\r\nconnection: close\r\n\r\n"
				match request_method {
					Get => head.to_utf8().concat(body.sublist({ start, len: length }))
					Head => head.to_utf8()
				}
			}
			Unsatisfiable => {
				head = "HTTP/1.1 416 Range Not Satisfiable\r\ncontent-type: ${body_type}\r\naccept-ranges: bytes\r\ncontent-range: bytes */${total.to_str()}\r\ncontent-length: 0\r\ncache-control: no-store\r\nconnection: close\r\n\r\n"
				head.to_utf8()
			}
		}
	}

	## The head of the event stream; events follow as the app is rebuilt.
	stream_head = "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncache-control: no-store\r\nconnection: keep-alive\r\n\r\nretry: 500\n\n"

	## The head of the event stream for a `HEAD` request, closing immediately.
	stream_head_close = "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncache-control: no-store\r\nconnection: close\r\n\r\n"

	## One server-sent event. Every line of `data` becomes a `data:` line, so
	## a multi-line compiler report arrives whole.
	event : Str, Str -> Str
	event = |name, data| {
		lines = data.split_on("\n").map(|line| "data: ${line.drop_suffix("\r")}")
		"event: ${name}\n${Str.join_with(lines, "\n")}\n\n"
	}

	## The content type a file is served with, by its name. Modules must be
	## `text/javascript`, or the browser refuses to run them.
	content_type : Str -> Str
	content_type = |path| {
		base = path.split_on("/").last() ?? path
		extension =
			if base.contains(".") {
				ascii_lower_str(base.split_on(".").last() ?? "")
			} else {
				""
			}
		match extension {
			"html" => "text/html; charset=utf-8"
			"mjs" => "text/javascript; charset=utf-8"
			"js" => "text/javascript; charset=utf-8"
			"wasm" => "application/wasm"
			"css" => "text/css; charset=utf-8"
			"json" => "application/json"
			"webmanifest" => "application/manifest+json"
			"map" => "application/json"
			"svg" => "image/svg+xml"
			"png" => "image/png"
			"jpg" => "image/jpeg"
			"jpeg" => "image/jpeg"
			"gif" => "image/gif"
			"webp" => "image/webp"
			"ico" => "image/x-icon"
			"txt" => "text/plain; charset=utf-8"
			"csv" => "text/csv; charset=utf-8"
			"md" => "text/markdown; charset=utf-8"
			"pdf" => "application/pdf"
			"ttf" => "font/ttf"
			"woff2" => "font/woff2"
			"webm" => "video/webm"
			"mp4" => "video/mp4"
			"m4a" => "audio/mp4"
			"mp3" => "audio/mpeg"
			"ogg" => "audio/ogg"
			"ogv" => "video/ogg"
			"oga" => "audio/ogg"
			"wav" => "audio/wav"
			_ => "application/octet-stream"
		}
	}

	## The page with `script` added as the first thing in its `<head>` (or
	## at its start), so the script runs before any of the page's own and
	## sees an error the page's first script throws.
	inject : Str, Str -> Str
	inject = |page, script|
		if page.contains("<head>") {
			page.replace_first("<head>", "<head>${script}")
		} else {
			"${script}${page}"
		}
}

## A path made of ordinary names: no empty part, no `.` or `..`, nothing
## hidden, no backslash.
is_safe : Str -> Bool
is_safe = |path|
	!path.is_empty() and !path.contains("\\") and path.split_on("/").all(|part| !part.is_empty() and !part.starts_with("."))

## Decode `%XX` escapes. A malformed escape or a result that is not UTF-8 is
## refused.
decode : Str -> Try(Str, [Malformed])
decode = |path| {
	bytes = path.to_utf8()
	var $out = []
	var $index = 0
	while $index < bytes.len() {
		byte = bytes.get($index) ?? 0
		if byte == '%' {
			high = hex_value(bytes.get($index + 1) ?? 0)?
			low = hex_value(bytes.get($index + 2) ?? 0)?
			$out = $out.append(high * 16 + low)
			$index = $index + 3
		} else {
			$out = $out.append(byte)
			$index = $index + 1
		}
	}
	Str.from_utf8($out).map_err(|_| Malformed)
}

hex_value : U8 -> Try(U8, [Malformed])
hex_value = |byte|
	if byte >= '0' and byte <= '9' {
		Ok(byte - '0')
	} else if byte >= 'a' and byte <= 'f' {
		Ok(byte - 'a' + 10)
	} else if byte >= 'A' and byte <= 'F' {
		Ok(byte - 'A' + 10)
	} else {
		Err(Malformed)
	}

ascii_lower_byte : U8 -> U8
ascii_lower_byte = |byte|
	if byte >= 'A' and byte <= 'Z' {
		byte + 32
	} else {
		byte
	}

ascii_lower_str : Str -> Str
ascii_lower_str = |text|
	Str.from_utf8_lossy(text.to_utf8().map(ascii_lower_byte))

is_ascii_lower_eq : List(U8), Str -> Bool
is_ascii_lower_eq = |bytes, expected| {
	target = expected.to_utf8()
	if bytes.len() != target.len() {
		return False
	}
	var $index = 0
	while $index < bytes.len() {
		if ascii_lower_byte(bytes.get($index) ?? 0) != (target.get($index) ?? 0) {
			return False
		}
		$index = $index + 1
	}
	True
}

is_ows : U8 -> Bool
is_ows = |byte| byte == ' ' or byte == '\t'

trim_ows : List(U8) -> List(U8)
trim_ows = |bytes| {
	var $start = 0
	var $end = bytes.len()
	while $start < $end and is_ows(bytes.get($start) ?? 0) {
		$start = $start + 1
	}
	while $end > $start and is_ows(bytes.get($end - 1) ?? 0) {
		$end = $end - 1
	}
	bytes.sublist({ start: $start, len: $end - $start })
}

parse_u64_digits : List(U8) -> Try(U64, [Overflow])
parse_u64_digits = |bytes| {
	var $total = 0
	for byte in bytes {
		digit = (byte - '0').to_u64()
		if $total > 1844674407370955161 or ($total == 1844674407370955161 and digit > 5) {
			return Err(Overflow)
		}
		$total = $total * 10 + digit
	}
	Ok($total)
}

## Requests are routed to the page, the runtime, the module, the event
## stream and the app's files, and nothing outside the app is served.
expect {
	runtime = ["runtime.mjs", "worker.mjs"]
	actual = [
		"GET / HTTP/1.1",
		"GET /index.html?x=1 HTTP/1.1",
		"HEAD /runtime.mjs HTTP/1.1",
		"GET /worker.mjs HTTP/1.1",
		"GET /app.wasm HTTP/1.1",
		"GET /__signals/events HTTP/1.1",
		"GET /img/my%20logo.svg HTTP/1.1",
		"GET /../secret HTTP/1.1",
		"GET /%2e%2e/secret HTTP/1.1",
		"GET /.git/config HTTP/1.1",
		"GET /a//b HTTP/1.1",
		"GET /bad%zz HTTP/1.1",
		"POST / HTTP/1.1",
		"",
	].map(|line| Http.route(line, runtime))
	expected = [Page, Page, Runtime("runtime.mjs"), Runtime("worker.mjs"), Module, Events, File("img/my logo.svg"), Refused, Refused, Refused, Refused, Refused, Unsupported, Unsupported]
	actual == expected
}

## A response states its status, type and length, and closes.
expect {
	actual = Str.from_utf8_lossy(Http.response({ status: Missing, content_type: "text/plain", body: "gone".to_utf8() }))
	actual == "HTTP/1.1 404 Not Found\r\ncontent-type: text/plain\r\ncontent-length: 4\r\ncache-control: no-store\r\nconnection: close\r\n\r\ngone"
}

## Every line of an event's data is a data line.
expect Http.event("failed", "a\r\nb") == "event: failed\ndata: a\ndata: b\n\n"

## Modules, the module and pages get the types browsers require.
expect ["runtime.mjs", "app.wasm", "index.html", "app.webmanifest", "x.bin"].map(Http.content_type) == ["text/javascript; charset=utf-8", "application/wasm", "text/html; charset=utf-8", "application/manifest+json", "application/octet-stream"]

## The script goes first in the head, or first in a page without one.
expect [Http.inject("<html><head><title>x</title></head>", "S"), Http.inject("<p>x", "S")] == ["<html><head>S<title>x</title></head>", "S<p>x"]

## Long request paths keep their method and hidden-component refusal intact.
expect {
	Http.route("GET /parent/long-visible-directory-with-more-than-24-bytes/file.txt HTTP/1.1", []) == File("parent/long-visible-directory-with-more-than-24-bytes/file.txt")
		and Http.route("GET /parent/.hidden-directory-with-more-than-24-bytes/file.txt HTTP/1.1", []) == Refused
		and Http.event("error", "the first lengthy compiler report line — λ\nthe second lengthy compiler report line — ñ\n") == "event: error\ndata: the first lengthy compiler report line — λ\ndata: the second lengthy compiler report line — ñ\ndata: \n\n"
}

## Request methods distinguish GET, HEAD and unsupported verbs.
expect {
	[
		Http.method("GET /startup.webm HTTP/1.1"),
		Http.method("HEAD /startup.webm HTTP/1.1"),
		Http.method("POST /startup.webm HTTP/1.1"),
		Http.method(""),
	] == [Ok(Get), Ok(Head), Err(Unsupported), Err(Unsupported)]
}

## Native media extensions resolve to their browser MIME types, case-insensitively,
## and a dot in a parent directory is not treated as a file extension.
expect {
	[
		"public/startup.webm",
		"public/CLIP.WEBM",
		"media/movie.mp4",
		"media/audio.m4a",
		"media/song.mp3",
		"media/sound.ogg",
		"media/video.ogv",
		"media/voice.oga",
		"media/sample.wav",
		"dir.webm/noext",
	].map(Http.content_type)
		== [
			"video/webm",
			"video/webm",
			"video/mp4",
			"audio/mp4",
			"audio/mpeg",
			"audio/ogg",
			"video/ogg",
			"audio/ogg",
			"audio/wav",
			"application/octet-stream",
		]
}

## Single Range headers are collected case-insensitively; duplicates and
## over-bound values are ignored.
expect {
	single = [
		"Host: 127.0.0.1:8000\r",
		"X-Range: bytes=0-1\r",
		"rAnGe:  bytes=470- \t\r",
	].fold(Absent, Http.collect_range_header)
	duplicate = [
		"Range: bytes=0-9\r",
		"Range: bytes=10-19\r",
	].fold(Absent, Http.collect_range_header)
	over_bound = Http.collect_range_header(
		Absent,
		"Range: bytes=00000000000000000000000000000000000000000000000000000000000000001-2\r",
	)
	[single, duplicate, over_bound] == [Present("bytes=470-"), Ignored, Ignored]
}

## Bounded single byte range parsing accepts closed, open and suffix ranges
## and ignores malformed, reversed, multi-range, unknown-unit and overflowing headers.
expect {
	valid = [
		"bytes=0-99",
		"bytes=470-",
		"BYTES=-100",
		"  bytes=0-0\t",
		"bytes=-0",
	].map(Http.parse_range)
	ignored = [
		"",
		"bytes=",
		"bytes=-",
		"bytes=abc",
		"bytes=0-abc",
		"bytes=1-2-3",
		"bytes=50-10",
		"bytes=0-9, 10-19",
		"items=0-9",
		"bytes=999999999999999999999-",
		"bytes=0000000000000000000000000000000000000000000000000000000000000000-1",
	].map(Http.parse_range)
	valid == [
		Single(Closed({ start: 0, end: 99 })),
		Single(Open(470)),
		Single(Suffix(100)),
		Single(Closed({ start: 0, end: 0 })),
		Single(Suffix(0)),
	]
		and ignored.all(|parsed| parsed == Ignored)
}

## Range resolution computes exact inclusive bounds, clamps ends and suffixes,
## and marks out-of-bounds, zero-suffix and empty-file ranges unsatisfiable.
expect {
	actual = [
		Http.resolve_range(NoRange, 1600),
		Http.resolve_range(Ignored, 1600),
		Http.resolve_range(Http.parse_range("bytes=0-99"), 1600),
		Http.resolve_range(Http.parse_range("bytes=470-"), 1600),
		Http.resolve_range(Http.parse_range("bytes=1500-9999"), 1600),
		Http.resolve_range(Http.parse_range("bytes=-100"), 1600),
		Http.resolve_range(Http.parse_range("bytes=-5000"), 1600),
		Http.resolve_range(Http.parse_range("bytes=1600-"), 1600),
		Http.resolve_range(Http.parse_range("bytes=2000-2100"), 1600),
		Http.resolve_range(Http.parse_range("bytes=-0"), 1600),
		Http.resolve_range(Http.parse_range("bytes=0-0"), 0),
		Http.resolve_range(Http.parse_range("bytes=0-"), 0),
		Http.resolve_range(Http.parse_range("bytes=-1"), 0),
		Http.resolve_range(NoRange, 0),
	]
	actual
		== [
			Full,
			Full,
			Partial({ start: 0, end: 99 }),
			Partial({ start: 470, end: 1599 }),
			Partial({ start: 1500, end: 1599 }),
			Partial({ start: 1500, end: 1599 }),
			Partial({ start: 0, end: 1599 }),
			Unsatisfiable,
			Unsatisfiable,
			Unsatisfiable,
			Unsatisfiable,
			Unsatisfiable,
			Unsatisfiable,
			Full,
		]
}

## Static file responses format 200, 206, 416 and body-free HEAD responses
## byte-for-byte, and ignore malformed or multi-range headers cleanly.
expect {
	body = "0123456789".to_utf8()
	full_get = Str.from_utf8_lossy(Http.file_response({ method: Get, content_type: "video/webm", body, range: NoRange }))
	full_head = Str.from_utf8_lossy(Http.file_response({ method: Head, content_type: "video/webm", body, range: NoRange }))
	partial_get = Str.from_utf8_lossy(Http.file_response({ method: Get, content_type: "video/webm", body, range: Http.parse_range("bytes=3-6") }))
	partial_head = Str.from_utf8_lossy(Http.file_response({ method: Head, content_type: "video/webm", body, range: Http.parse_range("bytes=3-6") }))
	open_get = Str.from_utf8_lossy(Http.file_response({ method: Get, content_type: "video/webm", body, range: Http.parse_range("bytes=7-") }))
	suffix_get = Str.from_utf8_lossy(Http.file_response({ method: Get, content_type: "video/webm", body, range: Http.parse_range("bytes=-3") }))
	unsatisfiable = Str.from_utf8_lossy(Http.file_response({ method: Get, content_type: "video/webm", body, range: Http.parse_range("bytes=10-") }))
	empty_ranged = Str.from_utf8_lossy(Http.file_response({ method: Get, content_type: "video/webm", body: [], range: Http.parse_range("bytes=0-0") }))
	multi_ignored = Str.from_utf8_lossy(Http.file_response({ method: Get, content_type: "video/webm", body, range: Http.parse_range("bytes=0-1, 2-3") }))
	missing_head = Str.from_utf8_lossy(Http.response_for({ method: Head, status: Missing, content_type: "text/plain", body: "gone".to_utf8() }))
	actual = {
		full_get,
		full_head,
		partial_get,
		partial_head,
		open_get,
		suffix_get,
		unsatisfiable,
		empty_ranged,
		multi_ignored,
		missing_head,
	}
	expected = {
		full_get: "HTTP/1.1 200 OK\r\ncontent-type: video/webm\r\naccept-ranges: bytes\r\ncontent-length: 10\r\ncache-control: no-store\r\nconnection: close\r\n\r\n0123456789",
		full_head: "HTTP/1.1 200 OK\r\ncontent-type: video/webm\r\naccept-ranges: bytes\r\ncontent-length: 10\r\ncache-control: no-store\r\nconnection: close\r\n\r\n",
		partial_get: "HTTP/1.1 206 Partial Content\r\ncontent-type: video/webm\r\naccept-ranges: bytes\r\ncontent-range: bytes 3-6/10\r\ncontent-length: 4\r\ncache-control: no-store\r\nconnection: close\r\n\r\n3456",
		partial_head: "HTTP/1.1 206 Partial Content\r\ncontent-type: video/webm\r\naccept-ranges: bytes\r\ncontent-range: bytes 3-6/10\r\ncontent-length: 4\r\ncache-control: no-store\r\nconnection: close\r\n\r\n",
		open_get: "HTTP/1.1 206 Partial Content\r\ncontent-type: video/webm\r\naccept-ranges: bytes\r\ncontent-range: bytes 7-9/10\r\ncontent-length: 3\r\ncache-control: no-store\r\nconnection: close\r\n\r\n789",
		suffix_get: "HTTP/1.1 206 Partial Content\r\ncontent-type: video/webm\r\naccept-ranges: bytes\r\ncontent-range: bytes 7-9/10\r\ncontent-length: 3\r\ncache-control: no-store\r\nconnection: close\r\n\r\n789",
		unsatisfiable: "HTTP/1.1 416 Range Not Satisfiable\r\ncontent-type: video/webm\r\naccept-ranges: bytes\r\ncontent-range: bytes */10\r\ncontent-length: 0\r\ncache-control: no-store\r\nconnection: close\r\n\r\n",
		empty_ranged: "HTTP/1.1 416 Range Not Satisfiable\r\ncontent-type: video/webm\r\naccept-ranges: bytes\r\ncontent-range: bytes */0\r\ncontent-length: 0\r\ncache-control: no-store\r\nconnection: close\r\n\r\n",
		multi_ignored: full_get,
		missing_head: "HTTP/1.1 404 Not Found\r\ncontent-type: text/plain\r\ncontent-length: 4\r\ncache-control: no-store\r\nconnection: close\r\n\r\n",
	}
	actual == expected
}

import engine.Engine
import engine.EngineHost

## Web service operands after the engine's generic service envelope.
WebServiceWire := [].{

	## Network policies carry the browser's cache and credential choices.
	Cache : [Default, NoStore, Reload, NoCache, ForceCache]

	## Browser credential policy carried by the HTTP and upload requests.
	Credentials : [SameOrigin, Include]

	## Transport failures before an HTTP response is available, or a response
	## body larger than the request's `max_bytes` or the mount's `maxFileBytes`.
	HttpFailure : [Network(Str), Timeout, TooLarge, Refused]

	## An HTTP response retains its actual status and readable headers.
	Response : { status : U16, headers : List((Str, Str)), body : Str }

	## A sampled byte count from one HTTP, upload or fetch transfer.
	Transfer : { direction : [Sending, Receiving], done : U64, total : [Known(U64), Unknown] }

	## Append a little-endian length or integer operand.
	put_u32 : List(U8), U32 -> List(U8)
	put_u32 = |bytes, value| bytes.append(value.to_u8_wrap()).append(value.shr_wrap(8).to_u8_wrap()).append(value.shr_wrap(16).to_u8_wrap()).append(value.shr_wrap(24).to_u8_wrap())

	## Append a little-endian 64-bit natural operand.
	put_u64 : List(U8), U64 -> List(U8)
	put_u64 = |bytes, value| WebServiceWire.put_u32(WebServiceWire.put_u32(bytes, value.to_u32_wrap()), value.shr_zf_wrap(32).to_u32_wrap())

	## Prefix a UTF-8 string with its byte length.
	put_str : List(U8), Str -> List(U8)
	put_str = |bytes, value| {
		text = value.to_utf8()
		if text.len() > 4294967295 {
			crash "contract: Web service text exceeds wire width"
		}
		count = text.len().to_u32_wrap()
		WebServiceWire.put_u32(bytes, count).concat(text)
	}

	## Shared HTTP request header operands, before the body and policy.
	request_head : { method : Str, url : Str, headers : List((Str, Str)) } -> List(U8)
	request_head = |{ method, url, headers }| {
		if headers.len() > 4294967295 {
			crash "contract: HTTP header count exceeds wire width"
		}
		count = headers.len().to_u32_wrap()
		head = WebServiceWire.put_u32(WebServiceWire.put_str(WebServiceWire.put_str([], method), url), count)
		headers.fold(head, |bytes, (name, value)| WebServiceWire.put_str(WebServiceWire.put_str(bytes, name), value))
	}

	## Append the timeout and closed network policy bytes. Transfer progress
	## belongs to the engine envelope so the service need not encode it twice.
	request_policy : List(U8), { timeout : [Unlimited, Ms(Engine.Milliseconds)], cache : Cache, credentials : Credentials } -> List(U8)
	request_policy = |bytes, { timeout, cache, credentials }| {
		ms = match timeout {
			Unlimited => 0
			Ms(value) => value.to_u32().min(600000)
		}
		cache_byte = match cache {
			Default => 1
			NoStore => 2
			Reload => 3
			NoCache => 4
			ForceCache => 5
		}
		credentials_byte = match credentials {
			SameOrigin => 1
			Include => 2
		}
		WebServiceWire.put_u32(bytes, ms).append(cache_byte).append(credentials_byte)
	}

	## Decode a status and ordered headers shared by HTTP and file fetch.
	## `end` marks the first body operand; neither branch loses its body type.
	response_head : List(U8) -> Try({ status : U16, headers : List((Str, Str)), end : U64 }, Str)
	response_head = |bytes| {
		low = bytes.get(0) ? |_| "short HTTP status"
		high = bytes.get(1) ? |_| "short HTTP status"
		status = low.to_u16() + high.to_u16().shl_wrap(8)
		count = get_u32(bytes, 2)?.to_u64()
		var $at = 6
		var $headers = []
		while $headers.len() < count {
			(name, after_name) = get_str(bytes, $at)?
			(value, after_value) = get_str(bytes, after_name)?
			$headers = $headers.append((name, value))
			$at = after_value
		}
		Ok({ status, headers: $headers, end: $at })
	}

	## Read the exact text response or one of the ordinary HTTP failures.
	http_answer : EngineHost.ServiceOutcome -> Try(Response, HttpFailure)
	http_answer = |outcome| match outcome {
		Answered({ tag: 1, payload, handles: [] }) => {
			{ status, headers, end } = WebServiceWire.response_head(payload) ?? crash "contract: malformed HTTP response head"
			body = Str.from_utf8(payload.drop_first(end)) ?? crash "contract: the HTTP response body is not UTF-8"
			Ok({ status, headers, body })
		}
		Answered({ tag: 2, payload, handles: [] }) => Err(Network(Str.from_utf8(payload) ?? crash "contract: HTTP network error is not UTF-8"))
		Answered({ tag: 7, payload: [], handles: [] }) => Err(Timeout)
		Answered({ tag: 13, payload: [2], handles: [] }) => Err(TooLarge)
		Refused => Err(Refused)
		_ => crash "contract: invalid HTTP service result"
	}

	## Decode a non-final HTTP/upload/fetch transfer progress frame from a
	## platform service outcome.
	transfer_update : EngineHost.ServiceOutcome -> Try(Transfer, [NotTransfer, Malformed(Str)])
	transfer_update = |outcome| match outcome {
		Update(frame) => WebServiceWire.decode_transfer_frame(frame)
		_ => Err(NotTransfer)
	}

	## Decode a non-final service frame as an HTTP transfer progress report.
	decode_transfer_frame : EngineHost.ServiceUpdate -> Try(Transfer, [NotTransfer, Malformed(Str)])
	decode_transfer_frame = |{ tag, payload, handles }| {
		if tag != 26 {
			return Err(NotTransfer)
		}
		if !handles.is_empty() {
			return Err(Malformed("transfer progress carries no handles"))
		}
		decode_transfer_bytes(payload).map_err(|why| Malformed(why))
	}
}

get_u32 : List(U8), U64 -> Try(U32, Str)
get_u32 = |bytes, at| match bytes.sublist({ start: at, len: 4 }) {
	[a, b, c, d] => Ok(a.to_u32() + b.to_u32().shl_wrap(8) + c.to_u32().shl_wrap(16) + d.to_u32().shl_wrap(24))
	_ => Err("short HTTP operand")
}

get_u64 : List(U8), U64 -> Try(U64, Str)
get_u64 = |bytes, at| {
	lo = get_u32(bytes, at)?.to_u64()
	hi = get_u32(bytes, at + 4)?.to_u64()
	Ok(lo + hi.shl_wrap(32))
}

decode_transfer_bytes : List(U8) -> Try(WebServiceWire.Transfer, Str)
decode_transfer_bytes = |bytes| {
	if bytes.len() != 18 {
		return Err("transfer progress payload must be 18 bytes")
	}
	direction = match bytes.get(0) {
		Ok(1) => Sending
		Ok(2) => Receiving
		_ => return Err("transfer progress direction must be 1 or 2")
	}
	done = get_u64(bytes, 1)?
	total_bytes = get_u64(bytes, 10)?
	total = match bytes.get(9) {
		Ok(0) if total_bytes == 0 => Unknown
		Ok(1) => Known(total_bytes)
		_ => return Err("transfer progress total flag must be 0 with zero total, or 1")
	}
	Ok({ direction, done, total })
}

get_str : List(U8), U64 -> Try((Str, U64), Str)
get_str = |bytes, at| {
	count = get_u32(bytes, at)?.to_u64()
	start = at + 4
	if count > bytes.len() - start {
		return Err("short HTTP text")
	}
	text = Str.from_utf8(bytes.sublist({ start, len: count })) ? |_| "invalid HTTP UTF-8"
	Ok((text, start + count))
}

## A response preserves case, repeated header names, and the body boundary.
expect {
	bytes = WebServiceWire.put_str(WebServiceWire.put_str(WebServiceWire.put_str(WebServiceWire.put_str([200, 0, 2, 0, 0, 0], "X-Item"), "a"), "X-Item"), "b")
	{ status, headers, end } = WebServiceWire.response_head(bytes.append('!'))?
	{ status, headers, end } == { status: 200, headers: [("X-Item", "a"), ("X-Item", "b")], end: bytes.len() }
}

## A length extending past the response fails before the body can be read.
expect WebServiceWire.response_head([200, 0, 1, 0, 0, 0, 1, 0, 0, 0]).is_err()

## HTTP transfer progress decodes from a non-final service frame (tag 26, no handles).
expect {
	sending_known = [1, 5, 0, 0, 0, 0, 0, 0, 0, 1, 10, 0, 0, 0, 0, 0, 0, 0]
	receiving_unknown = [2, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
	bad_unknown = [2, 9, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0]
	handle = EngineHost.handle_from_box(Box.box(1.U64))
	actual = {
		sending: WebServiceWire.transfer_update(Update({ tag: 26, payload: sending_known, handles: [] })),
		receiving: WebServiceWire.transfer_update(Update({ tag: 26, payload: receiving_unknown, handles: [] })),
		other_tag: WebServiceWire.transfer_update(Update({ tag: 7, payload: [], handles: [] })),
		answered: WebServiceWire.transfer_update(Answered({ tag: 26, payload: sending_known, handles: [] })),
		bad_unknown_err: WebServiceWire.transfer_update(Update({ tag: 26, payload: bad_unknown, handles: [] })).is_err(),
		handles_err: WebServiceWire.transfer_update(Update({ tag: 26, payload: sending_known, handles: [handle] })).is_err(),
	}
	expected = {
		sending: Ok({ direction: Sending, done: 5, total: Known(10) }),
		receiving: Ok({ direction: Receiving, done: 9, total: Unknown }),
		other_tag: Err(NotTransfer),
		answered: Err(NotTransfer),
		bad_unknown_err: True,
		handles_err: True,
	}
	actual == expected
}

## An oversized HTTP or upload response arrives as FileFailed(TooLarge) (tag 13, reason 2).
expect {
	[
		WebServiceWire.http_answer(Answered({ tag: 13, payload: [2], handles: [] })),
		WebServiceWire.http_answer(Answered({ tag: 7, payload: [], handles: [] })),
		WebServiceWire.http_answer(Refused),
	] == [Err(TooLarge), Err(Timeout), Err(Refused)]
}

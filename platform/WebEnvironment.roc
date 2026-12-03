import engine.Engine
import engine.EngineHost
import WebBoot
import WebServiceWire

## Environment facts and media reports are Web services. Their requests use
## the ordinary engine effect lifecycle and their typed readers own decoding.
WebEnvironment := [].{

	## Service kind used to subscribe to a declared media query.
	media_kind : U16
	media_kind = 16

	## Service kind used to read the live browser environment.
	snapshot_kind : U16
	snapshot_kind = 22

	## Result tag for the current match of one media query.
	media_answer : U16
	media_answer = 22

	## Result tag for an encoded browser environment snapshot.
	snapshot_answer : U16
	snapshot_answer = 31

	## Observe the active match state of a declared query.
	media_changes : Str -> Engine.Ask(Bool, [Refused])
	media_changes = |query| EngineHost.service_ask(
		{
			kind: WebEnvironment.media_kind,
			payload: WebServiceWire.put_str([], query),
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 },
			local_refusal: None,
		},
		|outcome| match outcome {
			Answered({ tag, payload: [flag], handles: [] }) if tag == WebEnvironment.media_answer and flag <= 1 => Ok(flag == 1)
			Refused => Err(Refused)
			_ => crash "contract: media changes received a malformed result"
		},
	)

	## Decode the single query in a media request.
	media_query : List(U8) -> Try(Str, Str)
	media_query = |bytes| {
		(query, end) = take_str(bytes, 0)?
		if (end == bytes.len()) Ok(query) else Err("media request has trailing bytes")
	}

	## Sample declared Web facts in an ordinary next-task result turn.
	environment : {} -> Engine.Ask(WebBoot.Boot, [Refused])
	environment = |_| EngineHost.service_ask(
		{
			kind: WebEnvironment.snapshot_kind,
			payload: [],
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
			local_refusal: None,
		},
		|outcome| match outcome {
			Answered({ tag, payload, handles: [] }) if tag == WebEnvironment.snapshot_answer =>
				Ok(read_snapshot(payload) ?? crash "contract: malformed environment snapshot result")
			Refused => Err(Refused)
			_ => crash "contract: environment snapshot received an unrelated result"
		},
	)

	## Build the immutable validation prefix a snapshot reader needs. Flags on
	## the wire have no query names. The declaration is the only authority for
	## their order and for the local/session keys a sampler may return.
	snapshot_declarations : WebBoot.ProgramProps -> List(U8)
	snapshot_declarations = |props| named_list(named_list(named_list([], props.media), props.storage_keys), props.session_keys)

	## Attach immutable declaration facts at the Web-to-engine boundary.
	## Reject malformed original framing before forwarding it to the engine.
	prepare_result : List(U8), List(U8) -> List(U8)
	prepare_result = |declarations, record| match record {
		[32, terminal, 31, 0, ..] => {
			if terminal != 1 or take_u32(record, 4) != Ok(0) or take_u32(record, 8).map_ok(|count| count.to_u64() + 12) != Ok(record.len()) {
				crash "contract: malformed environment snapshot envelope"
			}
			size = declarations.len() + record.len() - 12
			if size > 0xffffffff {
				crash "contract: oversized environment snapshot envelope"
			}
			WebServiceWire.put_u32(record.take_first(8), size.to_u32_wrap()).concat(declarations).concat(record.drop_first(12))
		}
		_ => record
	}
}

named_list : List(U8), List(Str) -> List(U8)
named_list = |bytes, names| names.fold(WebServiceWire.put_u32(bytes, names.len().to_u32_wrap()), WebServiceWire.put_str)

take_u32 : List(U8), U64 -> Try(U32, Str)
take_u32 = |bytes, at| match bytes.sublist({ start: at, len: 4 }) {
	[a, b, c, d] => Ok(a.to_u32() + b.to_u32().shl_wrap(8) + c.to_u32().shl_wrap(16) + d.to_u32().shl_wrap(24))
	_ => Err("truncated environment metadata")
}

take_str : List(U8), U64 -> Try((Str, U64), Str)
take_str = |bytes, at| {
	count = take_u32(bytes, at)?.to_u64()
	start = at + 4
	if count > bytes.len() - start {
		return Err("truncated environment text")
	}
	value = Str.from_utf8(bytes.sublist({ start, len: count })) ? |_| "invalid environment UTF-8"
	Ok((value, start + count))
}

take_names : List(U8), U64 -> Try((List(Str), U64), Str)
take_names = |bytes, at| {
	count = take_u32(bytes, at)?.to_u64()
	var $next = at + 4
	var $names = []
	while $names.len() < count {
		(name, after_name) = take_str(bytes, $next)?
		$names = $names.append(name)
		$next = after_name
	}
	Ok(($names, $next))
}

read_snapshot : List(U8) -> Try(WebBoot.Boot, Str)
read_snapshot = |payload| {
	(media, after_media) = take_names(payload, 0)?
	(local_keys, after_local) = take_names(payload, after_media)?
	(session_keys, after_session) = take_names(payload, after_local)?
	if after_session == payload.len() {
		return Err("missing environment snapshot body")
	}
	facts = WebBoot.read_environment(payload.drop_first(after_session), media)?
	WebBoot.check_keys(facts, { local_keys, session_keys })?
	Ok(facts)
}

## Environment answers preserve every typed fact and refuse a snapshot whose
## media count, key membership or framing cannot match its declaration.
expect {
	props : WebBoot.ProgramProps
	props = { media: ["(color)"], storage_keys: ["theme"], session_keys: ["draft"] }
	facts : WebBoot.Boot
	facts = { url: "/route?query#fragment", now_ms: -7, seed: 41, media: [("(color)", True)], storage: [("theme", "dark")], session: [("draft", "x")], save_in_place: True, primary_modifier: Meta }
	prefix = WebEnvironment.snapshot_declarations(props)
	bytes = WebBoot.write_environment(facts, 8388608)
	{
		round_trip: read_snapshot(prefix.concat(bytes))?,
		undeclared: read_snapshot(WebEnvironment.snapshot_declarations({ ..props, storage_keys: [] }).concat(bytes)).is_err(),
		unframed: read_snapshot(prefix.concat(bytes).append(0)).is_err(),
		bare: read_snapshot(prefix).is_err(),
	} == { round_trip: facts, undeclared: True, unframed: True, bare: True }
}

## Media carries the exact declared UTF-8 query and receives reports through
## a service reader. Environment sends only its service kind and no operands.
expect {
	media = (WebEnvironment.media_changes("(color)")).sent()
	snapshot = (WebEnvironment.environment({})).sent()
	match (media, snapshot) {
		(ServiceRequest(report), ServiceRequest(read)) => {
			{
				media: report.kind(),
				query: WebEnvironment.media_query(report.payload())?,
				snapshot: read.kind(),
				size: read.payload().len(),
			} == { media: 16, query: "(color)", snapshot: 22, size: 0 }
		}
		_ => False
	}
}

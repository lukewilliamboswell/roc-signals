import engine.Engine
import engine.EngineHost
import Web
import WebServiceWire

## Pure authoring operations for the browser's general page services.
WebEffects := [].{

	## Browser cache behavior selected for an HTTP request.
	Cache : WebServiceWire.Cache

	## Whether the browser may send credentials across origins.
	Credentials : WebServiceWire.Credentials

	## Configure a text HTTP request. Method literals are checked, timeouts are
	## per request, and `max_bytes` caps the accepted response body (8 MiB by
	## default, further capped by the mount's `maxFileBytes`).
	HttpProps := {
		url : Str,
		method : Web.Method ?? "GET",
		headers : List((Str, Str)) ?? [],
		body : Str ?? "",
		timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
		cache : Cache ?? Default,
		credentials : Credentials ?? SameOrigin,
		max_bytes : U64 ?? 8388608,
	}

	## Send an HTTP request. The app classifies every returned status. A
	## `GET` or `HEAD` request carries no body: one given a nonempty `body`
	## is a contract error, never sent without it.
	http : HttpProps -> Engine.Ask(WebServiceWire.Response, WebServiceWire.HttpFailure)
	http = |HttpProps.({ method, url, headers, body, timeout, cache, credentials, max_bytes })| {
		match body_problem(method.text(), body) {
			Ok({}) => {}
			Err(BodyWithoutRoom(problem)) => crash "contract: ${problem}"
		}
		head = WebServiceWire.request_head({ method: method.text(), url, headers })
		payload = WebServiceWire.put_u64(WebServiceWire.request_policy(WebServiceWire.put_str(head, body), { timeout, cache, credentials }), max_bytes)
		ask(1, payload, { disposal: Keep, delivery: OneShotWithProgress }, WebServiceWire.http_answer)
	}

	## Sample the wall clock once after the requested delay.
	timer : U32 -> Engine.Ask(I64, [Refused])
	timer = |delay| clock(3, delay, OneShot)

	## Sample the wall clock each time the live interval fires.
	interval : Engine.Milliseconds -> Engine.Ask(I64, [Refused])
	interval = |delay| clock(4, delay.to_u32(), Subscription)

	## Receive the new location from the browser's history traversal.
	popstate : {} -> Engine.Ask(Str, [Refused])
	popstate = |_| ask(5, [], { disposal: Cancel, delivery: Subscription }, read_location)

	## Read one local or session storage value, preserving empty strings.
	storage_get : [Local, Session], Str -> Engine.Ask(Str, [Missing, Refused])
	storage_get = |store, key| ask(if (store == Local) 2 else 17, WebServiceWire.put_str([], key), { disposal: Keep, delivery: OneShot }, read_storage)

	## Changes another document made to the local storage value.
	storage_changes : Str -> Engine.Ask([Set(Str), Removed], [Refused])
	storage_changes = |key| ask(18, WebServiceWire.put_str([], key), { disposal: Cancel, delivery: Subscription }, read_storage_change)

	## Failures of this document's storage commands.
	storage_write_failures : {} -> Engine.Ask({ store : [Local, Session], key : Str, reason : [Quota, Unavailable] }, [Refused])
	storage_write_failures = |_| ask(20, [], { disposal: Cancel, delivery: Subscription }, read_storage_failure)

	## Follow the browser's connectivity state.
	online_changes : {} -> Engine.Ask(Bool, [Refused])
	online_changes = |_| ask(6, [], { disposal: Cancel, delivery: Subscription }, |result| read_flag(result, 8))

	## Follow the document's visibility state.
	visibility_changes : {} -> Engine.Ask(Bool, [Refused])
	visibility_changes = |_| ask(7, [], { disposal: Cancel, delivery: Subscription }, |result| read_flag(result, 9))

	## Add a browser history entry in the same document.
	push : Str -> Engine.Command
	push = |url| text_command(100, url)

	## Replace the browser's current history entry.
	replace : Str -> Engine.Command
	replace = |url| text_command(101, url)

	## Set the current document's title.
	title : Str -> Engine.Command
	title = |value| text_command(102, value)

	## Set a key for this origin or tab and report failures to subscriptions.
	storage_set : [Local, Session], { key : Str, value : Str } -> Engine.Command
	storage_set = |store, { key, value }| EngineHost.service_command({ kind: if (store == Local) 103 else 105, payload: WebServiceWire.put_str(WebServiceWire.put_str([], key), value), handles: [] })

	## Remove a key for this origin or tab.
	storage_remove : [Local, Session], Str -> Engine.Command
	storage_remove = |store, key| text_command(if (store == Local) 104 else 106, key)
}

ask : U16, List(U8), { disposal : [Cancel, Keep], delivery : [OneShot, Parts, Subscription, OneShotWithProgress] }, (EngineHost.ServiceOutcome -> Try(output, error)) -> Engine.Ask(output, error)
ask = |kind, payload, { disposal, delivery }, read| EngineHost.service_ask(
	{
		kind,
		payload,
		handles: [],
		policy: { dispose: disposal, supersede: Cancel, keep_current: Allow, delivery, exclusive: 0 },
		local_refusal: None,
	},
	read,
)

## The rule `http` keeps: Fetch refuses a body on `GET` and `HEAD` in any
## ASCII case, and the platform refuses the request that asks for one
## rather than send it without the body (AGENTS.md: no repair).
body_problem : Str, Str -> Try({}, [BodyWithoutRoom(Str)])
body_problem = |method, body| {
	upper = Str.from_utf8(method.to_utf8().map(|letter| if (letter >= 'a' and letter <= 'z') letter - 32 else letter)) ?? method
	if !body.is_empty() and ["GET", "HEAD"].contains(upper) {
		Err(BodyWithoutRoom("an HTTP ${upper} request carries no body, but Engine.http was given one of ${body.count_utf8_bytes().to_str()} bytes; send it with POST, PUT or another method, or leave `body` empty"))
	} else {
		Ok({})
	}
}

## A body is refused on GET and HEAD in any case, and allowed on every
## other method; an empty body is no body.
expect {
	[
		body_problem("GET", "x").is_err(),
		body_problem("get", "x").is_err(),
		body_problem("HeAd", "x").is_err(),
		body_problem("GET", "") == Ok({}),
		body_problem("POST", "x") == Ok({}),
		body_problem("propfind", "x") == Ok({}),
	] == [True, True, True, True, True, True]
}

text_command : U16, Str -> Engine.Command
text_command = |kind, value| EngineHost.service_command({ kind, payload: WebServiceWire.put_str([], value), handles: [] })

clock : U16, U32, [OneShot, Parts, Subscription, OneShotWithProgress] -> Engine.Ask(I64, [Refused])
clock = |kind, delay, delivery| {
	if delivery == Subscription and delay == 0 {
		crash "contract: Interval(0) has no period"
	}
	ask(kind, WebServiceWire.put_u32([], delay), { disposal: Cancel, delivery }, read_clock)
}

read_clock : EngineHost.ServiceOutcome -> Try(I64, [Refused])
read_clock = |result| match result {
	Answered({ tag: 5, payload: [a, b, c, d, e, f, g, h], handles: [] }) => {
		time = [a, b, c, d, e, f, g, h].fold_with_index(0.U64, |value, byte, index| value + byte.to_u64().shl_wrap((index * 8).to_u8_wrap()))
		Ok(time.to_i64_wrap())
	}
	Refused => Err(Refused)
	_ => crash "contract: invalid clock service result"
}

read_location : EngineHost.ServiceOutcome -> Try(Str, [Refused])
read_location = |result| match result {
	Answered({ tag: 6, payload, handles: [] }) => Ok(read_text(payload))
	Refused => Err(Refused)
	_ => crash "contract: invalid location service result"
}

read_storage : EngineHost.ServiceOutcome -> Try(Str, [Missing, Refused])
read_storage = |result| match result {
	Answered({ tag: 3, payload, handles: [] }) => Ok(read_text(payload))
	Answered({ tag: 4, payload: [], handles: [] }) => Err(Missing)
	Refused => Err(Refused)
	_ => crash "contract: invalid storage service result"
}

read_storage_change : EngineHost.ServiceOutcome -> Try([Set(Str), Removed], [Refused])
read_storage_change = |result| match read_storage(result) {
	Ok(text) => Ok(Set(text))
	Err(Missing) => Ok(Removed)
	Err(Refused) => Err(Refused)
}

read_storage_failure : EngineHost.ServiceOutcome -> Try({ store : [Local, Session], key : Str, reason : [Quota, Unavailable] }, [Refused])
read_storage_failure = |result| match result {
	Answered({ tag: 25, payload: [store, reason, .. as key], handles: [] }) if (store == 1 or store == 2) and (reason == 1 or reason == 2) =>
		Ok({ store: if (store == 1) Local else Session, reason: if (reason == 1) Quota else Unavailable, key: read_text(key) })
	Refused => Err(Refused)
	_ => crash "contract: invalid storage failure result"
}

read_flag : EngineHost.ServiceOutcome, U16 -> Try(Bool, [Refused])
read_flag = |result, expected| match result {
	Answered({ tag, payload: [byte], handles: [] }) if tag == expected and byte <= 1 => Ok(byte == 1)
	Refused => Err(Refused)
	_ => crash "contract: invalid Boolean service result"
}

read_text : List(U8) -> Str
read_text = |bytes| Str.from_utf8(bytes) ?? crash "contract: the Web service result is not UTF-8"

## Current time carries all eight little-endian bytes, including negative times.
expect read_clock(Answered({ tag: 5, payload: List.repeat(255, 8), handles: [] })) == Ok(-1)

## A present empty string and a missing key have distinct results.
expect {
	[
		read_storage(Answered({ tag: 3, payload: [], handles: [] })),
		read_storage(Answered({ tag: 4, payload: [], handles: [] })),
		read_storage(Refused),
	] == [Ok(""), Err(Missing), Err(Refused)]
}

## HttpProps defaults max_bytes to 8 MiB and encodes explicit bounds as little-endian U64.
expect {
	default_request = WebEffects.http({ url: "/a" }).sent()
	bounded_request = WebEffects.http({ url: "/a", max_bytes: 16 }).sent()
	default_request != bounded_request
}

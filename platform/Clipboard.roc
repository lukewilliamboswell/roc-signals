import engine.Engine
import engine.EngineHost
import WebServiceWire

## Clipboard writes use the ordinary effect channel. They are kept on disposal;
## their result tells the app whether the browser accepted the user's copy.
Clipboard := [].{

	## Copy plain text in the current batch, retaining a click's activation.
	text : Str -> Engine.Ask({}, [NotAllowed, Unavailable, Refused])
	text = |value| write(WebServiceWire.put_str([], value).append(0))

	## Copy one item with both rich HTML and a plain-text representation.
	html : { html : Str, text : Str } -> Engine.Ask({}, [NotAllowed, Unavailable, Refused])
	html = |value| write(WebServiceWire.put_str(WebServiceWire.put_str([], value.text).append(1), value.html))
}

write : List(U8) -> Engine.Ask({}, [NotAllowed, Unavailable, Refused])
write = |payload| EngineHost.service_ask(
	{
		kind: 19,
		payload,
		handles: [],
		policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
		local_refusal: None,
	},
	read_copy,
)

## Read the outcome of a copy, including browser denial and in-flight refusal.
read_copy : EngineHost.ServiceOutcome -> Try({}, [NotAllowed, Unavailable, Refused])
read_copy = |result| match result {
	Answered({ tag: 23, payload: [], handles: [] }) => Ok({})
	Answered({ tag: 24, payload: [1], handles: [] }) => Err(NotAllowed)
	Answered({ tag: 24, payload: [2], handles: [] }) => Err(Unavailable)
	Refused => Err(Refused)
	_ => crash "contract: clipboard ask needs a clipboard result"
}

## Plain and rich writes retain exactly the app's chosen representations.
expect {
	writes = [Clipboard.text("text").sent(), Clipboard.html({ text: "plain", html: "<b>rich</b>" }).sent()]
	match writes {
		[ServiceRequest(plain), ServiceRequest(rich)] => {
			actual = { kinds: [plain.kind(), rich.kind()], payloads: [plain.payload(), rich.payload()] }
			actual == { kinds: [19, 19], payloads: [[4, 0, 0, 0, 't', 'e', 'x', 't', 0], [5, 0, 0, 0, 'p', 'l', 'a', 'i', 'n', 1, 11, 0, 0, 0, '<', 'b', '>', 'r', 'i', 'c', 'h', '<', '/', 'b', '>']] }
		}
		_ => False
	}
}

## A copy distinguishes success, browser denial, absence and in-flight refusal.
expect {
	[
		read_copy(Answered({ tag: 23, payload: [], handles: [] })),
		read_copy(Answered({ tag: 24, payload: [1], handles: [] })),
		read_copy(Answered({ tag: 24, payload: [2], handles: [] })),
		read_copy(Refused),
	] == [Ok({}), Err(NotAllowed), Err(Unavailable), Err(Refused)]
}

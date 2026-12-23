import pf.Engine exposing [Elem, In, Posts, Root, State]
import pf.Html

## Outbox test app: `Engine.outbox` and `Engine.on_post`, with specs in
## `specs/` run natively and in Chrome.
## - "Send" posts the draft to an outbox, whose sender asks for it with an
##   HTTP request; each answer is logged with the note it was posted with,
##   so answers taken out of order still name their own note.
## - The outbox and its buttons sit in a `when` ("Sending"): unchecking it
##   disposes them, and a request still in flight is kept and delivered to
##   the `when`, so its answer still reaches the log.
## - "Send twice" posts twice in one turn, and each post is sent.
## - "Answer once more" posts a note whose answer posts another, also when
##   the outbox has gone by then.
## - Two requests may be in flight, so a third waits.
## - "Send both" posts one list of two notes: one post with two requests,
##   whose answers both arrive with the whole list.
OutboxApp := [].{

	## The app's state: the note being typed, whether the outbox of notes is
	## there, and the log of answers.
	S : {
		draft : Str,
		sending : [Sending, Paused],
		log : List(Str),
	}

	initial : S
	initial = { draft: "", sending: Sending, log: [] }

	cleared : S -> S
	cleared = |s| { ..s, draft: "" }

	## A note's request: one GET whose URL names it.
	request : Str -> Engine.Ask(Str, Engine.HttpError)
	request = |note| Engine.http_body({ url: "/notes/${note}" })

	## A line of the log: the note an answer belongs to, and the answer.
	answered : S, Str, Try(Str, Engine.HttpError) -> S
	answered = |s, note, res| {
		line = match res {
			Ok(body) => "${note}:${body}"
			Err(problem) => "${note}:${Str.inspect(problem)}"
		}
		{ ..s, log: s.log.append(line) }
	}

	## The reading comes before the draft is cleared: `also` runs the handlers in
	## order.
	notes : State(In(Root, S), S) -> Elem(In(Root, S))
	notes = |st| Engine.outbox(
		Engine.on_post(|note| [OutboxApp.request(note)], st.on_result(OutboxApp.answered)),
		|box| {
			draft = st.signal().map(|s| s.draft).lift()
			clear = st.lift().update(OutboxApp.cleared)
			Html.div(
				"notes",
				[
					Html.button("Send", [], box.post_by(draft, |note, _| [note]).also(clear)),
					Html.button("Send twice", [], box.post_by(draft, |note, _| [note]).also(box.post_by(draft, |note, _| ["${note}2"])).also(clear)),
					OutboxApp.once_more(st.lift(), box),
				],
			)
		},
	)

	once_more : State(In(In(Root, S), Posts(Str)), S), Engine.Outbox(In(In(Root, S), Posts(Str)), Str) -> Elem(In(In(Root, S), Posts(Str)))
	once_more = |st, box| Engine.outbox(
		Engine.on_post(|note| [OutboxApp.request(note)], st.on_result(OutboxApp.answered).also(box.on_result(|note, _| ["${note}-again"]))),
		|first| Html.button("Answer once more", [], first.post_by(st.signal().map(|s| s.draft).lift(), |note, _| [note]).also(st.lift().update(OutboxApp.cleared))),
	)

	view : State(In(Root, S), S) -> Elem(In(Root, S))
	view = |st| Html.div(
		"outbox",
		[
			Html.text_input(Engine.const("Note"), "text", st.signal().map(|s| s.draft), [], st.set_value(|s, text| { ..s, draft: text })),
			Html.checkbox(
				Engine.const("Sending"),
				st.signal().map(|s| s.sending == Sending),
				[],
				st.set_value(|s, checked| { ..s, sending: if (checked) Sending else Paused }),
			),
			Engine.when(st.signal().map(|s| s.sending == Sending), || OutboxApp.notes(st), || Engine.text("")),
			Engine.outbox(
				Engine.on_post(|both| both.map(OutboxApp.request), st.on_result(|s, both, res| OutboxApp.answered(s, Str.join_with(both, "+"), res))),
				|box| Html.button("Send both", [], box.post_by(st.signal().lift(), |s, _| [[s.draft, "${s.draft}2"]]).also(st.lift().update(OutboxApp.cleared))),
			),
			Html.p_s(st.signal().map(|s| Str.join_with(s.log, " | ")), [Engine.test_id("log")]),
		],
	)

	program : Engine.Program
	program = Engine.program_boot({ storage_keys: [], max_inflight: 2 }, |_| Engine.state(OutboxApp.initial, OutboxApp.view))
}

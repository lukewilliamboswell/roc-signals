app [main] { pf: platform "../../platform/main.roc" }

import pf.Engine exposing [Elem, In, Root, State]
import pf.Url
import pf.Html
import pf.Clipboard

# region boot
## Declared storage keys are read before mount and arrive in `Boot`, with the
## URL and whether the browser is online and the page visible.
main : Engine.Program
main = Engine.program_boot(
	{ storage_keys: ["query"], session_keys: ["query.draft"], max_inflight: 32 },
	|boot| Engine.state(initial(boot), page),
)

initial : Engine.Boot -> Model
initial = |boot| { query: Engine.boot_session(boot, "query.draft") ?? (Engine.boot_storage(boot, "query") ?? ""), results: Idle, url: boot.url, saved: [], online: boot.online, ticks: 0, copy_status: "", paste_status: "", draft_status: if (boot.session_available) "" else "Drafts cannot survive a reload" }

# endregion boot

# region model
Results : [Idle, Loading, Loaded(Str), Failed(Engine.HttpError)]

## `url` is where the browser is, and `saved` the searches that the server has
## kept. What the app asks for isn't state: it goes to an outbox.
Model : { query : Str, results : Results, url : Str, saved : List(Str), online : Bool, ticks : U64, copy_status : Str, paste_status : Str, draft_status : Str }

## The page sits in the outbox of drafts, inside the state.
Ctx : In(In(Root, Model), Engine.Posts({}))

# endregion model

search_url : Url
search_url = "/api/search"

# region http
## Issue a request whenever the query changes. The reaction receives the
## query the request was issued for, so a late answer to an old query is
## recognised and ignored.
search : State(Ctx, Model) -> Elem(Ctx)
search = |model|
	Engine.watch_changes(
		model.signal().map(|m| m.query),
		|q| [Engine.http_body({ url: search_url.append_query_param("q", q).request_target(), timeout: Ms(5000) })],
		model.on_result(
			|m, q, res|
				if q != m.query {
					m
				} else {
					match res {
						Ok(body) => { ..m, results: Loaded(body) }
						Err(err) => { ..m, results: Failed(err) }
					}
				},
		),
	)

# endregion http

# region post
## The click posts the query to an outbox, whose sender asks for it in the
## same turn. Saving the same query twice is two requests, and each answer
## arrives with the query it was posted with.
save : State(Ctx, Model) -> Elem(Ctx)
save = |model| Engine.outbox(
	Engine.on_post(
		|q| [Engine.http_body({ method: "POST", url: "/api/saved", body: q, timeout: Ms(5000) })],
		model.on_result(
			|m, q, res|
				match res {
					Ok(_) => { ..m, saved: m.saved.append(q) }
					Err(_) => m
				},
		),
	),
	|saving| Html.button("Save search", [], saving.post_by(model.signal().map(|m| m.query).lift(), |query, _| [query])),
)

# endregion post

# region commands
## Commands are emitted and forgotten: the title follows the query, and the
## query is saved for the next visit.
commands : State(Ctx, Model) -> List(Elem(Ctx))
commands = |model| {
	query = model.signal().map(|m| m.query)
	[
		Engine.watch(query, |q| [Engine.command(Engine.title(if (q.is_empty()) "Search" else "Search: ${q}"))], Engine.ignore({})),
		Engine.watch_changes(query, |q| [Engine.command(Engine.storage_set(Local, { key: "query", value: q }))], Engine.ignore({})),
	]
}

# endregion commands

# region routing
## Navigation is a pair of effects: `Push` when the app navigates, and a
## `Popstate` subscription for the back and forward buttons. Only a place that
## the app asks for is posted, so the back button pushes no new history entry.
routing : State(Ctx, Model) -> List(Elem(Ctx))
routing = |model| [
	Engine.outbox(
		Engine.on_post(|url| [Engine.command(Engine.push(url))], Engine.ignore({})),
		|nav| Html.button("Settings", [], model.lift().update(|m| { ..m, url: "/settings" }).also(nav.post("/settings"))),
	),
	Engine.watch(
		Engine.const({}),
		|_| [Engine.popstate({})],
		model.on_result(
			|m, _, res|
				match res {
					Ok(url) => { ..m, url }
					_ => m
				},
		),
	),
]

# endregion routing

# region subscriptions
## Subscriptions deliver results until their site is disposed. This interval
## runs only while the page is online: going offline disposes the `when`
## branch, which cancels it.
subscriptions : State(Ctx, Model) -> List(Elem(Ctx))
subscriptions = |model| [
	Engine.watch(
		Engine.const({}),
		|_| [Engine.online_changes({})],
		model.on_result(
			|m, _, res|
				match res {
					Ok(online) => { ..m, online }
					_ => m
				},
		),
	),
	Engine.when(
		model.signal().map(|m| m.online),
		|| Engine.watch(Engine.const({}), |_| [Engine.interval(30000)], model.on_result(|m, _, _| { ..m, ticks: m.ticks + 1 })),
		|| Engine.text(""),
	),
]

# endregion subscriptions

# region focus
## Focus is a command on a named reference. Here every change of the query
## keeps the search box focused.
search_box : State(Ctx, Model), Engine.Outbox(Ctx, {}) -> List(Elem(Ctx))
search_box = |model, drafts| {
	query = model.signal().map(|m| m.query)
	[
		Html.text_input(Engine.const("Search"), "search", query, [Engine.ref("search")], model.set_value(|m, q| { ..m, query: q, results: Loading, draft_status: "" }).also(drafts.post({}))),
		Engine.watch_changes(query, |_| [Engine.command(Focus("search"))], Engine.ignore({})),
	]
}

# endregion focus

# region cleanup
## A cleanup runs when its scope is disposed. Its plan returns commands, a
## list of `Engine.Command`: a request that awaits a result does not compile
## there.
leaving : State(Ctx, Model) -> Elem(Ctx)
leaving = |model| Engine.on_cleanup("restore title", model.signal(), |_| [Engine.title("Search")])

# endregion cleanup

status : Results -> Str
status = |results|
	match results {
		Idle => ""
		Loading => "Searching…"
		Loaded(body) => body
		Failed(Network(message)) => "Offline: ${message}"
		Failed(Timeout) => "The search timed out."
		Failed(Status(code)) => "The server answered ${code.to_str()}."
		Failed(TooLarge) => "The response was too large."
		Failed(Refused) => "Too many searches at once."
	}

page : State(In(Root, Model), Model) -> Elem(In(Root, Model))
page = |model| Engine.outbox(draft_sender(model), |drafts| parts(model.lift(), drafts))

parts : State(Ctx, Model), Engine.Outbox(Ctx, {}) -> Elem(Ctx)
parts = |model, drafts|
	Html.div(
		"search",
		search_box(model, drafts)
			.concat([search(model), leaving(model), Html.p_s(model.signal().map(|m| status(m.results)), [Engine.test_id("results")])])
			.concat([save(model)])
			.concat(commands(model))
			.concat(routing(model))
			.concat(subscriptions(model))
			.concat(draft_notes(model))
			.concat(copy_search(model))
			.concat([paste_search(model, drafts), progress_search({})]),
	)

# region scroll
## Explicit scroll commands run in stream order after the batch. Focus in
## place then moves keyboard focus without asking the browser to scroll.
reveal_problem : Engine.Signal(Ctx, Bool) -> Elem(Ctx)
reveal_problem = |invalid| Engine.watch_changes(
	invalid,
	|has_problem| if has_problem {
		[Engine.command(Engine.scroll_into_view("problem", { block: Center, behavior: Instant })), Engine.command(FocusInPlace("problem"))]
	} else {
		[]
	},
	Engine.ignore({}),
)

## The narrow scroll tag also fits cleanup's command-only plan.
restore_scroll : Engine.Signal(Ctx, {}) -> Elem(Ctx)
restore_scroll = |signal| Engine.on_cleanup("restore page position", signal, |_| [Engine.scroll_into_view("search", {}), ScrollTo("search", { top: Start, left: Keep, behavior: Auto })])

# endregion scroll

# region session
## The tab keeps its own draft. A failed write becomes a visible message;
## the failure subscription also hears refused writes to local storage.
draft_sender : State(ctx, Model) -> Engine.Sender(ctx, {})
draft_sender = |model| Engine.on_post_by(model.signal().map(|m| m.query), |query, _| [Engine.command(Engine.storage_set(Session, { key: "query.draft", value: query }))], Engine.ignore({}))

draft_notes : State(Ctx, Model) -> List(Elem(Ctx))
draft_notes = |model| [
	Engine.watch(
		Engine.const({}),
		|_| [Engine.storage_write_failures({})],
		model.on_result(
			|m, _, result| match result {
				Ok({ store: _, key, reason: Quota }) => { ..m, draft_status: "Not kept: ${key} is over the storage quota" }
				Ok({ store: _, key, reason: Unavailable }) => { ..m, draft_status: "Not kept: storage for ${key} is unavailable" }
				Err(Refused) => { ..m, draft_status: "Storage failures cannot be reported" }
				_ => m
			},
		),
	),
	Html.p_s(model.signal().map(|m| m.draft_status), []),
]

# endregion session

# region guard
## Pass the editor's dirty signal, usually a comparison of two revision
## numbers. Its live true guards jointly request one leave warning.
leave_warning : Engine.Signal(Ctx, Bool) -> Elem(Ctx)
leave_warning = |dirty| Engine.guard_leave(dirty)

# endregion guard

# region clipboard
## Post a small marker and read the text only when issuing its request.
## The outbox holds the marker, so it does not keep an old copy of the query.
## Issuing in the button's turn retains that gesture's activation.
copy_search : State(Ctx, Model) -> List(Elem(Ctx))
copy_search = |model| [
	Engine.outbox(
		Engine.on_post_by(
			model.signal().map(|m| m.query),
			|text, _| [Clipboard.text(text)],
			model.on_result(
				|m, _, result| {
					copy_status = match result {
						Ok(_) => "Copied"
						Err(NotAllowed) => "Copy blocked by the browser"
						Err(Unavailable) => "The clipboard is unavailable"
						Err(Refused) => "Too many requests to copy now"
					}
					{ ..m, copy_status }
				},
			),
		),
		|copies| Html.button("Copy search", [], copies.post({})),
	),
	Html.p_s(model.signal().map(|m| m.copy_status), []),
]

# endregion clipboard

# region paste
## This focusable zone imports plain text and prevents the ordinary paste.
## Oversized text changes only the message, preserving the query.
paste_search : State(Ctx, Model), Engine.Outbox(Ctx, {}) -> Elem(Ctx)
paste_search = |model, drafts| Html.div_attrs(
	[
		Engine.attr("tabindex", "0"),
		Engine.attr("aria-label", "Paste a search"),
		Html.on_paste_text(
			model.set_value(
				|m, pasted| match pasted {
					Text(text) => { ..m, query: text, results: Loading, paste_status: "Search imported", draft_status: "" }
					TooLarge => { ..m, paste_status: "Pasted text is too large" }
				},
			).also(
				drafts.post_by(
					Engine.const({}),
					|_, pasted| match pasted {
						Text(_) => [{}]
						TooLarge => []
					},
				),
			),
		),
	],
	[Engine.text("Paste a search here"), Html.p_s(model.signal().map(|m| m.paste_status), [])],
)

# endregion paste

# region progress
## Attaching this handler asks for sampled progress on the site's transfers.
## Reports update the caption; only the final result answers the request.
progress_search : {} -> Elem(ctx)
progress_search = |_| Engine.state(
	"Not started",
	|state| Html.div(
		"transfer",
		[
			Engine.outbox(
				Engine.on_post(
					|_| [Engine.http_body({ url: "/api/report", cache: NoStore, credentials: Include, timeout: Ms(30000) })],
					state.on_result(
						|_, _, result| match result {
							Ok(_) => "Report received"
							Err(error) => "Report failed: ${Str.inspect(error)}"
						},
					).with_progress(
						{ every_ms: 250 },
						state.on_progress(
							|_, _, transfer| match transfer.total {
								Known(total) => "Received ${transfer.done.to_str()} of ${total.to_str()} bytes"
								Unknown => "Received ${transfer.done.to_str()} bytes"
							},
						),
					),
				),
				|sent| Html.button("Download report", [], state.lift().update(|_| "Starting…").also(sent.post({}))),
			),
			Html.p_s(state.signal(), []),
		],
	),
)

# endregion progress

## Check that the default first page mounts while this app compiles.
mounted : U64
mounted = Engine.mounts(main)

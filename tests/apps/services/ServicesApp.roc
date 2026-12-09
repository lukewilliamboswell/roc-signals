import pf.Clipboard
import pf.Engine exposing [Elem, In, Root, State]
import pf.Html
import LocationApp

## Browser-services test app: one control per browser service, each with a
## spec in `specs/` run natively and in Chrome.
## - A running clock (`when`) owns a 1 s interval and a named cleanup whose
##   run issues two commands: it sets the document title and writes the
##   ticks it stopped at to local storage.
## - While the page is visible a 5 s poll interval is live; connectivity and
##   visibility are shown from boot and kept current by subscriptions, and
##   whether local storage is available is shown from boot.
## - A radio group, a checkbox and a button that logs mouse and focus events
##   (real clicks); a form whose submit counts; two selects, whose
##   options an `each` mounts; and a fetch whose result is shown as text
##   or as its inspected `Engine.HttpError`.
## - A text box that trims what is typed into it: its rewritten value waits
##   for blur while it has focus (controlled inputs).
## - Default actions: a link without a handler navigates and one whose
##   handler prevents it does not; an email field in the form blocks its
##   submission while invalid; a box that commits on `change` hears it when
##   it loses focus; and a one-shot timer.
## - Two nested states that one click writes together, with one handler
##   composed of both writes.
ServicesApp := [].{
	S : {
		online : Bool,
		visible : Bool,
		storage_available : Bool,
		running : Bool,
		ticks : U64,
		polls : U64,
		size : Str,
		agree : Bool,
		presses : List(Str),
		submitted : U64,
		note : Str,
		fruit : Str,
		shade : Str,
		fetches : U64,
		fetched : Str,
		trimmed : Str,
		email : Str,
		committed : Str,
		delays : U64,
		delayed : Str,
		prevented : U64,
	}

	Ctx : In(Root, S)

	initial : Engine.Boot -> S
	initial = |boot| {
		online: boot.online,
		visible: boot.visible,
		storage_available: boot.storage_available,
		running: False,
		ticks: 0,
		polls: 0,
		size: "s",
		agree: False,
		presses: [],
		submitted: 0,
		note: "",
		fruit: "apple",
		shade: "teal",
		fetches: 0,
		fetched: "",
		trimmed: "",
		email: "",
		committed: "",
		delays: 0,
		delayed: "",
		prevented: 0,
	}

	press : State(Ctx, S), Engine.EventType -> Engine.Attr(Ctx)
	press = |st, ev| Engine.on(ev, st.update(|s| { ..s, presses: s.presses.append(ev.text()) }))

	shown : Try(Str, Engine.HttpError) -> Str
	shown = |r| match r {
		Ok(body) => "ok:${body}"
		Err(e) => Str.inspect(e)
	}

	## What the clock's cleanup issues for the ticks it stopped at, in order.
	stopped : U64 -> List(Engine.Command)
	stopped = |ticks| [Engine.title("stopped at ${ticks.to_str()}"), Engine.storage_set(Local, { key: "clock.stopped", value: ticks.to_str() })]

	view : State(Ctx, S) -> Elem(Ctx)
	view = |st| {
		v = st.signal()
		Html.div(
			"services",
			[
				Engine.watch(
					Engine.const({}),
					|_| [Engine.online_changes({})],
					st.on_result(
						|s, _, r| match r {
							Ok(on) => { ..s, online: on }
							_ => s
						},
					),
				),
				Engine.watch(
					Engine.const({}),
					|_| [Engine.visibility_changes({})],
					st.on_result(
						|s, _, r| match r {
							Ok(vis) => { ..s, visible: vis }
							_ => s
						},
					),
				),
				Html.p_s(v.map(|s| if (s.online) "online" else "offline"), [Engine.test_id("online")]),
				Html.p_s(v.map(|s| if (s.visible) "visible" else "hidden"), [Engine.test_id("visible")]),
				Html.p_s(v.map(|s| if (s.storage_available) "storage available" else "storage unavailable"), [Engine.test_id("storage")]),
				Engine.when(
					v.map(|s| s.visible),
					|| Engine.element("span", [], [Engine.watch(Engine.const({}), |_| [Engine.interval(5000)], st.on_result(|s, _, _| { ..s, polls: s.polls + 1 }))]),
					|| Engine.text(""),
				),
				Html.p_s(v.map(|s| s.polls.to_str()), [Engine.test_id("polls")]),
				# The clock
				Html.button("Start", [], st.update(|s| { ..s, running: True })),
				Html.button("Stop", [], st.update(|s| { ..s, running: False })),
				Engine.when(
					v.map(|s| s.running),
					|| Engine.element(
						"span",
						[Engine.test_id("clock")],
						[
							Engine.watch(Engine.const({}), |_| [Engine.interval(1000)], st.on_result(|s, _, _| { ..s, ticks: s.ticks + 1 })),
							Engine.on_cleanup("clock cleanup", v.map(|s| s.ticks), ServicesApp.stopped),
							Engine.text("running"),
						],
					),
					|| Engine.text(""),
				),
				Html.p_s(v.map(|s| s.ticks.to_str()), [Engine.test_id("ticks")]),
				# Real clicks
				Html.radio("Small", "size", "s", v.map(|s| s.size), [], st.update(|s| { ..s, size: "s" })),
				Html.radio("Medium", "size", "m", v.map(|s| s.size), [], st.update(|s| { ..s, size: "m" })),
				Html.p_s(v.map(|s| s.size), [Engine.test_id("size")]),
				Html.checkbox(Engine.const("Agree"), v.map(|s| s.agree), [], st.set_value(|s, p| { ..s, agree: p })),
				Engine.element("button", [Html.aria_label("Press"), ServicesApp.press(st, "focus"), ServicesApp.press(st, "mousedown"), ServicesApp.press(st, "mouseup"), ServicesApp.press(st, "click")], [Engine.text("Press")]),
				Html.p_s(v.map(|s| Str.join_with(s.presses, ",")), [Engine.test_id("presses")]),
				# A form
				Html.form(
					"Order",
					[Html.on_submit(st.update(|s| { ..s, submitted: s.submitted + 1 }))],
					[
						Html.text_input(Engine.const("Note"), "text", v.map(|s| s.note), [], st.set_value(|s, t| { ..s, note: t })),
						Html.text_input(Engine.const("Email"), "email", v.map(|s| s.email), [], st.set_value(|s, t| { ..s, email: t })),
						Html.submit_button("Place order", []),
					],
				),
				Html.p_s(v.map(|s| s.submitted.to_str()), [Engine.test_id("submitted")]),
				# Selects: each mounts its options with an `each` after the
				# select's value is set, one row per option.
				Html.select(
					Engine.const("Fruit"),
					v.map(|s| s.fruit),
					Engine.const(Engine.Rows.distinct(["apple", "pear"], |fruit| fruit)),
					{ key: |fruit| fruit, label: |fruit| if (fruit == "apple") "Apple" else "Pear" },
					[],
					st.set_value(
						|s, picked| match picked {
							Chose(fruit) => { ..s, fruit }
							NotOffered => s
						},
					),
				),
				Html.p_s(v.map(|s| s.fruit), [Engine.test_id("fruit")]),
				Html.select(
					Engine.const("Shade"),
					v.map(|s| s.shade),
					Engine.const(Engine.Rows.distinct(["amber", "teal", "plum"], |shade| shade)),
					{ key: |shade| shade, label: |shade| shade },
					[],
					st.set_value(
						|s, picked| match picked {
							Chose(shade) => { ..s, shade }
							NotOffered => s
						},
					),
				),
				# HTTP results as typed errors
				Html.button("Fetch", [], st.update(|s| { ..s, fetches: s.fetches + 1 })),
				Engine.watch_changes(
					v.map(|s| s.fetches),
					|n| [Engine.http_body({ url: "/api/item/${n.to_str()}", timeout: Ms(100) })],
					st.on_result(|s, _, r| { ..s, fetched: ServicesApp.shown(r) }),
				),
				Html.p_s(v.map(|s| s.fetched), [Engine.test_id("fetched")]),
				# A controlled input whose value the app rewrites (trimmed):
				# the rewrite waits for blur while the control has focus.
				Html.text_input(Engine.const("Trimmed"), "text", v.map(|s| s.trimmed), [], st.set_value(|s, t| { ..s, trimmed: t.trim() })),
				Html.p_s(v.map(|s| s.trimmed), [Engine.test_id("trimmed")]),
				# Default actions
				Html.link("Jump", "#jump", []),
				Html.link("Next pointer document", "/pointer-next-document", [Engine.on_pointer(Down, Engine.handle(|_| [])), Engine.on_pointer(Up, Engine.handle(|_| []))]),
				Engine.element("a", [Engine.attr("href", "#stay"), Engine.on_with("click", { prevent: True }, st.update(|s| { ..s, prevented: s.prevented + 1 }))], [Engine.text("Stay")]),
				Html.p_s(v.map(|s| s.prevented.to_str()), [Engine.test_id("prevented")]),
				Engine.element("input", [Html.aria_label("Commit"), Engine.attr("type", "text"), Html.on_change(st.set_value(|s, t| { ..s, committed: t }))], []),
				Html.p_s(v.map(|s| s.committed), [Engine.test_id("committed")]),
				Html.button("Delay", [], st.update(|s| { ..s, delays: s.delays + 1 })),
				Engine.watch_changes(
					v.map(|s| s.delays),
					|_| [Engine.timer(1000)],
					st.on_result(
						|s, _, r| {
							..s,
							delayed: match r {
								Ok(at) => Str.inspect(Fired(at))
								Err(Refused) => "Refused"
							},
						},
					),
				),
				Html.p_s(v.map(|s| s.delayed), [Engine.test_id("delayed")]),
				ServicesApp.two_states({}),
				ServicesApp.transition_probe({}),
			],
		)
	}

	## A mount-time request is ignored, while a later change marks its call.
	transition_probe : {} -> Elem(ctx)
	transition_probe = |_| Engine.state(
		0.U64,
		|st| Engine.element(
			"div",
			[],
			[
				Engine.watch(st.signal(), |_| [Engine.command(ViewTransition(["services"]))], st.on_result(|s, _, _| s)),
				Html.button("Animate turn", [], st.update(|n| n + 1)),
			],
		),
	)

	## Two nested states that one click writes in the same turn: the outer
	## one and the inner one, by one handler.
	two_states : {} -> Elem(ctx)
	two_states = |_| Engine.state(
		"-",
		|s1| Engine.state(
			"-",
			|s2| Engine.element(
				"div",
				[],
				[
					Html.p_s(s1.lift().signal().map(|x| "s1=${x}"), [Engine.test_id("s1")]),
					Html.p_s(s2.signal().map(|x| "s2=${x}"), [Engine.test_id("s2")]),
					Html.button("Both", [], s1.lift().update(|_| "a").also(s2.update(|_| "b"))),
				],
			),
		),
	)

	## Environment facts stay fixed while timer results carry a fresh wall clock.
	environment_probe : Engine.Boot -> Elem(ctx)
	environment_probe = |boot| Engine.state(
		{ request: 0.U64, clock: boot.now_ms },
		|st| Engine.element(
			"div",
			[],
			[
				Html.p_s(Engine.const(boot.now_ms.to_str()), [Engine.test_id("boot-time")]),
				Html.p_s(Engine.const(boot.seed.to_str()), [Engine.test_id("boot-seed")]),
				Html.p_s(Engine.const(Str.join_with(boot.languages, ",")), [Engine.test_id("boot-languages")]),
				Html.p_s(Engine.const(boot.zone.name()), [Engine.test_id("boot-zone")]),
				Html.p_s(st.signal().map(|s| s.clock.to_str()), [Engine.test_id("sample-time")]),
				Engine.watch(
					st.signal().map(|s| s.request),
					|_| [Engine.timer(0)],
					st.on_result(
						|s, _, result| match result {
							Ok(clock) => { ..s, clock }
							Err(Refused) => s
							_ => crash "environment probe expected a timer result"
						},
					),
				),
				Engine.watch(
					Engine.const({}),
					|_| [Engine.interval(1000)],
					st.on_result(
						|s, _, result| match result {
							Ok(clock) => { ..s, clock }
							Err(Refused) => s
							_ => crash "environment probe expected an interval result"
						},
					),
				),
				Html.button("Sample clock", [], st.update(|s| { ..s, request: s.request + 1 })),
			],
		),
	)

	## Exercise guard lifetime and paste decoding against the actual engine.
	persistence_probe : {} -> Elem(ctx)
	persistence_probe = |_| Engine.state(
		{ enabled: False, mounted: True, pasted: "" },
		|state| Engine.element(
			"main",
			[],
			[
				Html.button("Guard on", [], state.update(|value| { ..value, enabled: True })),
				Html.button("Guard off", [], state.update(|value| { ..value, enabled: False })),
				Html.button("Dispose guard", [], state.update(|value| { ..value, mounted: False })),
				Html.button("Mount guard", [], state.update(|value| { ..value, mounted: True })),
				Engine.when(state.signal().map(|value| value.mounted), || Engine.guard_leave(state.signal().map(|value| value.enabled)), || Engine.text("")),
				Engine.element(
					"div",
					[
						Html.aria_label("Paste text"),
						Engine.attr("tabindex", "0"),
						Html.on_paste_text(
							state.set_value(
								|value, pasted| {
									..value,
									pasted: match pasted {
										Text(text) => text
										TooLarge => "too large"
									},
								},
							),
						),
					],
					[],
				),
				Html.p_s(state.signal().map(|value| value.pasted), [Engine.test_id("pasted")]),
				Html.link("Leave link", "/after-leaving", []),
			],
		),
	)

	## A storage event supplies its captured value without a later read. The
	## unavailable-getter fixture has no area identity from which to classify it.
	storage_probe : {} -> Elem(ctx)
	storage_probe = |_| Engine.state(
		"initial",
		|state| Engine.element(
			"main",
			[],
			[
				Engine.watch(
					Engine.const({}),
					|_| [Engine.storage_changes("document")],
					state.on_result(
						|prior, _, result| match result {
							Ok(Set(value)) => value
							Ok(Removed) => "missing"
							_ => prior
						},
					),
				),
				Html.p_s(state.signal(), [Engine.test_id("storage-change")]),
			],
		),
	)

	## Keep both readers live so the browser can stage their wire results.
	service_results_probe : {} -> Elem(Root)
	service_results_probe = |_| Engine.element(
		"main",
		[],
		[
			Engine.watch(Engine.const({}), |_| [Clipboard.text("probe")], Engine.ignore({})),
			Engine.watch(Engine.const({}), |_| [Engine.storage_write_failures({})], Engine.ignore({})),
		],
	)

	## The program both hosts run.
	program : Engine.Program
	program = Engine.program_boot(
		{ storage_keys: [], max_inflight: 8 },
		|boot|
			if boot.url.starts_with("/url-probe") {
				LocationApp.view(boot)
			} else if boot.url.ends_with("#storage") {
				ServicesApp.storage_probe({})
			} else if boot.url.ends_with("#persistence") {
				ServicesApp.persistence_probe({})
			} else if boot.url.ends_with("#service-results") {
				ServicesApp.service_results_probe({})
			} else if boot.url.ends_with("#environment") {
				ServicesApp.environment_probe(boot)
			} else if boot.url.ends_with("#limit-children") {
				ServicesApp.too_wide({})
			} else {
				Engine.state(ServicesApp.initial(boot), |st| ServicesApp.view(st))
			},
	)

	## A row template whose element has 256 children, one more than the
	## template encoding's one-byte count: mounting it is a resource limit
	## (the runtime contract test boots this view by its URL).
	too_wide : {} -> Elem(Root)
	too_wide = |_| Engine.each(
		Engine.const(Engine.Rows.distinct(["only"], |k| k)),
		|_| Engine.element("ul", [], List.repeat(Engine.element("li", [], []), 256)),
	)
}

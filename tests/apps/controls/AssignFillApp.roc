import pf.Engine exposing [Elem, Root]
import pf.Html

## Assignment-control fill harness for all seven assignment input types
## (`date`, `time`, `datetime-local`, `month`, `week`, `color`, `range`),
## browser defaults, range step-base fallback, and handler mutations.
AssignFillApp := [].{
	view : {} -> Elem(Root)
	view = |_| Engine.state(
		{
			date: "",
			time: "",
			datetime_local: "",
			month: "",
			week: "",
			odd_range: "3",
			log: [],
			show_remove_input: True,
			replace_phase: False,
			mutate_value: "",
			show_remove_focus: True,
		},
		|outer| Engine.outbox(
			Engine.on_post(|name| [Engine.command(Blur(name))], Engine.ignore({})),
			|requests| {
				state = outer.lift()
				add_log = |current, entry| { ..current, log: current.log.append(entry) }
				logged = |{ label, kind, on_input, extra }| Engine.element(
					"input",
					[
						Html.aria_label(label),
						Engine.attr("type", kind),
						Engine.on("focus", state.set_value(|current, value| add_log(current, "${label}:focus:${value}"))),
						Engine.on("input", state.set_value(|current, value| add_log(on_input(current, value), "${label}:input:${value}"))),
						Engine.on("change", state.set_value(|current, value| add_log(current, "${label}:change:${value}"))),
						Engine.on("blur", state.set_value(|current, value| add_log(current, "${label}:blur:${value}"))),
					].concat(extra),
					[],
				)
				Engine.element(
					"section",
					[],
					[
						Html.button("Park focus", [], Engine.does([])),
						Html.button("Clear log", [], state.update(|current| { ..current, log: [] })),
						# Seven assignment types: five controlled + two uncontrolled (testing browser defaults).
						logged({ label: "Date", kind: "date", on_input: |current, value| { ..current, date: value }, extra: [Engine.attr("maxlength", "3"), Engine.prop_s(Engine.Prop.value, state.signal().map(|current| current.date))] }),
						logged({ label: "Time", kind: "time", on_input: |current, value| { ..current, time: value }, extra: [Engine.prop_s(Engine.Prop.value, state.signal().map(|current| current.time))] }),
						logged({ label: "Local datetime", kind: "datetime-local", on_input: |current, value| { ..current, datetime_local: value }, extra: [Engine.prop_s(Engine.Prop.value, state.signal().map(|current| current.datetime_local))] }),
						logged({ label: "Month", kind: "month", on_input: |current, value| { ..current, month: value }, extra: [Engine.prop_s(Engine.Prop.value, state.signal().map(|current| current.month))] }),
						logged({ label: "Week", kind: "week", on_input: |current, value| { ..current, week: value }, extra: [Engine.prop_s(Engine.Prop.value, state.signal().map(|current| current.week))] }),
						logged({ label: "Color", kind: "color", on_input: |current, _| current, extra: [] }),
						logged({ label: "Range", kind: "range", on_input: |current, _| current, extra: [] }),
						# Range with no min, value="3", step="2": step base falls back to 3, not 0.
						Engine.element(
							"input",
							[
								Html.aria_label("Odd range"),
								Engine.attr("type", "range"),
								Engine.attr("step", "2"),
								Engine.prop_s(Engine.Prop.value, state.signal().map(|current| current.odd_range)),
								Engine.on("input", state.set_value(|current, value| add_log({ ..current, odd_range: value }, "Odd range:input:${value}"))),
								Engine.on("change", state.set_value(|current, value| add_log(current, "Odd range:change:${value}"))),
							],
							[],
						),
						# Read-only and disabled controls for refusal checks.
						Engine.element("input", [Html.aria_label("Read-only date"), Engine.attr("type", "date"), Engine.attr("readonly", "")], []),
						Engine.element("input", [Html.aria_label("Disabled date"), Engine.attr("type", "date"), Html.disabled(Engine.const(True))], []),
						# Handler mutation: input removes the control before change can fire.
						Engine.when(
							state.signal().map(|current| current.show_remove_input),
							|| Engine.element(
								"input",
								[
									Html.aria_label("Remove on input"),
									Engine.attr("type", "date"),
									Engine.on("input", state.set_value(|current, value| add_log({ ..current, show_remove_input: False }, "rm-in:input:${value}"))),
									Engine.on("change", state.set_value(|current, value| add_log(current, "rm-in:change:${value}"))),
								],
								[],
							),
							|| Engine.text(""),
						),
						# Handler mutation: input replaces the control with a fresh branch.
						Engine.when(
							state.signal().map(|current| current.replace_phase),
							|| Engine.element(
								"input",
								[
									Html.aria_label("Replace on input"),
									Engine.attr("type", "date"),
									Engine.on("change", state.set_value(|current, value| add_log(current, "rep-new:change:${value}"))),
								],
								[],
							),
							|| Engine.element(
								"input",
								[
									Html.aria_label("Replace on input"),
									Engine.attr("type", "date"),
									Engine.on("input", state.set_value(|current, value| add_log({ ..current, replace_phase: True }, "rep-old:input:${value}"))),
									Engine.on("change", state.set_value(|current, value| add_log(current, "rep-old:change:${value}"))),
								],
								[],
							),
						),
						# Handler mutation: input blurs the control and rewrites its value; change reads live value.
						Engine.element(
							"input",
							[
								Html.aria_label("Mutate on input"),
								Engine.attr("type", "date"),
								Engine.ref("mutate-input"),
								Engine.prop_s(Engine.Prop.value, state.signal().map(|current| current.mutate_value)),
								Engine.on("input", state.set_value(|current, value| add_log({ ..current, mutate_value: "2026-01-09" }, "mut:input:${value}")).also(requests.post("mutate-input"))),
								Engine.on("change", state.set_value(|current, value| add_log(current, "mut:change:${value}"))),
							],
							[],
						),
						# Handler mutation: focus removes the control before assignment or input/change.
						Engine.when(
							state.signal().map(|current| current.show_remove_focus),
							|| Engine.element(
								"input",
								[
									Html.aria_label("Remove on focus"),
									Engine.attr("type", "date"),
									Engine.on("focus", state.set_value(|current, value| add_log({ ..current, show_remove_focus: False }, "rm-foc:focus:${value}"))),
									Engine.on("input", state.set_value(|current, value| add_log(current, "rm-foc:input:${value}"))),
									Engine.on("change", state.set_value(|current, value| add_log(current, "rm-foc:change:${value}"))),
								],
								[],
							),
							|| Engine.text(""),
						),
						Engine.element("pre", [Engine.test_id("assign-log")], [Engine.text_s(state.signal().map(|current| Str.join_with(current.log, "|")))]),
					],
				)
			},
		),
	)
}

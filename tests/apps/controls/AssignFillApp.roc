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
			dtl: "",
			month: "",
			week: "",
			odd_range: "3",
			log: [],
			show_remove_input: True,
			replace_phase: False,
			mutate_value: "",
			show_remove_focus: True,
			requests: Engine.outbox({}),
		},
		|st| {
			add_log = |s, entry| { ..s, log: s.log.append(entry) }
			logged = |label, kind, on_input_state, extra| Engine.element(
				"input",
				[
					Html.aria_label(label),
					Engine.attr("type", kind),
					Engine.on("focus", st.set_value(|s, v| add_log(s, "${label}:focus:${v}"))),
					Engine.on("input", st.set_value(|s, v| add_log(on_input_state(s, v), "${label}:input:${v}"))),
					Engine.on("change", st.set_value(|s, v| add_log(s, "${label}:change:${v}"))),
					Engine.on("blur", st.set_value(|s, v| add_log(s, "${label}:blur:${v}"))),
				].concat(extra),
				[],
			)
			Engine.element(
				"section",
				[],
				[
					Html.button("Park focus", [], Engine.does([])),
					Html.button("Clear log", [], st.update(|s| { ..s, log: [] })),
					# Seven assignment types: five controlled + two uncontrolled (testing browser defaults).
					logged("Date", "date", |s, v| { ..s, date: v }, [Engine.attr("maxlength", "3"), Engine.prop_s(Engine.Prop.value, st.signal().map(|s| s.date))]),
					logged("Time", "time", |s, v| { ..s, time: v }, [Engine.prop_s(Engine.Prop.value, st.signal().map(|s| s.time))]),
					logged("Local datetime", "datetime-local", |s, v| { ..s, dtl: v }, [Engine.prop_s(Engine.Prop.value, st.signal().map(|s| s.dtl))]),
					logged("Month", "month", |s, v| { ..s, month: v }, [Engine.prop_s(Engine.Prop.value, st.signal().map(|s| s.month))]),
					logged("Week", "week", |s, v| { ..s, week: v }, [Engine.prop_s(Engine.Prop.value, st.signal().map(|s| s.week))]),
					logged("Color", "color", |s, _| s, []),
					logged("Range", "range", |s, _| s, []),
					# Range with no min, value="3", step="2": step base falls back to 3, not 0.
					Engine.element(
						"input",
						[
							Html.aria_label("Odd range"),
							Engine.attr("type", "range"),
							Engine.attr("step", "2"),
							Engine.prop_s(Engine.Prop.value, st.signal().map(|s| s.odd_range)),
							Engine.on("input", st.set_value(|s, v| add_log({ ..s, odd_range: v }, "Odd range:input:${v}"))),
							Engine.on("change", st.set_value(|s, v| add_log(s, "Odd range:change:${v}"))),
						],
						[],
					),
					# Read-only and disabled controls for refusal checks.
					Engine.element("input", [Html.aria_label("Read-only date"), Engine.attr("type", "date"), Engine.attr("readonly", "")], []),
					Engine.element("input", [Html.aria_label("Disabled date"), Engine.attr("type", "date"), Html.disabled(Engine.const(True))], []),
					# Handler mutation: input removes the control before change can fire.
					Engine.when(
						st.signal().map(|s| s.show_remove_input),
						|| Engine.element(
							"input",
							[
								Html.aria_label("Remove on input"),
								Engine.attr("type", "date"),
								Engine.on("input", st.set_value(|s, v| add_log({ ..s, show_remove_input: False }, "rm-in:input:${v}"))),
								Engine.on("change", st.set_value(|s, v| add_log(s, "rm-in:change:${v}"))),
							],
							[],
						),
						|| Engine.text(""),
					),
					# Handler mutation: input replaces the control with a fresh branch.
					Engine.when(
						st.signal().map(|s| s.replace_phase),
						|| Engine.element(
							"input",
							[
								Html.aria_label("Replace on input"),
								Engine.attr("type", "date"),
								Engine.on("change", st.set_value(|s, v| add_log(s, "rep-new:change:${v}"))),
							],
							[],
						),
						|| Engine.element(
							"input",
							[
								Html.aria_label("Replace on input"),
								Engine.attr("type", "date"),
								Engine.on("input", st.set_value(|s, v| add_log({ ..s, replace_phase: True }, "rep-old:input:${v}"))),
								Engine.on("change", st.set_value(|s, v| add_log(s, "rep-old:change:${v}"))),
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
							Engine.prop_s(Engine.Prop.value, st.signal().map(|s| s.mutate_value)),
							Engine.on("input", st.set_value(|s, v| add_log({ ..s, mutate_value: "2026-01-09", requests: s.requests.post("mutate-input") }, "mut:input:${v}"))),
							Engine.on("change", st.set_value(|s, v| add_log(s, "mut:change:${v}"))),
						],
						[],
					),
					Engine.on_post(st.signal().map(|s| s.requests), |name| [Engine.command(Blur(name))], Engine.ignore({})),
					# Handler mutation: focus removes the control before assignment or input/change.
					Engine.when(
						st.signal().map(|s| s.show_remove_focus),
						|| Engine.element(
							"input",
							[
								Html.aria_label("Remove on focus"),
								Engine.attr("type", "date"),
								Engine.on("focus", st.set_value(|s, v| add_log({ ..s, show_remove_focus: False }, "rm-foc:focus:${v}"))),
								Engine.on("input", st.set_value(|s, v| add_log(s, "rm-foc:input:${v}"))),
								Engine.on("change", st.set_value(|s, v| add_log(s, "rm-foc:change:${v}"))),
							],
							[],
						),
						|| Engine.text(""),
					),
					Engine.element("pre", [Engine.test_id("assign-log")], [Engine.text_s(st.signal().map(|s| Str.join_with(s.log, "|")))]),
				],
			)
		},
	)
}

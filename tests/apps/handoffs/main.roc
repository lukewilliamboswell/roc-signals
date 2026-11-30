app [main] { pf: platform "../../../platform/main.roc" }
import pf.Engine exposing [File, SaveTarget]
import pf.FileType
import pf.Html

store = Engine.store(
	Launch,
	{
		status: Engine.cell("Waiting"),
		taps: Engine.cell(0.U64),
		launch_count: Engine.cell(0.U64),
		launch_phase: Engine.cell("Waiting"),
		files: Engine.cell([]),
		refused: Engine.cell("0 capacity, 0 unreadable"),
		modal: Engine.cell(False),
		saves: Engine.cell(Engine.outbox({})),
	}.Engine.Cells,
)

cells = store.cells()

entries = Engine.entries({}, [{ path: "/", route: "Home" }, { path: "/open/", route: "Opening project…" }])

project_type = FileType.make({ label: "Project", mime: "application/example", extensions: [".example"] }) ?? crash "invalid project type"

launches = Engine.handoffs(
	{},
	[
		Engine.open_files({ kind: Project, name: "project", types: [project_type], entry: "/open/" }),
		Engine.open_links({ kind: Deep, name: "deep", scheme: "example", entry: "/open/" }),
	],
)

view = |route| Html.div(
	"",
	[
		Engine.element("p", [Engine.test_id("entry")], [Engine.text(route)]),
		Html.p_s(cells.status.signal(), [Engine.test_id("status")]),
		Html.p_s(cells.taps.signal().map(U64.to_str), [Engine.test_id("taps")]),
		Html.p_s(cells.launch_count.signal().map(U64.to_str), [Engine.test_id("launch-count")]),
		Html.p_s(cells.launch_phase.signal(), [Engine.test_id("launch-phase")]),
		Html.button("Tap", [], Engine.does([cells.taps.update(|n| n + 1)])),
		Html.button("Close file", [], Engine.does([cells.files.set([])])),
		Html.button("Save file", [], Engine.does([cells.saves.update(|box| box.post({}))])),
		Html.button("Open dialog", [], Engine.does([cells.modal.set(True)])),
		Html.dialog(
			"Launch notice",
			{ open: cells.modal.signal(), on_close: Engine.handle(|open| [cells.modal.set(open)]) },
			[],
			[Html.button("Close dialog", [], Engine.does([cells.modal.set(False)]))],
		),
		Html.p_s(cells.refused.signal(), [Engine.test_id("refused")]),
		Html.placeholder(
			{ ready: cells.taps.signal().map(|taps| taps > 0) },
			"<p data-testid=\"opportunity\">Deferred</p>",
			|| Engine.element("p", [Engine.test_id("opportunity")], [Engine.text("Opportunity ran")]),
		),
		Engine.on_post_by(cells.saves.signal(), cells.files.signal(), plan_save, Engine.react(save_answered)),
	],
)

accept = |payload| match payload {
	AtStart([]) => [cells.status.set("No launch"), cells.launch_phase.set("AtStart")]
	AtStart([first, .. as rest]) => receive(first).concat([cells.launch_count.update(|n| n + 1 + rest.len()), cells.launch_phase.set("AtStart")])
	Later(item) => receive(item).concat([cells.launch_count.update(|n| n + 1), cells.launch_phase.set("Later")])
}

receive = |item| match item {
	Files({ files, refused, .. }) => {
		status = match files {
			[file, ..] => {
				access = if (file.save_target().is_ok()) "writable" else "read only"
				"${file.name()} ${access}"
			}
			[] => "No readable files"
		}
		[cells.files.set(files), cells.status.set(status), cells.refused.set("${refused.handle_limit.to_str()} capacity, ${refused.unreadable.to_str()} unreadable")]
	}
	Link({ url: Ok(url), .. }) => [cells.status.set(url)]
	Link({ url: Err(TooLong({ bytes, limit })), .. }) => [cells.status.set("Link too long: ${bytes.to_str()} for ${limit.to_str()}")]
	Link({ url: Err(InvalidUrl), .. }) => [cells.status.set("Invalid link")]
}

plan_save : List(File), {} -> List(Engine.Ask(File, SaveTarget.ReplaceError))
plan_save = |files, _| {
	file = files.first() ?? return []
	target = file.save_target() ?? return []
	[target.replace(Bytes("saved after launch".to_utf8()), {})]
}

save_answered = |_, answer| match answer {
	Ok(file) => [cells.files.set([file]), cells.status.set("Saved ${file.name()}")]
	Err(problem) => [cells.status.set(Str.inspect(problem))]
}

main : Engine.Program
main = Engine.program_startup_store({}, entries, |_| store, view).with_handoffs(launches, Engine.handle(accept))

mounted : U64
mounted = Engine.mounts(main)

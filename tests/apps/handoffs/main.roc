app [main] { pf: platform "../../../platform/main.roc" }
import pf.Engine
import pf.FileType
import pf.Html

store = Engine.store(Launch, { status: Engine.cell("Waiting"), taps: Engine.cell(0.U64), file: Engine.cell(NoFile) }.Engine.Cells)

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
		Html.button("Tap", [], Engine.does([cells.taps.update(|n| n + 1)])),
		Html.button("Close file", [], Engine.does([cells.file.set(NoFile)])),
	],
)

accept = |payload| match payload {
	AtStart([]) => [cells.status.set("No launch")]
	AtStart([first, ..]) => receive(first)
	Later(item) => receive(item)
}

receive = |item| match item {
	Files({ files: [file, ..], .. }) => {
		access = if (file.save_target().is_ok()) "writable" else "read only"
		[cells.file.set(OpenedFile(file)), cells.status.set("${file.name()} ${access}")]
	}
	Files({ refused, .. }) => [cells.status.set("Refused ${(refused.handle_limit + refused.unreadable).to_str()} files")]
	Link({ url: Ok(url), .. }) => [cells.status.set(url)]
	Link({ url: Err(_), .. }) => [cells.status.set("Invalid link")]
}

main : Engine.Program
main = Engine.program_startup_store({}, entries, |_| store, view).with_handoffs(launches, Engine.handle(accept))

mounted : U64
mounted = Engine.mounts(main)

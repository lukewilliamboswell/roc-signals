import pf.Engine exposing [Elem, File, In, Root]
import pf.FileType
import pf.Html

## A document editor opens snapshots, keeps distinct targets for distinct
## opens, and shows the result of each explicit write. The paired specs
## can change the contents or write permission between request and answer.
PickerApp := [].{
	Action : [
		Open([Read, ReadWrite]),
		NewFile,
		Replace({ index : U64, target : Engine.SaveTarget, on_conflict : [Refuse, Overwrite] }),
	]

	Pending : [Idle, Post({ occurrence : U64, action : Action })]
	Model : { files : List(File), next : U64, pending : Pending, note : Str }
	Answer : [Chosen(File.OpenResult), Created(File.SaveAsResult), Replaced(File)]
	Ctx : In(Root, Model)

	text_file : FileType
	text_file = FileType.make({ label: "Plain text", mime: "text/plain", extensions: [".txt"] }) ?? crash "an invalid test fixture file type"

	queue : Model, Action -> Model
	queue = |model, action| { ..model, next: model.next + 1, pending: Post({ occurrence: model.next, action }) }

	replace_at : Model, U64, [Refuse, Overwrite] -> Model
	replace_at = |model, index, policy| {
		file = model.files.get(index) ?? return { ..model, note: "no file to replace" }
		target = file.save_target() ?? return { ..model, note: "read-only" }
		PickerApp.queue(model, Replace({ index, target, on_conflict: policy }))
	}

	plan : Pending -> List(Engine.Ask(Answer, Str))
	plan = |pending| match pending {
		Idle => []
		Post({ action, .. }) => match action {
			Open(access) => [File.open({ access, multiple: True, accept: [PickerApp.text_file] }).map_ok(|selection| Chosen(selection)).map_err(Str.inspect)]
			NewFile => [File.save_as(Bytes("new draft".to_utf8()), { name: "draft.txt", accept: [PickerApp.text_file] }).map_ok(|selection| Created(selection)).map_err(Str.inspect)]
			Replace({ target, on_conflict, .. }) => [target.replace(Bytes("edited".to_utf8()), { on_conflict: on_conflict }).map_ok(|file| Replaced(file)).map_err(Str.inspect)]
		}
	}

	answer : Model, Pending, Try(Answer, Str) -> Model
	answer = |model, pending, result| {
		next = if (pending == model.pending) { ..model, pending: Idle } else model
		match (pending, result) {
			(_, Err(why)) => { ..next, note: why }
			(_, Ok(Chosen(Canceled))) | (_, Ok(Created(Canceled))) => { ..next, note: "canceled" }
			(_, Ok(Created(Downloaded))) => { ..next, note: "downloaded" }
			(_, Ok(Chosen(Opened(opened)))) => { ..next, files: next.files.concat(opened), note: "opened ${opened.len().to_str()}" }
			(_, Ok(Created(Saved(snapshot)))) => { ..next, files: next.files.append(snapshot), note: "saved ${snapshot.name()}" }
			(Post({ action: Replace({ index, .. }), .. }), Ok(Replaced(snapshot))) => {
				files = next.files.set(index, snapshot) ?? next.files
				{ ..next, files, note: "replaced ${snapshot.name()}" }
			}
			_ => crash "a file result reached a different picker request"
		}
	}

	file_status : List(File) -> Str
	file_status = |files| Str.join_with(files.map(|file| if (file.save_target().is_ok()) "${file.name()} writable" else "${file.name()} read-only"), " | ")

	entry_status : List(File) -> Str
	entry_status = |files| {
		result = || {
			first = files.get(0) ? |_| Missing
			second = files.get(1) ? |_| Missing
			left = first.save_target() ? |_| Missing
			right = second.save_target() ? |_| Missing
			Ok(if (left.same_entry(right)) "same entry" else "different entries")
		}
		result() ?? "fewer than two writable files"
	}

	view : {} -> Elem(Root)
	view = |_| Engine.state(
		{ files: [], next: 0, pending: Idle, note: "idle" },
		|st| {
			v = st.signal()
			Html.div(
				"file-picker",
				[
					Html.button("Open read", [], st.update(|model| PickerApp.queue(model, Open(Read)))),
					Html.button("Open writable", [], st.update(|model| PickerApp.queue(model, Open(ReadWrite)))),
					Html.button("Replace first", [], st.update(|model| PickerApp.replace_at(model, 0, Refuse))),
					Html.button("Replace second", [], st.update(|model| PickerApp.replace_at(model, 1, Refuse))),
					Html.button("Overwrite first", [], st.update(|model| PickerApp.replace_at(model, 0, Overwrite))),
					Html.button("Save as", [], st.update(|model| PickerApp.queue(model, NewFile))),
					Html.button("Drop write access", [], st.update(|model| { ..model, files: model.files.map(File.read_only) })),
					Html.button("Forget opened files", [], st.update(|model| { ..model, files: [] })),
					Html.p_s(v.map(|model| model.note), [Engine.test_id("picker-status")]),
					Html.p_s(v.map(|model| PickerApp.file_status(model.files)), [Engine.test_id("picker-files")]),
					Html.p_s(v.map(|model| PickerApp.entry_status(model.files)), [Engine.test_id("picker-entries")]),
					Engine.watch_changes(v.map(|model| model.pending), PickerApp.plan, st.on_result(PickerApp.answer)),
				],
			)
		},
	)
}

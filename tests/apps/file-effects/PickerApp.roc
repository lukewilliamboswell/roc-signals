import pf.Engine exposing [Elem, File, In, Root]
import pf.FileType
import pf.Files
import pf.Worker
import pf.Html

## A document editor opens snapshots, keeps distinct targets for distinct
## opens, and shows the result of each explicit write. The paired specs
## can change the contents or write permission between request and answer.
PickerApp := [].{
	Action : [
		Open([Read, ReadWrite]),
		NewFile,
		SaveCopy(File),
		Replace({ index : U64, target : Engine.SaveTarget, on_conflict : [Refuse, Overwrite], contents : File.Contents }),
		BuildCopy({ index : U64, target : Engine.SaveTarget, file : File }),
	]

	Pending : [Idle, Post({ occurrence : U64, action : Action })]
	Model : { files : List(File), next : U64, pending : Pending, note : Str }
	Answer : [Chosen(File.OpenResult), Created(File.SaveAsResult), Replaced(File), Built(File)]
	Ctx : In(Root, Model)

	text_file : FileType
	text_file = FileType.make({ label: "Plain text", mime: "text/plain", extensions: [".txt"] }) ?? crash "an invalid test fixture file type"

	queue : Model, Action -> Model
	queue = |model, action| { ..model, next: model.next + 1, pending: Post({ occurrence: model.next, action }) }

	replace_at : Model, U64, [Refuse, Overwrite] -> Model
	replace_at = |model, index, policy| {
		file = model.files.get(index) ?? return { ..model, note: "no file to replace" }
		target = file.save_target() ?? return { ..model, note: "read-only" }
		PickerApp.queue(model, Replace({ index, target, on_conflict: policy, contents: Bytes("edited".to_utf8()) }))
	}

	## The task receives a read-only snapshot even when the page can
	## write its entry. It produces an immutable file to stream back.
	copy_task : Worker.Task(File, File, Engine.FileError)
	copy_task = Worker.task({ name: "tests/file-effects/build-copy", run!: build_copy! })

	build_copy! : File => Try(File, Engine.FileError)
	build_copy! = |file| {
		if file.save_target().is_ok() {
			crash "a worker must never receive save authority"
		}
		builder = Files.build!({ name: "worker.txt", start_from: From(file) })
		builder.append!(" from worker".to_utf8())?
		Ok(builder.finish!())
	}

	copy_first : Model -> Model
	copy_first = |model| {
		file = model.files.first() ?? return { ..model, note: "no file to copy" }
		target = file.save_target() ?? return { ..model, note: "read-only" }
		PickerApp.queue(model, BuildCopy({ index: 0, target, file }))
	}

	save_copy : Model -> Model
	save_copy = |model| {
		file = model.files.first() ?? return { ..model, note: "no file to copy" }
		PickerApp.queue(model, SaveCopy(file))
	}

	plan : Pending -> List(Engine.Ask(Answer, Str))
	plan = |pending| match pending {
		Idle => []
		Post({ action, .. }) => match action {
			Open(access) => [File.open({ access, multiple: True, accept: [PickerApp.text_file] }).map_ok(|selection| Chosen(selection)).map_err(Str.inspect)]
			NewFile => [File.save_as(Bytes("new draft".to_utf8()), { name: "draft.txt", accept: [PickerApp.text_file] }).map_ok(|selection| Created(selection)).map_err(Str.inspect)]
			SaveCopy(file) => [File.save_as(Copy(file), { name: "copy.txt", accept: [PickerApp.text_file] }).map_ok(|selection| Created(selection)).map_err(Str.inspect)]
			Replace({ target, on_conflict, contents, .. }) => [target.replace(contents, { on_conflict: on_conflict }).map_ok(|file| Replaced(file)).map_err(Str.inspect)]
			BuildCopy({ file, .. }) => [PickerApp.copy_task.ask(file).map_ok(|built| Built(built)).map_err(Str.inspect)]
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
			(Post({ action: BuildCopy({ index, target, .. }), .. }), Ok(Built(file))) =>
				PickerApp.queue(next, Replace({ index, target, on_conflict: Refuse, contents: Copy(file) }))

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
					Html.button("Save copy", [], st.update(PickerApp.save_copy)),
					Html.button("Save worker copy", [], st.update(PickerApp.copy_first)),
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

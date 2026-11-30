import FileInternal

## A native spec's model filesystem. The browser replay supplies the same
## fixtures behind file and directory handles. A saved entry and older
## snapshots have independent lifetimes, just as they do in the browser.
SpecFiles := [].{

	## A fixture entry's write permission, including a permission prompt the spec controls.
	Permission : [ReadOnly, Granted, Prompt, Denied]

	## The current file revision. Its id remains stable when its contents change.
	Entry : { id : U64, name : Str, mime : Str, bytes : List(U8), modified : I64, permission : Permission }

	## A file revision with the save-target ownership that accompanies its answer.
	Snapshot : { file : Entry, target : [ReadOnly, Minted, Rebasing] }

	## Write data captured when a request starts, or the failure recorded during capture.
	Source : [Bytes(List(U8)), Snapshot({ file : Entry, start : U64, len : U64 }), Unreadable, TooLarge({ count : U64, limit : U64 })]

	## The selected operands held until the spec answers a file operation.
	Pending : [
		Open({ multiple : Bool, writable : Bool }),
		Replace({ entry : U64, name : Str, size : U64, modified : I64, overwrite : Bool, source : Source }),
		SaveAs({ suggested : Str, source : Source }),
	]

	## The modeled file outcome before the runner mints its handles and frames the result.
	Reply : [
		Result({ tag : U16, payload : List(U8) }),
		Opened(List(Snapshot)),
		Saved(Snapshot),
		Downloaded({ name : Str, bytes : List(U8) }),
	]

	## Fixture entries, immutable Blob snapshots and the save targets that refer to entries.
	Model : { entries : Dict(Str, Entry), blobs : Dict(U64, Entry), target_names : Dict(U64, Str), saves : List(Entry), next : U64 }

	## Start a fresh filesystem with no entries or live resource handles.
	empty : Model
	empty = { entries: Dict.empty(), blobs: Dict.empty(), target_names: Dict.empty(), saves: [], next: 1 }

	## Setup names are exact fixture addresses, and their ids stay fixed
	## for the scenario, including across document navigation.
	add : Model, { name : Str, mime : Str, bytes : List(U8), writable : Bool } -> Try(Model, Str)
	add = |model, { name, mime, bytes, writable }| {
		if model.entries.contains(name) {
			return Err("file ${Str.inspect(name)} is declared twice")
		}
		entry = { id: model.next, name, mime, bytes, modified: 1, permission: if (writable) Granted else ReadOnly }
		Ok({ ..model, entries: model.entries.insert(name, entry), next: model.next + 1 })
	}

	## A state change outside the page advances the entry's conflict base.
	change : Model, { name : Str, text : Str } -> Try(Model, Str)
	change = |model, { name, text }| {
		entry = SpecFiles.find_entry(model, name)?
		Ok({ ..model, entries: model.entries.insert(name, { ..entry, bytes: text.to_utf8(), modified: entry.modified + 1 }) })
	}

	## Change the permission on the named entry without advancing its content revision.
	permission : Model, { name : Str, value : Permission } -> Try(Model, Str)
	permission = |model, { name, value }| {
		entry = SpecFiles.find_entry(model, name)?
		Ok({ ..model, entries: model.entries.insert(name, { ..entry, permission: value }) })
	}

	## Resolve an exact fixture name or identify the missing file in the spec error.
	find_entry : Model, Str -> Try(Entry, Str)
	find_entry = |model, name| model.entries.get(name).map_err(|_| "there is no file named ${Str.inspect(name)}")

	## Make snapshots for the ordered selection and admit save targets where permission allows.
	open : Model, { multiple : Bool, writable : Bool, save_in_place : Bool, selection : [Chosen(List(Str)), Canceled] } -> Try(Reply, Str)
	open = |model, { multiple, writable, save_in_place, selection }| match selection {
		Canceled => Ok(Result({ tag: 1, payload: [] }))
		Chosen(names) => {
			if names.len() > 1 and !multiple {
				return Err("this open picker accepts only one file")
			}
			var $snapshots = []
			for name in names {
				file = SpecFiles.find_entry(model, name)?
				target = if (writable and save_in_place and file.permission == Granted) Minted else ReadOnly
				$snapshots = $snapshots.append({ file, target })
			}
			Ok(Opened($snapshots))
		}
	}

	## Check permission and the captured base before committing a complete new revision.
	replace : Model, { entry : U64, name : Str, size : U64, modified : I64, overwrite : Bool, source : Source, active : Bool } -> { model : Model, reply : Reply }
	replace = |model, { entry: entry_id, name, size, modified, overwrite, source: contents, active }| {
		file = SpecFiles.find_entry(model, name) ?? return { model, reply: Result({ tag: 3, payload: [] }) }
		if file.id != entry_id {
			crash "contract: replace carries a different entry id from its handle"
		}
		if file.permission != Granted {
			reason = if (file.permission == Prompt and !active) 6 else 5
			return { model, reply: Result({ tag: reason, payload: [] }) }
		}
		if !overwrite and (file.modified != modified or file.bytes.len() != size) {
			return { model, reply: Result({ tag: 3, payload: [] }) }
		}
		commit(model, file, contents, Rebasing)
	}

	## Apply the chosen save outcome. Validate its destination and retain the supplied write source.
	save_as : Model, { suggested : Str, source : Source, save_in_place : Bool, selection : [SaveAt(Str), Canceled, Downloaded], busy : List(Str) } -> Try({ model : Model, reply : Reply }, Str)
	save_as = |model, { suggested, source: contents, save_in_place, selection, busy }| match selection {
		Canceled if save_in_place => Ok({ model, reply: Result({ tag: 1, payload: [] }) })
		Downloaded if !save_in_place => match contents {
			Bytes(bytes) => Ok({ model, reply: Downloaded({ name: suggested, bytes }) })
			Snapshot({ file, start, len }) => Ok({ model, reply: Downloaded({ name: suggested, bytes: file.bytes.sublist({ start, len }) }) })
			_ => Ok({ model, reply: content_failure(contents) })
		}
		SaveAt(name) if save_in_place => {
			if busy.contains(name) {
				return Ok({ model, reply: Result({ tag: 4, payload: [] }) })
			}
			match SpecFiles.find_entry(model, name) {
				Ok(file) if file.permission == Denied or file.permission == Prompt => Ok({ model, reply: Result({ tag: 5, payload: [] }) })
				Ok(file) => Ok(commit(model, { ..file, permission: Granted }, contents, Minted))
				Err(_) => {
					file = { id: model.next, name, mime: "", bytes: [], modified: 0, permission: Granted }
					Ok(commit(model, file, contents, Minted))
				}
			}
		}
		_ => Err("answer-save-as must match the fixture's save-in-place capability")
	}

	## Retired snapshots no longer own memory in the native spec.
	release : Model, { blobs : List(U64), target_names : List(U64) } -> Model
	release = |model, { blobs, target_names }| {
		..model,
		blobs: blobs.fold(model.blobs, |held, token| held.remove(token)),
		target_names: target_names.fold(model.target_names, |held, token| held.remove(token)),
	}
}

commit : SpecFiles.Model, SpecFiles.Entry, SpecFiles.Source, [ReadOnly, Minted, Rebasing] -> { model : SpecFiles.Model, reply : SpecFiles.Reply }
commit = |model, entry, source, mode| {
	bytes = match source {
		Bytes(captured) => captured
		Snapshot({ file, start, len }) => {
			current = SpecFiles.find_entry(model, file.name) ?? return { model, reply: content_failure(Unreadable) }
			if current.id != file.id or current.modified != file.modified {
				return { model, reply: content_failure(Unreadable) }
			}
			file.bytes.sublist({ start, len })
		}
		_ => return { model, reply: content_failure(source) }
	}
	file = { ..entry, bytes, modified: entry.modified + 1 }
	next = { ..model, entries: model.entries.insert(file.name, file), saves: model.saves.append(file), next: if (file.id == model.next) model.next + 1 else model.next }
	{ model: next, reply: Saved({ file, target: mode }) }
}

content_failure : SpecFiles.Source -> SpecFiles.Reply
content_failure = |source| match source {
	Unreadable => Result({ tag: 11, payload: [] })
	TooLarge({ count, limit }) => {
		payload = [count, limit].fold(
			[],
			|bytes, number| {
				(0.U64).until(8).fold(bytes, |out, byte| out.append(number.shr_zf_wrap((byte * 8).to_u8_wrap()).to_u8_wrap()))
			},
		)
		Result({ tag: 7, payload })
	}
	Bytes(_) | Snapshot(_) => crash "internal: a captured source cannot be a file fixture failure"
}

## An external edit changes the conflict check, and a refusal preserves
## that edit. An explicit overwrite produces a new snapshot.
expect {
	start = SpecFiles.add(SpecFiles.empty, { name: "note.txt", mime: "text/plain", bytes: "old".to_utf8(), writable: True })?
	changed = SpecFiles.change(start, { name: "note.txt", text: "edit" })?
	request = { entry: 1, name: "note.txt", size: 3, modified: 1, overwrite: False, source: Bytes("ours".to_utf8()), active: False }
	refused = SpecFiles.replace(changed, request)
	allowed = SpecFiles.replace(changed, { ..request, overwrite: True })
	actual = {
		conflict: refused.reply,
		left: (SpecFiles.find_entry(refused.model, "note.txt")?).bytes,
		written: (SpecFiles.find_entry(allowed.model, "note.txt")?).bytes,
	}
	actual == { conflict: Result({ tag: 3, payload: [] }), left: "edit".to_utf8(), written: "ours".to_utf8() }
}

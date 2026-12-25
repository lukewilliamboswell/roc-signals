import engine.Engine
import engine.EngineHost
import engine.WireCodec
import FileCapabilities
import FileType
import Web
import WebServiceWire

## Web file handles and their request/answer boundary. The app's Engine
## aliases expose only the types and methods of File and SaveTarget.
FileInternal := [].{

	## An immutable snapshot of a file given to the app, or a range of it.
	## A snapshot carries its name, media type and size. Its bytes stay
	## outside the page until a read asks for them. Keep it as long as it
	## is needed: its handle is released with its last reference.
	##
	## A file opened for writing can give the app a SaveTarget. A drop,
	## a read-only open, a file range and a file sent to a worker all
	## permit reading without carrying authority to write the entry.
	File :: { blob : EngineHost.HostHandle, name : Str, mime : Str, size : U64, start : U64, len : U64, reach : Reach, target : Target }.{

		## The file's name as the browser reports it, without a directory.
		name : File -> Str
		name = |file| file.name

		## The browser's media type, or `""` when it has none.
		mime : File -> Str
		mime = |file| file.mime

		## How many bytes this snapshot or range holds.
		size : File -> U64
		size = |file| file.len

		## The byte range relative to this file. An outside range answers
		## `Err(OutsideFile)`. A range always drops the write authority.
		slice : File, { start : U64, len : U64 } -> Try(File, [OutsideFile])
		slice = |file, { start, len }|
			if start > file.len or len > file.len - start {
				Err(OutsideFile)
			} else {
				Ok({ ..file, start: file.start + start, len, target: ReadOnly })
			}

		## Cover the file with consecutive read spans of at most `chunk`
		## bytes. A zero chunk answers `Err(ZeroChunk)`.
		spans : File, U64 -> Try(List({ start : U64, len : U64 }), [ZeroChunk])
		spans = |file, chunk| {
			if chunk == 0 {
				return Err(ZeroChunk)
			}
			var $spans = []
			var $at = 0
			while $at < file.len {
				len = (file.len - $at).min(chunk)
				$spans = $spans.append({ start: $at, len })
				$at = $at + len
			}
			Ok($spans)
		}

		## The target for replacing this snapshot's entry. Handle
		## `Err(ReadOnly)` when the browser did not grant write access.
		save_target : File -> Try(SaveTarget, [ReadOnly])
		save_target = |file| match file.target {
			Writable(target) => Ok(target)
			ReadOnly => Err(ReadOnly)
		}

		## Drop this snapshot's write authority while keeping its bytes
		## available to read. Keep this value when saving is unnecessary.
		read_only : File -> File
		read_only = |file| { ..file, target: ReadOnly }

		## Equal snapshots share the same file handle, range, name and
		## write authority. Dropping the target is a change in the value.
		is_eq : File, File -> Bool
		is_eq = |a, b| a.start == b.start and a.len == b.len and a.name == b.name and a.blob.is_eq(b.blob) and a.target == b.target

		## The snapshot's name and size in diagnostic output.
		to_inspect : File -> Str
		to_inspect = |file| "File(${Str.inspect(file.name)}, ${file.len.to_str()} bytes)"

		## Choose files, optionally requesting write access. Without the
		## native browser picker all choices are read-only. The request
		## must issue during transient user activation, usually a click.
		## A user who declines write access still supplies their chosen
		## file for reading. Handle `Canceled` as a successful chooser
		## outcome. If all files cannot fit in the instance's handles,
		## the result is `TooLarge` and supplies none.
		open : OpenProps -> Engine.Ask(OpenResult, OpenError)
		open = |OpenProps.({ accept, multiple, access })| EngineHost.service_ask(
			{
				kind: FileInternal.open_kind,
				payload: put_types([flag(multiple), flag(access == ReadWrite)], accept),
				handles: [],
				policy: picker_policy,
				local_refusal: None,
			},
			open_answer,
		)

		## How the open dialog filters files, whether it permits more than
		## one choice, and whether to ask for permission to write a choice.
		OpenProps := { accept : List(FileType) ?? [], multiple : Bool ?? False, access : [Read, ReadWrite] ?? Read }

		## A completed open dialog, with the chosen file snapshots or a
		## dismissal that left the document untouched.
		OpenResult : [Opened(List(File)), Canceled]

		## Why a picker could not supply the selected files. TooLarge's
		## counts are the number selected and the number the instance
		## could take. A refused request never opened a picker.
		OpenError : [Denied(DeniedReason), TooLarge({ count : U64, limit : U64 }), Unavailable(Str), Refused]

		## Write content to a file the user chooses. Start this from a
		## click so the browser can open its picker. A browser without a
		## write-capable picker hands the content to its download manager
		## and answers `Downloaded`. A browser that supplies a fresh
		## writable snapshot answers `Saved(file)`. A dismissal answers
		## `Canceled`. Keep and handle the result: an uncertain failure
		## may have committed. A save cannot run in a superseding site.
		save_as : Contents, SaveAsProps -> Engine.Ask(SaveAsResult, SaveAsError)
		save_as = |contents, SaveAsProps.({ name: proposed, accept })| {
			encoded = if is_leaf_name(proposed) {
				put_contents(put_types(put_text([], proposed), accept), contents)
			} else {
				# A local refusal keeps invalid data out of the command buffer.
				# The site's service check faults before a result can be routed.
				{ payload: invalid_save_name, handles: [], local_refusal: Refused([]) }
			}
			EngineHost.service_ask(
				{
					kind: FileInternal.save_as_kind,
					payload: encoded.payload,
					handles: encoded.handles,
					policy: picker_policy,
					local_refusal: encoded.local_refusal,
				},
				save_as_answer,
			)
		}

		## A save's suggested leaf name and the file types it offers.
		## A name must use 1–255 UTF-8 bytes and contain no NUL or
		## directory separator. Neither "." nor ".." is a leaf name.
		SaveAsProps := { name : Str, accept : List(FileType) ?? [] }

		## The save dialog's outcome. Downloaded means the platform
		## handed the content to the download manager. Saved holds the
		## new snapshot and its write authority.
		SaveAsResult : [Saved(File), Downloaded, Canceled]

		## The same write failures as a replace. TooLarge carries the
		## byte count and the relevant deployment limit.
		SaveAsError : WriteError

		## Bytes inline in the page, or a file or range whose bytes the
		## platform copies by handle. Inline saves are for small data.
		## Use Copy for large content, including files built by a worker.
		Contents : [Bytes(List(U8)), Copy(File)]

		## Download this file or range under its own name or an explicit
		## name. Call from a click when the browser needs a gesture.
		## The command is complete when handed off: it has no answer.
		download : File, DownloadProps -> Engine.Command
		download = |file, DownloadProps.({ name: choice })| {
			chosen = match choice {
				Same => file.name
				Named(text) => text
			}
			EngineHost.service_command({
				kind: FileInternal.download_kind,
				payload: put_text(put_range([], file), chosen),
				handles: [file.blob],
			})
		}

		## Use the snapshot's name, or give the download a new leaf name.
		DownloadProps := { name : [Same, Named(Str)] ?? Same }

		## Read this file's bytes into the page, under the request and
		## deployment limits. A snapshot the browser cannot read answers
		## `Unreadable`. Disposal cancels the request.
		read_bytes : File, ReadProps -> Engine.Ask(List(U8), FileError)
		read_bytes = |file, ReadProps.({ max_bytes })| ask_file(
			file,
			{
				kind: 11,
				payload: put_u64(put_range([1], file), max_bytes),
				read: file_answer(16, |bytes| Ok(bytes)),
			},
		)

		## As `read_bytes`, interpreting the file as UTF-8. An invalid
		## sequence answers `InvalidUtf8`. A byte-order mark is kept.
		read_utf8 : File, ReadProps -> Engine.Ask(Str, FileError)
		read_utf8 = |file, ReadProps.({ max_bytes })| ask_file(
			file,
			{
				kind: 11,
				payload: put_u64(put_range([2], file), max_bytes),
				read: file_answer(17, |bytes| Str.from_utf8(bytes).map_err(|_| InvalidUtf8)),
			},
		)

		## Ask the browser for a 32-byte SHA-256 digest under the page's
		## maxFileBytes limit. It reads the file outside the page heap.
		## A browser without WebCrypto answers `Unavailable`.
		sha256 : File -> Engine.Ask(List(U8), FileError)
		sha256 = |file| ask_file(
			file,
			{
				kind: 13,
				payload: put_range([1], file),
				read: file_answer(18, |bytes| if (bytes.len() == 32) Ok(bytes) else bad_answer("SHA-256 needs 32 bytes")),
			},
		)

		## An object URL for this file or range. Keep the file while the
		## URL is shown: it expires when the browser releases the file's
		## handle. Up to 16 object URLs can belong to one file handle.
		object_url : File -> Engine.Ask(Str, FileError)
		object_url = |file| ask_file(
			file,
			{
				kind: 14,
				payload: put_range([], file),
				read: file_answer(19, |bytes| Ok(Str.from_utf8(bytes) ?? bad_answer("an object URL must be UTF-8"))),
			},
		)

		## Send this file or range as the request body. The browser reads
		## it by handle and streams it without bringing it into the page.
		## The request survives its site's disposal, like HTTP.
		upload : File, UploadProps -> Engine.Ask(WebServiceWire.Response, WebServiceWire.HttpFailure)
		upload = |file, UploadProps.({ method, url, headers, timeout, credentials, max_bytes })| {
			head = WebServiceWire.request_head({ method: method.text(), url, headers })
			payload = put_u64(WebServiceWire.request_policy(put_range(head, file), { timeout, cache: Default, credentials }), max_bytes)
			EngineHost.service_ask(
				{
					kind: 12,
					payload,
					handles: [file.blob],
					policy: transfer_policy,
					local_refusal: None,
				},
				WebServiceWire.http_answer,
			)
		}

		## Fetch a file without bringing its body into the page. Any
		## HTTP status can answer with a file. TooLarge means the body
		## exceeded maxFileBytes or the instance could not hold it.
		fetch : FetchProps -> Engine.Ask(Fetched, FetchFailure)
		fetch = |FetchProps.({ method, url, headers, timeout, cache, credentials })| {
			head = WebServiceWire.request_head({ method: method.text(), url, headers })
			payload = WebServiceWire.request_policy(head, { timeout, cache, credentials })
			EngineHost.service_ask(
				{
					kind: 15,
					payload,
					handles: [],
					policy: transfer_policy,
					local_refusal: None,
				},
				fetch_answer,
			)
		}

		## Read a checked range of this file in a worker job. Output
		## bytes belong to the job. The range must lie within the file
		## or range, and a stale file answers `Unreadable`.
		read! : File, { start : U64, len : U64 } => Try(List(U8), [Unreadable, OutsideFile])
		read! = |file, { start, len }|
			if start > file.len or len > file.len - start {
				Err(OutsideFile)
			} else {
				read_within!(file, start, len)
			}

		## In a worker job, read the whole file or its range as bytes.
		## For large files use read! in spans to bound working memory.
		contents! : File => Try(List(U8), [Unreadable])
		contents! = |file| read_within!(file, 0, file.len)

		## In a worker job, read and decode the file's bytes as UTF-8.
		## Invalid bytes answer InvalidUtf8. A byte-order mark is kept.
		contents_utf8! : File => Try(Str, [Unreadable, InvalidUtf8])
		contents_utf8! = |file| {
			bytes = File.contents!(file)?
			Str.from_utf8(bytes).map_err(|_| InvalidUtf8)
		}

		## Carry a file by its read handle. The wire metadata names the
		## original file and the accepted range. Only its read handle crosses.
		encoder_for : encoding -> (File, state -> Try(state, err))
			where [encoding.encode_handle : encoding, { attachment : WireCodec.Attachment(Scope), metadata : List(WireCodec.Field) }, state -> Try(state, err)]
		encoder_for = |encoding| {
			Encoding : encoding
			|file, encoder_state| {
				attachment = FileInternal.wire_attachment(file)
				Encoding.encode_handle(encoding, { attachment, metadata: [Text(file.name), Text(file.mime), Number(file.size), Number(file.start), Number(file.len)] }, encoder_state)
			}
		}

		## Decode the original file's metadata and validate its exact range.
		## A worker's host effects come from the receiving attachment scope.
		parser_for : encoding -> (state -> Try({ value : File, rest : state }, err))
			where [encoding.parse_handle : encoding, { fields : List(WireCodec.FieldKind), state : state } -> Try({ value : { attachment : WireCodec.Attachment(Scope), metadata : List(WireCodec.Field) }, rest : state }, err), encoding.invalid_value : encoding, state -> err]
		parser_for = |encoding| {
			Encoding : encoding
			|parser_state| {
				{ value: { attachment, metadata }, rest } = Encoding.parse_handle(encoding, { fields: [Text, Text, Number, Number, Number], state: parser_state })?
				match metadata {
					[Text(filename), Text(media_type), Number(total), Number(start), Number(len)] => {
						file = FileInternal.placed_file(FileInternal.attachment_file(attachment), { name: filename, mime: media_type, size: total, start, len }) ? |_| Encoding.invalid_value(encoding, rest)
						Ok({ value: file, rest })
					}
					_ => Err(Encoding.invalid_value(encoding, rest))
				}
			}
		}

	}

	## The write authority for one named file entry and the base snapshot
	## it expects to replace. Keep a newly saved target to move the base
	## forward after a successful replacement. It keeps no file bytes.
	SaveTarget :: { handle : EngineHost.HostHandle, name : Str, entry : U64, size : U64, modified : I64 }.{

		## The entry's leaf display name.
		name : SaveTarget -> Str
		name = |target| target.name

		## Whether the targets were obtained for the same entry. An
		## external replacement can change the base without changing it.
		same_entry : SaveTarget, SaveTarget -> Bool
		same_entry = |a, b| a.entry == b.entry

		## Whether the targets refer to the same entry and conflict base.
		## In the browser the base uses size and modification time.
		is_eq : SaveTarget, SaveTarget -> Bool
		is_eq = |a, b| a.entry == b.entry and a.size == b.size and a.modified == b.modified

		## The entry's leaf name in diagnostic output.
		to_inspect : SaveTarget -> Str
		to_inspect = |target| "SaveTarget(${Str.inspect(target.name)})"

		## Replace the entry with inline bytes or a file's contents.
		## By default a changed base yields Changed. An app may opt in
		## to replacing even after a change. The browser compares size
		## and modification time before its write, with no guarantee of
		## atomic conflict detection. The answer supplies a new snapshot.
		## Handle Uncertain without automatically retrying.
		##
		## A grant permits an asynchronous save without user activation.
		## A permission prompt needs activation. Only one write per entry
		## can be in flight. This request cannot be superseded or used
		## with keep_current: always handle its answer.
		replace : SaveTarget, File.Contents, ReplaceProps -> Engine.Ask(File, ReplaceError)
		replace = |target, contents, ReplaceProps.({ on_conflict })| {
			prefix = put_u64(put_u64(put_u64([flag(on_conflict == Overwrite)], target.entry), target.size), target.modified.to_u64_wrap())
			encoded = put_contents(prefix, contents)
			EngineHost.service_ask(
				{
					kind: FileInternal.replace_kind,
					payload: encoded.payload,
					handles: [target.handle].concat(encoded.handles),
					policy: { ..picker_policy, exclusive: target.entry },
					local_refusal: encoded.local_refusal,
				},
				|outcome| replace_answer(target, outcome),
			)
		}

		## Refuse a changed entry by default. Choose Overwrite only
		## when the app intends to replace a different base.
		ReplaceProps := { on_conflict : [Refuse, Overwrite] ?? Refuse }

		## Why an in-place replacement failed. Changed, Busy and
		## Unreadable leave the destination untouched. Uncertain means
		## refreshing the file is necessary to discover what committed.
		ReplaceError : WriteError
	}

	## A file a task's job is writing (`Files.build!`): private to the job,
	## which appends to it and then finishes it into an immutable [File]. It
	## cannot be sent anywhere: only the file it finishes into can be in an
	## answer. The builder's parts go when the job ends, whether or not it
	## finished, and a builder used after the call that opened it has ended
	## is a contract error.
	Builder :: { handle : Box(U64), name : Str, mime : Str, effects : JobEffects }.{

		## Append a copy of `bytes`. `TooLarge` when the bytes this job has
		## appended to its builders would exceed the `maxOutputBytes` mount
		## option (256 MiB by default): nothing is appended, and the job
		## decides what to do. Appending to a builder after `finish!` is a
		## contract error.
		append! : Builder, List(U8) => Try({}, [TooLarge])
		append! = |b, bytes| match (b.effects.append!)(Box.unbox(b.handle), bytes) {
			0 => Ok({})
			1 => Err(TooLarge)
			status => builder_refused(b, "append!", status)
		}

		## Append a file the job holds, or a range of one, by reference: the
		## bytes are not copied and do not count against `maxOutputBytes`.
		## Appending to a builder after `finish!` is a contract error.
		append_file! : Builder, File => {}
		append_file! = |b, f| {
			{ start, len, blob, .. } = f
			token = blob.token()
			match (b.effects.append_file!)(Box.unbox(b.handle), token, start, len) {
				0 => {}
				status => builder_refused(b, "append_file!", status)
			}
		}

		## Finish the builder into an immutable file holding everything
		## appended, in order. Finishing twice is a contract error.
		finish! : Builder => File
		finish! = |b| {
			handle = (b.effects.mint!)()
			token = Box.unbox(handle)
			match (b.effects.finish!)(Box.unbox(b.handle), token) {
				0 => {}
				status => builder_refused(b, "finish!", status)
			}
			size = (b.effects.size!)(token)
			{ blob: EngineHost.handle_from_box(handle), name: b.name, mime: b.mime, size, start: 0, len: size, reach: InJob(b.effects), target: ReadOnly }
		}
	}

	## How a task's [Builder] starts: the new file's `name`, its media
	## `mime` type (`Auto`: the type of the file it starts from, or none),
	## and what it starts with: nothing (`Empty`), or the bytes of a file
	## the job holds (`From(file)`), by reference, without copying them.
	BuildProps := { name : Str, mime : [Auto, Mime(Str)] ?? Auto, start_from : [Empty, From(File)] ?? Empty }

	## Open a builder with the job's
	## hosted effects, which the builder and the file it finishes carry.
	## `build!` has no file to carry the effects to it, so it is the one
	## effect a task reaches through a platform-only module.
	open_builder! : JobEffects, BuildProps => Builder
	open_builder! = |effects, props| {
		{ name: called, mime: wanted, start_from } = props
		type = match (wanted, start_from) {
			(Mime(m), _) => m
			(Auto, From(source)) => source.mime
			(Auto, Empty) => ""
		}
		handle = (effects.mint!)()
		token = Box.unbox(handle)
		status = match start_from {
			Empty => (effects.open!)(token, called.to_utf8(), type.to_utf8(), 0, 0, 0)
			From(source) => {
				{ start, len, blob, .. } = source
				from = blob.token()
				(effects.open!)(token, called.to_utf8(), type.to_utf8(), from, start, len)
			}
		}
		if status != 0 {
			crash "internal: the host could not open a builder (status ${status.to_str()})"
		}
		{ handle, name: called, mime: type, effects }
	}

	## PermissionDenied means the browser did not grant write access.
	## NoActivation means the request needs a user gesture.
	DeniedReason : [PermissionDenied, NoActivation]

	## CommitUnknown means closing the write failed after it could have
	## committed. SnapshotUnavailable means the write committed but the
	## platform could not deliver its new snapshot.
	UncertainReason : [CommitUnknown, SnapshotUnavailable]

	## The failures common to saving and replacing an entry.
	WriteError : [Changed, Busy, Denied(DeniedReason), TooLarge({ bytes : U64, limit : U64 }), Unavailable(Str), Uncertain(UncertainReason), Unreadable, Refused]

	## File operation errors, taken as values by the app or worker task.
	FileError : [Unreadable, TooLarge, InvalidUtf8, Unavailable, Refused, OutsideFile]

	## Network options for a file upload. The method must permit a body.
	## `max_bytes` caps the accepted response body (8 MiB by default, further
	## capped by the mount's `maxFileBytes`).
	UploadProps := {
		url : Str,
		method : Web.UploadMethod ?? "POST",
		headers : List((Str, Str)) ?? [],
		timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
		credentials : WebServiceWire.Credentials ?? SameOrigin,
		max_bytes : U64 ?? 8388608,
	}

	## Network options for fetching a file. A finite timeout must be
	## positive and is capped to ten minutes.
	FetchProps := {
		url : Str,
		method : Web.Method ?? "GET",
		headers : List((Str, Str)) ?? [],
		timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
		cache : WebServiceWire.Cache ?? Default,
		credentials : WebServiceWire.Credentials ?? SameOrigin,
	}

	## The response status and headers, with the response body as a file.
	Fetched : { status : U16, headers : List((Str, Str)), body : File }

	## A fetch's failure to supply a file, independent of HTTP status.
	FetchFailure : [Network(Str), Timeout, TooLarge, Refused]

	## A fetch whose response was accepted only for a successful HTTP status.
	FetchError : [Network(Str), Timeout, Status(U16), TooLarge, Refused]

	## Caps the bytes a page read accepts, independent of the mount limit.
	ReadProps := { max_bytes : U64 ?? 8388608 }

	## Files received by a change, drop or paste, plus the number that
	## could not fit in the instance's handle heap.
	Received : { files : List(File), refused : U64 }

	## Listen for the read-only files arriving at an app's input element.
	on_files : [Change, Drop, Paste], Engine.HandlerOf(ctx, Received) -> Engine.Attr(ctx)
	on_files = |event, handler| {
		name : Web.EventType
		name = match event {
			Change => "change"
			Drop => "drop"
			Paste => "paste"
		}
		EngineHost.on_handles({ event: name, kind: FileInternal.event_kind, policy: { prevent: False, stop: False }, decode: decode_files }, handler)
	}

	## The hosted operations a worker's files and builders carry by value.
	JobEffects : {
		read! : U64, U64, U64 => List(U8),
		size! : U64 => U64,
		mint! : () => Box(U64),
		open! : U64, List(U8), List(U8), U64, U64, U64 => U8,
		append! : U64, List(U8) => U8,
		append_file! : U64, U64, U64, U64 => U8,
		finish! : U64, U64 => U8,
	}

	## The Web attachment scope preserves the local authority and metadata
	## supplied by a file's receiving instance.
	Scope :: ScopeData

	## Metadata a wire attachment carries separately from its instance-local Blob handle.
	ScopeData : { name : Str, mime : Str, size : U64, start : U64, len : U64, reach : Reach }

	## A scope of no file, which tells the codec the type of a scope.
	no_scope : Scope
	no_scope = Scope.({ name: "", mime: "", size: 0, start: 0, len: 0, reach: OnPage })

	## Only a read-only file is reconstructed from an attachment.
	attachment_file : WireCodec.Attachment(Scope) -> File
	attachment_file = |attachment| {
		{ handle, scope: Scope.({ name, mime, size, start, len, reach }) } = WireCodec.attachment_data(attachment)
		File.{ blob: handle, name, mime, size, start, len, reach, target: ReadOnly }
	}

	## Send the Blob handle and metadata without its write target.
	wire_attachment : File -> WireCodec.Attachment(Scope)
	wire_attachment = |file| WireCodec.hold_attachment({
		handle: file.blob,
		scope: Scope.({ name: file.name, mime: file.mime, size: file.size, start: file.start, len: file.len, reach: file.reach }),
	})

	## Take a read-only Blob staged by the page host with checked metadata.
	blob_snapshot : EngineHost.HostHandle, { name : Str, mime : Str, size : U64 } -> File
	blob_snapshot = |blob, { name, mime, size }|
		File.{ blob, name, mime, size, start: 0, len: size, reach: OnPage, target: ReadOnly }

	## Attach the job's effects to boxes minted in the worker instance.
	job_files : List(Box(U64)), JobEffects -> List(File)
	job_files = |handles, effects| handles.map(|handle| { ..FileInternal.held_file(handle), reach: InJob(effects) })

	## An instance's freshly minted Blob. The decoder supplies metadata.
	held_file : Box(U64) -> File
	held_file = |handle| { blob: EngineHost.handle_from_box(handle), name: "", mime: "", size: 0, start: 0, len: 0, reach: OnPage, target: ReadOnly }

	## Fill a receiving Blob with the metadata decoded from a payload.
	placed_file : File, { name : Str, mime : Str, size : U64, start : U64, len : U64 } -> Try(File, [Malformed])
	placed_file = |source, { name, mime, size, start, len }|
		if FileInternal.handle_kind(source.blob) != 1 or start > size or len > size - start {
			Err(Malformed)
		} else {
			Ok({ ..source, name, mime, size, start, len, target: ReadOnly })
		}

	## The file facts the worker and port protocols carry with each Blob.
	file_parts : File -> { name : Str, mime : Str, size : U64, start : U64, len : U64 }
	file_parts = |file| { name: file.name, mime: file.mime, size: file.size, start: file.start, len: file.len }

	## Resolve the handle and its range for a Web service's request.
	file_ref : File -> { token : U64, start : U64, len : U64 }
	file_ref = |file| { token: file.blob.token(), start: file.start, len: file.len }

	## Transfer only a file's Blob to its worker instance.
	blob_handle : File -> EngineHost.HostHandle
	blob_handle = |file| file.blob

	## Worker answers carry the ordinary file metadata and ordered Blob
	## handles, then exactly the task's encoded answer.
	decode_worker_answer : List(U8), List(EngineHost.HostHandle) -> Try({ output : List(U8), files : List(File) }, Str)
	decode_worker_answer = |bytes, handles| {
		count = get_u32({ bytes, offset: 0 })?
		if count.value.to_u64() != handles.len() or handles.len() > 16 {
			return Err("worker answer's file count does not match its handles")
		}
		var $rest = count.rest
		var $files = []
		for blob in handles {
			decoded = decode_legacy_snapshot($rest, blob)?
			$rest = decoded.rest
			$files = $files.append(decoded.file)
		}
		Ok({ output: bytes.drop_first($rest.offset), files: $files })
	}

	## Decode the snapshot record shared by open/save and Web handoffs.
	## Handoffs mint each writable target alongside its snapshot.
	decode_snapshots : List(U8), List(EngineHost.HostHandle) -> Try(List(File), Str)
	decode_snapshots = |bytes, handles| read_snapshots(bytes, handles, Minted)

	## Read the next counted snapshots from a Web launch record. The
	## caller validates any record footer and remaining handles.
	take_snapshots : { count : U64, bytes : List(U8), handles : List(EngineHost.HostHandle) } -> Try({ files : List(File), bytes : List(U8), handles : List(EngineHost.HostHandle) }, Str)
	take_snapshots = |{ count, bytes, handles }| {
		decoded = read_snapshot_prefix({ count, cursor: { bytes, offset: 0 }, handles, mode: Minted })?
		Ok({ files: decoded.files, bytes: bytes.drop_first(decoded.rest.offset), handles: handles.drop_first(decoded.used) })
	}

	## Service kinds for the native and browser consumers.
	## Listener payload kind for files delivered by a DOM event.
	event_kind : U8
	event_kind = 2

	## Request kind for opening one file or a selection through a picker.
	open_kind : U16
	open_kind = 60

	## Request kind for replacing an existing entry through its save target.
	replace_kind : U16
	replace_kind = 61

	## Request kind for writing through a picker or its download fallback.
	save_as_kind : U16
	save_as_kind = 62

	## Command kind for downloading a Blob or range without an answer.
	download_kind : U16
	download_kind = 63

	## A writable request's content, as the native executor receives it.
	ContentsRequest : [Inline(List(U8)), ByCopy({ start : U64, len : U64 })]

	## Decode the command record before a native spec acts on a file.
	## The browser executor has its own command decoder.
	Request : [
		Open({ multiple : Bool, writable : Bool, accept : List(FileType) }),
		Replace({ overwrite : Bool, entry : U64, size : U64, modified : I64, contents : ContentsRequest }),
		SaveAs({ name : Str, accept : List(FileType), contents : ContentsRequest }),
		Download({ name : Str, start : U64, len : U64 }),
	]

	## Read file operands and check how many handles accompany the request.
	decode_request : { kind : U16, payload : List(U8), handles : U64 } -> Try(Request, Str)
	decode_request = |{ kind, payload, handles }| read_request({ kind, payload, handles: Counted(handles) })

	## Diagnose an invalid computed save name with the issuing site's path.
	## The invalid marker is never a browser request.
	check_service : U16, List(U8) -> Try({}, Str)
	check_service = |kind, payload|
		if (kind == FileInternal.save_as_kind and payload == invalid_save_name) Err(leaf_name_error) else Ok({})

	## Check a mount's deployment limit on inline save bytes before the
	## engine publishes the request. The slice can share the encoded
	## request while checking its length. Bytes are copied to no command.
	inline_budget : U64, { kind : U16, payload : List(U8) } -> [None, Refused(List(U8))]
	inline_budget = |limit, { kind, payload }| {
		if kind != FileInternal.save_as_kind and kind != FileInternal.replace_kind {
			return None
		}
		size = match read_request({ kind, payload, handles: Uncounted }) {
			Ok(SaveAs({ contents: Inline(bytes), .. })) | Ok(Replace({ contents: Inline(bytes), .. })) => bytes.len()
			Ok(_) => return None
			Err(reason) => crash "contract: ${reason}"
		}
		if (size > limit) Refused(put_u64(put_u64([], size), limit)) else None
	}

	## Decode a handle's Web heap kind (bits 16–23). The host alone
	## validates token generation and slot. An invalid result kind is a
	## Web contract error, never a resource's typed failure.
	handle_kind : EngineHost.HostHandle -> U8
	handle_kind = |handle| handle.token().shr_zf_wrap(16).to_u8_wrap()
}

read_request : { kind : U16, payload : List(U8), handles : [Counted(U64), Uncounted] } -> Try(FileInternal.Request, Str)
read_request = |{ kind, payload, handles }| {
	start = { bytes: payload, offset: 0 }
	if kind == FileInternal.open_kind {
		more = get_flag(start)?
		write = get_flag(more.rest)?
		types = get_types(write.rest)?
		finish(types.rest)?
		if !handle_count_is(handles, 0) {
			return Err("a file picker does not take handles")
		}
		return Ok(Open({ multiple: more.value, writable: write.value, accept: types.value }))
	}
	if kind == FileInternal.replace_kind {
		conflict = get_flag(start)?
		entry = get_u64(conflict.rest)?
		size = get_u64(entry.rest)?
		modified = get_u64(size.rest)?
		contents = get_contents(modified.rest)?
		if entry.value == 0 or !handle_count_is(handles, count_copy(contents) + 1) {
			return Err("replace requires an entry and ordered target and source handles")
		}
		return Ok(Replace({ overwrite: conflict.value, entry: entry.value, size: size.value, modified: modified.value.to_i64_wrap(), contents }))
	}
	if kind == FileInternal.save_as_kind {
		name = get_text(start)?
		if !is_leaf_name(name.value) {
			return Err(leaf_name_error)
		}
		types = get_types(name.rest)?
		contents = get_contents(types.rest)?
		if !handle_count_is(handles, count_copy(contents)) {
			return Err("save-as takes a handle only with a copied source")
		}
		return Ok(SaveAs({ name: name.value, accept: types.value, contents }))
	}
	if kind == FileInternal.download_kind {
		from = get_u64(start)?
		len = get_u64(from.rest)?
		name = get_text(len.rest)?
		finish(name.rest)?
		if !handle_count_is(handles, 1) {
			return Err("download takes exactly one file handle")
		}
		return Ok(Download({ name: name.value, start: from.value, len: len.value }))
	}
	Err("unknown file service kind")
}

handle_count_is : [Counted(U64), Uncounted], U64 -> Bool
handle_count_is = |actual, expected| match actual {
	Counted(count) => count == expected
	Uncounted => True
}

Target : [ReadOnly, Writable(SaveTarget)]

Reach : [OnPage, InJob(JobEffects)]

picker_policy : EngineHost.ServicePolicy
picker_policy = { dispose: Keep, supersede: Forbid, keep_current: Forbid, delivery: OneShot, exclusive: 0 }

transfer_policy : EngineHost.ServicePolicy
transfer_policy = { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShotWithProgress, exclusive: 0 }

ask_file : File, { kind : U16, payload : List(U8), read : EngineHost.ServiceOutcome -> Try(value, FileError) } -> Engine.Ask(value, FileError)
ask_file = |file, { kind, payload, read }| EngineHost.service_ask(
	{
		kind,
		payload,
		handles: [file.blob],
		policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
		local_refusal: None,
	},
	read,
)

## All integers are little-endian. Cursors are validated before taking a
## list slice. A malformed service record never becomes an app's value.
Cursor : { bytes : List(U8), offset : U64 }

put_u32 : List(U8), U32 -> List(U8)
put_u32 = |out, value| out.concat([
	value.to_u8_wrap(),
	value.shr_zf_wrap(8).to_u8_wrap(),
	value.shr_zf_wrap(16).to_u8_wrap(),
	value.shr_zf_wrap(24).to_u8_wrap(),
])

put_u64 : List(U8), U64 -> List(U8)
put_u64 = |out, value| put_u32(put_u32(out, value.to_u32_wrap()), value.shr_zf_wrap(32).to_u32_wrap())

put_text : List(U8), Str -> List(U8)
put_text = |out, text| {
	bytes = text.to_utf8()
	put_u32(out, bytes.len().to_u32_wrap()).concat(bytes)
}

put_range : List(U8), File -> List(U8)
put_range = |out, file| put_u64(put_u64(out, file.start), file.len)

put_types : List(U8), List(FileType) -> List(U8)
put_types = |out, kinds| kinds.fold(
	put_u32(out, kinds.len().to_u32_wrap()),
	|bytes, kind| {
		extensions = kind.extensions()
		extensions.fold(put_u32(put_text(put_text(bytes, kind.label()), kind.mime()), extensions.len().to_u32_wrap()), put_text)
	},
)

flag : Bool -> U8
flag = |value| if (value) 1 else 0

## The structural byte ceiling is checked before even building an encoded
## request. A lower mount ceiling is a platform admission budget.
put_contents : List(U8), File.Contents -> { payload : List(U8), handles : List(EngineHost.HostHandle), local_refusal : [None, Refused(List(U8))] }
put_contents = |prefix, contents| match contents {
	Bytes(bytes) if bytes.len() > FileCapabilities.maximum => {
		measure = put_u64(put_u64([], bytes.len()), FileCapabilities.maximum)
		{ payload: [], handles: [], local_refusal: Refused(measure) }
	}
	Bytes(bytes) => { payload: prefix.append(0).concat(bytes), handles: [], local_refusal: None }
	Copy(file) => { payload: put_range(prefix.append(1), file), handles: [file.blob], local_refusal: None }
}

is_leaf_name : Str -> Bool
is_leaf_name = |name| !name.is_empty() and name.count_utf8_bytes() <= 255 and name != "." and name != ".." and name.to_utf8().all(|byte| byte != 0 and byte != '/' and byte != '\\')

invalid_save_name : List(U8)
invalid_save_name = [0]

leaf_name_error : Str
leaf_name_error = "File.save_as name must be a nonempty leaf name of at most 255 UTF-8 bytes"

take : Cursor, U64 -> Try({ part : List(U8), rest : Cursor }, Str)
take = |cursor, count| {
	if cursor.offset > cursor.bytes.len() or count > cursor.bytes.len() - cursor.offset {
		return Err("truncated file record")
	}
	Ok({
		part: cursor.bytes.sublist({ start: cursor.offset, len: count }),
		rest: { ..cursor, offset: cursor.offset + count },
	})
}

get_byte : Cursor -> Try({ value : U8, rest : Cursor }, Str)
get_byte = |cursor| {
	value = cursor.bytes.get(cursor.offset) ? |_| "truncated file record"
	Ok({ value, rest: { ..cursor, offset: cursor.offset + 1 } })
}

get_u32 : Cursor -> Try({ value : U32, rest : Cursor }, Str)
get_u32 = |cursor| match cursor.bytes.drop_first(cursor.offset) {
	[a, b, c, d, ..] => {
		value = a.to_u32() + b.to_u32().shl_wrap(8) + c.to_u32().shl_wrap(16) + d.to_u32().shl_wrap(24)
		Ok({ value, rest: { ..cursor, offset: cursor.offset + 4 } })
	}
	_ => Err("truncated file record")
}

get_u64 : Cursor -> Try({ value : U64, rest : Cursor }, Str)
get_u64 = |cursor| {
	low = get_u32(cursor)?
	high = get_u32(low.rest)?
	Ok({ value: low.value.to_u64() + high.value.to_u64().shl_wrap(32), rest: high.rest })
}

get_text : Cursor -> Try({ value : Str, rest : Cursor }, Str)
get_text = |cursor| {
	length = get_u32(cursor)?
	piece = take(length.rest, length.value.to_u64())?
	value = Str.from_utf8(piece.part) ? |_| "a file record contains invalid UTF-8"
	Ok({ value, rest: piece.rest })
}

get_flag : Cursor -> Try({ value : Bool, rest : Cursor }, Str)
get_flag = |cursor| {
	item = get_byte(cursor)?
	if (item.value <= 1) Ok({ value: item.value == 1, rest: item.rest }) else Err("file flag must be 0 or 1")
}

get_types : Cursor -> Try({ value : List(FileType), rest : Cursor }, Str)
get_types = |cursor| {
	count = get_u32(cursor)?
	var $rest = count.rest
	var $types = []
	for _ in (0.U32).until(count.value) {
		label = get_text($rest)?
		mime = get_text(label.rest)?
		suffixes = get_u32(mime.rest)?
		if suffixes.value == 0 or suffixes.value > 32 {
			return Err("a file descriptor must carry 1–32 extensions")
		}
		var $extensions = []
		$rest = suffixes.rest
		for _ in (0.U32).until(suffixes.value) {
			extension = get_text($rest)?
			$extensions = $extensions.append(extension.value)
			$rest = extension.rest
		}
		kind = FileType.make({ label: label.value, mime: mime.value, extensions: $extensions }) ? |InvalidFileType(reason)| reason
		$types = $types.append(kind)
	}
	Ok({ value: $types, rest: $rest })
}

get_contents : Cursor -> Try(FileInternal.ContentsRequest, Str)
get_contents = |cursor| {
	copy = get_flag(cursor)?
	if !copy.value {
		return Ok(Inline(cursor.bytes.drop_first(copy.rest.offset)))
	}
	start = get_u64(copy.rest)?
	len = get_u64(start.rest)?
	finish(len.rest)?
	Ok(ByCopy({ start: start.value, len: len.value }))
}

count_copy : FileInternal.ContentsRequest -> U64
count_copy = |request| match request {
	Inline(_) => 0
	ByCopy(_) => 1
}

finish : Cursor -> Try({}, Str)
finish = |cursor| if (cursor.offset == cursor.bytes.len()) Ok({}) else Err("trailing bytes in a file record")

consume_handle : List(EngineHost.HostHandle), { at : U64, kind : U8 } -> Try(EngineHost.HostHandle, Str)
consume_handle = |handles, { at, kind }| {
	handle = handles.get(at) ? |_| "missing file handle"
	if (FileInternal.handle_kind(handle) == kind) Ok(handle) else Err("wrong file handle kind")
}

decode_files : List(U8), List(EngineHost.HostHandle) -> Try(FileInternal.Received, Str)
decode_files = |bytes, handles| {
	count = get_u32({ bytes, offset: 0 })?
	refused = get_u32(count.rest)?
	if count.value.to_u64() != handles.len() {
		return Err("file event's count does not match its handles")
	}
	var $rest = refused.rest
	var $files = []
	for handle in handles {
		row = decode_legacy_snapshot($rest, handle)?
		$rest = row.rest
		$files = $files.append(row.file)
	}
	finish($rest)?
	Ok({ files: $files, refused: refused.value.to_u64() })
}

decode_legacy_snapshot : Cursor, EngineHost.HostHandle -> Try({ file : File, rest : Cursor }, Str)
decode_legacy_snapshot = |cursor, blob| {
	if FileInternal.handle_kind(blob) != 1 {
		return Err("a file snapshot needs a Blob handle")
	}
	size = get_u64(cursor)?
	name = get_text(size.rest)?
	mime = get_text(name.rest)?
	Ok({
		file: FileInternal.blob_snapshot(blob, { name: name.value, mime: mime.value, size: size.value }),
		rest: mime.rest,
	})
}

## The replace reader retains the exact target while the write is in flight.
## Its successful result stages one fresh Blob and must name that entry.
read_snapshots : List(U8), List(EngineHost.HostHandle), [Minted, Rebased(SaveTarget)] -> Try(List(File), Str)
read_snapshots = |bytes, handles, mode| {
	count = get_u32({ bytes, offset: 0 })?
	decoded = read_snapshot_prefix({ count: count.value.to_u64(), cursor: count.rest, handles, mode })?
	finish(decoded.rest)?
	if (decoded.used == handles.len()) Ok(decoded.files) else Err("unexpected extra file handles")
}

read_snapshot_prefix : { count : U64, cursor : Cursor, handles : List(EngineHost.HostHandle), mode : [Minted, Rebased(SaveTarget)] } -> Try({ files : List(File), rest : Cursor, used : U64 }, Str)
read_snapshot_prefix = |{ count, cursor, handles, mode }| {
	if count > handles.len() {
		return Err("each file snapshot needs a Blob handle")
	}
	var $rest = cursor

	var $next = 0.U64
	var $files = []
	for _ in (0.U64).until(count) {
		size = get_u64($rest)?
		name = get_text(size.rest)?
		mime = get_text(name.rest)?
		tag = get_byte(mime.rest)?
		blob = consume_handle(handles, { at: $next, kind: 1 })?
		$next = $next + 1
		$rest = tag.rest
		target = if tag.value == 0 and mode == Minted {
			ReadOnly
		} else {
			entry = get_u64($rest)?
			modified = get_u64(entry.rest)?
			if entry.value == 0 {
				return Err("a file target needs a nonzero entry id")
			}
			$rest = modified.rest
			handle = match (tag.value, mode) {
				(1, Minted) => {
					next = consume_handle(handles, { at: $next, kind: 4 })?
					$next = $next + 1
					next
				}
				(2, Rebased(base)) if base.entry == entry.value => base.handle
				_ => return Err("wrong file target mode or entry")
			}
			Writable({
				handle,
				name: name.value,
				entry: entry.value,
				size: size.value,
				modified: modified.value.to_i64_wrap(),
			})
		}
		$files = $files.append({
			blob,
			name: name.value,
			mime: mime.value,
			size: size.value,
			start: 0,
			len: size.value,
			reach: OnPage,
			target,
		})
	}
	Ok({ files: $files, rest: $rest, used: $next })
}

bad_answer : Str -> value
bad_answer = |reason| crash "contract: file service result: ${reason}"

size_answer : List(U8) -> { count : U64, limit : U64 }
size_answer = |bytes| {
	read = || {
		count = get_u64({ bytes, offset: 0 })?
		limit = get_u64(count.rest)?
		finish(limit.rest)?
		Ok({ count: count.value, limit: limit.value })
	}
	read() ?? bad_answer("a size failure needs an exact count and limit")
}

one_snapshot : { payload : List(U8), handles : List(EngineHost.HostHandle) }, [Minted, Rebased(SaveTarget)] -> File
one_snapshot = |{ payload, handles }, mode| match read_snapshots(payload, handles, mode) {
	Ok([snapshot]) if snapshot.target != ReadOnly => snapshot
	Ok(_) => bad_answer("a successful save needs one snapshot")
	Err(detail) => bad_answer(detail)
}

open_answer : EngineHost.ServiceOutcome -> Try(File.OpenResult, File.OpenError)
open_answer = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 0, payload, handles }) =>
		Ok(Opened(FileInternal.decode_snapshots(payload, handles) ?? bad_answer("invalid open snapshot record")))
	Answered({ tag: 1, payload: [], handles: [] }) => Ok(Canceled)
	Answered({ tag: 5, payload: [], handles: [] }) => Err(Denied(PermissionDenied))
	Answered({ tag: 6, payload: [], handles: [] }) => Err(Denied(NoActivation))
	Answered({ tag: 7, payload, handles: [] }) => Err(TooLarge(size_answer(payload)))
	Answered({ tag: 8, payload, handles: [] }) => Err(Unavailable(failure_detail(payload)))
	Answered({ tag: 12, payload: [], handles: [] }) => Err(Refused)
	_ => bad_answer("wrong outcome for File.open")
}

save_as_answer : EngineHost.ServiceOutcome -> Try(File.SaveAsResult, WriteError)
save_as_answer = |outcome| match outcome {
	Answered({ tag: 0, payload, handles }) => Ok(Saved(one_snapshot({ payload, handles }, Minted)))
	Answered({ tag: 1, payload: [], handles: [] }) => Ok(Canceled)
	Answered({ tag: 2, payload: [], handles: [] }) => Ok(Downloaded)
	_ => Err(write_failure(outcome))
}

replace_answer : SaveTarget, EngineHost.ServiceOutcome -> Try(File, WriteError)
replace_answer = |target, outcome| match outcome {
	Answered({ tag: 0, payload, handles }) => Ok(one_snapshot({ payload, handles }, Rebased(target)))
	_ => Err(write_failure(outcome))
}

write_failure : EngineHost.ServiceOutcome -> WriteError
write_failure = |outcome| match outcome {
	Refused => Refused
	Busy => Busy
	Answered({ tag: 3, payload: [], handles: [] }) => Changed
	Answered({ tag: 4, payload: [], handles: [] }) => Busy
	Answered({ tag: 5, payload: [], handles: [] }) => Denied(PermissionDenied)
	Answered({ tag: 6, payload: [], handles: [] }) => Denied(NoActivation)
	LocalRefused(payload) | Answered({ tag: 7, payload, handles: [] }) => {
		{ count, limit } = size_answer(payload)
		TooLarge({ bytes: count, limit })
	}
	Answered({ tag: 8, payload, handles: [] }) => Unavailable(failure_detail(payload))
	Answered({ tag: 9, payload: [], handles: [] }) => Uncertain(CommitUnknown)
	Answered({ tag: 10, payload: [], handles: [] }) => Uncertain(SnapshotUnavailable)
	Answered({ tag: 11, payload: [], handles: [] }) => Unreadable
	Answered({ tag: 12, payload: [], handles: [] }) => Refused
	_ => bad_answer("wrong outcome for a file write")
}

failure_detail : List(U8) -> Str
failure_detail = |payload| {
	parsed = get_text({ bytes: payload, offset: 0 }) ?? bad_answer("invalid failure detail")
	_ = finish(parsed.rest) ?? bad_answer("trailing failure detail bytes")
	parsed.value
}

file_answer : U16, (List(U8) -> Try(value, FileError)) -> (EngineHost.ServiceOutcome -> Try(value, FileError))
file_answer = |expected, decode| |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 13, payload: [1], handles: [] }) => Err(Unreadable)
	Answered({ tag: 13, payload: [2], handles: [] }) => Err(TooLarge)
	Answered({ tag: 13, payload: [3], handles: [] }) => Err(Unavailable)
	Answered({ tag, payload, handles: [] }) if tag == expected => decode(payload)
	_ => bad_answer("wrong outcome for a file read")
}

fetch_answer : EngineHost.ServiceOutcome -> Try(FileInternal.Fetched, FileInternal.FetchFailure)
fetch_answer = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 2, payload, handles: [] }) => Err(Network(Str.from_utf8(payload) ?? bad_answer("a fetch network error must be UTF-8")))
	Answered({ tag: 7, payload: [], handles: [] }) => Err(Timeout)
	Answered({ tag: 13, payload: [2], handles: [] }) => Err(TooLarge)
	Answered({ tag: 21, payload, handles: [blob] }) => {
		{ status, headers, end } = WebServiceWire.response_head(payload) ?? bad_answer("invalid fetch response head")
		decoded = decode_legacy_snapshot({ bytes: payload, offset: end }, blob) ?? bad_answer("invalid fetch snapshot")
		_ = finish(decoded.rest) ?? bad_answer("trailing bytes in a fetch result")
		Ok({ status, headers, body: decoded.file })
	}
	_ => bad_answer("wrong outcome for a file fetch")
}

## A worker may reach its own hosted operations through the file it holds.
## The page never hands a worker-only operation an effect callback.
read_within! : File, U64, U64 => Try(List(U8), [Unreadable])
read_within! = |file, start, len| match file.reach {
	InJob(effects) => {
		bytes = (effects.read!)(file.blob.token(), file.start + start, len)
		if (bytes.len() == len) Ok(bytes) else Err(Unreadable)
	}
	OnPage => crash "contract: File.read! on \"${file.name}\" outside a worker job"
}

## The contract error a builder effect answered with `status`: 2 when
## the builder was finished, 3 when the call that opened it has ended (a
## builder kept in a prepared state and used by a later job).
builder_refused : Builder, Str, U8 -> a
builder_refused = |b, what, status| {
	if status == 3 {
		crash "contract: Builder.${what} on \"${b.name}\", a builder that outlived the call that opened it; a builder never leaves its job, so keep the file it finishes instead"
	}
	crash "contract: Builder.${what} on \"${b.name}\" after it was finished"
}

snapshot_record : List(U8)
snapshot_record = put_u64(put_u64(put_text(put_text(put_u64(put_u32([], 1), 12), "note.txt"), "text/plain").append(1), 51), 99)

## A slice and read_only keep the Blob while dropping the write authority.
## Equality distinguishes those values so a writable UI cannot stay stale.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	handle = EngineHost.handle_from_box(Box.box(0x1040001.U64))
	file = (FileInternal.decode_snapshots(snapshot_record, [blob, handle])?).first()?
	portion = file.slice({ start: 0, len: 12 })?
	target = file.save_target()?
	[portion == file.read_only(), portion != file, target.name() == "note.txt", portion.save_target().is_err()] == List.repeat(True, 4)
}

## File records demand the complete payload and the kind of each handle.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	handle = EngineHost.handle_from_box(Box.box(0x1040001.U64))
	[
		FileInternal.decode_snapshots(snapshot_record, [handle, blob]).is_err(),
		FileInternal.decode_snapshots(snapshot_record.append(0), [blob, handle]).is_err(),
		FileInternal.decode_snapshots(snapshot_record, [blob]).is_err(),
		FileInternal.decode_snapshots(snapshot_record, [blob, handle, blob]).is_err(),
	] == List.repeat(True, 4)
}

## The inline budget counts only content data, before a save reaches the host.
expect {
	body = put_types(put_text([], "note.txt"), []).append(0).concat([1, 2, 3])
	request = { kind: FileInternal.save_as_kind, payload: body }
	[
		FileInternal.inline_budget(3, request) == None,
		FileInternal.inline_budget(2, request) == Refused(put_u64(put_u64([], 3), 2)),
		FileInternal.decode_request({ kind: request.kind, payload: request.payload, handles: 1 }).is_err(),
	] == List.repeat(True, 3)
}

## A file's spans cover it in order, the last one shorter, a range's
## spans are relative to the range, as `read!` reads them, a chunk of 0
## bytes is refused, and a range outside the file is refused where it is
## made.
expect {
	file = |len| match FileInternal.placed_file(FileInternal.held_file(Box.box(16842752.U64)), { name: "log", mime: "", size: 10, start: 0, len }) {
		Ok(placed) => placed
		Err(Malformed) => crash "internal: FileInternal.expect: spans expect: the file lies within its size"
	}
	actual =
		\\ten by four: ${Str.inspect(file(10).spans(4))}
		\\ten by ten: ${Str.inspect(file(10).spans(10))}
		\\ten by twenty: ${Str.inspect(file(10).spans(20))}
		\\empty: ${Str.inspect(file(0).spans(4))}
		\\range: ${Str.inspect(file(10).slice({ start: 3, len: 5 }).map_ok(|range| range.spans(2)))}
		\\zero: ${Str.inspect(file(10).spans(0))}
		\\outside: ${Str.inspect(file(10).slice({ start: 8, len: 3 }).map_ok(|range| range.size()))}
	expected =
		\\ten by four: Ok([{ len: 4, start: 0 }, { len: 4, start: 4 }, { len: 2, start: 8 }])
		\\ten by ten: Ok([{ len: 10, start: 0 }])
		\\ten by twenty: Ok([{ len: 10, start: 0 }])
		\\empty: Ok([])
		\\range: Ok(Ok([{ len: 2, start: 0 }, { len: 2, start: 2 }, { len: 1, start: 4 }]))
		\\zero: Err(ZeroChunk)
		\\outside: Err(OutsideFile)
	actual == expected
}

## A file in a job carries the job's effects, and nothing else about it
## changes: it equals the page's file of the same range, inspects the same
## and puts the same bytes on the wire, so carried effects never reach an
## answer, a comparison or a request.
expect {
	effects : FileInternal.JobEffects
	effects = {
		read!: |_, _, len| List.repeat(7, len),
		size!: |_| 0,
		mint!: || Box.box(0),
		open!: |_, _, _, _, _, _| 0,
		append!: |_, _| 0,
		append_file!: |_, _, _, _| 0,
		finish!: |_, _| 0,
	}
	parts = { name: "a.txt", mime: "text/plain", size: 9, start: 2, len: 5 }
	in_job = FileInternal.placed_file(FileInternal.job_files([Box.box(16842755.U64)], effects).first() ?? crash "internal: FileInternal.expect: one file", parts) ?? crash "internal: FileInternal.expect: in range"
	on_page = FileInternal.placed_file(FileInternal.held_file(Box.box(16842755.U64)), parts) ?? crash "internal: FileInternal.expect: in range"
	actual = { equal: in_job == on_page, inspected: Str.inspect(in_job) == Str.inspect(on_page), wire: FileInternal.file_ref(in_job) == FileInternal.file_ref(on_page), parts: FileInternal.file_parts(in_job) == parts }
	actual == { equal: Bool.True, inspected: Bool.True, wire: Bool.True, parts: Bool.True }
}

## A malformed suggestion can never be admitted or mistaken for a size refusal.
expect {
	match (File.save_as(Bytes([1]), { name: "../outside" })).sent() {
		ServiceRequest(request) => FileInternal.check_service(request.kind(), request.payload()) == Err(leaf_name_error)
		_ => False
	}
}

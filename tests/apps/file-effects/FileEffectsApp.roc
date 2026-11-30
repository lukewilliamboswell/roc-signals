import pf.Engine exposing [Elem, File, In, Root, State]
import pf.Html
import PickerApp

## File effects test app: operations on a file the user gave the app, run
## where the file lives, and reads that bring its bytes into the page.
## - "Upload" is a file input that takes several files; "Clear" lets them go.
## - "Read text" and "Read bytes" read the first file into the page,
##   accepting the default 8 MiB; "Read large" reads it as bytes accepting
##   64 MiB; "Read tail" reads the second half of it as bytes, and "Read
##   cut" its second byte alone as text (which cuts a two-byte character in
##   two). The answer
##   is shown in `test-id "read"`: the text, or the byte count and byte sum,
##   or the typed failure. "Forget" gives the read up.
## - "Panel" mounts a section that reads the first file's text as it mounts;
##   closing the panel disposes the read with it.
## - "Send" and "Send tail" POST the first file, or its second half, to
##   `/upload` (`test-id "sent"`); "Send panel" mounts a section that sends
##   the first file as it mounts, whose answer is kept in the app's state
##   (`test-id "panel-sent"`) even when the section has been closed.
## - "Digest" and "Digest tail" show the SHA-256 digest of the first file or
##   its second half, in hex (`test-id "digest"`).
## - "Show" asks for a URL that shows the first file and links to it
##   (`test-id "preview"`, `test-id "shown"`); "Hide" gives it up.
FileEffectsApp := [].{
	S : { files : List(File), read : Ask, panel : Bool, send : Pick, send_panel : Bool, panel_sent : Str, progress : Str, progress_sent : Str, progress_pick : Pick, digest : Pick, show : Pick }

	## What the page was last asked to read: nothing, or a file as text or
	## as bytes, or as bytes accepting a large file.
	Ask : [Skip, Bytes(File), Text(File), Large(File)]

	## A file an operation was last asked for, or none.
	Pick : [Skip, Run(File)]

	## The read's answer, as the page shows it.
	Shown : [NotRead, Reading, GotBytes(Try(List(U8), Engine.FileError)), GotText(Try(Str, Engine.FileError))]

	## An operation's state: not asked, waiting, or its answer as text.
	Op : [Idle, Waiting, Answered(Str)]

	Ctx : In(Root, S)

	describe : File -> Str
	describe = |f| "${f.name()}:${f.size().to_str()}:${f.mime()}"

	listing : List(File) -> Str
	listing = |files| if (files.is_empty()) "none" else Str.join_with(files.map(FileEffectsApp.describe), "|")

	received : S, Engine.Received -> S
	received = |s, { files, refused: _ }| { ..s, files: s.files.concat(files) }

	## Ask to read the first file, or a range of it, as `make` says.
	ask_first : S, (File -> Ask) -> S
	ask_first = |s, make| match s.files {
		[first, ..] => { ..s, read: make(first) }
		[] => s
	}

	## The first file, or a range of it, for an operation.
	pick_first : List(File), (File -> File) -> Pick
	pick_first = |files, range| match files {
		[first, ..] => Run(range(first))
		[] => Skip
	}

	whole : File -> File
	whole = |f| f

	## The second half of a file, which always lies within it.
	tail_of : File -> File
	tail_of = |f| match f.slice({ start: f.size() / 2, len: f.size() - f.size() / 2 }) {
		Ok(tail) => tail
		Err(OutsideFile) => crash "FileEffectsApp.tail_of: the second half of a file lies within it"
	}

	## A read of the second byte alone as text, or none for a file too
	## short to have one.
	cut_of : File -> Ask
	cut_of = |f| match f.slice({ start: 1, len: 1 }) {
		Ok(cut) => Text(cut)
		Err(OutsideFile) => Skip
	}

	sum : List(U8) -> U64
	sum = |bytes| bytes.fold(0, |acc, b| acc + b.to_u64())

	hex : List(U8) -> Str
	hex = |bytes| {
		digits = "0123456789abcdef".to_utf8()
		var $out = []
		for b in bytes {
			$out = $out.append(digits.get(b.shr_zf_wrap(4).to_u64()) ?? 48).append(digits.get(b.bitwise_and(15).to_u64()) ?? 48)
		}
		Str.from_utf8($out) ?? ""
	}

	show : Shown -> Str
	show = |shown| match shown {
		NotRead => "not read"
		Reading => "reading"
		GotBytes(Ok(bytes)) => "bytes ${bytes.len().to_str()} sum ${FileEffectsApp.sum(bytes).to_str()}"
		GotText(Ok(text)) => "text ${text}"
		GotBytes(Err(e)) => "failed ${Str.inspect(e)}"
		GotText(Err(e)) => "failed ${Str.inspect(e)}"
	}

	show_op : Op -> Str
	show_op = |op| match op {
		Idle => "idle"
		Waiting => "waiting"
		Answered(text) => text
	}

	sent : Try(Engine.Response, Engine.HttpFailure) -> Str
	sent = |res| match res {
		Ok({ status, body, .. }) => if (status >= 200 and status < 300) "sent ${body}" else "send failed ${Str.inspect(Status(status))}"
		Err(e) => "send failed ${Str.inspect(e)}"
	}

	## A `resource` that reads what `ask` names into the page.
	reader : Engine.Signal(ctx, Ask), (Engine.Signal(In(ctx, Shown), Shown) -> Elem(In(ctx, Shown))) -> Elem(ctx)
	reader = |ask, body| {
		# Compiler workaround (https://github.com/roc-lang/roc/issues/12978):
		# the nominal defaulted props are not inferred for an empty record in
		# this callback. Keep the default 8 MiB, with its type made explicit.
		defaults : Engine.ReadProps
		defaults = {}
		Engine.resource(
			ask,
			{
				init: NotRead,
				pending: |_, a| match a {
					Skip => NotRead
					_ => Reading
				},
				plan: |a| match a {
					Bytes(f) => [f.read_bytes(defaults).map_ok(|bytes| Bytes(bytes))]
					Text(f) => [f.read_utf8(defaults).map_ok(|text| Text(text))]
					Large(f) => [f.read_bytes({ max_bytes: 64 * 1024 * 1024 }).map_ok(|bytes| Bytes(bytes))]
					Skip => []
				},
				resolve: |_, a, res| match res {
					Ok(Bytes(bytes)) => GotBytes(Ok(bytes))
					Ok(Text(text)) => GotText(Ok(text))
					Err(error) => match a {
						Text(_) => GotText(Err(error))
						Bytes(_) | Large(_) => GotBytes(Err(error))
						Skip => NotRead
					}
				},
			},
			body,
		)
	}

	## A `resource` that runs `request` on the file `pick` names and shows its
	## answer with `answer`.
	operation : Engine.Signal(ctx, Pick), (File -> Engine.Ask(output, error)), (Try(output, error) -> Str), (Engine.Signal(In(ctx, Op), Op) -> Elem(In(ctx, Op))) -> Elem(ctx)
	operation = |pick, request, answer, body|
		Engine.resource(
			pick,
			{
				init: Idle,
				pending: |_, p| match p {
					Skip => Idle
					Run(_) => Waiting
				},
				plan: |p| match p {
					Run(f) => [request(f)]
					Skip => []
				},
				resolve: |_, _, res| Answered(answer(res)),
			},
			body,
		)

	upload : File -> Engine.Ask(Engine.Response, Engine.HttpFailure)
	upload = |f| f.upload({ url: "/upload", headers: [("x-name", f.name())], credentials: Include })

	digested : Try(List(U8), Engine.FileError) -> Str
	digested = |res| match res {
		Ok(bytes) => "sha256 ${FileEffectsApp.hex(bytes)}"
		Err(e) => "digest failed ${Str.inspect(e)}"
	}

	shown_url : Try(Str, Engine.FileError) -> Str
	shown_url = |res| match res {
		Ok(url) => url
		Err(e) => "failed ${Str.inspect(e)}"
	}

	url_state : Op -> Str
	url_state = |op| match op {
		Answered(url) if url.starts_with("blob:") => "shown"
		other => FileEffectsApp.show_op(other)
	}

	url_of : Op -> [Absent, Present(Str)]
	url_of = |op| match op {
		Answered(url) if url.starts_with("blob:") => Present(url)
		_ => Absent
	}

	first_text : List(File) -> Ask
	first_text = |files| match files {
		[first, ..] => Text(first)
		[] => Skip
	}

	## Keep exact transfer counts visible without converting wide integers through JSON numbers.
	transfer_text : Engine.Transfer -> Str
	transfer_text = |transfer| {
		direction = if (transfer.direction == Sending) "sending" else "receiving"
		total = match transfer.total {
			Known(count) => count.to_str()
			Unknown => "unknown"
		}
		"${direction} ${transfer.done.to_str()}/${total}"
	}

	view : State(Ctx, S) -> Elem(Ctx)
	view = |st| {
		v = st.signal()
		Html.div(
			"file-effects",
			[
				Html.file_input(Engine.const("Upload"), { selection: Multiple }, st.set_value(FileEffectsApp.received)),
				Html.p_s(v.map(|s| FileEffectsApp.listing(s.files)), [Engine.test_id("files")]),
				Html.button("Clear", [], st.update(|s| { ..s, files: [] })),
				Html.button("Read text", [], st.update(|s| FileEffectsApp.ask_first(s, |f| Text(f)))),
				Html.button("Read bytes", [], st.update(|s| FileEffectsApp.ask_first(s, |f| Bytes(f)))),
				Html.button("Read large", [], st.update(|s| FileEffectsApp.ask_first(s, |f| Large(f)))),
				Html.button("Read tail", [], st.update(|s| FileEffectsApp.ask_first(s, |f| Bytes(FileEffectsApp.tail_of(f))))),
				Html.button("Read cut", [], st.update(|s| FileEffectsApp.ask_first(s, FileEffectsApp.cut_of))),
				Html.button("Forget", [], st.update(|s| { ..s, read: Skip })),
				FileEffectsApp.reader(v.map(|s| s.read), |r| Html.p_s(r.map(FileEffectsApp.show), [Engine.test_id("read")])),
				Html.button("Panel", [], st.update(|s| { ..s, panel: !s.panel })),
				Engine.when(
					v.map(|s| s.panel),
					|| Engine.element(
						"section",
						[Html.aria_label("panel")],
						[FileEffectsApp.reader(v.map(|s| FileEffectsApp.first_text(s.files)), |r| Html.p_s(r.map(FileEffectsApp.show), [Engine.test_id("panel-read")]))],
					),
					|| Engine.text(""),
				),
				Html.button("Send", [], st.update(|s| { ..s, send: FileEffectsApp.pick_first(s.files, FileEffectsApp.whole) })),
				Html.button("Send tail", [], st.update(|s| { ..s, send: FileEffectsApp.pick_first(s.files, FileEffectsApp.tail_of) })),
				FileEffectsApp.operation(v.map(|s| s.send), FileEffectsApp.upload, FileEffectsApp.sent, |r| Html.p_s(r.map(FileEffectsApp.show_op), [Engine.test_id("sent")])),
				Html.button("Send progress", [], st.update(|s| { ..s, progress_pick: FileEffectsApp.pick_first(s.files, FileEffectsApp.whole), progress: "waiting" })),
				Html.button("Cancel progress", [], st.update(|s| { ..s, progress_pick: Skip })),
				Engine.watch_latest(
					v.map(|s| s.progress_pick),
					|pick| match pick {
						Run(file) => [FileEffectsApp.upload(file)]
						Skip => []
					},
					st.on_result(|s, _, result| { ..s, progress_sent: FileEffectsApp.sent(result) }).with_progress({ every_ms: 1 }, st.on_progress(|s, _, transfer| { ..s, progress: FileEffectsApp.transfer_text(transfer) })),
				),
				Html.p_s(v.map(|s| s.progress), [Engine.test_id("transfer-progress")]),
				Html.p_s(v.map(|s| s.progress_sent), [Engine.test_id("transfer-result")]),
				Html.button("Send panel", [], st.update(|s| { ..s, send_panel: !s.send_panel })),
				Engine.when(
					v.map(|s| s.send_panel),
					|| Engine.element(
						"section",
						[Html.aria_label("send panel")],
						[
							Engine.watch(
								v.map(|s| FileEffectsApp.pick_first(s.files, FileEffectsApp.whole)),
								|p| match p {
									Run(f) => [FileEffectsApp.upload(f)]
									Skip => []
								},
								st.on_result(|s, _, res| { ..s, panel_sent: FileEffectsApp.sent(res) }).with_progress({ every_ms: 100 }, st.on_progress(|s, _, transfer| { ..s, progress: FileEffectsApp.transfer_text(transfer) })),
							),
						],
					),
					|| Engine.text(""),
				),
				Html.p_s(v.map(|s| s.panel_sent), [Engine.test_id("panel-sent")]),
				Html.button("Digest", [], st.update(|s| { ..s, digest: FileEffectsApp.pick_first(s.files, FileEffectsApp.whole) })),
				Html.button("Digest tail", [], st.update(|s| { ..s, digest: FileEffectsApp.pick_first(s.files, FileEffectsApp.tail_of) })),
				FileEffectsApp.operation(v.map(|s| s.digest), |f| f.sha256(), FileEffectsApp.digested, |r| Html.p_s(r.map(FileEffectsApp.show_op), [Engine.test_id("digest")])),
				Html.button("Show", [], st.update(|s| { ..s, show: FileEffectsApp.pick_first(s.files, FileEffectsApp.whole) })),
				Html.button("Hide", [], st.update(|s| { ..s, show: Skip })),
				FileEffectsApp.operation(
					v.map(|s| s.show),
					|f| f.object_url(),
					FileEffectsApp.shown_url,
					|r| Html.div(
						"preview",
						[
							Html.p_s(r.map(FileEffectsApp.url_state), [Engine.test_id("shown")]),
							Engine.element("a", [Engine.attr_presence("href", r.map(FileEffectsApp.url_of)), Engine.attr("title", ""), Engine.test_id("preview")], [Engine.text("preview")]),
						],
					),
				),
			],
		)
	}

	program : Engine.Program
	program = Engine.program(|| Html.div("file-services", [Engine.state({ files: [], read: Skip, panel: Bool.False, send: Skip, send_panel: Bool.False, panel_sent: "nothing sent", progress: "none", progress_sent: "idle", progress_pick: Skip, digest: Skip, show: Skip }, |st| FileEffectsApp.view(st)), PickerApp.view({})]))
		.with_workers([PickerApp.copy_task.registration()])
}

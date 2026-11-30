import engine.Engine
import engine.EngineHost
import Base64
import FileInternal
import FileType
import JsonOut
import "handoff-icon.png" as default_icon : List(U8)

## Web launch declarations and the platform's root ingress decoder.
Handoff := [].{

	## How the installed app handles launches. Single asks the browser to
	## deliver to an existing client. Multiple permits opening new clients.
	Props := { instances : [Single, Multiple] ?? Single }

	## A handoff destination names an entry in the startup catalogue.
	Path : Engine.EntryPath

	## The app's declared file and link handoffs, checked once at construction.
	Catalogue(kind) :: { kinds : List(Kind(kind)), bytes : List(U8) }

	## One addressable handoff kind. Use open_files or open_links to declare it.
	Kind(kind) :: { kind : kind, name : Str, entry : Engine.EntryPath, form : Form }

	## A file handoff can deliver some files with an explicit refusal count.
	FileRefusal : { handle_limit : U64, unreadable : U64 }

	## Why a launched link does not supply a URL.
	LinkError : [TooLong({ bytes : U64, limit : U64 }), InvalidUrl]

	## The files or link delivered for one kind in the app's catalogue.
	Value(kind) : [
		Files({ kind : kind, files : List(FileInternal.File), refused : FileRefusal }),
		Link({ kind : kind, url : Try(Str, LinkError) }),
	]

	## AtStart is sent once after the committed frame, including when empty.
	## Later delivers one occurrence. Neither is replayed on reload or recovery.
	Handed(kind) : [AtStart(List(Value(kind))), Later(Value(kind))]

	## Register a file handoff with a stable name and the fixed path to open
	## on a cold launch. The handler can check each File for a SaveTarget.
	open_files : { kind : kind, name : Str, types : List(FileType), entry : Engine.EntryPath } -> Kind(kind)
	open_files = |{ kind, name, types, entry }| {
		check_name(name) ?? crash "contract: invalid handoff name ${Str.inspect(name)}"
		if types.is_empty() or types.len() > 16 {
			crash "contract: file handoff ${Str.inspect(name)} needs 1 to 16 file types"
		}
		Kind.({ kind, name, entry, form: Files(types) })
	}

	## Register a Web protocol handoff for web+scheme. The handler receives
	## the application URL with the registration prefix removed.
	open_links : { kind : kind, name : Str, scheme : Str, entry : Engine.EntryPath } -> Kind(kind)
	open_links = |{ kind, name, scheme, entry }| {
		check_name(name) ?? crash "contract: invalid handoff name ${Str.inspect(name)}"
		check_scheme(scheme) ?? crash "contract: link handoff ${Str.inspect(name)} needs a permitted lowercase ASCII scheme"
		Kind.({ kind, name, entry, form: Link(scheme) })
	}

	## Check the bounded catalogue. Kind values, names and link schemes are
	## unique. An extension may appear in several types belonging to one kind.
	catalogue : Props, List(Kind(kind)) -> Catalogue(kind)
		where [kind.is_eq : kind, kind -> Bool, kind.to_hash : kind, Hasher -> Hasher]
	catalogue = |props, kinds| match Handoff.check_catalogue(props, kinds) {
		Ok(value) => value
		Err(reason) => crash "contract: ${reason}"
	}

	## Validate the authored values before the declaration can be attached.
	check_catalogue : Props, List(Kind(kind)) -> Try(Catalogue(kind), Str)
		where [kind.is_eq : kind, kind -> Bool, kind.to_hash : kind, Hasher -> Hasher]
	check_catalogue = |Props.({ instances }), kinds| {
		if kinds.is_empty() or kinds.len() > 16 {
			return Err("a handoff catalogue needs 1 to 16 kinds")
		}
		var $values = Dict.empty()
		var $names = Dict.empty()
		var $schemes = Dict.empty()
		var $suffixes = Dict.empty()
		var $bytes = put_u32([if (instances == Single) 0 else 1], kinds.len().to_u32_wrap())
		for Kind.({ kind, name, entry, form }) in kinds {
			if $values.contains(kind) or $names.contains(name) {
				return Err("duplicate kind value or name at handoff ${Str.inspect(name)}")
			}
			$values = $values.insert(kind, {})
			$names = $names.insert(name, {})
			path = entry.text()
			match form {
				Files(types) => {
					$suffixes = remember_extensions($suffixes, { name, types })?
					$bytes = put_u32(put_str(put_str($bytes.append(1), name), path), types.len().to_u32_wrap())
					for file_type in types {
						extensions = file_type.extensions()
						$bytes = put_u32(put_str(put_str($bytes, file_type.label()), file_type.mime()), extensions.len().to_u32_wrap())
						for suffix in extensions {
							$bytes = put_str($bytes, suffix)
						}
					}
				}
				Link(scheme) => {
					if $schemes.contains(scheme) {
						return Err("duplicate link scheme ${Str.inspect(scheme)} at handoff ${Str.inspect(name)}")
					}
					$schemes = $schemes.insert(scheme, {})
					$bytes = put_str(put_str(put_str($bytes.append(2), name), path), scheme)
				}
			}
		}
		if $bytes.len() > 65536 {
			return Err("handoff catalogue exceeds 65536 bytes")
		}
		Ok(Catalogue.({ kinds, bytes: $bytes }))
	}

	## Attach the bounded section and the sole store-scoped ingress receiver.
	## Entry validation occurs in the engine while constructing the program.
	attach : Engine.Program(Engine.Stored(tag, st)), Catalogue(kind), Engine.HandlerOf(Engine.StoreRoot(Engine.Stored(tag, st)), Handed(kind)) -> Engine.Program(Engine.Stored(tag, st))
	attach = |program, Catalogue.({ kinds, bytes }), handler| {
		entries = kinds.map(|Kind.({ entry, .. })| entry)
		declared = EngineHost.with_declaration(program, { section: 16, bytes, entries })
		EngineHost.with_root_ingress(declared, { expect_initial: True, decode: |phase, record, handles| Handoff.decode({ kinds, phase, record, handles }), handler })
	}

	## Decode exactly one platform ingress record and its staged handles.
	decode : { kinds : List(Kind(kind)), phase : EngineHost.IngressPhase, record : List(U8), handles : List(EngineHost.HostHandle) } -> Try(Handed(kind), Str)
	decode = |{ kinds, phase, record, handles }| {
		count = read_u32(record)?.to_u64()
		if count > 4096 or (phase == Later and count != 1) {
			return Err("invalid number of handoffs for ingress phase")
		}
		var $bytes = record.drop_first(4)
		var $handles = handles
		var $values = []
		while $values.len() < count {
			index = read_u32($bytes)?.to_u64()
			Kind.({ kind, form, .. }) = kinds.get(index) ? |_| "undeclared handoff kind"
			tag = $bytes.get(4) ? |_| "missing handoff form"
			tail = $bytes.drop_first(5)
			match (tag, form) {
				(1, Files(_)) => {
					minted = read_u32(tail)?.to_u64()
					handle_limit = read_u32(tail.drop_first(4))?.to_u64()
					unreadable = read_u32(tail.drop_first(8))?.to_u64()
					if minted > 64 or minted + handle_limit + unreadable == 0 {
						return Err("invalid file handoff count")
					}
					decoded = FileInternal.take_snapshots({ count: minted, bytes: tail.drop_first(12), handles: $handles })?
					$bytes = decoded.bytes
					$handles = decoded.handles
					$values = $values.append(Files({ kind, files: decoded.files, refused: { handle_limit, unreadable } }))
				}
				(2, Link(scheme)) => {
					{ url, rest } = decode_link(scheme, tail)?
					$bytes = rest
					$values = $values.append(Link({ kind, url }))
				}
				_ => return Err("handoff form differs from its declaration")
			}
		}
		if !$bytes.is_empty() or !$handles.is_empty() {
			return Err("trailing handoff bytes or handles")
		}
		match phase {
			Initial => Ok(AtStart($values))
			Later => match $values {
				[value] => Ok(Later(value))
				_ => Err("later ingress needs one handoff")
			}
		}
	}

	## The empty required Web declaration for a module with no receiver.
	empty_declaration : List(U8)
	empty_declaration = [0, 0, 0, 0, 0]

	## Metadata retained by the spec runner and build tooling. Typed app kind
	## values never leave Roc. Manifest actions and native steps use the names.
	Declared : { instances : [Single, Multiple], kinds : List({ name : Str, entry : Engine.EntryPath, form : Form }) }

	## Read one bounded section body without constructing or mounting the app.
	read_declaration : List(U8) -> Try(Declared, Str)
	read_declaration = |body| {
		if body.len() > 65536 {
			return Err("handoff catalogue exceeds 65536 bytes")
		}
		instances = match body.first() {
			Ok(0) => Single
			Ok(1) => Multiple
			_ => return Err("invalid handoff instance mode")
		}
		count = read_u32(body.drop_first(1))?.to_u64()
		if count > 16 {
			return Err("invalid handoff kind count")
		}
		var $kinds = []
		var $schemes = Dict.empty()
		var $suffixes = Dict.empty()
		var $tail = body.drop_first(5)
		while $kinds.len() < count {
			tag = $tail.first() ? |_| "truncated handoff declaration"
			called = read_str($tail.drop_first(1))?
			path = read_str(called.rest)?
			entry = Engine.EntryPath.from_str(path.text) ? |InvalidEntryPath(reason)| reason
			check_name(called.text)?
			if $kinds.any(|kind| kind.name == called.text) {
				return Err("duplicate name in handoff declaration")
			}
			decoded = match tag {
				1 => {
					types = read_types(path.rest)?
					$suffixes = remember_extensions($suffixes, { name: called.text, types: types.types })?
					{ form: Files(types.types), rest: types.rest }
				}
				2 => {
					scheme = read_str(path.rest)?
					check_scheme(scheme.text)?
					if $schemes.contains(scheme.text) {
						return Err("duplicate scheme in handoff declaration")
					}
					$schemes = $schemes.insert(scheme.text, {})
					{ form: Link(scheme.text), rest: scheme.rest }
				}
				_ => return Err("unknown form in handoff declaration")
			}
			$tail = decoded.rest
			$kinds = $kinds.append({ name: called.text, entry, form: decoded.form })
		}
		if !$tail.is_empty() {
			return Err("trailing handoff declaration bytes")
		}
		Ok({ instances, kinds: $kinds })
	}

	## Turn the declaration into a Web App Manifest. Absence of handoff kinds
	## leaves manifest ownership with the app's existing build assets.
	manifest : Declared -> [Absent, Manifest(Str)]
	manifest = |{ instances, kinds }| {
		start = kinds.first() ?? return Absent
		files = kinds.keep_oks(
			|{ name, entry, form }| match form {
				Files(types) => {
					accept = types.fold(
						[],
						|by_mime, file_type| {
							mime = file_type.mime()
							match by_mime.find_first_index(|row| row.mime == mime) {
								Ok(index) => {
									row = by_mime.get(index) ?? crash "internal: handoff manifest MIME row disappeared"
									extensions = file_type.extensions().fold(row.extensions, |prior, suffix| if (prior.contains(suffix)) prior else prior.append(suffix))
									by_mime.set(index, { mime, extensions }) ?? crash "internal: handoff manifest MIME row disappeared"
								}
								Err(_) => by_mime.append({ mime, extensions: file_type.extensions() })
							}
						},
					)
					Ok(
						Object([
							JsonOut.field("action", Text("${entry.text()}?roc-handoff=${name}")),
							JsonOut.field("accept", Object(accept.map(|row| JsonOut.field(row.mime, Array(row.extensions.map(|extension| Text(extension))))))),
							JsonOut.field("launch_type", Text("single-client")),
						]),
					)
				}
				_ => Err(NotFiles)
			},
		)
		protocols = kinds.keep_oks(
			|{ name, entry, form }| match form {
				Link(scheme) => Ok(
					Object([
						JsonOut.field("protocol", Text("web+${scheme}")),
						JsonOut.field("url", Text("${entry.text()}?roc-link=${name}&u=%s")),
					]),
				)
				_ => Err(NotLink)
			},
		)
		Manifest(
			JsonOut.render(
				Object([
					JsonOut.field("name", Text(start.name)),
					JsonOut.field("display", Text("standalone")),
					JsonOut.field("scope", Text("/")),
					JsonOut.field("start_url", Text(start.entry.text())),
					JsonOut.field(
						"icons",
						Array([
							Object([
								JsonOut.field("src", Text(icon_url)),
								JsonOut.field("sizes", Text("512x512")),
								JsonOut.field("type", Text("image/png")),
							]),
						]),
					),
					JsonOut.field("file_handlers", Array(files)),
					JsonOut.field("protocol_handlers", Array(protocols)),
					JsonOut.field("launch_handler", Object([JsonOut.field("client_mode", Text(if (instances == Single) "focus-existing" else "navigate-new"))])),
				]),
			),
		)
	}

}

Form : [Files(List(FileType)), Link(Str)]

is_letter : U8 -> Bool
is_letter = |byte| byte >= 'a' and byte <= 'z'

check_name : Str -> Try({}, Str)
check_name = |name| {
	bytes = name.to_utf8()
	if bytes.is_empty() or bytes.len() > 32 or !bytes.all(|byte| is_letter(byte) or (byte >= '0' and byte <= '9') or byte == '-') {
		Err("a handoff name needs 1 to 32 lowercase ASCII letters, digits or hyphens, got ${Str.inspect(name)}")
	} else {
		Ok({})
	}
}

check_scheme : Str -> Try({}, Str)
check_scheme = |scheme| {
	letters = scheme.to_utf8()
	if letters.is_empty() or letters.len() > 32 or !letters.all(is_letter) or scheme.starts_with("web") or scheme.starts_with("ms") or ["http", "https", "file", "data", "javascript", "blob"].contains(scheme) {
		Err("a handoff link needs a permitted lowercase ASCII scheme")
	} else {
		Ok({})
	}
}

## An extension can appear in two file types of one kind, but cannot
## belong to two kinds in one catalogue.
remember_extensions : Dict(Str, Str), { name : Str, types : List(FileType) } -> Try(Dict(Str, Str), Str)
remember_extensions = |held, { name, types }| {
	var $suffixes = held
	for file_type in types {
		for suffix in file_type.extensions() {
			match $suffixes.get(suffix) {
				Ok(owner) if owner != name => return Err("file extension ${Str.inspect(suffix)} belongs to handoffs ${Str.inspect(owner)} and ${Str.inspect(name)}")
				_ => {}
			}
			$suffixes = $suffixes.insert(suffix, name)
		}
	}
	Ok($suffixes)
}

put_u32 : List(U8), U32 -> List(U8)
put_u32 = |bytes, value| bytes.append(value.to_u8_wrap()).append(value.shr_wrap(8).to_u8_wrap()).append(value.shr_wrap(16).to_u8_wrap()).append(value.shr_wrap(24).to_u8_wrap())

put_str : List(U8), Str -> List(U8)
put_str = |bytes, value| put_u32(bytes, value.count_utf8_bytes().to_u32_wrap()).concat(value.to_utf8())

read_u32 : List(U8) -> Try(U32, Str)
read_u32 = |bytes| match bytes {
	[a, b, c, d, ..] => Ok(a.to_u32() + b.to_u32().shl_wrap(8) + c.to_u32().shl_wrap(16) + d.to_u32().shl_wrap(24))
	_ => Err("truncated handoff integer")
}

read_u64 : List(U8) -> Try(U64, Str)
read_u64 = |bytes| {
	low = read_u32(bytes)?.to_u64()
	high = read_u32(bytes.drop_first(4))?.to_u64()
	Ok(low + high.shl_wrap(32))
}

read_str : List(U8) -> Try({ text : Str, rest : List(U8) }, Str)
read_str = |bytes| {
	count = read_u32(bytes)?.to_u64()
	if count > bytes.len() - 4 {
		return Err("truncated handoff text")
	}
	text = Str.from_utf8(bytes.sublist({ start: 4, len: count })) ? |_| "invalid handoff UTF-8"
	Ok({ text, rest: bytes.drop_first(4 + count) })
}

read_types : List(U8) -> Try({ types : List(FileType), rest : List(U8) }, Str)
read_types = |bytes| {
	count = read_u32(bytes)?.to_u64()
	if count < 1 or count > 16 {
		return Err("invalid handoff file type count")
	}
	var $tail = bytes.drop_first(4)
	var $types = []
	while $types.len() < count {
		label = read_str($tail)?
		mime = read_str(label.rest)?
		extension_count = read_u32(mime.rest)?.to_u64()
		if extension_count < 1 or extension_count > 32 {
			return Err("invalid handoff file extension count")
		}
		$tail = mime.rest.drop_first(4)
		var $extensions = []
		while $extensions.len() < extension_count {
			extension = read_str($tail)?
			$extensions = $extensions.append(extension.text)
			$tail = extension.rest
		}
		kind = FileType.make({ label: label.text, mime: mime.text, extensions: $extensions }) ? |InvalidFileType(reason)| reason
		$types = $types.append(kind)
	}
	Ok({ types: $types, rest: $tail })
}

decode_link : Str, List(U8) -> Try({ url : Try(Str, Handoff.LinkError), rest : List(U8) }, Str)
decode_link = |scheme, record| match record {
	[0, .. as tail] => {
		length = read_u32(tail)?.to_u64()
		if length > 8192 or length > tail.len() - 4 {
			return Err("invalid link handoff byte length")
		}
		url = Str.from_utf8(tail.sublist({ start: 4, len: length })) ? |_| "invalid handoff link UTF-8"
		if !url.starts_with("${scheme}:") {
			return Err("handoff link scheme differs from its declaration")
		}
		Ok({ url: Ok(url), rest: tail.drop_first(4 + length) })
	}
	[1, .. as tail] => {
		bytes = read_u64(tail)?
		limit = read_u64(tail.drop_first(8))?
		if limit != 8192 or bytes <= limit {
			return Err("invalid link handoff refusal")
		}
		Ok({ url: Err(TooLong({ bytes, limit })), rest: tail.drop_first(16) })
	}
	[2, .. as rest] => Ok({ url: Err(InvalidUrl), rest })
	_ => Err("unknown link handoff outcome")
}

## File and link kinds can use the same checked cold entry. Distinct MIME
## entries carry the complete FileType, including native-picker exclusions.
expect {
	project = FileType.make({ label: "Project", mime: "application/project", extensions: [".project-data"] })?
	Handoff.Catalogue.({ bytes, .. }) = Handoff.catalogue(
		{},
		[
			Handoff.open_files({ kind: Project, name: "project", types: [project], entry: "/open" }),
			Handoff.open_links({ kind: Deep, name: "deep", scheme: "example", entry: "/open" }),
		],
	)
	prefix = [0, 2, 0, 0, 0, 1]
	files = put_str(put_u32(put_str(put_str(put_u32(put_str(put_str(prefix, "project"), "/open"), 1), "Project"), "application/project"), 1), ".project-data")
	bytes == put_str(put_str(put_str(files.append(2), "deep"), "/open"), "example")
}

## Empty initial delivery and a later link have different payload shapes.
## Neither phase accepts trailing bytes or the wrong number of occurrences.
expect {
	kind = Handoff.open_links({ kind: Link, name: "deep", scheme: "example", entry: "/open" })
	empty = [0, 0, 0, 0]
	link = put_str([1, 0, 0, 0, 0, 0, 0, 0, 2, 0], "example:open")
	first = Handoff.decode({ kinds: [kind], phase: Initial, record: empty, handles: [] })?
	later = Handoff.decode({ kinds: [kind], phase: Later, record: link, handles: [] })?
	[
		match first {
			AtStart([]) => True
			_ => False
		},
		match later {
			Later(Link({ kind: Link, url: Ok("example:open") })) => True
			_ => False
		},
		Handoff.decode({ kinds: [kind], phase: Later, record: empty, handles: [] }).is_err(),
		Handoff.decode({ kinds: [kind], phase: Initial, record: empty.append(0), handles: [] }).is_err(),
	] == [True, True, True, True]
}

## The install icon is bundled with the declaration producer and travels
## inside the generated manifest, independent of page and asset paths.
icon_url : Str
icon_url = "data:image/png;base64,${Base64.encode(default_icon)}"

## Build metadata and runtime delivery use the same declared URL and kind.
expect {
	data = put_str(put_str(put_str([1, 1, 0, 0, 0, 2], "deep"), "/open"), "example")
	catalogue = Handoff.read_declaration(data)?
	Handoff.manifest(catalogue) == Manifest("{\"name\":\"deep\",\"display\":\"standalone\",\"scope\":\"/\",\"start_url\":\"/open\",\"icons\":[{\"src\":\"${icon_url}\",\"sizes\":\"512x512\",\"type\":\"image/png\"}],\"file_handlers\":[],\"protocol_handlers\":[{\"protocol\":\"web+example\",\"url\":\"/open?roc-link=deep&u=%s\"}],\"launch_handler\":{\"client_mode\":\"navigate-new\"}}")
}

import engine.EngineHost
import pf.FileType
import pf.Handoff
import star.Fuzz

## The Web declaration and the ingress record have separate decoders.
## Exercise both with arbitrary bytes, then mutate known-valid records so
## every record field is reachable even when random headers do not parse.
u32 : U32 -> List(U8)
u32 = |value| [value.to_u8_wrap(), value.shr_zf_wrap(8).to_u8_wrap(), value.shr_zf_wrap(16).to_u8_wrap(), value.shr_zf_wrap(24).to_u8_wrap()]

string : Str -> List(U8)
string = |value| u32(value.count_utf8_bytes().to_u32_wrap()).concat(value.to_utf8())

file_type : FileType
file_type = FileType.make({ label: "Draft", mime: "application/draft", extensions: [".draft"] }) ?? crash "invalid handoff fixture file type"

file_kind : Handoff.Kind(U8)
file_kind = Handoff.open_files({ kind: 0, name: "draft", entry: "/note", types: [file_type] })

link_kind : Handoff.Kind(U8)
link_kind = Handoff.open_links({ kind: 1, name: "deep", entry: "/note", scheme: "draft" })

## The type is given because nothing else says which kinds are missing.
no_kinds : List(Handoff.Kind(U8))
no_kinds = []

declaration : List(List(U8)) -> List(U8)
declaration = |kinds| kinds.fold([0].concat(u32(kinds.len().to_u32_wrap())), |bytes, item| bytes.concat(item))

file_declaration : Str -> List(U8)
file_declaration = |name| [1].concat(string(name)).concat(string("/note")).concat(u32(1)).concat(string("Draft")).concat(string("application/draft")).concat(u32(1)).concat(string(".draft"))

link_declaration : Str, Str -> List(U8)
link_declaration = |name, scheme| [2].concat(string(name)).concat(string("/note")).concat(string(scheme))

doc : List(U8)
doc = file_declaration("draft")

link : List(U8)
link = link_declaration("deep", "draft")

blob : {} -> EngineHost.HostHandle
blob = |_| EngineHost.handle_from_box(Box.box(16842752.U64))

snapshot : List(U8)
snapshot = [0, 0, 0, 0, 0, 0, 0, 0].concat(string("draft")).concat(string("application/draft")).append(0)

file_occurrence : List(U8)
file_occurrence = u32(0).append(1).concat(u32(1)).concat(u32(0)).concat(u32(0)).concat(snapshot)

link_occurrence : List(U8)
link_occurrence = u32(1).append(2).append(0).concat(string("draft:open"))

read : EngineHost.IngressPhase, { record : List(U8), handles : List(EngineHost.HostHandle) } -> Try(Handoff.Handed(U8), Str)
read = |phase, { record, handles }| Handoff.decode({ kinds: [file_kind, link_kind], phase, record, handles })

check_declarations : Bool -> {}
check_declarations = |reverse_order| {
	kinds = if (reverse_order) [link_kind, file_kind] else [file_kind, link_kind]
	authored = Handoff.check_catalogue({}, kinds)
	decoded = Handoff.read_declaration(declaration(if (reverse_order) [link, doc] else [doc, link]))
	other_files = Handoff.open_files({ kind: 2, name: "copy", entry: "/", types: [file_type] })
	if authored.is_err() or decoded.is_err() or Handoff.read_declaration(Handoff.empty_declaration).is_err() {
		crash "a valid Web handoff catalogue was refused"
	}
	if Handoff.check_catalogue({}, no_kinds).is_ok() or Handoff.check_catalogue({}, kinds.concat(kinds)).is_ok() or Handoff.check_catalogue({}, [file_kind, other_files]).is_ok() or Handoff.check_catalogue({}, List.repeat(link_kind, 17)).is_ok() {
		crash "the authoring catalogue accepted duplicate, empty or oversized kinds"
	}
	for rejected in [
		declaration([doc, file_declaration("clone")]),
		declaration([doc, link_declaration("draft", "other")]),
		declaration([link, link_declaration("clone", "draft")]),
		declaration([link_declaration("BadName", "draft")]),
		declaration([link_declaration("deep", "http")]),
		declaration([link_declaration("deep", "webdraft")]),
		declaration([link_declaration("deep", "draft-9")]),
		declaration(List.repeat(doc, 17)),
		declaration([doc, link]).append(0),
	] {
		if Handoff.read_declaration(rejected).is_ok() {
			crash "the declaration decoder accepted an invalid name, scheme, count, extension or trailing byte"
		}
	}
	{}
}

check_ingress : EngineHost.HostHandle -> {}
check_ingress = |handle| {
	empty = u32(0)
	later_file = u32(1).concat(file_occurrence)
	both = u32(2).concat(file_occurrence).concat(link_occurrence)
	decoded = read(Initial, { record: both, handles: [handle] })
	match decoded {
		Ok(AtStart([Files({ kind: 0, files: [received], refused: { handle_limit: 0, unreadable: 0 } }), Link({ kind: 1, url: Ok("draft:open") })])) => if received.name() != "draft" {
			crash "decoded a different file snapshot"
		}
		_ => crash "initial ingress did not preserve ordered file and link payloads"
	}
	zero_files = u32(1).concat(u32(0)).append(1).concat(List.repeat(0, 12))
	invalid_kind = later_file.set(4, 17) ?? crash "fixture lacks a kind index"
	bad = [
		read(Later, { record: empty, handles: [] }),
		read(Later, { record: both, handles: [handle] }),
		read(Initial, { record: zero_files, handles: [] }),
		read(Later, { record: invalid_kind, handles: [handle] }),
		read(Later, { record: later_file, handles: [] }),
		read(Later, { record: later_file, handles: [handle, handle] }),
		read(Later, { record: later_file, handles: [EngineHost.handle_from_box(Box.box(17039360.U64))] }),
		read(Later, { record: later_file.append(0), handles: [handle] }),
	]
	if bad.any(|value| value.is_ok()) or read(Initial, { record: empty, handles: [] }).is_err() or read(Later, { record: later_file, handles: [handle] }).is_err() {
		crash "the Web ingress decoder disagrees about phase, kind, framing or handles"
	}
	{}
}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	handle = blob({})
	check_declarations((bytes.first() ?? 0) % 2 == 0)
	check_ingress(handle)
	declared = declaration([doc, link])
	record = u32(2).concat(file_occurrence).concat(link_occurrence)
	for variant in [bytes, declared.concat(bytes), declared.take_first((bytes.first() ?? 0).to_u64()).concat(bytes)] {
		match Handoff.read_declaration(variant) {
			Ok(value) if value.kinds.len() > 16 => crash "Web handoff declaration exceeded its kind bound"
			_ => {}
		}
	}
	for variant in [bytes, record.concat(bytes), record.take_first((bytes.first() ?? 0).to_u64()).concat(bytes)] {
		match read(Initial, { record: variant, handles: [handle] }) {
			Ok(AtStart(values)) if values.len() > 4096 => crash "Web handoff ingress exceeded its startup occurrence bound"
			Ok(Later(_)) => crash "initial Web handoff decoded as later"
			_ => {}
		}
	}
	Fuzz.keep
}

FuzzHandoffWireProperty := [].{
	target = Fuzz.target_with({
		name: "handoff-wire",
		generator: Fuzz.raw_bytes,
		examples: [
			Fuzz.saved({ name: "empty", revision: "1", bytes: [] }),
			Fuzz.saved({ name: "truncation-and-invalid-text", revision: "1", bytes: [24, 0, 255, 0, 0, 159, 0, 0] }),
		],
		test,
		show: Str.inspect,
	})
}

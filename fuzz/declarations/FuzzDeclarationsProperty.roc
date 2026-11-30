import engine.Core
import engine.EntryRoutes
import star.Fuzz
import star.Solve

## Independently frame core boot and declaration sections.
le32 : U32 -> List(U8)
le32 = |word| [word.to_u8_wrap(), word.shr_zf_wrap(8).to_u8_wrap(), word.shr_zf_wrap(16).to_u8_wrap(), word.shr_zf_wrap(24).to_u8_wrap()]

section : U8, List(U8) -> List(U8)
section = |tag, body| [tag].concat(le32(body.len().to_u32_wrap())).concat(body)

string : Str -> List(U8)
string = |value| le32(value.count_utf8_bytes().to_u32_wrap()).concat(value.to_utf8())

root_section : List(U8)
root_section = section(13, [0].concat(string("")).concat(string("div")))

path_of : Str -> EntryRoutes.Path
path_of = |value| EntryRoutes.Path.from_str(value) ?? crash "test uses a noncanonical path"

## Check reserved tags, duplicates, size and entry membership through the
## exact same function used by the program's authoring constructor.
check_tag : U8 -> {}
check_tag = |tag| {
	declared = path_of("/note")
	absent = path_of("/absent")
	catalogue = EntryRoutes.make({}, [{ path: declared, route: {} }])
	profile = Deterministic(EntryRoutes.facts(catalogue))
	oversized = List.repeat(0, 65_537)
	checked = {
		valid: Core.check_declaration(profile, [], { section: tag, entries: [declared], bytes: oversized.take_first(65_536) }).is_ok(),
		duplicate: Core.check_declaration(profile, [{ section: tag, bytes: [] }], { section: tag, entries: [], bytes: [] }).is_ok(),
		oversized: Core.check_declaration(profile, [], { section: tag, entries: [], bytes: oversized }).is_ok(),
		missing: Core.check_declaration(profile, [], { section: tag, entries: [absent], bytes: [] }).is_ok(),
	}
	if checked != { valid: tag != 13 and tag != 14, duplicate: False, oversized: False, missing: False } {
		crash "declaration tag ${tag.to_str()} accepted an invalid case or refused a valid one"
	}
	{}
}

## Select a pathname through the real Profile 1 mount and check its startup
## command. Attachment order affects neither entry selection nor key order.
check_path : Str, { fallback : Bool, opaque : List(U8) } -> {}
check_path = |pathname, { fallback, opaque }| {
	left = path_of("/")
	right = path_of("/note")
	entries = EntryRoutes.make({ fallback: if (fallback) Some(left) else None }, [{ path: left, route: 0.U8 }, { path: right, route: 1 }])
	forward = section(5, opaque)
	tail = section(16, [])
	boundary = section(14, [1, 0].concat(le32(0xffffffff)).concat(string(pathname)))
	wire = forward.concat(root_section).concat(boundary).concat(tail)
	decoded = Core.read_boot_raw(wire) ?? crash "valid fresh path boot was refused"
	if decoded.adapter != forward.concat(tail) or decoded.startup != FreshPath(pathname) {
		crash "core boot changed opaque bytes or the fresh pathname"
	}
	expected = if pathname == "/note" {
		Ok(1)
	} else if pathname == "/" or fallback {
		Ok(0)
	} else {
		Err(UnknownEntry(pathname))
	}
	selected = EntryRoutes.select(entries, pathname)
	if selected != expected {
		crash "startup selected an unexpected exact entry or fallback"
	}
	match selected {
		Ok(index) => {
			plain = Core.program_startup_raw({}, entries, { check: |_| {}, view: |route| Core.text(route.to_str()), start: |_| Core.no_store })
			first = Core.with_declaration(plain, { section: 16, bytes: [1], entries: [left] })
			program = Core.with_declaration(first, { section: 5, bytes: [2], entries: [right] })
			driver = Core.driver(program)
			keys = (driver.keys)()
			if keys.take_first(6) != section(5, [2]) or keys.drop_first(keys.len() - 6) != section(16, [1]) {
				crash "declaration sections were not emitted in ascending order"
			}
			(mounted, commands, _) = (driver.init)(wire)
			if commands.take_first(7) != [0, 28, 0].concat(le32(index)) or Core.settled(mounted).is_err() {
				crash "mount command selected an unexpected entry"
			}
		}
		Err(_) => {}
	}
	for invalid in [wire.drop_last(1), forward.concat(boundary).concat(root_section), wire.concat(tail), wire.concat(forward)] {
		if Core.read_boot_raw(invalid).is_ok() {
			crash "boot framing accepted truncation, duplicate tags or an out-of-order section"
		}
	}
	{}
}

test : [DeclMatrix, Bytes(List(U8))] -> Fuzz.Outcome
test = |input| {
	match input {
		DeclMatrix => {
			tags = Solve.enumerate(Solve.u8, |tag| tag.lte(255), 257) ?? crash "declaration solver did not finish its finite tag domain"
			if tags.len() != 256 {
				crash "declaration solver skipped at least one U8 section tag"
			}
			for tag in tags {
				check_tag(tag.value().to_u8_wrap())
			}
			check_path("/absent", { fallback: True, opaque: [] })
			check_path("/absent", { fallback: False, opaque: [] })
		}
		Bytes(bytes) => {
			octet = bytes.first() ?? 0
			check_tag(octet)
			pathname = match octet % 3 {
				0 => "/"
				1 => "/note"
				_ => "/absent"
			}
			check_path(pathname, { fallback: octet >= 128, opaque: bytes.take_first(256) })
			match Core.read_boot_raw(bytes.take_first(512)) {
				Ok(facts) if facts.adapter.len() > bytes.len() => crash "boot decoder created bytes"
				_ => {}
			}
		}
	}
	Fuzz.keep
}

FuzzDeclarationsProperty := [].{
	target = Fuzz.target_with({
		name: "declarations",
		generator: Fuzz.map(Fuzz.raw_bytes, |bytes| Bytes(bytes)),
		examples: [
			Fuzz.example({ name: "all-section-tags", revision: "1", make: || DeclMatrix }),
			Fuzz.example({ name: "opaque-unknown-section-bytes", revision: "1", make: || Bytes([4, 0, 255, 17, 3]) }),
		],
		test,
		show: Str.inspect,
	})
}

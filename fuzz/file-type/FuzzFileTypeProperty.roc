import pf.FileType
import star.Fuzz

Description : { label : Str, mime : Str, extensions : List(Str) }

## A reference grammar as sets of allowed characters. This checks each
## complete descriptor, including whether construction preserved it.
accepted : Description -> Bool
accepted = |description| {
	letters = "abcdefghijklmnopqrstuvwxyz0123456789".to_utf8()
	token = letters.concat("!#$%&'*+-.^_`|~".to_utf8())
	suffix = letters.concat("_-".to_utf8())
	lowercase_media_type = match description.mime.split_on("/") {
		[left, right] => [left, right].all(|part| part != "" and part != "*" and part.to_utf8().all(|byte| token.contains(byte)))
		_ => False
	}
	label_size = description.label.count_utf8_bytes()
	size = description.extensions.len()
	seen = description.extensions.fold(Dict.empty(), |dict, extension| dict.insert(extension, {}))
	label_size >= 1 and label_size <= 128 and
		!description.label.to_utf8().any(|byte| byte < 32) and
			description.mime.count_utf8_bytes() <= 128 and lowercase_media_type and
				size >= 1 and size <= 32 and seen.len() == size and
					description.extensions.all(
						|extension| {
							body = extension.drop_prefix(".")
							extension.starts_with(".") and body.count_utf8_bytes() >= 1 and body.count_utf8_bytes() <= 31 and body.to_utf8().all(|byte| suffix.contains(byte))
						},
					)
}

check_descriptor : Description -> {}
check_descriptor = |description| {
	expected = accepted(description)
	match FileType.make(description) {
		Ok(checked) => if !expected or checked.label() != description.label or checked.mime() != description.mime or checked.extensions() != description.extensions {
			crash "FileType accepted or changed the reference descriptor ${Str.inspect(description)}"
		}
		Err(InvalidFileType(_)) => if expected {
			crash "FileType rejected the reference descriptor ${Str.inspect(description)}"
		}
	}
}

## Exercise valid witnesses as well as malformed Unicode, MIME and suffix
## material by varying each position of an otherwise valid descriptor.
property : List(U8) -> Fuzz.Outcome
property = |bytes| {
	base = { label: "Document", mime: "application/vnd.example+json", extensions: [".doc", ".doc_test"] }
	check_descriptor(base)
	candidate = Str.from_utf8_lossy(bytes.drop_first(1))
	mode = (bytes.first() ?? 0) % 7
	len = ((bytes.get(1) ?? 0).to_u64() % 130)
	description = match mode {
		0 => { ..base, label: candidate }
		1 => { ..base, mime: candidate }
		2 => { ..base, extensions: [".doc", candidate] }
		3 => { ..base, extensions: (0.U64).until(len).fold([], |out, index| out.append(".${index.to_str()}")) }
		4 => { ..base, extensions: [".${Str.repeat("x", len)}"] }
		5 => { ..base, label: Str.repeat("é", len) }
		_ => {
			for byte in (0.U64).until(256) {
				character = Str.from_utf8_lossy([byte.to_u8_wrap()])
				check_descriptor({ ..base, label: character })
				check_descriptor({ ..base, mime: "text/${character}" })
				check_descriptor({ ..base, extensions: [".${character}"] })
			}
			base
		}
	}
	check_descriptor(description)
	Fuzz.keep
}

example : Str, List(U8) -> Fuzz.Example(List(U8))
example = |name, bytes| Fuzz.example({ name, revision: "1", make: || bytes })

FuzzFileTypeProperty := [].{
	target = Fuzz.target_with({
		name: "file-type",
		generator: Fuzz.raw_bytes,
		test: property,
		show: Str.inspect,
		examples: [
			example("empty-label", []),
			example("multibyte-label-at-limit", [5, 64]),
			example("multibyte-label-over-limit", [5, 65]),
			example("label-control", [0, 'a', 31]),
			example("valid-media-type", [1].concat("text/plain".to_utf8())),
			example("media-type-with-uppercase", [1].concat("Text/plain".to_utf8())),
			example("media-type-with-parameter", [1].concat("text/plain;charset=utf-8".to_utf8())),
			example("one-suffix-repeated", [2].concat(".doc".to_utf8())),
			example("thirty-two-suffixes", [3, 32]),
			example("thirty-three-suffixes", [3, 33]),
			example("suffix-at-limit", [4, 31]),
			example("suffix-over-limit", [4, 32]),
			example("every-input-byte-in-each-position", [6]),
		],
	})
}

## A checked file type for open and save pickers and for file handoffs.
## The label is for people. The MIME type and extensions describe the
## same format, including on systems that recognize files by their names.
FileType :: { label : Str, mime : Str, extensions : List(Str) }.{

	## Build a descriptor from a nonempty label of up to 128 UTF-8 bytes
	## with no C0 controls, a lowercase ASCII MIME type of up to 128 bytes,
	## and 1–32 distinct extensions. Each extension starts with a dot and
	## continues with 1–31 lowercase ASCII letters, digits, underscores or
	## hyphens. Invalid text answers `Err(InvalidFileType(reason))`.
	##
	## Open and save pickers offer the type as a hint. Native browser
	## pickers limit the extensions they accept further. They retain the
	## MIME hint and can show only alphanumeric extensions up to 16 bytes,
	## including their dot. File handoffs use the complete descriptor.
	make : { label : Str, mime : Str, extensions : List(Str) } -> Try(FileType, [InvalidFileType(Str)])
	make = |{ label: called, mime: media, extensions: suffixes }| {
		if called.is_empty() or called.count_utf8_bytes() > 128 or called.to_utf8().any(|byte| byte < 32) {
			return Err(InvalidFileType("the label must be 1–128 UTF-8 bytes with no C0 control characters"))
		}
		if media.count_utf8_bytes() > 128 or !is_mime_type(media) {
			return Err(InvalidFileType("the MIME type must be a lowercase ASCII type/subtype of at most 128 bytes"))
		}
		if suffixes.is_empty() or suffixes.len() > 32 {
			return Err(InvalidFileType("a file type must have 1–32 extensions"))
		}
		var $seen = []
		for extension in suffixes {
			if !is_extension(extension) {
				return Err(InvalidFileType("the extension ${Str.inspect(extension)} must be a dot followed by 1–31 lowercase ASCII letters, digits, underscores or hyphens"))
			}
			if $seen.contains(extension) {
				return Err(InvalidFileType("the extension ${Str.inspect(extension)} is listed twice"))
			}
			$seen = $seen.append(extension)
		}
		Ok(FileType.({ label: called, mime: media, extensions: suffixes }))
	}

	## The label shown to the user by a chooser that supports custom labels.
	label : FileType -> Str
	label = |FileType.(kind)| kind.label

	## The lowercase MIME type associated with the format.
	mime : FileType -> Str
	mime = |FileType.(kind)| kind.mime

	## The format's complete set of extensions, with their leading dots.
	extensions : FileType -> List(Str)
	extensions = |FileType.(kind)| kind.extensions

	## Equal when the label, MIME type and ordered extensions match.
	is_eq : _
}

is_lower_alphanumeric : U8 -> Bool
is_lower_alphanumeric = |byte| (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9')

is_mime_token : Str -> Bool
is_mime_token = |text| !text.is_empty() and text != "*" and text.to_utf8().all(|byte| is_lower_alphanumeric(byte) or "!#$%&'*+-.^_`|~".to_utf8().contains(byte))

is_mime_type : Str -> Bool
is_mime_type = |text| match text.split_on("/") {
	[type, subtype] => is_mime_token(type) and is_mime_token(subtype)
	_ => False
}

is_extension : Str -> Bool
is_extension = |text| match text.to_utf8() {
	['.', first, .. as tail] => tail.len() <= 30 and is_extension_byte(first) and tail.all(is_extension_byte)
	_ => False
}

is_extension_byte : U8 -> Bool
is_extension_byte = |byte| is_lower_alphanumeric(byte) or byte == '_' or byte == '-'

## A descriptor keeps its label, media type and complete extension hints.
expect {
	kind = FileType.make({ label: "Données", mime: "application/vnd.example+json", extensions: [".example_data", ".ex-1"] })?
	{ label: kind.label(), mime: kind.mime(), extensions: kind.extensions() } ==
		{ label: "Données", mime: "application/vnd.example+json", extensions: [".example_data", ".ex-1"] }
}

## File type checks count UTF-8 bytes and admit the full suffix range.
expect {
	props = { label: Str.repeat("é", 64), mime: "application/x", extensions: [".${Str.repeat("a", 31)}"] }
	[
		FileType.make(props).is_ok(),
		FileType.make({ ..props, label: "${props.label}a" }).is_ok(),
		FileType.make({ ..props, extensions: [".${Str.repeat("a", 32)}"] }).is_ok(),
	] == [True, False, False]
}

## Controls, malformed media types, repeated extensions and empty suffixes
## are refused where a descriptor is built.
expect {
	props = { label: "Plain", mime: "text/plain", extensions: [".txt"] }
	[
		FileType.make({ ..props, label: "Plain\nText" }).is_ok(),
		FileType.make({ ..props, mime: "Text/plain" }).is_ok(),
		FileType.make({ ..props, mime: "text/" }).is_ok(),
		FileType.make({ ..props, mime: "text/plain;charset=utf-8" }).is_ok(),
		FileType.make({ ..props, extensions: [".txt", ".txt"] }).is_ok(),
		FileType.make({ ..props, extensions: ["."] }).is_ok(),
		FileType.make({ ..props, extensions: [] }).is_ok(),
	] == List.repeat(False, 7)
}

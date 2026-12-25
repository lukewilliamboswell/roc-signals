import engine.EngineHost
import engine.WireCodec
import FileInternal
import WorkerRuntime

## The Web worker codec specialization. The generic CBOR codec knows only
## handles and the scope the receiving instance supplies.
FileWire := [].{

	## The receiving context a Web wire codec uses to interpret an attached file.
	Scope : FileInternal.Scope

	## The codec constraints for encoding and decoding a value with Web file attachments.
	a.Sendable :
		where [
			a.encoder_for : WireCodec.Format -> (a, WireCodec.Enc(FileInternal.Scope) -> Try(WireCodec.Enc(FileInternal.Scope), [])),
			a.parser_for : WireCodec.Format -> (WireCodec.State(FileInternal.Scope) -> Try({ value : a, rest : WireCodec.State(FileInternal.Scope) }, WireCodec.Error)),
		]

	## Return the typed Web attachments used by the existing worker envelope.
	encode_with_files : Str, a, WireCodec.KeyOrder -> Try({ bytes : List(U8), files : List(FileInternal.File) }, [TooDeep, NanKeys])
		where [a.Sendable]
	encode_with_files = |name, value, order| WireCodec.encode_with_handles(name, value, order, FileInternal.no_scope).map_ok(|{ bytes, handles }| { bytes, files: handles.map(FileInternal.attachment_file) })

	## Decode the files of a worker job using the receiving instance's scopes.
	decode_with_held : List(U8), List(FileInternal.File) -> Try(a, WireCodec.Error)
		where [a.Sendable]
	decode_with_held = |bytes, files| WireCodec.decode_with_handles(bytes, files.map(FileInternal.wire_attachment), FileInternal.no_scope)
}

## A writable file crosses with its Blob only. Decoding it keeps the
## original snapshot readable and drops write authority.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	target = EngineHost.handle_from_box(Box.box(0x1040001.U64))
	header = [1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0]
	payload = header.concat([1, 0, 0, 0, 'a', 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0])
	file = (FileInternal.decode_snapshots(payload, [blob, target])?).first()?
	sent = FileWire.encode_with_files("wire file", { file: file }, AsGiven)?
	back : { file : FileInternal.File }
	back = FileWire.decode_with_held(sent.bytes, sent.files)?
	[sent.files.len() == 1, file != back.file, back.file == file.read_only(), back.file.save_target().is_err()] == List.repeat(True, 4)
}

## A payload and the files beside it, for a value within the bound.
held : a -> { bytes : List(U8), files : List(FileInternal.File) } where [a.FileWire.Sendable]
held = |value| match FileWire.encode_with_files("wire unit", value, AsGiven) {
	Ok(encoded) => encoded
	Err(TooDeep) => crash "internal: a platform test's value is nested past the bound"
	Err(NanKeys) => crash "internal: a platform test's value holds two NaN keys in one dictionary"
}

## A chain of tags with two payloads, each holding a file.
Paired := [Pair(Paired, FileInternal.File), Unpaired].{
	parser_for : _
	encoder_for : _
	is_eq : _
}

## A chain of one-payload tags holding a file at its end.
Filed := [In(Filed), Doc(FileInternal.File)].{
	parser_for : _
	encoder_for : _
	is_eq : _
}

## `levels` nested `Pair`s, each holding `file`.
paired : U64, FileInternal.File -> Paired
paired = |levels, file| {
	var $value = Paired.Unpaired
	for _ in (0.U64).until(levels) {
		$value = Paired.Pair($value, file)
	}
	$value
}

## A file inside `levels` nested `In`s and its own `Doc`.
filed : U64, FileInternal.File -> Filed
filed = |levels, file| {
	var $value = Filed.Doc(file)
	for _ in (0.U64).until(levels) {
		$value = Filed.In($value)
	}
	$value
}

## Files travel beside the payload as handles: decoding with the handle list
## gives each file the handle at its place with the name, type and range the
## payload carries, and a payload naming a file that is not there, or a
## range outside its file, is refused.
expect {
	file = |token, parts| match FileInternal.placed_file(FileInternal.held_file(Box.box(0x1010000.U64 + token)), parts) {
		Ok(f) => f
		Err(_) => crash "internal: FileWire.expect: a range outside its file"
	}
	a = file(1, { name: "a.bin", mime: "", size: 10, start: 4, len: 3 })
	b = file(2, { name: "b.txt", mime: "text/plain", size: 0, start: 0, len: 0 })
	sent = held({ note: "x", docs: [a, b] })
	back : Try({ note : Str, docs : List(FileInternal.File) }, WireCodec.Error)
	back = FileWire.decode_with_held(sent.bytes, sent.files)
	missing : Try({ note : Str, docs : List(FileInternal.File) }, WireCodec.Error)
	missing = FileWire.decode_with_held(sent.bytes, sent.files.take_first(1))
	outside = FileInternal.placed_file(FileInternal.held_file(Box.box(0x1010003.U64)), { name: "c", mime: "", size: 4, start: 2, len: 3 })
	back == Ok({ note: "x", docs: [a, b] }) and missing.is_err() and outside.is_err()
}

## Each file a payload holds is one entry of the list beside its bytes, in
## a record with an absent optional field too: the encoder that came before
## CBOR listed such a record's files twice, so 9 of them made 18 entries and
## an answer of 9 to 16 was refused at the 16-file bound. Now 9 and 16 files
## make 9 and 16 entries, an answer of 16 is within the bound (17 is past
## it, which the worker layer answers as `TooManyFiles`), and two
## occurrences of one file are still two entries.
expect {
	file = |token| match FileInternal.placed_file(FileInternal.held_file(Box.box(0x1010000.U64 + token)), { name: "f${token.to_str()}", mime: "", size: 8, start: 0, len: 8 }) {
		Ok(f) => f
		Err(_) => crash "internal: FileWire.expect: a range outside its file"
	}
	docs = |count| {
		var $docs = []
		for token in (1.U64).until(count + 1) {
			$docs = $docs.append({ doc: file(token), note: Err(Missing) })
		}
		$docs
	}
	listed = |count| {
		value : List({ doc : FileInternal.File, note : Try(Str, [Missing]) })
		value = docs(count)
		sent = held(value)
		back : Try(List({ doc : FileInternal.File, note : Try(Str, [Missing]) }), WireCodec.Error)
		back = FileWire.decode_with_held(sent.bytes, sent.files)
		if (back == Ok(value)) sent.files else []
	}
	twice = held([file(1), file(1)])
	answered = WorkerRuntime.task_answer("wire unit", [], listed(16))
	listed(9).len() == 9 and listed(16).len() == 16 and listed(17).len() == 17 and twice.files.len() == 2 and answered.len() == 4 + 8 * 16
}

## An attached resource counts as one level of its own. It fits inside
## 127 counted levels, and a leaf inside 128 is refused.
expect {
	file = match FileInternal.placed_file(FileInternal.held_file(Box.box(0x1010001.U64)), { name: "a.bin", mime: "", size: 2, start: 0, len: 2 }) {
		Ok(f) => f
		Err(_) => crash "internal: FileWire.expect: a range outside its file"
	}
	filed_at = held(filed(126, file))
	filed_back : Try(Filed, WireCodec.Error)
	filed_back = FileWire.decode_with_held(filed_at.bytes, filed_at.files)
	paired_at = held(paired(127, file))
	paired_back : Try(Paired, WireCodec.Error)
	paired_back = FileWire.decode_with_held(paired_at.bytes, paired_at.files)
	actual =
		\\filed: ${Str.inspect([filed_back == Ok(filed(126, file)), filed_at.files.len() == 1, FileWire.encode_with_files("wire unit", filed(127, file), AsGiven) == Err(TooDeep)])}
		\\paired: ${Str.inspect([paired_back == Ok(paired(127, file)), paired_at.files.len() == 127, FileWire.encode_with_files("wire unit", paired(128, file), AsGiven) == Err(TooDeep)])}
	expected =
		\\filed: [True, True, True]
		\\paired: [True, True, True]
	actual == expected
}

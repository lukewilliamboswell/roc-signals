import engine.EngineHost
import engine.WorkerCodec
import FileInternal

## The Web worker codec specialization. The generic CBOR codec knows only
## handles and the scope the receiving instance supplies.
FileWire := [].{
	Scope : FileInternal.Scope

	a.Sendable :
		where [
			a.encoder_for : WorkerCodec.Format -> (a, WorkerCodec.Enc(FileInternal.Scope) -> Try(WorkerCodec.Enc(FileInternal.Scope), [])),
			a.parser_for : WorkerCodec.Format -> (WorkerCodec.State(FileInternal.Scope) -> Try({ value : a, rest : WorkerCodec.State(FileInternal.Scope) }, WorkerCodec.Error)),
		]

	## Return the typed Web attachments used by the existing worker envelope.
	encode_with_files : Str, a -> Try({ bytes : List(U8), files : List(FileInternal.File) }, [TooDeep, NanKeys])
		where [a.Sendable]
	encode_with_files = |name, value| WorkerCodec.encode_with_handles(name, value).map_ok(|{ bytes, handles }| { bytes, files: handles.map(FileInternal.attachment_file) })

	## Decode the files of a worker job using the receiving instance's scopes.
	decode_with_held : List(U8), List(FileInternal.File) -> Try(a, WorkerCodec.Error)
		where [a.Sendable]
	decode_with_held = |bytes, files| WorkerCodec.decode_with_handles(bytes, files.map(FileInternal.wire_attachment))
}

## A writable file crosses with its Blob only. Decoding it keeps the
## original snapshot readable and drops write authority.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	target = EngineHost.handle_from_box(Box.box(0x1040001.U64))
	header = [1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0]
	payload = header.concat([1, 0, 0, 0, 'a', 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0])
	file = (FileInternal.decode_snapshots(payload, [blob, target])?).first()?
	sent = FileWire.encode_with_files("wire file", { file: file })?
	back : { file : FileInternal.File }
	back = FileWire.decode_with_held(sent.bytes, sent.files)?
	[sent.files.len() == 1, file != back.file, back.file == file.read_only(), back.file.save_target().is_err()] == List.repeat(True, 4)
}

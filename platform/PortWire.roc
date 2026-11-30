import engine.EngineHost
import FileInternal
import PortJson
import WebServiceWire

## Port messages retain their typed File references until the engine hands
## their tokens to the Web executor. Only the readable ranges cross.
PortWire := [].{

	## Service command kind for a typed port send.
	command : U16
	command = 107

	## Service command kind for a send refused before transport.
	unsent : U16
	unsent = 108

	## Service request kind for one port answer.
	call : U16
	call = 9

	## Service request kind for a port subscription that can report multiple messages.
	subscribe : U16
	subscribe = 10

	## Encode a request's message in a platform payload and its Blob handles
	## in their corresponding order. A token's kind and identity are in the
	## generic envelope; only ranges belong to the port's body.
	sent : Str, PortJson.Message -> { payload : List(U8), handles : List(EngineHost.HostHandle) }
	sent = |name, { json, blobs, files }| {
		head = WebServiceWire.put_u32(WebServiceWire.put_str(WebServiceWire.put_str([], name), json), blobs.len().to_u32_wrap())
		var $bytes = head
		for blob in blobs {
			$bytes = WebServiceWire.put_u32($bytes, blob.len().to_u32_wrap()).concat(blob)
		}
		$bytes = WebServiceWire.put_u32($bytes, files.len().to_u32_wrap())
		var $handles = []
		for file in files {
			{ start, len, .. } = FileInternal.file_parts(file)
			$handles = $handles.append(FileInternal.blob_handle(file))
			$bytes = put_u64(put_u64($bytes, start), len)
		}
		{ payload: $bytes, handles: $handles }
	}

	## Decode the declared port name and where its operands begin.
	read_name : List(U8) -> Try(Str, Str)
	read_name = |payload| str(payload, 0).map_ok(|(name, _)| name)

	## Read the Web bytes and ordinary Blob handles of an answer. A reply
	## cannot carry a directory entry or a SaveTarget.
	answer : List(U8), List(EngineHost.HostHandle) -> Try(PortJson.Message, Str)
	answer = |bytes, handles| {
		(json, after_json) = str(bytes, 0)?
		count = u32(bytes, after_json)?.to_u64()
		var $at = after_json + 4
		var $blobs = []
		while $blobs.len() < count {
			length = u32(bytes, $at)?.to_u64()
			start = $at + 4
			if length > bytes.len() - start {
				return Err("truncated port answer blob")
			}
			$blobs = $blobs.append(bytes.sublist({ start, len: length }))
			$at = start + length
		}
		file_count = u32(bytes, $at)?.to_u64()
		if file_count != handles.len() {
			return Err("port answer file count differs from its staged handles")
		}
		$at = $at + 4
		var $files = []
		for handle in handles {
			if FileInternal.handle_kind(handle) != 1 {
				return Err("a port answer expects a Blob handle")
			}
			size = u64(bytes, $at)?
			(name, after_name) = str(bytes, $at + 8)?
			(mime, after_mime) = str(bytes, after_name)?
			file = FileInternal.blob_snapshot(handle, { size, name, mime })
			$files = $files.append(file)
			$at = after_mime
		}
		if $at != bytes.len() {
			return Err("trailing port answer bytes")
		}
		Ok({ json, blobs: $blobs, files: $files })
	}
}

put_u64 : List(U8), U64 -> List(U8)
put_u64 = |bytes, value| WebServiceWire.put_u32(WebServiceWire.put_u32(bytes, value.to_u32_wrap()), value.shr_zf_wrap(32).to_u32_wrap())

u32 : List(U8), U64 -> Try(U32, Str)
u32 = |bytes, at| match bytes.sublist({ start: at, len: 4 }) {
	[a, b, c, d] => Ok(a.to_u32() + b.to_u32().shl_wrap(8) + c.to_u32().shl_wrap(16) + d.to_u32().shl_wrap(24))
	_ => Err("truncated port length")
}

u64 : List(U8), U64 -> Try(U64, Str)
u64 = |bytes, at| Ok(u32(bytes, at)?.to_u64() + u32(bytes, at + 4)?.to_u64().shl_wrap(32))

str : List(U8), U64 -> Try((Str, U64), Str)
str = |bytes, at| {
	count = u32(bytes, at)?.to_u64()
	start = at + 4
	if count > bytes.len() - start {
		return Err("short port text")
	}
	text = Str.from_utf8(bytes.sublist({ start, len: count })) ? |_| "invalid port UTF-8"
	Ok((text, start + count))
}

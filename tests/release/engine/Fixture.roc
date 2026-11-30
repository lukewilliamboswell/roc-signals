import engine.Engine
import engine.EngineHost
import engine.WorkerCodec

## A downstream platform chooses its own listener payload, opaque
## declaration and resource attachment metadata.
Fixture := [].{
	program : Engine.Program({})
	program = EngineHost.with_declaration(
		EngineHost.program_raw(
			{},
			|_| Engine.state(
				"",
				|field| Engine.element(
					"div",
					[
						Engine.on("input", field.set_value(|_, value| value)),
						EngineHost.on_handles(
							{
								event: "drop",
								kind: 2,
								policy: {},
								decode: |payload, handles| match (payload, handles) {
									([1], [handle]) => Ok(handle.token())
									_ => Err("fixture needs one boxed resource")
								},
							},
							field.set_value(|_, token| token.to_str()),
						),
					],
					[Engine.text_s(field.signal())],
				),
			),
		),
		{ section: 42, entries: [], bytes: "fixture".to_utf8() },
	)

	## An attachment index resolves to the receiving instance's box and
	## platform-owned scope. The metadata in the item stays unchanged.
	wire_check : {} -> {}
	wire_check = |_| {
		before = Attached.{ resource: EngineHost.handle_from_box(Box.box(7.U64)), label: "fixture", origin: Sent }
		encoded = WorkerCodec.encode_with_handles("fixture", before) ?? crash "fixture resource did not encode"
		if encoded.handles.map(|slot| slot.handle.token()) != [7] {
			crash "encoder lost a fixture handle"
		}
		after : Attached
		after = WorkerCodec.decode_with_handles(encoded.bytes, [{ handle: EngineHost.handle_from_box(Box.box(8.U64)), scope: Received }]) ?? crash "fixture resource did not decode"
		if after.label != "fixture" or after.resource.token() != 8 or after.origin != Received {
			crash "decoder did not supply the receiving scope and box"
		}
		{}
	}
}

Origin : [Sent, Received]

Attached := { resource : EngineHost.HostHandle, label : Str, origin : Origin }.{
	encoder_for : WorkerCodec.Format -> (Attached, WorkerCodec.Enc(Origin) -> Try(WorkerCodec.Enc(Origin), []))
	encoder_for = |format| |value, writer| WorkerCodec.Format.encode_handle(
		format,
		{ attachment: { handle: value.resource, scope: value.origin }, metadata: [Text(value.label)] },
		writer,
	)

	parser_for : WorkerCodec.Format -> (WorkerCodec.State(Origin) -> Try({ value : Attached, rest : WorkerCodec.State(Origin) }, WorkerCodec.Error))
	parser_for = |format| |reader| {
		{ value: { attachment, metadata }, rest } = WorkerCodec.Format.parse_handle(format, { fields: [Text], state: reader })?
		match metadata {
			[Text(label)] => Ok({ value: Attached.{ resource: attachment.handle, label, origin: attachment.scope }, rest })
			_ => Err(WorkerCodec.Format.invalid_value(format, rest))
		}
	}
}

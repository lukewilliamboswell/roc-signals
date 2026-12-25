import engine.Engine
import engine.EngineHost
import engine.WireCodec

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
		encoded = WireCodec.encode_with_handles("fixture", before, AsGiven, Sent) ?? crash "fixture resource did not encode"
		if encoded.handles.map(|slot| (WireCodec.attachment_data(slot)).handle.token()) != [7] {
			crash "encoder lost a fixture handle"
		}
		after : Attached
		after = WireCodec.decode_with_handles(encoded.bytes, [WireCodec.hold_attachment({ handle: EngineHost.handle_from_box(Box.box(8.U64)), scope: Received })], Sent) ?? crash "fixture resource did not decode"
		if after.label != "fixture" or after.resource.token() != 8 or after.origin != Received {
			crash "decoder did not supply the receiving scope and box"
		}
		{}
	}
}

Origin : [Sent, Received]

Attached := { resource : EngineHost.HostHandle, label : Str, origin : Origin }.{
	encoder_for : WireCodec.Format -> (Attached, WireCodec.Enc(Origin) -> Try(WireCodec.Enc(Origin), []))
	encoder_for = |format| |value, writer| WireCodec.Format.encode_handle(
		format,
		{ attachment: WireCodec.hold_attachment({ handle: value.resource, scope: value.origin }), metadata: [Text(value.label)] },
		writer,
	)

	parser_for : WireCodec.Format -> (WireCodec.State(Origin) -> Try({ value : Attached, rest : WireCodec.State(Origin) }, WireCodec.Error))
	parser_for = |format| |reader| {
		{ value: { attachment, metadata }, rest } = WireCodec.Format.parse_handle(format, { fields: [Text], state: reader })?
		match metadata {
			[Text(label)] => {
				{ handle, scope } = WireCodec.attachment_data(attachment)
				Ok({ value: Attached.{ resource: handle, label, origin: scope }, rest })
			}
			_ => Err(WireCodec.Format.invalid_value(format, rest))
		}
	}
}

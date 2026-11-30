import Services
import cbor.Cbor

## The engine's payload codec for transfer between instances of one module.
## CBOR owns item grammar, preferred numeric forms, container checks and map
## ordering. Attachments travel as opaque handles with platform-typed scope.
## The CBOR item names their position and carries platform metadata.
WireCodec := [].{

	## A platform handle with the typed context the platform assigned.
	## A receiving instance supplies its own handle and context for each slot.
	Attachment(scope) :: AttachmentData(scope).{

		## Compare the attachment's handle and the context supplied by its platform.
		is_eq : _
	}

	## The platform supplies both the held handle and its receiving context.
	AttachmentData(scope) : { handle : Services.HostHandle, scope : scope }

	## Own the attachment for a payload slot in the originating or receiving
	## instance. Only platform adapters construct the handle and scope.
	hold_attachment : AttachmentData(scope) -> Attachment(scope)
	hold_attachment = |data| Attachment.(data)

	## Resolve a slot for the receiving platform. Its app-facing codec
	## forwards only the opaque attachment.
	attachment_data : Attachment(scope) -> AttachmentData(scope)
	attachment_data = |Attachment.(data)| data

	## Inline fields a platform attaches to a resource reference. A
	## platform chooses the field count and kinds when it declares a codec.
	Field : [Number(U64), Text(Str), Bytes(List(U8))]

	## The metadata shapes a platform's attachment reader expects, in wire order.
	FieldKind : [Number, Text, Bytes]

	## A malformed payload's byte position, or a missing required field name.
	Error : [InvalidCbor(U64), MissingRequiredField(Str)]

	## One value's opaque encoder state. Custom codecs pass it to the supplied
	## item writer; they neither construct it nor retain an earlier state.
	##
	## `Enc`, `Items` and `State` are opaque, so an application can name them
	## and can neither build nor open them, and each wraps a transparent body
	## that only this module names, rather than being the record itself. An
	## opaque record with a function anywhere in its fields (including effects stored in
	## a platform's attachment scope) loses its unique hold on the writer or
	## the value being decoded at every item under `--opt=speed` and
	## `--opt=size`: each append copies the whole output, quadratic in the
	## payload. The same state behind a transparent body is updated in place.
	## This is a compiler defect
	## (https://github.com/roc-lang/roc/issues/13081); each body goes back
	## into its opaque type once the compiler is fixed.
	Enc(scope) :: EncBody(scope)

	## The writer and the handles met so far, behind `Enc`.
	EncBody(scope) := { writer : Cbor.Writer, held : Held(scope) }

	## What an encode carries beside its writer: the handles met so far, how
	## many containers enclose the item being written, whether a container
	## was met at the nesting bound (`max_nesting`), whether the innermost
	## open dictionary already has a NaN key (`nan_key`), and whether one was
	## met with a second (`nan_keys`, see `encode_key_f64`).
	Held(scope) : { handles : List(WireCodec.Attachment(scope)), depth : U64, over : Bool, nan_key : Bool, nan_keys : Bool }

	## An open list, tuple or tag's accumulator. Its add callback creates an
	## Enc for each value. These are different states: a container cannot be
	## used where its next item writer is required.
	Items(scope) :: ItemsBody(scope)

	## The open container and the handles met so far, behind `Items`.
	ItemsBody(scope) := { container : Cbor.Container, held : Held(scope) }

	## The opaque accumulator supplied to a record's field callback.
	Fields(scope) : Items(scope)

	## The opaque accumulator supplied to a dictionary's entry callback.
	Entries(scope) : Items(scope)

	## One checked payload's cursor and accompanying owned file values, and
	## the dictionaries the parse has open, innermost last.
	## Custom parsers return the next cursor and never open its representation.
	State(scope) :: StateBody(scope)

	## The reader's configuration, cursor, the handles handed to it and the
	## open dictionaries, behind `State`.
	StateBody(scope) := { cbor : Cbor, reader : Cbor.Reader, handles : List(WireCodec.Attachment(scope)), dicts : Dicts }

	## A dictionary a parse has opened: the keys it still has to read, and
	## the sign of a float zero key it has read. Builtin float equality makes
	## `0.0` and `-0.0` one key, so a dictionary holding both is refused
	## rather than losing an entry (https://github.com/roc-lang/roc/issues/13057).
	OpenDict : { keys : [Left(U64), UntilDone], zero : [Unseen, Positive, Negative] }

	## The dictionaries a parse has open: the innermost one beside the list
	## of those around it, innermost last. Counting a key changes only the
	## innermost, a plain value, so a key touches no list; the list changes
	## only where one dictionary opens inside another or closes. With none
	## open, `inner` counts no keys (`Left(0)`).
	Dicts : { inner : OpenDict, outer : List(OpenDict) }

	## The opaque format each derived or handwritten codec dispatches on. Its
	## hooks forward representation work to the pinned CBOR implementation.
	## It holds nothing: a write's rules travel in its writer and a read's in
	## its parser state.
	Format :: {}.{

		## Reject a value that does not belong to the expected derived type.
		invalid_value : Format, State(scope) -> Error
		invalid_value = |_, state| Cbor.invalid_value(config_of(state), reader_of(state))

		## The missing required field, as the CBOR reader names one.
		missing_field : Format, Str -> Error
		missing_field = |_, name| MissingRequiredField(name)

		## A field's key is its Roc name: the writer and the reader both use
		## roc-cbor's default snake_case field names.
		rename_field : Format, Str -> Str
		rename_field = |_, name| name

		## Write one Str item while moving the accompanying handles unchanged.
		encode_str : Str, Enc(scope) -> Try(Enc(scope), [])
		encode_str = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_str(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one Str using the checked cursor and this payload's strict rules.
		parse_str : Format, State(scope) -> Try({ value : Str, rest : State(scope) }, Error)
		parse_str = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_str(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one Bool item while moving the accompanying handles unchanged.
		encode_bool : Bool, Enc(scope) -> Try(Enc(scope), [])
		encode_bool = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_bool(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one Bool using the checked cursor and this payload's strict rules.
		parse_bool : Format, State(scope) -> Try({ value : Bool, rest : State(scope) }, Error)
		parse_bool = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_bool(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one U8 item while moving the accompanying handles unchanged.
		encode_u8 : U8, Enc(scope) -> Try(Enc(scope), [])
		encode_u8 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_u8(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one U8 using the checked cursor and this payload's strict rules.
		parse_u8 : Format, State(scope) -> Try({ value : U8, rest : State(scope) }, Error)
		parse_u8 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_u8(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one I8 item while moving the accompanying handles unchanged.
		encode_i8 : I8, Enc(scope) -> Try(Enc(scope), [])
		encode_i8 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_i8(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one I8 using the checked cursor and this payload's strict rules.
		parse_i8 : Format, State(scope) -> Try({ value : I8, rest : State(scope) }, Error)
		parse_i8 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_i8(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one U16 item while moving the accompanying handles unchanged.
		encode_u16 : U16, Enc(scope) -> Try(Enc(scope), [])
		encode_u16 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_u16(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one U16 using the checked cursor and this payload's strict rules.
		parse_u16 : Format, State(scope) -> Try({ value : U16, rest : State(scope) }, Error)
		parse_u16 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_u16(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one I16 item while moving the accompanying handles unchanged.
		encode_i16 : I16, Enc(scope) -> Try(Enc(scope), [])
		encode_i16 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_i16(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one I16 using the checked cursor and this payload's strict rules.
		parse_i16 : Format, State(scope) -> Try({ value : I16, rest : State(scope) }, Error)
		parse_i16 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_i16(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one U32 item while moving the accompanying handles unchanged.
		encode_u32 : U32, Enc(scope) -> Try(Enc(scope), [])
		encode_u32 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_u32(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one U32 using the checked cursor and this payload's strict rules.
		parse_u32 : Format, State(scope) -> Try({ value : U32, rest : State(scope) }, Error)
		parse_u32 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_u32(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one I32 item while moving the accompanying handles unchanged.
		encode_i32 : I32, Enc(scope) -> Try(Enc(scope), [])
		encode_i32 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_i32(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one I32 using the checked cursor and this payload's strict rules.
		parse_i32 : Format, State(scope) -> Try({ value : I32, rest : State(scope) }, Error)
		parse_i32 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_i32(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one U64 item while moving the accompanying handles unchanged.
		encode_u64 : U64, Enc(scope) -> Try(Enc(scope), [])
		encode_u64 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_u64(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one U64 using the checked cursor and this payload's strict rules.
		parse_u64 : Format, State(scope) -> Try({ value : U64, rest : State(scope) }, Error)
		parse_u64 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_u64(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one I64 item while moving the accompanying handles unchanged.
		encode_i64 : I64, Enc(scope) -> Try(Enc(scope), [])
		encode_i64 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_i64(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one I64 using the checked cursor and this payload's strict rules.
		parse_i64 : Format, State(scope) -> Try({ value : I64, rest : State(scope) }, Error)
		parse_i64 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_i64(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one U128 item while moving the accompanying handles unchanged.
		encode_u128 : U128, Enc(scope) -> Try(Enc(scope), [])
		encode_u128 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_u128(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one U128 using the checked cursor and this payload's strict rules.
		parse_u128 : Format, State(scope) -> Try({ value : U128, rest : State(scope) }, Error)
		parse_u128 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_u128(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one I128 item while moving the accompanying handles unchanged.
		encode_i128 : I128, Enc(scope) -> Try(Enc(scope), [])
		encode_i128 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_i128(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one I128 using the checked cursor and this payload's strict rules.
		parse_i128 : Format, State(scope) -> Try({ value : I128, rest : State(scope) }, Error)
		parse_i128 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_i128(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one F32 item while moving the accompanying handles unchanged.
		encode_f32 : F32, Enc(scope) -> Try(Enc(scope), [])
		encode_f32 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_f32(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one F32 using the checked cursor and this payload's strict rules.
		parse_f32 : Format, State(scope) -> Try({ value : F32, rest : State(scope) }, Error)
		parse_f32 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_f32(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one F64 item while moving the accompanying handles unchanged.
		encode_f64 : F64, Enc(scope) -> Try(Enc(scope), [])
		encode_f64 = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_f64(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one F64 using the checked cursor and this payload's strict rules.
		parse_f64 : Format, State(scope) -> Try({ value : F64, rest : State(scope) }, Error)
		parse_f64 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_f64(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Write one Dec item while moving the accompanying handles unchanged.
		encode_dec : Dec, Enc(scope) -> Try(Enc(scope), [])
		encode_dec = |value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_dec(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read one Dec using the checked cursor and this payload's strict rules.
		parse_dec : Format, State(scope) -> Try({ value : Dec, rest : State(scope) }, Error)
		parse_dec = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_dec(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Let CBOR open a list and count each callback item. The attachment list moves
		## through each callback with its writer, including nested containers.
		encode_list : Enc(scope), U64, (Items(scope), (Items(scope), (Enc(scope) -> Try(Enc(scope), err)) -> Try(Items(scope), err)) -> Try(Items(scope), err)) -> Try(Enc(scope), err)
		encode_list = |Enc.(EncBody.({ writer: output, held })), count, write| if held.depth >= max_nesting {
			too_deep(output, held)
		} else {
			outer = held.depth
			Cbor.encode_list_carry(
				{ writer: output, state: { ..held, depth: held.depth + 1 } },
				count,
				|items, add| write(
					Items.(ItemsBody.{ container: items.container, held: items.state }),
					|Items.(ItemsBody.({ container: item_container, held: item_held })), write_value| add({ container: item_container, state: item_held }, |entry| write_value(Enc.(EncBody.{ writer: entry.writer, held: entry.state })).map_ok(|Enc.(EncBody.({ writer: done_writer, held: done_held }))| { writer: done_writer, state: done_held })).map_ok(|done| Items.(ItemsBody.{ container: done.container, held: done.state })),
				).map_ok(|Items.(ItemsBody.({ container: done_container, held: done_held }))| { container: done_container, state: done_held }),
			).map_ok(|done| Enc.(EncBody.{ writer: done.writer, held: { ..done.state, depth: outer } }))
		}

		## Let CBOR open a tuple and count each callback item. The attachment list moves
		## through each callback with its writer, including nested containers.
		encode_tuple : Enc(scope), U64, (Items(scope), (Items(scope), (Enc(scope) -> Try(Enc(scope), err)) -> Try(Items(scope), err)) -> Try(Items(scope), err)) -> Try(Enc(scope), err)
		encode_tuple = |Enc.(EncBody.({ writer: output, held })), count, write| if held.depth >= max_nesting {
			too_deep(output, held)
		} else {
			outer = held.depth
			Cbor.encode_tuple_carry(
				{ writer: output, state: { ..held, depth: held.depth + 1 } },
				count,
				|items, add| write(
					Items.(ItemsBody.{ container: items.container, held: items.state }),
					|Items.(ItemsBody.({ container: item_container, held: item_held })), write_value| add({ container: item_container, state: item_held }, |entry| write_value(Enc.(EncBody.{ writer: entry.writer, held: entry.state })).map_ok(|Enc.(EncBody.({ writer: done_writer, held: done_held }))| { writer: done_writer, state: done_held })).map_ok(|done| Items.(ItemsBody.{ container: done.container, held: done.state })),
				).map_ok(|Items.(ItemsBody.({ container: done_container, held: done_held }))| { container: done_container, state: done_held }),
			).map_ok(|done| Enc.(EncBody.{ writer: done.writer, held: { ..done.state, depth: outer } }))
		}

		## Let CBOR open a tag and count each callback item. The attachment list moves
		## through each callback with its writer, including nested containers.
		encode_tag : Enc(scope), Str, U64, (Items(scope), (Items(scope), (Enc(scope) -> Try(Enc(scope), err)) -> Try(Items(scope), err)) -> Try(Items(scope), err)) -> Try(Enc(scope), err)
		encode_tag = |Enc.(EncBody.({ writer: output, held })), name, count, write| if count > 0 and held.depth >= max_nesting {
			too_deep(output, held)
		} else {
			outer = held.depth
			Cbor.encode_tag_carry(
				{ writer: output, state: { ..held, depth: if (count == 0) held.depth else held.depth + 1 } },
				name,
				count,
				|items, add| write(
					Items.(ItemsBody.{ container: items.container, held: items.state }),
					|Items.(ItemsBody.({ container: item_container, held: item_held })), write_value| add({ container: item_container, state: item_held }, |entry| write_value(Enc.(EncBody.{ writer: entry.writer, held: entry.state })).map_ok(|Enc.(EncBody.({ writer: done_writer, held: done_held }))| { writer: done_writer, state: done_held })).map_ok(|done| Items.(ItemsBody.{ container: done.container, held: done.state })),
				).map_ok(|Items.(ItemsBody.({ container: done_container, held: done_held }))| { container: done_container, state: done_held }),
			).map_ok(|done| Enc.(EncBody.{ writer: done.writer, held: { ..done.state, depth: outer } }))
		}

		## Let CBOR open a record and count each callback item. The attachment list moves
		## through each callback with its writer, including nested containers.
		encode_record : Enc(scope), U64, (Fields(scope), (Fields(scope), Str, (Enc(scope) -> Try(Enc(scope), err)) -> Try(Fields(scope), err)) -> Try(Fields(scope), err)) -> Try(Enc(scope), err)
		encode_record = |Enc.(EncBody.({ writer: output, held })), count, write| if held.depth >= max_nesting {
			too_deep(output, held)
		} else {
			outer = held.depth
			Cbor.encode_record_carry(
				{ writer: output, state: { ..held, depth: held.depth + 1 } },
				count,
				|items, add| write(
					Items.(ItemsBody.{ container: items.container, held: items.state }),
					|Items.(ItemsBody.({ container: item_container, held: item_held })), name, write_value| add({ container: item_container, state: item_held }, name, |entry| write_value(Enc.(EncBody.{ writer: entry.writer, held: entry.state })).map_ok(|Enc.(EncBody.({ writer: done_writer, held: done_held }))| { writer: done_writer, state: done_held })).map_ok(|done| Items.(ItemsBody.{ container: done.container, held: done.state })),
				).map_ok(|Items.(ItemsBody.({ container: done_container, held: done_held }))| { container: done_container, state: done_held }),
			).map_ok(|done| Enc.(EncBody.{ writer: done.writer, held: { ..done.state, depth: outer } }))
		}

		## Let CBOR open a dict and count each callback item. The attachment list moves
		## through each callback with its writer, including nested containers.
		## The dictionary's NaN keys are its own: one nested in a value starts
		## with none, and the outer one's count is restored after it.
		encode_dict : Enc(scope), U64, (Entries(scope), (Entries(scope), (Enc(scope) -> Try(Enc(scope), err)), (Enc(scope) -> Try(Enc(scope), err)) -> Try(Entries(scope), err)) -> Try(Entries(scope), err)) -> Try(Enc(scope), err)
		encode_dict = |Enc.(EncBody.({ writer: output, held })), count, write| if held.depth >= max_nesting {
			too_deep(output, held)
		} else {
			outer = held.depth
			outer_nan = held.nan_key
			Cbor.encode_dict_carry(
				{ writer: output, state: { ..held, depth: held.depth + 1, nan_key: Bool.False } },
				count,
				|items, add| write(
					Items.(ItemsBody.{ container: items.container, held: items.state }),
					|Items.(ItemsBody.({ container: item_container, held: item_held })), write_key, write_value| add({ container: item_container, state: item_held }, |entry| write_key(Enc.(EncBody.{ writer: entry.writer, held: entry.state })).map_ok(|Enc.(EncBody.({ writer: done_writer, held: done_held }))| { writer: done_writer, state: done_held }), |entry| write_value(Enc.(EncBody.{ writer: entry.writer, held: entry.state })).map_ok(|Enc.(EncBody.({ writer: done_writer, held: done_held }))| { writer: done_writer, state: done_held })).map_ok(|done| Items.(ItemsBody.{ container: done.container, held: done.state })),
				).map_ok(|Items.(ItemsBody.({ container: done_container, held: done_held }))| { container: done_container, state: done_held }),
			).map_ok(|done| Enc.(EncBody.{ writer: done.writer, held: { ..done.state, depth: outer, nan_key: outer_nan } }))
		}

		## Open the checked list; CBOR owns its count and end position.
		parse_list_start : Format, State(scope) -> Try([Counted({ len : U64, rest : State(scope) }), Uncounted(State(scope))], Error)
		parse_list_start = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| match Cbor.parse_list_start(config, cursor)? {
			Counted({ len, rest }) => Ok(Counted({ len, rest: State.(StateBody.{ cbor: config, reader: rest, handles: handles, dicts: dicts }) }))
			Uncounted(rest) => Ok(Uncounted(State.(StateBody.{ cbor: config, reader: rest, handles: handles, dicts: dicts })))
		}

		## Open the checked dict; CBOR owns its count and end position. The
		## parse notes the open dictionary until its keys are read, so a
		## handwritten parser that opens one here calls `parse_dict_after_key`
		## after each key, as a derived parser does.
		parse_dict_start : Format, State(scope) -> Try([Counted({ len : U64, rest : State(scope) }), Uncounted(State(scope))], Error)
		parse_dict_start = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| match Cbor.parse_dict_start(config, cursor)? {
			Counted({ len, rest }) => Ok(Counted({ len, rest: State.(StateBody.{ cbor: config, reader: rest, handles: handles, dicts: opened_dict(dicts, Left(len)) }) }))
			Uncounted(rest) => Ok(Uncounted(State.(StateBody.{ cbor: config, reader: rest, handles: handles, dicts: opened_dict(dicts, UntilDone) })))
		}

		## Open the checked record; CBOR owns its count and end position.
		parse_record_start : Format, State(scope) -> Try([Counted({ len : U64, rest : State(scope) }), Uncounted(State(scope))], Error)
		parse_record_start = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| match Cbor.parse_record_start(config, cursor)? {
			Counted({ len, rest }) => Ok(Counted({ len, rest: State.(StateBody.{ cbor: config, reader: rest, handles: handles, dicts: dicts }) }))
			Uncounted(rest) => Ok(Uncounted(State.(StateBody.{ cbor: config, reader: rest, handles: handles, dicts: dicts })))
		}

		## Advance within the checked container, preserving its associated handles.
		parse_list_next : Format, State(scope) -> Try([Item(State(scope)), Done(State(scope))], Error)
		parse_list_next = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| match Cbor.parse_list_next(config, cursor)? {
			Item(reader) => Ok(Item(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts })))
			Done(reader) => Ok(Done(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts })))
		}

		## Advance within the checked container, preserving its associated handles.
		parse_list_after_item : Format, State(scope) -> Try([Continue(State(scope)), Done(State(scope))], Error)
		parse_list_after_item = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| match Cbor.parse_list_after_item(config, cursor)? {
			Continue(reader) => Ok(Continue(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts })))
			Done(reader) => Ok(Done(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts })))
		}

		## Advance within the checked container, preserving its associated handles.
		parse_dict_next : Format, State(scope) -> Try([Entry(State(scope)), Done(State(scope))], Error)
		parse_dict_next = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| match Cbor.parse_dict_next(config, cursor)? {
			Entry(reader) => Ok(Entry(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts })))
			Done(reader) => Ok(Done(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: closed_dict(dicts) })))
		}

		## Advance within the checked container, preserving its associated handles.
		parse_dict_after_entry : Format, State(scope) -> Try([Continue(State(scope)), Done(State(scope))], Error)
		parse_dict_after_entry = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| match Cbor.parse_dict_after_entry(config, cursor)? {
			Continue(reader) => Ok(Continue(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts })))
			Done(reader) => Ok(Done(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: closed_dict(dicts) })))
		}

		## Advance within the checked container, preserving its associated handles.
		parse_record_after_field : Format, State(scope) -> Try([Continue(State(scope)), Done(State(scope))], Error)
		parse_record_after_field = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| match Cbor.parse_record_after_field(config, cursor)? {
			Continue(reader) => Ok(Continue(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts })))
			Done(reader) => Ok(Done(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts })))
		}

		## Preserve the compiler's field shape in this wrapper. The explicit
		## annotation avoids https://github.com/roc-lang/roc/issues/13052.
		parse_record_field : Format, Encoding.FieldName.FieldNames(_shape), State(scope) -> Try([Field({ field : Encoding.FieldName(_shape), rest : State(scope) }), TryField({ name : Str, rest : State(scope) }), TryFieldCaseless({ name : Str, rest : State(scope) }), Continue(State(scope)), Done(State(scope))], Error)
		parse_record_field = |_, names, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| match Cbor.parse_record_field(config, names, cursor)? {
			Field({ field, rest }) => Ok(Field({ field, rest: State.(StateBody.{ cbor: config, reader: rest, handles: handles, dicts: dicts }) }))
			TryField({ name, rest }) => Ok(TryField({ name, rest: State.(StateBody.{ cbor: config, reader: rest, handles: handles, dicts: dicts }) }))
			TryFieldCaseless({ name, rest }) => Ok(TryFieldCaseless({ name, rest: State.(StateBody.{ cbor: config, reader: rest, handles: handles, dicts: dicts }) }))
			Continue(reader) => Ok(Continue(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts })))
			Done(reader) => Ok(Done(State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts })))
		}

		## Delegate the checked cursor transition without reading bytes here.
		skip_record_field : Format, State(scope) -> Try(State(scope), Error)
		skip_record_field = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.skip_record_field(config, cursor).map_ok(|reader| State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts }))

		## Delegate the checked cursor transition without reading bytes here,
		## and count the key against the innermost open dictionary.
		parse_dict_after_key : Format, State(scope) -> Try(State(scope), Error)
		parse_dict_after_key = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_dict_after_key(config, cursor).map_ok(|reader| State.(StateBody.{ cbor: config, reader, handles: handles, dicts: read_key(dicts) }))

		## Delegate the checked cursor transition without reading bytes here.
		parse_tuple_start : Format, State(scope), U64 -> Try(State(scope), Error)
		parse_tuple_start = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts })), count| Cbor.parse_tuple_start(config, cursor, count).map_ok(|reader| State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts }))

		## Delegate the checked cursor transition without reading bytes here.
		parse_tuple_next : Format, State(scope), U64, U64 -> Try(State(scope), Error)
		parse_tuple_next = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts })), index, count| Cbor.parse_tuple_next(config, cursor, index, count).map_ok(|reader| State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts }))

		## Delegate the checked cursor transition without reading bytes here.
		parse_tuple_end : Format, State(scope), U64 -> Try(State(scope), Error)
		parse_tuple_end = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts })), count| Cbor.parse_tuple_end(config, cursor, count).map_ok(|reader| State.(StateBody.{ cbor: config, reader, handles: handles, dicts: dicts }))

		## Read the external union through CBOR tokens and checked containers;
		## the caller's spec keeps the typed payload parsers.
		parse_tag_union : Format, Encoding.ParseTagUnionSpec(a, Format, State(scope), Error), State(scope) -> Try({ value : a, rest : State(scope) }, Error)
		parse_tag_union = |encoding, spec, state| {
			failure = Cbor.invalid_value(config_of(state), reader_of(state))
			match Cbor.peek(config_of(state), reader_of(state))? {
				Text => {
					tag = Format.parse_str(encoding, state)?
					Encoding.ParseTagUnionSpec.parse(
						spec,
						{
							tag: tag.value,
							encoding,
							state: tag.rest,
							start_payloads: |current, count| if (count == 0) Ok(current) else Err(failure),
							next_payload: |_, _, _| Err(failure),
							finish_payloads: |current, _| Ok(current),
							missing: failure,
						},
					)
				}
				Map => {
					# A tag's one-entry map is not a dictionary: its name is
					# read as text, with no key hooks, so it is not noted.
					current = match Cbor.parse_dict_start(config_of(state), reader_of(state))? {
						Counted({ len: 1, rest }) => with_reader(state, rest)
						_ => return Err(failure)
					}
					tag = Format.parse_str(encoding, current)?
					Encoding.ParseTagUnionSpec.parse(
						spec,
						{
							tag: tag.value,
							encoding,
							state: tag.rest,
							start_payloads: |cursor, count| if count == 1 {
								Ok(cursor)
							} else if count > 1 {
								Format.parse_tuple_start(encoding, cursor, count)
							} else Err(failure),
							next_payload: |cursor, _, _| Ok(cursor),
							finish_payloads: |cursor, count| if (count == 1) Ok(cursor) else Format.parse_tuple_end(encoding, cursor, count),
							missing: failure,
						},
					)
				}
				_ => Err(failure)
			}
		}

		# There is deliberately no `encode_key_start` or `parse_key_start`: a
		# dictionary key that is a tuple, a record or a nominal type is then a
		# `roc check` error naming the missing method. With the hooks such a
		# key passes `roc check` and crashes the compiler when it is built
		# (https://github.com/roc-lang/roc/issues/12919), and a derived parser
		# would merge two keys its type equates with no hook that sees them
		# (https://github.com/roc-lang/roc/issues/13057).

		## The same CBOR scalar form at a dictionary key position.
		encode_key_str : Format, Str, Enc(scope) -> Try(Enc(scope), [])
		encode_key_str = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_str(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_str : Format, State(scope) -> Try({ value : Str, rest : State(scope) }, Error)
		parse_key_str = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_str(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position.
		encode_key_bool : Format, Bool, Enc(scope) -> Try(Enc(scope), [])
		encode_key_bool = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_bool(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_bool : Format, State(scope) -> Try({ value : Bool, rest : State(scope) }, Error)
		parse_key_bool = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_bool(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position.
		encode_key_u8 : Format, U8, Enc(scope) -> Try(Enc(scope), [])
		encode_key_u8 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_u8(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_u8 : Format, State(scope) -> Try({ value : U8, rest : State(scope) }, Error)
		parse_key_u8 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_u8(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position.
		encode_key_i8 : Format, I8, Enc(scope) -> Try(Enc(scope), [])
		encode_key_i8 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_i8(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_i8 : Format, State(scope) -> Try({ value : I8, rest : State(scope) }, Error)
		parse_key_i8 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_i8(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position.
		encode_key_u16 : Format, U16, Enc(scope) -> Try(Enc(scope), [])
		encode_key_u16 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_u16(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_u16 : Format, State(scope) -> Try({ value : U16, rest : State(scope) }, Error)
		parse_key_u16 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_u16(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position.
		encode_key_i16 : Format, I16, Enc(scope) -> Try(Enc(scope), [])
		encode_key_i16 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_i16(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_i16 : Format, State(scope) -> Try({ value : I16, rest : State(scope) }, Error)
		parse_key_i16 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_i16(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position.
		encode_key_u32 : Format, U32, Enc(scope) -> Try(Enc(scope), [])
		encode_key_u32 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_u32(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_u32 : Format, State(scope) -> Try({ value : U32, rest : State(scope) }, Error)
		parse_key_u32 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_u32(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position.
		encode_key_i32 : Format, I32, Enc(scope) -> Try(Enc(scope), [])
		encode_key_i32 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_i32(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_i32 : Format, State(scope) -> Try({ value : I32, rest : State(scope) }, Error)
		parse_key_i32 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_i32(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position.
		encode_key_u64 : Format, U64, Enc(scope) -> Try(Enc(scope), [])
		encode_key_u64 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_u64(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_u64 : Format, State(scope) -> Try({ value : U64, rest : State(scope) }, Error)
		parse_key_u64 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_u64(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position.
		encode_key_i64 : Format, I64, Enc(scope) -> Try(Enc(scope), [])
		encode_key_i64 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_i64(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_i64 : Format, State(scope) -> Try({ value : I64, rest : State(scope) }, Error)
		parse_key_i64 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_i64(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position.
		encode_key_u128 : Format, U128, Enc(scope) -> Try(Enc(scope), [])
		encode_key_u128 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_u128(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_u128 : Format, State(scope) -> Try({ value : U128, rest : State(scope) }, Error)
		parse_key_u128 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_u128(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position.
		encode_key_i128 : Format, I128, Enc(scope) -> Try(Enc(scope), [])
		encode_key_i128 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_i128(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_i128 : Format, State(scope) -> Try({ value : I128, rest : State(scope) }, Error)
		parse_key_i128 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_i128(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## The same CBOR scalar form at a dictionary key position, noting a
		## NaN key in its dictionary (see `encode_key_f64`).
		encode_key_f32 : Format, F32, Enc(scope) -> Try(Enc(scope), [])
		encode_key_f32 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_f32(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: nan_noted(held, value.is_nan()) }))

		## Apply CBOR's exact scalar-key rule to the checked cursor, and refuse
		## a zero whose other sign this dictionary already has as a key.
		parse_key_f32 : Format, State(scope) -> Try({ value : F32, rest : State(scope) }, Error)
		parse_key_f32 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| {
			parsed = Cbor.parse_key_f32(config, cursor)?
			zero = if (parsed.value != 0.0) NotZero else if (parsed.value.to_bits() == 0) Positive else Negative
			noted = float_key(dicts, zero) ? |BothZeros| Cbor.invalid_value(config, cursor)
			Ok({ value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: noted }) })
		}

		## The same CBOR scalar form at a dictionary key position, noting a
		## NaN key in its dictionary. NaN is not equal to itself, so a
		## dictionary can hold several NaN keys, but every NaN is written as
		## the one canonical NaN: a second NaN key in one dictionary would be
		## two equal CBOR keys, and the encode is refused with `NanKeys`
		## instead. One NaN key crosses and is read back as a NaN key.
		encode_key_f64 : Format, F64, Enc(scope) -> Try(Enc(scope), [])
		encode_key_f64 = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_f64(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: nan_noted(held, value.is_nan()) }))

		## Apply CBOR's exact scalar-key rule to the checked cursor, and refuse
		## a zero whose other sign this dictionary already has as a key.
		parse_key_f64 : Format, State(scope) -> Try({ value : F64, rest : State(scope) }, Error)
		parse_key_f64 = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| {
			parsed = Cbor.parse_key_f64(config, cursor)?
			zero = if (parsed.value != 0.0) NotZero else if (parsed.value.to_bits() == 0) Positive else Negative
			noted = float_key(dicts, zero) ? |BothZeros| Cbor.invalid_value(config, cursor)
			Ok({ value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: noted }) })
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_dec : Format, Dec, Enc(scope) -> Try(Enc(scope), [])
		encode_key_dec = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_dec(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_dec : Format, State(scope) -> Try({ value : Dec, rest : State(scope) }, Error)
		parse_key_dec = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_key_dec(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## A payload-free tag key uses the library's bare-text form.
		encode_key_tag : Format, Enc(scope), Str -> Try(Enc(scope), [])
		encode_key_tag = |_, Enc.(EncBody.({ writer: output, held })), name| Cbor.encode_str(name, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## A typed tag key uses the same external-union bridge as a value.
		parse_key_tag_union : Format, Encoding.ParseTagUnionSpec(a, Format, State(scope), Error), State(scope) -> Try({ value : a, rest : State(scope) }, Error)
		parse_key_tag_union = |encoding, spec, state| Format.parse_tag_union(encoding, spec, state)

		## Write a bulk byte string without exposing the writer's representation.
		encode_bytes : Format, List(U8), Enc(scope) -> Try(Enc(scope), [])
		encode_bytes = |_, value, Enc.(EncBody.({ writer: output, held }))| Cbor.encode_bytes(value, output).map_ok(|writer| Enc.(EncBody.{ writer, held: held }))

		## Read a bulk byte string, which may share the checked input buffer.
		parse_bytes : Format, State(scope) -> Try({ value : List(U8), rest : State(scope) }, Error)
		parse_bytes = |_, State.(StateBody.({ cbor: config, reader: cursor, handles, dicts }))| Cbor.parse_bytes(config, cursor).map_ok(|parsed| { value: parsed.value, rest: State.(StateBody.{ cbor: config, reader: parsed.rest, handles: handles, dicts: dicts }) })

		## Associate a platform handle with metadata. The tuple of the
		## attachment index and those fields counts as one container.
		encode_handle : Format, { attachment : Attachment(scope), metadata : List(Field) }, Enc(scope) -> Try(Enc(scope), [])
		encode_handle = |format, { attachment, metadata }, Enc.(EncBody.({ writer, held }))| {
			index = held.handles.len()
			opened = Enc.(EncBody.{ writer, held: { ..held, handles: held.handles.append(attachment) } })
			Format.encode_tuple(
				opened,
				metadata.len() + 1,
				|items, add| {
					var $next = add(items, |entry| Format.encode_u64(index, entry))?
					for field in metadata {
						$next = add(
							$next,
							|item| match field {
								Number(n) => Format.encode_u64(n, item)
								Text(text) => Format.encode_str(text, item)
								Bytes(bytes) => Format.encode_bytes(format, bytes, item)
							},
						)?
					}
					Ok($next)
				},
			)
		}

		## Resolve an attachment declared by its field kinds. A bad index,
		## tuple length or field kind fails before the platform constructs
		## the resource.
		parse_handle : Format, { fields : List(FieldKind), state : State(scope) } -> Try({ value : { attachment : Attachment(scope), metadata : List(Field) }, rest : State(scope) }, Error)
		parse_handle = |encoding, { fields, state }| {
			count = fields.len() + 1
			opened = Format.parse_tuple_start(encoding, state, count)?
			at_index = Cbor.invalid_value(config_of(opened), reader_of(opened))
			{ value: index, rest: after_index } = Format.parse_u64(encoding, opened)?
			attachment = handles_of(after_index).get(index) ? |_| at_index
			var $metadata = []
			var $state = after_index
			for field in fields {
				parsed = match field {
					Number => Format.parse_u64(encoding, $state).map_ok(|v| { value: Number(v.value), rest: v.rest })
					Text => Format.parse_str(encoding, $state).map_ok(|v| { value: Text(v.value), rest: v.rest })
					Bytes => Format.parse_bytes(encoding, $state).map_ok(|v| { value: Bytes(v.value), rest: v.rest })
				}?
				$metadata = $metadata.append(parsed.value)
				$state = parsed.rest
			}
			rest = Format.parse_tuple_end(encoding, $state, count)?
			Ok({ value: { attachment, metadata: $metadata }, rest })
		}

	}

	## Encode a worker input or answer, keeping the actual owned handles beside
	## its bytes, or refuse a value nested past `max_nesting` with `TooDeep`
	## and one holding a dictionary with more than one NaN key with
	## `NanKeys`. A handwritten encoder that writes the wrong number of
	## items, or two equal keys in one map, is a contract fault naming the
	## task: a derived encoder writes neither, since a derived dictionary's
	## keys are unequal under their type's equality and only NaN keys are
	## unequal yet written alike.
	encode_with_handles : Str, a -> Try({ bytes : List(U8), handles : List(Attachment(scope)) }, [TooDeep, NanKeys])
		where [a.encoder_for : Format -> (a, Enc(scope) -> Try(Enc(scope), []))]
	encode_with_handles = |name, value| match encode_payload(value) {
		Ok(Sent({ bytes, handles })) => Ok({ bytes, handles })
		Ok(TooDeep) => Err(TooDeep)
		Ok(NanKeys) => Err(NanKeys)
		Err(CountMismatch) => crash "contract: worker task \"${name}\" encoded the wrong number of CBOR items"
		Err(DuplicateMapKey) => crash "contract: worker task \"${name}\" encoded duplicate CBOR map keys"
	}

	## Decode an input or answer with the attachment values owned by its receiving
	## instance. The worker layer supplies its task-specific failure message.
	decode_with_handles : List(U8), List(Attachment(scope)) -> Try(a, Error)
		where [a.parser_for : Format -> (State(scope) -> Try({ value : a, rest : State(scope) }, Error))]
	decode_with_handles = |bytes, handles| decode_payload(bytes, handles)

	## Encode an ordinary no-file value for platform tests of the derived format.
	encode : a -> List(U8) where [a.encoder_for : Format -> (a, Enc({}) -> Try(Enc({}), []))]
	encode = |value| {
		match WireCodec.try_encode(value) {
			Ok(bytes) => bytes
			Err(TooDeep) => crash "internal: a platform test encoded a value nested past the bound with encode; use try_encode"
			Err(NanKeys) => crash "internal: a platform test encoded a dictionary with two NaN keys with encode; use try_encode"
		}
	}

	## Expose the writer's refusals to platform tests of own-encoded values.
	try_encode : a -> Try(List(U8), [TooDeep, NanKeys]) where [a.encoder_for : Format -> (a, Enc({}) -> Try(Enc({}), []))]
	try_encode = |value| {
		encoded = WireCodec.encode_with_handles("payload", value)?
		if !encoded.handles.is_empty() {
			crash "internal: a platform test encoded an attachment with try_encode; an attachment crosses only in a worker task's input or answer"
		}
		Ok(encoded.bytes)
	}

	## Decode an ordinary no-file value for platform format tests.
	decode : List(U8) -> Try(a, Error) where [a.parser_for : Format -> (State({}) -> Try({ value : a, rest : State({}) }, Error))]
	decode = |bytes| {
		empty : List(Attachment({}))
		empty = []
		decode_payload(bytes, empty)
	}

}

## The unexposed codec's writer entrypoint. The format types alone receive
## public aliases; applications cannot reach this module or its worker functions.
## A value past the nesting bound or with two NaN keys in one dictionary
## is refused before the writer is finished, so its placeholder and its
## equal keys are never checked or sent.
encode_payload : a -> Try([Sent({ bytes : List(U8), handles : List(WireCodec.Attachment(scope)) }), TooDeep, NanKeys], [CountMismatch, DuplicateMapKey]) where [a.encoder_for : WireCodec.Format -> (a, WireCodec.Enc(scope) -> Try(WireCodec.Enc(scope), []))]
encode_payload = |value| {
	Shape : a
	encoding = WireCodec.Format.{}
	WireCodec.Enc.(WireCodec.EncBody.({ writer, held })) = Shape.encoder_for(encoding)(value, WireCodec.Enc.(WireCodec.EncBody.{ writer: Cbor.Writer.new({ key_order: Sorted }), held: { handles: [], depth: 0, over: Bool.False, nan_key: Bool.False, nan_keys: Bool.False } }))?
	if held.over {
		Ok(TooDeep)
	} else if held.nan_keys {
		Ok(NanKeys)
	} else {
		bytes = Cbor.Writer.finish(writer)?
		Ok(Sent({ bytes, handles: held.handles }))
	}
}

## Package-local checked reader entrypoint. The complete CBOR walk happens
## before typed callbacks, which carry the actual owned handles unchanged.
decode_payload : List(U8), List(WireCodec.Attachment(scope)) -> Try(a, WireCodec.Error) where [a.parser_for : WireCodec.Format -> (WireCodec.State(scope) -> Try({ value : a, rest : WireCodec.State(scope) }, WireCodec.Error))]
decode_payload = |bytes, handles| {
	Shape : a
	opened = Cbor.Reader.new(bytes, { key_order: Sorted, unknown_fields: Reject, max_depth: max_cbor_depth, forms: Encoder })?
	encoding = WireCodec.Format.{}
	{ value, rest } = Shape.parser_for(encoding)(WireCodec.State.(WireCodec.StateBody.{ cbor: opened.cbor, reader: opened.reader, handles, dicts: no_dicts }))?
	Cbor.Reader.finish(reader_of(rest))?
	Ok(value)
}

## How many containers of the app's own data one worker input or answer may
## nest: each list, set, dictionary, record, tuple and tag with a payload is
## one level, and an attachment is one. A container met at the bound is not written
## (`too_deep`), so encoding cannot run out of stack, and the encode is
## refused with `TooDeep`. 128 is measured, not derived: with the bound
## lifted, a round trip through a Chrome dedicated worker on a development
## build overflows V8's native stack first at 214 of these levels for a tag
## holding a seven-field record, 224 for a record holding a list of itself
## and 237 for a chain of one-payload tags, and optimized builds and the
## page go about 3 to 10 times deeper, so 128 keeps a margin of about 1.67
## in the weakest configuration (tests/browser/deep-payload-browser.mjs
## holds the round trip at 128). Roc itself cannot drop or
## compare a recursive value much deeper than about 1,900 levels in a
## worker (https://github.com/roc-lang/roc/issues/12917), and development
## Wasm frames are about 3 times optimized ones
## (https://github.com/roc-lang/roc/issues/12922). A handwritten codec that
## recurses without the container hooks is not counted. Change the bound
## here only; the reader's backstop follows it.
max_nesting : U64
max_nesting = 128

## The deepest CBOR structure an encode within `max_nesting` writes, which
## the reader refuses to exceed before any typed callback runs. The
## reader's depth counts each array, map and tag (RFC 8949 major types 4, 5
## and 6); text, byte strings, integers, floats and simple values add none.
## Derived from what roc-cbor 0.6.3 writes:
##
## - Each counted level writes at most two: a tag with several payloads is
##   a one-entry map and an array of its payloads. A tag with one payload is
##   the map alone; a list, set, tuple, record, dictionary or file is one
##   array or map. A tag with no payload is its name, text, and is not
##   counted.
## - Beneath the innermost counted level only leaves remain, which open no
##   counted container: an integer of 64 bits, a float (a dictionary's float
##   key too), text, a `Wire.Bytes` or a byte list add nothing; a `U128` or
##   `I128` past 64 bits is a bignum, one tag (2 or 3) over a byte string; a
##   `Dec` that is not a whole number within 64 bits is a decimal fraction,
##   tag 4 and the array `[exponent, mantissa]`, whose mantissa past 64 bits
##   is itself a bignum: three levels, the deepest leaf.
##
## So `max_nesting` levels write at most `2 * max_nesting + 3`, reached by
## 128 nested two-payload tags whose last holds such a `Dec`.
max_cbor_depth : U64
max_cbor_depth = 2 * max_nesting + deepest_leaf

## The most CBOR levels one leaf beneath the innermost counted level
## writes: a `Dec` fraction with a bignum mantissa (tag 4, its array, tag 2
## or 3). See `max_cbor_depth`.
deepest_leaf : U64
deepest_leaf = 3

## A container met at the nesting bound: one placeholder item keeps the
## enclosing container's count whole, its contents are not visited, and the
## encode is marked to be refused.
too_deep : Cbor.Writer, WireCodec.Held(scope) -> Try(WireCodec.Enc(scope), err)
too_deep = |output, held| Cbor.encode_null(output).map_ok(|writer| WireCodec.Enc.(WireCodec.EncBody.{ writer, held: { ..held, over: Bool.True } }))

## Note a dictionary key that is or is not NaN: the second NaN key of one
## dictionary marks the encode to be refused (`NanKeys`).
nan_noted : WireCodec.Held(scope), Bool -> WireCodec.Held(scope)
nan_noted = |held, nan| if !nan {
	held
} else if held.nan_key {
	{ ..held, nan_keys: Bool.True }
} else {
	{ ..held, nan_key: Bool.True }
}

## The reader's configuration in a parser state, which every `Cbor.parse_*`
## step takes.
config_of : WireCodec.State(scope) -> Cbor
config_of = |WireCodec.State.(WireCodec.StateBody.({ cbor, .. }))| cbor

## The cursor of a parser state, for a diagnostic position or the end check.
reader_of : WireCodec.State(scope) -> Cbor.Reader
reader_of = |WireCodec.State.(WireCodec.StateBody.({ reader, .. }))| reader

## The handles a parser state was handed, which an attachment's place indexes.
handles_of : WireCodec.State(scope) -> List(WireCodec.Attachment(scope))
handles_of = |WireCodec.State.(WireCodec.StateBody.({ handles, .. }))| handles

## The same parser state at another cursor, for a tag's map read directly.
with_reader : WireCodec.State(scope), Cbor.Reader -> WireCodec.State(scope)
with_reader = |WireCodec.State.(WireCodec.StateBody.({ cbor, handles, dicts, .. })), reader| WireCodec.State.(WireCodec.StateBody.{ cbor, reader, handles, dicts })

## No dictionary open: the innermost place counts no keys.
no_dicts : WireCodec.Dicts
no_dicts = { inner: { keys: Left(0), zero: Unseen }, outer: [] }

## The open dictionaries without the counted ones whose keys have all been
## read. The innermost one left is the dictionary whose key is being read:
## a dictionary nested in a key or a value is opened, and finishes its keys,
## between two keys of the dictionary around it.
unfinished : WireCodec.Dicts -> WireCodec.Dicts
unfinished = |dicts| match (dicts.inner.keys, dicts.outer.last()) {
	(Left(0), Ok(around)) => unfinished({ inner: around, outer: dicts.outer.drop_last(1) })
	_ => dicts
}

## Note a dictionary the parse opens. One with no entries has no keys to
## check. The finished ones are dropped first, so the list stays within the
## reader's nesting bound.
opened_dict : WireCodec.Dicts, [Left(U64), UntilDone] -> WireCodec.Dicts
opened_dict = |dicts, keys| match keys {
	Left(0) => dicts
	_ => {
		open = unfinished(dicts)
		outer = if (open.inner.keys == Left(0)) open.outer else open.outer.append(open.inner)
		{ inner: { keys, zero: Unseen }, outer }
	}
}

## Count one key read against the innermost unfinished dictionary.
read_key : WireCodec.Dicts -> WireCodec.Dicts
read_key = |dicts| {
	open = unfinished(dicts)
	match open.inner.keys {
		Left(left) if left > 0 => { ..open, inner: { ..open.inner, keys: Left(left - 1) } }
		_ => open
	}
}

## Drop an uncounted dictionary its reader has found the end of.
closed_dict : WireCodec.Dicts -> WireCodec.Dicts
closed_dict = |dicts| {
	open = unfinished(dicts)
	match (open.inner.keys, open.outer.last()) {
		(UntilDone, Ok(around)) => { inner: around, outer: open.outer.drop_last(1) }
		(UntilDone, Err(ListWasEmpty)) => no_dicts
		_ => open
	}
}

## Note the sign of a float zero key in its dictionary. The second sign of
## zero in one dictionary is refused: builtin float equality makes both one
## key, so inserting it would overwrite the entry of the first
## (https://github.com/roc-lang/roc/issues/13057). Every key type the
## format admits (a number, `Bool`, `Str` or a tag without payloads) has the
## builtin equality, so this is the only collision a key can have under the
## strict reader.
float_key : WireCodec.Dicts, [NotZero, Positive, Negative] -> Try(WireCodec.Dicts, [BothZeros])
float_key = |dicts, key| {
	open = unfinished(dicts)
	match (key, open.inner) {
		(NotZero, _) => Ok(open)
		(_, { keys: Left(0), .. }) => Ok(open)
		(Positive, { zero: Negative, .. }) => Err(BothZeros)
		(Negative, { zero: Positive, .. }) => Err(BothZeros)
		(Positive, current) => Ok({ ..open, inner: { ..current, zero: Positive } })
		(Negative, current) => Ok({ ..open, inner: { ..current, zero: Negative } })
	}
}

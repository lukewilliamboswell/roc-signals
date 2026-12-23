import Services
import cbor.Cbor

## The engine's payload codec for transfer between instances of one module.
## roc-cbor owns reading and its checks, the forms of floats, decimals and
## numbers past 64 bits, and the order of a payload that is looked up. The
## writer here gives the same bytes as roc-cbor's, in pieces (see `Enc`). Attachments travel as opaque handles with platform-typed scope.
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
	## and can neither build nor open them.
	##
	## Only the end of the bytes, `tail`, is ever appended to. When it is full
	## it becomes a piece, and the pieces are joined once, at the end. A
	## derived encoder of Roc 0.1.0 hands its state on shared, so an append
	## can copy the list that it appends to. Here that is the tail, and never
	## all that is written.
	##
	## TODO(https://github.com/roc-lang/roc/issues/13667): one list is enough
	## when a derived encoder hands its state on unshared.
	Enc(scope) :: { out : Output, handles : Handles(scope) }

	## An open list, tuple or tag's accumulator. Its add callback creates an
	## Enc for each value. These are different states: a container cannot be
	## used where its next item writer is required.
	Items(scope) :: { out : Output, handles : Handles(scope) }

	## What is written, and the counts beside it. It has no type variable, and
	## only the handles beside it do: a build that is not specialized moves a
	## value of an unknown type field by field, with a description of its type,
	## which made each item several times dearer.
	Output : { tail : List(U8), pieces : Pieces, held : Held }

	## The full pieces before the tail, the last one first.
	Pieces := [Start, More(List(U8), Pieces)].{}

	## The attachments met so far, the last one first.
	Handles(scope) := [NoHandle, One(WireCodec.Attachment(scope), Handles(scope))].{}

	## The records with fewer fields than their head says, the last one first.
	ShortRecords := [NoShort, Short({ at : U64, said : U64, held : U64 }, ShortRecords)].{}

	## What an encode carries beside its bytes: the length of its full pieces
	## (`sealed`), how many handles were met, how many containers enclose the
	## item being written, whether a container was met at the nesting bound
	## (`max_nesting`), whether the innermost open dictionary already has a
	## NaN key (`nan_key`), and whether one was met with a second
	## (`nan_keys`, see `encode_key_f64`).
	##
	## The rest counts the items. A container has `left` places. An add opens
	## one (`owe`), and exactly one item takes it. `level` names the
	## container and `next` the one after it, so that a state which a
	## handwritten encoder kept from before is found out. `bad` marks a
	## wrong number of items. `list` is how the head of the current list is
	## written: a list of `U8` is a byte string, which its first item shows.
	Held : {
		sealed : U64,
		short : ShortRecords,
		handle_count : U64,
		depth : U64,
		over : Bool,
		nan_key : Bool,
		nan_keys : Bool,
		left : U64,
		owe : Bool,
		list : [Plain, Pending(U64), Bytes({ start : U64, count : U64 })],
		level : U64,
		next : U64,
		bad : Bool,
	}

	## The opaque accumulator supplied to a record's field callback.
	Fields(scope) : Items(scope)

	## The opaque accumulator supplied to a dictionary's entry callback.
	Entries(scope) : Items(scope)

	## One checked payload's cursor and accompanying owned file values, and
	## the dictionaries the parse has open, innermost last.
	## Custom parsers return the next cursor and never open its representation.
	State(scope) :: { cbor : Cbor, reader : Cbor.Reader, handles : List(WireCodec.Attachment(scope)), dicts : Dicts }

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
	## hooks write with the functions below and read with roc-cbor.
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

		## Write one Str item.
		encode_str : Str, Enc(scope) -> Try(Enc(scope), [])
		encode_str = |value, { out, handles }| Ok({ out: write_str(out, value), handles })

		## Read one Str using the checked cursor and this payload's strict rules.
		parse_str : Format, State(scope) -> Try({ value : Str, rest : State(scope) }, Error)
		parse_str = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_str(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one Bool item.
		encode_bool : Bool, Enc(scope) -> Try(Enc(scope), [])
		encode_bool = |value, { out, handles }| Ok({ out: write_bool(out, value), handles })

		## Read one Bool using the checked cursor and this payload's strict rules.
		parse_bool : Format, State(scope) -> Try({ value : Bool, rest : State(scope) }, Error)
		parse_bool = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_bool(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one U8 item.
		encode_u8 : U8, Enc(scope) -> Try(Enc(scope), [])
		encode_u8 = |value, { out, handles }| Ok({ out: write_u8(out, value), handles })

		## Read one U8 using the checked cursor and this payload's strict rules.
		parse_u8 : Format, State(scope) -> Try({ value : U8, rest : State(scope) }, Error)
		parse_u8 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_u8(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one I8 item.
		encode_i8 : I8, Enc(scope) -> Try(Enc(scope), [])
		encode_i8 = |value, { out, handles }| Ok({ out: write_i8(out, value), handles })

		## Read one I8 using the checked cursor and this payload's strict rules.
		parse_i8 : Format, State(scope) -> Try({ value : I8, rest : State(scope) }, Error)
		parse_i8 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_i8(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one U16 item.
		encode_u16 : U16, Enc(scope) -> Try(Enc(scope), [])
		encode_u16 = |value, { out, handles }| Ok({ out: write_u16(out, value), handles })

		## Read one U16 using the checked cursor and this payload's strict rules.
		parse_u16 : Format, State(scope) -> Try({ value : U16, rest : State(scope) }, Error)
		parse_u16 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_u16(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one I16 item.
		encode_i16 : I16, Enc(scope) -> Try(Enc(scope), [])
		encode_i16 = |value, { out, handles }| Ok({ out: write_i16(out, value), handles })

		## Read one I16 using the checked cursor and this payload's strict rules.
		parse_i16 : Format, State(scope) -> Try({ value : I16, rest : State(scope) }, Error)
		parse_i16 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_i16(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one U32 item.
		encode_u32 : U32, Enc(scope) -> Try(Enc(scope), [])
		encode_u32 = |value, { out, handles }| Ok({ out: write_u32(out, value), handles })

		## Read one U32 using the checked cursor and this payload's strict rules.
		parse_u32 : Format, State(scope) -> Try({ value : U32, rest : State(scope) }, Error)
		parse_u32 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_u32(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one I32 item.
		encode_i32 : I32, Enc(scope) -> Try(Enc(scope), [])
		encode_i32 = |value, { out, handles }| Ok({ out: write_i32(out, value), handles })

		## Read one I32 using the checked cursor and this payload's strict rules.
		parse_i32 : Format, State(scope) -> Try({ value : I32, rest : State(scope) }, Error)
		parse_i32 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_i32(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one U64 item.
		encode_u64 : U64, Enc(scope) -> Try(Enc(scope), [])
		encode_u64 = |value, { out, handles }| Ok({ out: write_u64(out, value), handles })

		## Read one U64 using the checked cursor and this payload's strict rules.
		parse_u64 : Format, State(scope) -> Try({ value : U64, rest : State(scope) }, Error)
		parse_u64 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_u64(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one I64 item.
		encode_i64 : I64, Enc(scope) -> Try(Enc(scope), [])
		encode_i64 = |value, { out, handles }| Ok({ out: write_i64(out, value), handles })

		## Read one I64 using the checked cursor and this payload's strict rules.
		parse_i64 : Format, State(scope) -> Try({ value : I64, rest : State(scope) }, Error)
		parse_i64 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_i64(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one U128 item.
		encode_u128 : U128, Enc(scope) -> Try(Enc(scope), [])
		encode_u128 = |value, { out, handles }| Ok({ out: write_u128(out, value), handles })

		## Read one U128 using the checked cursor and this payload's strict rules.
		parse_u128 : Format, State(scope) -> Try({ value : U128, rest : State(scope) }, Error)
		parse_u128 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_u128(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one I128 item.
		encode_i128 : I128, Enc(scope) -> Try(Enc(scope), [])
		encode_i128 = |value, { out, handles }| Ok({ out: write_i128(out, value), handles })

		## Read one I128 using the checked cursor and this payload's strict rules.
		parse_i128 : Format, State(scope) -> Try({ value : I128, rest : State(scope) }, Error)
		parse_i128 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_i128(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one F32 item.
		encode_f32 : F32, Enc(scope) -> Try(Enc(scope), [])
		encode_f32 = |value, { out, handles }| Ok({ out: write_f32(out, value), handles })

		## Read one F32 using the checked cursor and this payload's strict rules.
		parse_f32 : Format, State(scope) -> Try({ value : F32, rest : State(scope) }, Error)
		parse_f32 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_f32(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one F64 item.
		encode_f64 : F64, Enc(scope) -> Try(Enc(scope), [])
		encode_f64 = |value, { out, handles }| Ok({ out: write_f64(out, value), handles })

		## Read one F64 using the checked cursor and this payload's strict rules.
		parse_f64 : Format, State(scope) -> Try({ value : F64, rest : State(scope) }, Error)
		parse_f64 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_f64(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write one Dec item.
		encode_dec : Dec, Enc(scope) -> Try(Enc(scope), [])
		encode_dec = |value, { out, handles }| Ok({ out: write_dec(out, value), handles })

		## Read one Dec using the checked cursor and this payload's strict rules.
		parse_dec : Format, State(scope) -> Try({ value : Dec, rest : State(scope) }, Error)
		parse_dec = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_dec(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Write a list, and count each item that the callback adds.
		encode_list : Enc(scope), U64, (Items(scope), (Items(scope), (Enc(scope) -> Try(Enc(scope), err)) -> Try(Items(scope), err)) -> Try(Items(scope), err)) -> Try(Enc(scope), err)
		encode_list = |enc, count, write| nest(enc, Later(count), Full, write, add_item)

		## Write a tuple, and count each item that the callback adds.
		encode_tuple : Enc(scope), U64, (Items(scope), (Items(scope), (Enc(scope) -> Try(Enc(scope), err)) -> Try(Items(scope), err)) -> Try(Items(scope), err)) -> Try(Enc(scope), err)
		encode_tuple = |enc, count, write| nest(enc, Head(4, count), Full, write, add_item)

		## Write a tag, and count each item that the callback adds.
		encode_tag : Enc(scope), Str, U64, (Items(scope), (Items(scope), (Enc(scope) -> Try(Enc(scope), err)) -> Try(Items(scope), err)) -> Try(Items(scope), err)) -> Try(Enc(scope), err)
		encode_tag = |enc, name, count, write| if count == 0 {
			{ out, handles } = enc
			Ok({ out: write_str(out, name), handles })
		} else {
			nest(enc, Keyed(name, count), Full, write, add_item)
		}

		## Write a record, and count each item that the callback adds.
		encode_record : Enc(scope), U64, (Fields(scope), (Fields(scope), Str, (Enc(scope) -> Try(Enc(scope), err)) -> Try(Fields(scope), err)) -> Try(Fields(scope), err)) -> Try(Enc(scope), err)
		encode_record = |enc, count, write| nest(enc, Head(5, count), Partial, write, add_field)

		## Write a dict, and count each entry that the callback adds.
		## The dictionary's NaN keys are its own: one nested in a value starts
		## with none, and the outer one's count is restored after it.
		encode_dict : Enc(scope), U64, (Entries(scope), (Entries(scope), (Enc(scope) -> Try(Enc(scope), err)), (Enc(scope) -> Try(Enc(scope), err)) -> Try(Entries(scope), err)) -> Try(Entries(scope), err)) -> Try(Enc(scope), err)
		encode_dict = |enc, count, write| nest(enc, Head(5, count), Full, write, add_entry)

		## Open the checked list; CBOR owns its count and end position.
		parse_list_start : Format, State(scope) -> Try([Counted({ len : U64, rest : State(scope) }), Uncounted(State(scope))], Error)
		parse_list_start = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_list_start(config, cursor)? {
			Counted({ len, rest }) => Ok(Counted({ len, rest: { cbor: config, reader: rest, handles: handles, dicts: dicts } }))
			Uncounted(rest) => Ok(Uncounted({ cbor: config, reader: rest, handles: handles, dicts: dicts }))
		}

		## Open the checked dict; CBOR owns its count and end position. The
		## parse notes the open dictionary until its keys are read, so a
		## handwritten parser that opens one here calls `parse_dict_after_key`
		## after each key, as a derived parser does.
		parse_dict_start : Format, State(scope) -> Try([Counted({ len : U64, rest : State(scope) }), Uncounted(State(scope))], Error)
		parse_dict_start = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_dict_start(config, cursor)? {
			Counted({ len, rest }) => Ok(Counted({ len, rest: { cbor: config, reader: rest, handles: handles, dicts: opened_dict(dicts, Left(len)) } }))
			Uncounted(rest) => Ok(Uncounted({ cbor: config, reader: rest, handles: handles, dicts: opened_dict(dicts, UntilDone) }))
		}

		## Open the checked record; CBOR owns its count and end position.
		parse_record_start : Format, State(scope) -> Try([Counted({ len : U64, rest : State(scope) }), Uncounted(State(scope))], Error)
		parse_record_start = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_record_start(config, cursor)? {
			Counted({ len, rest }) => Ok(Counted({ len, rest: { cbor: config, reader: rest, handles: handles, dicts: dicts } }))
			Uncounted(rest) => Ok(Uncounted({ cbor: config, reader: rest, handles: handles, dicts: dicts }))
		}

		## Advance within the checked container, preserving its associated handles.
		parse_list_next : Format, State(scope) -> Try([Item(State(scope)), Done(State(scope))], Error)
		parse_list_next = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_list_next(config, cursor)? {
			Item(reader) => Ok(Item({ cbor: config, reader, handles: handles, dicts: dicts }))
			Done(reader) => Ok(Done({ cbor: config, reader, handles: handles, dicts: dicts }))
		}

		## Advance within the checked container, preserving its associated handles.
		parse_list_after_item : Format, State(scope) -> Try([Continue(State(scope)), Done(State(scope))], Error)
		parse_list_after_item = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_list_after_item(config, cursor)? {
			Continue(reader) => Ok(Continue({ cbor: config, reader, handles: handles, dicts: dicts }))
			Done(reader) => Ok(Done({ cbor: config, reader, handles: handles, dicts: dicts }))
		}

		## Advance within the checked container, preserving its associated handles.
		parse_dict_next : Format, State(scope) -> Try([Entry(State(scope)), Done(State(scope))], Error)
		parse_dict_next = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_dict_next(config, cursor)? {
			Entry(reader) => Ok(Entry({ cbor: config, reader, handles: handles, dicts: dicts }))
			Done(reader) => Ok(Done({ cbor: config, reader, handles: handles, dicts: closed_dict(dicts) }))
		}

		## Advance within the checked container, preserving its associated handles.
		parse_dict_after_entry : Format, State(scope) -> Try([Continue(State(scope)), Done(State(scope))], Error)
		parse_dict_after_entry = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_dict_after_entry(config, cursor)? {
			Continue(reader) => Ok(Continue({ cbor: config, reader, handles: handles, dicts: dicts }))
			Done(reader) => Ok(Done({ cbor: config, reader, handles: handles, dicts: closed_dict(dicts) }))
		}

		## Advance within the checked container, preserving its associated handles.
		parse_record_after_field : Format, State(scope) -> Try([Continue(State(scope)), Done(State(scope))], Error)
		parse_record_after_field = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_record_after_field(config, cursor)? {
			Continue(reader) => Ok(Continue({ cbor: config, reader, handles: handles, dicts: dicts }))
			Done(reader) => Ok(Done({ cbor: config, reader, handles: handles, dicts: dicts }))
		}

		## Preserve the compiler's field shape in this wrapper. The explicit
		## annotation avoids https://github.com/roc-lang/roc/issues/13052.
		parse_record_field : Format, Encoding.FieldName.FieldNames(_shape), State(scope) -> Try([Field({ field : Encoding.FieldName(_shape), rest : State(scope) }), TryField({ name : Str, rest : State(scope) }), TryFieldCaseless({ name : Str, rest : State(scope) }), Continue(State(scope)), Done(State(scope))], Error)
		parse_record_field = |_, names, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_record_field(config, names, cursor)? {
			Field({ field, rest }) => Ok(Field({ field, rest: { cbor: config, reader: rest, handles: handles, dicts: dicts } }))
			TryField({ name, rest }) => Ok(TryField({ name, rest: { cbor: config, reader: rest, handles: handles, dicts: dicts } }))
			TryFieldCaseless({ name, rest }) => Ok(TryFieldCaseless({ name, rest: { cbor: config, reader: rest, handles: handles, dicts: dicts } }))
			Continue(reader) => Ok(Continue({ cbor: config, reader, handles: handles, dicts: dicts }))
			Done(reader) => Ok(Done({ cbor: config, reader, handles: handles, dicts: dicts }))
		}

		## Delegate the checked cursor transition without reading bytes here.
		skip_record_field : Format, State(scope) -> Try(State(scope), Error)
		skip_record_field = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.skip_record_field(config, cursor) {
			Ok(reader) => Ok({ cbor: config, reader, handles: handles, dicts: dicts })
			Err(problem) => Err(problem)
		}

		## Delegate the checked cursor transition without reading bytes here,
		## and count the key against the innermost open dictionary.
		parse_dict_after_key : Format, State(scope) -> Try(State(scope), Error)
		parse_dict_after_key = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_dict_after_key(config, cursor) {
			Ok(reader) => Ok({ cbor: config, reader, handles: handles, dicts: read_key(dicts) })
			Err(problem) => Err(problem)
		}

		## Delegate the checked cursor transition without reading bytes here.
		parse_tuple_start : Format, State(scope), U64 -> Try(State(scope), Error)
		parse_tuple_start = |_, { cbor: config, reader: cursor, handles, dicts }, count| match Cbor.parse_tuple_start(config, cursor, count) {
			Ok(reader) => Ok({ cbor: config, reader, handles: handles, dicts: dicts })
			Err(problem) => Err(problem)
		}

		## Delegate the checked cursor transition without reading bytes here.
		parse_tuple_next : Format, State(scope), U64, U64 -> Try(State(scope), Error)
		parse_tuple_next = |_, { cbor: config, reader: cursor, handles, dicts }, index, count| match Cbor.parse_tuple_next(config, cursor, index, count) {
			Ok(reader) => Ok({ cbor: config, reader, handles: handles, dicts: dicts })
			Err(problem) => Err(problem)
		}

		## Delegate the checked cursor transition without reading bytes here.
		parse_tuple_end : Format, State(scope), U64 -> Try(State(scope), Error)
		parse_tuple_end = |_, { cbor: config, reader: cursor, handles, dicts }, count| match Cbor.parse_tuple_end(config, cursor, count) {
			Ok(reader) => Ok({ cbor: config, reader, handles: handles, dicts: dicts })
			Err(problem) => Err(problem)
		}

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
		encode_key_str = |_, value, enc| Format.encode_str(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_str : Format, State(scope) -> Try({ value : Str, rest : State(scope) }, Error)
		parse_key_str = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_str(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_bool : Format, Bool, Enc(scope) -> Try(Enc(scope), [])
		encode_key_bool = |_, value, enc| Format.encode_bool(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_bool : Format, State(scope) -> Try({ value : Bool, rest : State(scope) }, Error)
		parse_key_bool = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_bool(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_u8 : Format, U8, Enc(scope) -> Try(Enc(scope), [])
		encode_key_u8 = |_, value, enc| Format.encode_u8(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_u8 : Format, State(scope) -> Try({ value : U8, rest : State(scope) }, Error)
		parse_key_u8 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_u8(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_i8 : Format, I8, Enc(scope) -> Try(Enc(scope), [])
		encode_key_i8 = |_, value, enc| Format.encode_i8(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_i8 : Format, State(scope) -> Try({ value : I8, rest : State(scope) }, Error)
		parse_key_i8 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_i8(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_u16 : Format, U16, Enc(scope) -> Try(Enc(scope), [])
		encode_key_u16 = |_, value, enc| Format.encode_u16(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_u16 : Format, State(scope) -> Try({ value : U16, rest : State(scope) }, Error)
		parse_key_u16 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_u16(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_i16 : Format, I16, Enc(scope) -> Try(Enc(scope), [])
		encode_key_i16 = |_, value, enc| Format.encode_i16(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_i16 : Format, State(scope) -> Try({ value : I16, rest : State(scope) }, Error)
		parse_key_i16 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_i16(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_u32 : Format, U32, Enc(scope) -> Try(Enc(scope), [])
		encode_key_u32 = |_, value, enc| Format.encode_u32(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_u32 : Format, State(scope) -> Try({ value : U32, rest : State(scope) }, Error)
		parse_key_u32 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_u32(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_i32 : Format, I32, Enc(scope) -> Try(Enc(scope), [])
		encode_key_i32 = |_, value, enc| Format.encode_i32(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_i32 : Format, State(scope) -> Try({ value : I32, rest : State(scope) }, Error)
		parse_key_i32 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_i32(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_u64 : Format, U64, Enc(scope) -> Try(Enc(scope), [])
		encode_key_u64 = |_, value, enc| Format.encode_u64(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_u64 : Format, State(scope) -> Try({ value : U64, rest : State(scope) }, Error)
		parse_key_u64 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_u64(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_i64 : Format, I64, Enc(scope) -> Try(Enc(scope), [])
		encode_key_i64 = |_, value, enc| Format.encode_i64(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_i64 : Format, State(scope) -> Try({ value : I64, rest : State(scope) }, Error)
		parse_key_i64 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_i64(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_u128 : Format, U128, Enc(scope) -> Try(Enc(scope), [])
		encode_key_u128 = |_, value, enc| Format.encode_u128(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_u128 : Format, State(scope) -> Try({ value : U128, rest : State(scope) }, Error)
		parse_key_u128 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_u128(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_i128 : Format, I128, Enc(scope) -> Try(Enc(scope), [])
		encode_key_i128 = |_, value, enc| Format.encode_i128(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_i128 : Format, State(scope) -> Try({ value : I128, rest : State(scope) }, Error)
		parse_key_i128 = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_i128(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## The same CBOR scalar form at a dictionary key position, noting a
		## NaN key in its dictionary (see `encode_key_f64`).
		encode_key_f32 : Format, F32, Enc(scope) -> Try(Enc(scope), [])
		encode_key_f32 = |_, value, { out, handles }| Ok({ out: write_f32(nan_noted(out, value.is_nan()), value), handles })

		## Apply CBOR's exact scalar-key rule to the checked cursor, and refuse
		## a zero whose other sign this dictionary already has as a key.
		parse_key_f32 : Format, State(scope) -> Try({ value : F32, rest : State(scope) }, Error)
		parse_key_f32 = |_, { cbor: config, reader: cursor, handles, dicts }| {
			parsed = Cbor.parse_key_f32(config, cursor)?
			zero = if (parsed.value != 0.0) NotZero else if (parsed.value.to_bits() == 0) Positive else Negative
			noted = float_key(dicts, zero) ? |BothZeros| Cbor.invalid_value(config, cursor)
			Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: noted } })
		}

		## The same CBOR scalar form at a dictionary key position, noting a
		## NaN key in its dictionary. NaN is not equal to itself, so a
		## dictionary can hold several NaN keys, but every NaN is written as
		## the one canonical NaN: a second NaN key in one dictionary would be
		## two equal CBOR keys, and the encode is refused with `NanKeys`
		## instead. One NaN key crosses and is read back as a NaN key.
		encode_key_f64 : Format, F64, Enc(scope) -> Try(Enc(scope), [])
		encode_key_f64 = |_, value, { out, handles }| Ok({ out: write_f64(nan_noted(out, value.is_nan()), value), handles })

		## Apply CBOR's exact scalar-key rule to the checked cursor, and refuse
		## a zero whose other sign this dictionary already has as a key.
		parse_key_f64 : Format, State(scope) -> Try({ value : F64, rest : State(scope) }, Error)
		parse_key_f64 = |_, { cbor: config, reader: cursor, handles, dicts }| {
			parsed = Cbor.parse_key_f64(config, cursor)?
			zero = if (parsed.value != 0.0) NotZero else if (parsed.value.to_bits() == 0) Positive else Negative
			noted = float_key(dicts, zero) ? |BothZeros| Cbor.invalid_value(config, cursor)
			Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: noted } })
		}

		## The same CBOR scalar form at a dictionary key position.
		encode_key_dec : Format, Dec, Enc(scope) -> Try(Enc(scope), [])
		encode_key_dec = |_, value, enc| Format.encode_dec(value, enc)

		## Apply CBOR's exact scalar-key rule to the checked cursor.
		parse_key_dec : Format, State(scope) -> Try({ value : Dec, rest : State(scope) }, Error)
		parse_key_dec = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_key_dec(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## A payload-free tag key uses the library's bare-text form.
		encode_key_tag : Format, Enc(scope), Str -> Try(Enc(scope), [])
		encode_key_tag = |_, enc, name| Format.encode_str(name, enc)

		## A typed tag key uses the same external-union bridge as a value.
		parse_key_tag_union : Format, Encoding.ParseTagUnionSpec(a, Format, State(scope), Error), State(scope) -> Try({ value : a, rest : State(scope) }, Error)
		parse_key_tag_union = |encoding, spec, state| Format.parse_tag_union(encoding, spec, state)

		## Write a bulk byte string without exposing the writer's representation.
		encode_bytes : Format, List(U8), Enc(scope) -> Try(Enc(scope), [])
		encode_bytes = |_, value, { out, handles }| Ok({ out: write_bytes(out, value), handles })

		## Read a bulk byte string, which may share the checked input buffer.
		parse_bytes : Format, State(scope) -> Try({ value : List(U8), rest : State(scope) }, Error)
		parse_bytes = |_, { cbor: config, reader: cursor, handles, dicts }| match Cbor.parse_bytes(config, cursor) {
			Ok(parsed) => Ok({ value: parsed.value, rest: { cbor: config, reader: parsed.rest, handles: handles, dicts: dicts } })
			Err(problem) => Err(problem)
		}

		## Associate a platform handle with metadata. The tuple of the
		## attachment index and those fields counts as one container.
		encode_handle : Format, { attachment : Attachment(scope), metadata : List(Field) }, Enc(scope) -> Try(Enc(scope), [])
		encode_handle = |format, { attachment, metadata }, { out: { tail, pieces, held }, handles }| {
			index = held.handle_count
			opened = { out: { tail, pieces, held: { ..held, handle_count: index + 1 } }, handles: One(attachment, handles) }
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
	## items is a contract fault naming the task. One that writes two equal
	## keys in one map is refused by the reader.
	##
	## The caller says how the payload is used. `AsGiven` keeps the order that
	## a record's fields and a dictionary's entries have, since both ends read
	## any order, and sorting costs most of an encode of rows. `ForLookup` is
	## for a payload that a host looks up by its bytes, such as the input that
	## a worker's prepared state was made from: equal values give the same
	## bytes, however their dictionaries were built.
	encode_with_handles : Str, a, KeyOrder -> Try({ bytes : List(U8), handles : List(Attachment(scope)) }, [TooDeep, NanKeys])
		where [a.encoder_for : Format -> (a, Enc(scope) -> Try(Enc(scope), []))]
	encode_with_handles = |name, value, order| match encode_payload(value, order) {
		Ok(Sent({ bytes, handles })) => Ok({ bytes, handles })
		Ok(TooDeep) => Err(TooDeep)
		Ok(NanKeys) => Err(NanKeys)
		Err(CountMismatch) => crash "contract: worker task \"${name}\" encoded the wrong number of CBOR items"
		Err(DuplicateMapKey) => crash "contract: worker task \"${name}\" encoded duplicate CBOR map keys"
	}

	## The order of a payload's keys (see `encode_with_handles`).
	KeyOrder : [AsGiven, ForLookup]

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
		encoded = WireCodec.encode_with_handles("payload", value, AsGiven)?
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
encode_payload : a, WireCodec.KeyOrder -> Try([Sent({ bytes : List(U8), handles : List(WireCodec.Attachment(scope)) }), TooDeep, NanKeys], [CountMismatch, DuplicateMapKey]) where [a.encoder_for : WireCodec.Format -> (a, WireCodec.Enc(scope) -> Try(WireCodec.Enc(scope), []))]
encode_payload = |value, order| {
	Shape : a
	encoding = WireCodec.Format.{}
	{ out: { tail, pieces, held }, handles: met } = Shape.encoder_for(encoding)(value, { out: { tail: List.with_capacity(tail_bytes), pieces: Start, held: nothing_held }, handles: NoHandle })?
	if held.over {
		Ok(TooDeep)
	} else if held.nan_keys {
		Ok(NanKeys)
	} else if held.bad or held.owe or held.level != 0 {
		Err(CountMismatch)
	} else {
		joined = gathered({ tail, pieces, held }, 0)
		bytes = with_short_heads(joined.tail, held.short)
		handles = in_order(met, held.handle_count)
		match order {
			AsGiven => Ok(Sent({ bytes, handles }))
			ForLookup => Ok(Sent({ bytes: sorted_keys(bytes)?, handles }))
		}
	}
}

## Package-local checked reader entrypoint. The complete CBOR walk happens
## before typed callbacks, which carry the actual owned handles unchanged.
decode_payload : List(U8), List(WireCodec.Attachment(scope)) -> Try(a, WireCodec.Error) where [a.parser_for : WireCodec.Format -> (WireCodec.State(scope) -> Try({ value : a, rest : WireCodec.State(scope) }, WireCodec.Error))]
decode_payload = |bytes, handles| {
	Shape : a
	opened = Cbor.Reader.new(bytes, { unknown_fields: Reject, max_depth: max_cbor_depth, forms: Encoder })?
	encoding = WireCodec.Format.{}
	{ value, rest } = Shape.parser_for(encoding)({ cbor: opened.cbor, reader: opened.reader, handles, dicts: no_dicts })?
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
## Derived from what the writer writes:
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
too_deep : WireCodec.Output -> WireCodec.Output
too_deep = |out| {
	{ tail, pieces, held } = begin(out)
	{ tail: tail.append(0xf6), pieces, held: { ..held, over: Bool.True } }
}

## Note a dictionary key that is or is not NaN: the second NaN key of one
## dictionary marks the encode to be refused (`NanKeys`).
nan_noted : WireCodec.Output, Bool -> WireCodec.Output
nan_noted = |out, nan| if !nan {
	out
} else {
	{ tail, pieces, held } = out
	{ tail, pieces, held: if (held.nan_key) { ..held, nan_keys: Bool.True } else { ..held, nan_key: Bool.True } }
}

## The length at which the tail becomes a piece. An append copies at most
## one tail and its own bytes. A longer tail makes each copy dearer, and a
## shorter one makes more pieces.
piece_bytes : U64
piece_bytes = 256

## The room of a new tail: a full piece and the item that fills it.
tail_bytes : U64
tail_bytes = 2 * piece_bytes

## The state of an encode before its one root item.
nothing_held : WireCodec.Held
nothing_held = {
	sealed: 0,
	short: NoShort,
	handle_count: 0,
	depth: 0,
	over: Bool.False,
	nan_key: Bool.False,
	nan_keys: Bool.False,
	left: 0,
	owe: Bool.True,
	list: Plain,
	level: 0,
	next: 1,
	bad: Bool.False,
}

## A tail with room for the next item: a full one becomes a piece.
roomy : WireCodec.Output -> WireCodec.Output
roomy = |{ tail, pieces, held }| if tail.len() < piece_bytes {
	{ tail, pieces, held }
} else {
	sealed = held.sealed + tail.len()
	{ tail: List.with_capacity(tail_bytes), pieces: More(tail, pieces), held: { ..held, sealed } }
}

## Start one item: it takes the open place, and writes the head of the list
## that it is the first item of. Without an open place it is one item too many.
begin : WireCodec.Output -> WireCodec.Output
begin = |out| {
	{ tail, pieces, held } = roomy(out)
	taken = { ..held, owe: Bool.False, bad: held.bad or !held.owe }
	match held.list {
		Plain => { tail, pieces, held: taken }
		Pending(count) => { tail: put_head(tail, 4, count), pieces, held: { ..taken, list: Plain } }
		Bytes(string) => as_array({ tail, pieces, held: { ..taken, list: Plain } }, string)
	}
}

## Write a byte string again as a list of numbers, for an item that is not a
## `U8`. Only a handwritten encoder puts one after a `U8`.
as_array : WireCodec.Output, { start : U64, count : U64 } -> WireCodec.Output
as_array = |out, { start, count }| {
	{ tail, pieces, held } = gathered(out, start)
	at = start - held.sealed
	bytes = tail.drop_first(at + head_bytes(count))
	{ tail: bytes.fold(put_head(tail.take_first(at), 4, count), |bytes_out, byte| put_head(bytes_out, 0, byte.to_u64())), pieces, held }
}

## The same output with a tail that begins at `from` or before it.
gathered : WireCodec.Output, U64 -> WireCodec.Output
gathered = |{ tail, pieces, held }, from| if held.sealed <= from {
	{ tail, pieces, held }
} else {
	var $parts = [tail]
	var $pieces = pieces
	var $sealed = held.sealed
	while $sealed > from {
		match $pieces {
			More(piece, before) => {
				$sealed = $sealed - piece.len()
				$parts = $parts.append(piece)
				$pieces = before
			}
			Start => crash "internal: WireCodec: the pieces are shorter than their length"
		}
	}
	var $tail = List.with_capacity($parts.fold(0, |sum, part| sum + part.len()))
	while !$parts.is_empty() {
		$tail = $tail.concat($parts.last() ?? [])
		$parts = $parts.drop_last(1)
	}
	{ tail: $tail, pieces: $pieces, held: { ..held, sealed: $sealed } }
}

## The attachments in the order they were met, which their numbers name.
in_order : WireCodec.Handles(scope), U64 -> List(WireCodec.Attachment(scope))
in_order = |handles, count| {
	var $last_first = List.with_capacity(count)
	var $handles = handles
	var $more = count > 0
	while $more {
		match $handles {
			One(attachment, before) => {
				$last_first = $last_first.append(attachment)
				$handles = before
			}
			NoHandle => {
				$more = Bool.False
			}
		}
	}
	$last_first.rev()
}

## The bytes with the right head for each record that has fewer fields than
## its head says. Its optional fields that are absent are known only at its
## end, when the head can be in a full piece.
with_short_heads : List(U8), WireCodec.ShortRecords -> List(U8)
with_short_heads = |bytes, short| match short {
	NoShort => bytes
	Short(_, _) => {
		var $records = []
		var $short = short
		var $more = Bool.True
		while $more {
			match $short {
				Short(record, before) => {
					$records = $records.append(record)
					$short = before
				}
				NoShort => {
					$more = Bool.False
				}
			}
		}
		var $out = List.with_capacity(bytes.len())
		var $from = 0.U64
		for { at, said, held } in $records.sort_with(|a, b| if (a.at < b.at) Before else After) {
			$out = put_head($out.concat(bytes.sublist({ start: $from, len: at - $from })), 5, held)
			$from = at + head_bytes(said)
		}
		$out.concat(bytes.drop_first($from))
	}
}

## The bytes with the entries of each map in the order of RFC 8949 4.2.1. The
## read keeps a double key, which the sort then finds, so any refusal of the
## read is a fault of the writer here.
sorted_keys : List(U8) -> Try(List(U8), [CountMismatch, DuplicateMapKey])
sorted_keys = |bytes| {
	raw : Cbor.Raw
	raw = match Cbor.parse_with(bytes, { max_depth: max_cbor_depth, duplicate_keys: First }) {
		Ok(read) => read
		Err(problem) => crash "internal: WireCodec: roc-cbor cannot read what was written: ${Str.inspect(problem)}"
	}
	Cbor.encode_with(raw, { key_order: Sorted })
}

## Write a container: its heads, then the items that `write` adds in `count`
## places. A record can leave places empty (`Partial`), because an optional
## field that is absent is not added.
nest : WireCodec.Enc(scope), Heads, [Full, Partial], (WireCodec.Items(scope), add -> Try(WireCodec.Items(scope), err)), add -> Try(WireCodec.Enc(scope), err)
nest = |{ out, handles }, heads, need, write, add| if out.held.depth >= max_nesting {
	Ok({ out: too_deep(out), handles })
} else {
	{ inside, around } = open_container(out, heads)
	match write({ out: inside, handles }, add) {
		Ok({ out: written, handles: met }) => Ok({ out: closed(written, around, need), handles: met })
		Err(problem) => Err(problem)
	}
}

## How a container starts: a list whose head comes with its first item, an
## array or a map, or a tag with its payloads.
Heads : [Later(U64), Head(U8, U64), Keyed(Str, U64)]

## What the output says again after a container: its counts from before, and
## where the container's head is and how many places it has.
Around : { depth : U64, left : U64, level : U64, nan_key : Bool, at : U64, count : U64, own : U64 }

## The output inside a new container.
open_container : WireCodec.Output, Heads -> { inside : WireCodec.Output, around : Around }
open_container = |out, heads| {
	{ tail, pieces, held } = begin(out)
	{ depth, left, level, nan_key, next, sealed, .. } = held
	at = sealed + tail.len()
	(count, list) = match heads {
		Later(n) => (n, Pending(n))
		Head(_, n) | Keyed(_, n) => (n, Plain)
	}
	{
		inside: { tail: put_heads(tail, heads), pieces, held: { ..held, depth: depth + 1, nan_key: Bool.False, left: count, owe: Bool.False, list, level: next, next: next + 1 } },
		around: { depth, left, level, nan_key, at, count, own: next },
	}
}

## The output after a container, with its items counted.
closed : WireCodec.Output, Around, [Full, Partial] -> WireCodec.Output
closed = |{ tail, pieces, held }, { depth, left, level, nan_key, at, count, own }, need| {
	# A list with no item still has its head to write.
	done = if (held.list == Pending(count)) put_head(tail, 4, count) else tail
	whole = held.level == own and !held.owe and (need == Partial or held.left == 0)
	short = if (whole and held.left > 0) Short({ at, said: count, held: count - held.left }, held.short) else held.short
	{ tail: done, pieces, held: { ..held, short, depth, nan_key, left, level, owe: Bool.False, list: Plain, bad: held.bad or !whole } }
}

## The heads of a container. A list's comes with its first item (`Later`). A
## tag is a map of its name to its payload, or to a list of several.
put_heads : List(U8), Heads -> List(U8)
put_heads = |out, heads| match heads {
	Later(_) => out
	Head(major, count) => put_head(out, major, count)
	Keyed(name, 1) => put_text(put_head(out, 5, 1), name)
	Keyed(name, count) => put_head(put_text(put_head(out, 5, 1), name), 4, count)
}

## Add one item to a list, a tuple or a tag.
add_item : WireCodec.Items(scope), (WireCodec.Enc(scope) -> Try(WireCodec.Enc(scope), err)) -> Try(WireCodec.Items(scope), err)
add_item = |{ out, handles }, write_value| as_items(write_value({ out: opened_place(out, 1), handles }))

## Add one field to a record: its name, then its value.
add_field : WireCodec.Items(scope), Str, (WireCodec.Enc(scope) -> Try(WireCodec.Enc(scope), err)) -> Try(WireCodec.Items(scope), err)
add_field = |{ out, handles }, name, write_value| as_items(write_value({ out: named_place(out, name), handles }))

## Add one entry to a dictionary: its key, then its value in the same place.
add_entry : WireCodec.Items(scope), (WireCodec.Enc(scope) -> Try(WireCodec.Enc(scope), err)), (WireCodec.Enc(scope) -> Try(WireCodec.Enc(scope), err)) -> Try(WireCodec.Items(scope), err)
add_entry = |{ out, handles }, write_key, write_value| match write_key({ out: opened_place(out, 1), handles }) {
	Ok({ out: keyed, handles: met }) => as_items(write_value({ out: opened_place(keyed, 0), handles: met }))
	Err(problem) => Err(problem)
}

## Open one place for an item. It uses up a place of the container, or is the
## value beside a key, which has used it. The place before must have its item.
opened_place : WireCodec.Output, U64 -> WireCodec.Output
opened_place = |{ tail, pieces, held }, used| {
	bad = held.bad or held.owe or held.left < used
	left = if (held.left < used) 0 else held.left - used
	{ tail, pieces, held: { ..held, left, owe: Bool.True, bad } }
}

## Write a field's name and open a place for its value.
named_place : WireCodec.Output, Str -> WireCodec.Output
named_place = |{ tail, pieces, held }, name| opened_place({ tail: put_text(tail, name), pieces, held }, 1)

## The container again, after an item.
as_items : Try(WireCodec.Enc(scope), err) -> Try(WireCodec.Items(scope), err)
as_items = |written| match written {
	Ok({ out, handles }) => Ok({ out, handles })
	Err(problem) => Err(problem)
}

write_str : WireCodec.Output, Str -> WireCodec.Output
write_str = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: put_text(tail, value), pieces, held }
}

write_bool : WireCodec.Output, Bool -> WireCodec.Output
write_bool = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: tail.append(if (value) 0xf5 else 0xf4), pieces, held }
}

## A number of 8 bits. The first one of a list makes the list a byte string.
write_u8 : WireCodec.Output, U8 -> WireCodec.Output
write_u8 = |out, value| {
	{ held, .. } = out
	match held.list {
		Pending(count) if held.owe => {
			{ tail, pieces, held: after } = roomy(out)
			start = after.sealed + tail.len()
			{ tail: put_head(tail, 2, count).append(value), pieces, held: { ..after, owe: Bool.False, list: Bytes({ start, count }) } }
		}
		Bytes(_) if held.owe => {
			{ tail, pieces, held: after } = roomy(out)
			{ tail: tail.append(value), pieces, held: { ..after, owe: Bool.False } }
		}
		_ => {
			{ tail, pieces, held: after } = begin(out)
			{ tail: put_head(tail, 0, value.to_u64()), pieces, held: after }
		}
	}
}

write_u16 : WireCodec.Output, U16 -> WireCodec.Output
write_u16 = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: put_head(tail, 0, value.to_u64()), pieces, held }
}

write_u32 : WireCodec.Output, U32 -> WireCodec.Output
write_u32 = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: put_head(tail, 0, value.to_u64()), pieces, held }
}

write_u64 : WireCodec.Output, U64 -> WireCodec.Output
write_u64 = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: put_head(tail, 0, value), pieces, held }
}

write_i8 : WireCodec.Output, I8 -> WireCodec.Output
write_i8 = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: put_int(tail, value.to_i64()), pieces, held }
}

write_i16 : WireCodec.Output, I16 -> WireCodec.Output
write_i16 = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: put_int(tail, value.to_i64()), pieces, held }
}

write_i32 : WireCodec.Output, I32 -> WireCodec.Output
write_i32 = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: put_int(tail, value.to_i64()), pieces, held }
}

write_i64 : WireCodec.Output, I64 -> WireCodec.Output
write_i64 = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: put_int(tail, value), pieces, held }
}

write_u128 : WireCodec.Output, U128 -> WireCodec.Output
write_u128 = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: tail.concat(finished(Cbor.encode_u128(value, Cbor.Writer.new({})))), pieces, held }
}

write_i128 : WireCodec.Output, I128 -> WireCodec.Output
write_i128 = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: tail.concat(finished(Cbor.encode_i128(value, Cbor.Writer.new({})))), pieces, held }
}

write_f32 : WireCodec.Output, F32 -> WireCodec.Output
write_f32 = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: tail.concat(finished(Cbor.encode_f32(value, Cbor.Writer.new({})))), pieces, held }
}

write_f64 : WireCodec.Output, F64 -> WireCodec.Output
write_f64 = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: tail.concat(finished(Cbor.encode_f64(value, Cbor.Writer.new({})))), pieces, held }
}

write_dec : WireCodec.Output, Dec -> WireCodec.Output
write_dec = |out, value| {
	{ tail, pieces, held } = begin(out)
	{ tail: tail.concat(finished(Cbor.encode_dec(value, Cbor.Writer.new({})))), pieces, held }
}

write_bytes : WireCodec.Output, List(U8) -> WireCodec.Output
write_bytes = |out, value| {
	{ tail, pieces, held } = begin(out)
	headed = put_head(tail, 2, value.len())
	if value.len() < piece_bytes {
		{ tail: headed.concat(value), pieces, held }
	} else {
		# A long byte string is a piece by itself, with no copy.
		sealed = held.sealed + headed.len() + value.len()
		{ tail: List.with_capacity(tail_bytes), pieces: More(value, More(headed, pieces)), held: { ..held, sealed } }
	}
}

## The shortest head of an item (RFC 8949 3): its major type and a number.
put_head : List(U8), U8, U64 -> List(U8)
put_head = |out, major, n| {
	kind = major.shl_wrap(5)
	if n < 24 {
		out.append(kind.bitwise_or(n.to_u8_wrap()))
	} else if n < 0x100 {
		out.append(kind.bitwise_or(24)).append(n.to_u8_wrap())
	} else if n < 0x10000 {
		put_u16(out.append(kind.bitwise_or(25)), n)
	} else if n < 0x100000000 {
		put_u32(out.append(kind.bitwise_or(26)), n)
	} else {
		put_u32(put_u32(out.append(kind.bitwise_or(27)), n.shr_zf_wrap(32)), n)
	}
}

## One number as roc-cbor writes it. Its forms of a float, a decimal and a
## number past 64 bits are the ones that its reader accepts.
finished : Try(Cbor.Writer, []) -> List(U8)
finished = |written| {
	Ok(writer) = written
	match Cbor.Writer.finish(writer) {
		Ok(bytes) => bytes
		Err(CountMismatch) | Err(DuplicateMapKey) => crash "internal: WireCodec: a number is one item"
	}
}

## How many bytes `put_head` writes.
head_bytes : U64 -> U64
head_bytes = |n| if (n < 24) 1 else if (n < 0x100) 2 else if (n < 0x10000) 3 else if (n < 0x100000000) 5 else 9

## A number in two bytes, the higher first.
put_u16 : List(U8), U64 -> List(U8)
put_u16 = |out, n| out.append(n.shr_zf_wrap(8).to_u8_wrap()).append(n.to_u8_wrap())

## A number in four bytes.
put_u32 : List(U8), U64 -> List(U8)
put_u32 = |out, n| put_u16(put_u16(out, n.shr_zf_wrap(16)), n)

## A number that can be negative: -1 - n has a major type of its own.
put_int : List(U8), I64 -> List(U8)
put_int = |out, n| if (n >= 0) put_head(out, 0, n.to_u64_wrap()) else put_head(out, 1, (-1 - n).to_u64_wrap())

## A text's head and bytes, with no copy of the text into a new list.
put_text : List(U8), Str -> List(U8)
put_text = |out, text| Json.append_json_string_bytes(put_head(out, 3, text.count_utf8_bytes()), text)

## The reader's configuration in a parser state, which every `Cbor.parse_*`
## step takes.
config_of : WireCodec.State(scope) -> Cbor
config_of = |{ cbor, .. }| cbor

## The cursor of a parser state, for a diagnostic position or the end check.
reader_of : WireCodec.State(scope) -> Cbor.Reader
reader_of = |{ reader, .. }| reader

## The handles a parser state was handed, which an attachment's place indexes.
handles_of : WireCodec.State(scope) -> List(WireCodec.Attachment(scope))
handles_of = |{ handles, .. }| handles

## The same parser state at another cursor, for a tag's map read directly.
with_reader : WireCodec.State(scope), Cbor.Reader -> WireCodec.State(scope)
with_reader = |{ cbor, handles, dicts, .. }, reader| { cbor, reader, handles, dicts }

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

## What a handwritten encoder can do wrong with the items of a container, and
## one thing that is allowed: `Mixed`, a list that starts with numbers of 8
## bits and goes on with a text and a record that leaves a field out.
Handwritten := [TooFew, TooMany, Twice, Nothing, Kept, SameKey, Mixed(U64)].{
	encoder_for : WireCodec.Format -> (Handwritten, WireCodec.Enc({}) -> Try(WireCodec.Enc({}), []))
	encoder_for = |_| |shape, enc| {
		one = |item| WireCodec.Format.encode_u16(1, item)
		match shape {
			TooFew => WireCodec.Format.encode_list(enc, 2, |items, add| add(items, one))
			TooMany => WireCodec.Format.encode_list(enc, 1, |items, add| add(add(items, one)?, one))
			Twice => WireCodec.Format.encode_list(enc, 1, |items, add| add(items, |item| one(one(item)?)))
			Nothing => WireCodec.Format.encode_list(enc, 1, |items, add| add(items, |item| Ok(item)))
			Kept => WireCodec.Format.encode_list(enc, 1, |items, add| add(items, |_| one(enc)))
			SameKey => WireCodec.Format.encode_dict(enc, 2, |entries, add| add(add(entries, one, one)?, one, one))
			Mixed(bytes) =>
				WireCodec.Format.encode_list(
					enc,
					bytes + 2,
					|items, add| {
						var $items = items
						for _ in (0.U64).until(bytes) {
							$items = add($items, |item| WireCodec.Format.encode_u8(200, item))?
						}
						$items = add($items, |item| WireCodec.Format.encode_str("end", item))?
						add($items, |item| WireCodec.Format.encode_record(item, 2, |fields, field| field(fields, "a", one)))
					},
				)
		}
	}
}

## The bytes of a payload, or what the writer says is wrong with it.
handwritten : Handwritten, WireCodec.KeyOrder -> [Bytes(List(U8)), Miscounted, DoubleKey, Other]
handwritten = |shape, order| match encode_payload(shape, order) {
	Ok(Sent({ bytes, .. })) => Bytes(bytes)
	Err(CountMismatch) => Miscounted
	Err(DuplicateMapKey) => DoubleKey
	_ => Other
}

## Each place of a container takes exactly one item, written with the state
## that the place was given.
expect {
	shapes = [Handwritten.TooFew, Handwritten.TooMany, Handwritten.Twice, Handwritten.Nothing, Handwritten.Kept]
	shapes.map(|shape| handwritten(shape, AsGiven)) == List.repeat(Miscounted, 5)
}

## A key written twice is found when the keys are sorted.
expect handwritten(Handwritten.SameKey, ForLookup) == DoubleKey

## A list is written again as numbers when an item is not a `U8`, whether its
## start is in the tail or in a piece before it. A record after it still gets
## the head for the fields that it has.
expect [1.U64, 3, piece_bytes, 3 * piece_bytes].all(
	|count| {
		numbers = List.repeat(200.U8, count).fold(put_head([], 4, count + 2), |out, byte| put_head(out, 0, byte.to_u64()))
		handwritten(Handwritten.Mixed(count), AsGiven) == Bytes(put_text(numbers, "end").concat([0xa1, 0x61, 'a', 1]))
	},
)

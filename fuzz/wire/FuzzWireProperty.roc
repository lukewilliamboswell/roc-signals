import star.Fuzz
import star.Star
import Saved
import cbor.Cbor
import engine.EngineHost
import engine.WireCodec
import engine.Wire

## The worker wire format is total and canonical over arbitrary bytes.
##
## Every input is decoded as `Rich`, which reaches every shape derivation
## covers, and as `Canon` and several small types, which avoid the two shapes
## whose encoding is not a function of equality (floats keep their bit
## patterns; sets keep their iteration order and drop duplicates). For every
## type, decoding never crashes and its peak memory stays within a constant
## factor of the input's length. A decoded `Rich` re-encodes to a payload that
## decodes again to the same encoding. For the canonical types the decoder
## must also be strict: an input it accepts is as long as the encoding of the
## value it decodes to, and that encoding decodes to the same value, so a lax
## rule (a non-minimal count, a key met twice) is caught as soon as mutation
## reaches it. The order of a record's fields is not such a rule.
##
## Every input is also decoded as `Filed`, a value holding files, against a
## table of two handles: decoding stays within the bound, every decoded file
## is a table entry's handle with the name, type and range its payload
## gives, a range that lies within its size, and a decoded value re-encodes
## to a payload and file list that decode back to it.
##
## In the writer's direction, every input also describes a `Gen`, a value
## nested on either side of the writer's bound with the deepest leaves: a
## value the writer accepts is read back equal.
Shape : [Dot, Circle(F64), Rect({ w : U32, h : U32 }), Path(List((I16, I16)))]

Kind : [A, B(U16, Str), C({ x : I8 })]

Profile : { name : Str, nick ?: Str, age ?: U8 }

## A recursive type, which recurses through a record field and a list.
Node := [Leaf(Str), Branch({ label : U8, kids : List(Node) })].{
	parser_for : _
	encoder_for : _
	is_eq : _
}

Rich : {
	id : U64,
	small : (I8, U16, I32, I128, U128),
	ratio : F32,
	score : F64,
	money : Dec,
	ok : Bool,
	shapes : List(Shape),
	index : Dict(Str, List(U16)),
	seen : Set(I64),
	who : Profile,
	blob : Wire.Bytes,
	tree : Node,
	note : Try(Str, [Missing]),
}

## A recursive type the writer's direction builds from an input: each
## counted level is a tag with two payloads, one with one, a record or a
## list, and the leaves are the deepest a level can hold.
Gen := [Link(Gen, Dec), Wide(Gen, U128), One(Gen), Wrap({ inner : Gen }), Items(List(Gen)), End].{
	parser_for : _
	encoder_for : _
	is_eq : _
}

## The leaves `Gen` holds: a `Dec` with a 64-bit and with a bignum
## mantissa, and a `U128` within and past 64 bits.
dec_leaves : List(Dec)
dec_leaves = [0.5, 100000000000.000000001, -100000000000.000000001, 100.0 / 3.0, 7]

u128_leaves : List(U128)
u128_leaves = [1, 18446744073709551616, U128.highest]

## The `Gen` an input describes: its first byte is the number of levels
## (so both sides of the writer's bound are reached), and each later byte
## chooses a level's shape and leaf, those bytes repeating as needed.
gen_of : List(U8) -> Gen
gen_of = |input| {
	levels = input.first() ?? 0
	rest = input.drop_first(1)
	at = |i| if (rest.is_empty()) 0 else rest.get(i % rest.len()) ?? 0
	var $value = Gen.End
	for i in (0.U64).until(levels.to_u64()) {
		choice = at(i)
		$value = match choice % 5 {
			0 => Gen.Link($value, dec_leaves.get((choice // 5).to_u64() % dec_leaves.len()) ?? 0)
			1 => Gen.Wide($value, u128_leaves.get((choice // 5).to_u64() % u128_leaves.len()) ?? 0)
			2 => Gen.One($value)
			3 => Gen.Wrap({ inner: $value })
			_ => Gen.Items([$value])
		}
	}
	$value
}

## Why the `Gen` an input describes breaks the writer's promise, if it
## does: a value the writer accepts is read back equal.
written_problem : List(U8) -> Try({}, Str)
written_problem = |input| {
	value = gen_of(input)
	match WireCodec.try_encode(value) {
		Ok(bytes) => {
			back : Try(Gen, WireCodec.Error)
			back = WireCodec.decode(bytes)
			match back {
				Ok(again) if again == value => Ok({})
				Ok(_) => Err("a written Gen is read back as another value")
				Err(problem) => Err("a written Gen is refused by the reader: ${Str.inspect(problem)}")
			}
		}
		Err(TooDeep) => Ok({})
		Err(NanKeys) => Err("a Gen, which has no dictionary, holds two NaN keys")
	}
}

## Crash when the `Gen` an input describes breaks the writer's promise.
written! : List(U8) => {}
written! = |input| match written_problem(input) {
	Ok({}) => {}
	Err(problem) => crash problem
}

## A test platform's attachment route and typed metadata. The same
## CBOR references exercise the canonical tuple without a Web type.
Scope : [First, Second]

Slot : WireCodec.Attachment(Scope)

Facts : { name : Str, mime : Str, size : U64, start : U64, len : U64 }

Ref := { slot : Slot, facts : Facts }.{
	is_eq : _

	encoder_for : WireCodec.Format -> (Ref, WireCodec.Enc(Scope) -> Try(WireCodec.Enc(Scope), []))
	encoder_for = |format| |ref, state| {
		{ name, mime, size, start, len } = ref.facts
		WireCodec.Format.encode_handle(format, { attachment: ref.slot, metadata: [Text(name), Text(mime), Number(size), Number(start), Number(len)] }, state)
	}

	parser_for : WireCodec.Format -> (WireCodec.State(Scope) -> Try({ value : Ref, rest : WireCodec.State(Scope) }, WireCodec.Error))
	parser_for = |format| |state| {
		{ value: { attachment, metadata }, rest } = WireCodec.Format.parse_handle(format, { fields: [Text, Text, Number, Number, Number], state })?
		match metadata {
			[Text(name), Text(mime), Number(size), Number(start), Number(len)] if start <= size and len <= size - start =>
				Ok({ value: Ref.{ slot: attachment, facts: { name, mime, size, start, len } }, rest })
			_ => Err(WireCodec.Format.invalid_value(format, rest))
		}
	}
}

## A payload with several attachments and an optional attachment field.
Filed : { title : Str, docs : List(Ref), extra : Try(Ref, [Missing]) }

table_of : {} -> List(Slot)
table_of = |_| [
	WireCodec.hold_attachment({ handle: EngineHost.handle_from_box(Box.box(1)), scope: First }),
	WireCodec.hold_attachment({ handle: EngineHost.handle_from_box(Box.box(2)), scope: Second }),
]

decode_filed : List(U8), List(Slot) -> Try(Filed, WireCodec.Error)
decode_filed = |input, table| WireCodec.decode_with_handles(input, table, First)

Canon : {
	id : U64,
	small : (I8, U16, I32, I128, U128),
	money : Dec,
	ok : Bool,
	kinds : List(Kind),
	index : Dict(Str, U8),
	keyed : Dict(U32, List(Bool)),
	colors : Dict([Red, Green, Blue], I16),
	who : List(Profile),
	blob : Wire.Bytes,
	tree : Node,
	note : Try(Str, [Missing]),
}

## Peak decoder memory may grow by this much per input byte: the largest
## in-memory size either type gives one encoded byte, doubled for list growth.
bytes_per_input_byte : U64
bytes_per_input_byte = 64

## Peak decoder memory independent of the input's length: the frame stack and
## cached field names at the deepest nesting, and allocator rounding.
fixed_bytes : U64
fixed_bytes = 65536

decode_rich : List(U8) -> Try(Rich, WireCodec.Error)
decode_rich = |bytes| WireCodec.decode(bytes)

decode_canon : List(U8) -> Try(Canon, WireCodec.Error)
decode_canon = |bytes| WireCodec.decode(bytes)

decode_strs : List(U8) -> Try(List(Str), WireCodec.Error)
decode_strs = |bytes| WireCodec.decode(bytes)

decode_words : List(U8) -> Try(Dict(Str, U8), WireCodec.Error)
decode_words = |bytes| WireCodec.decode(bytes)

decode_profiles : List(U8) -> Try(List(Profile), WireCodec.Error)
decode_profiles = |bytes| WireCodec.decode(bytes)

decode_kinds : List(U8) -> Try(List(Kind), WireCodec.Error)
decode_kinds = |bytes| WireCodec.decode(bytes)

decode_node : List(U8) -> Try(Node, WireCodec.Error)
decode_node = |bytes| WireCodec.decode(bytes)

decode_colors : List(U8) -> Try(Dict([Red, Green, Blue], List(I16)), WireCodec.Error)
decode_colors = |bytes| WireCodec.decode(bytes)

## Preferred scalar forms still must not let numeric float-key aliases overwrite entries.
decode_float_keys : List(U8) -> Try(Dict(F64, Str), WireCodec.Error)
decode_float_keys = |bytes| WireCodec.decode(bytes)

## Crash unless a decode's peak memory is within the bound for `input`.
check_bound! : Str, List(U8), Star.Stats => {}
check_bound! = |label, input, stats| {
	grown = if (stats.peak_live_bytes > stats.entry_live_bytes) stats.peak_live_bytes - stats.entry_live_bytes else 0
	bound = bytes_per_input_byte * input.len() + fixed_bytes
	if grown > bound {
		crash "decoding ${input.len().to_str()} bytes as ${label} peaked ${grown.to_str()} bytes above its entry, over the bound of ${bound.to_str()}"
	}
	{}
}

## Decode `input` as the canonical type `a`, within the memory bound. An
## accepted input must be the encoding of the value it decodes to, but for the
## order of the fields.
canonical! : Str, List(U8), (List(U8) -> Try(a, WireCodec.Error)) => {} where [a.Wire.Sendable, a.is_eq : a, a -> Bool]
canonical! = |label, input, decode| {
	measured = Star.measure!(label, || decode(input))
	check_bound!(label, input, measured.stats)
	match measured.value {
		# The reader's backstop counts CBOR levels and admits values nested
		# past the writer's bound on the app's own levels; such a value is
		# refused as `TooDeep`, never written as other bytes. The reader
		# refuses two equal keys in one map, and every NaN is read from the
		# one canonical form, so an accepted input never holds two NaN keys
		# in one dictionary.
		Ok(value) => match WireCodec.try_encode(value) {
			Ok(bytes) if bytes.len() != input.len() => crash "an accepted ${label} input is not as long as the encoding of the value it decodes to"
			Ok(bytes) if bytes != input and decode(bytes) != Ok(value) => crash "the encoding of an accepted ${label} input decodes to another value"
			Ok(_) => {}
			Err(TooDeep) => {}
			Err(NanKeys) => crash "an accepted ${label} input holds two NaN keys in one dictionary"
		}
		Err(_) => {}
	}
}

test! : List(U8) => Fuzz.Outcome
test! = |input| {
	# A value of every field is written for a lookup in a built program too, as
	# the `expect`s below do in `roc test`.
	if input == Saved.canon and decode_canon(input).map_ok(looked_up) != Ok(Ok(input)) {
		crash "the full Canon is written for a lookup as other bytes"
	}
	rich = Star.measure!("Rich", || decode_rich(input))
	check_bound!("Rich", input, rich.stats)
	match rich.value {
		Ok(value) => match WireCodec.try_encode(value) {
			Ok(payload) => {
				# Raw checks the strict whole item without building a Value tree
				# the check would not use.
				well_formed : Try(Cbor.Raw, _)
				well_formed = Cbor.Raw.from_bytes(payload)
				if well_formed.is_err() {
					crash "an encoded Rich is not a CBOR item"
				}
				match decode_rich(payload) {
					Ok(again) if WireCodec.try_encode(again) == Ok(payload) => {}
					Ok(_) => crash "a re-encoded Rich decodes to a value with a different encoding"
					Err(problem) => crash "a re-encoded Rich is refused: ${Str.inspect(problem)}"
				}
			}
			# Nested past the writer's bound, as the canonical rule allows.
			Err(TooDeep) => {}
			Err(NanKeys) => crash "a decoded Rich, whose dictionary keys are text, holds two NaN keys"
		}
		Err(_) => {}
	}
	table = table_of({})
	filed = Star.measure!("Filed", || decode_filed(input, table))
	check_bound!("Filed", input, filed.stats)
	match filed.value {
		Ok(value) => {
			all = match value.extra {
				Ok(f) => value.docs.append(f)
				Err(_) => value.docs
			}
			if !all.all(|f| table.contains(f.slot)) {
				crash "a decoded file is not a table entry's handle"
			}
			if !all.all(|f| within(f.facts)) {
				crash "a decoded file's range lies outside its size"
			}
			again = match WireCodec.encode_with_handles("wire fuzz", value, AsGiven, First) {
				Ok(encoded) => encoded
				Err(TooDeep) => crash "a decoded Filed, which cannot nest, is refused as too deep"
				Err(NanKeys) => crash "a decoded Filed, which has no dictionary, holds two NaN keys"
			}
			well_formed : Try(Cbor.Raw, _)
			well_formed = Cbor.Raw.from_bytes(again.bytes)
			if well_formed.is_err() {
				crash "an encoded Filed is not a CBOR item"
			}
			match decode_filed(again.bytes, again.handles) {
				Ok(back) if back == value => {}
				Ok(_) => crash "a re-encoded Filed decodes to a different value"
				Err(problem) => crash "a re-encoded Filed is refused: ${Str.inspect(problem)}"
			}
		}
		Err(_) => {}
	}
	# Small types are valid for far more inputs than the large ones, so the
	# strictness of each rule is reached by mutation, not only by the seeds.
	canonical!("Canon", input, decode_canon)
	canonical!("List(Str)", input, decode_strs)
	canonical!("Dict(Str, U8)", input, decode_words)
	canonical!("List(Profile)", input, decode_profiles)
	canonical!("List(Kind)", input, decode_kinds)
	canonical!("Node", input, decode_node)
	canonical!("Dict(color, List(I16))", input, decode_colors)
	canonical!("Dict(F64, Str)", input, decode_float_keys)
	written!(input)
	Fuzz.keep
}

sample_tree : Node
sample_tree = Node.Branch({ label: 1, kids: [Node.Leaf("a"), Node.Branch({ label: 2, kids: [] })] })

sample_rich : Rich
sample_rich = {
	id: 7,
	small: (-1, 2, -3, I128.lowest, U128.highest),
	ratio: 0.5,
	score: -2.25,
	money: 12.5,
	ok: Bool.True,
	shapes: [Dot, Circle(1.0), Rect({ w: 3, h: 4 }), Path([(1, -1)])],
	index: Dict.from_list([("k", [1, 2]), ("j", [])]),
	seen: Set.from_list([3, -4]),
	who: { name: "n", age: 2 },
	blob: Wire.Bytes.from_list([0, 255]),
	tree: sample_tree,
	note: Err(Missing),
}

sample_canon : Canon
sample_canon = {
	id: 7,
	small: (-1, 2, -3, I128.lowest, U128.highest),
	money: -0.5,
	ok: Bool.False,
	kinds: [A, B(9, "b"), C({ x: -8 })],
	index: Dict.from_list([("k", 1), ("j", 2)]),
	keyed: Dict.from_list([(5, [Bool.True]), (1, [])]),
	colors: Dict.from_list([(Red, 1), (Blue, -1)]),
	who: [{ name: "n" }, { name: "m", nick: "k", age: 3 }],
	blob: Wire.Bytes.from_list([1, 2, 3]),
	tree: sample_tree,
	note: Ok("note"),
}

## Whether a file's range lies within its size.
within : { name : Str, mime : Str, size : U64, start : U64, len : U64 } -> Bool
within = |{ size, start, len, .. }| start <= size and len <= size - start

## A `Filed` payload naming the table's first handle, an empty file.
sample_filed : List(U8)
sample_filed = {
	slot = table_of({}).first() ?? crash "test attachment table is empty"
	empty = Ref.{ slot, facts: { name: "e.txt", mime: "text/plain", size: 0, start: 0, len: 0 } }
	# Annotated: an unannotated `Err(Missing)` is a tag union of its own,
	# not the `Try` the derivation omits as an absent optional field.
	seed : Filed
	seed = { title: "t", docs: [empty], extra: Err(Missing) }
	match WireCodec.encode_with_handles("wire fuzz", seed, AsGiven, First) {
		Ok(encoded) => encoded.bytes
		Err(TooDeep) => crash "a seed Filed, which cannot nest, is refused as too deep"
		Err(NanKeys) => crash "a seed Filed, which has no dictionary, holds two NaN keys"
	}
}

fuzz_target = Fuzz.target_with!({
	examples: [
		Fuzz.saved({ name: "rich", revision: "2", bytes: Saved.rich }),
		Fuzz.saved({ name: "canon", revision: "2", bytes: Saved.canon }),
		Fuzz.saved({ name: "rich-truncated", revision: "2", bytes: Saved.rich.drop_last(1) }),
		Fuzz.saved({ name: "canon-trailing", revision: "2", bytes: Saved.canon.append(0) }),
		Fuzz.saved({ name: "empty", revision: "2", bytes: [] }),
		Fuzz.saved({ name: "filed", revision: "2", bytes: Saved.filed }),
		Fuzz.saved({ name: "canon-money-float", revision: "1", bytes: Saved.canon_money_float }),
		Fuzz.saved({ name: "canon-absent-note", revision: "1", bytes: Saved.canon_absent_note }),
		Fuzz.saved({ name: "float-key-zero-alias", revision: "1", bytes: [0xa2, 0xf9, 0, 0, 0x61, 0x61, 0xf9, 0x80, 0, 0x61, 0x62] }),
		# 128 two-payload tags, the last holding a `Dec` with a bignum
		# mantissa: the deepest CBOR the writer writes.
		Fuzz.saved({ name: "written-deepest-dec", revision: "1", bytes: [128, 5] }),
		Fuzz.saved({ name: "written-deepest-u128", revision: "1", bytes: [128, 11] }),
		Fuzz.saved({ name: "written-past-bound", revision: "1", bytes: [129, 5] }),
	],
	name: "wire",
	generator: Fuzz.raw_bytes,
	test!,
	show: |input| Str.inspect(input),
})

## The payload of `value` with its keys in order, by which a kept state is found.
looked_up : Canon -> Try(List(U8), [TooDeep, NanKeys])
looked_up = |value| WireCodec.encode_with_handles("wire fuzz", value, ForLookup, {}).map_ok(|{ bytes, .. }| bytes)

## A saved full Canon with floating money must be refused without weakening canonical equality.
expect decode_canon(Saved.canon_money_float).is_err()

## Independent complete Rich seed reaches every maintained derived shape.
expect decode_rich(Saved.rich) == Ok(sample_rich)

## The independent, complete Canon seed is accepted, and is the encoding of its
## value for a lookup. Only that encoding promises an order of the keys.
expect decode_canon(Saved.canon) == Ok(sample_canon) and looked_up(sample_canon) == Ok(Saved.canon)

## A `Try(a, [Missing])` field holding `Err(Missing)` has one encoding: no
## entry. The Canon seed without its `note` entry decodes to that value and
## is encoded for a lookup byte for byte, and the same field spelled as the tag `Err`
## holding `Missing` is refused.
expect {
	absent = { ..sample_canon, note: Err(Missing) }
	spelled : Try({ note : Try(Str, [Missing]) }, WireCodec.Error)
	spelled = WireCodec.decode([0xa1, 0x64, 0x6e, 0x6f, 0x74, 0x65, 0xa1, 0x63, 0x45, 0x72, 0x72, 0x67, 0x4d, 0x69, 0x73, 0x73, 0x69, 0x6e, 0x67])
	decode_canon(Saved.canon_absent_note) == Ok(absent) and looked_up(absent) == Ok(Saved.canon_absent_note) and spelled.is_err()
}

## The six-item file metadata array agrees with the owned-handle encoder.
expect sample_filed == Saved.filed

## The deepest values the writer writes, with a `Dec` whose mantissa is a
## bignum and a `U128` past 64 bits at the bound, are read back equal, and
## one level past it is refused.
expect [[128, 5], [128, 11], [129, 5], [127, 5]].all(|input| written_problem(input) == Ok({}))
expect WireCodec.try_encode(gen_of([129, 5])) == Err(TooDeep)

## The same property, model and saved inputs used by the standalone app and suite.
FuzzWireProperty := [].{
	target = fuzz_target
}

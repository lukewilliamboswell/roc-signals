import WireCodec
import cbor.Cbor

## The derived payload types an app uses in worker task signatures.
## A task's types derive their codecs over the platform's payload format;
## the platform carries the resulting CBOR item and the referenced platform handles
## between instances of one module.
Wire := [].{

	# The constraint names the unexposed format's types: derivation cannot
	# resolve a format's hooks through a re-exported alias
	# (https://github.com/roc-lang/roc/issues/13022), and an app needs no
	# name for them. A handwritten codec is generic over its format and
	# names only the hooks it calls.
	## Types that can cross between instances, with derived or handwritten
	## codecs. Functions and absent codecs are compile errors.
	a.Sendable :
		where [
			a.encoder_for : WireCodec.Format -> (a, WireCodec.Enc({}) -> Try(WireCodec.Enc({}), [])),
			a.parser_for : WireCodec.Format -> (WireCodec.State({}) -> Try({ value : a, rest : WireCodec.State({}) }, WireCodec.Error)),
		]

	## A bulk byte string, written and read as one block. Decoding may share
	## the input buffer. An empty Bytes is a CBOR byte string; an ordinary
	## empty derived list is an array, so the two types are distinct at empty.
	Bytes := { list : List(U8) }.{

		## Equal when the wrapped bytes are equal.
		is_eq : _

		## Wrap bytes for sending.
		from_list : List(U8) -> Bytes
		from_list = |list| Bytes.{ list }

		## The wrapped bytes.
		to_list : Bytes -> List(U8)
		to_list = |bytes| bytes.list

		## Write the bytes with the format's `encode_bytes`.
		encoder_for : encoding -> (Bytes, state -> Try(state, err))
			where [encoding.encode_bytes : encoding, List(U8), state -> Try(state, err)]
		encoder_for = |encoding| {
			## The format's type, named so its methods can be called.
			Encoding : encoding
			|bytes, state| Encoding.encode_bytes(encoding, bytes.list, state)
		}

		## Read the bytes with the format's `parse_bytes`.
		parser_for : encoding -> (state -> Try({ value : Bytes, rest : state }, err))
			where [encoding.parse_bytes : encoding, state -> Try({ value : List(U8), rest : state }, err)]
		parser_for = |encoding| {
			## The format's type, named so its methods can be called.
			Encoding : encoding
			|state| {
				parsed = Encoding.parse_bytes(encoding, state)?
				Ok({ value: Bytes.{ list: parsed.value }, rest: parsed.rest })
			}
		}
	}

}

## Whether a value comes back from its own payload unchanged.
round_trips : a -> Bool where [a.Wire.Sendable, a.is_eq : a, a -> Bool]
round_trips = |value|
	match WireCodec.decode(WireCodec.encode(value)) {
		Ok(decoded) => decoded == value
		Err(_) => False
	}

## Whether a value's payload, decoded and encoded again, is the same bytes.
## Floats are compared this way, since a NaN is not equal to itself.
same_bytes : a -> Bool where [a.Wire.Sendable]
same_bytes = |value| {
	payload = WireCodec.encode(value)
	decoded : Try(a, WireCodec.Error)
	decoded = WireCodec.decode(payload)
	match decoded {
		Ok(back) => WireCodec.encode(back) == payload
		Err(_) => False
	}
}

## Whether every strict prefix of a payload is refused.
prefixes_refused : List(U8), (List(U8) -> Bool) -> Bool
prefixes_refused = |payload, accepted| {
	var $length = 0
	var $all = True
	while $length < payload.len() {
		if accepted(payload.take_first($length)) {
			$all = False
		}
		$length = $length + 1
	}
	$all
}

Profile : { name : Str, nick ?: Str, age ?: U8 }

Sample : { shapes : List(Shape), text : Str, index : Dict(Str, List(U64)), who : Profile }

Shape : [Dot, Circle(F64), Rect({ w : U32, h : U32 }), Path(List((I16, I16)))]

Tree := [Leaf, Node(Tree, U64, Tree)].{
	parser_for : _
	encoder_for : _
	is_eq : _
}

Nested := { children : List(Nested) }.{
	parser_for : _
	encoder_for : _
	is_eq : _
}

## A chain of tags with two payloads, ending in a payload-free tag.
Deep := [Down(Deep, Dec), Stop].{
	parser_for : _
	encoder_for : _
	is_eq : _
}

## A chain of tags with two payloads, each holding a `U128`.
Wide := [Across(Wide, U128), Edge].{
	parser_for : _
	encoder_for : _
	is_eq : _
}

## `levels` nested `Down`s, each holding the decimal `leaf`.
down : U64, Dec -> Deep
down = |levels, leaf| {
	var $value = Deep.Stop
	for _ in (0.U64).until(levels) {
		$value = Deep.Down($value, leaf)
	}
	$value
}

## `levels` nested `Across`es, each holding `leaf`.
across : U64, U128 -> Wide
across = |levels, leaf| {
	var $value = Wide.Edge
	for _ in (0.U64).until(levels) {
		$value = Wide.Across($value, leaf)
	}
	$value
}

## `levels` nested `Nested` records, the innermost with no children.
nest : U64 -> Nested
nest = |levels| {
	var $value = Nested.{ children: [] }
	for _ in (1.U64).until(levels) {
		$value = Nested.{ children: [$value] }
	}
	$value
}

## A tree nested `depth` levels down its left branch.
left_spine : U64 -> Tree
left_spine = |depth| {
	var $tree = Tree.Leaf
	var $level = 0
	while $level < depth {
		$tree = Tree.Node($tree, $level, Tree.Leaf)
		$level = $level + 1
	}
	$tree
}

## Unsigned integers round trip at both ends of every width.
expect {
	round_trips(0.U8) and round_trips(U8.highest) and round_trips(U16.highest) and round_trips(U32.highest) and round_trips(U64.highest) and round_trips(U128.highest)
}

## Signed integers round trip at both ends of every width.
expect {
	ends_8 = round_trips(I8.lowest) and round_trips(I8.highest)
	ends_16 = round_trips(I16.lowest) and round_trips(I16.highest)
	ends_32 = round_trips(I32.lowest) and round_trips(I32.highest)
	ends_64 = round_trips(I64.lowest) and round_trips(I64.highest)
	ends_128 = round_trips(I128.lowest) and round_trips(I128.highest) and round_trips(-1.I128)
	ends_8 and ends_16 and ends_32 and ends_64 and ends_128
}

## Dec round trips at both ends and in between.
expect round_trips(Dec.lowest) and round_trips(Dec.highest) and round_trips(-1.5.Dec) and round_trips(0.0.Dec)

## Floats retain zero signs and ordinary values; NaNs normalize to one canonical NaN.
expect {
	values = (F64.from_bits(0x8000000000000000), F64.infinity, -F64.infinity, F64.nan, F64.highest, F32.from_bits(0x80000000), F32.infinity, F32.nan)
	payload = WireCodec.encode(values)
	decoded : Try((F64, F64, F64, F64, F64, F32, F32, F32), WireCodec.Error)
	decoded = WireCodec.decode(payload)
	match decoded {
		Ok((a, b, c, d, e, f, g, h)) => {
			doubles = [F64.to_bits(a), F64.to_bits(b), F64.to_bits(c), F64.to_bits(e)] == [F64.to_bits(values.0), F64.to_bits(values.1), F64.to_bits(values.2), F64.to_bits(values.4)]
			singles = [F32.to_bits(f), F32.to_bits(g)] == [F32.to_bits(values.5), F32.to_bits(values.6)] and h.is_nan()
			doubles and singles and F64.is_nan(d) and same_bytes(values)
		}
		Err(_) => False
	}
}

## Bool, and strings including the empty string and multibyte characters.
expect round_trips(Bool.True) and round_trips(Bool.False) and round_trips("") and round_trips("héllo 🦊")

## Lists, including empty ones and lists of empty records.
expect {
	empty : List(U64)
	empty = []
	round_trips(empty) and round_trips([1.U8, 2, 3]) and round_trips([[], ["a"], ["b", ""]]) and round_trips([{}, {}, {}])
}

## Tuples, records and empty records, nested in each other.
expect round_trips((1.U8, "x", [Bool.True])) and round_trips({ zeta: 1.U64, alpha: [2.U8], mid: { inner: ("m", -4.I16) } }) and round_trips({})

## Tag unions with and without payloads, and payloads holding records,
## lists and tuples.
expect {
	shapes : List(Shape)
	shapes = [Dot, Circle(1.5), Rect({ w: 3, h: 4 }), Path([(1, -1), (I16.lowest, I16.highest)])]
	edges : List(Shape)
	edges = [Path([]), Rect({ w: 0, h: U32.highest })]
	same_bytes(shapes) and same_bytes(edges)
}

## `Try` fields, including the `Missing` error derivation treats as optional.
expect {
	value : { t : Try(Str, [Missing]), u : Try(U8, [Missing]) }
	value = { t: Err(Missing), u: Ok(3) }
	round_trips(value)
}

## Optional fields round trip present, absent and partly present.
expect {
	all : Profile
	all = { name: "n", nick: "k", age: 3 }
	none : Profile
	none = { name: "n" }
	some : Profile
	some = { name: "n", age: 9 }
	round_trips(all) and round_trips(none) and round_trips(some)
}

## Optional fields nested in lists and other records.
expect {
	inner : List(Profile)
	inner = [{ name: "a" }, { name: "b", nick: "c" }]
	value : { people : List(Profile), lead : Profile }
	value = { people: inner, lead: { name: "z", age: 1 } }
	round_trips(value)
}

## Dictionaries, including the empty one, enumeration keys and number keys;
## sets.
expect {
	empty : Dict(Str, U8)
	empty = Dict.empty()
	words = round_trips(Dict.from_list([("b", 2.U64), ("a", 1), ("c", 3)]))
	tags = round_trips(Dict.from_list([(Red, [1.U8]), (Green, [])]))
	numbers = round_trips(Dict.from_list([(-1.I32, "x"), (2, "y")]))
	words and tags and numbers and round_trips(empty) and round_trips(Set.from_list(["x", "y"]))
}

## The bytes a host looks a payload without files up by.
key_of : a -> List(U8) where [a.encoder_for : WireCodec.Format -> (a, WireCodec.Enc({}) -> Try(WireCodec.Enc({}), []))]
key_of = |value| {
	encoded : Try({ bytes : List(U8), handles : List(WireCodec.Attachment({})) }, [TooDeep, NanKeys])
	encoded = WireCodec.encode_with_handles("key", value, ForLookup)
	encoded.map_ok(|sent| sent.bytes) ?? []
}

## Equal dictionaries give the same key, however they were built, and an
## ordinary payload keeps the order each has.
expect {
	one = Dict.from_list([("b", 2.U8), ("a", 1)])
	other = Dict.from_list([("a", 1.U8), ("b", 2)])
	key_of(one) == key_of(other)
		and key_of(one) == WireCodec.encode(other)
		and WireCodec.encode(one) != WireCodec.encode(other)
		and WireCodec.decode(WireCodec.encode(one)) == Ok(other)
}

## Nominal types that opt in, recursive ones included.
expect round_trips(Tree.Node(Tree.Leaf, 3, Tree.Node(Tree.Leaf, 4, Tree.Leaf))) and round_trips(Nested.{ children: [Nested.{ children: [] }, Nested.{ children: [Nested.{ children: [] }] }] })

## `Bytes` round trips, and is laid out exactly as the `List(U8)` it wraps.
expect {
	bytes = Wire.Bytes.from_list([0, 1, 255])
	decoded : Try(List(U8), WireCodec.Error)
	decoded = WireCodec.decode(WireCodec.encode(bytes))
	round_trips(bytes) and WireCodec.encode(bytes) == WireCodec.encode([0.U8, 1, 255]) and decoded == Ok([0, 1, 255])
}

## Empty bulk bytes and an empty list have distinct encodings, and the
## strict reader reads each only as its own type: an empty `Bytes` is the
## empty byte string `40`, an empty `List(U8)` the empty array `80`. Both
## ends of a payload always have the same type, so neither cross-read can
## happen between two instances; a non-empty one reads as either.
expect {
	empty_bytes = WireCodec.encode(Wire.Bytes.from_list([]))
	no_bytes : List(U8)
	no_bytes = []
	empty_list = WireCodec.encode(no_bytes)
	as_list : Try(List(U8), WireCodec.Error)
	as_list = WireCodec.decode(empty_bytes)
	as_bytes : Try(Wire.Bytes, WireCodec.Error)
	as_bytes = WireCodec.decode(empty_list)
	full : Try(Wire.Bytes, WireCodec.Error)
	full = WireCodec.decode(WireCodec.encode([7.U8]))
	empty_bytes == [0x40] and empty_list == [0x80] and as_list.is_err() and as_bytes.is_err() and full == Ok(Wire.Bytes.from_list([7]))
}

## Exact bytes pin the layout of numbers, Bool and strings.
expect {
	actual =
		\\u16: ${Str.inspect(WireCodec.encode(258.U16))}
		\\i32: ${Str.inspect(WireCodec.encode(-2.I32))}
		\\f64: ${Str.inspect(WireCodec.encode(1.0.F64))}
		\\dec: ${Str.inspect(WireCodec.encode(0.000000000000000001.Dec))}
		\\bool: ${Str.inspect(WireCodec.encode((Bool.True, Bool.False)))}
		\\str: ${Str.inspect(WireCodec.encode("hé"))}
	expected =
		\\u16: [25, 1, 2]
		\\i32: [33]
		\\f64: [249, 60, 0]
		\\dec: [196, 130, 49, 1]
		\\bool: [130, 245, 244]
		\\str: [99, 104, 195, 169]
	actual == expected
}

## A key has its fields in the deterministic order of RFC 8949, the shorter
## name first.
expect key_of({ b9: 1.U8, b10: 2.U8, a_b: 3.U8, a1: 4.U8, a: 5.U8 }) == [165, 97, 97, 5, 98, 97, 49, 4, 98, 98, 57, 1, 99, 97, 95, 98, 3, 99, 98, 49, 48, 2]

## Exact CBOR bytes pin the order of fields, optional-field maps, tags, the
## order of a dictionary's entries and a multi-byte byte-string head.
expect {
	some : Profile
	some = { name: "n", age: 9 }
	tag : [Small, Large(U8)]
	tag = Large(7)
	long = WireCodec.encode(List.repeat(0.U8, 300)).take_first(3)
	actual =
		\\record: ${Str.inspect(WireCodec.encode({ b9: 1.U8, b10: 2.U8, a_b: 3.U8, a1: 4.U8, a: 5.U8 }))}
		\\named: ${Str.inspect(WireCodec.encode(some))}
		\\empty: ${Str.inspect(WireCodec.encode({}))}
		\\tag: ${Str.inspect(WireCodec.encode(tag))}
		\\dict: ${Str.inspect(WireCodec.encode(Dict.from_list([("b", 2.U8), ("a", 1)])))}
		\\count: ${Str.inspect(long)}
	expected =
		\\record: [165, 97, 97, 5, 98, 97, 49, 4, 99, 97, 95, 98, 3, 99, 98, 49, 48, 2, 98, 98, 57, 1]
		\\named: [162, 99, 97, 103, 101, 9, 100, 110, 97, 109, 101, 97, 110]
		\\empty: [160]
		\\tag: [161, 101, 76, 97, 114, 103, 101, 7]
		\\dict: [162, 97, 98, 2, 97, 97, 1]
		\\count: [89, 1, 44]
	actual == expected
}

## A text of `count` bytes.
text_of : U64 -> Str
text_of = |count| Str.repeat("x", count)

## The output is written in pieces, and its bytes are the ones that roc-cbor
## writes in one list, for items that end just before, at and after the end
## of a piece and for items longer than several.
expect [0.U64, 1, 2, 3, 4, 5, 6, 7, 8].all(
	|shift| {
		lengths = [shift, 243, 244, 245, 255, 256, 257, 511, 512, 513, 5000]
		texts = lengths.map(text_of)
		bytes = lengths.map(|count| List.repeat(7.U8, count))
		rows = lengths.map(|count| { id: count, name: text_of(count), at: (count.to_f64() + 0.5, count.to_dec() - 0.25), big: U128.highest - count.to_u128(), low: I128.lowest, old: count % 2 == 0 })
		WireCodec.encode(texts) == Cbor.encode(texts)
			and WireCodec.encode(bytes) == Cbor.encode(bytes)
			and WireCodec.encode(rows) == Cbor.encode(rows)
			and round_trips(texts)
			and round_trips(rows)
	},
)

## `Bytes` is one item however long it is, between other items.
expect [1.U64, 255, 256, 257, 70_000].all(
	|count| {
		value = [("before", Wire.Bytes.from_list(List.repeat(9, count))), ("after", Wire.Bytes.from_list([1]))]
		round_trips(value) and WireCodec.encode(value) == Cbor.encode([("before", List.repeat(9.U8, count)), ("after", [1])])
	},
)

## A key can be more than one CBOR item: a decimal is a tag and a list, and a
## large number a tag and a byte string. They sort as roc-cbor sorts them.
expect {
	counts = [3.U64, 300, 1, 40, 2]
	decimals = Dict.from_list(counts.map(|n| (n.to_dec() + 0.25, text_of(n))))
	large = Dict.from_list(counts.map(|n| (U128.highest - n.to_u128(), { name: text_of(n), n })))
	Ok(key_of(decimals)) == Cbor.encode_with(decimals, { key_order: Sorted }) and Ok(key_of(large)) == Cbor.encode_with(large, { key_order: Sorted })
}

## A record without its optional fields has a shorter head, also when its
## head is in a piece before the one that its end is in.
expect {
	named : U64 -> Profile
	named = |count| if (count % 3 == 0) { name: text_of(count) } else { name: text_of(count), age: 3 }
	nested : List({ people : List(Profile), lead : Profile })
	nested = (0.U64).until(9).map(|i| { people: [named(i), named(300 * i), named(3 * i)], lead: named(200 * i) }).collect()
	round_trips(nested) and WireCodec.encode(nested) == Cbor.encode(nested)
}

## Every strict prefix of a payload is refused, for every shape at once.
expect {
	value : Sample
	value = { shapes: [Rect({ w: 1, h: 2 }), Path([(3, 4)])], text: "some text", index: Dict.from_list([("k", [1])]), who: { name: "n", age: 2 } }
	accepted = |bytes| {
		decoded : Try(Sample, WireCodec.Error)
		decoded = WireCodec.decode(bytes)
		decoded.is_ok()
	}
	prefixes_refused(WireCodec.encode(value), accepted)
}

## Input left after the value is refused.
expect {
	decoded : Try({ a : U8 }, WireCodec.Error)
	decoded = WireCodec.decode(WireCodec.encode({ a: 1.U8 }).append(0))
	decoded == Err(InvalidCbor(4))
}

## A tag name the type does not have is refused.
expect {
	decoded : Try([Small, Large(U8)], WireCodec.Error)
	decoded = WireCodec.decode([161, 100, 72, 117, 103, 101, 1])
	decoded.is_err()
}

## A count larger than the rest of the input is refused before anything is
## allocated for it, however large it claims to be.
expect {
	text : Try(Str, WireCodec.Error)
	text = WireCodec.decode([0x65, 97])
	huge : Try(List(U64), WireCodec.Error)
	huge = WireCodec.decode([0x9b, 255, 255, 255, 255, 255, 255, 255, 255])
	units : Try(List({}), WireCodec.Error)
	units = WireCodec.decode([0x83, 0xa0, 0xa0])
	text.is_err() and huge.is_err() and units.is_err()
}

## Invalid UTF-8 in a string is refused.
expect {
	decoded : Try(Str, WireCodec.Error)
	decoded = WireCodec.decode([0x62, 195, 40])
	decoded.is_err()
}

## Invalid scalar forms, padded CBOR heads and impossible container counts are refused.
expect {
	flag : Try(Bool, WireCodec.Error)
	flag = WireCodec.decode([2])
	padded : Try(Str, WireCodec.Error)
	padded = WireCodec.decode([0x78, 0x00])
	overflow : Try(List(U8), WireCodec.Error)
	overflow = WireCodec.decode([255, 255, 255, 255, 255, 255, 255, 255, 255, 2])
	flag.is_err() and padded.is_err() and overflow.is_err()
}

## A record count above the type's field count, a named field the type lacks,
## and a missing required field are refused. Named fields come in any order.
expect {
	wide : Try({ a : U8, b : U8 }, WireCodec.Error)
	wide = WireCodec.decode([0xa3, 0x61, 97, 1, 0x61, 98, 2, 0x61, 99, 3])
	unordered : Try(Profile, WireCodec.Error)
	unordered = WireCodec.decode([0xa2, 0x64, 110, 97, 109, 101, 0x61, 110, 0x63, 97, 103, 101, 9])
	unknown : Try(Profile, WireCodec.Error)
	unknown = WireCodec.decode([0xa1, 0x63, 122, 122, 122, 9])
	missing : Try(Profile, WireCodec.Error)
	missing = WireCodec.decode([0xa1, 0x63, 97, 103, 101, 9])
	wide.is_err() and unordered == Ok({ name: "n", age: 9 }) and unknown.is_err() and missing == Err(MissingRequiredField("name"))
}

## Dictionary keys come in any order, and a repeated one is refused.
expect {
	unordered : Try(Dict(Str, U8), WireCodec.Error)
	unordered = WireCodec.decode([0xa2, 0x61, 98, 2, 0x61, 97, 1])
	repeated : Try(Dict(Str, U8), WireCodec.Error)
	repeated = WireCodec.decode([0xa2, 0x61, 97, 1, 0x61, 97, 2])
	unordered == Ok(Dict.from_list([("b", 2), ("a", 1)])) and repeated.is_err()
}

## Nesting is counted in containers of the app's own data, at most 128 on
## any path: each `Node` of a tree is one, a record or a dictionary around
## it one more, and each `Nested` two (its record and its list). A value at
## the bound round trips; one level more is refused with `TooDeep` before
## anything past the bound is visited.
expect {
	agrees = |value| WireCodec.decode(WireCodec.encode(value)) == Ok(value)
	tree_at = left_spine(128)
	wrapped_at = { inner: left_spine(127) }
	keyed_at = Dict.from_list([("k", left_spine(127))])
	nested_at = nest(64)
	actual =
		\\tree: ${Str.inspect([agrees(tree_at), WireCodec.try_encode(left_spine(129)) == Err(TooDeep)])}
		\\wrapped: ${Str.inspect([agrees(wrapped_at), WireCodec.try_encode({ inner: left_spine(128) }) == Err(TooDeep)])}
		\\keyed: ${Str.inspect([agrees(keyed_at), WireCodec.try_encode(Dict.from_list([("k", left_spine(128))])) == Err(TooDeep)])}
		\\nested: ${Str.inspect([agrees(nested_at), WireCodec.try_encode(nest(65)) == Err(TooDeep)])}
	expected =
		\\tree: [True, True]
		\\wrapped: [True, True]
		\\keyed: [True, True]
		\\nested: [True, True]
	actual == expected
}

## The deepest CBOR a value within the bound writes is read: 128 tags with
## two payloads are 256 levels of maps and arrays, and the deepest leaf in
## the last is three more (a `Dec` fraction whose mantissa is past 64 bits:
## tag 4, its array and a bignum's tag), the reader's backstop of 259. A
## `U128` past 64 bits is one more level, a bignum tag.
expect {
	# Past 64 bits with no trailing zero digit, so the mantissa is a bignum.
	big_fraction = 100000000000.000000001
	big_u128 = 340282366920938463463374607431768211455
	actual =
		\\deepest: ${Str.inspect([round_trips(down(128, 0.5)), round_trips(down(128, big_fraction)), round_trips(down(128, 100.0 / 3.0)), WireCodec.try_encode(down(129, big_fraction)) == Err(TooDeep)])}
		\\wide: ${Str.inspect([round_trips(across(128, big_u128)), WireCodec.try_encode(across(129, big_u128)) == Err(TooDeep)])}
	expected =
		\\deepest: [True, True, True, True]
		\\wide: [True, True]
	actual == expected
}

## The reader's backstop is physical: 129 levels of `Nested` are 258 maps
## and arrays and are read, 130 are 260 and are refused before any typed
## callback runs.
## So the reader accepts more than the writer writes, never less.
expect {
	children = [0xa1, 0x68].concat("children".to_utf8())
	bytes = |levels| {
		var $out = []
		for _ in (1.U64).until(levels) {
			$out = $out.concat(children).append(0x81)
		}
		$out.concat(children).append(0x80)
	}
	at : Try(Nested, WireCodec.Error)
	at = WireCodec.decode(bytes(129))
	past : Try(Nested, WireCodec.Error)
	past = WireCodec.decode(bytes(130))
	at == Ok(nest(129)) and past.is_err()
}

## A typed numeric dictionary must refuse physical zero keys that would otherwise overwrite one entry (https://github.com/roc-lang/roc/issues/13057).
expect {
	value : Try(Dict(F64, Str), WireCodec.Error)
	value = WireCodec.decode([0xa2, 0xf9, 0, 0, 0x61, 0x61, 0xf9, 0x80, 0, 0x61, 0x62])
	value.is_err()
}

## Both zero signs are refused as `F32` keys too, and a zero of one sign
## alone is accepted as either width.
expect {
	both : Try(Dict(F32, Str), WireCodec.Error)
	both = WireCodec.decode([0xa2, 0xf9, 0, 0, 0x61, 0x61, 0xf9, 0x80, 0, 0x61, 0x62])
	negative : Try(Dict(F32, Str), WireCodec.Error)
	negative = WireCodec.decode([0xa1, 0xf9, 0x80, 0, 0x61, 0x62])
	positive : Try(Dict(F64, Str), WireCodec.Error)
	positive = WireCodec.decode([0xa2, 0xf9, 0, 0, 0x61, 0x61, 0xf9, 0x3c, 0, 0x61, 0x62])
	actual =
		\\both: ${Str.inspect(both.is_ok())}
		\\negative: ${Str.inspect(negative.map_ok(|d| d.len()))}
		\\positive: ${Str.inspect(positive.map_ok(|d| d.len()))}
	expected =
		\\both: False
		\\negative: Ok(1)
		\\positive: Ok(2)
	actual == expected
}

## Each dictionary keeps its own zero signs: the two signs in sibling
## dictionaries, or one in a dictionary nested in another's value, are
## accepted and keep their bytes, while the two signs as keys of the outer
## dictionary, around a nested one, are refused.
expect {
	positive = 0.0.F64
	negative = F64.from_bits(0x8000000000000000)
	siblings = [Dict.from_list([(positive, "a")]), Dict.from_list([(negative, "b")])]
	nested = Dict.from_list([(positive, Dict.from_list([(negative, "x")])), (1.0, Dict.empty())])
	around : Try(Dict(F64, Dict(F64, Str)), WireCodec.Error)
	around = WireCodec.decode([0xa2, 0xf9, 0, 0, 0xa1, 0xf9, 0x3c, 0, 0x61, 0x78, 0xf9, 0x80, 0, 0xa0])
	tagged : Try(Dict(F64, [Pair(Dict(F64, Str))]), WireCodec.Error)
	tagged = WireCodec.decode([0xa2, 0xf9, 0, 0, 0xa1, 0x64, 0x50, 0x61, 0x69, 0x72, 0xa0, 0xf9, 0x80, 0, 0xa1, 0x64, 0x50, 0x61, 0x69, 0x72, 0xa0])
	actual =
		\\siblings: ${Str.inspect(same_bytes(siblings))}
		\\nested: ${Str.inspect(same_bytes(nested))}
		\\around: ${Str.inspect(around.is_ok())}
		\\tagged: ${Str.inspect(tagged.is_ok())}
	expected =
		\\siblings: True
		\\nested: True
		\\around: False
		\\tagged: False
	actual == expected
}

## NaN is not equal to itself, so a dictionary can hold several NaN keys,
## but every NaN is written as the one canonical NaN. One NaN key crosses
## and is read back as a NaN key; a second NaN key in the same dictionary
## is refused as `NanKeys` at encode, for `F32` keys as for `F64`, instead
## of writing two equal map keys. Each dictionary's NaN keys are its own:
## one in each of two siblings, or one in a dictionary nested in another's
## value, cross, while two around a nested one are refused. A set of two
## NaNs is a list, not a map, and crosses with both.
expect {
	two_f64 : Dict(F64, Str)
	two_f64 = Dict.empty().insert(F64.nan, "a").insert(F64.nan, "b")
	two_f32 : Dict(F32, Str)
	two_f32 = Dict.empty().insert(F32.nan, "a").insert(F32.nan, "b")
	one : Dict(F64, Str)
	one = Dict.empty().insert(F64.nan, "a").insert(1.0, "b")
	one_back : Try(Dict(F64, Str), WireCodec.Error)
	one_back = WireCodec.decode(WireCodec.encode(one))
	siblings = [Dict.empty().insert(F64.nan, "a"), Dict.empty().insert(F64.nan, "b")]
	siblings_back : Try(List(Dict(F64, Str)), WireCodec.Error)
	siblings_back = WireCodec.decode(WireCodec.encode(siblings))
	nested : Dict(F64, Dict(F64, Str))
	nested = Dict.empty().insert(F64.nan, Dict.empty().insert(F64.nan, "x"))
	nested_back : Try(Dict(F64, Dict(F64, Str)), WireCodec.Error)
	nested_back = WireCodec.decode(WireCodec.encode(nested))
	around : Dict(F64, Dict(F64, Str))
	around = Dict.empty().insert(F64.nan, Dict.empty().insert(F64.nan, "x")).insert(F64.nan, Dict.empty())
	set : Set(F64)
	set = Set.empty().insert(F64.nan).insert(F64.nan)
	set_back : Try(Set(F64), WireCodec.Error)
	set_back = WireCodec.decode(WireCodec.encode(set))
	nan_keys = |d| d.to_list().keep_if(|(k, _)| k.is_nan()).len()
	actual =
		\\two: ${Str.inspect((two_f64.len(), WireCodec.try_encode(two_f64) == Err(NanKeys)))}
		\\two_f32: ${Str.inspect((two_f32.len(), WireCodec.try_encode(two_f32) == Err(NanKeys)))}
		\\one: ${Str.inspect(one_back.map_ok(|d| (d.len(), nan_keys(d), d.get(1.0))))}
		\\siblings: ${Str.inspect(siblings_back.map_ok(|ds| ds.map(nan_keys)))}
		\\nested: ${Str.inspect(nested_back.map_ok(|d| (nan_keys(d), d.to_list().map(|(_, inner)| nan_keys(inner)))))}
		\\around: ${Str.inspect((around.len(), WireCodec.try_encode(around) == Err(NanKeys)))}
		\\set: ${Str.inspect((set.len(), set_back.map_ok(|s| s.len())))}
	expected =
		\\two: (2, True)
		\\two_f32: (2, True)
		\\one: Ok((2, 1, Ok("b")))
		\\siblings: Ok([1, 1])
		\\nested: Ok((1, [1]))
		\\around: (2, True)
		\\set: (2, Ok(2))
	actual == expected
}

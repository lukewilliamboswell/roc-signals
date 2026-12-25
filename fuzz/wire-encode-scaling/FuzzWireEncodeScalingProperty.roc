import star.Fuzz
import star.Star
import engine.WireCodec

## Encoding a worker payload of n items costs allocator traffic in
## proportion to n. For each container shape a payload is built of (a list
## of records, of tuples, of tags with a payload, of lists, and a
## dictionary) the encode and the decode of n items and of 8n items are
## measured. The 8n one must request less than 24 times the bytes of the n
## one: a linear one requests 8 times, and up to 16 as the output's
## capacity doubles, while one that copies its output at every item
## requests about 64 times. Every allocation it makes must be released when
## it returns, and the bytes must decode back to the value encoded.
##
## A writer that appends to one list copies the whole output at every item
## when a derived encoder hands its state on shared, as Roc 0.1.0 does in a
## build that is not specialized
## (https://github.com/roc-lang/roc/issues/13667): a 1 MB payload took
## seconds to encode
## (https://github.com/lukewilliamboswell/roc-signals/issues/325). The
## writer's state is a list for that reason (`WireCodec.Enc`). The target is a
## member of `FuzzScalingData`, which `Targets.lowered_suites` replays in every
## lowering an app may ship, `--opt=size` first.
##
## `PlainWrite` and `PlainRead` hold what one plain row costs to cross, and not
## only how a cost grows (see `most`).
##
## `Refused` holds what a read must not accept. That a record has an entry
## which is none of its fields is told by code that the compiler generates, in
## one way for a specialized build and in another for the rest, so it is
## checked here, in every lowering.
Shape : [Records, Tuples, Tags, Lists, Dict, PlainWrite, PlainRead, Refused, Mixed]

Input : { shape : Shape, count : U64 }

## A row like an app's: a few short text fields.
Row : { id : Str, name : Str, kind : Str, group : Str, note : Str }

row : U64 -> Row
row = |i| { id: i.to_str(), name: "name ${i.to_str()}", kind: "kind", group: "group", note: "" }

## The payload of `count` items of the input's shape, measured.
scaled! : Input => {}
scaled! = |{ shape, count }| match shape {
	Records => compared!(shape, count, |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, i| acc.append(row(i))))
	Tuples => compared!(shape, count, |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, i| acc.append((i, i.to_str()))))
	Tags => compared!(shape, count, |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, i| acc.append(if (i % 2 == 0) Named(i.to_str(), i) else Blank)))
	Lists => compared!(shape, count, |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, i| acc.append([i, i + 1])))
	PlainWrite => plain!(Written)
	PlainRead => plain!(Read)
	Refused => refused!({})
	Mixed => mixed!(count)
	Dict => compared!(shape, count, |n| (0.U64).until(n).fold(Dict.empty(), |acc, i| acc.insert(i, i.to_str())))
}

## Measure the encode and the decode of `make(count)` and of
## `make(growth * count)`, and hold each to the bound. The decoded value must be
## the one encoded, so a writer that skipped an item cannot pass.
compared! : Shape, U64, (U64 -> a) => {}
	where [a.encoder_for : WireCodec.Format -> (a, WireCodec.Enc({}) -> Try(WireCodec.Enc({}), [])), a.parser_for : WireCodec.Format -> (WireCodec.State({}) -> Try({ value : a, rest : WireCodec.State({}) }, WireCodec.Error)), a.is_eq : a, a -> Bool]
compared! = |shape, count, make| {
	label = "${Str.inspect(shape)} of ${count.to_str()}"
	small = make(count)
	large = make(count * growth)
	small_bytes = WireCodec.encode(small)
	large_bytes = WireCodec.encode(large)
	small_encode = measured!(|| WireCodec.encode(small) == small_bytes, "encode", label)
	large_encode = measured!(|| WireCodec.encode(large) == large_bytes, "encode", label)
	bounded(small_encode.stats, large_encode.stats, "encode", label)
	small_decode = measured!(|| WireCodec.decode(small_bytes) == Ok(small), "decode", label)
	large_decode = measured!(|| WireCodec.decode(large_bytes) == Ok(large), "decode", label)
	bounded(small_decode.stats, large_decode.stats, "decode", label)
	if !small_encode.value or !large_encode.value or !small_decode.value or !large_decode.value {
		crash "wire-encode-scaling: ${label}: an encode differed from the first, or its bytes did not decode to the value encoded"
	}
}

## Run one encode or decode in its own region, compared inside it, so it
## must release everything it allocated. The region may end below where it
## started: the closure that runs it is released in it.
measured! : (() => Bool), Str, Str => { value : Bool, stats : Star.Stats }
measured! = |work, step, label| {
	{ value, stats } = Star.measure!(step, work)
	if stats.exit_live_allocs > stats.entry_live_allocs or stats.exit_live_bytes > stats.entry_live_bytes {
		crash "${subject(label, step)}: retained allocations past its return: ${Str.inspect(stats)}"
	}
	{ value, stats }
}

## A list that a handwritten encoder starts with a number of 8 bits and goes on
## with a text. The writer takes the number for a byte string, and writes it
## again as a list when the text comes.
Half := [Small(U8), Word(Str)].{
	encoder_for : WireCodec.Format -> (Half, WireCodec.Enc({}) -> Try(WireCodec.Enc({}), []))
	encoder_for = |_| |half, enc| match half {
		Small(byte) => WireCodec.Format.encode_u8(byte, enc)
		Word(word) => WireCodec.Format.encode_str(word, enc)
	}
}

## The encode of `count` such lists and of 8 times as many, held to the same
## bound: writing one again must not copy the lists before it.
mixed! : U64 => {}
mixed! = |count| {
	label = "Mixed of ${count.to_str()}"
	encoded! = |n| {
		lists = List.repeat([Half.Small(7), Half.Word("a")], n)
		first = WireCodec.encode(lists)
		if first.take_last(4) != [0x82, 7, 0x61, 'a'] {
			crash "${subject(label, "encode")}: a list of a number and a text has other bytes: ${Str.inspect(first.take_last(4))}"
		}
		measured!(|| WireCodec.encode(lists) == first, "encode", label)
	}
	small = encoded!(count)
	large = encoded!(count * growth)
	bounded(small.stats, large.stats, "encode", label)
	if !small.value or !large.value {
		crash "wire-encode-scaling: ${label}: an encode differed from the first"
	}
}

## The subject a failure names, as `Scaling.known_defects` would list it:
## `wire-encode-scaling <shape> <step>`, from a label `<shape> of <count>`.
subject : Str, Str -> Str
subject = |label, step| "wire-encode-scaling ${label.split_on(" of ").first() ?? label} ${step}"

## How many times more items the large payload has.
growth : U64
growth = 8

## The ratio the large encode's or decode's requested bytes must stay below.
bound : U64
bound = 24

bounded : Star.Stats, Star.Stats, Str, Str -> {}
bounded = |small, large, step, label|
	if large.requested_bytes >= small.requested_bytes * bound {
		crash "${subject(label, step)}: bytes grew: the ${step} of ${growth.to_str()} times ${label} items requested ${large.requested_bytes.to_str()} bytes, at least ${bound.to_str()} times the ${small.requested_bytes.to_str()} of ${label}"
	} else {
		{}
	}

## Which way rows cross.
Way : [Written, Read]

## The most allocations that each added row may make, with one, five and ten
## fields. They are what a build that is not specialized makes with Roc 0.1.0,
## in the dearest of `--opt=dev`, `--opt=size` and the build that ships
## (`--opt=speed --specialize=no`). A specialized build makes fewer.
## A write makes one for each field, one for the row and one for its place in
## the list, and one more for a row of many fields: the functions that a
## derived encoder writes them with. A read makes one for the row and one for
## its place in the list, however many fields it has: the compiler's list of
## the field names, and what the list's parser holds.
## A rise is a cost that the codec added: remove it, don't raise the limit.
most : Way -> { one : U64, five : U64, ten : U64 }
most = |way| match way {
	Written => { one: 3, five: 8, ten: 13 }
	Read => { one: 2, five: 2, ten: 2 }
}

## Hold what a plain row costs to cross. A row has a limit of its own for each
## number of fields, and the same one from 8 rows to 64 as from 64 to 512, so
## neither the fields nor the rows can come to cost more the more there are.
plain! : Way => {}
plain! = |way| {
	limits = most(way)
	rows_within!(way, "one field", limits.one, |_| { a: "x" })
	rows_within!(way, "five fields", limits.five, |n| { a: "x", b: "y", c: n, d: n, e: n % 2 == 0 })
	rows_within!(way, "ten fields", limits.ten, |n| { a: "x", b: "y", c: n, d: n, e: n % 2 == 0, f: "x", g: "y", h: n, i: n, j: n % 2 == 1 })
}

rows_within! : Way, Str, U64, (U64 -> a) => {}
	where [a.encoder_for : WireCodec.Format -> (a, WireCodec.Enc({}) -> Try(WireCodec.Enc({}), [])), a.parser_for : WireCodec.Format -> (WireCodec.State({}) -> Try({ value : a, rest : WireCodec.State({}) }, WireCodec.Error)), a.is_eq : a, a -> Bool]
rows_within! = |way, fields, limit, make| {
	few = crossing!(way, 8, make)
	some = crossing!(way, 64, make)
	many = crossing!(way, 512, make)
	within("${Str.inspect(way)} ${fields}, 8 rows to 64", few, some, 56, limit)
	within("${Str.inspect(way)} ${fields}, 64 rows to 512", some, many, 448, limit)
}

## A buffer that takes eight times as much doubles about three times.
doublings : U64
doublings = 4

within : Str, U64, U64, U64, U64 -> {}
within = |label, before, after, added, limit|
	if after > before + limit * added + doublings {
		crash "wire-encode-scaling plain rows: ${label}: ${added.to_str()} more rows took ${before.to_str()} allocations to ${after.to_str()}, more than ${limit.to_str()} each"
	} else {
		{}
	}

## The allocations of `count` rows crossing one way. They are compared outside
## the region, so the count is the codec's alone.
crossing! : Way, U64, (U64 -> a) => U64
	where [a.encoder_for : WireCodec.Format -> (a, WireCodec.Enc({}) -> Try(WireCodec.Enc({}), [])), a.parser_for : WireCodec.Format -> (WireCodec.State({}) -> Try({ value : a, rest : WireCodec.State({}) }, WireCodec.Error)), a.is_eq : a, a -> Bool]
crossing! = |way, count, make| {
	rows = (0.U64).until(count).fold(List.with_capacity(count), |acc, i| acc.append(make(i)))
	bytes = WireCodec.encode(rows)
	(same, crossed) = match way {
		Written => {
			region = Star.start_measure!("write ${count.to_str()} rows")
			written = WireCodec.encode(rows)
			stats = region.finish!()
			(written == bytes, stats)
		}
		Read => {
			region = Star.start_measure!("read ${count.to_str()} rows")
			back = WireCodec.decode(bytes)
			stats = region.finish!()
			(back == Ok(rows), stats)
		}
	}
	if !same {
		crash "wire-encode-scaling plain rows: ${Str.inspect(way)}: ${count.to_str()} rows changed on the way"
	}
	crossed.allocs
}

## A record with fields of its own, for the payloads that a read refuses.
Sheet : { id : U64, name : Str, nick ?: Str }

## A text item of fewer than 24 bytes, whatever the bytes are.
text : List(U8) -> List(U8)
text = |bytes| [0x60 + bytes.len().to_u8_wrap()].concat(bytes)

named : Str, List(U8) -> List(U8)
named = |name, value| text(name.to_utf8()).concat(value)

## A map of fewer than 24 entries.
map_of : List(List(U8)) -> List(U8)
map_of = |entries| [0xa0 + entries.len().to_u8_wrap()].concat(entries.join())

## Each payload is a record that is not a `Sheet`.
no_sheets : List({ why : Str, bytes : List(U8) })
no_sheets = {
	id = named("id", [7])
	name = named("name", text(['n']))
	nick = named("nick", text(['k']))
	other = named("other", [1])
	[
		{ why: "an unknown field first", bytes: map_of([other, id, name]) },
		{ why: "an unknown field in the middle", bytes: map_of([id, other, name]) },
		{ why: "an unknown field last", bytes: map_of([id, name, other]) },
		{ why: "an unknown field alone", bytes: map_of([other]) },
		{ why: "an unknown field beside all others", bytes: map_of([id, name, nick, other]) },
		{ why: "an unknown field for a required one", bytes: map_of([id, other]) },
		{ why: "a name in another case", bytes: map_of([id, name, named("Nick", text(['k']))]) },
		{ why: "a name that is a letter short", bytes: map_of([id, name, named("nic", text(['k']))]) },
		{ why: "a name that is a letter long", bytes: map_of([id, name, named("nicks", text(['k']))]) },
		{ why: "a name of 300 bytes", bytes: map_of([id, name, [0x79, 1, 44].concat(List.repeat('n', 300)).append(1)]) },
		{ why: "an empty name", bytes: map_of([id, name, named("", [1])]) },
		{ why: "a name that is not UTF-8", bytes: map_of([id, name, text([0xff]).append(1)]) },
		{ why: "a name that is a number", bytes: map_of([id, name, [1, 1]]) },
		{ why: "a field twice", bytes: map_of([id, name, id]) },
		{ why: "an unknown field twice", bytes: map_of([id, name, other, other]) },
		{ why: "a required field missing", bytes: map_of([id]) },
	]
}

## Every payload of `no_sheets` is refused, alone and wherever a record can be.
## The same places take a `Sheet`, so that they are not refused themselves.
refused! : {} => {}
refused! = |_| {
	sheet = map_of([named("name", text(['n'])), named("id", [7])])
	if !read_in(sheet).all(|{ read, .. }| read) {
		crash "wire-encode-scaling refused: a record is not read in ${Str.inspect(read_in(sheet).drop_if(|{ read, .. }| read))}"
	}
	for { why, bytes } in no_sheets {
		taken = read_in(bytes).keep_if(|{ read, .. }| read)
		if !taken.is_empty() {
			crash "wire-encode-scaling refused: ${why} is read as a record in ${Str.inspect(taken)}"
		}
	}
}

## Where `bytes` are read as a `Sheet`.
read_in : List(U8) -> List({ at : Str, read : Bool })
read_in = |bytes| {
	alone : Try(Sheet, WireCodec.Error)
	alone = WireCodec.decode(bytes)
	listed : Try(List(Sheet), WireCodec.Error)
	listed = WireCodec.decode([0x81].concat(bytes))
	keyed : Try(Dict(Str, Sheet), WireCodec.Error)
	keyed = WireCodec.decode(map_of([named("k", bytes)]))
	tagged : Try([Has(Sheet), Not], WireCodec.Error)
	tagged = WireCodec.decode(map_of([named("Has", bytes)]))
	nested : Try({ sheet : Sheet }, WireCodec.Error)
	nested = WireCodec.decode(map_of([named("sheet", bytes)]))
	[
		{ at: "a payload", read: alone.is_ok() },
		{ at: "a list", read: listed.is_ok() },
		{ at: "a dictionary", read: keyed.is_ok() },
		{ at: "a tag", read: tagged.is_ok() },
		{ at: "a record", read: nested.is_ok() },
	]
}

test! : Input => Fuzz.Outcome
test! = |input| {
	scaled!(input)
	Fuzz.keep
}

shapes : List(Shape)
shapes = [Records, Tuples, Tags, Lists, Dict, Mixed]

## Their sizes are fixed, so their `count` is not read, and no generated input
## has these shapes.
plain_shapes : List(Shape)
plain_shapes = [PlainWrite, PlainRead, Refused]

fuzz_target = Fuzz.target_with!({
	name: "wire-encode-scaling",
	examples: shapes.map(|shape| [64.U64, 300].map(|count| Fuzz.example({ name: "${Str.inspect(shape)}-${count.to_str()}", revision: "1", make: || { shape, count } }))).join().concat(plain_shapes.map(|shape| Fuzz.example({ name: Str.inspect(shape), revision: "1", make: || { shape, count: 0 } }))),
	generator: {
		shape: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 6 {
				0 => Records
				1 => Tuples
				2 => Tags
				3 => Lists
				4 => Mixed
				_ => Dict
			},
		),
		count: Fuzz.u64_in(32, 300),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzWireEncodeScalingProperty := [].{
	target = fuzz_target
}

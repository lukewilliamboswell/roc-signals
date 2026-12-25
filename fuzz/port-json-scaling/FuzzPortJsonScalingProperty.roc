import star.Fuzz
import star.Star
import pf.PortJson

## Decoding a port message of n items, and encoding one, costs allocator
## traffic in proportion to n. `fuzz/port-json` holds every decode of
## arbitrary text to a linear bound per input byte, generous enough for any
## text; this target holds the shapes an app's messages are made of to the
## ratio a linear codec keeps between n and 8n items. For each shape (a list
## of records with optional fields, of text, of lists, and a dictionary of
## text keys) the encode and the decode of n items and of 8n items are
## measured: the 8n one must request less than 24 times the bytes of the n
## one (8 times for linear work, up to 16 as a buffer's capacity doubles,
## where a codec that copies its input or output per item requests about 64
## times), release everything it allocated, and round-trip the value.
##
## It is a member of `FuzzScalingData`, which `Targets.lowered_suites` replays
## in every lowering an app may ship, `--opt=size` first. A compiler defect
## that copies in some builds is listed in `Scaling.known_defects` by its
## subjects (`port-json-scaling <shape> <step>`), and design.md's compiler
## limitations, never by loosening the bound.
Shape : [Records, Texts, Lists, Dict]

Input : { shape : Shape, count : U64 }

## A record like an app's message rows: short text and optional fields.
Profile : { name : Str, nick : Try(Str, [Missing]), age : Try(U8, [Missing]) }

profile : U64 -> Profile
profile = |i| { name: "name ${i.to_str()}", nick: if (i % 2 == 0) Ok("n${i.to_str()}") else Err(Missing), age: Ok((i % 100).to_u8_wrap()) }

scaled! : Input => {}
scaled! = |{ shape, count }| match shape {
	Records => compared!(shape, count, |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, i| acc.append(profile(i))))
	Texts => compared!(shape, count, |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, i| acc.append("item ${i.to_str()}")))
	Lists => compared!(shape, count, |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, i| acc.append([i.to_u16_wrap(), (i + 1).to_u16_wrap()])))
	Dict => compared!(shape, count, |n| (0.U64).until(n).fold(Dict.empty(), |acc, i| acc.insert("k${i.to_str()}", (i % 256).to_u8_wrap())))
}

## Measure the encode and the decode of `make(count)` and of
## `make(growth * count)`, and hold each to the bound. The decoded value
## must be the one encoded, so a decoder that skipped an item cannot pass.
compared! : Shape, U64, (U64 -> a) => {} where [a.PortJson.Sendable, a.is_eq : a, a -> Bool]
compared! = |shape, count, make| {
	label = Str.inspect(shape)
	small = make(count)
	large = make(count * growth)
	small_message = message(label, small)
	large_message = message(label, large)
	small_encode = measured!(|| PortJson.encode(small) == Ok(small_message), "encode", label)
	large_encode = measured!(|| PortJson.encode(large) == Ok(large_message), "encode", label)
	bounded(small_encode.stats, large_encode.stats, "encode", label, count)
	small_decode = measured!(|| PortJson.decode(small_message) == Ok(small), "decode", label)
	large_decode = measured!(|| PortJson.decode(large_message) == Ok(large), "decode", label)
	bounded(small_decode.stats, large_decode.stats, "decode", label, count)
	if !small_encode.value or !large_encode.value or !small_decode.value or !large_decode.value {
		crash "port-json-scaling ${label}: an encode differed from the first, or its message did not decode to the value encoded"
	}
}

message : Str, a -> PortJson.Message where [a.PortJson.Sendable]
message = |label, value| match PortJson.encode(value) {
	Ok(sent) => sent
	Err(TooDeep) => crash "port-json-scaling ${label}: a shallow value was refused as too deep"
}

## Run one encode or decode in its own region, compared inside it, so it
## must release everything it allocated.
measured! : (() => Bool), Str, Str => { value : Bool, stats : Star.Stats }
measured! = |work, step, label| {
	{ value, stats } = Star.measure!(step, work)
	if stats.exit_live_allocs > stats.entry_live_allocs or stats.exit_live_bytes > stats.entry_live_bytes {
		crash "port-json-scaling ${label} ${step}: retained allocations past its return: ${Str.inspect(stats)}"
	}
	{ value, stats }
}

## How many times more items the large message has.
growth : U64
growth = 8

## The ratio the large encode's or decode's requested bytes must stay below.
bound : U64
bound = 24

bounded : Star.Stats, Star.Stats, Str, Str, U64 -> {}
bounded = |small, large, step, label, count|
	if large.requested_bytes >= small.requested_bytes * bound {
		crash "port-json-scaling ${label} ${step}: bytes grew: the ${step} of ${(count * growth).to_str()} items requested ${large.requested_bytes.to_str()} bytes, at least ${bound.to_str()} times the ${small.requested_bytes.to_str()} of ${count.to_str()}"
	} else {
		{}
	}

test! : Input => Fuzz.Outcome
test! = |input| {
	scaled!(input)
	Fuzz.keep
}

shapes : List(Shape)
shapes = [Records, Texts, Lists, Dict]

## The same property and saved inputs used by the standalone app and suite.
FuzzPortJsonScalingProperty := [].{
	target = Fuzz.target_with!({
		name: "port-json-scaling",
		examples: shapes.map(|shape| [64.U64, 300].map(|count| Fuzz.example({ name: "${Str.inspect(shape)}-${count.to_str()}", revision: "1", make: || { shape, count } }))).join(),
		generator: {
			shape: Fuzz.map(
				Fuzz.u8,
				|byte| match byte % 4 {
					0 => Records
					1 => Texts
					2 => Lists
					_ => Dict
				},
			),
			count: Fuzz.u64_in(32, 300),
		}.Fuzz,
		test!,
		show: Str.inspect,
	})
}

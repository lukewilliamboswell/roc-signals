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
## A lost unique hold on the writer copies the whole output at every item
## written, so a 1 MB payload took seconds to encode
## (https://github.com/lukewilliamboswell/roc-signals/issues/325). The
## target is a member of `FuzzScaling`, which `Targets.lowered_suites`
## replays in every lowering an app may ship, `--opt=size` first. Where a
## compiler's derived encode copies its output under Boxy
## (https://github.com/roc-lang/roc/issues/13667, listed in design.md's
## compiler limitations), `Scaling.known_defects` names the compiler, the
## lowerings and the subjects (`wire-encode-scaling <shape> <step>`), so the
## replay expects the byte rule to fail there and fails once it passes.
Shape : [Records, Tuples, Tags, Lists, Dict]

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

## The subject a failure names, as `Scaling.known_defects` lists it:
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

test! : Input => Fuzz.Outcome
test! = |input| {
	scaled!(input)
	Fuzz.keep
}

shapes : List(Shape)
shapes = [Records, Tuples, Tags, Lists, Dict]

fuzz_target = Fuzz.target_with!({
	name: "wire-encode-scaling",
	examples: shapes.map(|shape| [64.U64, 300].map(|count| Fuzz.example({ name: "${Str.inspect(shape)}-${count.to_str()}", revision: "1", make: || { shape, count } }))).join(),
	generator: {
		shape: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 5 {
				0 => Records
				1 => Tuples
				2 => Tags
				3 => Lists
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

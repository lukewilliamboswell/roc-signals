import engine.Core
import star.Fuzz
import star.Solve

## Boundary classification for all combinations of the four Boolean facts
## and the seven host inputs. A root decoder may refuse any otherwise valid
## phase, whereas a DOM, effect or opportunity turn cannot advance it.
Verdict : [Rejected, Committed, Accepted({ initial_seen : Bool })]

actual : { data : U64, incoming : U64 } -> Verdict
actual = |{ data, incoming }| {
	has_receiver = data % 2 == 1
	expects = data % 4 >= 2
	committed = data % 8 >= 4
	seen = data % 16 >= 8
	bad_record = data >= 16
	match Core.bootstrap_gate({ pending: !committed, acknowledgement: incoming == 0 }) {
		Commit => Committed
		NeedAcknowledgement | DuplicateAcknowledgement => Rejected
		Proceed => {
			if incoming >= 4 {
				return Accepted({ initial_seen: seen })
			}
			availability = if !has_receiver {
				NoReceiver
			} else if !expects {
				Receives(LaterOnly)
			} else if seen {
				Receives(InitialReceived)
			} else {
				Receives(AwaitingInitial)
			}
			match Core.ingress_phase(availability, (incoming - 1).to_u8_wrap()) {
				Ok({ next, .. }) if !bad_record => Accepted({ initial_seen: next == InitialReceived })
				_ => Rejected
			}
		}
	}
}

expected : { data : U64, incoming : U64 } -> Verdict
expected = |{ data, incoming }| {
	has_receiver = data.bitwise_and(1) != 0
	awaits_initial = data.bitwise_and(2) != 0
	committed = data.bitwise_and(4) != 0
	seen = data.bitwise_and(8) != 0
	valid = data.bitwise_and(16) == 0
	if !committed {
		if (incoming == 0) Committed else Rejected
	} else if incoming >= 4 {
		Accepted({ initial_seen: seen })
	} else if !has_receiver or !valid {
		Rejected
	} else {
		match incoming {
			1 if awaits_initial and !seen => Accepted({ initial_seen: True })
			2 if !awaits_initial or seen => Accepted({ initial_seen: awaits_initial and seen })
			_ => Rejected
		}
	}
}

verify : { data : U64, incoming : U64 } -> {}
verify = |variant| {
	got = actual(variant)
	want = expected(variant)
	if got != want {
		crash "root ingress phase ${Str.inspect(variant)} gave ${Str.inspect(got)}, expected ${Str.inspect(want)}"
	}
	{}
}

test : [AllPhases, One(U64)] -> Fuzz.Outcome
test = |variant| {
	match variant {
		AllPhases => {
			inputs = Solve.enumerate(Solve.uint(3), |input| input.lt(7), 8) ?? crash "phase solver did not finish its finite domain"
			if inputs.len() != 7 {
				crash "phase solver did not enumerate every host input"
			}
			for input in inputs {
				for data in (0.U64).until(32) {
					verify({ data, incoming: input.value() })
				}
			}
		}
		One(word) => verify({ data: (word // 7) % 32, incoming: word % 7 })
	}
	Fuzz.keep
}

FuzzIngressPhasesProperty := [].{
	target = Fuzz.target_with({
		name: "ingress-phases",
		generator: Fuzz.map(Fuzz.u64, |word| One(word)),
		examples: [Fuzz.example({ name: "all-ingress-barrier-states", revision: "1", make: || AllPhases })],
		test,
		show: Str.inspect,
	})
}

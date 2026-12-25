## What a run of random inputs did, from roc-star's report.
Walks := [].{

	Report : {
		exploration : { attempted : U64, accepted : U64, rejected : U64, status : Str },
		goals : { inventory : List({ name : Str, inputs : U64 }) },
	}

	## The generator's bytes for one session of 200 events. roc-star reads an
	## integer from the end of the bytes, so the seed comes last.
	input : U64 -> List(U8)
	input = |walk| {
		seed = (walk * 7919317) % 2147483648
		[200, seed.to_u8_wrap(), (seed // 256).to_u8_wrap(), (seed // 65536).to_u8_wrap(), (seed // 16777216).to_u8_wrap()]
	}

	## The seed and length of a session that failed, if it is one of ours.
	session : List(U8) -> Str
	session = |bytes| match bytes {
		[length, a, b, c, d] => {
			seed = a.to_u64() + b.to_u64() * 256 + c.to_u64() * 65536 + d.to_u64() * 16777216
			" (seed ${seed.to_str()}, length ${length.to_str()})"
		}
		_ => ""
	}

	## One line that says what the inputs did, and what is wrong with the run.
	## A run proves nothing when most of its inputs were rejected before the
	## target ran them, when none ran or when a goal was never reached.
	judge : Str, I32, Str -> { line : Str, problems : List(Str) }
	judge = |target, code, text| {
		parsed : Try(Report, _)
		parsed = Json.parse(text)
		match parsed {
			Err(_) => { line: "${target}: no readable report", problems: ["fuzz ${target}: exited with ${code.to_str()}, and its report can't be read"] }
			Ok({ exploration: { attempted, accepted, rejected, status }, goals: { inventory } }) => {
				reached = inventory.map(|{ name, inputs }| "${name}: ${inputs.to_str()}")
				line = "${target}: ${attempted.to_str()} sessions, ${rejected.to_str()} rejected; ${Str.join_with(reached, ", ")}"
				never = inventory.keep_if(|{ inputs, .. }| inputs == 0).map(|{ name, .. }| "fuzz ${target}: no walk reached the goal \"${name}\"")
				found = if status != "passed" {
					["fuzz ${target}: a walk failed"]
				} else if accepted == 0 or rejected > accepted {
					["fuzz ${target}: ${rejected.to_str()} of ${attempted.to_str()} walks were rejected, so the run proves little"]
				} else if inventory.is_empty() {
					["fuzz ${target}: it declares no goals, so nothing says what its walks do"]
				} else if code != 0 and never.is_empty() {
					["fuzz ${target}: exited with ${code.to_str()}"]
				} else {
					[]
				}
				{ line, problems: found.concat(if (status == "passed") never else []) }
			}
		}
	}
}

example_report : Str, U64, U64, U64 -> Str
example_report = |status, accepted, rejected, inputs| "{\"exploration\":{\"attempted\":${(accepted + rejected).to_str()},\"accepted\":${accepted.to_str()},\"rejected\":${rejected.to_str()},\"status\":\"${status}\"},\"goals\":{\"inventory\":[{\"name\":\"a row moved\",\"inputs\":${inputs.to_str()}}]}}"

expect Walks.judge("t", 0, example_report("passed", 290, 10, 7)) == { line: "t: 300 sessions, 10 rejected; a row moved: 7", problems: [] }
expect Walks.judge("t", 0, example_report("passed", 10, 290, 7)).problems == ["fuzz t: 290 of 300 walks were rejected, so the run proves little"]
expect Walks.judge("t", 1, example_report("passed", 300, 0, 0)).problems == ["fuzz t: no walk reached the goal \"a row moved\""]
expect Walks.judge("t", 1, example_report("failed", 5, 0, 0)).problems == ["fuzz t: a walk failed"]
expect Walks.judge("t", 1, "{}").problems.len() == 1
expect Walks.session(Walks.input(3)) == " (seed 23757951, length 200)"

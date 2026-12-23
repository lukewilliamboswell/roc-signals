import engine.FxCore
import engine.Services
import star.Fuzz
import star.Solve

## The integer tags distinguish seven site constructors and every policy,
## delivery, refusal and in-flight shape in the admission matrix. The
## reference rule decides a diagnostic or an outcome before inspecting
## the state's ids, entries, follow-ups and counters. Half of the cases may
## wait for a slot.
matrix_size : U64
matrix_size = 7 * 8 * 4 * 3 * 2 * 5 * 2

Decision : [Accepted, Held, Local, Busy, Full, FullOfSubscriptions, ForbidSupersede, ForbidCurrent, CurrentRepeated]

check_case : U64 -> Bool
check_case = |word| {
	site = word % 7
	flags = (word // 7) % 8
	delivery = (word // 56) % 4
	key = (word // 224) % 3
	request_refuses = (word // 672) % 2 == 1
	table = (word // 1344) % 5
	# Only a post may wait, and the site that sends posts has no policy to check.
	may_wait = (word // 6720) % 2 == 1 and site < 3
	# Tables exercise an empty cap > 0, one unfilled lease, both possible
	# keys at a full cap, and a full cap with no live slots at all.
	cap = if (table < 2) 2 else if (table == 4) 0 else 1
	existing = match table {
		1 | 3 => 1
		2 => 2
		_ => 0
	}
	empty = { ..FxCore.empty({}), max: cap }
	reserved = if existing == 0 {
		empty
	} else {
		(_, seeded) = FxCore.admit(empty, { ticket: 0, path: [9], answers: Once, progress: False, exclusive: existing, wait: No, local: None, busy: 8.U8, full: 7.U8 })
		seeded
	}
	answers = if (delivery == 1) Endless else if (delivery == 3) Parts else Once
	policy = {
		dispose: if (flags % 2 == 0) Keep else Cancel,
		supersede: if ((flags // 2) % 2 == 0) Cancel else Forbid,
		keep_current: if (flags < 4) Allow else Forbid,
		delivery: if (delivery == 0) OneShot else if (delivery == 1) Subscription else if (delivery == 2) OneShotWithProgress else Parts,
		exclusive: key,
	}
	actual_problem = match site {
		3 | 4 | 5 => Services.site_problem(Latest, policy)
		6 => Services.site_problem(Current, policy)
		_ => Allowed
	}
	want : Decision
	want = if site >= 3 and site <= 5 and flags % 4 >= 2 {
		ForbidSupersede
	} else if site == 6 and flags >= 4 {
		ForbidCurrent
	} else if site == 6 and (delivery == 1 or delivery == 3) {
		CurrentRepeated
	} else if request_refuses {
		Local
	} else if key != 0 and key == existing {
		Busy
	} else if delivery == 1 and table >= 2 and table < 4 {
		# The request in the table isn't a subscription, so it takes none of
		# their slots.
		Accepted
	} else if table >= 2 and may_wait and delivery != 1 and cap > 0 {
		Held
	} else if table >= 2 {
		if (delivery == 1) FullOfSubscriptions else Full
	} else {
		Accepted
	}
	match actual_problem {
		SupersedeForbidden => want == ForbidSupersede
		CurrentForbidden => want == ForbidCurrent
		CurrentRepeated => want == CurrentRepeated
		Allowed => {
			(id, changed) = FxCore.admit(
				reserved,
				{
					ticket: 0,
					path: [1, 2],
					answers: answers,
					progress: delivery == 2,
					exclusive: key,
					wait: if (may_wait) Hold({}) else No,
					local: if (request_refuses) Refuse(9) else None,
					busy: 8,
					full: 7,
				},
			)
			match want {
				Accepted =>
					id == Admitted(reserved.next) and
						changed.live == reserved.live.insert(reserved.next, { id: reserved.next, owner: reserved.next, path: [1, 2], answers: answers, progress: delivery == 2, exclusive: key }) and
							changed.queue == reserved.queue and
								changed.counts == { ..reserved.counts, issued: reserved.counts.issued + 1 } and
									changed.next == reserved.next + 1
				Held =>
					id == Waits(reserved.inner) and
						changed.live == reserved.live and
							changed.queue == reserved.queue and
								changed.waits.entries.len() == 1 and
									changed.used.keys.contains(key) == (key != 0) and
										changed.counts == { ..reserved.counts, waited: 1 } and
											(changed.next, changed.inner) == (reserved.next, reserved.inner + 1)
				ForbidSupersede | ForbidCurrent | CurrentRepeated => False
				_ => {
					reason = match want {
						Local => 9
						Busy => 8
						_ => 7
					}
					id == (if (want == FullOfSubscriptions) Crowded(reserved.next) else Refused(reserved.next)) and
						changed.live == reserved.live and
							changed.queue.entries == [{ id: reserved.next, path: [1, 2], res: reason }] and
								changed.queue.waiting.contains(reserved.next) and
									changed.counts == { ..reserved.counts, refused: reserved.counts.refused + 1 } and
										changed.next == reserved.next + 1
				}
			}
		}
	}
}

check_matrix : {} -> {}
check_matrix = |_| {
	# Solve enumerates the finite site domain. Cross it with every policy
	# and live-table setting without relying on the generated corpus.
	sites = Solve.enumerate(Solve.uint(3), |site| site.lt(7), 8) ?? crash "admission solver did not finish the site domain"
	if sites.len() != 7 {
		crash "admission solver did not enumerate all seven site constructors"
	}
	for site in sites {
		for policy_and_table in (0.U64).until(matrix_size // 7) {
			at = policy_and_table * 7 + site.value()
			if !check_case(at) {
				crash "admission matrix case ${at.to_str()} differs from the reference"
			}
		}
	}
	{}
}

run : [Matrix, One(U64)] -> Fuzz.Outcome
run = |test_case| {
	match test_case {
		Matrix => check_matrix({})
		One(word) => {
			at = word % matrix_size
			if !check_case(at) {
				crash "admission matrix case ${at.to_str()} differs from the reference"
			}
		}
	}
	Fuzz.keep
}

FuzzFxAdmissionProperty := [].{
	target = Fuzz.target_with({
		name: "fx-admission",
		generator: Fuzz.map(Fuzz.u64, |word| One(word)),
		examples: [Fuzz.example({ name: "exhaustive-site-policy-matrix", revision: "1", make: || Matrix })],
		test: run,
		show: Str.inspect,
	})
}

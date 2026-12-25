## The effect channel's request lifecycle as a state machine: request ids,
## the in-flight table, the follow-up queue and the effect counters
## (design.md, "The Effect Channel": "Ids, results and staleness",
## "Bounds", "Disposal and reparenting", "Supersession and asynchronous
## layers" and "Counters").
##
## `Core` owns everything typed: the sites that hold their requests'
## issued-for values and readers, the orphans that carry them to an
## ancestor, the encoding of a request as `FX` and of a stop as `CANCEL`,
## and the crash text of a bound. It asks this module every lifecycle
## decision that needs no site: whether a request is admitted, waits or is
## refused at the cap and which id it takes, which of those that wait is sent
## next, whether an id given up was in flight, waiting or queued, which path a
## result is routed to and whether it retires its id, and which follow-up runs
## next at what chain depth. Each answer is returned once, so no caller
## recomputes it.
##
## Everything here is pure and shares nothing with the sites, so the
## `fuzz/fx-core` target checks it directly against a model of the
## lifecycle with an explicit depth for every follow-up.
##
## Cost: the in-flight table is a dictionary by request id, so admitting,
## finding, retiring or giving up one request is an expected O(1) lookup
## whatever the table holds, and adopting a disposed scope's orphans is
## O(orphans). An exclusive key is found in a dictionary of those in use. The
## requests that wait are a dictionary too, and each names the ones beside it,
## so adding one, sending the first and dropping any is an expected O(1)
## however many wait. The follow-ups waiting are a set beside the queue, so giving
## one up is an expected O(1) lookup whatever the queue holds.
FxCore :: [].{

	## How often a request is answered: once, in parts of which the last says that
	## it ends, or as a subscription, which can go on for good. Only a subscription
	## has a slot apart from the other requests.
	Answers : [Once, Parts, Endless]

	## An admitted request in flight: its id, the site path its results
	## route to (an orphan's adopter once it is adopted), how often it is
	## answered and whether it asked for
	## transfer progress. A nonzero exclusive key is held until this entry
	## leaves the table, including across adoption. `owner` is what its site
	## knows it by: its id, or its ticket when it waited before it was sent.
	Live : { id : U64, owner : U64, path : List(U32), answers : Answers, progress : Bool, exclusive : U64 }

	## A request that waits for a slot. `held` is what
	## the engine needs to send it, until the host has it. `before` and `after`
	## are the tickets beside it, 0 for none.
	Waiting(req) : { path : List(U32), answers : Answers, progress : Bool, exclusive : U64, held : [Here(req), WithHost(req)], before : U64, after : U64 }

	## The requests that wait, by ticket, and the first and last of them. `fresh`
	## is the first that the host hasn't heard of: all after it are new too,
	## because one is only ever added at the end. `sent` has the request id of
	## each ticket that is in flight.
	Waits(req) : { entries : Dict(U64, Waiting(req)), first : U64, last : U64, fresh : U64, sent : Dict(U64, U64) }

	## What the entries of the table and of `Waits` use together: the number of
	## subscriptions in the table, the exclusive keys, and whether a subscription
	## has been refused at its limit. `posts` is what a turn knows of the posts that
	## it sends.
	Used(req) : { subs : U64, keys : Dict(U64, {}), crowded : Bool, posts : Posting(req) }

	## The posts of a turn. `sent` are the outboxes whose posts were taken, by the id
	## of `Outbox`, until the one that holds each empties it. `held` has their
	## requests until the turn ends (`take_held`), each under a ticket, which
	## only grows from one to the next. `taken` says where in it each post has its requests, in
	## the order in which the outboxes were reached, and `order` is that in
	## which the posts were made, when there were several outboxes. A turn
	## without posts has none of it.
	Posting(req) : [Quiet, Posting(Box(Posts(req)))]

	## The outboxes whose posts were taken in a turn, until emptied: inline for
	## the common single-outbox turn so it allocates nothing, and a boxed
	## dictionary for multiple outboxes so `Posts` stays compact while checks
	## and removals stay O(1).
	SentBoxes : [NoSent, OneSent(U64), ManySent(Box(Dict(U64, {})))]

	## The held requests of the posts of a turn, as [Posting] says.
	Posts(req) : { sent : SentBoxes, order : List({ outbox : U64, count : U64 }), taken : List(Taken), held : List(Held(req)) }

	## Where in `held` the requests of one post start, and how many there are.
	Taken : { outbox : U64, at : U64, count : U64 }

	## A held request, and `Gone` in its place when its site gave it up.
	Held(req) : { ticket : U64, path : List(U32), req : [Asked(req), Gone] }

	## A follow-up waiting for its turn: a refusal (a request's id) or a `Self`
	## (a follow-up's id), the path it is
	## delivered to and the result it carries.
	Queued(res) : { id : U64, path : List(U32), res : res }

	## The follow-ups waiting to run, in order, and the ids among them that
	## still will. Giving one up removes its id from `waiting` alone, so
	## finding and dropping it is an expected O(1) lookup whatever the queue
	## holds; the drain skips an entry whose id is no longer waiting. The
	## queue follows the app's data (a refusal for each row that fetches
	## past the in-flight bound), so a scan of it per given-up id would too.
	FollowUps(res) : { entries : List(Queued(res)), waiting : Dict(U64, {}) }

	## The effect counters (design.md, "Counters", which states the law they
	## keep). The work record carries them at indices 32-38 and 59-60, the live
	## gauge (`live.len()`) at 39 and the gauge of those that wait at 61.
	Counts : { issued : U64, delivered : U64, stale : U64, refused : U64, cancelled : U64, reparented : U64, skipped : U64, waited : U64, dropped : U64 }

	## The lifecycle of one instance's requests. `next` is the id the next
	## request takes (admitted or refused), `inner` the id the next `Self`
	## follow-up or ticket takes, `live` the in-flight table by id, `waits` the
	## requests without a slot, `queue` the follow-ups waiting and `max` the
	## in-flight cap. Subscriptions are counted apart, each kind up to `max`,
	## because one can go on for good and would keep its slot from every other
	## request.
	##
	## The table is keyed by id rather than kept as a list in issue order:
	## disposing a scope that owns k requests gives up or adopts each, and
	## with a list each is a pass over the table, O(k × in-flight), which a
	## cap raised per program makes quadratic in what the scope owns
	## (`fuzz/effects-scaling`'s `dispose` gate). Ids are minted in
	## increasing order, so issue order is id order ([live_ids]).
	Life(req, res) : { next : U64, inner : U64, live : Dict(U64, Live), used : Used(req), waits : Waits(req), queue : FollowUps(res), max : U64, counts : Counts }

	## What admitting a request decided: it took a slot and the id; it waits for
	## a slot under a ticket; it was refused, took the id but no slot, and its
	## refusal is queued as a follow-up; it was the first subscription refused
	## at the limit, which the caller reports; or too many wait already.
	Admission : [Admitted(U64), Waits(U64), Refused(U64), Crowded(U64), TooMany]

	## What giving up an id found: a request in flight, now cancelled (the
	## caller emits a `CANCEL` for the request id); one that waited, now dropped
	## (the caller says so if the host had heard of it); a follow-up still
	## queued, now dropped and counted stale; or nothing, because the id was
	## already answered.
	Gave : [Cancelled(U64), Withdrawn({ with_host : Bool }), Dropped, Gone]

	## What the end of a turn does next about the requests that wait: send one,
	## which now has a request id, tell the host of one that goes on waiting, or
	## nothing.
	Serve(req) : [Send({ id : U64, ticket : U64, held : [Here(req), WithHost(req)] }), Tell({ ticket : U64, held : req }), Served]

	## How a result arrives: a final result or subscription message, with
	## whether it ends a subscription (a port's `Closed` or `Threw`), or a
	## transfer progress report.
	Arrival : [Final({ ends : Bool }), Report]

	## Where an arriving result goes: nowhere, since its id is not in flight
	## (counted stale); to `path` and the `owner` there, with whether the id
	## stays live after it (a subscription's message or a progress report); or
	## nowhere because a report reached a request that never asked for progress,
	## a contract error the caller raises at `path`.
	Route : [Stale, Deliver({ path : List(U32), owner : U64, live : Bool }), Unasked(List(U32))]

	## The drain's position in one host call: the depth of the follow-ups now
	## running, how many turns of depth 2 or more have run, the id
	## thresholds of both spaces when the current depth began, and the
	## breadth bound fixed at the start of the call.
	Drain : { depth : U64, deep : U64, below_next : U64, below_inner : U64, breadth : U64 }

	## What the drain does next: nothing (the queue is empty); drop an entry
	## that was given up, which takes no turn and no depth; run a follow-up's
	## turn at `depth`; or refuse to, because the chain is deeper than
	## [max_turns] or the turns of depth 2 or more passed `breadth` (each
	## naming the follow-up's path).
	Step(req, res) : [Idle(Life(req, res)), Skipped(Life(req, res), Drain), Run({ entry : Queued(res), depth : U64 }, Life(req, res), Drain), TooDeep(List(U32)), TooBroad(List(U32))]

	## The last id a request can have, and so the most requests that one instance
	## can issue. No id is given twice, so an answer that comes late never
	## reaches another request. Every host holds an id exactly up to here: a
	## JavaScript number has 53 bits for it.
	last_request : U64
	last_request = 9007199254740991

	## Whether `id`, the next in the count, can still be given to a request,
	## admitted or refused.
	has_request : U64 -> Bool
	has_request = |id| id <= FxCore.last_request

	## Whether `inner`, the next internal id, can still yield a host ticket
	## within `last_request`.
	has_ticket : U64 -> Bool
	has_ticket = |inner| inner >= FxCore.inner_base and inner - FxCore.inner_base < FxCore.last_request

	## The first `Self` follow-up id. Follow-ups and tickets count for
	## themselves, from above every request id.
	inner_base : U64
	inner_base = 9223372036854775808

	## The deepest chain of follow-up turns one host call may run.
	max_turns : U64
	max_turns = 64

	## The most follow-up turns of depth 2 or more one host call may run: 64
	## for each in-flight slot, and at least 64 x 64. The slots of subscriptions
	## don't add to it, because only a refusal and a `Self` queue a follow-up.
	max_breadth : U64 -> U64
	max_breadth = |inflight| FxCore.max_turns * (if (inflight > FxCore.max_turns) inflight else FxCore.max_turns)

	## The number that a host knows a ticket by. It counts from 1, so it is
	## exact in a JavaScript number, as a request id is.
	ticket_number : U64 -> U64
	ticket_number = |ticket| ticket - FxCore.inner_base + 1

	## The most requests that may wait. A person can't reach it, so an instance
	## that does is in a loop.
	max_waiting : U64
	max_waiting = 65536

	## No request yet, the default cap of 32.
	empty : {} -> Life(req, res)
	empty = |{}| { next: 1, inner: FxCore.inner_base, live: Dict.empty(), used: { subs: 0, keys: Dict.empty(), crowded: False, posts: Quiet }, waits: { entries: Dict.empty(), first: 0, last: 0, fresh: 0, sent: Dict.empty() }, queue: { entries: [], waiting: Dict.empty() }, max: 32, counts: { issued: 0, delivered: 0, stale: 0, refused: 0, cancelled: 0, reparented: 0, skipped: 0, waited: 0, dropped: 0 } }

	## Append a follow-up at the end of the queue and mark its id waiting.
	## Appending only at the end is what lets the drain derive each entry's
	## depth from id thresholds instead of storing it ([drain_start]).
	follow_up : FollowUps(res), Queued(res) -> FollowUps(res)
	follow_up = |{ entries, waiting }, entry| { entries: entries.append(entry), waiting: waiting.insert(entry.id, {}) }

	## Admit a request unless it has a local refusal, a request in flight or
	## waiting holds its nonzero exclusive key, or no slot is free, in that
	## order. Without a slot, one that may wait does (`wait`), and any other is
	## refused. Every refusal takes an id and queues its result without a slot.
	## The site has already checked its policy before calling this function.
	##
	## A slot that is free is owed to those that wait. So a request that can't
	## wait takes one only while there is one for each of them as well, and one
	## that may wait goes behind them. With a cap of 0 no slot is ever free, so
	## nothing waits. A post that was held has a `ticket`, by which its site knows it
	## whatever is decided. It is 0 for any other request.
	admit : Life(req, res), { ticket : U64, path : List(U32), answers : Answers, progress : Bool, exclusive : U64, wait : [No, Hold(req)], local : [None, Refuse(res)], busy : res, full : res } -> (Admission, Life(req, res))
	admit = |life, req| match life {
		{ next: id, inner, live, used, waits, queue, max, counts } => {
			{ ticket, path, answers, progress, exclusive, wait, local, busy, full } = req
			waiting = waits.entries.len()
			taken = live.len() - used.subs
			decided = match local {
				Refuse(res) => Refuse(res)
				None => if exclusive != 0 and used.keys.contains(exclusive) {
					Refuse(busy)
				} else if answers == Endless {
					if (used.subs < max) Take else if (used.crowded) Refuse(full) else Crowd
				} else match wait {
					No => if (taken + waiting < max) Take else Refuse(full)
					Hold(held) => if waiting == 0 and taken < max {
						Take
					} else if max == 0 {
						Refuse(full)
					} else if waiting >= FxCore.max_waiting {
						Stop
					} else {
						Queue(held)
					}
				}
			}
			match decided {
				Refuse(res) => {
					(refused, rest) = refuse_as({ next: id, inner, live, used, waits, queue, max, counts }, ticket, path, res)
					(Refused(refused), rest)
				}
				Crowd => {
					{ subs, keys, crowded: _, posts } = used
					(refused, rest) = refuse_as({ next: id, inner, live, used: { subs, keys, crowded: True, posts }, waits, queue, max, counts }, ticket, path, full)
					(Crowded(refused), rest)
				}
				Stop => (TooMany, { next: id, inner, live, used, waits, queue, max, counts })
				Take => (Admitted(id), { next: id + 1, inner, live: live.insert(id, { id, owner: if (ticket == 0) id else ticket, path, answers, progress, exclusive }), used: claim(used, { answers, exclusive }), waits: if (ticket == 0) waits else sent_as(waits, ticket, id), queue, max, counts: { ..counts, issued: counts.issued + 1 } })
				Queue(held) => (Waits(if (ticket == 0) inner else ticket), { next: id, inner: if (ticket == 0) inner + 1 else inner, live, used: claim(used, { answers, exclusive }), waits: join_waits(waits, if (ticket == 0) inner else ticket, { path, answers, progress, exclusive, held }), queue, max, counts: { ..counts, waited: counts.waited + 1 } })
			}
		}
	}

	## What the end of a turn does next about the requests that wait. Ask again
	## until it answers `Served`: first each that a slot is free for is sent, in
	## the order in which they came, and then each that is new is given to the
	## host, which holds it from there on. So one that a slot was free for by the
	## end of its turn is only sent. Once the host has it, only `keep` of it stays
	## here: what a host may let go of when the instance does.
	serve : Life(req, res), (req -> req) -> (Serve(req), Life(req, res))
	serve = |life, keep| match life {
		{ next: id, inner, live, used, waits, queue, max, counts } => {
			if waits.first == 0 {
				return (Served, { next: id, inner, live, used, waits, queue, max, counts })
			}
			if live.len() - used.subs < max {
				ticket = waits.first
				(entry, rest) = leave_waits(waits, ticket)
				{ path, answers, progress, exclusive, held, before: _, after: _ } = entry
				{ entries, first, last, fresh, sent } = rest
				return (
					Send({ id, ticket, held }),
					{
						next: id + 1,
						inner,
						live: live.insert(id, { id, owner: ticket, path, answers, progress, exclusive }),
						used,
						waits: { entries, first, last, fresh, sent: sent.insert(ticket, id) },
						queue,
						max,
						counts: { ..counts, issued: counts.issued + 1 },
					},
				)
			}
			if waits.fresh == 0 {
				return (Served, { next: id, inner, live, used, waits, queue, max, counts })
			}
			{ entries, first, last, fresh, sent } = waits
			{ path, answers, progress, exclusive, held, before, after } = entries.get(fresh) ?? crash "internal: FxCore.serve: fresh"
			request = match held {
				Here(req) => req
				WithHost(_) => crash "internal: FxCore.serve: told"
			}
			(
				Tell({ ticket: fresh, held: request }),
				{
					next: id,
					inner,
					live,
					used,
					waits: { entries: entries.insert(fresh, { path, answers, progress, exclusive, held: WithHost(keep(request)), before, after }), first, last, fresh: after, sent },
					queue,
					max,
					counts,
				},
			)
		}
	}

	## Refuse a request without admitting it (a payload the engine will not
	## write): it takes the next id but no slot, counts `refused`, and `res`
	## is queued as its follow-up, as the cap's refusal is.
	refuse : Life(req, res), List(U32), res -> (U64, Life(req, res))
	refuse = |life, path, res| refuse_as(life, 0, path, res)

	## Queue a `Self` follow-up for `path` with result `res`, with an id of
	## the follow-up space. It counts nothing until it is delivered.
	## One that a post asked for has its `ticket` already, which is 0 for any other.
	follow : Life(req, res), U64, List(U32), res -> (U64, Life(req, res))
	follow = |{ next: upcoming, inner, live, used, waits, queue, max, counts }, ticket, path, res| {
		id = if (ticket == 0) inner else ticket
		(id, { next: upcoming, inner: if (ticket == 0) inner + 1 else inner, live, used, waits, queue: FxCore.follow_up(queue, { id, path, res }), max, counts })
	}

	## Whether a request that its site knows by `owner` is still to be answered:
	## it is in flight, or waits for a slot. An expected O(1) lookup.
	outstanding : Life(req, res), U64 -> Bool
	outstanding = |life, owner| life.live.contains(request_id(life.waits, owner)) or life.waits.entries.contains(owner) or is_held(life.used.posts, owner)

	## Whether the posts of the outbox `id` were taken in this turn, and it wasn't
	## emptied since.
	is_sent : Posting(req), U64 -> Bool
	is_sent = |posts, id| match posts {
		Quiet => False
		Posting(boxed) => match Box.unbox(boxed).sent {
			NoSent => False
			OneSent(only) => only == id
			ManySent(dict) => Box.unbox(dict).contains(id)
		}
	}

	## Whether the turn sends any posts, as far as it knows.
	has_posts : Posting(req) -> Bool
	has_posts = |posts| match posts {
		Quiet => False
		Posting(_) => True
	}

	## The outbox `id` was emptied after its posts were taken.
	sent_done : Life(req, res), U64 -> Life(req, res)
	sent_done = |life, id| with_posting(
		life,
		|{ sent, order, taken, held }| {
			next_sent = match sent {
				NoSent => NoSent
				OneSent(only) => if (only == id) NoSent else OneSent(only)
				ManySent(dict) => {
					rest = Box.unbox(dict).update(id, |_| Err(Missing))
					if rest.is_empty() {
						NoSent
					} else {
						ManySent(Box.box(rest))
					}
				}
			}
			{ sent: next_sent, order, taken, held }
		},
	)

	## The outboxes whose posts were taken, which are to be emptied now.
	take_sent : Life(req, res) -> (List(U64), Life(req, res))
	take_sent = |life| match life.used.posts {
		Quiet => ([], life)
		Posting(boxed) => {
			sent = match Box.unbox(boxed).sent {
				NoSent => []
				OneSent(only) => [only]
				ManySent(dict) => Box.unbox(dict).keys()
			}
			(sent, with_posting(life, |{ sent: _, order, taken, held }| { sent: NoSent, order, taken, held }))
		}
	}

	## The turn posted to more than one outbox, in this order.
	order_posts : Life(req, res), List({ outbox : U64, count : U64 }) -> Life(req, res)
	order_posts = |life, runs| with_posting(life, |{ sent, order: _, taken, held }| { sent, order: runs, taken, held })

	## An id that no request has, for an outbox made on the page.
	new_id : Life(req, res) -> (U64, Life(req, res))
	new_id = |{ next: upcoming, inner, live, used, waits, queue, max, counts }| (inner, { next: upcoming, inner: inner + 1, live, used, waits, queue, max, counts })

	## Hold the requests of the posts to `outbox` until the turn ends, for the site at
	## `path`. It knows the first by the ticket that `inner` is before, and each other
	## by the next one. `counts` has how many each post asked for. `sent` says that
	## these are all posts of an outbox that is still to be emptied. All are held in one
	## step, so each costs its place in the lists. Only the first step of a turn sets their
	## size: to reserve room in each would copy them each time.
	hold : Life(req, res), { outbox : U64, path : List(U32), reqs : List(req), counts : List(U64), sent : Bool } -> Life(req, res)
	hold = |{ next: upcoming, inner, live, used, waits, queue, max, counts: tally }, { outbox, path, reqs, counts, sent: all }| {
		n = reqs.len()
		with_posting(
			{ next: upcoming, inner: inner + n, live, used, waits, queue, max, counts: tally },
			|{ sent, order, taken, held }| {
				var $held = if (held.is_empty()) List.with_capacity(n) else held
				var $taken = if (taken.is_empty()) List.with_capacity(counts.len()) else taken
				var $start = held.len()
				var $at = 0
				while $at < counts.len() {
					many = counts.get($at) ?? 0
					$taken = $taken.append({ outbox, at: $start, count: many })
					$start = $start + many
					$at = $at + 1
				}
				$at = 0
				while $at < n {
					$held = $held.append({ ticket: inner + $at, path, req: Asked(reqs.get($at) ?? crash "internal: FxCore.hold: request") })
					$at = $at + 1
				}
				next_sent = if all {
					match sent {
						NoSent => OneSent(outbox)
						OneSent(only) => if (only == outbox) sent else ManySent(Box.box(Dict.empty().insert(only, {}).insert(outbox, {})))
						ManySent(dict) => ManySent(Box.box(Box.unbox(dict).insert(outbox, {})))
					}
				} else {
					sent
				}
				{ sent: next_sent, order, taken: $taken, held: $held }
			},
		)
	}

	## Take the held requests at the end of a turn, in the order in which their
	## posts were made. Costs a step for each post and each request.
	take_held : Life(req, res) -> (List(Held(req)), Life(req, res))
	take_held = |life| match life.used.posts {
		Quiet => ([], life)
		Posting(boxed) => {
			{ sent: _, order, taken, held } = Box.unbox(boxed)
			all = if order.is_empty() {
				held
			} else {
				var $out = List.with_capacity(held.len())
				for { at, count: many, .. } in in_order(order, taken) {
					var $at = at
					while $at < at + many {
						$out = $out.append(held.get($at) ?? crash "internal: FxCore.take_held: request")
						$at = $at + 1
					}
				}
				$out
			}
			(all, with_posting(life, |{ sent, .. }| { sent, order: [], taken: [], held: [] }))
		}
	}

	## The ids in flight in issue order (ids are minted in increasing
	## order), for harnesses and the probe: O(in-flight log in-flight).
	live_ids : Life(req, res) -> List(U64)
	live_ids = |life| life.live.keys().sort_with(|a, b| if (a < b) Before else if (a > b) After else Same)

	## The tickets of the requests that wait, in order, for harnesses.
	waiting_tickets : Life(req, res) -> List(U64)
	waiting_tickets = |life| {
		var $tickets = []
		var $at = life.waits.first
		while $at != 0 {
			$tickets = $tickets.append($at)
			$at = life.waits.entries.get($at).map_ok(|entry| entry.after) ?? crash "internal: FxCore.waiting_tickets: link"
		}
		$tickets
	}

	## The number of requests in flight.
	live_count : Life(req, res) -> U64
	live_count = |life| life.live.len()

	## Give up `owner` for its site (supersession, or disposal of a scoped
	## request or a queued follow-up): a request in flight leaves the table
	## and counts `cancelled`; one that waits is dropped and counts `dropped`,
	## since it was never sent; a follow-up still waiting is dropped and
	## counts `stale`; an id already answered costs nothing.
	give_up : Life(req, res), U64 -> (Gave, Life(req, res))
	give_up = |life, owner| match life {
		{ next: upcoming, inner, live, used, waits, queue, max, counts } => {
			id = request_id(waits, owner)
			match live.get(id) {
				Ok({ answers, exclusive, .. }) => (Cancelled(id), { next: upcoming, inner, live: drop_live(live, id), used: unclaim(used, { answers, exclusive }), waits: forget_sent(waits, owner), queue, max, counts: { ..counts, cancelled: counts.cancelled + 1 } })
				Err(_) => if waits.entries.contains(owner) {
					(entry, rest) = leave_waits(waits, owner)
					(
						Withdrawn({
							with_host: match entry.held {
								Here(_) => False
								WithHost(_) => True
							},
						}),
						{ next: upcoming, inner, live, used: unclaim(used, { answers: entry.answers, exclusive: entry.exclusive }), waits: rest, queue, max, counts: { ..counts, dropped: counts.dropped + 1 } },
					)
				} else if queue.waiting.contains(owner) {
					match queue {
						{ entries, waiting } => (Dropped, { next: upcoming, inner, live, used, waits, queue: { entries, waiting: drop_waiting(waiting, owner) }, max, counts: { ..counts, stale: counts.stale + 1 } })
					}
				} else {
					# A post that is held was never sent, so nothing is cancelled.
					(Gone, drop_held({ next: upcoming, inner, live, used, waits, queue, max, counts }, owner))
				}
			}
		}
	}

	## A surviving site at `path` takes over the orphans `owners`, in flight or
	## waiting: their results now route to it. Each adoption counts
	## `reparented`, so an orphan whose adopter is disposed in turn counts again
	## when it is adopted again.
	adopt : Life(req, res), List(U32), List(U64) -> Life(req, res)
	adopt = |life, path, owners| match life {
		{ next: upcoming, inner, live, used, waits, queue, max, counts } =>
			if owners.is_empty() {
				{ next: upcoming, inner, live, used, waits, queue, max, counts }
			} else {
				# Loop directly over the dictionary rather than folding through
				# a closure (roc-lang/roc#13624).
				{ entries, first, last, fresh, sent } = waits
				var $table = live
				var $entries = entries
				var $used = used
				var $reparented = 0.U64
				for owner in owners {
					id = sent_id(sent, owner)
					match $table.get(id) {
						Ok(entry) => {
							$table = $table.insert(id, { ..entry, path })
							$reparented = $reparented + 1
						}
						Err(_) => match $entries.get(owner) {
							Ok(entry) => {
								$entries = $entries.insert(owner, { ..entry, path })
								$reparented = $reparented + 1
							}
							Err(_) => {
								{ used: next_used, found } = move_held($used, owner, path)
								$used = next_used
								if found {
									$reparented = $reparented + 1
								}
							}
						}
					}
				}
				{ next: upcoming, inner, live: $table, used: $used, waits: { entries: $entries, first, last, fresh, sent }, queue, max, counts: { ..counts, reparented: counts.reparented + $reparented } }
			}
	}

	## A result or a report arrives for `id`. One whose id is not in flight
	## is counted stale here, before any state is touched. A final result
	## retires its id unless it is one of several that does not
	## end it; a report never retires it. The site that receives it counts
	## it delivered (or stale, when it does not hold the id) with [count].
	arrive : Life(req, res), U64, Arrival -> (Route, Life(req, res))
	arrive = |life, id, arrival| match life {
		{ next: upcoming, inner, live, used, waits, queue, max, counts } =>
			match live.get(id) {
				Err(_) => (Stale, { next: upcoming, inner, live, used, waits, queue, max, counts: { ..counts, stale: counts.stale + 1 } })
				Ok(entry) => match arrival {
					Final({ ends }) => {
						stays = entry.answers != Once and !ends
						answer = Deliver({ path: entry.path, owner: entry.owner, live: stays })
						if stays {
							(answer, { next: upcoming, inner, live, used, waits, queue, max, counts })
						} else {
							(answer, { next: upcoming, inner, live: drop_live(live, id), used: unclaim(used, { answers: entry.answers, exclusive: entry.exclusive }), waits: forget_sent(waits, entry.owner), queue, max, counts })
						}
					}
					Report => (if (entry.progress) Deliver({ path: entry.path, owner: entry.owner, live: True }) else Unasked(entry.path), { next: upcoming, inner, live, used, waits, queue, max, counts })
				}
			}
	}

	## Count an arrival at a site: delivered to a site that holds its id,
	## stale at one that does not (or a reference command that names no live
	## element), and the writes an orphan's reaction made to retired state.
	count : Life(req, res), [Delivered, Stale, Skipped(U64)] -> Life(req, res)
	count = |{ next: upcoming, inner, live, used, waits, queue, max, counts }, what| {
		counted = match what {
			Delivered => { ..counts, delivered: counts.delivered + 1 }
			Stale => { ..counts, stale: counts.stale + 1 }
			Skipped(n) => { ..counts, skipped: counts.skipped + n }
		}
		{ next: upcoming, inner, live, used, waits, queue, max, counts: counted }
	}

	## The drain of one host call, begun after the external turn.
	##
	## The depth needs no field on an entry. The queue only grows at its
	## end, so entries sit in the order they were queued and turns run in
	## non-decreasing depth. Ids are minted in increasing order, refusals
	## from the request space and `Self` from the follow-up space, and only
	## follow-ups are queued. A refused held post also enters the queue under its
	## ticket from the follow-up space, but `flush_turn` calls `send_held` before
	## the turn returns, so every refused ticket minted at depth d falls within
	## depth d's threshold interval. So when the turns of depth d begin, the
	## counters of both spaces are a threshold: the entry run next has depth
	## d if its id is below the threshold of its space, and otherwise was
	## queued by a depth-d turn and opens depth d + 1, whose threshold is the
	## counters at that moment. O(1) per turn.
	drain_start : Life(req, res) -> Drain
	drain_start = |life| { depth: 1, deep: 0, below_next: life.next, below_inner: life.inner, breadth: FxCore.max_breadth(life.max) }

	## The drain's next step: take the head of the queue and decide it. An
	## entry given up is skipped; one that is still waiting leaves the queue
	## and `waiting`, and runs at its depth, unless that depth passes
	## [max_turns] or the turns of depth 2 or more of this call pass the
	## breadth bound. Turns of depth 1 are not counted: the external turn
	## queued them itself, so their number follows what it issued.
	next : Life(req, res), Drain -> Step(req, res)
	next = |{ next: upcoming, inner, live, used, waits, queue, max, counts }, drain| {
		{ entries, waiting } = queue
		match entries.first() {
			Err(_) => Idle({ next: upcoming, inner, live, used, waits, queue: { entries, waiting }, max, counts })
			Ok(q) => {
				if !waiting.contains(q.id) {
					Skipped({ next: upcoming, inner, live, used, waits, queue: { entries: entries.drop_first(1), waiting }, max, counts }, drain)
				} else {
					deeper = if (q.id >= FxCore.inner_base) q.id >= drain.below_inner else q.id >= drain.below_next
					d1 = if (deeper) { ..drain, depth: drain.depth + 1, below_next: upcoming, below_inner: inner } else drain
					if d1.depth > FxCore.max_turns {
						TooDeep(q.path)
					} else if d1.depth > 1 and d1.deep >= d1.breadth {
						TooBroad(q.path)
					} else {
						d2 = if (d1.depth > 1) { ..d1, deep: d1.deep + 1 } else d1
						Run({ entry: q, depth: d2.depth }, { next: upcoming, inner, live, used, waits, queue: { entries: entries.drop_first(1), waiting: drop_waiting(waiting, q.id) }, max, counts }, d2)
					}
				}
			}
		}
	}
}

## Remove an id from the in-flight table via `Dict.update` rather than
## `Dict.remove`, which copies under Boxy (roc-lang/roc#13087).
drop_live : Dict(U64, FxCore.Live), U64 -> Dict(U64, FxCore.Live)
drop_live = |live, id| live.update(id, |_| Err(Missing))

## Remove an id from the waiting follow-up set via `Dict.update`
## (roc-lang/roc#13087).
drop_waiting : Dict(U64, {}), U64 -> Dict(U64, {})
drop_waiting = |waiting, id| waiting.update(id, |_| Err(Missing))

## The request id of what a site knows by `owner`.
request_id : FxCore.Waits(req), U64 -> U64
request_id = |waits, owner| sent_id(waits.sent, owner)

## Every id below the follow-up space is a request's own.
sent_id : Dict(U64, U64), U64 -> U64
sent_id = |sent, owner| if (owner < FxCore.inner_base) owner else sent.get(owner) ?? owner

## A request that its site knows by a ticket is in the table.
sent_as : FxCore.Waits(req), U64, U64 -> FxCore.Waits(req)
sent_as = |{ entries, first, last, fresh, sent }, ticket, id| { entries, first, last, fresh, sent: sent.insert(ticket, id) }

## A request that waited has left the table.
forget_sent : FxCore.Waits(req), U64 -> FxCore.Waits(req)
forget_sent = |waits, owner| if owner < FxCore.inner_base {
	waits
} else match waits {
	{ entries, first, last, fresh, sent } => { entries, first, last, fresh, sent: sent.update(owner, |_| Err(Missing)) }
}

## Refuse a request that its site knows by `ticket`, or by the next id for 0. It uses
## up that id either way, so each is issued or refused.
refuse_as : FxCore.Life(req, res), U64, List(U32), res -> (U64, FxCore.Life(req, res))
refuse_as = |{ next: upcoming, inner, live, used, waits, queue, max, counts }, ticket, path, res| {
	id = if (ticket == 0) upcoming else ticket
	(id, { next: upcoming + 1, inner, live, used, waits, queue: FxCore.follow_up(queue, { id, path, res }), max, counts: { ..counts, refused: counts.refused + 1 } })
}

## Change what the turn knows of its posts. A turn that then knows nothing holds
## no box.
with_posting : FxCore.Life(req, res), (FxCore.Posts(req) -> FxCore.Posts(req)) -> FxCore.Life(req, res)
with_posting = |{ next, inner, live, used: { subs, keys, crowded, posts }, waits, queue, max, counts }, change| {
	after = change(
		match posts {
			Quiet => { sent: NoSent, order: [], taken: [], held: [] }
			Posting(boxed) => Box.unbox(boxed)
		},
	)
	quiet = match after.sent {
		NoSent => after.order.is_empty() and after.taken.is_empty()
		_ => False
	}
	{ next, inner, live, used: { subs, keys, crowded, posts: if (quiet) Quiet else Posting(Box.box(after)) }, waits, queue, max, counts }
}

## The posts of a turn in the order in which they were made. `order` is empty when
## that is the order in which they were taken. Those of one outbox are taken in
## their order, so each run of `order` takes the next of its outbox.
in_order : List({ outbox : U64, count : U64 }), List(FxCore.Taken) -> List(FxCore.Taken)
in_order = |order, taken| if order.is_empty() {
	taken
} else {
	# For each post the next of the same outbox, and the first of each outbox.
	var $after = List.repeat(taken.len(), taken.len())
	var $first = Dict.empty()
	var $at = taken.len()
	while $at > 0 {
		$at = $at - 1
		outbox = taken.get($at).map_ok(|post| post.outbox) ?? 0
		$after = $after.set($at, $first.get(outbox) ?? taken.len()) ?? crash "internal: FxCore.in_order: post"
		$first = $first.insert(outbox, $at)
	}
	var $out = List.with_capacity(taken.len())
	for { outbox, count } in order {
		var $left = count
		var $next = $first.get(outbox) ?? taken.len()
		while $left > 0 and $next < taken.len() {
			$out = $out.append(taken.get($next) ?? crash "internal: FxCore.in_order: post")
			$next = $after.get($next) ?? taken.len()
			$left = $left - 1
		}
		$first = $first.insert(outbox, $next)
	}
	if $out.len() != taken.len() {
		crash "internal: FxCore.in_order: ${taken.len().to_str()} posts were sent, and the turn's writes name ${$out.len().to_str()}"
	}
	$out
}

## A held request that its site gave up isn't sent, and counts as skipped.
drop_held : FxCore.Life(req, res), U64 -> FxCore.Life(req, res)
drop_held = |life, ticket| match held_at(life.used.posts, ticket) {
	Err(Missing) => life
	Ok(at) => FxCore.count(with_posting(life, |{ sent, order, taken, held }| { sent, order, taken, held: held.set(at, { ticket, path: [], req: Gone }) ?? crash "internal: FxCore.drop_held: request" }), Skipped(1))
}

## The answer of a held request goes to `path`.
move_held : FxCore.Used(req), U64, List(U32) -> { used : FxCore.Used(req), found : Bool }
move_held = |{ subs, keys, crowded, posts }, ticket, path| match (held_at(posts, ticket), posts) {
	(Ok(at), Posting(boxed)) => {
		{ sent, order, taken, held } = Box.unbox(boxed)
		{ req, .. } = held.get(at) ?? crash "internal: FxCore.move_held: request"
		{ used: { subs, keys, crowded, posts: Posting(Box.box({ sent, order, taken, held: held.set(at, { ticket, path, req }) ?? crash "internal: FxCore.move_held: request" })) }, found: True }
	}
	_ => { used: { subs, keys, crowded, posts }, found: False }
}

is_held : FxCore.Posting(req), U64 -> Bool
is_held = |posts, ticket| held_at(posts, ticket) != Err(Missing)

## Where a request is held. The tickets only grow, so it halves the list.
held_at : FxCore.Posting(req), U64 -> Try(U64, [Missing])
held_at = |posts, ticket| match posts {
	Quiet => Err(Missing)
	Posting(boxed) => {
		held = Box.unbox(boxed).held
		var $low = 0
		var $high = held.len()
		while $low < $high {
			mid = ($low + $high) // 2
			if (held.get(mid).map_ok(|entry| entry.ticket) ?? 0) < ticket {
				$low = mid + 1
			} else {
				$high = mid
			}
		}
		match held.get($low) {
			Ok({ ticket: found, req: Asked(_), .. }) if found == ticket => Ok($low)
			_ => Err(Missing)
		}
	}
}

## A request holds a slot of its kind and its exclusive key.
claim : FxCore.Used(req), { answers : FxCore.Answers, exclusive : U64 } -> FxCore.Used(req)
claim = |{ subs, keys, crowded, posts }, { answers, exclusive }| {
	subs: if (answers == Endless) subs + 1 else subs,
	keys: if (exclusive == 0) keys else keys.insert(exclusive, {}),
	crowded,
	posts,
}

unclaim : FxCore.Used(req), { answers : FxCore.Answers, exclusive : U64 } -> FxCore.Used(req)
unclaim = |{ subs, keys, crowded, posts }, { answers, exclusive }| {
	subs: if (answers == Endless) subs - 1 else subs,
	keys: if (exclusive == 0) keys else keys.update(exclusive, |_| Err(Missing)),
	crowded,
	posts,
}

## Add a request behind all that wait.
join_waits : FxCore.Waits(req), U64, { path : List(U32), answers : FxCore.Answers, progress : Bool, exclusive : U64, held : req } -> FxCore.Waits(req)
join_waits = |{ entries, first, last, fresh, sent }, ticket, { path, answers, progress, exclusive, held }| {
	linked = if (last == 0) entries else relinked(entries, last, |{ before, .. }| { before, after: ticket })
	{
		entries: linked.insert(ticket, { path, answers, progress, exclusive, held: Here(held), before: last, after: 0 }),
		first: if (first == 0) ticket else first,
		last: ticket,
		fresh: if (fresh == 0) ticket else fresh,
		sent,
	}
}

## Take a request out, wherever it is, and join the ones beside it.
leave_waits : FxCore.Waits(req), U64 -> (FxCore.Waiting(req), FxCore.Waits(req))
leave_waits = |{ entries, first, last, fresh, sent }, ticket| {
	entry = entries.get(ticket) ?? crash "internal: FxCore.leave_waits: ticket"
	{ before: previous, after: following, .. } = entry
	var $entries = entries.update(ticket, |_| Err(Missing))
	if previous != 0 {
		$entries = relinked($entries, previous, |{ before, .. }| { before, after: following })
	}
	if following != 0 {
		$entries = relinked($entries, following, |{ after, .. }| { before: previous, after })
	}
	(
		entry,
		{
			entries: $entries,
			first: if (first == ticket) following else first,
			last: if (last == ticket) previous else last,
			fresh: if (fresh == ticket) following else fresh,
			sent,
		},
	)
}

relinked : Dict(U64, FxCore.Waiting(req)), U64, ({ before : U64, after : U64 } -> { before : U64, after : U64 }) -> Dict(U64, FxCore.Waiting(req))
relinked = |entries, ticket, links| {
	{ path, answers, progress, exclusive, held, before, after } = entries.get(ticket) ?? crash "internal: FxCore.relinked: ticket"
	linked = links({ before, after })
	entries.insert(ticket, { path, answers, progress, exclusive, held, before: linked.before, after: linked.after })
}

## Held posts are taken in the order in which they were made, whichever outbox was
## reached first, and the place of one that was given up is empty.
expect {
	life = FxCore.order_posts(FxCore.empty({}), [{ outbox: 7, count: 1 }, { outbox: 3, count: 1 }, { outbox: 7, count: 2 }])
	post = |held, outbox, asks| FxCore.hold(held, { outbox, path: [0], reqs: asks.join(), counts: asks.map(List.len), sent: False })
	all = post(post(life, 3, [["b"]]), 7, [["a", "a2"], ["gone"], ["c"]])
	gone = FxCore.inner_base + 3
	(_, left) = FxCore.give_up(all, gone)
	(sent, after) = FxCore.take_held(left)
	reqs = sent.map(
		|asked| match asked.req {
			Asked(text) => text
			Gone => "gone"
		},
	)
	(FxCore.outstanding(all, gone), FxCore.outstanding(left, gone), reqs, FxCore.has_posts(after.used.posts)) == (True, False, ["a", "a2", "b", "gone", "c"], False)
}

## The cap decides admission: below it a request takes a slot and its id,
## at it the id is taken with no slot and the refusal queued.
expect {
	life = { ..FxCore.empty({}), max: 1 }
	(first, l1) = FxCore.admit(life, { ticket: 0, path: [0], answers: Once, progress: False, exclusive: 0, wait: No, local: None, busy: "busy", full: "refused" })
	(second, l2) = FxCore.admit(l1, { ticket: 0, path: [1], answers: Once, progress: False, exclusive: 0, wait: No, local: None, busy: "busy", full: "refused" })
	first == Admitted(1) and second == Refused(2) and FxCore.live_ids(l2) == [1] and l2.queue.entries.map(|q| q.id) == [2] and l2.counts.issued == 1 and l2.counts.refused == 1 and l2.next == 3
}

## Giving up finds a request in flight, then a queued follow-up, then
## nothing; each is counted once.
expect {
	life = { ..FxCore.empty({}), max: 1 }
	(_, l1) = FxCore.admit(life, { ticket: 0, path: [0], answers: Once, progress: False, exclusive: 0, wait: No, local: None, busy: "busy", full: "refused" })
	(_, l2) = FxCore.admit(l1, { ticket: 0, path: [0], answers: Once, progress: False, exclusive: 0, wait: No, local: None, busy: "busy", full: "refused" })
	(a, l3) = FxCore.give_up(l2, 1)
	(b, l4) = FxCore.give_up(l3, 2)
	(c, l5) = FxCore.give_up(l4, 1)
	(a, b, c) == (Cancelled(1), Dropped, Gone) and l5.live.len() == 0 and l5.queue.waiting.len() == 0 and l5.counts.cancelled == 1 and l5.counts.stale == 1
}

## A subscription's message keeps its id; a message that ends it, or a
## one-shot result, retires it; a later result is stale.
expect {
	(_, l1) = FxCore.admit(FxCore.empty({}), { ticket: 0, path: [3], answers: Endless, progress: False, exclusive: 0, wait: No, local: None, busy: "busy", full: "refused" })
	(r1, l2) = FxCore.arrive(l1, 1, Final({ ends: False }))
	(r2, l3) = FxCore.arrive(l2, 1, Final({ ends: True }))
	(r3, l4) = FxCore.arrive(l3, 1, Final({ ends: False }))
	r1 == Deliver({ path: [3], owner: 1, live: True }) and r2 == Deliver({ path: [3], owner: 1, live: False }) and r3 == Stale and l4.live.len() == 0 and l4.counts.stale == 1
}

## A follow-up queued while a follow-up of depth d runs has depth d + 1;
## a given-up entry is skipped without a turn.
expect {
	(a, l1) = FxCore.follow(FxCore.empty({}), 0, [0], "now")
	(b, l2) = FxCore.follow(l1, 0, [0], "now")
	(_, l3) = FxCore.give_up(l2, b)
	d0 = FxCore.drain_start(l3)
	match FxCore.next(l3, d0) {
		Run({ entry, depth }, l4, d1) => {
			(_, l5) = FxCore.follow(l4, 0, [0], "now")
			match FxCore.next(l5, d1) {
				Skipped(l6, d2) => match FxCore.next(l6, d2) {
					Run({ depth: deeper, .. }, l7, d3) => entry.id == a and depth == 1 and deeper == 2 and (
						match FxCore.next(l7, d3) {
							Idle(_) => True
							_ => False
						}
					)
					_ => False
				}
				_ => False
			}
		}
		_ => False
	}
}

## What the tests below admit: a post, a request that can't wait, or a
## subscription. Its path is `[at]`, and it is what is held.
asked_for : [Post, PartsPost, Ask, Sub], U32, U64 -> { ticket : U64, path : List(U32), answers : FxCore.Answers, progress : Bool, exclusive : U64, wait : [No, Hold(U32)], local : [None, Refuse(Str)], busy : Str, full : Str }
asked_for = |kind, at, exclusive| {
	ticket: 0,
	path: [at],
	answers: match kind {
		Sub => Endless
		PartsPost => Parts
		_ => Once
	},
	progress: False,
	exclusive,
	wait: if (kind == Post or kind == PartsPost) Hold(at) else No,
	local: None,
	busy: "busy",
	full: "full",
}

admit_all : FxCore.Life(U32, Str), List(([Post, PartsPost, Ask, Sub], U32)) -> (List(FxCore.Admission), FxCore.Life(U32, Str))
admit_all = |life, asks| {
	var $life = life
	var $answers = []
	for (kind, at) in asks {
		(answer, next) = FxCore.admit($life, asked_for(kind, at, 0))
		$answers = $answers.append(answer)
		$life = next
	}
	($answers, $life)
}

## Everything that the end of a turn does, in order: `sent` has the paths, and
## `told` those that the host hears of as waiting.
serve_all : FxCore.Life(U32, Str) -> ({ sent : List(U32), told : List(U32) }, FxCore.Life(U32, Str))
serve_all = |life| {
	var $life = life
	var $sent = []
	var $told = []
	var $more = True
	while $more {
		(served, next) = FxCore.serve($life, |req| req)
		$life = next
		match served {
			Send({ id, .. }) => {
				$sent = $sent.append((next.live.get(id).map_ok(|entry| entry.path) ?? []).first() ?? 0)
			}
			Tell({ held, .. }) => {
				$told = $told.append(held)
			}
			Served => {
				$more = False
			}
		}
	}
	({ sent: $sent, told: $told }, $life)
}

## The two laws of the counters. `sent` is the number of requests that were
## sent after they waited, which no counter has.
lawful : FxCore.Life(req, res), U64 -> Bool
lawful = |life, sent| life.next == life.counts.issued + life.counts.refused + 1 and life.counts.waited == life.waits.entries.len() + life.counts.dropped + sent

slots : U64 -> FxCore.Life(U32, Str)
slots = |max| { ..FxCore.empty({}), max }

## Posts wait when no slot is free and are sent in the order they came, one
## for each slot that an answer frees. A request that can't wait is refused
## while one waits, and the host hears once of each that waits.
expect {
	(answers, l1) = admit_all(slots(2), [(Post, 1), (Post, 2), (Post, 3), (Post, 4), (Ask, 5), (Post, 6)])
	(first, l2) = serve_all(l1)
	(_, l3) = FxCore.arrive(l2, 2, Final({ ends: False }))
	(late, l4) = admit_all(l3, [(Post, 7), (Ask, 8)])
	(second, l5) = serve_all(l4)
	(_, l6) = FxCore.arrive(l5, 1, Final({ ends: False }))
	(third, l7) = serve_all(l6)
	base = FxCore.inner_base
	answers == [Admitted(1), Admitted(2), Waits(base), Waits(base + 1), Refused(3), Waits(base + 2)] and
		first == { sent: [], told: [3, 4, 6] } and
			late == [Waits(base + 3), Refused(4)] and
				second == { sent: [3], told: [7] } and
					third == { sent: [4], told: [] } and
						FxCore.waiting_tickets(l7) == [base + 2, base + 3] and
							lawful(l7, 2)
}

## One that a slot is free for by the end of its turn is sent, and the host
## never hears that it waited. Its answer reaches its site under the ticket.
expect {
	(_, l1) = admit_all(slots(1), [(Post, 1), (Post, 2)])
	(_, l2) = FxCore.give_up(l1, 1)
	(served, l3) = serve_all(l2)
	(route, l4) = FxCore.arrive(l3, 2, Final({ ends: False }))
	served == { sent: [2], told: [] } and
		route == Deliver({ path: [2], owner: FxCore.inner_base, live: False }) and
			l4.waits.sent.is_empty() and
				lawful(l4, 1)
}

## Those that wait can be dropped at the front, in the middle and at the end.
## The others keep their order.
expect {
	(_, l0) = admit_all(slots(1), [(Ask, 0), (Post, 1), (Post, 2), (Post, 3)])
	(_, told) = serve_all(l0)
	(_, l1) = admit_all(told, [(Post, 4), (Post, 5)])
	base = FxCore.inner_base
	dropped = [base + 1, base, base + 3].fold(
		{ life: l1, gave: [] },
		|{ life, gave }, ticket| {
			(answer, rest) = FxCore.give_up(life, ticket)
			{ life: rest, gave: gave.append(answer) }
		},
	)
	(_, freed) = FxCore.arrive(dropped.life, 1, Final({ ends: False }))
	(served, l2) = serve_all(freed)
	(gone, _) = FxCore.give_up(l2, base)
	dropped.gave == [Withdrawn({ with_host: True }), Withdrawn({ with_host: True }), Withdrawn({ with_host: False })] and
		FxCore.waiting_tickets(dropped.life) == [base + 2, base + 4] and
			served == { sent: [3], told: [5] } and
				gone == Gone and
					l2.counts.cancelled == 0 and
						lawful(l2, 1)
}

## A waiting request that a surviving site takes over is answered there, and
## one that was sent is cancelled by its request id.
expect {
	(_, l1) = admit_all(slots(1), [(Ask, 0), (Post, 1), (Post, 2)])
	base = FxCore.inner_base
	l2 = FxCore.adopt(l1, [9], [base, base + 1])
	(_, l3) = FxCore.arrive(l2, 1, Final({ ends: False }))
	(_, l4) = serve_all(l3)
	kept = FxCore.outstanding(l4, base) and FxCore.outstanding(l4, base + 1)
	l5 = FxCore.adopt(l4, [8], [base])
	path = l5.live.get(2).map_ok(|entry| entry.path)
	(gave, l6) = FxCore.give_up(l5, base)
	(served, _) = serve_all(l6)
	kept and path == Ok([8]) and gave == Cancelled(2) and served.sent == [9] and l5.counts.reparented == 3 and !FxCore.outstanding(l6, base)
}

## An exclusive key is held from the moment a request waits until its answer.
expect {
	(_, l1) = admit_all(slots(1), [(Ask, 0)])
	(first, l2) = FxCore.admit(l1, asked_for(Post, 1, 7))
	(second, l3) = FxCore.admit(l2, asked_for(Post, 2, 7))
	(_, l4) = FxCore.arrive(l3, 1, Final({ ends: False }))
	(_, l5) = serve_all(l4)
	(third, l6) = FxCore.admit(l5, asked_for(Post, 3, 7))
	(_, l7) = FxCore.arrive(l6, 3, Final({ ends: False }))
	(fourth, l8) = FxCore.admit(l7, asked_for(Post, 4, 7))
	(_, l9) = FxCore.give_up(l8, 5)
	first == Waits(FxCore.inner_base) and second == Refused(2) and third == Refused(4) and fourth == Admitted(5) and l9.used.keys.is_empty()
}

## Subscriptions have slots of their own. A full set leaves every other slot
## to posts, and one that ends or is cancelled frees none. The first over the
## limit is reported.
expect {
	(answers, l1) = admit_all(slots(2), [(Sub, 1), (Sub, 2), (Sub, 3), (Sub, 4), (Post, 5), (Post, 6), (Post, 7)])
	(_, l2) = FxCore.arrive(l1, 1, Final({ ends: True }))
	(_, l3) = FxCore.give_up(l2, 2)
	(served, l4) = serve_all(l3)
	(again, _) = admit_all(l4, [(Sub, 8), (Sub, 9), (Sub, 10)])
	answers == [Admitted(1), Admitted(2), Crowded(3), Refused(4), Admitted(5), Admitted(6), Waits(FxCore.inner_base)] and
		served == { sent: [], told: [7] } and
			again == [Admitted(7), Admitted(8), Refused(9)] and
				l4.used.subs == 0
}

## A request that is answered in parts has a slot like any other: a post of one
## waits, and it keeps the slot that it is sent with until the part that ends it.
expect {
	(answers, l1) = admit_all(slots(1), [(PartsPost, 1), (PartsPost, 2), (PartsPost, 3)])
	(first, l2) = FxCore.arrive(l1, 1, Final({ ends: False }))
	(held, l3) = serve_all(l2)
	(_, l4) = FxCore.arrive(l3, 1, Final({ ends: True }))
	(served, l5) = serve_all(l4)
	(part, l6) = FxCore.arrive(l5, 2, Final({ ends: False }))
	second = FxCore.inner_base
	answers == [Admitted(1), Waits(second), Waits(second + 1)] and
		first == Deliver({ path: [1], owner: 1, live: True }) and
			held.sent == [] and
				served.sent.len() == 1 and
					part == Deliver({ path: [2], owner: second, live: True }) and
						(l6.used.subs, l6.live.len(), l6.waits.entries.len()) == (0, 1, 1)
}

## Without a single slot nothing could ever be sent, so nothing waits.
expect admit_all(slots(0), [(Post, 1)]).0 == [Refused(1)]

## No more may wait at the bound, and nothing is dropped to make room.
expect {
	(_, l1) = admit_all(slots(1), [(Ask, 0), (Post, 1)])
	entry = l1.waits.entries.get(FxCore.inner_base) ?? crash "internal: FxCore: the post waits"
	entries = (0.U64).until(FxCore.max_waiting).fold(Dict.empty(), |held, at| held.insert(at, entry))
	full = { ..l1, waits: { ..l1.waits, entries } }
	(answer, after) = FxCore.admit(full, asked_for(Post, 2, 0))
	answer == TooMany and after.counts == full.counts
}

## Every short order of posting, asking, answering, giving up and ending a
## turn keeps both laws, and what is sent is what was posted, in order,
## without what was given up.
expect {
	var $holds = True
	for word in (0.U64).until(4096) {
		var $life = slots(1)
		var $rest = word
		var $at = 1.U32
		var $posted = []
		var $sent = []
		for _ in (0.U64).until(6) {
			step = $rest % 4
			$rest = $rest // 4
			if step == 0 {
				(answer, next) = FxCore.admit($life, asked_for(Post, $at, 0))
				$life = next
				if answer == Waits(FxCore.inner_base + next.counts.waited - 1) {
					$posted = $posted.append($at)
				}
				$at = $at + 1
			} else if step == 1 {
				id = FxCore.live_ids($life).first() ?? 0
				(_, next) = FxCore.arrive($life, id, Final({ ends: False }))
				$life = next
			} else if step == 2 {
				tickets = FxCore.waiting_tickets($life)
				ticket = tickets.last() ?? 0
				gone = $life.waits.entries.get(ticket).map_ok(|entry| entry.path) ?? []
				(_, next) = FxCore.give_up($life, ticket)
				$life = next
				$posted = $posted.drop_if(|at| gone == [at])
			} else {
				(served, next) = serve_all($life)
				$life = next
				$sent = $sent.concat(served.sent)
			}
			$holds = $holds and lawful($life, $sent.len())
		}
		$holds = $holds and $sent == $posted.take_first($sent.len()) and $posted.len() == $sent.len() + $life.waits.entries.len()
	}
	$holds
}

## A site that asks again at each refusal is one chain, also when requests
## wait and take tickets among the follow-ups: it ends at depth 64.
expect {
	(_, l0) = admit_all(slots(1), [(Post, 0), (Post, 1), (Ask, 2)])
	var $life = l0
	var $drain = FxCore.drain_start(l0)
	var $deepest = 0.U64
	var $ended = False
	while !$ended {
		match FxCore.next($life, $drain) {
			Run({ depth, .. }, next, drain) => {
				(_, again) = admit_all(next, [(Post, 3), (Ask, 2), (Post, 4)])
				$life = again
				$drain = drain
				$deepest = depth
			}
			_ => {
				$ended = True
			}
		}
	}
	$deepest == FxCore.max_turns
}

## The last id can be given, and none after it.
expect {
	last : FxCore.Life({}, {})
	last = { ..FxCore.empty({}), next: FxCore.last_request }
	(id, spent) = FxCore.refuse(last, [], {})
	id == 9007199254740991 and FxCore.has_request(last.next) and !FxCore.has_request(spent.next)
}

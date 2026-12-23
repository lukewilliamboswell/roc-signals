import star.Fuzz
import star.Star
import engine.Core
import engine.Engine
import engine.EngineHost

## What a gathered question holds must be what a plain model says that it
## holds, whatever the order of the answers (engine/design.md, "A gathered
## question"). The model keeps the state of each job and looks at all of them
## to say what the whole answer is. The engine counts the jobs at work.
##
## Each walk asks many questions at once with `Engine.gather`, or with
## `EngineHost.gather_with` over states of the platform's own. Answers arrive
## in any order, alone or several in a turn. Some fail, some are of a question
## that was replaced, and the first questions past the cap are refused. A new
## list can come at any time, also a shorter or an empty one, and the page can
## close the question and open it again.
## A walk ends with a question that is open and answered (`End`).
## Only `gather_with` asks for frames that are not the last. One can settle its
## job before the answer comes.
Step : [Answers(List({ pick : U8, value : U8 })), Frame({ pick : U8, value : U8 }), Late(U8), Replace, Toggle, End]

Case : { size : U64, cap : U64, custom : Bool, steps : List(Step) }

Room := [Room]

store = Engine.store(Room.Room, { round: Engine.cell(0.U64), open: Engine.cell(Bool.True) }.Engine.Cells)

cells : { round : Engine.Cell(_, U64), open : Engine.Cell(_, Bool) }
cells = store.cells()

Why : [Refused, Broken(U64)]

ask : U64 -> Engine.Ask(U64, Why)
ask = |_| EngineHost.service_ask(
	{
		kind: 1000,
		payload: [],
		handles: [],
		policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShotWithProgress, exclusive: 0 },
		local_refusal: None,
	},
	outcome_of,
)

outcome_of = |outcome| match outcome {
	Answered({ tag: 2, payload: [n], handles: [] }) => Ok(n.to_u64())
	Answered({ tag: 3, payload: [n], handles: [] }) => Err(Broken(n.to_u64()))
	Refused => Err(Refused)
	_ => crash "gathered-answers: an answer of another request"
}

Asker := [Live].{
	request : Asker, U64 -> Engine.Request
	request = |_, _| EngineHost.service_request({
		kind: 1000,
		payload: [],
		handles: [],
		policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShotWithProgress, exclusive: 0 },
		local_refusal: None,
	})

	result : Asker, Engine.Result -> Try(U64, Why)
	result = |_, raw| outcome_of(EngineHost.service_outcome(raw) ?? crash "gathered-answers: a result of another service")
}

## The questions of a round: all of them, then half as many, then none.
inputs_of : U64, U64 -> List(U64)
inputs_of = |size, round| {
	count = match round % 3 {
		0 => size
		1 => size // 2
		_ => 0
	}
	(0.U64).until(count).map(|at| round * 1000 + at).collect()
}

## A state of the platform's own counts the frames that a job sent.
Job : { frames : U64, state : [Working, Answered(U64), Failed(Why)] }

## What a frame makes of its job: nothing, a settled job or one more frame.
framed : Job, U8 -> Job
framed = |job, value| match value % 8 {
	0 => job
	1 => { frames: job.frames + 1, state: Answered(value.to_u64()) }
	_ => { ..job, frames: job.frames + 1 }
}

page : Case -> Engine.Elem(_)
page = |{ size, custom, .. }| {
	inputs = cells.round.signal().map(|round| inputs_of(size, round))
	question = || if custom {
		EngineHost.gather_with(
			Asker.Live,
			{
				pending: |_| { frames: 0.U64, state: Working },
				update: |job, _, { payload, .. }| framed(job, payload.first() ?? 0),
				resolve: |job, _, result| {
					..job,
					state: match result {
						Ok(value) => Answered(value)
						Err(why) => Failed(why)
					},
				},
				settled: |job| job.state,
			},
			inputs,
			|held| Engine.text_s(held.map(|{ all, jobs, working }| show({ request: all.request, answer: all.answer, jobs, working }))),
		)
	} else {
		Engine.gather(
			ask,
			inputs,
			|held| Engine.text_s(held.map(|{ all, jobs, working }| show({ request: all.request, answer: all.answer, jobs: jobs.map(|state| { frames: 0, state }), working }))),
		)
	}
	Engine.element("main", [], [Engine.element("button", [Engine.on("click", Engine.handle(|_| [cells.round.update(|round| round + 1)]))], []), Engine.element("button", [Engine.on("click", Engine.handle(|_| [cells.open.update(|open| !open)]))], []), Engine.when(cells.open.signal(), question, || Engine.text("closed"))])
}

## What the page shows, and what the model holds.
Held : { request : [Idle, Pending], answer : [Unanswered, Answered(List(U64)), Failed(Why)], jobs : List(Job), working : U64 }

show : Held -> Str
show = |held| Str.inspect(held)

## `live` has the request of each job at work, with its position.
Model : { held : Held, live : List((U32, U64)) }

working_in : List(Job) -> U64
working_in = |jobs| jobs.count_if(|{ state, .. }| state == Working)

## The model looks at every job, each time.
settled : Held -> Held
settled = |held| {
	working = working_in(held.jobs)
	if working > 0 {
		return { ..held, working }
	}
	answer = held.jobs.fold(
		Answered([]),
		|all, { state, .. }| match (all, state) {
			(Answered(values), Answered(value)) => Answered(values.append(value))
			(Answered(_), Failed(why)) => Failed(why)
			_ => all
		},
	)
	{ ..held, request: Idle, answer, working }
}

asked : Held, U64, U64, List(U32) -> Model
asked = |held, count, cap, ids| {
	jobs = List.repeat({}, count).map_with_index(|_, at| { frames: 0, state: if (at < cap) Working else Failed(Refused) })
	{ held: settled({ ..held, request: Pending, jobs }), live: ids.map_with_index(|id, at| (id, at)) }
}

answered : Model, U32, Job -> Model
answered = |{ held, live }, id, job| match live.find_first(|(known, _)| known == id) {
	Ok((_, at)) => { held: settled({ ..held, jobs: held.jobs.set(at, job) ?? [] }), live: live.drop_if(|(known, _)| known == id) }
	Err(_) => { held, live }
}

job_of : Model, U32 -> Job
job_of = |{ held, live }, id| {
	(_, at) = live.find_first(|(known, _)| known == id) ?? (0, 0)
	held.jobs.get(at) ?? { frames: 0, state: Working }
}

## A value of 252 or more is a failure.
state_of : U8 -> [Working, Answered(U64), Failed(Why)]
state_of = |value| if (value < 252) Answered(value.to_u64()) else Failed(Broken(value.to_u64()))

record : U8 -> List(U8)
record = |value| [32, 1, if (value < 252) 2 else 3, 0, 0, 0, 0, 0, 1, 0, 0, 0, value]

frame : U8 -> List(U8)
frame = |value| [32, 0, 9, 0, 0, 0, 0, 0, 1, 0, 0, 0, value]

text_of = |held| Core.probe_tree(held).fold(
	"",
	|text, fact| match fact {
		HoleHeld({ last, .. }) => last
		_ => text
	},
)

Tally : { whole : U64, failed : U64, replaced : U64, shared : U64, frames : U64, early : U64, closed : U64 }

no_tally : Tally
no_tally = { whole: 0, failed: 0, replaced: 0, shared: 0, frames: 0, early: 0, closed: 0 }

## What some walks must do, by name.
goals : Tally -> List({ name : Str, reached : Bool })
goals = |tally| [
	{ name: "a whole answer", reached: tally.whole > 0 },
	{ name: "a question that failed", reached: tally.failed > 0 },
	{ name: "a question replaced while jobs work", reached: tally.replaced > 0 },
	{ name: "answers that shared a turn", reached: tally.shared > 0 },
	{ name: "a frame that a job kept", reached: tally.frames > 0 },
	{ name: "a frame that settled its job", reached: tally.early > 0 },
	{ name: "a question closed while jobs work", reached: tally.closed > 0 },
]

node : U32
node = 4294967295

## One step towards a question that has jobs and all their answers.
ending : Bool, Held, List(U32) -> Step
ending = |open, held, live| if !open {
	Toggle
} else if held.jobs.is_empty() {
	Replace
} else if live.is_empty() {
	End
} else {
	Answers([{ pick: 0, value: 1 }])
}

## Where the engine and the model part, or what they did.
compare : Case -> Try(Tally, Str)
compare = |case| {
	{ size, cap, custom, steps } = case
	driver = EngineHost.driver(Engine.program_store({ max_inflight: cap }, || store, || page(case)))
	(first, _, _) = (driver.init)([])
	none = { request: Idle, answer: Unanswered, jobs: [], working: 0 }
	var $app = first
	var $model = asked(none, size, cap, Core.fx_live(first))
	var $round = 0.U64
	var $open = Bool.True
	var $gone = []
	var $tally = no_tally
	for step in [Late(0)].concat(steps) {
		live = Core.fx_live($app)
		id_at = |pick| live.get(pick.to_u64() % live.len().max(1)) ?? 0
		match if (step == End) ending($open, $model.held, live) else step {
			Replace => {
				$tally = if ($open and $model.held.working > 0) { ..$tally, replaced: $tally.replaced + 1 } else $tally
				$round = $round + 1
				$gone = live
				(next, _, _) = (driver.event)($app, [], [], 2, 0, [])
				$app = next
				if $open {
					$model = asked($model.held, inputs_of(size, $round).len(), cap, Core.fx_live(next))
				}
			}
			Toggle => {
				$tally = if ($open and $model.held.working > 0) { ..$tally, closed: $tally.closed + 1 } else $tally
				$open = !$open
				$gone = if (live.is_empty()) $gone else live
				(next, _, _) = (driver.event)($app, [], [], 3, 1, [])
				$app = next
				$model = if ($open) asked(none, inputs_of(size, $round).len(), cap, Core.fx_live(next)) else { held: none, live: [] }
			}
			Late(pick) => {
				id = $gone.get(pick.to_u64() % $gone.len().max(1)) ?? 4_000_000
				(next, _, _) = (driver.handles)($app, [], [], node, id, record(1), [])
				$app = next
			}
			Frame({ pick, value }) if custom and !live.is_empty() => {
				id = id_at(pick)
				(next, _, _) = (driver.handles)($app, [], [], node, id, frame(value), [])
				$app = next
				was = job_of($model, id)
				job = framed(was, value)
				$tally = { ..$tally, frames: $tally.frames + (if (job != was) 1 else 0), early: $tally.early + (if (was.state == Working and job.state != Working) 1 else 0) }
				at = ($model.live.find_first(|(known, _)| known == id) ?? (0, 0)).1
				jobs = $model.held.jobs.set(at, job) ?? []
				$model = { ..$model, held: { ..$model.held, jobs, working: working_in(jobs) } }
			}
			Answers(answers) if !live.is_empty() => {
				chosen = answers.map(|{ pick, value }| (id_at(pick), value))
				collected = chosen.fold($app, |taken, (id, value)| (driver.collect)(taken, id, record(value), []))
				(next, _, _) = (driver.settle)(collected, [], [])
				$app = next
				$model = chosen.fold($model, |model, (id, value)| answered(model, id, { ..job_of(model, id), state: state_of(value) }))
				$tally = { ..$tally, shared: $tally.shared + (if (chosen.len() > 1) 1 else 0) }
			}
			_ => {}
		}
		$tally = match $model.held.answer {
			Answered([_, ..]) => { ..$tally, whole: $tally.whole + 1 }
			Failed(_) => { ..$tally, failed: $tally.failed + 1 }
			_ => $tally
		}
		(want, had) = (if ($open) show($model.held) else "", text_of($app))
		if want != had {
			return Err("after ${Str.inspect(step)} at ${size.to_str()} with room for ${cap.to_str()}: the model holds ${want} and the page ${had}")
		}
		match (driver.settled)($app) {
			Ok(_) => {}
			Err(left) => {
				return Err("not settled: ${left.note}")
			}
		}
	}
	Ok($tally)
}

## The bytes of a walk. `seed` stands for as many more as answer every job.
Input : { size : U8, room : U8, custom : Bool, seed : U64, events : List(U8) }

case_of : Input -> Case
case_of = |{ size: byte, room, custom, seed, events }| {
	size = [8, 32, 128, 1].get((byte % 4).to_u64()) ?? 8
	cap = if (room % 4 == 0) (size - size // 4).max(1) else size
	{ size, cap, custom, steps: decode(events.concat(seeded(seed, (6 * size).max(48)))).concat(List.repeat(End, size + 2)) }
}

decode : List(U8) -> List(Step)
decode = |bytes| {
	var $left = bytes
	var $steps = []
	while !$left.is_empty() {
		first = $left.get(0) ?? 0
		second = $left.get(1) ?? 0
		third = $left.get(2) ?? 0
		(step, used) = if first % 64 == 0 {
			(Replace, 1)
		} else if first % 64 == 32 {
			(Toggle, 1)
		} else if first % 16 == 1 {
			(Late(second), 2)
		} else if first % 16 < 5 {
			(Frame({ pick: second, value: third }), 3)
		} else {
			size = ((first % 16) // 5).to_u64()
			(Answers(List.repeat({}, size).map_with_index(|_, at| { pick: $left.get(1 + 2 * at) ?? 0, value: $left.get(2 + 2 * at) ?? 0 })), 1 + 2 * size)
		}
		$steps = $steps.append(step)
		$left = $left.drop_first(used)
	}
	$steps
}

seeded : U64, U64 -> List(U8)
seeded = |seed, count| {
	var $state = seed.times_wrap(2654435761).plus_wrap(12345)
	var $bytes = []
	while $bytes.len() < count {
		$state = $state.times_wrap(6364136223846793005).plus_wrap(1442695040888963407)
		$bytes = $bytes.append($state.shr_zf_wrap(33).to_u8_wrap())
	}
	$bytes
}

test! : Input => Fuzz.Outcome
test! = |input| match compare(case_of(input)) {
	Ok(tally) => {
		for { name, reached } in goals(tally) {
			if reached {
				Star.mark!(name)
			}
		}
		Fuzz.keep
	}
	Err(problem) => crash "gathered-answers: ${problem}"
}

## The sizes, one job among them, both kinds of state, with room for all and not.
##
## Each first replaces the question while its jobs work, three times, which
## brings back its full size, and closes and opens it.
examples : List({ name : Str, input : Input })
examples = [0, 1, 2, 3].map(
	|size| [Bool.False, Bool.True].map(
		|custom| [0, 1].map(
			|room| {
				name: "size-${size.to_str()}-${if (custom) "custom" else "plain"}-${if (room == 0) "refused" else "all"}",
				input: { size, room, custom, seed: size.to_u64() * 4 + room.to_u64(), events: [5, 0, 1, 0, 5, 0, 1, 0, 0, 5, 0, 1, 32, 32] },
			},
		),
	).join(),
).join()

fuzz_target = Fuzz.target_with!({
	name: "gathered-answers",
	examples: examples.map(|{ name, input }| Fuzz.example({ name, revision: "1", make: || input })),
	generator: { size: Fuzz.u8, room: Fuzz.u8, custom: Fuzz.map(Fuzz.u8, |byte| byte % 2 == 1), seed: Fuzz.u64_in(0, 2_147_483_647), events: Fuzz.list(Fuzz.u8, 128) }.Fuzz,
	test!,
	show: |input| Str.inspect({ input, case: case_of(input) }),
}).with_goals(goals(no_tally).map(|{ name, .. }| name))

## The same property, used by the standalone main and the suite.
FuzzGatheredAnswersProperty := [].{
	target = fuzz_target
}

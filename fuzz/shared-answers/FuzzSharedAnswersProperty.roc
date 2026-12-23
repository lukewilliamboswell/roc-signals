import star.Fuzz
import star.Star
import engine.Core
import engine.Engine
import engine.EngineHost

## Answers that share a turn must be impossible to tell from answers that
## each have one (engine/design.md, "Answers that share a turn").
##
## A page is a list of parts, each a way for an answer to matter: what it
## writes is shown, watched, posted, derived from, or decides whether a
## branch or a row with state and requests is there. The same answers go to
## two instances of the page. One takes them one by one. The other collects
## them in groups of a random size. After each group both must hold the same
## sites, layers, rows, shown values and requests, must have issued the same
## requests and commands in the same order, and must pass the settle check.
##
## At the bound of requests in flight the two may part, because a post waits
## there (`Bound`).
Part : { kind : U8, from : U8, to : U8 }

## Give the answers to a group of the requests in flight, or click a button.
Step : [Answers(List({ pick : U8, value : U8 })), Click(U8)]

Case : { parts : List(Part), steps : List(Step) }

## How many requests may be in flight.
##
## `Free` is more than a page here has, so everything must agree.
##
## `Tight` is so few that posts wait for a slot. One by one, a waiting post is
## sent when the first answer frees a slot, before the readers of the second
## answer ask. Together, they ask first. So the same requests can have other
## ids, a post can wait for a moment more, and a waiting one can be dropped that
## the other page sent and then cancelled. The walk ends where the ids or the
## counters part. Until then, and in that step, the requests asked for and their
## order must agree, and so must the values, the rows and the answers taken.
Bound : [Free, Tight]

max_inflight : Bound -> U64
max_inflight = |bound| match bound {
	Free => 256
	Tight => 3
}

Room := [Room]

store = Engine.store(
	Room.Room,
	{
		a: Engine.cell(0.U64),
		b: Engine.cell(1.U64),
		c: Engine.cell(2.U64),
		out: Engine.outbox_cell({}),
		rows: Engine.table(first_rows),
		list: Engine.selectable_table({ rows: first_rows, selectable: |_, row| row != 4 }),
	}.Engine.Cells,
)

cells : { a : Engine.Cell(_, U64), b : Engine.Cell(_, U64), c : Engine.Cell(_, U64), out : Engine.OutboxCell(_, U64), rows : Engine.Cell(_, Engine.Table(U64, U64)), list : Engine.SelectableTable(_, U64, U64) }
cells = store.cells()

## Each answer of part 7 posts, and the answer to that post writes.
sender : Engine.StoreSender(_)
sender = cells.out.sent_by(Engine.on_post(|v| [ask(9, v)], Engine.react(|_, result| [cells.b.update(|held| add(held, got(result)))])))

first_rows : Engine.Table(U64, U64)
first_rows = Engine.Table.from_list([{ key: 0, row: 0 }, { key: 1, row: 1 }]) ?? crash "shared-answers: the first rows repeat a key"

cell = |at| match at % 3 {
	0 => cells.a
	1 => cells.b
	_ => cells.c
}

## Marks a request or command in the command bytes. No other command holds it.
mark : List(U8)
mark = [251, 206, 173, 250]

payload : U8, U64 -> List(U8)
payload = |tag, value| mark.append(tag).append(value.to_u8_wrap())

ask : U8, U64 -> Engine.Ask(U64, [NoRoom])
ask = |tag, value| EngineHost.service_ask(
	{
		kind: 1000,
		payload: payload(tag, value),
		handles: [],
		policy: { dispose: if (tag % 2 == 0) Keep else Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShotWithProgress, exclusive: 0 },
		local_refusal: None,
	},
	|answer| match answer {
		Answered({ tag: 2, payload: [n], handles: [] }) => Ok(n.to_u64())
		Refused => Err(NoRoom)
		_ => crash "shared-answers: an answer of another request"
	},
)

got : Try(U64, [NoRoom]) -> U64

## A refused request changes nothing, so a full table never feeds itself.
got = |result| result ?? 0

add : U64, U64 -> U64
add = |held, n| (held + n) % 5

shown = |signal| Engine.text_s(signal.map(U64.to_str))

## State and requests of its own, for a branch or a row.
own = |tag, at| Engine.state(
	0.U64,
	|held| Engine.element(
		"p",
		[],
		[
			shown(held.signal()),
			Engine.watch(cell(at + 1).signal(), |v| [ask(tag, v)], held.on_result(|now, _, result| add(now, got(result) + 1))),
		],
	),
)

part_of = |{ kind, from, to }| {
	source = cell(from).signal()
	other = cell(from + 1).signal()
	target = cell(to)
	writes = Engine.react(|_, result| [target.update(|held| add(held, got(result)))])
	match kind % 19 {
		0 => shown(source.map2(other, |x, y| x * 10 + y))
		1 => Engine.watch(source, |v| [ask(1, v)], writes)
		2 => Engine.watch_latest(source, |v| [ask(2, v)], writes)
		3 => Engine.derive(source.map(|v| v % 3), |d| Engine.element("p", [], [shown(d), Engine.watch(cell(from + 1).signal(), |v| [ask(3, v)], Engine.react_by(d, |held, _, result| [target.update(|now| add(now, result.map_ok(|n| held * 2 + n) ?? 0))]))]))
		4 => Engine.when(source.map(|v| v % 2 == 1), || own(4, from), || Engine.text("off"))
		5 => Engine.resource(
			source,
			{ init: 0.U64, pending: |held, v| held + v, plan: |v| [ask(5, v)], resolve: |_, _, result| got(result) },
			|answer| Engine.element("p", [], [shown(answer), Engine.watch_changes(answer.map(|v| v % 2), |v| [ask(6, v)], Engine.react(|_, result| [target.update(|now| add(now, got(result)))]))]),
		)
		6 => Engine.each(source.map(|v| Engine.Rows.by_position(List.repeat({}, v))), |_| Engine.element("ul", [], [own(7, from)]))
		7 => Engine.watch(source, |v| [ask(8, v)], Engine.react(|_, result| [cells.out.post(got(result))]))
		# An outbox of its own, which a kept answer may reach after it is gone.
		8 => Engine.when(
			other.map(|v| v % 2 == 0),
			|| Engine.outbox(
				Engine.on_post(|v| [ask(13, v)], Engine.react(|_, result| [target.update(|held| add(held, got(result)))])),
				|box| Engine.watch(cell(from).signal(), |v| [ask(16, v)], box.on_result(|_, result| [got(result), 1])),
			),
			|| Engine.text("gone"),
		)
		9 => Engine.watch(source, |v| [ask(10, v)], Engine.react(|_, result| [cells.rows.update(|rows| changed(rows, got(result)))]))
		10 => rows_of(|row| shown(row.signal()))
		11 => rows_of(|_| own(11, from))
		12 => Engine.remount_on(source, || own(12, from))
		13 => Engine.state(0.U64, |held| Engine.element("p", [], [shown(held.signal()), Engine.watch(cell(from).signal(), |v| [ask(14, v)], held.on_result(|now, _, result| add(now, got(result)))), Engine.watch(cell(from).signal(), |v| [ask(15, v)], Engine.react(|_, result| [target.update(|now| add(now, got(result)))]))]))
		14 => Engine.resource(
			source,
			{ init: 0.U64, pending: |_, v| v, plan: |v| [ask(17, v)], resolve: |_, _, result| got(result) },
			|answer| Engine.element("p", [], [shown(answer), Engine.watch(cell(from + 1).signal(), |v| [ask(18, v)], Engine.react(|_, result| [target.update(|now| add(now, got(result)))]))]),
		)
		# Several requests of one site.
		15 => Engine.watch(source, |v| [ask(20, v), ask(22, v), ask(24, v), ask(26, v)], writes)
		# A selection that one answer makes and another's rows leave.
		17 => Engine.watch(source, |v| [ask(28, v), ask(30, v)], Engine.react(|_, result| picked(got(result))))
		18 => {
			selected = cells.list.selection.rows()
			Engine.element(
				"ul",
				[],
				[
					shown(cells.list.selection.len_with_hidden()),
					Engine.table_view(
						cells.list.rows,
						{ query: Engine.const(0.U64), plan: |_| { keep: |_, _| True, sort: |key, _| key }, window: Engine.const({ start: 0, count: 6 }) },
						|_, row| Engine.element("li", [], [shown(row.signal()), shown(selected.select().map(|is| if (is) 1 else 0))]),
					),
				],
			)
		}
		_ => Engine.when(source.map(|v| v == 0), || Engine.on_cleanup("gone", other, |v| [EngineHost.service_command({ kind: 1001, payload: payload(19, v), handles: [] })]), || Engine.text("gone"))
	}
}

rows_of = |body| Engine.element(
	"ul",
	[],
	[
		Engine.table_view(
			cells.rows,
			{ query: Engine.const(0.U64), plan: |_| { keep: |_, row| row != 4, sort: |key, row| Rank.By(row, key) }, window: Engine.const({ start: 0, count: 6 }) },
			|_, row| Engine.element("li", [], [body(row)]),
		),
	],
)

## Rewrite, remove or put back a row.
Rank := [By(U64, U64)].{
	is_eq : _

	order_relative_to : Rank, Rank -> [Before, Same, After]
	order_relative_to = |By(a, x), By(b, y)| if (a < b or a == b and x < y) Before else if (a == b and x == y) Same else After
}

changed : Engine.Table(U64, U64), U64 -> Engine.Table(U64, U64)
changed = |rows, n| if n < 2 {
	rows.update(n, |row| add(row, 1))
} else if rows.contains(n - 2) {
	rows.remove(n - 2)
} else {
	rows.insert(n - 2, n)
}

## Select rows, take one out or put it back, or replace them all.
picked : U64 -> List(Engine.Write(_))
picked = |n| {
	{ rows, selection, .. } = cells.list
	match n {
		0 => []
		1 => [rows.update(|held| if (held.contains(1)) held.remove(1) else held.insert(1, 1))]
		2 => [selection.select([0, 1])]
		3 => [rows.set(first_rows), selection.remove([0])]
		_ => [rows.update(|held| held.update(1, |row| add(row, 3))), selection.add([1])]
	}
}

button = |at| Engine.element("button", [Engine.on("click", Engine.handle(|_| [cell(at).update(|held| add(held, 1))]))], [])

page : List(Part) -> Engine.Elem(_)
page = |parts| Engine.element("main", [], [button(0), button(1), button(2), shown(cells.a.signal()), shown(cells.b.signal()), shown(cells.c.signal())].concat(parts.map(part_of)))

answer_bytes : U8 -> List(U8)
answer_bytes = |value| [32, 1, 2, 0, 0, 0, 0, 0, 1, 0, 0, 0, value]

## The requests and commands in a batch of commands, in order.
sent : List(U8) -> List((U8, U8))
sent = |commands| {
	var $at = 0.U64
	var $sent = []
	while $at + 6 <= commands.len() {
		if commands.get($at) == Ok(251) and commands.sublist({ start: $at, len: 4 }) == mark {
			$sent = $sent.append((commands.get($at + 4) ?? 0, commands.get($at + 5) ?? 0))
			$at = $at + 6
		} else {
			$at = $at + 1
		}
	}
	$sent
}

## What an instance holds, without what a scope built twice in one turn may
## change: node ids, row slots, and masks.
held_by = |bound, held| Core.probe_tree(held).map(
	|fact| match fact {
		AtSite({ kind, depth, waiting, .. }) => "site ${Str.inspect(kind)} ${depth.to_str()} ${Str.inspect(waiting)}"
		ValueHeld(value) => "value ${value}"
		HoleHeld({ last, dirty, .. }) => "hole ${last} ${Str.inspect(dirty)}"
		RowAt({ key, .. }) => "row ${key}"
		Owns(ids) if bound == Free => "owns ${Str.inspect(ids)}"
		Adopted(ids) => "adopted ${Str.inspect(ids)}"
		Queued(queued) if bound == Free => "queued ${Str.inspect(queued)}"
		_ => ""
	},
).drop_if(Str.is_empty)

## The requests of each site, by id.
owned = |held| Core.probe_tree(held).map(
	|fact| match fact {
		Owns(ids) => ids
		_ => []
	},
)

## The counters that agree at every bound. A request that a page gives up is
## cancelled when it was sent, and dropped when it waited.
law = |stats| {
	delivered: stats.delivered,
	stale: stats.stale,
	refused: stats.refused,
	live: stats.live,
	waiting: stats.waiting,
	reparented: stats.reparented,
	skipped: stats.skipped,
	given_up: stats.cancelled + stats.dropped,
}

## The first place where two instances differ.
difference : List(Str), List(Str) -> Str
difference = |one, many| {
	var $at = 0.U64
	while $at < one.len() and one.get($at) == many.get($at) {
		$at = $at + 1
	}
	"at fact ${$at.to_str()}: ${one.get($at) ?? "nothing"} one by one, ${many.get($at) ?? "nothing"} together"
}

## What a session did.
Tally : { steps : U64, answers : U64, shared : U64, sent : U64, waited : U64 }

no_tally : Tally
no_tally = { steps: 0, answers: 0, shared: 0, sent: 0, waited: 0 }

## What some walks must do, by name. A run whose sessions never do one of
## these fails, so a search that tries nothing can't pass.
goals : Tally -> List({ name : Str, reached : Bool })
goals = |tally| [
	{ name: "20 steps applied", reached: tally.steps >= 20 },
	{ name: "50 requests answered", reached: tally.answers >= 50 },
	{ name: "answers that shared a turn", reached: tally.shared > 0 },
	{ name: "50 requests or commands sent", reached: tally.sent >= 50 },
	{ name: "a post waited in a shared turn", reached: tally.waited > 0 },
]

mark! : Tally => {}
mark! = |tally| {
	for { name, reached } in goals(tally) {
		if reached {
			Star.mark!(name)
		}
	}
}

## Where the two instances part, or what they did.
compare : Bound, Case -> Try(Tally, Str)
compare = |bound, { parts, steps }| {
	driver = EngineHost.driver(Engine.program_store({ max_inflight: max_inflight(bound) }, || store.with_initial(cells.b, 1).sending([sender]), || page(parts)))
	(first, _, _) = (driver.init)([])
	(second, _, _) = (driver.init)([])
	var $one = first
	var $many = second
	var $tally = no_tally
	for step in steps {
		(one, many, want, had) = match step {
			Click(at) => {
				node = 2 + (at % 3).to_u32()
				(next, commands, _) = (driver.event)($one, [], [], node, 0, [])
				(other, same, _) = (driver.event)($many, [], [], node, 0, [])
				(next, other, sent(commands), sent(same))
			}
			Answers(answers) => {
				live = Core.fx_live($one)
				if live.is_empty() {
					($one, $many, [], [])
				} else {
					chosen = answers.map(|{ pick, value }| { id: live.get(pick.to_u64() % live.len()) ?? 0, record: answer_bytes(value % 5) })
					var $sent = []
					var $next = $one
					for { id, record } in chosen {
						(after, commands, _) = (driver.answer)($next, [], [], id, record, [])
						$next = after
						$sent = $sent.concat(sent(commands))
					}
					collected = chosen.fold($many, |taken, { id, record }| EngineHost.collect_answer(taken, id, record, []))
					(together, commands, _) = EngineHost.settle_answers(collected, [], [])
					($next, together, $sent, sent(commands))
				}
			}
		}
		if want != had {
			return Err("sent ${Str.inspect(want)} one by one, ${Str.inspect(had)} together, in ${Str.inspect(step)} of ${Str.inspect(parts)}")
		}
		(alone, shared) = (held_by(bound, one), held_by(bound, many))
		if alone != shared {
			return Err("${difference(alone, shared)}, after ${Str.inspect(step)} of ${Str.inspect(parts)}")
		}
		(stats, others) = (Core.fx_stats(one), Core.fx_stats(many))
		if law(stats) != law(others) or bound == Free and stats != others {
			return Err("${Str.inspect(stats)} one by one, ${Str.inspect(others)} together")
		}
		answered = match step {
			Answers(answers) if !Core.fx_live($one).is_empty() => answers.len()
			_ => 0
		}
		waited = answered > 1 and stats.waited > Core.fx_stats($one).waited
		$tally = { steps: $tally.steps + 1, answers: $tally.answers + answered, shared: $tally.shared + (if (answered > 1) 1 else 0), sent: $tally.sent + want.len(), waited: $tally.waited + (if (waited) 1 else 0) }
		match (driver.settled)(many) {
			Ok(_) => {}
			Err(left) => {
				return Err("not settled: ${left.note}")
			}
		}
		if stats != others or Core.fx_live(one) != Core.fx_live(many) or owned(one) != owned(many) {
			return Ok($tally)
		}
		$one = one
		$many = many
	}
	Ok($tally)
}

## The bytes of a page and its steps (`decode`). `seed` stands for `length`
## more bytes.
Input : { events : List(U8), seed : U64, length : U8 }

case_of : Input -> Case
case_of = |{ events, seed, length }| decode(events.concat(seeded(seed, length.to_u64())))

test! : Input => Fuzz.Outcome
test! = |input| {
	for bound in [Free, Tight] {
		match compare(bound, case_of(input)) {
			Ok(tally) => mark!(tally)
			Err(problem) => crash "shared-answers, ${Str.inspect(bound)}: ${problem}"
		}
	}
	Fuzz.keep
}

part : U8, U8, U8 -> Part
part = |kind, from, to| { kind, from, to }

all_of : List(U8) -> Step
all_of = |values| Answers(values.map_with_index(|value, at| { pick: at.to_u8_wrap(), value }))

## One case for each way that sharing could be noticed.
examples : List({ name : Str, case : Case })
examples = [
	{ name: "shown", case: { parts: [part(0, 0, 0), part(1, 0, 1), part(1, 0, 1), part(1, 0, 2)], steps: [all_of([1, 2, 3])] } },
	{ name: "watched twice", case: { parts: [part(1, 0, 1), part(1, 0, 1), part(1, 1, 2)], steps: [all_of([1, 2, 1]), all_of([3, 1, 1])] } },
	{ name: "a value that stays", case: { parts: [part(1, 0, 1), part(1, 0, 1), part(1, 1, 2)], steps: [all_of([0, 0, 1])] } },
	{ name: "posted twice", case: { parts: [part(7, 0, 0), part(7, 0, 0), part(8, 0, 1)], steps: [all_of([1, 2]), all_of([1, 1]), all_of([2, 2])] } },
	{ name: "derived", case: { parts: [part(3, 0, 2), part(1, 1, 0), part(3, 0, 2)], steps: [all_of([1, 1, 1]), all_of([2, 2, 2])] } },
	{ name: "a branch that goes and returns", case: { parts: [part(4, 0, 0), part(1, 2, 0), part(1, 2, 0), part(1, 2, 0)], steps: [all_of([1, 1, 1, 1]), all_of([1, 1, 1])] } },
	{ name: "a row that goes and returns", case: { parts: [part(11, 0, 0), part(9, 2, 0), part(9, 2, 0), part(9, 2, 0)], steps: [all_of([2, 2, 2, 2, 2]), all_of([3, 3])] } },
	{ name: "rows without state", case: { parts: [part(10, 0, 0), part(9, 2, 0), part(9, 2, 0)], steps: [all_of([0, 1]), all_of([2, 2])] } },
	{ name: "rows of a list", case: { parts: [part(6, 1, 0), part(1, 2, 1), part(1, 2, 1)], steps: [all_of([1, 1, 4, 2]), all_of([1, 1, 1])] } },
	{ name: "an asked resource", case: { parts: [part(5, 0, 1), part(5, 1, 0), part(1, 2, 0)], steps: [all_of([1, 2, 3]), all_of([1, 1, 1, 1])] } },
	{ name: "a key", case: { parts: [part(12, 0, 0), part(1, 2, 0), part(1, 2, 0)], steps: [all_of([1, 1, 4])] } },
	{ name: "a cleanup", case: { parts: [part(16, 0, 0), part(1, 0, 1), part(1, 2, 0), part(1, 2, 1)], steps: [all_of([1, 1, 1])] } },
	{ name: "a state and a cell", case: { parts: [part(13, 0, 2), part(13, 2, 1)], steps: [all_of([1, 2, 1, 1]), all_of([1, 2, 1, 1])] } },
	{ name: "a resource and a cell", case: { parts: [part(14, 0, 2), part(14, 2, 0)], steps: [all_of([1, 2, 4, 1]), all_of([1, 2, 1, 1])] } },
	{ name: "four requests of a site", case: { parts: [part(15, 0, 1), part(1, 1, 2)], steps: [all_of([1, 1, 1, 1]), all_of([1, 2, 3, 4])] } },
	{ name: "the first row of a list", case: { parts: [part(6, 0, 0), part(1, 2, 0), part(1, 2, 0)], steps: [all_of([4, 1])] } },
	{ name: "a selection", case: { parts: [part(18, 0, 0), part(17, 0, 0), part(17, 0, 0)], steps: [all_of([2]), all_of([1, 1]), all_of([4])] } },
	{ name: "a selected row that goes and returns", case: { parts: [part(18, 0, 0), part(17, 0, 0), part(17, 0, 0)], steps: [all_of([2, 1, 1]), all_of([4])] } },
	{ name: "a selection in replaced rows", case: { parts: [part(18, 0, 0), part(17, 0, 0), part(17, 0, 0)], steps: [all_of([2, 3, 1, 3]), all_of([0, 2])] } },
	{ name: "a superseded request", case: { parts: [part(2, 0, 1), part(1, 1, 0), part(2, 0, 2)], steps: [Answers([{ pick: 1, value: 1 }, { pick: 0, value: 2 }, { pick: 2, value: 2 }])] } },
]

decode : List(U8) -> Case
decode = |bytes| match bytes {
	[count, .. as rest] => {
		most = (count % 7 + 1).to_u64()
		at = |i| rest.get(i) ?? 0
		parts = List.repeat({}, most).map_with_index(|_, i| part(at(i * 2), at(i * 2 + 1) % 3, at(i * 2 + 1) // 3))
		var $left = rest.drop_first(most * 2)
		var $steps = []
		while !$left.is_empty() and $steps.len() < 64 {
			first = $left.get(0) ?? 0
			if first % 5 == 0 {
				$steps = $steps.append(Click(first // 5))
				$left = $left.drop_first(1)
			} else {
				size = (first % 13).to_u64() + 1
				$steps = $steps.append(Answers($left.drop_first(1).take_first(size).map(|byte| { pick: byte // 5, value: byte % 5 })))
				$left = $left.drop_first(size + 1)
			}
		}
		{ parts, steps: $steps }
	}
	_ => { parts: [], steps: [] }
}

## The bytes that `decode` reads as `case`.
encode : Case -> List(U8)
encode = |{ parts, steps }| [(parts.len() - 1).to_u8_wrap()]
	.concat(parts.map(|{ kind, from, to }| [kind, to * 3 + from]).join())
	.concat(
		steps.map(
			|given| match given {
				Click(at) => [at * 5]
				Answers(answers) => {
					size = (answers.len() - 1).to_u8_wrap()
					first = if (size % 5 == 0) size + 13 else size
					[first].concat(answers.map(|{ pick, value }| pick * 5 + value))
				}
			},
		).join(),
	)

## Every hand-written case is one that a generated input can reach.
expect examples.all(|{ case, .. }| decode(encode(case)) == case)

## `count` bytes of a random page with random groups, the same for a seed in
## every run. A fuzzer makes short inputs, and a seed stands for a long one.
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

## The hand-written cases, and the first random pages.
expect {
	cases = examples.concat(List.repeat({}, 40).map_with_index(|_, seed| { name: "random ${seed.to_str()}", case: decode(seeded(seed, 160)) }))
	problems = cases.fold(
		[],
		|all, { name, case }| match compare(Free, case) {
			Ok(_) => all
			Err(problem) => all.append("${name}: ${problem}")
		},
	)
	if (problems.is_empty()) Bool.True else crash Str.join_with(problems, "\n")
}

## Short random pages where posts wait, since a walk ends where its pages part.
## Some of them must let a post wait in a shared turn.
expect {
	walks = List.repeat({}, 200).map_with_index(|_, seed| (seed, compare(Tight, decode(seeded(seed, 14 + seed % 90)))))
	problems = walks.fold(
		[],
		|all, (seed, walk)| match walk {
			Ok(_) => all
			Err(problem) => all.append("random ${seed.to_str()}: ${problem}")
		},
	)
	waited = walks.fold(0, |sum, (_, walk)| sum + (walk.map_ok(|tally| tally.waited) ?? 0))
	if (problems.is_empty()) waited >= 10 else crash Str.join_with(problems, "\n")
}

fuzz_target = Fuzz.target_with!({
	name: "shared-answers",
	examples: examples.map(|{ name, case }| Fuzz.example({ name, revision: "2", make: || { events: encode(case), seed: 0, length: 0 } }))
		.append(Fuzz.example({ name: "a-walk", revision: "1", make: || { events: [], seed: 5, length: 240 } }))
		.append(Fuzz.example({ name: "posts that wait", revision: "1", make: || { events: [], seed: 66, length: 80 } })),
	generator: {
		seed: Fuzz.u64_in(0, 2_147_483_647),
		length: Fuzz.u8,
		events: Fuzz.list(Fuzz.u8, 255),
	}.Fuzz,
	test!,
	show: |input| Str.inspect({ input, case: case_of(input) }),
}).with_goals(goals(no_tally).map(|{ name, .. }| name))

## The same property, used by the standalone main and the suite.
FuzzSharedAnswersProperty := [].{
	target = fuzz_target
}

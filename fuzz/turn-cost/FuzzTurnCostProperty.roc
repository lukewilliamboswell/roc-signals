import star.Fuzz
import star.Star
import engine.Engine
import engine.EngineHost
import harness.EngineTurn

## What one turn that writes a plain cell pays for the page around the one text
## that reads it: for a state between the page and the text, and for another
## text in the block of that state, which the write doesn't change. A row of a
## table has both, so a turn that changes many rows pays them for each row.
## And what a turn in one row of a list, or of a table view, pays for each other
## row that is drawn, and one in the body of a `remount_on` for each other state
## there. And what a write of one row of a table pays for each other row that is
## drawn, when each row holds a branch that reads its value.
## And what a post in one row pays for each other row that has an outbox of its
## own, and what each post of a turn costs whose request finds a free slot.
##
## Each example takes the same turns on two pages that differ in the number of
## one part, in the regions `mount <part> <count>`. `Scaling.mount_limits` keeps
## the limits and judges the difference, as it does for `mount-cost`. That gate
## is in another suite, because in a specialized build the types of one
## example change what another one costs.
Example : [Layers, Changed, Several, Beside, Listed, Viewed, Remounted, Filled, Written, Outboxes, Post, Dropped, Moved]

Passage := [Passage]

Shelf := [Shelf]

store = Engine.store(Passage.Passage, { count: Engine.cell(0.U64), other: Engine.cell(0.U64) }.Engine.Cells)

## The type is given so that Roc 0.1.0 makes the store once (see "Compiler
## Limitations" in design.md).
cells : { count : Engine.Cell(_, U64), other : Engine.Cell(_, U64) }
cells = store.cells()

## The lists have a store of their own, so that no other part here pays for a
## table.
shelf = Engine.store(Shelf.Shelf, { rows: Engine.table(Engine.Table.empty({})), other: Engine.cell(0.U64) }.Engine.Cells)

shelves : { rows : Engine.Cell(_, Engine.Table(U64, U64)), other : Engine.Cell(_, U64) }
shelves = shelf.cells()

turns : U64
turns = 8

shown = || cells.count.signal().map(U64.to_str)

## Take the turns, after one that leaves the page as any later turn finds it, in
## the region of `count` times `part`: how many each turn meets.
turned! = |{ part, count }, view| paged!(
	{ part, count, evals: 1 },
	"turn",
	|| store.with_initial(cells.count, 0),
	|| Engine.element(
		"main",
		[],
		[
			Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.does([cells.count.update(|value| value.bitwise_xor(1))]))], []),
			view,
		],
	),
)

## `aimed` is the test id of the control that each turn clicks, and `evals` what
## a turn evaluates. It gives the readers that the turns tested.
paged! = |{ part, count, evals }, aimed, begin, view| {
	program = Engine.program_store({ max_inflight: 256 }, begin, view)
	var $page = EngineTurn.mount(program, { before: [aimed], aimed })
	var $left = turns
	measurement = Star.start_measure!("mount ${part} ${(turns * count).to_str()}")
	while $left > 0 {
		$page = EngineTurn.turn($page)
		$left = $left - 1
	}
	_stats = measurement.finish!()
	if EngineTurn.work($page).evals != evals {
		crash "turn-cost ${part}: a turn evaluated ${EngineTurn.work($page).evals.to_str()} times and not ${evals.to_str()}"
	}
	EngineTurn.readers($page)
}

## A turn that changes two attributes in each of `count` elements: one to a text
## that lies in the string itself, and one to a text that doesn't.
changed! = |count| {
	long = "a text of more than twenty-three bytes"
	longer = "another text of more than twenty-three bytes"
	paged!(
		{ part: "turn-changed", count, evals: 2 * count },
		"turn",
		|| store.with_initial(cells.count, 0),
		|| pressed(List.repeat(Engine.element("p", [Engine.attr_s("title", shown()), Engine.attr_s("lang", shown().map(|text| if (text == "0") long else longer))], []), count)),
	)
}

## The same in elements that take seven attributes from one reading, of which
## the turn changes one.
several! = |count| paged!(
	{ part: "turn-several", count, evals: count },
	"turn",
	|| store.with_initial(cells.count, 0),
	|| pressed(List.repeat(Engine.element("p", [EngineHost.attrs_s(shown(), ["title", "lang", "dir", "id", "role", "slot", "part"], |text| [Present(text), Present("en"), Present("ltr"), Present("row"), Present("note"), Present("body"), Present("cell")])], []), count)),
)

pressed = |views| Engine.element("main", [], [Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.does([cells.count.update(|value| value.bitwise_xor(1))]))], [])].concat(views))

## The text that the turn changes, with `count` others that read the state.
beside = |count| Engine.state(
	0.U64,
	|own| Engine.element("p", [], [Engine.text_s(shown().lift())].concat(List.repeat(Engine.text_s(own.signal().map(U64.to_str)), count))),
)

## A row with a state of its own, which its button writes.
counted = || Engine.element("li", [], [Engine.state(0.U64, |own| Engine.element("button", [Engine.test_id("own"), Engine.on("click", own.update(|value| value.bitwise_xor(1)))], [Engine.text_s(own.signal().map(U64.to_str))]))])

numbers : U64 -> List(U64)
numbers = |count| {
	var $keys = List.with_capacity(count)
	while $keys.len() < count {
		$keys = $keys.append($keys.len())
	}
	$keys
}

## A turn in one row of a list with `count` rows, and of a table view that draws
## as many.
listed! = |count| paged!({ part: "turn-listed", count, evals: 1 }, "own", || shelf.with_initial(shelves.other, 0), || Engine.element("ul", [], [Engine.each(Engine.const(Engine.Rows.by_position(numbers(count))), |_| counted())]))

viewed! = |count| paged!(
	{ part: "turn-viewed", count, evals: 1 },
	"own",
	|| shelf.with_initial(shelves.rows, Engine.Table.from_list(numbers(count).map(|key| { key, row: key })) ?? Engine.Table.empty({})),
	|| Engine.element("ul", [], [Engine.table_view(shelves.rows, { query: Engine.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key }, window: Engine.const({ start: 0, count }) }, |_, _| counted())]),
)

## A turn in one of `count` states in the body of a `remount_on`.
remounted! = |count| paged!(
	{ part: "turn-remounted", count, evals: 1 },
	"own",
	|| shelf.with_initial(shelves.other, 0),
	|| Engine.remount_on(shelves.other.signal(), || Engine.element("ul", [], List.repeat(counted(), count))),
)

## A turn in one state of a branch in a row, with `count` states in the branch.
filled! = |count| paged!({ part: "turn-filled", count, evals: 1 }, "own", || shelf.with_initial(shelves.other, 0), || Engine.element("ul", [], [Engine.each(Engine.const(Engine.Rows.by_position([0.U64])), |_| Engine.element("li", [], [Engine.when(Engine.const(True), || Engine.element("ul", [], List.repeat(counted(), count)), || Engine.text(""))]))]))

## A write of one row of a table, of which a view draws `count` rows. The row shows
## its other branch, so a node goes and one comes. The branches of the other rows
## don't read the write, so the turn doesn't go to them.
written! = |count| paged!(
	{ part: "turn-written", count, evals: 3 },
	"write",
	|| shelf.with_initial(shelves.rows, Engine.Table.from_list(numbers(count).map(|key| { key, row: key })) ?? Engine.Table.empty({})),
	|| Engine.element(
		"main",
		[],
		[
			Engine.element("button", [Engine.test_id("write"), Engine.on("click", Engine.does([shelves.rows.update(|table| table.update(0, |value| value + 1))]))], []),
			Engine.element("ul", [], [Engine.table_view(shelves.rows, { query: Engine.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key }, window: Engine.const({ start: 0, count }) }, |_, row| Engine.element("li", [], [Engine.when(row.signal().map(|value| value % 2 == 0), || Engine.element("b", [], [Engine.text("even")]), || Engine.element("i", [], [Engine.text("odd")]))]))]),
		],
	),
)

## A request that nobody answers here, so it keeps the slot that it finds.
ask : [Keep, Cancel] -> Engine.Ask({}, [Refused])
ask = |dispose| EngineHost.service_ask(
	{ kind: 1000, payload: [], handles: [], policy: { dispose, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }, local_refusal: None },
	|_| Ok({}),
)

## A button that makes `posts` posts to an outbox of its own.
posting = |posts| Engine.outbox(
	Engine.on_post(|_| [ask(Keep)], Engine.ignore({})),
	|box| Engine.element("button", [Engine.test_id("own"), Engine.on("click", box.post_by(Engine.const({}), |_, _| List.repeat({}, posts)))], []),
)

## A turn that posts in one row of `count`, each with an outbox.
outboxes! = |count| paged!({ part: "turn-outboxes", count, evals: 1 }, "own", || shelf.with_initial(shelves.other, 0), || Engine.element("ul", [], [Engine.each(Engine.const(Engine.Rows.by_position(numbers(count))), |_| Engine.element("li", [], [posting(1)]))]))

posts! = |count| paged!({ part: "turn-post", count, evals: 1 }, "own", || shelf.with_initial(shelves.other, 0), || Engine.element("main", [], [posting(count)]))

## The same posts in a turn that also starts their sender afresh. The turn gives
## up each request that it holds, or keeps it for the outbox's part of the page.
restarted! = |part, dispose, count| paged!(
	{ part, count, evals: 2 },
	"own",
	|| shelf.with_initial(shelves.other, 0),
	|| Engine.state(
		0.U64,
		|round| Engine.outbox(
			Engine.on_post(|_| [ask(dispose)], Engine.ignore({})).restarted_by(round.signal()),
			|box| Engine.element("button", [Engine.test_id("own"), Engine.on("click", box.post_by(Engine.const({}), |_, _| List.repeat({}, count)).also(round.lift().update(|n| n + 1)))], []),
		),
	),
)

test! : Example => Fuzz.Outcome
test! = |example| match example {
	Layers => {
		_ = turned!({ part: "turn-state", count: 0 }, Engine.text_s(shown()))
		_ = turned!(
			{ part: "turn-state", count: 3 },
			Engine.state(0.U64, |_| Engine.state(0.U64, |_| Engine.state(0.U64, |_| Engine.text_s(shown().lift().lift().lift())))),
		)
		Fuzz.keep
	}
	Changed => {
		_few = changed!(8)
		_many = changed!(40)
		Fuzz.keep
	}
	Several => {
		_few = several!(8)
		_many = several!(40)
		Fuzz.keep
	}
	Beside => {
		_ = turned!({ part: "turn-beside", count: 8 }, beside(8))
		_ = turned!({ part: "turn-beside", count: 40 }, beside(40))
		Fuzz.keep
	}
	Listed => {
		_few = listed!(64)
		_many = listed!(256)
		Fuzz.keep
	}
	Remounted => {
		_few = remounted!(64)
		_many = remounted!(256)
		Fuzz.keep
	}
	Filled => {
		_few = filled!(16)
		_many = filled!(64)
		Fuzz.keep
	}
	Written => {
		few = written!(64)
		many = written!(256)
		if few != many {
			crash "turn-cost turn-written: readers tested: ${few.to_str()} with 64 rows and ${many.to_str()} with 256"
		}
		Fuzz.keep
	}
	Outboxes => {
		_few = outboxes!(64)
		_many = outboxes!(4096)
		Fuzz.keep
	}
	Post => {
		_few = posts!(4)
		_many = posts!(16)
		Fuzz.keep
	}
	Dropped => {
		_few = restarted!("turn-post-dropped", Cancel, 64)
		_many = restarted!("turn-post-dropped", Cancel, 256)
		Fuzz.keep
	}
	Moved => {
		_few = restarted!("turn-post-moved", Keep, 64)
		_many = restarted!("turn-post-moved", Keep, 256)
		Fuzz.keep
	}
	Viewed => {
		_few = viewed!(64)
		_many = viewed!(256)
		Fuzz.keep
	}
}

fuzz_target = Fuzz.target_with!({
	name: "turn-cost",
	examples: [
		Fuzz.example({ name: "turn-state", revision: "1", make: || Layers }),
		Fuzz.example({ name: "turn-changed", revision: "1", make: || Changed }),
		Fuzz.example({ name: "turn-several", revision: "1", make: || Several }),
		Fuzz.example({ name: "turn-beside", revision: "1", make: || Beside }),
		Fuzz.example({ name: "turn-listed", revision: "1", make: || Listed }),
		Fuzz.example({ name: "turn-viewed", revision: "1", make: || Viewed }),
		Fuzz.example({ name: "turn-remounted", revision: "1", make: || Remounted }),
		Fuzz.example({ name: "turn-filled", revision: "1", make: || Filled }),
		Fuzz.example({ name: "turn-written", revision: "1", make: || Written }),
		Fuzz.example({ name: "turn-outboxes", revision: "1", make: || Outboxes }),
		Fuzz.example({ name: "turn-post", revision: "1", make: || Post }),
		Fuzz.example({ name: "turn-post-dropped", revision: "1", make: || Dropped }),
		Fuzz.example({ name: "turn-post-moved", revision: "1", make: || Moved }),
	],
	generator: Fuzz.map(Fuzz.u8, |byte| if (byte % 2 == 0) Layers else Beside),
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzTurnCostProperty := [].{
	target = fuzz_target
}

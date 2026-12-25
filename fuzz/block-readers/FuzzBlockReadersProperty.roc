import star.Fuzz
import star.Star
import engine.Core
import engine.Engine
import engine.EngineHost
import pf.Dom

## A pass that finds its readers in an index does what one that tests each
## of them does (`engine/Readers.roc`).
##
## A block of few readers has no index. So a generated page is mounted
## twice: as it is, and with forty more readers after its own, in the block
## and in the row template, of a cell that nothing writes. The first is
## scanned when it is narrow and the second always has an index. The added
## readers come last and never change, so no id and no position differs,
## and each turn must draw the same bytes and evaluate as many readers on
## both. Each page must also be settled after each turn, which finds a
## reader that was missed on both.
##
## Each byte of `readers` is one reader: which of five cells and of a
## state it reads, together, and whether it is a text, an attribute, or a
## `derive` with a text below it. The page draws them once in the block
## of the state and once in each of three rows, which also read their
## item; one kind of reader reads, in a row, whether the row is the one
## picked. The five cells lie in two words of a signature and the state
## in a third, with a group of 64 cells that nothing reads between the
## first cell and the others. No smaller store has readers in two of the
## words that hold cells; the tests in `engine/Readers.roc` cover the
## others. Each byte of `events` writes some of the cells, the state and
## an item in one turn, picks a row, or reports that a popover opened or
## closed. One popover takes the report; the other refuses it and counts
## it in the state, so nothing its own hole reads is written, and the
## pass must visit that hole all the same to show it as it was.
##
## `seed` stands for `length` more events, and for the readers of the page
## that takes them.
Input : { readers : List(U8), events : List(U8), seed : U64, length : U8 }

Page : { readers : List(U8), events : List(U8) }

page_of : Input -> Page
page_of = |{ readers, events, seed, length }| {
	own = { readers: readers.take_first(24), events: events.take_first(12) }
	if length == 0 {
		own
	} else {
		walk = seeded(seed, 25 + length.to_u64())
		more = walk.drop_first(1).take_first((walk.first() ?? 0).to_u64() % 25)
		{ readers: own.readers.concat(more).take_first(24), events: own.events.concat(walk.drop_first(25)) }
	}
}

## `count` bytes, the same for a seed in every run. A fuzzer makes short
## inputs, and a seed stands for a long one.
seeded : U64, U64 -> List(U8)
seeded = |seed, count| {
	var $x = seed
	var $out = List.with_capacity(count)
	while $out.len() < count {
		$x = $x.times_wrap(6364136223846793005).plus_wrap(1442695040888963407)
		$out = $out.append($x.shr_zf_wrap(40).to_u8_wrap())
	}
	$out
}

Room := [Room]

## Sixty-four cells nothing reads, so that the next cell is in the next word.
word = |_| { a: sixteen({}), b: sixteen({}), c: sixteen({}), d: sixteen({}) }.Engine.Cells.map(|_| {})

sixteen = |_| { a: four({}), b: four({}), c: four({}), d: four({}) }.Engine.Cells.map(|_| {})

four = |_| { a: Engine.cell({}), b: Engine.cell({}), c: Engine.cell({}), d: Engine.cell({}) }.Engine.Cells.map(|_| {})

store = Engine.store(
	Room.Room,
	{
		a: Engine.cell(0.U64),
		to_b: word({}),
		b: Engine.cell(0.U64),
		c: Engine.cell(0.U64),
		d: Engine.cell(0.U64),
		e: Engine.cell(0.U64),
		quiet: Engine.cell(0.U64),
		items: Engine.table(Engine.Table.empty({})),
		query: Engine.cell({}),
		picked: Engine.cell(1.U64),
		open: Engine.cell(False),
	}.Engine.Cells,
)

cells = store.cells()

counters = [cells.a, cells.b, cells.c, cells.d, cells.e]

rows : Engine.Table(U64, U64)
rows = Engine.Table.from_list([{ key: 0, row: 10 }, { key: 1, row: 20 }, { key: 2, row: 30 }]) ?? crash "block-readers: distinct keys refused"

inc : U64 -> U64
inc = |v| v + 1

bit_set : U8, U64 -> Bool
bit_set = |byte, bit| (byte.to_u64() // (1.U64).shl_wrap(bit.to_u8_wrap())) % 2 == 1

## What reader `byte` reads: the counters its low five bits name, and with
## the sixth `near`, the value of the scope it is drawn in.
reads = |byte, near| {
	named = counters.map_with_index(|cell, at| { cell, at }).keep_if(|{ at, .. }| bit_set(byte, at)).fold(Engine.const(0.U64), |sum, { cell, .. }| sum.map2(cell.signal(), |x, y| x * 7 + y))
	if (bit_set(byte, 5)) named.map2(near, |x, y| x * 7 + y) else named
}

reader = |byte, near, chosen| {
	value = reads(byte, near).map(U64.to_str)
	match byte // 64 {
		0 => Engine.element("p", [Engine.attr_s("title", value)], [])
		1 => Engine.derive(value, |inner| Engine.element("p", [], [Engine.text_s(inner)]))
		2 => Engine.element("p", [], [Engine.text_s(value)])
		_ => Engine.element("p", [Engine.class_s(chosen)], [Engine.text_s(value)])
	}
}

padding = |pads| List.repeat(cells.quiet.signal(), pads).map(|quiet| Engine.element("p", [], [Engine.text_s(quiet.map(U64.to_str))]))

## A popover, and what a report that it opened or closed does.
popover = |name, on_toggle| Engine.popover_element({ label: name, open: cells.open.signal(), on_toggle, dismiss: Manual, attrs: [Engine.test_id(name)], children: [] })

view : Page, U64 -> _
view = |{ readers, events }, pads| {
	picked = Engine.keyed(cells.picked.signal(), "picked", "")
	Engine.state(
		0.U64,
		|near| {
			button = |byte, at| {
				written = Engine.does(
					counters.map_with_index(|cell, k| { cell, k }).keep_if(|{ k, .. }| bit_set(byte, k)).map(|{ cell, .. }| cell.update(inc))
						.concat(if (bit_set(byte, 6)) [cells.items.update(|table| table.update(at % 3, inc))] else []),
				)
				turn = if (byte >= 192) Engine.does([cells.picked.set(byte.to_u64() % 4)]) else if (bit_set(byte, 5)) near.update(inc).also(written) else written
				Engine.element("button", [Engine.test_id("write ${at.to_str()}"), Engine.on("click", turn)], [])
			}
			Engine.element(
				"main",
				[],
				events.map_with_index(button)
					.concat([popover("refuses", near.set_value(|count, _| count + 1)), popover("takes", Engine.handle(|open| [cells.open.set(open)]))])
					.concat(readers.map(|byte| reader(byte, near.signal(), Engine.const(""))))
					.concat([
						Engine.element(
							"ul",
							[],
							[
								Engine.table_view(
									cells.items,
									{ query: cells.query.signal(), plan: |_| { keep: |_, _| True, sort: |key, _| key }, window: Engine.const(Engine.every_row) },
									|_key, row| Engine.element("li", [], readers.map(|byte| reader(byte, row.signal(), picked.select())).concat(padding(pads))),
								),
							],
						),
					])
					.concat(padding(pads)),
			)
		},
	)
}

program = |input, pads| Engine.program_store({}, || store.with_initial(cells.items, rows), || view(input, pads))

## The page's batches, one for its mount and one for each event, and how
## many closures each turn evaluated.
played : Page, U64 -> { batches : List(List(U8)), evals : List(U64) }
played = |input, pads| {
	driver = EngineHost.driver(program(input, pads))
	(page, mounted, _) = (driver.init)([])
	dom = Dom.apply(Dom.new({}), mounted)
	target = |name, event| {
		found = Dom.find(dom, dom.root, |node| Dom.attr_of(node, "data-testid") == name) ?? crash "block-readers: no ${name}"
		Dom.target(dom, found, event, True) ?? crash "block-readers: ${name} has no ${event} handler"
	}
	last = input.events.map_with_index(|byte, at| { byte, at }).fold(
		{ page, batches: [], evals: [] },
		|{ page: before, batches, evals }, { byte, at }| {
			(listener, payload) = if byte >= 128 and byte < 192 {
				(target(if (bit_set(byte, 0)) "takes" else "refuses", "toggle"), [if (bit_set(byte, 1)) 1.U8 else 0])
			} else {
				(target("write ${at.to_str()}", "click"), [])
			}
			count = |of| Core.work_counters(of).get(21) ?? 0
			was = count(before)
			(after, cmds, _) = (driver.event)(before, [], [], listener.node, listener.handler, payload)
			match (driver.settled)(after) {
				Ok(_) => {}
				Err({ note, .. }) => crash "block-readers: event ${at.to_str()} left a page of ${pads.to_str()} more readers unsettled: ${note}"
			}
			now = count(after)
			{ page: after, batches: batches.append(cmds), evals: evals.append(now - was) }
		},
	)
	{ batches: last.batches, evals: last.evals }
}

## What a session did.
Tally : { events : U64, readers : U64, evals : U64 }

no_tally : Tally
no_tally = { events: 0, readers: 0, evals: 0 }

## What some walks must do, by name. A run whose sessions never do one of
## these fails, so a search that tries nothing can't pass.
goals : Tally -> List({ name : Str, reached : Bool })
goals = |tally| [
	{ name: "50 events applied", reached: tally.events >= 50 },
	{ name: "a page of ten readers", reached: tally.readers >= 10 },
	{ name: "100 reads evaluated", reached: tally.evals >= 100 },
]

mark! : Tally => {}
mark! = |tally| {
	for { name, reached } in goals(tally) {
		if reached {
			Star.mark!(name)
		}
	}
}

test! : Input => Fuzz.Outcome
test! = |input| {
	few = page_of(input)
	scanned = played(few, 0)
	indexed = played(few, 40)
	if scanned != indexed {
		crash "block-readers: a block with an index draws or evaluates otherwise than one without: ${Str.inspect(scanned)} against ${Str.inspect(indexed)}"
	}
	# With no reader of its own, a page reads only what its popovers show,
	# which a click never writes. A hole still visited after its report was
	# settled would count here.
	if few.readers.is_empty() {
		clicks = few.events.map2(scanned.evals, |byte, evals| { byte, evals }).keep_if(|{ byte, .. }| byte < 64)
		if clicks.any(|{ evals, .. }| evals != 0) {
			crash "block-readers: a click that nothing reads evaluated something: ${Str.inspect(clicks)}"
		}
	}
	mark!({ events: few.events.len(), readers: few.readers.len(), evals: scanned.evals.sum() })
	Fuzz.keep
}

example : Str, Page -> Fuzz.Example(Input)
example = |name, { readers, events }| Fuzz.example({ name, revision: "1", make: || { readers, events, seed: 0, length: 0 } })

fuzz_target = Fuzz.target_with!({
	name: "block-readers",
	examples: [
		example("no-readers", { readers: [], events: [1, 127, 128, 32, 129, 33] }),
		# Readers of a, of b and of both, each kind; one click writes both.
		example("overlapping", { readers: [1, 2, 3, 65, 66, 67, 129, 130, 131], events: [3, 1, 2, 3] }),
		# Everything reads everything, so a write of all is not worth merging.
		example("all-of-all", { readers: [63, 127, 191, 255], events: [31, 63, 127, 32, 64] }),
		# The state and the item alone, then with a cell.
		example("near", { readers: [32, 96, 160, 33, 97, 161], events: [32, 64, 96, 33, 65] }),
		# Refused, taken, and refused with what the popover already shows.
		example("reports", { readers: [1, 129], events: [130, 131, 130, 1, 129, 128] }),
		# The cells in the second word, one at a time.
		example("words", { readers: [2, 4, 8, 66, 68, 72, 130, 132, 136], events: [2, 4, 8, 14, 16] }),
		# Another row picked, the same again, a key no row has, and back.
		example("picks", { readers: [192, 225, 255, 1], events: [192, 192, 195, 193, 1, 194, 64] }),
		Fuzz.example({ name: "a-walk", revision: "1", make: || { readers: [], events: [], seed: 7, length: 100 } }),
	],
	generator: {
		seed: Fuzz.u64_in(0, 2_147_483_647),
		length: Fuzz.u8,
		readers: Fuzz.list(Fuzz.u8, 24),
		events: Fuzz.list(Fuzz.u8, 12),
	}.Fuzz,
	test!,
	show: |input| Str.inspect({ input, page: page_of(input) }),
}).with_goals(goals(no_tally).map(|{ name, .. }| name))

## The same property, model and saved inputs used by the standalone app and suite.
FuzzBlockReadersProperty := [].{
	target = fuzz_target
}

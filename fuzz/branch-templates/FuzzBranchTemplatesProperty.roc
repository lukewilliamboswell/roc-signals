import star.Fuzz
import star.Star
import engine.Core
import engine.Engine
import engine.EngineHost
import pf.Dom

## A branch that a row fills in from its template must do what the same branch
## does when a row mounts it as a page does (engine/design.md, "A branch in a
## row").
##
## Each walk drives one page twice. In the second, most branches also watch
## when they are seen, and an element that does has no template. After every
## click or answer both pages must show the same tree, have the same requests at
## work, find the same elements by their names, and be settled.
Item : { id : U64, n : U64 }

## One to six rows that come, go, move and change with the seed.
rows_of : U64 -> _
rows_of = |seed| Engine.Rows.distinct(
	List.from_iter((0.U64).until(1 + seed % 6)).fold(
		[],
		|held, at| {
			id = (at * (1 + seed % 5) + seed % 3) % keys
			if (held.any(|item| item.id == id)) held else held.append({ id, n: (seed // 3 + at * at) % 11 })
		},
	),
	|item| item.id.to_str(),
)

keys : U64
keys = 17

Room := [Room]

store = Engine.store(Room.Room, { list: Engine.cell(4.U64), choice: Engine.cell(1.U64), finds: Engine.cell(0.U64) }.Engine.Cells)

cells : { list : Engine.Cell(_, U64), choice : Engine.Cell(_, U64), finds : Engine.Cell(_, U64) }
cells = store.cells()

list = || cells.list.signal()

choice = || cells.choice.signal()

on_press : (U64 -> U64) -> Engine.Attr(_)
on_press = |next| Engine.on("click", Engine.does([cells.choice.update(next)]))

## A request that writes a cell when it is answered, and is kept or cancelled
## when its branch goes.
asking : [Keep, Cancel], U64 -> Engine.Elem(_)
asking = |dispose, add| Engine.watch(
	Engine.const(add),
	|_| [
		EngineHost.service_ask(
			{ kind: 1000, payload: [], handles: [], policy: { dispose, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }, local_refusal: None },
			|outcome| match outcome {
				Answered({ tag: 1, payload: [], handles: [] }) => Ok({})
				_ => Err(Refused)
			},
		),
	],
	Engine.react(|_, _| [cells.choice.update(|v| (v + add) % 1000)]),
)

answer : List(U8)
answer = [32, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]

row_name : Str -> Str
row_name = |key| "row-${key}"

tail_name : Str -> Str
tail_name = |key| "tail-${key}"

branch_name : Str, U64 -> Str
branch_name = |key, value| "branch-${key}-${(value % 2).to_str()}"

## Every name a row or a branch can have. A search for one that nothing has
## gives no command. A command doesn't say which name led to its element, so the
## fixed name `marker` stands between the two names of a branch. A branch that
## keeps its old name when the choice changes is then found on the wrong side.
names : List(Str)
names = {
	each_row = |name| List.from_iter((0.U64).until(keys)).map(|id| name(id.to_str()))
	each_row(row_name)
		.concat(each_row(|key| branch_name(key, 0)))
		.append(marker)
		.concat(each_row(|key| branch_name(key, 1)))
		.concat(each_row(tail_name))
}

marker : Str
marker = "marker"

## An element that watches when it is seen has no template.
watched : Bool -> List(Engine.Attr(_))
watched = |templates| if (templates) [] else [Engine.on_seen({ ahead: False }, Engine.does([]))]

## The page, with templates for its branches or without.
page = |templates| {
	picked = Engine.keyed(list().map2(choice(), |x, y| ((x + y) % keys).to_str()), "yes", "no")

	Engine.element(
		"main",
		[],
		[
			Engine.element("button", [Engine.on("click", Engine.does([cells.list.update(|v| (v * 7 + 5) % 1009)]))], []),
			Engine.element("button", [Engine.ref(marker), on_press(|v| (v * 5 + 3) % 1013)], []),
			Engine.element("button", [Engine.on("click", Engine.does([cells.finds.update(|v| v + 1)]))], []),
			Engine.watch_changes(cells.finds.signal(), |_| names.map(|name| Engine.command(Focus(name))), Engine.ignore({})),
			Engine.each(
				list().map2(choice(), |x, y| rows_of(x + y // 2)),
				|row| {
					n = || row.field(|item| item.n)
					Engine.element(
						"li",
						[Engine.attr_s("data-n", n().map(U64.to_str)), Engine.ref_s(row.key().map(row_name))],
						[
							Engine.when(
								n().map2(choice(), |x, y| (x + y) % 2 == 0),
								|| Engine.element(
									"div",
									[Engine.class_s(row.select(picked)), Engine.ref_s(row.key().map2(choice(), branch_name)), on_press(|v| v + 1)].concat(watched(templates)),
									[
										Engine.text_s(choice().map(U64.to_str)),
										Engine.switch(
											n().map(|x| x % 4),
											[0, 1, 2, 3],
											|case| if case == 0 {
												Engine.text_s(choice().map2(n(), |x, y| "${x.to_str()}/${y.to_str()}"))
											} else if case == 1 {
												Engine.element(
													"em",
													watched(templates),
													[
														Engine.when(choice().map(|y| y % 3 == 0), || Engine.element("i", watched(templates), [Engine.text_s(row.key())]), || Engine.text("none")),
														Engine.element("u", [Engine.attr_s("title", row.select(picked)), on_press(|v| v + 3)], []),
														asking(Keep, 1),
													],
												)
											} else if case == 2 {
												Engine.state(
													0.U64,
													|own| Engine.element(
														"button",
														[Engine.on("click", own.update(|v| v + 1))],
														[
															Engine.text_s(own.signal().map(U64.to_str)),
															Engine.when(own.signal().map(|v| v % 2 == 1), || Engine.element("s", [], [Engine.text("odd")]), || Engine.text("even")),
														],
													),
												)
											} else {
												Engine.element(
													"ol",
													watched(templates),
													[
														Engine.each(
															choice().map(rows_of),
															|item| Engine.element(
																"li",
																[],
																[
																	Engine.when(item.field(|it| it.n % 2 == 0), || Engine.element("b", watched(templates), [Engine.text_s(item.key())]), || Engine.text_s(item.field(|it| it.n.to_str()))),
																],
															),
														),
													],
												)
											},
										),
										asking(Keep, 2),
										asking(Cancel, 5),
										# With the `switch`, two sites in one branch that show something.
										Engine.when(choice().map(|y| y % 4 < 2), || Engine.element("b", watched(templates), [Engine.text("low")]), || Engine.text("high")),
										Engine.element("p", [Engine.ref_s(row.key().map(tail_name)), on_press(|v| v * 3 % 1000)], [Engine.text("tail")]),
									],
								),
								|| Engine.element(
									"span",
									[Engine.class_s(row.select(picked))].concat(watched(templates)),
									[
										Engine.text_s(n().map2(choice(), |x, y| "${x.to_str()}+${y.to_str()}")),
										Engine.remount_on(choice().map(|y| y % 2), || Engine.element("q", [], [Engine.text_s(choice().map(U64.to_str))])),
									],
								),
							),
							Engine.text("|"),
							Engine.when(
								choice().map(|y| y % 5 < 2),
								|| Engine.element(
									"footer",
									[],
									[
										Engine.when(choice().map(|y| y % 2 == 0), || Engine.element("b", watched(templates), [asking(Keep, 3)]), || Engine.text("x")),
									],
								),
								|| Engine.text(""),
							),
						],
					)
				},
			),
		],
	)
}

## What a node and all below it show.
show : Dom.Model, U64 -> Str
show = |dom, index| {
	node = Dom.node(dom, index)
	if node.kind == 2 {
		node.text
	} else if node.kind == 3 {
		"<!>"
	} else {
		"<${node.tag} ${Dom.attr_of(node, "class")}.${Dom.attr_of(node, "title")}.${Dom.attr_of(node, "data-n")}>${Str.join_with(node.kids.map(|kid| show(dom, kid)), "")}</>"
	}
}

## Where a node is: how many siblings before it show something, from the root
## down. The rest are the empty texts of nested sites, which a template has
## where a page has none. The `parent` of a node is one more than an index, and
## 0 in one that has left.
place : Dom.Model, U64 -> List(U64)
place = |dom, index| if index == dom.root {
	[]
} else {
	parent = Dom.node(dom, index).parent
	if parent == 0 {
		crash "branch-templates: a name leads to an element that is not in the page"
	}
	siblings = Dom.node(dom, parent - 1).kids
	at = siblings.find_first_index(|kid| kid == index) ?? crash "branch-templates: a parent without its child"
	place(dom, parent - 1).append(siblings.take_first(at).count_if(|kid| show(dom, kid) != ""))
}

## Every element that takes a click, in document order.
clickable : Dom.Model, U64, List({ node : U32, handler : U32 }) -> List({ node : U32, handler : U32 })
clickable = |dom, index, before| {
	held = match Dom.target(dom, index, "click", False) {
		Ok({ node, handler, .. }) => before.append({ node, handler })
		Err(_) => before
	}
	Dom.node(dom, index).kids.fold(held, |marks, kid| clickable(dom, kid, marks))
}

start = |templates| {
	driver = EngineHost.driver(Engine.program_store({ max_inflight: 200 }, || store, || page(templates)))
	(held, commands, _) = (driver.init)([])
	{ held, dom: Dom.apply(Dom.new({}), commands), found: [], event: driver.event }
}

## Every third event answers a request, when one is at work.
step = |{ held, dom, event, .. }, pick| {
	live = Core.fx_live(held)
	(next, commands, _) = if pick % 3 == 0 and !live.is_empty() {
		EngineHost.deliver_answer(held, [], [], live.get(pick // 3 % live.len()) ?? 0, answer, [])
	} else {
		marks = clickable(dom, dom.root, [])
		mark = marks.get(pick % marks.len()) ?? crash "branch-templates: nothing to click"
		event(held, [], [], mark.node, mark.handler, [])
	}
	match Core.settled(next) {
		Ok(_) => {}
		Err(why) => crash "branch-templates: not settled: ${why.note}"
	}
	applied = Dom.apply_full(dom, commands)
	found = applied.fx.fold(
		[],
		|places, command| match command {
			Ref({ target, .. }) => places.append(place(applied.dom, target))
			_ => places
		},
	)
	{ held: next, dom: applied.dom, found, event }
}

agree = |filled, mounted, after| {
	expected = show(mounted.dom, mounted.dom.root)
	got = show(filled.dom, filled.dom.root)
	if got != expected {
		crash "branch-templates: ${after}, the templates show\n${got}\nand the page\n${expected}"
	}
	if Core.fx_live(filled.held) != Core.fx_live(mounted.held) {
		crash "branch-templates: ${after}, other requests are at work"
	}
	if filled.found != mounted.found {
		crash "branch-templates: ${after}, names lead to ${Str.inspect(filled.found)} and not ${Str.inspect(mounted.found)}"
	}
}

## Walk both pages, and tell how many branches each filled in and how many
## elements the first found by name.
walk : List(U8) -> { filled : U64, mounted : U64, found : U64 }
walk = |picks| {
	var $filled = start(True)
	var $mounted = start(False)
	var $found = 0
	agree($filled, $mounted, "at the start")
	for pick in picks {
		$filled = step($filled, pick.to_u64())
		$mounted = step($mounted, pick.to_u64())
		agree($filled, $mounted, "after ${pick.to_str()}")
		$found = $found + $filled.found.len()
	}
	{ filled: filled_in($filled.held), mounted: filled_in($mounted.held), found: $found }
}

filled_in = |held| Core.work_counters(held).get(58) ?? crash "branch-templates: no count of filled branches"

Input : { picks : List(U8), long : Bool }

## A long walk must fill in branches in the first page, mostly mount them in the
## second and find some names. Otherwise it compares nothing.
test! : Input => Fuzz.Outcome
test! = |{ picks, long }| {
	Star.expect_no_leaks!(
		|| {
			seen = walk(picks)
			if long and (seen.filled < 10 or seen.mounted * 2 > seen.filled or seen.found == 0) {
				crash "branch-templates: the walk reached too little: ${Str.inspect(seen)}"
			}
		},
	)
	Fuzz.keep
}

examples : List({ name : Str, input : Input })
examples = [
	{ name: "squares", input: { picks: steps(|at| at * at * 31 + at * 7), long: True } },
	{ name: "cubes", input: { picks: steps(|at| at * at * at * 13 + at * 3 + 1), long: True } },
	# Looks for every name after each change of the branches.
	{ name: "names", input: { picks: [2, 1, 2, 1, 2, 4, 2, 5, 2, 1, 2, 7, 2, 0, 2], long: False } },
]

steps = |of| List.from_iter((0.U64).until(80)).map(|at| of(at).to_u8_wrap())

fuzz_target = Fuzz.target_with!({
	name: "branch-templates",
	examples: examples.map(|{ name, input }| Fuzz.example({ name, revision: "1", make: || input })),
	generator: Fuzz.map(Fuzz.list(Fuzz.u8, 40), |picks| { picks, long: False }),
	test!,
	show: Str.inspect,
})

## The same property, used by the standalone main and the suite.
FuzzBranchTemplatesProperty := [].{
	target = fuzz_target
}

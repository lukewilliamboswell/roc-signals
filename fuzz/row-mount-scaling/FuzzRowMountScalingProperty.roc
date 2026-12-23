import star.Fuzz
import star.Star
import engine.Core
import engine.Engine
import engine.EngineHost
import pf.Dom

## Mounting n rows, and a turn that reaches every one of them, costs
## allocator traffic in proportion to n. A first render of n rows and of 4n
## rows is measured for each kind of site: a table view whose row template
## has a text hole, one whose template is static, an `each` with a key hole,
## and, as controls, n static children and n static children with a handler
## each, and n static children mounted through `Core.mount`, the path the
## test harnesses take. Two more mount a block of n readers, texts and child
## sites, each reading two of 32 cells, which builds the index of the block
## (`engine/Readers.roc`). Three mount an `each` whose rows have one, two and
## four branches, which the rows fill in from one template for each branch.
## Three turns are measured on a table view of n and 4n rows mounted
## beforehand: one that rewrites every row (`update_all`), so every drawn
## row is marked and settled, and one that leaves every other row of 2n. The
## third changes the choice of a branch in every row of an `each`. The 4n
## case must request less than six times the bytes of the n case (a
## quadratic one requests about sixteen times), a mount must release every
## allocation it makes, a turn must leave no more live than it found, and
## the commands must grow exactly by the rows added: every row of a site
## emits the same bytes. A turn, and a row with branches, must also make the same
## number of allocations for a row at each size ([list_growths]).
##
## The repository builds this target in the development, shipping and
## both speed lowerings (`Targets.lowered_suites`), since a lost hold on a
## column or the route list has shown in some of them only.
Site : [TableViewHole, TableViewStatic, Each, Children, HandlerChildren, CoreChildren, ReadingTexts, ReadingSites, OneBranch, TwoBranches, FourBranches, RewriteTurn, RemoveTurn, SwapTurn]

Input : { site : Site, count : U64 }

ScalingRoom := [ScalingRoom]

eight = |_| { a: pair({}), b: pair({}), c: pair({}), d: pair({}) }.Engine.Cells.map(|h| h.a.concat(h.b).concat(h.c).concat(h.d))

pair = |_| { a: Engine.cell(0.U64), b: Engine.cell(0.U64) }.Engine.Cells.map(|h| [h.a, h.b])

store = Engine.store(
	ScalingRoom.ScalingRoom,
	{
		items: Engine.table(Engine.Table.empty({})),
		query: Engine.cell({ reverse: Bool.False }),
		read: { a: eight({}), b: eight({}), c: eight({}), d: eight({}) }.Engine.Cells.map(|h| h.a.concat(h.b).concat(h.c).concat(h.d)),
	}.Engine.Cells,
)

cells = store.cells()

## Every row holds 0, so each drawn row's text is the same.
rows : U64 -> Engine.Table(U64, U64)
rows = |n| Engine.Table.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: 0 }))) ?? crash "row-mount-scaling: distinct keys refused"

plain = |_query| { keep: |_, _| Bool.True, sort: |key, _| key }

table_view_program = |table, hole| Engine.program_store(
	{},
	|| store.with_initial(cells.items, table),
	|| Engine.element(
		"ul",
		[],
		[
			Engine.table_view(
				cells.items,
				{ query: cells.query.signal(), plan: plain, window: Engine.const(Engine.every_row) },
				|_key, row| if hole {
					Engine.element("li", [], [Engine.text_s(row.signal().map(U64.to_str))])
				} else {
					Engine.element("li", [], [Engine.text("x")])
				},
			),
		],
	),
)

## A table view and a button whose click is the measured turn: a rewrite of
## n rows, or a table of the odd rows of 2n, so that n rows leave the view.
## The removal is a whole table, not n keyed removes: n keyed removes
## through a decision's write have copied the rows each time (the shape of
## roc-lang/roc#13624, which `TableCore.keyed_write` works around), and the
## table-write scaling gate, not this one, holds keyed writes.
turn_program = |n, remove| Engine.program_store(
	{},
	|| store.with_initial(cells.items, rows(if (remove) 2 * n else n)),
	|| Engine.element(
		"div",
		[],
		[
			Engine.element(
				"button",
				[
					Engine.test_id("turn"),
					Engine.on(
						"click",
						Engine.does([
							cells.items.update(
								|t| if remove {
									Engine.Table.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, k| acc.append({ key: 2 * k + 1, row: 0 }))) ?? crash "row-mount-scaling: distinct keys refused"
								} else {
									t.update_all(|_, row| row + 1)
								},
							),
						]),
					),
				],
				[],
			),
			Engine.element(
				"ul",
				[],
				[
					Engine.table_view(
						cells.items,
						{ query: cells.query.signal(), plan: plain, window: Engine.const(Engine.every_row) },
						|_key, row| Engine.element("li", [], [Engine.text_s(row.signal().map(U64.to_str))]),
					),
				],
			),
		],
	),
)

## The length of the commands of one click of the button, on a page of
## `count` rows mounted outside the measurement; the measurement holds
## only the turn, and the page is dropped inside it.
measured_turn! : Input, Str => { len : U64, stats : Star.Stats }
measured_turn! = |input, label| {
	(eng, cmds, _) = if input.site == SwapTurn {
		(Core.driver(swap_program(input.count)).init)([])
	} else {
		(Core.driver(turn_program(input.count, input.site == RemoveTurn)).init)([])
	}
	dom = Dom.apply(Dom.new({}), cmds)
	button = Dom.by_attr(dom, "data-testid", "turn") ?? crash "row-mount-scaling: no button"
	target = Dom.target(dom, button, "click", Bool.True) ?? crash "row-mount-scaling: no click handler"
	{ value: len, stats } = Star.measure!(
		label,
		|| {
			(_, turn_cmds) = Core.take_cmds(Core.event(eng, target.node, target.handler, ""), [])
			turn_cmds.len()
		},
	)
	if stats.exit_live_allocs > stats.entry_live_allocs or stats.exit_live_bytes > stats.entry_live_bytes {
		crash "row-mount-scaling: ${Str.inspect(input.site)} turn over ${input.count.to_str()} rows left more live than it found: ${Str.inspect(stats)}"
	}
	{ len, stats }
}

## Keys of one width, so every row's key hole emits the same bytes.
key_text : U64 -> Str
key_text = |k| (1000000 + k).to_str()

## A list whose rows each have `count` branches. The branch depends on a cell
## that the button of [swap_program] writes.
branch_rows = |n, count| {
	other = || cells.query.signal().map(|query| query.reverse)
	Engine.element(
		"ul",
		[],
		[
			Engine.each(
				Engine.const(Engine.Rows.distinct((0.U64).until(n).fold(List.with_capacity(n), |acc, k| acc.append(key_text(k))), |s| s)),
				|row| Engine.element(
					"li",
					[],
					List.repeat(
						{},
						count,
					).map(
						|_| Engine.when(
							other(),
							|| Engine.element("em", [], [Engine.text_s(row.key())]),
							|| Engine.element("b", [], [Engine.text_s(row.key())]),
						),
					),
				),
			),
		],
	)
}

branches_program = |n, count| Engine.program_store({}, || store, || branch_rows(n, count))

swap_program = |n| Engine.program_store(
	{},
	|| store,
	|| Engine.element(
		"div",
		[],
		[
			Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.does([cells.query.set({ reverse: Bool.True })]))], []),
			branch_rows(n, 1),
		],
	),
)

each_program = |n| Engine.program(|| Engine.element("ul", [], [Engine.each(Engine.const(Engine.Rows.distinct((0.U64).until(n).fold(List.with_capacity(n), |acc, k| acc.append(key_text(k))), |s| s)), |row| Engine.element("li", [], [Engine.text_s(row.key())]))]))

children_program = |n, handler| Engine.program(
	|| Engine.element(
		"ul",
		[],
		(0.U64).until(n).fold(
			List.with_capacity(n),
			|acc, _| acc.append(Engine.element("li", if (handler) [Engine.on_click(Engine.does([]))] else [], [Engine.text("x")])),
		),
	),
)

## n readers in one block: texts, or child sites with a text below each.
readers_program = |n, sites_of| Engine.program_store(
	{},
	|| store,
	|| Engine.element(
		"ul",
		[],
		(0.U64).until(n).fold(
			List.with_capacity(n),
			|acc, k| {
				cell = |at| (cells.read.get(at % 32) ?? crash "row-mount-scaling: 32 cells").signal()
				value = cell(k).map2(cell(k // 32 + 1), |x, y| x + y).map(U64.to_str)
				acc.append(Engine.element("li", [], [if (sites_of) Engine.derive(value, |inner| Engine.text_s(inner)) else Engine.text_s(value)]))
			},
		),
	),
)

## n static children mounted by `Core.mount`, which reaches `mount_elem`
## from another caller than a program's mount: a block borrowed on this
## path once made the harnesses' mount of n children quadratic while a
## program's stayed linear.
core_children_len : U64 -> U64
core_children_len = |n| {
	(_, cmds) = Core.take_cmds(Core.mount(Core.element("ul", [], (0.U64).until(n).fold(List.with_capacity(n), |acc, _| acc.append(Core.element("li", [], [Core.text("x")]))))), [])
	cmds.len()
}

## The length of the first render's commands. Everything else the mount
## built is dropped before it returns.
mount_len : Input -> U64
mount_len = |{ site, count }| match site {
	TableViewHole => init_len(table_view_program(rows(count), True))
	TableViewStatic => init_len(table_view_program(rows(count), False))
	Each => init_len(each_program(count))
	Children => init_len(children_program(count, False))
	HandlerChildren => init_len(children_program(count, True))
	CoreChildren => core_children_len(count)
	ReadingTexts => init_len(readers_program(count, False))
	ReadingSites => init_len(readers_program(count, True))
	OneBranch => init_len(branches_program(count, 1))
	TwoBranches => init_len(branches_program(count, 2))
	FourBranches => init_len(branches_program(count, 4))
	RewriteTurn | RemoveTurn | SwapTurn => crash "row-mount-scaling: a turn is measured by measured_turn!"
}

init_len = |program| {
	(_, cmds, _) = (EngineHost.driver(program).init)([])
	cmds.len()
}

is_turn : Site -> Bool
is_turn = |site| [RewriteTurn, RemoveTurn, SwapTurn].contains(site)

measured! : Input, Str => { len : U64, stats : Star.Stats }
measured! = |input, label| if is_turn(input.site) {
	measured_turn!(input, label)
} else {
	{ value: len, stats } = Star.measure!(label, || mount_len(input))
	if stats.entry_live_allocs != stats.exit_live_allocs or stats.entry_live_bytes != stats.exit_live_bytes {
		crash "row-mount-scaling: ${Str.inspect(input.site)} mount of ${input.count.to_str()} rows kept allocations past its return: ${Str.inspect(stats)}"
	}
	{ len, stats }
}

## The ratio the 4n case's requested bytes must stay below. Not five: a
## hash table that grows by steps (the table's rows, an `each`'s key
## index) puts linear work anywhere from four to eight times the bytes
## at 4n, as n and 4n fall between its steps, and specialized builds
## request 5.0 to 5.3 times for `insert`, `put` and `apply` into an
## empty table and an `each` of 100 rows. A copy of everything on
## every write requests about sixteen.
bound : U64
bound = 6

## How many allocations the last rows may make above their share. A table of
## keys makes itself new when it grows, and does so more often between some sizes than
## between others. Each row's own allocations stay the same at every size.
list_growths : I64
list_growths = 16

test! : Input => Fuzz.Outcome
test! = |input| {
	# A turn that changes anything adds a fixed few bytes to its batch, and
	# one on no rows changes nothing, so a turn's commands are compared at
	# n, 2n and 4n rows: the rows from 2n to 4n add twice those from n to 2n.
	# A mount's batch at no rows is its fixed part, but not where the rows have
	# branches: a branch's template is sent when the first row shows it.
	uneven = is_turn(input.site) or [OneBranch, TwoBranches, FourBranches].contains(input.site)
	small = measured!(input, "small")
	large = measured!({ ..input, count: input.count * 4 }, "large")
	linear = if uneven {
		middle = measured!({ ..input, count: input.count * 2 }, "middle")
		first = middle.stats.allocs.to_i64_wrap() - small.stats.allocs.to_i64_wrap()
		second = large.stats.allocs.to_i64_wrap() - middle.stats.allocs.to_i64_wrap()
		if second > 2 * first + list_growths {
			crash "row-mount-scaling: ${Str.inspect(input.site)} made ${first.to_str()} allocations for the rows from ${input.count.to_str()} to twice as many, and ${second.to_str()} for twice as many rows after those"
		}
		large.len - middle.len == 2 * (middle.len - small.len)
	} else {
		empty = measured!({ ..input, count: 0 }, "empty")
		large.len - empty.len == 4 * (small.len - empty.len)
	}
	if !linear {
		crash "row-mount-scaling: ${Str.inspect(input.site)} commands for ${(input.count * 4).to_str()} rows (${large.len.to_str()} bytes) do not grow by the same bytes per row as those for ${input.count.to_str()} (${small.len.to_str()} bytes)"
	}
	if large.stats.requested_bytes >= small.stats.requested_bytes * bound {
		crash "row-mount-scaling: ${Str.inspect(input.site)} over ${(input.count * 4).to_str()} rows requested ${large.stats.requested_bytes.to_str()} bytes, at least ${bound.to_str()} times the ${small.stats.requested_bytes.to_str()} of ${input.count.to_str()} rows"
	}
	Fuzz.keep
}

sites : List(Site)
sites = [TableViewHole, TableViewStatic, Each, Children, HandlerChildren, CoreChildren, ReadingTexts, ReadingSites, OneBranch, TwoBranches, FourBranches, RewriteTurn, RemoveTurn, SwapTurn]

fuzz_target = Fuzz.target_with!({
	name: "row-mount-scaling",
	examples: sites.map(|site| [100.U64, 500, 2000].map(|count| Fuzz.example({ name: "${Str.inspect(site)}-${count.to_str()}", revision: "1", make: || { site, count } }))).join(),
	generator: {
		site: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 14 {
				0 => TableViewHole
				1 => TableViewStatic
				2 => Each
				3 => Children
				4 => HandlerChildren
				5 => CoreChildren
				6 => ReadingTexts
				7 => ReadingSites
				8 => RewriteTurn
				9 => RemoveTurn
				10 => OneBranch
				11 => TwoBranches
				12 => FourBranches
				_ => SwapTurn
			},
		),
		count: Fuzz.u64_in(1, 2000),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzRowMountScalingProperty := [].{
	target = fuzz_target
}

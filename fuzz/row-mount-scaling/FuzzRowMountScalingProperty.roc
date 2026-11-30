import star.Fuzz
import star.Star
import engine.Engine
import engine.EngineHost

## Mounting n rows costs allocator traffic in proportion to n. A first
## render of n rows and of 4n rows is measured for each kind of site: a
## table view whose row template has a text hole, one whose template is
## static, an `each` with a key hole, and, as controls, n static children
## and n static children with a handler each. The 4n mount must request
## less than six times the bytes of the n mount (a quadratic mount requests
## about sixteen times), every allocation a mount makes must be released
## when it returns, and the commands must grow exactly by the rows added:
## every row of a site emits the same bytes.
##
## The repository builds this target in the development, shipping and
## both speed lowerings (`Targets.lowered_suites`), since a lost hold on a
## column or the route list has shown in some of them only.
Site : [TableViewHole, TableViewStatic, Each, Children, HandlerChildren]

Input : { site : Site, count : U64 }

ScalingRoom := [ScalingRoom]

store = Engine.store(ScalingRoom.ScalingRoom, { items: Engine.table(Engine.Table.empty({})), query: Engine.cell({ reverse: Bool.False }) }.Engine.Cells)

cells = store.cells()

## Every row holds 0, so each drawn row's text is the same.
rows : U64 -> Engine.Table(U64, U64)
rows = |n| Engine.Table.from_list((0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: 0 }))) ?? crash "row-mount-scaling: distinct keys refused"

plain = |_query| Engine.sort_by({ keep: |_, _| Bool.True, sort: |key, _| key })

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

## Keys of one width, so every row's key hole emits the same bytes.
key_text : U64 -> Str
key_text = |k| (1000000 + k).to_str()

each_program = |n| Engine.program(|| Engine.element("ul", [], [Engine.each(Engine.const((0.U64).until(n).fold(List.with_capacity(n), |acc, k| acc.append(key_text(k)))), |s| s, |row| Engine.element("li", [], [Engine.text_s(row.key())]))]))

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

## The length of the first render's commands. Everything else the mount
## built is dropped before it returns.
mount_len : Input -> U64
mount_len = |{ site, count }| match site {
	TableViewHole => init_len(table_view_program(rows(count), True))
	TableViewStatic => init_len(table_view_program(rows(count), False))
	Each => init_len(each_program(count))
	Children => init_len(children_program(count, False))
	HandlerChildren => init_len(children_program(count, True))
}

init_len = |program| {
	(_, cmds, _) = (EngineHost.driver(program).init)([])
	cmds.len()
}

measured! : Input, Str => { len : U64, stats : Star.Stats }
measured! = |input, label| {
	{ value: len, stats } = Star.measure!(label, || mount_len(input))
	if stats.entry_live_allocs != stats.exit_live_allocs or stats.entry_live_bytes != stats.exit_live_bytes {
		crash "row-mount-scaling: ${Str.inspect(input.site)} mount of ${input.count.to_str()} rows kept allocations past its return: ${Str.inspect(stats)}"
	}
	{ len, stats }
}

## The ratio the 4n mount's requested bytes must stay below.
bound : U64
bound = 6

test! : Input => Fuzz.Outcome
test! = |input| {
	empty = measured!({ ..input, count: 0 }, "empty")
	small = measured!(input, "small")
	large = measured!({ ..input, count: input.count * 4 }, "large")
	if large.len - empty.len != 4 * (small.len - empty.len) {
		crash "row-mount-scaling: ${Str.inspect(input.site)} commands for ${(input.count * 4).to_str()} rows are not four times those for ${input.count.to_str()}"
	}
	if large.stats.requested_bytes >= small.stats.requested_bytes * bound {
		crash "row-mount-scaling: ${Str.inspect(input.site)} mount of ${(input.count * 4).to_str()} rows requested ${large.stats.requested_bytes.to_str()} bytes, at least ${bound.to_str()} times the ${small.stats.requested_bytes.to_str()} of ${input.count.to_str()} rows"
	}
	Fuzz.keep
}

sites : List(Site)
sites = [TableViewHole, TableViewStatic, Each, Children, HandlerChildren]

fuzz_target = Fuzz.target_with!({
	name: "row-mount-scaling",
	examples: sites.map(|site| [1.U64, 500, 2000].map(|count| Fuzz.example({ name: "${Str.inspect(site)}-${count.to_str()}", revision: "1", make: || { site, count } }))).join(),
	generator: {
		site: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 5 {
				0 => TableViewHole
				1 => TableViewStatic
				2 => Each
				3 => Children
				_ => HandlerChildren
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

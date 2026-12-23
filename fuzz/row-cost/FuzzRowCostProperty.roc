import star.Fuzz
import star.Star
import engine.Engine
import engine.EngineHost

## What one more row of a list costs to mount: a row with one text, and the same
## row with a part that only some rows show. An app has thousands of rows, so
## a branch in each must not cost what a view of its own does.
##
## Each example mounts a page with a list and the same page with twice the
## rows, in the regions `mount <part> <count>`. `Scaling.mount_limits` keeps the
## limits and judges the difference, as it does for `mount-cost`. The rows aren't
## in that gate, and have a store of a type of their own: a specialized build
## gives every view of one type the size of the largest kind among them, so a
## list would change what an element costs there.
Example : [Row, RowWithBranch]

Shelf := [Shelf]

store = Engine.store(Shelf.Shelf, { count: Engine.cell(0.U64), other: Engine.cell(0.U64) }.Engine.Cells)

copies : U64
copies = 32

Item : { name : Str, late : Bool }

## A page with one list of `count` rows, which all show the same. It counts in a
## `while`, because a loop over a range can allocate for each number (see
## "Compiler Limitations" in design.md).
list = |count, shown| {
	var $items = List.with_capacity(count)
	while $items.len() < count {
		$items = $items.append({ name: "name", late: True })
	}
	items : List(Item)
	items = $items
	rows = Engine.Rows.by_position(items)
	|| Engine.element("ul", [], [Engine.each(Engine.const(rows), |row| Engine.element("li", [], shown(row)))])
}

named = |row| [Engine.text_s(row.field(|item| item.name))]

## What a row shows with a badge that only some rows have.
marked : Engine.RowRef(ctx, Item) -> List(Engine.Elem(Engine.Row(ctx, Item)))
marked = |row| [
	Engine.text_s(row.field(|item| item.name)),
	Engine.when(row.field(|item| item.late), || Engine.element("b", [], [Engine.text("late")]), || Engine.text("")),
]

## Mount one page as the host does, in a region of its own, and answer its
## command bytes.
mounted! = |region, view| {
	driver = EngineHost.driver(Engine.program_store({}, || store, view))
	measurement = Star.start_measure!(region)
	(_, commands, _) = (driver.init)([])
	_stats = measurement.finish!()
	commands.len()
}

compare! = |part, shown| {
	small = mounted!("mount ${part} ${copies.to_str()}", list(copies, shown))
	large = mounted!("mount ${part} ${(2 * copies).to_str()}", list(2 * copies, shown))
	if large <= small or (large - small) % copies != 0 {
		crash "row-cost ${part}: commands differ: ${copies.to_str()} more took ${small.to_str()} command bytes to ${large.to_str()}, not the same number each"
	}
}

test! : Example => Fuzz.Outcome
test! = |example| {
	match example {
		Row => compare!("row", named)
		RowWithBranch => compare!("row-with-branch", marked)
	}
	Fuzz.keep
}

fuzz_target = Fuzz.target_with!({
	name: "row-cost",
	examples: [
		Fuzz.example({ name: "row", revision: "1", make: || Row }),
		Fuzz.example({ name: "row-with-branch", revision: "1", make: || RowWithBranch }),
	],
	generator: Fuzz.map(Fuzz.u8, |byte| if (byte % 2 == 0) Row else RowWithBranch),
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzRowCostProperty := [].{
	target = fuzz_target
}

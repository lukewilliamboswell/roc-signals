import star.Fuzz
import star.Star
import engine.Engine
import engine.EngineHost

## What one more part of a view costs to mount: an element, an attribute, a
## fixed text, a text that reads a value and a handler.
##
## A scaling gate asks how a cost grows, and passes a view that asks for
## 200 KB as long as each one does. This one holds the cost itself. Each
## example mounts a page and the same page with more of one part, in the
## regions `mount <part> <count>`, named with how many of the part each
## holds. The part's cost is the difference over the parts added, so what a
## page costs once is left out.
##
## The limits on allocations and requested bytes depend on how the build is
## lowered, so `Scaling.mount_limits` keeps them and judges them from the
## report. The commands do not, so the example checks here that each part
## adds the same command bytes as the first one did.
Part : [Element, Attribute, FixedText, ReadText, Handler]

## Two pages with `few` and `many` of a part, which differ in nothing else.
Pages(ctx) : { fewer : (() -> Engine.Elem(ctx)), more : (() -> Engine.Elem(ctx)), few : U64, many : U64 }

Room := [Room]

store = Engine.store(Room.Room, { count: Engine.cell(0.U64), other: Engine.cell(0.U64) }.Engine.Cells)

## The type is given so that Roc 0.1.0 makes the store once. Left open, it is
## made again at each use of `cells` (see "Compiler Limitations" in design.md),
## which would be taken for the cost of a read text.
cells : { count : Engine.Cell(_, U64), other : Engine.Cell(_, U64) }
cells = store.cells()

copies : U64
copies = 32

## A page of `count` parts. It counts in a `while`: a loop over a range can
## allocate for each number (see "Compiler Limitations" in design.md), which
## would be taken for the part's cost.
page = |count, part| || {
	var $parts = List.with_capacity(count)
	while $parts.len() < count {
		$parts = $parts.append(part())
	}
	Engine.element("main", [], $parts)
}

pages = |part| match part {
	Element => { fewer: page(copies, || Engine.element("p", [], [])), more: page(2 * copies, || Engine.element("p", [], [])), few: copies, many: 2 * copies }
	Attribute => {
		fewer: page(copies, || Engine.element("p", [Engine.attr("data-a", "1"), Engine.attr("data-b", "2")], [])),
		more: page(copies, || Engine.element("p", [Engine.attr("data-a", "1"), Engine.attr("data-b", "2"), Engine.attr("data-c", "3"), Engine.attr("data-d", "4"), Engine.attr("data-e", "5"), Engine.attr("data-f", "6")], [])),
		few: 2 * copies,
		many: 6 * copies,
	}
	FixedText => { fewer: page(copies, || Engine.text("text")), more: page(2 * copies, || Engine.text("text")), few: copies, many: 2 * copies }
	ReadText => { fewer: page(copies, || Engine.text_s(cells.count.signal().map(U64.to_str))), more: page(2 * copies, || Engine.text_s(cells.count.signal().map(U64.to_str))), few: copies, many: 2 * copies }
	Handler => {
		fewer: page(copies, || Engine.element("p", [], [])),
		more: page(copies, || Engine.element("p", [Engine.on("click", Engine.does([]))], [])),
		few: 0,
		many: copies,
	}
}

name_of : Part -> Str
name_of = |part| match part {
	Element => "element"
	Attribute => "attribute"
	FixedText => "fixed-text"
	ReadText => "read-text"
	Handler => "handler"
}

## Mount one page as the host does, in a region of its own, and answer its
## command bytes.
mounted! : Str, (() -> Engine.Elem(_)) => U64
mounted! = |region, view| {
	driver = EngineHost.driver(Engine.program_store({}, || store.with_initial(cells.count, 0), view))
	measurement = Star.start_measure!(region)
	(_, commands, _) = (driver.init)([])
	_stats = measurement.finish!()
	commands.len()
}

test! : Part => Fuzz.Outcome
test! = |part| {
	name = name_of(part)
	{ fewer, more, few, many } = pages(part)
	added = many - few
	small = mounted!("mount ${name} ${few.to_str()}", fewer)
	large = mounted!("mount ${name} ${many.to_str()}", more)
	if large <= small or (large - small) % added != 0 {
		crash "mount-cost ${name}: commands differ: ${added.to_str()} more took ${small.to_str()} command bytes to ${large.to_str()}, not the same number each"
	}
	Fuzz.keep
}

parts : List(Part)
parts = [Element, Attribute, FixedText, ReadText, Handler]

fuzz_target = Fuzz.target_with!({
	name: "mount-cost",
	examples: parts.map(|part| Fuzz.example({ name: name_of(part), revision: "1", make: || part })),
	generator: Fuzz.map(Fuzz.u8, |byte| parts.get(byte.to_u64() % parts.len()) ?? Element),
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzMountCostProperty := [].{
	target = fuzz_target
}

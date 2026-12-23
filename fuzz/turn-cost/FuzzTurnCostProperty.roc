import star.Fuzz
import star.Star
import engine.Engine
import harness.EngineTurn

## What one turn that writes a plain cell pays for the page around the one text
## that reads it: for a state between the page and the text, and for another
## text in the block of that state, which the write doesn't change. A row of a
## table has both, so a turn that changes many rows pays them for each row.
##
## Each example takes the same turns on two pages that differ in the number of
## one part, in the regions `mount <part> <count>`. `Scaling.mount_limits` keeps
## the limits and judges the difference, as it does for `mount-cost`. That gate
## is in another suite, because in a specialized build the types of one
## example change what another one costs.
Example : [Layers, Beside]

Passage := [Passage]

store = Engine.store(Passage.Passage, { count: Engine.cell(0.U64), other: Engine.cell(0.U64) }.Engine.Cells)

## The type is given so that Roc 0.1.0 makes the store once (see "Compiler
## Limitations" in design.md).
cells : { count : Engine.Cell(_, U64), other : Engine.Cell(_, U64) }
cells = store.cells()

turns : U64
turns = 8

shown = || cells.count.signal().map(U64.to_str)

## Take the turns, after one that leaves the page as any later turn finds it, in
## the region of `count` times `part`: how many each turn meets.
turned! : { part : Str, count : U64 }, Engine.Elem(_) => {}
turned! = |{ part, count }, view| {
	program = Engine.program_store(
		{},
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
	var $page = EngineTurn.mount(program, { before: ["turn"], aimed: "turn" })
	var $left = turns
	measurement = Star.start_measure!("mount ${part} ${(turns * count).to_str()}")
	while $left > 0 {
		$page = EngineTurn.turn($page)
		$left = $left - 1
	}
	_stats = measurement.finish!()
	if EngineTurn.work($page).evals != 1 {
		crash "turn-cost ${part}: a turn did not evaluate its one reader"
	}
}

## The text that the turn changes, with `count` others that read the state.
beside = |count| Engine.state(
	0.U64,
	|own| Engine.element("p", [], [Engine.text_s(shown().lift())].concat(List.repeat(Engine.text_s(own.signal().map(U64.to_str)), count))),
)

test! : Example => Fuzz.Outcome
test! = |example| match example {
	Layers => {
		turned!({ part: "turn-state", count: 0 }, Engine.text_s(shown()))
		turned!(
			{ part: "turn-state", count: 3 },
			Engine.state(0.U64, |_| Engine.state(0.U64, |_| Engine.state(0.U64, |_| Engine.text_s(shown().lift().lift().lift())))),
		)
		Fuzz.keep
	}
	Beside => {
		turned!({ part: "turn-beside", count: 8 }, beside(8))
		turned!({ part: "turn-beside", count: 40 }, beside(40))
		Fuzz.keep
	}
}

fuzz_target = Fuzz.target_with!({
	name: "turn-cost",
	examples: [
		Fuzz.example({ name: "turn-state", revision: "1", make: || Layers }),
		Fuzz.example({ name: "turn-beside", revision: "1", make: || Beside }),
	],
	generator: Fuzz.map(Fuzz.u8, |byte| if (byte % 2 == 0) Layers else Beside),
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzTurnCostProperty := [].{
	target = fuzz_target
}

import star.Fuzz
import engine.Core
import engine.Engine
import engine.Sig
import engine.SignalCore

## The algebra of keyed selections in signals, and the rows one key's
## change wakes.
##
## A part is a constant, an ordinary reading of some signature bits, or a
## row's reading of a one-key selection whose selection reads some bits.
## Two parts are combined by `map`, `map2`, an interpolation, `lift` or
## `lift_row`. The rules, against a model written from engine/design.md:
##
## - no combination loses a read: the result's whole signature (its
##   ordinary mask and its selection's) is the union of its parts';
## - `map`, and `map2` or an interpolation beside a constant, keep a lone
##   selection as the selection, with no ordinary mask;
## - `map2` or an interpolation of a selection with another varying part
##   folds the selection into the ordinary mask;
## - `lift` and `lift_row` fold a selection into the ordinary mask: a
##   selection belongs to the rows of the site it was read in.
##
## Then a session of selected keys (one of four rows, or none) over an
## `each`: each change evaluates exactly the rows of the key it leaves and
## the key it selects, and none when the key is the same.

## A part of a combination.
Part : [Constant, Reading(Sig.Mask), Chosen(Sig.Mask)]

## How two parts are combined.
Combinator : [Map, Map2, Interpolate, Lift, LiftRow]

Input : { lhs : Part, rhs : Part, combinator : Combinator, keys : List(U8) }

## The row context the parts are read in.
Ctx : Core.Row(Core.Root({}), {})

## A part as a signal of the row: a selection is the row's reading of a
## one-key selection of what `bits` names.
signal_of : Part -> Engine.Signal(Ctx, Str)
signal_of = |part| match part {
	Constant => Engine.const("c")
	Reading(bits) => SignalCore.varying({ mask: bits, read: |_| "r", sel: NoSel })
	Chosen(bits) => Engine.keyed(SignalCore.varying({ mask: bits, read: |_| "k", sel: NoSel }), "yes", "no").select()
}

## The bits a part reads, ordinary or through its selection.
bits_of : Part -> Sig.Mask
bits_of = |part| match part {
	Constant => Sig.empty
	Reading(bits) | Chosen(bits) => bits
}

## What the model says a combination keeps: its ordinary mask and its
## selection's, or `Fixed` for a constant.
Shape : [Fixed, Varying({ mask : Sig.Mask, selection : Sig.Mask })]

shape_of : Engine.Signal(c, a) -> Shape
shape_of = |signal| match SignalCore.representation(signal) {
	Constant(_) => Fixed
	Reading(value) => Varying({
		mask: value.mask,
		selection: match value.sel {
			Sel(bits, _) => bits
			NoSel => Sig.empty
		},
	})
}

## The model's shape of one part.
part_shape : Part -> Shape
part_shape = |part| match part {
	Constant => Fixed
	Reading(bits) => Varying({ mask: bits, selection: Sig.empty })
	Chosen(bits) => Varying({ mask: Sig.empty, selection: bits })
}

## The model's shape of two parts joined by `map2` or an interpolation.
joined : Part, Part -> Shape
joined = |lhs, rhs| match (part_shape(lhs), part_shape(rhs)) {
	(Fixed, Fixed) => Fixed
	(Fixed, Varying(one)) | (Varying(one), Fixed) => Varying(one)
	(Varying(_), Varying(_)) => Varying({ mask: Sig.mask_or(bits_of(lhs), bits_of(rhs)), selection: Sig.empty })
}

## The model's shape of a part lifted below its context.
lifted : Part -> Shape
lifted = |part| match part_shape(part) {
	Fixed => Fixed
	Varying(_) => Varying({ mask: bits_of(part), selection: Sig.empty })
}

## Check the algebra for one combination.
check_algebra : Input -> {}
check_algebra = |{ lhs, rhs, combinator, .. }| {
	left = signal_of(lhs)
	right = signal_of(rhs)
	(got, want) = match combinator {
		Map => (shape_of(left.map(|text| "${text}!")), part_shape(lhs))
		Map2 => (shape_of(left.map2(right, |a, b| "${a}${b}")), joined(lhs, rhs))
		Interpolate => (shape_of("<${left}|${right}>"), joined(lhs, rhs))
		Lift => (shape_of(left.lift()), lifted(lhs))
		LiftRow => {
			inner : Engine.Signal(Core.Row(Ctx, {}), Str)
			inner = left.lift_row()
			(shape_of(inner), lifted(lhs))
		}
	}
	if got != want {
		crash "selection-algebra: ${Str.inspect(combinator)} of ${Str.inspect(lhs)} and ${Str.inspect(rhs)} is ${Str.inspect(got)}, but the model says ${Str.inspect(want)}"
	}
	whole = match got {
		Fixed => Sig.empty
		Varying({ mask, selection }) => Sig.mask_or(mask, selection)
	}
	read = match combinator {
		Map | Lift | LiftRow => bits_of(lhs)
		Map2 | Interpolate => Sig.mask_or(bits_of(lhs), bits_of(rhs))
	}
	if whole != read {
		crash "selection-algebra: ${Str.inspect(combinator)} of ${Str.inspect(lhs)} and ${Str.inspect(rhs)} reads ${Str.inspect(whole)}, not ${Str.inspect(read)}"
	}
	{}
}

## The keys of the `each` the session draws.
row_keys : List(Str)
row_keys = ["a", "b", "c", "d"]

## The selected key a byte names: one of the rows, one no row has, or none.
choice_of : U8 -> [Selected(Str), Unselected]
choice_of = |byte| match byte % 6 {
	0 | 1 | 2 | 3 => Selected(row_keys.get((byte % 6).to_u64()) ?? "a")
	4 => Selected("z")
	_ => Unselected
}

## How many rows a change from `held` to `now` wakes, by the model.
woken : [Selected(Str), Unselected], [Selected(Str), Unselected] -> U64
woken = |held, now|
	if held == now {
		0
	} else {
		[held, now].keep_oks(
			|choice| match choice {
				Selected(key) if row_keys.contains(key) => Ok(key)
				_ => Err(Outside)
			},
		).len()
	}

## Run a session of selected keys, checking the rows each change wakes.
check_session : List(U8) -> {}
check_session = |keys| {
	page = Core.state(
		Unselected,
		|chosen| Core.element(
			"div",
			[Core.on("input", chosen.set_value(|_, payload| if (payload == "-") Unselected else Selected(payload)))],
			[Core.each(Core.const(Core.Rows.distinct(row_keys, |key| key)), |row| Core.element("li", [Core.class_s(row.select(Core.keyed_maybe(chosen.signal(), "on", "")))], []))],
		),
	)
	var $app = Core.mount(page)
	var $held = Unselected
	for byte in keys {
		now = choice_of(byte)
		payload = match now {
			Selected(key) => key
			Unselected => "-"
		}
		before = Core.evals($app)
		next = Core.event($app, 1, 0, payload)
		evals = Core.evals(next) - before
		if evals != woken($held, now) {
			crash "selection-algebra: a change of the selected key from ${Str.inspect($held)} to ${Str.inspect(now)} evaluated ${evals.to_str()} rows, not ${woken($held, now).to_str()}"
		}
		if Core.settled(next).is_err() {
			crash "selection-algebra: the engine is not settled after selecting ${Str.inspect(now)}"
		}
		$app = next
		$held = now
	}
	{}
}

test : Input -> Fuzz.Outcome
test = |input| {
	check_algebra(input)
	check_session(input.keys)
	Fuzz.keep
}

## A small signature drawn from three bits, which parts share.
any_bits : Fuzz.Generator(Sig.Mask)
any_bits = Fuzz.map(Fuzz.u64_in(1, 7), |word| { layers: word, c0: 0, c1: 0, c2: 0, c3: 0 })

any_part : Fuzz.Generator(Part)
any_part = Fuzz.map2(
	Fuzz.u64_in(0, 2),
	any_bits,
	|kind, b| match kind {
		0 => Constant
		1 => Reading(b)
		_ => Chosen(b)
	},
)

any_combinator : Fuzz.Generator(Combinator)
any_combinator = Fuzz.map(
	Fuzz.u64_in(0, 4),
	|n| match n {
		0 => Map
		1 => Map2
		2 => Interpolate
		3 => Lift
		_ => LiftRow
	},
)

example : Str, Input -> Fuzz.Example(Input)
example = |name, input| Fuzz.example({ name, revision: "1", make: || input })

## Every pair of part kinds under every combinator, with one session.
every_combination : List(Fuzz.Example(Input))
every_combination = {
	parts = [Constant, Reading(Sig.bit(0)), Chosen(Sig.bit(1)), Chosen(Sig.bit(0))]
	var $examples = []
	for lhs in parts {
		for rhs in parts {
			for how in [Map, Map2, Interpolate, Lift, LiftRow] {
				$examples = $examples.append(example("${Str.inspect(how)}-${Str.inspect(lhs)}-${Str.inspect(rhs)}", { lhs, rhs, combinator: how, keys: [] }))
			}
		}
	}
	$examples
}

fuzz_target = Fuzz.target_with({
	name: "selection-algebra",
	generator: { lhs: any_part, rhs: any_part, combinator: any_combinator, keys: Fuzz.list(Fuzz.u8, 24) }.Fuzz,
	test,
	show: Str.inspect,
	examples: every_combination.concat([
		example("one-key-session", { lhs: Constant, rhs: Constant, combinator: Map, keys: [0, 1, 1, 4, 5, 3, 5, 5, 2] }),
	]),
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzSelectionAlgebraProperty := [].{
	target = fuzz_target
}

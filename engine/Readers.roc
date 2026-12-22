import Sig

## Which readers of a block, or holes of a row template, a pass concerns,
## by position. See engine/design.md, "The index of a block's readers".
Readers :: [Each, Indexed(Box(Index))].{

	## No index: every reader is tested.
	each : Readers
	each = Each

	## The most readers that are tested one by one.
	narrow : U64
	narrow = 32

	## Index `width` readers, or none of them when they are few.
	over : U64, Sig.Mask, (U64 -> Sig.Mask) -> Readers
	over = |width, within, mask_at| if (width <= Readers.narrow) Each else Readers.build(width, within, mask_at)

	## Index `width` readers whose reads are `mask_at`, by the bits in
	## `within` alone: those a pass can carry.
	build : U64, Sig.Mask, (U64 -> Sig.Mask) -> Readers
	build = |width, within, mask_at| {
		var $reads = Sig.empty
		var $at = 0.U64
		while $at < width {
			$reads = Sig.mask_or($reads, Sig.mask_and(mask_at($at), within))
			$at = $at + 1
		}
		reads = $reads
		# How many positions each bit has, then where each bit's start.
		var $starts = List.repeat(0.U32, bits_in(reads) + 1)
		$at = 0
		while $at < width {
			mask = Sig.mask_and(mask_at($at), within)
			var $bit = bit_from(mask, 0)
			while $bit < no_bit {
				entry = rank(reads, $bit) + 1
				before = $starts.get(entry) ?? 0
				$starts = $starts.set(entry, before + 1) ?? crash "internal: Readers.build: count"
				$bit = bit_from(mask, $bit + 1)
			}
			$at = $at + 1
		}
		var $entry = 1.U64
		while $entry < $starts.len() {
			start = ($starts.get($entry) ?? 0) + ($starts.get($entry - 1) ?? 0)
			$starts = $starts.set($entry, start) ?? crash "internal: Readers.build: start"
			$entry = $entry + 1
		}
		var $positions = List.repeat(0.U32, ($starts.last() ?? 0).to_u64())
		# Filled from the last reader down, each bit's start serves as the
		# place of its next position, counted down from the end of its run.
		var $ends = List.repeat(0.U32, $starts.len())
		$entry = 1
		while $entry < $starts.len() {
			$ends = $ends.set($entry - 1, $starts.get($entry) ?? 0) ?? crash "internal: Readers.build: end"
			$entry = $entry + 1
		}
		$at = width
		while $at > 0 {
			$at = $at - 1
			mask = Sig.mask_and(mask_at($at), within)
			var $bit = bit_from(mask, 0)
			while $bit < no_bit {
				entry = rank(reads, $bit)
				to = ($ends.get(entry) ?? 0) - 1
				$ends = $ends.set(entry, to) ?? crash "internal: Readers.build: end"
				$positions = $positions.set(to.to_u64(), $at.to_u32_wrap()) ?? crash "internal: Readers.build: position"
				$bit = bit_from(mask, $bit + 1)
			}
		}
		Indexed(Box.box({ reads, starts: $starts, positions: $positions, width }))
	}

	## What a write concerns: no reader; those from `from` up to `to` of
	## `positions`; or every reader, to be tested by its mask, when there is
	## no index or finding them would cost as much.
	Selection : [Nobody, Listed({ positions : List(U32), from : U64, to : U64 }), Everybody]

	## The readers a write concerns, and `steps`, how many positions were
	## gone over to put them in order, counted where each is taken. The positions of one bit are in order
	## in the index. Those of several are merged, two runs at a time, so each
	## is gone over once for each halving of the runs, and never searched
	## for. A scan tests each reader once, so it is taken when merging and
	## visiting them is not less.
	select : Readers, Sig.Mask -> { selection : Readers.Selection, steps : U64 }
	select = |readers, write| match readers {
		Each => { selection: Everybody, steps: 0 }
		Indexed(boxed) => {
			index = Box.unbox(boxed)
			met = Sig.mask_and(index.reads, write)
			bits = bits_in(met)
			if bits == 0 {
				{ selection: Nobody, steps: 0 }
			} else if bits == 1 {
				{ from, to } = span(index, bit_from(met, 0))
				{ selection: Listed({ positions: index.positions, from, to }), steps: 0 }
			} else {
				rounds = halvings(bits)
				# Each bit has a reader, so many bits are too many before
				# their readers are counted.
				total = if (bits * (rounds + 1) >= index.width) index.width else readers_of(index, met)
				if total * (rounds + 1) >= index.width {
					{ selection: Everybody, steps: 0 }
				} else {
					{ positions, steps, .. } = merged(paired(index, met, total, bits))
					{ selection: Listed({ positions, from: 0, to: positions.len() }), steps }
				}
			}
		}
	}

	## Where a pass is: the next reader to visit, `beyond` after the last, and
	## how many of the `Listed` it has taken.
	At : { at : U64, taken : U64 }

	## The position of no reader: where a pass is after its last one.
	beyond : U64
	beyond = 0xFFFF_FFFF_FFFF_FFFF

	## The first reader to visit. `owed` is a reader to visit whatever the
	## write concerns, or `beyond` for none.
	first : Readers.Selection, U64 -> Readers.At
	first = |selection, owed| step(selection, owed, 0, 0)

	## The reader to visit after `here`.
	next : Readers.Selection, U64, Readers.At -> Readers.At
	next = |selection, owed, { at, taken }| step(selection, owed, at + 1, taken)
}

## `starts` holds, for each bit of `reads` in ascending order, where its
## positions start in `positions`, and at last where they end.
Index : { reads : Sig.Mask, starts : List(U32), positions : List(U32), width : U64 }

## Where the positions of the readers of `bit` are.
span : Index, U64 -> { from : U64, to : U64 }
span = |{ reads, starts, .. }, bit| {
	entry = rank(reads, bit)
	{ from: (starts.get(entry) ?? 0).to_u64(), to: (starts.get(entry + 1) ?? 0).to_u64() }
}

## How many positions the bits of `met` have together.
readers_of : Index, Sig.Mask -> U64
readers_of = |index, met| {
	var $total = 0.U64
	var $bit = bit_from(met, 0)
	while $bit < no_bit {
		{ from, to } = span(index, $bit)
		$total = $total + to - from
		$bit = bit_from(met, $bit + 1)
	}
	$total
}

## Positions in ascending runs: run r ends at `ends[r]`, where the next
## starts. `steps` counts each time a position was taken to make them.
Runs : { positions : List(U32), ends : List(U64), steps : U64 }

## The positions of the bits of `met`, one run for every two bits: the first
## round of a merge, taken from the index as it is.
paired : Index, Sig.Mask, U64, U64 -> Runs
paired = |index, met, total, bits| {
	var $runs = { positions: List.with_capacity(total), ends: List.with_capacity((bits + 1) // 2), steps: 0 }
	var $bit = bit_from(met, 0)
	while $bit < no_bit {
		left = span(index, $bit)
		after = bit_from(met, $bit + 1)
		right = if (after < no_bit) span(index, after) else { from: 0, to: 0 }
		$runs = joined($runs, index.positions, left, right)
		$bit = if (after < no_bit) bit_from(met, after + 1) else no_bit
	}
	$runs
}

## `runs` with one more: the ascending stretches `left` and `right` of
## `positions` as one, a position in both taken once.
joined : Runs, List(U32), { from : U64, to : U64 }, { from : U64, to : U64 } -> Runs
joined = |{ positions: made, ends, steps }, positions, left, right| {
	var $out = made
	var $steps = steps
	var $left = left.from
	var $right = right.from
	while $left < left.to or $right < right.to {
		a = if ($left < left.to) (positions.get($left) ?? 0).to_u64() else Readers.beyond
		b = if ($right < right.to) (positions.get($right) ?? 0).to_u64() else Readers.beyond
		$out = $out.append(a.min(b).to_u32_wrap())
		if a <= b {
			$left = $left + 1
			$steps = $steps + 1
		}
		if b <= a {
			$right = $right + 1
			$steps = $steps + 1
		}
	}
	end = $out.len()
	{ positions: $out, ends: ends.append(end), steps: $steps }
}

## One ascending list of the positions in `runs`, each once.
merged : Runs -> Runs
merged = |runs| {
	var $runs = runs
	while $runs.ends.len() > 1 {
		$runs = halved($runs)
	}
	$runs
}

## Every two neighbouring runs merged into one; a last run without a
## neighbour is taken as it is.
halved : Runs -> Runs
halved = |{ positions, ends, steps }| {
	var $runs = { positions: List.with_capacity(positions.len()), ends: List.with_capacity((ends.len() + 1) // 2), steps }
	var $run = 0.U64
	var $from = 0.U64
	while $run < ends.len() {
		middle = ends.get($run) ?? positions.len()
		to = ends.get($run + 1) ?? middle
		$runs = joined($runs, positions, { from: $from, to: middle }, { from: middle, to })
		$from = to
		$run = $run + 2
	}
	$runs
}

## How often `runs` runs are halved until one is left.
halvings : U64 -> U64
halvings = |runs| {
	var $left = runs
	var $rounds = 0.U64
	while $left > 1 {
		$left = ($left + 1) // 2
		$rounds = $rounds + 1
	}
	$rounds
}

expect [1.U64, 2, 3, 4, 5, 62, 320].map(halvings) == [0, 1, 2, 2, 3, 6, 9]

## Runs that share positions, an odd number of them, and an empty one.
## The first round takes all seven; the second the four and the two left.
expect merged({ positions: [1, 4, 9, 4, 5, 0, 9], ends: [3, 5, 5, 7], steps: 0 }) == { positions: [0, 1, 4, 5, 9], ends: [5], steps: 13 }

step : Readers.Selection, U64, U64, U64 -> Readers.At
step = |selection, owed, from, taken| {
	listed = match selection {
		Everybody => from
		Nobody => Readers.beyond
		Listed({ positions, from: start, to }) => if (start + taken < to) (positions.get(start + taken) ?? crash "internal: Readers.next").to_u64() else Readers.beyond
	}
	if owed >= from and owed < listed {
		{ at: owed, taken }
	} else {
		{ at: listed, taken: taken + 1 }
	}
}

## The words of a mask, in the order of their bits: 0 to 63 for the layer
## bits, 64 to 319 for the cell bits.
word_of : Sig.Mask, U64 -> U64
word_of = |mask, word| match word {
	0 => mask.layers
	1 => mask.c0
	2 => mask.c1
	3 => mask.c2
	_ => mask.c3
}

## One past the last bit of a mask.
no_bit : U64
no_bit = 320

## The lowest bit set in a mask at or after bit `from`, or `no_bit`. An
## empty word costs one test.
bit_from : Sig.Mask, U64 -> U64
bit_from = |mask, from| {
	var $word = from // 64
	var $left = if (from < no_bit) word_of(mask, $word).bitwise_and((0xFFFF_FFFF_FFFF_FFFF.U64).shl_wrap((from % 64).to_u8_wrap())) else 0
	while $left == 0 and $word < 4 {
		$word = $word + 1
		$left = word_of(mask, $word)
	}
	if $left == 0 {
		no_bit
	} else {
		# The bits below the lowest one set, counted.
		rest = $left.bitwise_and($left - 1)
		64 * $word + ones($left - rest - 1)
	}
}

## The number of bits of `reads` below bit `bit`.
rank : Sig.Mask, U64 -> U64
rank = |reads, bit| {
	last = bit // 64
	var $below = ones(word_of(reads, last).bitwise_and((1.U64).shl_wrap((bit % 64).to_u8_wrap()) - 1))
	var $word = 0.U64
	while $word < last {
		$below = $below + ones(word_of(reads, $word))
		$word = $word + 1
	}
	$below
}

bits_in : Sig.Mask -> U64
bits_in = |mask| ones(mask.layers) + ones(mask.c0) + ones(mask.c1) + ones(mask.c2) + ones(mask.c3)

## The number of bits set in a word, in a fixed number of steps.
ones : U64 -> U64
ones = |word| {
	pairs = word - word.shr_zf_wrap(1).bitwise_and(0x5555_5555_5555_5555)
	fours = pairs.bitwise_and(0x3333_3333_3333_3333) + pairs.shr_zf_wrap(2).bitwise_and(0x3333_3333_3333_3333)
	bytes = (fours + fours.shr_zf_wrap(4)).bitwise_and(0x0F0F_0F0F_0F0F_0F0F)
	sixteens = bytes + bytes.shr_zf_wrap(8)
	halves = sixteens + sixteens.shr_zf_wrap(16)
	(halves + halves.shr_zf_wrap(32)).bitwise_and(127)
}

expect [0.U64, 1, 0x8000_0000_0000_0000, 0xFFFF_FFFF_FFFF_FFFF, 0b1011].map(ones) == [0, 1, 1, 64, 3]

expect {
	ends = Sig.mask_or(Sig.mask_or(Sig.bit(0), Sig.bit(63)), Sig.mask_or(Sig.cell_bit(0), Sig.cell_bit(255)))
	[0.U64, 1, 63, 64, 65, 319, 320].map(|from| bit_from(ends, from)) == [0, 63, 63, 64, 319, 319, no_bit]
}

expect bit_from(Sig.empty, 0) == no_bit

## Every reader a pass visits, however the index answers.
visits : Readers, List(Sig.Mask), Sig.Mask, U64 -> List(U64)
visits = |index, masks, write, owed| {
	{ selection, .. } = Readers.select(index, write)
	var $out = []
	var $here = Readers.first(selection, owed)
	while $here.at < masks.len() {
		at = $here.at
		if at == owed or Sig.intersects(masks.get(at) ?? Sig.empty, write) {
			$out = $out.append(at)
		}
		$here = Readers.next(selection, owed, $here)
	}
	$out
}

scanned : List(Sig.Mask), Sig.Mask, U64 -> List(U64)
scanned = |masks, write, owed| masks.map_with_index(|mask, at| { mask, at }).keep_if(|{ mask, at }| at == owed or Sig.intersects(mask, write)).map(|{ at, .. }| at)

## The index visits what a scan does, in its order and each once, for every
## write of one, two and three of the things its readers read. Few readers
## read each thing, so the writes of several are merged, and not scanned.
expect {
	things = [Sig.bit(0), Sig.bit(5), Sig.cell_bit(0), Sig.cell_bit(63), Sig.cell_bit(64), Sig.cell_bit(200)]
	thing = |at| things.get(at % 6) ?? Sig.empty
	masks = (0.U64).until(400).fold(
		[],
		|out, at| out.append(
			match at % 40 {
				1 => thing(at // 40)
				2 => Sig.mask_or(thing(at // 40), thing(at // 57))
				3 => if (at == 163) Sig.every else thing(at // 71)
				4 => Sig.empty
				_ => Sig.cell_bit(100)
			},
		),
	)
	index = Readers.build(masks.len(), Sig.every, |at| masks.get(at) ?? Sig.empty)
	both = Readers.select(index, Sig.mask_or(thing(0), thing(1)))
	(0.U64).until(216).fold(
		match both.selection {
			Listed(_) => both.steps > 0
			_ => False
		},
		|same, n| {
			write = Sig.mask_or(thing(n), Sig.mask_or(thing(n // 6), thing(n // 36)))
			# A reader owed a visit: none, each in turn, one past the readers.
			owed = if (n % 3 == 0) Readers.beyond else n * 2
			same and visits(index, masks, write, owed) == scanned(masks, write, owed) and visits(Readers.each, masks, write, owed) == scanned(masks, write, owed)
		},
	)
}

## A bit no pass carries takes no place in the index.
expect {
	index = Readers.build(3, Sig.bit(0), |at| if (at == 1) Sig.mask_or(Sig.bit(0), Sig.bit(9)) else Sig.bit(9))
	(Readers.select(index, Sig.bit(0)).selection, Readers.select(index, Sig.bit(9)).selection) == (Listed({ positions: [1], from: 0, to: 1 }), Nobody)
}

## No reader at all.
expect Readers.select(Readers.build(0, Sig.every, |_| Sig.every), Sig.every).selection == Nobody

## A write of many cells that few readers read is merged for less than a scan
## costs, or scanned: 1,000 readers of 250 cells, of which it writes 1, 2, 8
## and 62.
expect {
	index = Readers.build(1000, Sig.every, |at| Sig.cell_bit(at % 250))
	[1.U64, 2, 8, 62].map(
		|written| {
			write = (0.U64).until(written).fold(Sig.empty, |mask, cell| Sig.mask_or(mask, Sig.cell_bit(cell)))
			{ selection, steps } = Readers.select(index, write)
			(selection == Everybody, steps)
		},
	)
		== [(False, 0), (False, 8), (False, 96), (True, 0)]
}

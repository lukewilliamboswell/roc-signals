## Read signatures and exact write sets: how the engine names what a value
## reads and what an event wrote (design.md, "Contexts, layers and cells").
##
## A layer is named by its index on the path from the root: a `state`,
## `derive`, `resource` or `each` row below a layer at index `d` takes
## index `d + 1`. Indices grow without bound: nesting is limited only by
## memory.
##
## Two representations meet. A *read signature* (`Signal.mask`, a hole's
## mask, a block's reads, the mask of a `Changed` pass) is five `U64` words
## (no heap allocation): one 64-bit word for layers and four 64-bit words
## (256 bits) for store cells. The `layers` word holds index `i` at bit
## `i % 64`. It can only over-approximate: two layers on one path share a
## bit only when their indices differ by a multiple of 64, and a shared bit
## costs an evaluation that equality pruning then discards; a reader of a
## changed layer is never skipped. While every index on every path is below
## 64 `layers` has one bit for each layer.
##
## The four cell words (`c0`..`c3`) hold the root store's cells: cell `c`
## at word `(c / 64) % 4`, bit `c % 64` (`cell_bit`). A cell is not a layer
## on any path: it has no depth, every scope reaches it, and it never shares
## a bit with a layer, so a store of any size leaves the layers' precision
## as it was. The first 256 cells of a store each have a distinct signature
## bit; cells 256 apart share a bit, at the cost of a pruned evaluation.
##
## A *write set* ([Wrote]) names the layers and the cells an event wrote
## exactly. Every decision that must be exact reads it: which site settles
## a written layer, what a site hands up, what an orphan's write may still
## touch, which tables' turns end. A refresh pass is then driven by the
## signature of what a site settles, and costs one fixed-width bitwise test
## for each reader it goes over: every one of a small block, and in a wide one
## those its index names (`engine/Readers.roc`).
##
## Everything here is pure and shares nothing with the sites, so the
## `fuzz/masks` target checks it directly against exact sets.
Sig :: [].{

	## A read signature: one 64-bit layer word and four 64-bit cell words
	## (256 exact cell bits), stored inline with zero heap allocation.
	Mask : { layers : U64, c0 : U64, c1 : U64, c2 : U64, c3 : U64 }

	## Number of distinct cell signature bits before modulo folding.
	cell_capacity : U64
	cell_capacity = 256

	## An empty read signature: no layers and no cells.
	empty : Mask
	empty = { layers: 0, c0: 0, c1: 0, c2: 0, c3: 0 }

	## Whether a read signature names at least one layer or cell bit.
	any_bit : Mask -> Bool
	any_bit = |a| a.layers.bitwise_or(a.c0).bitwise_or(a.c1).bitwise_or(a.c2).bitwise_or(a.c3) != 0

	## Whether two read signatures share at least one bit.
	intersects : Mask, Mask -> Bool
	intersects = |a, b| a.layers.bitwise_and(b.layers).bitwise_or(a.c0.bitwise_and(b.c0)).bitwise_or(a.c1.bitwise_and(b.c1)).bitwise_or(a.c2.bitwise_and(b.c2)).bitwise_or(a.c3.bitwise_and(b.c3)) != 0

	## The bitwise union of two read signatures.
	mask_or : Mask, Mask -> Mask
	mask_or = |a, b| {
		layers: a.layers.bitwise_or(b.layers),
		c0: a.c0.bitwise_or(b.c0),
		c1: a.c1.bitwise_or(b.c1),
		c2: a.c2.bitwise_or(b.c2),
		c3: a.c3.bitwise_or(b.c3),
	}

	## The bitwise intersection of two read signatures.
	mask_and : Mask, Mask -> Mask
	mask_and = |a, b| {
		layers: a.layers.bitwise_and(b.layers),
		c0: a.c0.bitwise_and(b.c0),
		c1: a.c1.bitwise_and(b.c1),
		c2: a.c2.bitwise_and(b.c2),
		c3: a.c3.bitwise_and(b.c3),
	}

	## The bits of `a` that are not set in `b`.
	without : Mask, Mask -> Mask
	without = |a, b| {
		layers: a.layers.bitwise_and(b.layers.bitwise_not()),
		c0: a.c0.bitwise_and(b.c0.bitwise_not()),
		c1: a.c1.bitwise_and(b.c1.bitwise_not()),
		c2: a.c2.bitwise_and(b.c2.bitwise_not()),
		c3: a.c3.bitwise_and(b.c3.bitwise_not()),
	}

	## An exact set of layer indices and of store cells: what an event wrote.
	## Layer index `i` is bit `i % 64` of `lo` when `i < 64`, else of
	## `hi[i / 64 - 1]`; store cell `c` is bit `c % 64` of `cells` when
	## `c < 64`, else of `more[c / 64 - 1]`. Neither list has a trailing zero
	## word, so a set whose layers and cells are all below 64 holds two empty
	## lists, and an empty set has all zero words (checked by [is_empty]).
	## `posts` records post order among the writes, which also participates in
	## structural `==`.
	##
	## Only the root settles cells, so every site hands them up untouched. The
	## root refreshes their readers by the signature (`mask_of`), in which
	## cells 256 apart share a bit, and rearms each table's next writing turn
	## by the exact cells.
	Wrote : { lo : U64, hi : List(U64), cells : U64, more : List(U64), posts : List(Posts) }

	## Posts that an event made one after another: how many to which outbox
	## (`Outbox.id`).
	Posts : { outbox : U64, count : U64 }

	## Whether the posts went to more than one outbox.
	is_mixed : List(Posts) -> Bool
	is_mixed = |posts| {
		var $at = 1.U64
		while $at < posts.len() {
			if posts.get($at).map_ok(|run| run.outbox) != posts.get($at - 1).map_ok(|run| run.outbox) {
				return True
			}
			$at = $at + 1
		}
		False
	}

	## What a `Changed` message is for. `Turn(mask)` is a pass of a turn: it
	## refreshes the readers of what `mask` names and descends only where a
	## child reads some of it. `Check` is the settle check (`Core.settled`),
	## a harness's pass over a copy of the instance: it re-evaluates every
	## hole, descends into every child whatever its reads, makes every view
	## site compare its view with one built from scratch, and asks every table
	## cell whether it was rearmed. A site that settles layers of its own (the
	## rows of an `each`) passes `Check` inward whole.
	##
	## The two are different tags so that no turn can be taken for the check:
	## a turn whose mask has every bit set is still a turn.
	Pass : [Turn(Mask), Check]

	## Whether a pass reaches a reader of `reads`: a turn when its mask
	## shares a bit with them, the check whenever they are not empty.
	meets : Pass, Mask -> Bool
	meets = |pass, reads| match pass {
		Turn(mask) => Sig.intersects(mask, reads)
		Check => Sig.any_bit(reads)
	}

	## Whether a pass goes into a block whose readers read `reads`: a turn
	## when it reaches one of them, and the check always.
	enters : Pass, Mask -> Bool
	enters = |pass, reads| match pass {
		Turn(mask) => Sig.intersects(mask, reads)
		Check => True
	}

	## A pass that also carries `bits` from here down: what a layer's site
	## hands its subtree when its own layer changed in the same pass (a
	## `derive` that recomputed, a waiting state that joins). The check
	## already carries everything.
	joined : Pass, Mask -> Pass
	joined = |pass, bits| match pass {
		Turn(mask) => Turn(Sig.mask_or(mask, bits))
		Check => Check
	}

	## The read-signature bit of layer index `index`.
	bit : U64 -> Mask
	bit = |index| { layers: wbit(index), c0: 0, c1: 0, c2: 0, c3: 0 }

	## The read-signature bit of store cell `cell` (see above).
	cell_bit : U64 -> Mask
	cell_bit = |cell| {
		b = wbit(cell)
		match cell.shr_zf_wrap(6).bitwise_and(3) {
			0 => { layers: 0, c0: b, c1: 0, c2: 0, c3: 0 }
			1 => { layers: 0, c0: 0, c1: b, c2: 0, c3: 0 }
			2 => { layers: 0, c0: 0, c1: 0, c2: b, c3: 0 }
			_ => { layers: 0, c0: 0, c1: 0, c2: 0, c3: b }
		}
	}

	## Every store cell's signature bit.
	all_cells : Mask
	all_cells = { layers: 0, c0: all_u64, c1: all_u64, c2: all_u64, c3: all_u64 }

	## Every layer's signature bit, and no cell's.
	all_layer_bits : Mask
	all_layer_bits = { layers: all_u64, c0: 0, c1: 0, c2: 0, c3: 0 }

	## The index of a new layer below the layer at `depth`.
	layer : U64 -> U64
	layer = |depth| depth + 1

	## The bit of layer index `index` that a site may strip from the reads it
	## reports above it, or empty. A site strips its own layer's bit because no
	## pass from above carries it, but a bit is shared by every index congruent
	## modulo 64: stripping it would also hide a read of an ancestor that
	## shares it, and the parent would not descend when that ancestor changes.
	## Below index 64 no layer above can share it; from 64 on the site keeps
	## it and pays an extra visit, pruned by equality, when the other layer
	## changes.
	own_bit : U64 -> Mask
	own_bit = |index| if (index < 64) Sig.bit(index) else Sig.empty

	## The signature bits of every layer strictly above index `index` on a
	## path, for a site that keeps only those (an `each` site, of its rows'
	## reads): exact below 64, every bit from 64 on (any bit may then belong to
	## an ancestor). A store cell is above every layer.
	above_bits : U64 -> Mask
	above_bits = |index| if (index < 64) { layers: wbit(index) - 1, c0: all_u64, c1: all_u64, c2: all_u64, c3: all_u64 } else Sig.every

	## Every layer bit and every cell bit. It is an ordinary mask: a turn may
	## carry it, and the settle check is `Check`, not this.
	every : Mask
	every = { layers: all_u64, c0: all_u64, c1: all_u64, c2: all_u64, c3: all_u64 }

	## The signature bits of every index from 0 to `depth`, both included
	## (every layer bit once `depth` reaches 63).
	upto : U64 -> Mask
	upto = |depth| if (depth >= 63) Sig.all_layer_bits else { layers: wbit(depth).shl_wrap(1) - 1, c0: 0, c1: 0, c2: 0, c3: 0 }

	## No layer and no cell.
	none : Wrote
	none = { lo: 0, hi: [], cells: 0, more: [], posts: [] }

	## The one layer at index `i`.
	one_layer : U64 -> Wrote
	one_layer = |i| {
		{ lo, hi } = index_words(i)
		{ lo, hi, cells: 0, more: [], posts: [] }
	}

	## The one store cell `c`.
	one_cell : U64 -> Wrote
	one_cell = |c| {
		{ lo, hi } = index_words(c)
		{ lo: 0, hi: [], cells: lo, more: hi, posts: [] }
	}

	## The `total` store cells from `first`: what a write of a group names.
	## O(total) unions, each over the words the span reaches.
	cells_span : U64, U64 -> Wrote
	cells_span = |first, total| {
		var $set = Sig.none
		var $k = 0.U64
		while $k < total {
			$set = Sig.union($set, Sig.one_cell(first + $k))
			$k = $k + 1
		}
		$set
	}

	## What a handle writes: a layer, a cell, or an outbox by its id, which is in the
	## cell of that number or in a layer. Each mounted handler holds it, so it is small,
	## and the set is made when an event writes.
	Target : [LayerAt(U64), CellAt(U64), PostAt(U64, [OfCell, OfLayer(U64)])]

	## The set of what one write to `target` writes: its layer or its cell, and the
	## post when it is an outbox.
	written_by : Target -> Wrote
	written_by = |target| match target {
		LayerAt(depth) => Sig.one_layer(depth)
		CellAt(cell) => Sig.one_cell(cell)
		PostAt(id, OfCell) => Sig.posting(Sig.one_cell(id), { outbox: id, count: 1 })
		PostAt(id, OfLayer(depth)) => Sig.posting(Sig.one_layer(depth), { outbox: id, count: 1 })
	}

	## The same set as the write of `count` posts to `outbox`.
	posting : Wrote, Posts -> Wrote
	posting = |{ lo, hi, cells, more, posts: _ }, made| { lo, hi, cells, more, posts: [made] }

	## Whether a set names no layer and no cell.
	is_empty : Wrote -> Bool
	is_empty = |a| a.lo == 0 and a.cells == 0 and a.hi.is_empty() and a.more.is_empty()

	## The union of two sets, in canonical form when both are: a word past
	## the first is the bitwise or of the two, so no trailing zero word is
	## made.
	union : Wrote, Wrote -> Wrote
	union = |a, b| {
		posts = match (a.posts.last(), b.posts.first()) {
			(Err(_), _) => b.posts
			(_, Err(_)) => a.posts
			(Ok(left), Ok(right)) if left.outbox == right.outbox =>
				a.posts.set(a.posts.len() - 1, { outbox: left.outbox, count: left.count + right.count })
					.map_ok(|merged| merged.concat(b.posts.drop_first(1)))
					?? a.posts.concat(b.posts)
			_ => a.posts.concat(b.posts)
		}
		{ lo: a.lo.bitwise_or(b.lo), hi: words_or(a.hi, b.hi), cells: a.cells.bitwise_or(b.cells), more: words_or(a.more, b.more), posts }
	}

	## The cells of a set alone, which the root keeps from an event to the end of its
	## turn: it is made again for each turn, so it is small.
	Cells : { cells : U64, more : List(U64) }

	## No cell.
	no_cells : Cells
	no_cells = { cells: 0, more: [] }

	## The cells of a set, without its layers and posts.
	only_cells : Wrote -> Cells
	only_cells = |{ cells, more, .. }| { cells, more }

	## The set that names these cells and no layer.
	of_cells : Cells -> Wrote
	of_cells = |{ cells, more }| { lo: 0, hi: [], cells, more, posts: [] }

	## The store cells of a set, without its layers, and the posts.
	cells_of : Wrote -> Wrote
	cells_of = |a| { lo: 0, hi: [], cells: a.cells, more: a.more, posts: a.posts }

	## Whether a set names layer index `i`.
	has_layer : Wrote, U64 -> Bool
	has_layer = |a, i| words_have(a.lo, a.hi, i)

	## Whether a set names store cell `c`.
	has_cell : Wrote, U64 -> Bool
	has_cell = |a, c| words_have(a.cells, a.more, c)

	## The indices of `a` below `i`: the layers above index `i` on its path,
	## and every cell (the store is above every layer), and the posts.
	below : Wrote, U64 -> Wrote
	below = |a, i| {
		w = i.shr_zf_wrap(6)
		low = wbit(i) - 1
		if w == 0 {
			{ lo: a.lo.bitwise_and(low), hi: [], cells: a.cells, more: a.more, posts: a.posts }
		} else if a.hi.len() < w {
			a
		} else {
			kept = a.hi.take_first(w)
			last = (kept.get(w - 1) ?? 0).bitwise_and(low)
			{ lo: a.lo, hi: trim(kept.set(w - 1, last) ?? crash "internal: Sig.below: word"), cells: a.cells, more: a.more, posts: a.posts }
		}
	}

	## The indices of `a` at or above `i`: index `i` and the layers below it.
	## No cell: a cell is never below a layer. No posts either.
	from : Wrote, U64 -> Wrote
	from = |a, i| {
		w = i.shr_zf_wrap(6)
		high = (wbit(i) - 1).bitwise_not()
		if w == 0 {
			{ lo: a.lo.bitwise_and(high), hi: a.hi, cells: 0, more: [], posts: [] }
		} else if a.hi.len() < w {
			Sig.none
		} else {
			var $hi = a.hi
			var $k = 0.U64
			while $k + 1 < w {
				$hi = $hi.set($k, 0) ?? crash "internal: Sig.from: word"
				$k = $k + 1
			}
			cut = ($hi.get(w - 1) ?? 0).bitwise_and(high)
			{ lo: 0, hi: trim($hi.set(w - 1, cut) ?? crash "internal: Sig.from: word"), cells: 0, more: [], posts: [] }
		}
	}

	## Whether a write set names a cell of `cells`, the signature of the cells
	## of one kind in a store. A store with none of that kind answers without
	## the write set's own signature, which costs an allocation in a build of
	## general functions.
	reaches : Wrote, Mask -> Bool
	reaches = |wrote, cells| Sig.any_bit(cells) and Sig.intersects(Sig.mask_of(wrote), cells)

	## The read signature of a write set: what a refresh pass for it tests
	## holes and children against. Its cells fold across the four cell words
	## (exact up to 256 cells, modulo 256 beyond).
	mask_of : Wrote -> Mask
	mask_of = |a| {
		layers = a.hi.fold(a.lo, |acc, w| acc.bitwise_or(w))
		var $c0 = a.cells
		var $c1 = 0.U64
		var $c2 = 0.U64
		var $c3 = 0.U64
		var $word = 1.U64
		for w in a.more {
			match $word.bitwise_and(3) {
				0 => {
					$c0 = $c0.bitwise_or(w)
				}
				1 => {
					$c1 = $c1.bitwise_or(w)
				}
				2 => {
					$c2 = $c2.bitwise_or(w)
				}
				_ => {
					$c3 = $c3.bitwise_or(w)
				}
			}
			$word = $word + 1
		}
		{ layers, c0: $c0, c1: $c1, c2: $c2, c3: $c3 }
	}

	## Fold `step` over the store cells a set names, in increasing order of
	## position. A word that names no cell costs one test; one that does costs
	## a step per bit up to its highest. The root ends a turn's tables with
	## it, so only a table cell the turn wrote is visited, whichever cells
	## share its signature bit.
	fold_cells : Wrote, state, (state, U64 -> state) -> state
	fold_cells = |a, start, step| {
		var $state = fold_word(start, { bits: a.cells, base: 0 }, step)
		var $base = 64.U64
		for word in a.more {
			$state = fold_word($state, { bits: word, base: $base }, step)
			$base = $base + 64
		}
		$state
	}

	## What the site of the layer at index `depth` does with an event's write
	## set when the event unwinds through it (design.md, "Glitch freedom and
	## ordering"). A layer the event did not write is `Untouched` and hands
	## the set up. A written layer `Waits` at its site when the event also
	## wrote a layer above it on its path, or a store cell. Otherwise it is
	## the outermost write and `Starts` the event's pass at its own site,
	## followed by a walk down the event's path for the layers written below
	## it (`walk`).
	##
	## A reader below the layer may also read the outer write, or something
	## derived from either: a `derive`, a `resource`, a row's item. Refreshed
	## for one write at a time, it would be evaluated with one new value beside
	## one old one, a pair that never held: a text would be written twice, and
	## an effect site would issue a request for it. So an event's writes are
	## settled by one pass, from the outermost. The inner layer hands its write
	## up and waits; the outermost written layer (or the root, for a cell)
	## starts the pass; and when the pass reaches the waiting layer's site, the
	## site adds its own layer to what the pass carries, for its subtree alone.
	## Order within the pass follows nesting, so every `derive` of either write
	## is recomputed before anything below it reads it, and a reader of both is
	## evaluated once.
	##
	## A layer is readable only below its own site, so nothing outside the
	## waiting layer's subtree can need it, and no reader of a sibling layer at
	## the same index is woken. A waiting layer the pass does not reach has no
	## reader in common with it: nothing in its subtree reads what the pass
	## carried. The walk that follows the pass refreshes each such layer at its
	## own site.
	at_state : Wrote, U64 -> [Untouched, Waits, Starts({ walk : Wrote })]
	at_state = |wrote, depth|
		if !Sig.has_layer(wrote, depth) {
			Untouched
		} else if !Sig.is_empty(Sig.below(wrote, depth)) {
			Waits
		} else {
			Starts({ walk: Sig.from(wrote, depth + 1) })
		}

	## What the root does with an event's write set once the event is back:
	## a pass of the cells written, when there are any (`Cells`, with their
	## signature), and then a walk down the event's path for every written
	## layer, each of which either joined that pass where it reached its site
	## or still waits. A layer written with no cell has started its own pass
	## at its site, and the walk reaches those below it.
	at_root : Wrote -> { pass : [NoPass, Cells(Mask)], walk : Wrote }
	at_root = |wrote| {
		cells = Sig.cells_of(wrote)
		{ pass: if (Sig.is_empty(cells)) NoPass else Cells(Sig.mask_of(cells)), walk: Sig.from(wrote, 0) }
	}

	## Whether a walk at the site of the layer at index `depth` goes on down
	## the event's path: while it names a layer below that one, or always when
	## it is `forced` by a browser echo, which marks a hole the walk must reach
	## at the event's target.
	walk_on : Wrote, U64, Bool -> [Further, Ends]
	walk_on = |walk, depth, forced| if (!forced and Sig.is_empty(Sig.from(walk, depth + 1))) Ends else Further

	## How many layers and cells a set names.
	count : Wrote -> U64
	count = |a| a.more.fold(a.hi.fold(popcount(a.lo) + popcount(a.cells), |acc, w| acc + popcount(w)), |acc, w| acc + popcount(w))
}

## Fold `step` over the positions `base + k` for each bit `k` set in `bits`.
fold_word : state, { bits : U64, base : U64 }, (state, U64 -> state) -> state
fold_word = |start, { bits, base }, step| {
	var $state = start
	var $bits = bits
	var $at = base
	while $bits != 0 {
		if $bits.bitwise_and(1) != 0 {
			$state = step($state, $at)
		}
		$bits = $bits.shr_zf_wrap(1)
		$at = $at + 1
	}
	$state
}

all_u64 : U64
all_u64 = 0xFFFF_FFFF_FFFF_FFFF

## The bit of layer index `index` in its word of a write set.
wbit : U64 -> U64
wbit = |index| (1.U64).shl_wrap(index.bitwise_and(63).to_u8_wrap())

## The words of a set holding index `i` alone: its low word and the rest.
index_words : U64 -> { lo : U64, hi : List(U64) }
index_words = |i| {
	w = i.shr_zf_wrap(6)
	if w == 0 {
		{ lo: wbit(i), hi: [] }
	} else {
		{ lo: 0, hi: List.repeat(0, w - 1).append(wbit(i)) }
	}
}

## The union of the words past the first of two sets.
words_or : List(U64), List(U64) -> List(U64)
words_or = |a, b| {
	if a.is_empty() {
		b
	} else if b.is_empty() {
		a
	} else {
		n = if (a.len() > b.len()) a.len() else b.len()
		var $out = List.with_capacity(n)
		var $k = 0.U64
		while $k < n {
			$out = $out.append((a.get($k) ?? 0).bitwise_or(b.get($k) ?? 0))
			$k = $k + 1
		}
		$out
	}
}

## Whether the words `lo` and `hi` of a set name index `i`.
words_have : U64, List(U64), U64 -> Bool
words_have = |lo, hi, i| {
	w = i.shr_zf_wrap(6)
	word = if (w == 0) lo else (hi.get(w - 1) ?? 0)
	word.bitwise_and(wbit(i)) != 0
}

## `hi` without its trailing zero words.
trim : List(U64) -> List(U64)
trim = |hi| {
	var $hi = hi
	while ($hi.last() ?? 1) == 0 {
		$hi = $hi.drop_last(1)
	}
	$hi
}

popcount : U64 -> U64
popcount = |m| {
	var $m = m
	var $n = 0.U64
	while $m != 0 {
		$m = $m.bitwise_and($m - 1)
		$n = $n + 1
	}
	$n
}

## A write set names layers exactly across words: index 130 is not index 66
## or index 2, though all three share signature bit 2, and the split at an
## index keeps every layer on the right side of it.
expect {
	a = Sig.union(Sig.one_layer(3), Sig.one_layer(130))
	actual = {
		holds: (Sig.has_layer(a, 130), Sig.has_layer(a, 66), Sig.has_layer(a, 2)),
		below: Sig.below(a, 130),
		from: (Sig.from(a, 4), Sig.from(a, 129), Sig.from(a, 131)),
		sig: Sig.mask_of(a),
		count: Sig.count(a),
	}
	expected = {
		holds: (Bool.True, Bool.False, Bool.False),
		below: Sig.one_layer(3),
		from: (Sig.one_layer(130), Sig.one_layer(130), Sig.none),
		sig: Sig.mask_or(Sig.bit(3), Sig.bit(130)),
		count: 2,
	}
	actual == expected
}

## A write set names cells exactly too, and the read signature keeps the first
## 256 cells distinct: cell 70 does not share a signature bit with cell 6, while
## cell 262 (256 apart) does. A group's cells are named one by one, cells stay
## with the layers above an index and never with those below it.
expect {
	a = Sig.union(Sig.one_layer(3), Sig.union(Sig.one_cell(70), Sig.cells_span(4, 3)))
	actual = {
		holds: (Sig.has_cell(a, 70), Sig.has_cell(a, 6), Sig.has_cell(a, 7), Sig.has_cell(a, 134)),
		layer: (Sig.has_layer(a, 3), Sig.has_layer(a, 6)),
		above: Sig.below(a, 3) == Sig.union(Sig.one_cell(70), Sig.cells_span(4, 3)),
		below: Sig.from(a, 3),
		sig: Sig.mask_of(a),
		count: Sig.count(a),
	}
	expected = {
		holds: (Bool.True, Bool.True, Bool.False, Bool.False),
		layer: (Bool.True, Bool.False),
		above: Bool.True,
		below: Sig.one_layer(3),
		sig: Sig.mask_or(Sig.mask_or(Sig.mask_or(Sig.bit(3), Sig.cell_bit(4)), Sig.mask_or(Sig.cell_bit(5), Sig.cell_bit(6))), Sig.cell_bit(70)),
		count: 5,
	}
	actual == expected
}

## Cells across all four 64-bit cell words (0..255) never collide in read
## signatures: e.g. cell 10 vs 74, cell 34 vs 98, cell 200 vs 8/72/136.
## Only cells 256 apart share a signature bit.
expect {
	pairs_disjoint = [
		(10.U64, 74.U64),
		(34, 98),
		(10, 138),
		(10, 202),
		(200, 8),
		(200, 72),
		(200, 136),
		(0, 64),
		(63, 127),
		(128, 192),
		(191, 255),
	].all(
		|(a, b)| !Sig.meets(Turn(Sig.mask_of(Sig.one_cell(a))), Sig.cell_bit(b))
			and !Sig.meets(Turn(Sig.mask_of(Sig.one_cell(b))), Sig.cell_bit(a))
			and Sig.meets(Turn(Sig.mask_of(Sig.one_cell(a))), Sig.cell_bit(a))
			and Sig.meets(Turn(Sig.mask_of(Sig.one_cell(b))), Sig.cell_bit(b)),
	)
	wrapped_256 = Sig.meets(Turn(Sig.mask_of(Sig.one_cell(10))), Sig.cell_bit(266))
		and Sig.meets(Turn(Sig.mask_of(Sig.one_cell(200))), Sig.cell_bit(456))
		and !Sig.meets(Turn(Sig.mask_of(Sig.one_cell(200))), Sig.cell_bit(201))
	pairs_disjoint and wrapped_256
}

## A site strips its own signature bits from the reads it reports only below
## index 64, where no layer above it can share them.
expect {
	actual = (Sig.own_bit(36), Sig.own_bit(100), Sig.above_bits(40), Sig.above_bits(104))
	actual == (Sig.bit(36), Sig.empty, Sig.mask_or({ layers: wbit(40) - 1, c0: 0, c1: 0, c2: 0, c3: 0 }, Sig.all_cells), Sig.every)
}

## The check reaches every reader that reads anything and carries every
## bit already; a turn reaches only the readers its mask shares a bit with,
## even when that mask has every bit set.
expect {
	actual = {
		check: (Sig.meets(Check, Sig.empty), Sig.meets(Check, Sig.bit(5)), Sig.meets(Check, Sig.cell_bit(200)), Sig.joined(Check, Sig.bit(5))),
		turn: (Sig.meets(Turn(Sig.bit(3)), Sig.bit(5)), Sig.meets(Turn(Sig.bit(3)), Sig.bit(67)), Sig.joined(Turn(Sig.bit(3)), Sig.bit(5))),
		every: (Sig.meets(Turn(Sig.every), Sig.empty), Sig.joined(Turn(Sig.every), Sig.bit(5)) == Check),
	}
	actual == {
		check: (Bool.False, Bool.True, Bool.True, Check),
		turn: (Bool.False, Bool.True, Turn(Sig.mask_or(Sig.bit(3), Sig.bit(5)))),
		every: (Bool.False, Bool.False),
	}
}

## A fold over a set's cells visits exactly the cells it names, in order,
## across words: cells 6, 70, 134 and 262 are four visits, and the set's
## layers are none of them.
expect {
	a = Sig.union(Sig.union(Sig.one_cell(262), Sig.one_cell(134)), Sig.union(Sig.one_cell(6), Sig.union(Sig.one_cell(70), Sig.one_layer(6))))
	actual = (Sig.fold_cells(a, [], |cells, cell| cells.append(cell)), Sig.fold_cells(Sig.one_layer(9), [], |cells, cell| cells.append(cell)))
	actual == ([6, 70, 134, 262], [])
}

## Every write set of layers 0 to 3, with and without cell 0: the layers it
## names and whether it names the cell, beside the set.
small_sets : List({ layers : List(U64), cell : Bool, wrote : Sig.Wrote })
small_sets = (0.U64).until(32).fold(
	[],
	|sets, n| {
		layers = [0, 1, 2, 3].keep_if(|i| n.shr_zf_wrap(i.to_u8_wrap()).bitwise_and(1) != 0)
		cell = n >= 16
		start = if (cell) Sig.one_cell(0) else Sig.none
		sets.append({ layers, cell, wrote: layers.fold(start, |acc, i| Sig.union(acc, Sig.one_layer(i))) })
	},
)

## At each of layers 0 to 3, over every small write set: an unwritten layer
## is untouched; a written one waits exactly when a layer above it or a cell
## was written, and otherwise starts the pass with a walk of the layers below
## it. So a set with a cell starts no pass at a layer, and one with layers
## and no cell starts exactly one, at the outermost.
expect {
	wrong = small_sets.keep_if(
		|{ layers, cell, wrote }| {
			decided = [0, 1, 2, 3].map(|depth| Sig.at_state(wrote, depth))
			expected = [0, 1, 2, 3].map(
				|depth|
					if !layers.contains(depth) {
						Untouched
					} else if cell or layers.any(|i| i < depth) {
						Waits
					} else {
						Starts({ walk: layers.keep_if(|i| i > depth).fold(Sig.none, |acc, i| Sig.union(acc, Sig.one_layer(i))) })
					},
			)
			starts = decided.keep_if(
				|d| match d {
					Starts(_) => Bool.True
					_ => Bool.False
				},
			)
			decided != expected or starts.len() != (if (cell or layers.is_empty()) 0 else 1)
		},
	)
	wrong.map(|set| set.wrote) == []
}

## Over every small write set, the root runs a pass exactly when a cell was
## written, with that cell's signature alone, and walks every written layer.
expect {
	wrong = small_sets.keep_if(
		|{ layers, cell, wrote }| {
			{ pass, walk } = Sig.at_root(wrote)
			expected_pass = if (cell) Cells(Sig.cell_bit(0)) else NoPass
			pass != expected_pass or walk != layers.fold(Sig.none, |acc, i| Sig.union(acc, Sig.one_layer(i)))
		},
	)
	wrong.map(|set| set.wrote) == []
}

## At each of layers 0 to 3, over every small write set and either echo: a
## walk goes on exactly while it names a deeper layer, or when it is forced.
expect {
	wrong = small_sets.keep_if(
		|{ layers, wrote, .. }|
			[0, 1, 2, 3].any(
				|depth| {
					deeper = layers.any(|i| i > depth)
					Sig.walk_on(wrote, depth, Bool.False) != (if (deeper) Further else Ends) or Sig.walk_on(wrote, depth, Bool.True) != Further
				},
			),
	)
	wrong.map(|set| set.wrote) == []
}

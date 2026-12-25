import Seq

## The order of a hand-ordered table: its keys in the order the app placed
## them, as chunks of at most `limit` keys, each found by a stable id.
##
## A key's chunk is found by its id in `key_chunk`, so a key is found without
## a search. The ids are stable: splitting or merging a chunk changes the id
## of only the keys that move between the two chunks, never the id of another
## chunk, so no write costs the table. `order` lists the ids in sequence
## order; a position is found by a pass over it, which is the chunk count,
## not the table. A freed id is reused by the next split.
##
## Costs, with C the chunk count (at most `4 * len / limit + 1`, because no
## two neighbouring chunks hold `limit / 2` keys or fewer between them):
## `contains` is a lookup; `insert`, `remove` and `move` are O(limit + C);
## `index_of`, `at`, `neighbours` and `compare_order` are O(limit + C);
## `slice` is O(C) plus the keys returned. Every write is in place: a
## chunk is taken out of its list before it is changed, and a key's id is
## written over in `key_chunk` rather than removed and inserted again.
PosSeq(k) :: {
	chunks : List(List(k)),
	free : List(U32),
	order : List(U32),
	key_chunk : Dict(k, U32),
	count : U64,
	limit : U64,
}.{

	## An empty sequence whose chunks hold at most `limit` keys (at least 4).
	empty : U64 -> PosSeq(k)
	empty = |limit| { chunks: [], free: [], order: [], key_chunk: Dict.empty(), count: 0, limit: limit.max(4) }

	## A sequence of `keys` in the order given, filled to three quarters of
	## `limit` so the first inserts into a chunk need not split it. The keys
	## must be distinct: the ordered table builds one only from keys its rows
	## already hold once each.
	from_list : List(k), U64 -> PosSeq(k)
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	from_list = |keys, limit0| {
		limit = limit0.max(4)
		total = keys.len()
		fill = (limit - limit // 4).min(total).max(1)
		var $chunks = List.with_capacity(total // fill + 1)
		var $order = List.with_capacity(total // fill + 1)
		var $key_chunk = Dict.with_capacity(total)
		var $start = 0
		while $start < total {
			cid = $chunks.len().to_u32_wrap()
			part = keys.sublist({ start: $start, len: fill })
			for key in part {
				$key_chunk = $key_chunk.insert(key, cid)
			}
			# TODO compiler(https://github.com/roc-lang/roc/issues/13607): use
			# `List.with_capacity(limit.min(total) + 1).concat(part)` once Roc
			# preserves capacity through `concat` (design.md, compiler limitations).
			$chunks = $chunks.append(part.reserve(limit.min(total) + 1 - part.len()))
			$order = $order.append(cid)
			$start = $start + fill
		}
		{ chunks: $chunks, free: [], order: $order, key_chunk: $key_chunk, count: total, limit }
	}

	## The number of keys.
	len : PosSeq(k) -> U64
	len = |seq| seq.count

	## The largest number of keys a chunk holds.
	limit_of : PosSeq(k) -> U64
	limit_of = |seq| seq.limit

	## The number of chunks in the sequence, for measuring.
	chunk_count : PosSeq(k) -> U64
	chunk_count = |seq| seq.order.len()

	## Whether `key` is in the sequence: one lookup.
	contains : PosSeq(k), k -> Bool
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	contains = |seq, key| seq.key_chunk.contains(key)

	## The key at `index`.
	at : PosSeq(k), U64 -> Try(k, [OutOfBounds])
	at = |seq, index|
		if index >= seq.count {
			Err(OutOfBounds)
		} else {
			var $skipped = 0
			var $found = Err(OutOfBounds)
			for cid in seq.order {
				chunk = chunk_at(seq.chunks, cid)
				size = chunk.len()
				if $found.is_err() and index < $skipped + size {
					$found = Ok(chunk.get(index - $skipped) ?? crash "internal: PosSeq.at: index")
				}
				$skipped = $skipped + size
			}
			$found
		}

	## The position of `key`, counting from 0.
	index_of : PosSeq(k), k -> Try(U64, [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	index_of = |seq, key| match seq.key_chunk.get(key) {
		Err(_) => Err(Missing)
		Ok(cid) => {
			var $before = 0
			var $done = False
			for other in seq.order {
				if !$done {
					if other == cid {
						$done = True
					} else {
						$before = $before + chunk_at(seq.chunks, other).len()
					}
				}
			}
			Ok($before + position(chunk_at(seq.chunks, cid), key))
		}
	}

	## The first key.
	first : PosSeq(k) -> Try(k, [Empty])
	first = |seq| match seq.order.first() {
		Ok(cid) => Ok(chunk_at(seq.chunks, cid).first() ?? crash "internal: PosSeq.first: an empty chunk")
		Err(_) => Err(Empty)
	}

	## The last key.
	last : PosSeq(k) -> Try(k, [Empty])
	last = |seq| match seq.order.last() {
		Ok(cid) => Ok(chunk_at(seq.chunks, cid).last() ?? crash "internal: PosSeq.last: an empty chunk")
		Err(_) => Err(Empty)
	}

	## The keys just before and just after `key`.
	neighbours : PosSeq(k), k -> Try({ before : Try(k, [First]), after : Try(k, [Last]) }, [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	neighbours = |seq, key| match seq.key_chunk.get(key) {
		Err(_) => Err(Missing)
		Ok(cid) => {
			chunk = chunk_at(seq.chunks, cid)
			at_key = position(chunk, key)
			at_chunk = order_index(seq.order, cid)
			before =
				if at_key > 0 {
					Ok(chunk.get(at_key - 1) ?? crash "internal: PosSeq.neighbours: index")
				} else if at_chunk > 0 {
					previous = seq.order.get(at_chunk - 1) ?? crash "internal: PosSeq.neighbours: order"
					Ok(chunk_at(seq.chunks, previous).last() ?? crash "internal: PosSeq.neighbours: an empty chunk")
				} else {
					Err(First)
				}
			after =
				if at_key + 1 < chunk.len() {
					Ok(chunk.get(at_key + 1) ?? crash "internal: PosSeq.neighbours: index")
				} else {
					match seq.order.get(at_chunk + 1) {
						Ok(next) => Ok(chunk_at(seq.chunks, next).first() ?? crash "internal: PosSeq.neighbours: an empty chunk")
						Err(_) => Err(Last)
					}
				}
			Ok({ before, after })
		}
	}

	## Whether `a` comes before, at or after `b`. Both must be held: the
	## callers ask only of keys they found in the sequence.
	compare_order : PosSeq(k), k, k -> [Before, Same, After]
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	compare_order = |seq, a, b| {
		ca = seq.key_chunk.get(a) ?? crash "internal: PosSeq.compare_order: a key it does not hold"
		cb = seq.key_chunk.get(b) ?? crash "internal: PosSeq.compare_order: a key it does not hold"
		if ca == cb {
			chunk = chunk_at(seq.chunks, ca)
			pa = position(chunk, a)
			pb = position(chunk, b)
			if (pa < pb) Before else if (pa > pb) After else Same
		} else {
			if (order_index(seq.order, ca) < order_index(seq.order, cb)) Before else After
		}
	}

	## The `count` keys from position `start`, clamped to the sequence.
	slice : PosSeq(k), { start : U64, count : U64 } -> List(k)
	slice = |seq, { start, count }| {
		var $out = List.with_capacity(count.min(seq.count - start.min(seq.count)))
		var $skipped = 0
		for cid in seq.order {
			if $out.len() < count {
				current = chunk_at(seq.chunks, cid)
				size = current.len()
				if $skipped + size > start {
					from = if (start > $skipped) start - $skipped else 0
					$out = $out.concat(current.sublist({ start: from, len: (count - $out.len()).min(size - from) }))
				}
				$skipped = $skipped + size
			}
		}
		$out
	}

	## The keys of the chunk at `place` in the order. A loop over the
	## chunks passes over every key and copies none, and needs no function
	## that captures what the loop reads.
	keys_in_chunk : PosSeq(k), U64 -> List(k)
	keys_in_chunk = |{ chunks, order, .. }, place| match order.get(place) {
		Ok(spot) => chunk_at(chunks, spot)
		Err(_) => []
	}

	## The keys at each of `windows`, in the order asked (`Seq.keys_at`,
	## whose costs these are).
	keys_at : PosSeq(k), List({ start : U64, count : U64 }) -> { keys : List(List(k)), passed : U64 }
	keys_at = |seq, windows| {
		chunks = seq.chunks
		order = seq.order
		Seq.read_windows({ count: seq.count, chunk: |spot| chunk_at(chunks, order.get(spot) ?? crash "internal: PosSeq.keys_at: order"), key: |key| key }, windows)
	}

	## Whether two sequences hold the same keys in the same order
	## (`Seq.same_keys`, whose cost this is).
	same_keys : PosSeq(k), PosSeq(k) -> Bool where [k.is_eq : k, k -> Bool]
	same_keys = |a, b| {
		chunks_a = a.chunks
		order_a = a.order
		chunks_b = b.chunks
		order_b = b.order
		Seq.same_order(
			{ count: a.count, chunk: |spot| chunk_at(chunks_a, order_a.get(spot) ?? crash "internal: PosSeq.same_keys: order"), key: |key| key },
			{ count: b.count, chunk: |spot| chunk_at(chunks_b, order_b.get(spot) ?? crash "internal: PosSeq.same_keys: order"), key: |key| key },
		)
	}

	## Every key in order.
	to_list : PosSeq(k) -> List(k)
	to_list = |seq| seq.order.fold(List.with_capacity(seq.count), |acc, cid| acc.concat(chunk_at(seq.chunks, cid)))

	## Visit every key in order.
	fold : PosSeq(k), s, (s, k -> s) -> s
	fold = |seq, init, step| seq.order.fold(init, |acc, cid| chunk_at(seq.chunks, cid).fold(acc, step))

	## Insert `key`, which the sequence must not hold, at `place`, whose
	## anchor it must hold. The ordered table checks both first, so a
	## failure here is the engine's.
	insert : PosSeq(k), k, [First, Last, Before(k), After(k)] -> PosSeq(k)
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	insert = |seq, key, place| match seq {
		{ chunks, free, order, key_chunk, count, limit } =>
			if count == 0 {
				{ list, cid } = alloc_chunk(chunks, free, [key])
				{ chunks: list.chunks, free: list.free, order: order.append(cid), key_chunk: key_chunk.insert(key, cid), count: 1, limit }
			} else {
				{ cid, spot } = target(chunks, order, key_chunk, place)
				place_in(chunks, { free, order, key_chunk, count, limit }, key, cid, spot)
			}
	}

	## Insert `key`, which the sequence must not hold, before the first key
	## `precedes` answers `False` for. `precedes` must be monotone over the
	## sequence: `True` for every key up to some position and `False` after
	## it, as it is when the sequence is a subsequence of an order the key
	## belongs to. Costs O(log len) calls of `precedes`.
	insert_by : PosSeq(k), k, (k -> Bool) -> PosSeq(k)
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	insert_by = |seq, key, precedes| match seq {
		{ chunks, free, order, key_chunk, count, limit } =>
			if count == 0 {
				{ list, cid } = alloc_chunk(chunks, free, [key])
				{ chunks: list.chunks, free: list.free, order: order.append(cid), key_chunk: key_chunk.insert(key, cid), count: 1, limit }
			} else {
				# The first chunk whose last key does not precede `key`, or
				# the last chunk.
				var $lo = 0
				var $hi = order.len()
				while $lo < $hi {
					mid = $lo + ($hi - $lo) // 2
					cid = order.get(mid) ?? crash "internal: PosSeq.insert_by: order"
					if precedes(chunk_at(chunks, cid).last() ?? crash "internal: PosSeq.insert_by: an empty chunk") {
						$lo = mid + 1
					} else {
						$hi = mid
					}
				}
				at_chunk = $lo.min(order.len() - 1)
				cid = order.get(at_chunk) ?? crash "internal: PosSeq.insert_by: order"
				chunk = chunk_at(chunks, cid)
				var $a = 0
				var $b = chunk.len()
				while $a < $b {
					mid = $a + ($b - $a) // 2
					if precedes(chunk.get(mid) ?? crash "internal: PosSeq.insert_by: index") {
						$a = mid + 1
					} else {
						$b = mid
					}
				}
				place_in(chunks, { free, order, key_chunk, count, limit }, key, cid, $a)
			}
	}

	## Remove `key`, which the sequence must hold. A chunk left empty is
	## freed; one left small is merged into a neighbour.
	remove : PosSeq(k), k -> PosSeq(k)
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	remove = |seq, key| match seq {
		{ chunks, free, order, key_chunk, count, limit } => {
			cid = key_chunk.get(key) ?? crash "internal: PosSeq.remove: a key it does not hold"
			taken = take_key(chunks, cid, key)
			rebalance({ chunks: taken, free, order, key_chunk: drop_key(key_chunk, key), count: count - 1, limit }, cid)
		}
	}

	## Move `key`, which the sequence must hold, to `place`, whose anchor it
	## must hold and which is not `key` itself. Within one chunk the keys
	## are rearranged and no id changes; across chunks the key's id is
	## written over, not removed and inserted again.
	move : PosSeq(k), k, [First, Last, Before(k), After(k)] -> PosSeq(k)
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	move = |seq, key, place| match seq {
		{ chunks, free, order, key_chunk, count, limit } => {
			src = key_chunk.get(key) ?? crash "internal: PosSeq.move: a key it does not hold"
			dst = target(chunks, order, key_chunk, place).cid
			if src == dst {
				{ list, prev } = match chunks.replace(src.to_u64(), []) {
					Ok(taken) => taken
					Err(_) => crash "internal: PosSeq.move: chunk id"
				}
				from = position(prev, key)
				without = prev.drop_at(from)
				spot = match place {
					First => 0
					Last => without.len()
					Before(anchor) => position(without, anchor)
					After(anchor) => position(without, anchor) + 1
				}
				rearranged = insert_at(without, spot, key)
				placed = match list.set(src.to_u64(), rearranged) {
					Ok(back) => back
					Err(_) => crash "internal: PosSeq.move: chunk id"
				}
				{ chunks: placed, free, order, key_chunk, count, limit }
			} else {
				# Take the key out of its chunk, keeping its id in `key_chunk`
				# for the insert below to write over. A merge moves only keys
				# still in a chunk, so it never touches the key's id.
				taken = take_key(chunks, src, key)
				shrunk = rebalance({ chunks: taken, free, order, key_chunk, count: count - 1, limit }, src)
				match shrunk {
					{ chunks: c2, free: f2, order: o2, key_chunk: k2, count: n2, limit: l2 } =>
						if n2 == 0 {
							{ list, cid } = alloc_chunk(c2, f2, [key])
							{ chunks: list.chunks, free: list.free, order: o2.append(cid), key_chunk: k2.insert(key, cid), count: 1, limit: l2 }
						} else {
							{ cid, spot } = target(c2, o2, k2, place)
							place_in(c2, { free: f2, order: o2, key_chunk: k2, count: n2, limit: l2 }, key, cid, spot)
						}
				}
			}
		}
	}

	## What breaks the sequence's invariants, or "" when nothing does: the
	## count is the keys in the chunks of `order`; no chunk in `order` is
	## empty or over `limit`; no two neighbouring chunks hold `limit / 2`
	## keys or fewer between them; every id is in `order` or `free` exactly
	## once, and a free chunk is empty; and `key_chunk` names exactly the
	## keys held, each with the id of its chunk.
	check : PosSeq(k) -> Str
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	check = |seq| {
		{ chunks, free, order, key_chunk, count, limit } = seq
		sizes = order.map(|cid| chunk_at(chunks, cid).len())
		total = sizes.fold(0, |acc, size| acc + size)
		var $pairs = ""
		var $i = 1
		while $i < sizes.len() {
			a = sizes.get($i - 1) ?? 0
			b = sizes.get($i) ?? 0
			if a + b <= limit // 2 {
				$pairs = "chunks ${($i - 1).to_str()} and ${$i.to_str()} of the order hold ${(a + b).to_str()} keys between them"
			}
			$i = $i + 1
		}
		ids = order.concat(free)
		distinct = Set.from_list(ids)
		mapped = order.fold(
			Ok(0),
			|acc, cid| match acc {
				Err(problem) => Err(problem)
				Ok(n) =>
					chunk_at(chunks, cid).fold(
						Ok(n),
						|inner, key| match inner {
							Err(problem) => Err(problem)
							Ok(m) =>
								if key_chunk.get(key) == Ok(cid) {
									Ok(m + 1)
								} else {
									Err("key ${Str.inspect(key)} in chunk ${cid.to_str()} is mapped to ${Str.inspect(key_chunk.get(key))}")
								}
						},
					)
			},
		)
		if total != count {
			"the chunks hold ${total.to_str()} keys and the count is ${count.to_str()}"
		} else if sizes.any(|size| size == 0) {
			"an empty chunk is in the order"
		} else if sizes.any(|size| size > limit) {
			"a chunk holds more than ${limit.to_str()} keys"
		} else if !$pairs.is_empty() {
			$pairs
		} else if distinct.len() != ids.len() or ids.len() != chunks.len() {
			"the ids in the order and the free list are not each chunk once (${ids.len().to_str()} listed, ${distinct.len().to_str()} distinct, ${chunks.len().to_str()} chunks)"
		} else if free.any(|cid| !chunk_at(chunks, cid).is_empty()) {
			"a free chunk holds keys"
		} else {
			match mapped {
				Err(problem) => problem
				Ok(n) => if (n != key_chunk.len()) "the key index holds ${key_chunk.len().to_str()} keys and the chunks ${n.to_str()}" else ""
			}
		}
	}
}

## The chunk with id `cid`.
chunk_at : List(List(k)), U32 -> List(k)
chunk_at = |chunks, cid| chunks.get(cid.to_u64()) ?? crash "internal: PosSeq: no chunk has this id"

## Where `key` is in `chunk`, which holds it.
position : List(k), k -> U64 where [k.is_eq : k, k -> Bool]
position = |chunk, key| chunk.find_first_index(|x| x == key) ?? crash "internal: PosSeq: a key is not in the chunk its id names"

## Where `cid` is in the order.
order_index : List(U32), U32 -> U64
order_index = |order, cid| order.find_first_index(|x| x == cid) ?? crash "internal: PosSeq: a chunk id is not in the order"

## The chunk and the position a key inserted at `place` goes to.
target : List(List(k)), List(U32), Dict(k, U32), [First, Last, Before(k), After(k)] -> { cid : U32, spot : U64 }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
target = |chunks, order, key_chunk, place| match place {
	First => { cid: order.first() ?? crash "internal: PosSeq.target: empty", spot: 0 }
	Last => {
		cid = order.last() ?? crash "internal: PosSeq.target: empty"
		{ cid, spot: chunk_at(chunks, cid).len() }
	}
	Before(anchor) => {
		cid = key_chunk.get(anchor) ?? crash "internal: PosSeq.target: an anchor it does not hold"
		{ cid, spot: position(chunk_at(chunks, cid), anchor) }
	}
	After(anchor) => {
		cid = key_chunk.get(anchor) ?? crash "internal: PosSeq.target: an anchor it does not hold"
		{ cid, spot: position(chunk_at(chunks, cid), anchor) + 1 }
	}
}

## Put `key` at position `at` of chunk `cid` and give it that id, splitting
## the chunk in two when it grows past `limit`. Only the keys of the new
## right half get a new id.
place_in : List(List(k)), { free : List(U32), order : List(U32), key_chunk : Dict(k, U32), count : U64, limit : U64 }, k, U32, U64 -> PosSeq(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
place_in = |chunks, rest, key, cid, spot| match rest {
	{ free, order, key_chunk, count, limit } => {
		{ list, prev } = match chunks.replace(cid.to_u64(), []) {
			Ok(taken) => taken
			Err(_) => crash "internal: PosSeq.place_in: chunk id"
		}
		grown = insert_at(prev, spot, key)
		indexed = key_chunk.insert(key, cid)
		if grown.len() > limit {
			half = grown.len() // 2
			# TODO compiler(https://github.com/roc-lang/roc/issues/13607): see `from_list`.
			right = grown.sublist({ start: half, len: grown.len() - half }).reserve(limit + 1 - (grown.len() - half))
			left = grown.take_first(half)
			kept = match list.set(cid.to_u64(), left) {
				Ok(back) => back
				Err(_) => crash "internal: PosSeq.place_in: chunk id"
			}
			{ list: made, cid: new_cid } = alloc_chunk(kept, free, right)
			var $index = indexed
			for moved in right {
				$index = $index.insert(moved, new_cid)
			}
			at_chunk = order_index(order, cid)
			next_order = match order.insert(at_chunk + 1, new_cid) {
				Ok(placed) => placed
				Err(_) => crash "internal: PosSeq.place_in: order index"
			}
			{ chunks: made.chunks, free: made.free, order: next_order, key_chunk: $index, count: count + 1, limit }
		} else {
			placed = match list.set(cid.to_u64(), grown) {
				Ok(back) => back
				Err(_) => crash "internal: PosSeq.place_in: chunk id"
			}
			{ chunks: placed, free, order, key_chunk: indexed, count: count + 1, limit }
		}
	}
}

## Take `key` out of chunk `cid`, leaving its id in the index.
take_key : List(List(k)), U32, k -> List(List(k)) where [k.is_eq : k, k -> Bool]
take_key = |chunks, cid, key| {
	{ list, prev } = match chunks.replace(cid.to_u64(), []) {
		Ok(taken) => taken
		Err(_) => crash "internal: PosSeq.take_key: chunk id"
	}
	match list.set(cid.to_u64(), prev.drop_at(position(prev, key))) {
		Ok(back) => back
		Err(_) => crash "internal: PosSeq.take_key: chunk id"
	}
}

## A chunk id for `keys`: a freed one, or a new one at the end.
alloc_chunk : List(List(k)), List(U32), List(k) -> { list : { chunks : List(List(k)), free : List(U32) }, cid : U32 }
alloc_chunk = |chunks, free, keys| match free.last() {
	Ok(cid) => {
		placed = match chunks.set(cid.to_u64(), keys) {
			Ok(back) => back
			Err(_) => crash "internal: PosSeq.alloc_chunk: chunk id"
		}
		{ list: { chunks: placed, free: free.drop_last(1) }, cid }
	}
	Err(_) => {
		cid = chunks.len().to_u32_wrap()
		{ list: { chunks: chunks.append(keys), free }, cid }
	}
}

## After a key left chunk `cid`: free the chunk if it is empty, or merge it
## with a neighbour when the two hold `limit / 2` keys or fewer, again
## until no neighbouring pair is that small.
rebalance : PosSeq(k), U32 -> PosSeq(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
rebalance = |seq, cid| match seq {
	{ chunks, free, order, key_chunk, count, limit } => {
		size = chunk_at(chunks, cid).len()
		at_chunk = order_index(order, cid)
		if size == 0 {
			{ chunks, free: free.append(cid), order: order.drop_at(at_chunk), key_chunk, count, limit }
		} else {
			small = limit // 2
			next = order.get(at_chunk + 1)
			previous = if (at_chunk > 0) order.get(at_chunk - 1) else Err(OutOfBounds)
			fits = |other| match other {
				Ok(o) => size + chunk_at(chunks, o).len() <= small
				Err(_) => False
			}
			if fits(next) {
				n = next ?? crash "internal: PosSeq.rebalance: next"
				rebalance(merge({ chunks, free, order, key_chunk, count, limit }, cid, n), merged_id(chunks, cid, n))
			} else if fits(previous) {
				p = previous ?? crash "internal: PosSeq.rebalance: previous"
				rebalance(merge({ chunks, free, order, key_chunk, count, limit }, p, cid), merged_id(chunks, p, cid))
			} else {
				{ chunks, free, order, key_chunk, count, limit }
			}
		}
	}
}

## Which of two neighbouring chunks `merge` keeps: the larger, so the fewer
## keys change id.
merged_id : List(List(k)), U32, U32 -> U32
merged_id = |chunks, earlier, later| if (chunk_at(chunks, earlier).len() >= chunk_at(chunks, later).len()) earlier else later

## Merge chunk `later` into chunk `earlier`, which comes just before it, or
## the other way round: the keys of the smaller one move and get the other's
## id, and its id is freed.
merge : PosSeq(k), U32, U32 -> PosSeq(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
merge = |seq, earlier, later| match seq {
	{ chunks, free, order, key_chunk, count, limit } => {
		keep = merged_id(chunks, earlier, later)
		gone = if (keep == earlier) later else earlier
		{ list: l1, prev: a } = match chunks.replace(earlier.to_u64(), []) {
			Ok(taken) => taken
			Err(_) => crash "internal: PosSeq.merge: chunk id"
		}
		{ list: l2, prev: b } = match l1.replace(later.to_u64(), []) {
			Ok(taken) => taken
			Err(_) => crash "internal: PosSeq.merge: chunk id"
		}
		moving = if (keep == earlier) b else a
		var $index = key_chunk
		for key in moving {
			$index = $index.insert(key, keep)
		}
		joined = a.concat(b)
		placed = match l2.set(keep.to_u64(), joined) {
			Ok(back) => back
			Err(_) => crash "internal: PosSeq.merge: chunk id"
		}
		{ chunks: placed, free: free.append(gone), order: order.drop_at(order_index(order, gone)), key_chunk: $index, count, limit }
	}
}

## Insert `item` at `at` in place: append and swap it down, so a uniquely
## held chunk with spare capacity is not reallocated.
insert_at : List(a), U64, a -> List(a)
insert_at = |list, spot, item| {
	var $out = list.append(item)
	var $i = $out.len() - 1
	while $i > spot {
		$out = match $out.swap($i - 1, $i) {
			Ok(swapped) => swapped
			Err(_) => crash "internal: PosSeq.insert_at: index"
		}
		$i = $i - 1
	}
	$out
}

## Remove `key` from the index, as `Dict.remove` would. It is spelled
## through `Dict.update` in a function of its own because `Dict.remove`
## copies the dictionary on every removal under Boxy (roc-lang/roc#13087).
drop_key : Dict(k, U32), k -> Dict(k, U32)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
drop_key = |index, key| index.update(key, |_| Err(Missing))

## Keys 0 up to `n`.
upto : U64 -> List(U64)
upto = |n| {
	var $out = List.with_capacity(n)
	var $i = 0
	while $i < n {
		$out = $out.append($i)
		$i = $i + 1
	}
	$out
}

## Inserts, moves and removals keep the order a list gives, the chunks
## within their bounds and every key's id, across splits and merges.
expect {
	start = PosSeq.from_list(upto(10), 4)
	grown = upto(30).drop_first(10).fold(start, |seq, key| seq.insert(key, if (key % 2 == 0) First else After(key - 1)))
	moved = grown.move(3, First).move(29, Before(5)).move(0, Last).move(12, After(13))
	removed = [1, 2, 4, 6, 7, 8, 9, 10, 11, 14, 15, 16, 17, 19, 20].fold(moved, |seq, key| seq.remove(key))
	oracle = |keys, op| match op {
		Insert(key, place) => place_list(keys, key, place)
		Move(key, place) => place_list(keys.drop_if(|x| x == key), key, place)
		Remove(key) => keys.drop_if(|x| x == key)
	}
	inserts = upto(30).drop_first(10).map(|key| Insert(key, if (key % 2 == 0) First else After(key - 1)))
	moves = [Move(3, First), Move(29, Before(5)), Move(0, Last), Move(12, After(13))]
	removes = [1, 2, 4, 6, 7, 8, 9, 10, 11, 14, 15, 16, 17, 19, 20].map(|key| Remove(key))
	expected = inserts.concat(moves).concat(removes).fold(upto(10), oracle)
	actual =
		\\order: ${Str.inspect(removed.to_list())}
		\\check grown: ${Str.inspect(grown.check())}
		\\check removed: ${Str.inspect(removed.check())}
		\\index of 29: ${Str.inspect(removed.index_of(29))}
		\\at 2: ${Str.inspect(removed.at(2))}
	want =
		\\order: ${Str.inspect(expected)}
		\\check grown: ""
		\\check removed: ""
		\\index of 29: ${Str.inspect(expected.find_first_index(|x| x == 29).map_err(|_| Missing))}
		\\at 2: ${Str.inspect(expected.get(2).map_err(|_| OutOfBounds))}
	actual == want
}

## The list oracle of a placement.
place_list : List(U64), U64, [First, Last, Before(U64), After(U64)] -> List(U64)
place_list = |keys, key, place| match place {
	First => [key].concat(keys)
	Last => keys.append(key)
	Before(anchor) => {
		spot = keys.find_first_index(|x| x == anchor) ?? crash "internal: PosSeq.place_list: anchor"
		keys.take_first(spot).append(key).concat(keys.drop_first(spot))
	}
	After(anchor) => {
		spot = keys.find_first_index(|x| x == anchor) ?? crash "internal: PosSeq.place_list: anchor"
		keys.take_first(spot + 1).append(key).concat(keys.drop_first(spot + 1))
	}
}

## Neighbours, comparison, slices and an insert by a monotone test read the
## sequence as its list.
expect {
	seq = PosSeq.from_list([5.U64, 3, 9, 1, 7, 2, 8], 4)
	evens = PosSeq.from_list([2.U64, 8], 4).insert_by(4, |x| x == 2).insert_by(6, |x| x != 8)
	actual =
		\\neighbours 9: ${Str.inspect(seq.neighbours(9))}
		\\neighbours 5: ${Str.inspect(seq.neighbours(5))}
		\\neighbours 8: ${Str.inspect(seq.neighbours(8))}
		\\compare 7 3: ${Str.inspect(seq.compare_order(7, 3))}
		\\slice: ${Str.inspect(seq.slice({ start: 2, count: 3 }))}
		\\windows: ${Str.inspect(seq.keys_at([{ start: 1, count: 3 }, { start: 5, count: 9 }, { start: 0, count: 1 }]).keys)}
		\\evens: ${Str.inspect(evens.to_list())}
	expected =
		\\neighbours 9: Ok({ after: Ok(1), before: Ok(3) })
		\\neighbours 5: Ok({ after: Ok(3), before: Err(First) })
		\\neighbours 8: Ok({ after: Err(Last), before: Ok(2) })
		\\compare 7 3: After
		\\slice: [9, 1, 7]
		\\windows: [[3, 9, 1], [2, 8], [5]]
		\\evens: [2, 4, 6, 8]
	actual == expected
}

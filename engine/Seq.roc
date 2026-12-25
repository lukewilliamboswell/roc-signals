## The ordered keys of a view: entries kept in the order of a comparison, as a
## list of chunks of at most `limit` entries.
##
## A flat list costs a move of up to the whole list per insert or remove; a
## chunk costs a move of at most `limit` entries, and finding the chunk costs a
## binary search over the chunks. Each entry carries the sort value it was
## placed by, so a search never reads a row: the sequence stays ordered by its
## own entries whatever the table holds meanwhile.
##
## The comparison is passed to every call rather than stored, and must be a
## consistent order on the sort values. Ties where `compare` answers `Same` are
## broken by each entry's table entry serial (`serial : U64`), so the order on
## entries is total by construction and two rows with equal sort values never
## collide.
Seq(k, s) :: { chunks : List(List({ sort : s, serial : U64, key : k })), count : U64, limit : U64 }.{

	## An empty sequence whose chunks hold at most `limit` entries. A `limit`
	## at least the largest size the sequence will reach makes it a flat list.
	empty : U64 -> Seq(k, s)
	empty = |limit| { chunks: [], count: 0, limit: limit.max(4) }

	## A sequence of entries already in order, filled to three quarters of
	## `limit` so that the first inserts into a chunk need not split it. Each
	## chunk is allocated with room for `limit` entries, so it never grows.
	from_sorted : List({ sort : s, serial : U64, key : k }), U64 -> Seq(k, s)
	from_sorted = |entries, limit0| {
		limit = limit0.max(4)
		total = entries.len()
		fill = (limit - limit // 4).min(total).max(1)
		var $chunks = List.with_capacity(total // fill + 1)
		var $start = 0
		while $start < total {
			part = entries.sublist({ start: $start, len: fill })
			# TODO compiler(https://github.com/roc-lang/roc/issues/13607): use
			# `List.with_capacity(limit.min(total) + 1).concat(part)` once Roc
			# preserves capacity through `concat` (design.md, compiler limitations).
			$chunks = $chunks.append(part.reserve(limit.min(total) + 1 - part.len()))
			$start = $start + fill
		}
		{ chunks: $chunks, count: total, limit }
	}

	## The number of entries.
	len : Seq(k, s) -> U64
	len = |seq| seq.count

	## The largest number of entries a chunk holds.
	limit_of : Seq(k, s) -> U64
	limit_of = |seq| seq.limit

	## The number of chunks, for measuring.
	chunk_count : Seq(k, s) -> U64
	chunk_count = |seq| seq.chunks.len()

	## Insert an entry at its place under `compare`, breaking sort ties by
	## `serial`. Distinct keys have distinct serials, so finding an equal place
	## indicates an inconsistent `order_relative_to`; `site` names the owning
	## view in that diagnostic.
	insert : Seq(k, s), { sort : s, serial : U64, key : k }, (s, s -> [Before, Same, After]), Str -> Seq(k, s)
	insert = |seq, entry, compare, site| {
		{ chunks, count, limit } = seq
		if chunks.is_empty() {
			{ chunks: [List.with_capacity(limit.min(64) + 1).append(entry)], count: 1, limit }
		} else {
			place = { sort: entry.sort, serial: entry.serial }
			at_chunk = chunk_for(chunks, place, compare)
			{ list, prev } = match chunks.replace(at_chunk, []) {
				Ok(taken) => taken
				Err(_) => crash "internal: Seq.insert: chunk index"
			}
			at = lower_bound(prev, place, compare)
			match prev.get(at) {
				Ok(there) =>
					if compare_place({ sort: there.sort, serial: there.serial }, place, compare) == Same {
						crash "contract: a table view's sort order (order_relative_to) is not consistent at site ${site}"
					} else {
						{}
					}
				Err(_) => {}
			}
			grown = insert_at(prev, at, entry)
			next_chunks =
				if grown.len() > limit {
					half = grown.len() // 2
					# TODO compiler(https://github.com/roc-lang/roc/issues/13607): see `from_sorted`.
					right = grown.sublist({ start: half, len: grown.len() - half }).reserve(limit + 1 - (grown.len() - half))
					left = grown.take_first(half)
					match list.set(at_chunk, left) {
						Ok(placed) =>
							match placed.insert(at_chunk + 1, right) {
								Ok(split) => split
								Err(_) => crash "internal: Seq.insert: split index"
							}
						Err(_) => crash "internal: Seq.insert: chunk index"
					}
				} else {
					match list.set(at_chunk, grown) {
						Ok(placed) => placed
						Err(_) => crash "internal: Seq.insert: chunk index"
					}
				}
			{ chunks: next_chunks, count: count + 1, limit }
		}
	}

	## Remove the entry at `place` (`sort` and `serial`). A view removes only
	## what it placed, so a missing entry indicates an inconsistent
	## `order_relative_to` at `site`. A chunk that falls below an eighth of
	## `limit` is merged into a neighbour when the two fit in one.
	remove : Seq(k, s), { sort : s, serial : U64 }, (s, s -> [Before, Same, After]), Str -> Seq(k, s)
	remove = |seq, place, compare, site| {
		{ chunks, count, limit } = seq
		at_chunk = chunk_for(chunks, place, compare)
		{ list, prev } = match chunks.replace(at_chunk, []) {
			Ok(taken) => taken
			Err(_) => crash "internal: Seq.remove: the sequence is empty"
		}
		at = lower_bound(prev, place, compare)
		found = match prev.get(at) {
			Ok(there) => compare_place({ sort: there.sort, serial: there.serial }, place, compare) == Same
			Err(_) => False
		}
		if !found {
			crash "contract: a table view's sort order (order_relative_to) is not consistent at site ${site}"
		} else {
			{}
		}
		shrunk = prev.drop_at(at)
		small = (limit // 8).max(2)
		next_chunks =
			if shrunk.is_empty() {
				list.drop_at(at_chunk)
			} else if shrunk.len() < small and at_chunk + 1 < list.len() {
				merge_into_next(list, at_chunk, shrunk, limit)
			} else if shrunk.len() < small and at_chunk > 0 {
				merge_into_previous(list, at_chunk, shrunk, limit)
			} else {
				match list.set(at_chunk, shrunk) {
					Ok(placed) => placed
					Err(_) => crash "internal: Seq.remove: chunk index"
				}
			}
		{ chunks: next_chunks, count: count - 1, limit }
	}

	## The `count` entries from position `start`, clamped to the sequence:
	## a `count` that reaches past the end, however large, gives the
	## entries there are and asks for room for no more. Costs a pass over
	## the chunk sizes and the entries returned.
	slice : Seq(k, s), { start : U64, count : U64 } -> List({ sort : s, serial : U64, key : k })
	slice = |seq, { start, count }| {
		want = count.min(seq.count - start.min(seq.count))
		var $out = List.with_capacity(want)
		var $skipped = 0
		var $chunk = 0
		chunks = seq.chunks
		while $chunk < chunks.len() and $out.len() < want {
			current = match chunks.get($chunk) {
				Ok(c) => c
				Err(_) => crash "internal: Seq.slice: chunk index"
			}
			size = current.len()
			if $skipped + size <= start {
				$skipped = $skipped + size
			} else {
				from = if (start > $skipped) start - $skipped else 0
				end = from + (want - $out.len()).min(size - from)
				var $i = from
				while $i < end {
					entry = current.get($i) ?? crash "internal: Seq.slice: entry index"
					$out = $out.append(entry)
					$i = $i + 1
				}
				$skipped = $skipped + size
			}
			$chunk = $chunk + 1
		}
		$out
	}

	## The keys at each of `windows`, in the order asked, each clamped as
	## `slice` clamps. Windows that start in ascending order share one pass
	## over the chunk sizes; one that starts before the chunk the pass has
	## reached begins it again. `passed` counts the chunks the passes
	## visited, for tests: the cost is those and the keys returned, never a
	## search, a comparison or an entry outside the windows.
	keys_at : Seq(k, s), List({ start : U64, count : U64 }) -> { keys : List(List(k)), passed : U64 }
	keys_at = |seq, windows| {
		chunks = seq.chunks
		Seq.read_windows({ count: seq.count, chunk: |at| chunks.get(at) ?? crash "internal: Seq.keys_at: chunk index", key: |entry| entry.key }, windows)
	}

	## The one reading of windows from a sequence held as chunks: `chunk` is
	## the chunk at a position of the sequence's order, none of them empty,
	## and `count` the entries they hold. `PosSeq.keys_at` reads with it too.
	read_windows : { count : U64, chunk : (U64 -> List(e)), key : (e -> k) }, List({ start : U64, count : U64 }) -> { keys : List(List(k)), passed : U64 }
	read_windows = |{ count: total, chunk, key }, windows| {
		var $out = List.with_capacity(windows.len())
		var $at = 0
		var $before = 0
		var $passed = 0
		for { start, count } in windows {
			if start < $before {
				$at = 0
				$before = 0
			}
			want = count.min(total - start.min(total))
			var $keys = List.with_capacity(want)
			while $keys.len() < want {
				current = chunk($at)
				size = current.len()
				$passed = $passed + 1
				next = start + $keys.len()
				if $before + size > next {
					from = next - $before
					end = from + (want - $keys.len()).min(size - from)
					var $i = from
					while $i < end {
						$keys = $keys.append(key(current.get($i) ?? crash "internal: Seq.read_windows: entry index"))
						$i = $i + 1
					}
				}
				# A window that ends inside a chunk leaves the pass there for
				# the next one.
				if $keys.len() < want {
					$at = $at + 1
					$before = $before + size
				}
			}
			$out = $out.append($keys)
		}
		{ keys: $out, passed: $passed }
	}

	## Whether two sequences hold the same keys in the same order, however
	## each is cut into chunks. Costs a pass over the keys up to the first
	## that differs, and nothing when the lengths do.
	same_keys : Seq(k, s), Seq(k, s) -> Bool where [k.is_eq : k, k -> Bool]
	same_keys = |a, b| {
		left = a.chunks
		right = b.chunks
		Seq.same_order(
			{ count: a.count, chunk: |at| left.get(at) ?? crash "internal: Seq.same_keys: chunk index", key: |entry| entry.key },
			{ count: b.count, chunk: |at| right.get(at) ?? crash "internal: Seq.same_keys: chunk index", key: |entry| entry.key },
		)
	}

	## The one comparison of two sequences held as chunks, each given as
	## `read_windows` takes one. `PosSeq.same_keys` compares with it too.
	same_order : { count : U64, chunk : (U64 -> List(e)), key : (e -> k) }, { count : U64, chunk : (U64 -> List(e)), key : (e -> k) } -> Bool
		where [k.is_eq : k, k -> Bool]
	same_order = |a, b|
		if a.count != b.count {
			False
		} else {
			key_a = a.key
			key_b = b.key
			chunk_a = a.chunk
			chunk_b = b.chunk
			var $same = True
			var $passed = 0
			var $at_a = 0
			var $at_b = 0
			var $from_a = 0
			var $from_b = 0
			while $same and $passed < a.count {
				left = chunk_a($at_a)
				right = chunk_b($at_b)
				both = (left.len() - $from_a).min(right.len() - $from_b)
				var $i = 0
				while $same and $i < both {
					x = left.get($from_a + $i) ?? crash "internal: Seq.same_order: entry index"
					y = right.get($from_b + $i) ?? crash "internal: Seq.same_order: entry index"
					$same = key_a(x) == key_b(y)
					$i = $i + 1
				}
				$passed = $passed + both
				$from_a = $from_a + both
				$from_b = $from_b + both
				if $from_a == left.len() {
					$at_a = $at_a + 1
					$from_a = 0
				}
				if $from_b == right.len() {
					$at_b = $at_b + 1
					$from_b = 0
				}
			}
			$same
		}

	## The entries just before and just after the entry at `place` (`sort` and
	## `serial`), which must be held. Costs the two binary searches of a lookup.
	neighbours : Seq(k, s), { sort : s, serial : U64 }, (s, s -> [Before, Same, After]) -> { before : Try({ sort : s, serial : U64, key : k }, [First]), after : Try({ sort : s, serial : U64, key : k }, [Last]) }
	neighbours = |seq, place, compare| {
		chunks = seq.chunks
		at_chunk = chunk_for(chunks, place, compare)
		chunk = match chunks.get(at_chunk) {
			Ok(c) => c
			Err(_) => crash "internal: Seq.neighbours: the sequence is empty"
		}
		at = lower_bound(chunk, place, compare)
		before =
			if at > 0 {
				Ok(chunk.get(at - 1) ?? crash "internal: Seq.neighbours: index")
			} else if at_chunk > 0 {
				match chunks.get(at_chunk - 1) {
					Ok(previous) => Ok(previous.last() ?? crash "internal: Seq.neighbours: an empty chunk")
					Err(_) => crash "internal: Seq.neighbours: chunk index"
				}
			} else {
				Err(First)
			}
		after =
			if at + 1 < chunk.len() {
				Ok(chunk.get(at + 1) ?? crash "internal: Seq.neighbours: index")
			} else {
				match chunks.get(at_chunk + 1) {
					Ok(next) => Ok(next.first() ?? crash "internal: Seq.neighbours: an empty chunk")
					Err(_) => Err(Last)
				}
			}
		{ before, after }
	}

	## The position of the entry at `place`, counting from 0, if it is held.
	## Costs the two binary searches of a lookup and one step for each chunk
	## before.
	index_of : Seq(k, s), { sort : s, serial : U64 }, (s, s -> [Before, Same, After]) -> Try(U64, [Missing])
	index_of = |seq, place, compare| {
		if seq.chunks.is_empty() {
			return Err(Missing)
		}
		at_chunk = chunk_for(seq.chunks, place, compare)
		match seq.chunks.get(at_chunk) {
			Err(_) => Err(Missing)
			Ok(chunk) => {
				at = lower_bound(chunk, place, compare)
				match chunk.get(at) {
					Ok({ sort, serial, .. }) if compare_place({ sort, serial }, place, compare) == Same => {
						var $before = 0.U64
						var $i = 0.U64
						while $i < at_chunk {
							$before = $before + (seq.chunks.get($i) ?? crash "internal: Seq.index_of: chunk index").len()
							$i = $i + 1
						}
						Ok($before + at)
					}
					_ => Err(Missing)
				}
			}
		}
	}

	## Every entry in order, for tests.
	to_list : Seq(k, s) -> List({ sort : s, serial : U64, key : k })
	to_list = |seq| seq.chunks.fold([], |acc, chunk| acc.concat(chunk))
}

## `index_of` returns `Err(Missing)` on an empty sequence and when a serial
## matches under a different sort value.
expect {
	compare = |a, b| if (a < b) Before else if (a > b) After else Same
	empty : Seq(Str, U64)
	empty = Seq.empty(4)
	seq = Seq.from_sorted([{ sort: 10.U64, serial: 1.U64, key: "a" }, { sort: 20.U64, serial: 2.U64, key: "b" }], 4)
	actual = {
		on_empty: empty.index_of({ sort: 10, serial: 1 }, compare),
		exact: seq.index_of({ sort: 10, serial: 1 }, compare),
		wrong_sort: seq.index_of({ sort: 5, serial: 1 }, compare),
	}
	actual == { on_empty: Err(Missing), exact: Ok(0), wrong_sort: Err(Missing) }
}

## Compare two entry places by sort value, breaking ties by entry serial.
compare_place : { sort : s, serial : U64 }, { sort : s, serial : U64 }, (s, s -> [Before, Same, After]) -> [Before, Same, After]
compare_place = |left, right, compare| match compare(left.sort, right.sort) {
	Same =>
		if left.serial < right.serial {
			Before
		} else if left.serial > right.serial {
			After
		} else {
			Same
		}
	other => other
}

## The index of the first chunk whose last entry is not before `place`, or the
## last chunk if every entry is before it. The chunks must not be empty.
chunk_for : List(List({ sort : s, serial : U64, key : k })), { sort : s, serial : U64 }, (s, s -> [Before, Same, After]) -> U64
chunk_for = |chunks, place, compare| {
	var $lo = 0
	var $hi = chunks.len()
	while $lo < $hi {
		mid = $lo + ($hi - $lo) // 2
		before = match chunks.get(mid) {
			Ok(chunk) =>
				match chunk.last() {
					Ok(last) => compare_place({ sort: last.sort, serial: last.serial }, place, compare) == Before
					Err(_) => crash "internal: Seq.chunk_for: an empty chunk"
				}
			Err(_) => crash "internal: Seq.chunk_for: chunk index"
		}
		if before {
			$lo = mid + 1
		} else {
			$hi = mid
		}
	}
	$lo.min(chunks.len() - 1)
}

## The first position in `chunk` whose entry is not before `place`.
lower_bound : List({ sort : s, serial : U64, key : k }), { sort : s, serial : U64 }, (s, s -> [Before, Same, After]) -> U64
lower_bound = |chunk, place, compare| {
	var $lo = 0
	var $hi = chunk.len()
	while $lo < $hi {
		mid = $lo + ($hi - $lo) // 2
		before = match chunk.get(mid) {
			Ok(there) => compare_place({ sort: there.sort, serial: there.serial }, place, compare) == Before
			Err(_) => crash "internal: Seq.lower_bound: index"
		}
		if before {
			$lo = mid + 1
		} else {
			$hi = mid
		}
	}
	$lo
}

## Insert `item` at `at` in place: `List.insert` builds a new list, so append
## and swap it down instead. A uniquely held chunk with spare capacity is not
## reallocated.
insert_at : List(a), U64, a -> List(a)
insert_at = |list, at, item| {
	var $out = list.append(item)
	var $i = $out.len() - 1
	while $i > at {
		$out = match $out.swap($i - 1, $i) {
			Ok(swapped) => swapped
			Err(_) => crash "internal: Seq.insert_at: index"
		}
		$i = $i - 1
	}
	$out
}

merge_into_next : List(List(a)), U64, List(a), U64 -> List(List(a))
merge_into_next = |chunks, at_chunk, small, limit| {
	{ list, prev: next } = match chunks.replace(at_chunk + 1, []) {
		Ok(taken) => taken
		Err(_) => crash "internal: Seq.merge_into_next: chunk index"
	}
	if small.len() + next.len() <= limit {
		merged = small.concat(next)
		match list.set(at_chunk + 1, merged) {
			Ok(placed) => placed.drop_at(at_chunk)
			Err(_) => crash "internal: Seq.merge_into_next: chunk index"
		}
	} else {
		restored = match list.set(at_chunk + 1, next) {
			Ok(placed) => placed
			Err(_) => crash "internal: Seq.merge_into_next: chunk index"
		}
		match restored.set(at_chunk, small) {
			Ok(placed) => placed
			Err(_) => crash "internal: Seq.merge_into_next: chunk index"
		}
	}
}

merge_into_previous : List(List(a)), U64, List(a), U64 -> List(List(a))
merge_into_previous = |chunks, at_chunk, small, limit| {
	{ list, prev: previous } = match chunks.replace(at_chunk - 1, []) {
		Ok(taken) => taken
		Err(_) => crash "internal: Seq.merge_into_previous: chunk index"
	}
	if small.len() + previous.len() <= limit {
		merged = previous.concat(small)
		match list.set(at_chunk - 1, merged) {
			Ok(placed) => placed.drop_at(at_chunk)
			Err(_) => crash "internal: Seq.merge_into_previous: chunk index"
		}
	} else {
		restored = match list.set(at_chunk - 1, previous) {
			Ok(placed) => placed
			Err(_) => crash "internal: Seq.merge_into_previous: chunk index"
		}
		match restored.set(at_chunk, small) {
			Ok(placed) => placed
			Err(_) => crash "internal: Seq.merge_into_previous: chunk index"
		}
	}
}

upto : U64, U64 -> List(U64)
upto = |lo, hi| {
	var $out = List.with_capacity(hi - lo)
	var $i = lo
	while $i < hi {
		$out = $out.append($i)
		$i = $i + 1
	}
	$out
}

compare_u64 : U64, U64 -> [Before, Same, After]
compare_u64 = |a, b| if (a < b) Before else if (a > b) After else Same

## Inserting and removing keeps the entries in order across chunk splits and
## merges.
expect {
	start = Seq.empty(8)
	keys = upto(0, 200).map(|i| (i * 7919) % 211)
	full = keys.fold(start, |seq, key| seq.insert({ sort: key, serial: key, key }, compare_u64, "sequence expect"))
	halved = keys.keep_if(|key| key % 4 != 0).fold(full, |seq, key| seq.remove({ sort: key, serial: key }, compare_u64, "sequence expect"))
	expected = keys.keep_if(|key| key % 4 == 0).sort_with(compare_u64)
	halved.to_list().map(|e| e.key) == expected and halved.len() == expected.len()
}

## Equal sort values are broken deterministically by entry serial on insert,
## lookup and removal.
expect {
	seq = Seq.empty(4)
		.insert({ sort: 7.U64, serial: 3, key: "third" }, compare_u64, "tie expect")
		.insert({ sort: 7.U64, serial: 1, key: "first" }, compare_u64, "tie expect")
		.insert({ sort: 7.U64, serial: 2, key: "second" }, compare_u64, "tie expect")
	mid = seq.neighbours({ sort: 7, serial: 2 }, compare_u64)
	dropped = seq.remove({ sort: 7, serial: 2 }, compare_u64, "tie expect")
	seq.to_list().map(|e| e.key) == ["first", "second", "third"]
		and mid.before.map_ok(|e| e.key) == Ok("first")
		and mid.after.map_ok(|e| e.key) == Ok("third")
		and dropped.to_list().map(|e| e.key) == ["first", "third"]
}

## A slice reads across chunk boundaries and clamps at the end.
expect {
	seq = Seq.from_sorted(upto(0, 50).map(|i| { sort: i, serial: i, key: i }), 8)
	seq.slice({ start: 4, count: 10 }).map(|e| e.key) == upto(4, 14)
		and seq.slice({ start: 45, count: 10 }).map(|e| e.key) == [45, 46, 47, 48, 49]
}

## A slice of the largest count there is gives every entry from its start,
## and one that starts past the end gives none.
expect {
	seq = Seq.from_sorted(upto(0, 50).map(|i| { sort: i, serial: i, key: i }), 8)
	seq.slice({ start: 0, count: U64.highest }).map(|e| e.key) == upto(0, 50)
		and seq.slice({ start: 47, count: U64.highest }).map(|e| e.key) == [47, 48, 49]
		and seq.slice({ start: U64.highest, count: U64.highest }).is_empty()
}

## Windows are read in the order asked, across chunks, clamped at the end,
## equal to a slice each: ascending ones in one pass over the chunks, and one
## that starts earlier by beginning again.
expect {
	seq = Seq.from_sorted(upto(0, 50).map(|i| { sort: i, serial: i, key: i }), 8)
	windows = [{ start: 4, count: 10 }, { start: 14, count: 0 }, { start: 15, count: 2 }, { start: 47, count: U64.highest }, { start: 60, count: 3 }, { start: 5, count: 1 }]
	read = seq.keys_at(windows)
	read.keys == windows.map(|window| seq.slice(window).map(|e| e.key))
		and read.keys == [upto(4, 14), [], [15, 16], [47, 48, 49], [], [5]]
		and seq.keys_at([{ start: 1, count: 1 }, { start: 3, count: 1 }, { start: 49, count: 1 }]).passed == seq.chunk_count() + 2
}

## The same keys in the same order are found alike however they are cut into
## chunks and whatever they sort by; one key out of place, one more and one
## fewer are not.
expect {
	of = |keys, limit| Seq.from_sorted(keys.map(|key| { sort: key + limit, serial: key, key }), limit)
	keys = upto(0, 50)
	swapped = keys.swap(48, 49) ?? []
	of(keys, 8).same_keys(of(keys, 13))
		and of([], 8).same_keys(of([], 13))
		and !of(keys, 8).same_keys(of(swapped, 8))
		and !of(keys, 8).same_keys(of(upto(0, 51), 8))
		and !of(keys, 8).same_keys(of(upto(0, 49), 8))
}

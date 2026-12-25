## Values by a numeric id: the requests that a site waits for, and the
## placeholder queue's addresses. It stores only live entries, so a removed
## value and what it holds are released at once.
##
## A compressed binary radix tree has Q leaves and Q-1 forks. Fork bits strictly
## decrease, so each traversal visits at most 64 forks. Lookup uses one traversal;
## insert and remove use at most two. Removing a leaf
## collapses its parent immediately. No operation scans pending owners. Updating
## copies only bounded-size nodes on that path; it never copies the whole index.
## With `n` ids given out in ascending order the path is about log2(n) forks,
## of 72 bytes each when a value is no larger than a pointer: box a larger one.
##
## For the placeholder queue this avoids the supplied compiler's
## shape-dependent Wasm Dict remove/reinsert allocation growth:
## https://github.com/roc-lang/roc/issues/13194. The standalone reproduction
## measures both dev and size; this is a narrow internal workaround, not a
## change to public table storage or to placeholder scheduling meaning.
## TODO compiler(https://github.com/roc-lang/roc/issues/13194): restore Dict
## there after the fixed compiler passes removal/reinsertion scaling in both Wasm profiles.
IdIndex(a) :: { tree : [Empty, Filled(Node(a))], count : U64 }.{

	## Empty has no retained nodes or earlier owner data.
	empty : () -> IdIndex(a)
	empty = || { tree: Empty, count: 0 }

	## Count live entries without walking the tree.
	len : IdIndex(a) -> U64
	len = |index| index.count

	## Follow at most 64 discriminating bits. A missing key is not repaired.
	get : IdIndex(a), U64 -> Try(a, [Missing])
	get = |index, key| match index.tree {
		Empty => Err(Missing)
		Filled(node) => find(node, key)
	}

	## The values in ascending order of their ids: O(n).
	values : IdIndex(a) -> List(a)
	values = |index| match index.tree {
		Empty => []
		Filled(node) => add_values(List.with_capacity(index.count), node)
	}

	## Membership has the same bounded traversal and retains no sampled owner.
	contains : IdIndex(a), U64 -> Bool
	contains = |index, key| index.get(key).is_ok()

	## Insert or overwrite one key. The tree shape is canonical for its key set;
	## at most 64 old forks are reconstructed, independently of entry count.
	insert : IdIndex(a), { key : U64, value : a } -> IdIndex(a)
	insert = |index, entry| match index.tree {
		Empty => { tree: Filled(Leaf(entry)), count: 1 }
		Filled(node) => {
			other = nearest_key(node, entry.key)
			if other == entry.key {
				{ tree: Filled(replace(node, entry)), count: index.count }
			} else {
				{ tree: Filled(insert_new(node, { entry, bit: split_bit(entry.key, other) })), count: index.count + 1 }
			}
		}
	}

	## Add entries whose keys the index does not have, in any order. They are
	## first built into a tree of their own, a node for each and none twice, so
	## n new entries cost O(n) and the few forks where the two trees meet.
	add_all : IdIndex(a), List({ key : U64, value : a }) -> IdIndex(a)
	add_all = |index, entries| {
		if entries.is_empty() {
			return index
		}
		count = index.count + entries.len()
		sorted = if (ascending(entries)) entries else entries.sort_with(|a, b| if (a.key < b.key) Before else if (a.key > b.key) After else Same)
		added = build(sorted, 0, sorted.len())
		match index.tree {
			Empty => { tree: Filled(added), count }
			Filled(node) => { tree: Filled(meet(node, added)), count }
		}
	}

	## Remove one live key and its now-unary parent. The removed value and
	## obsolete path nodes are released here. Membership and removal each visit
	## at most 64 forks.
	remove : IdIndex(a), U64 -> IdIndex(a)
	remove = |index, key| {
		if !index.contains(key) {
			return index
		}
		match index.tree {
			Empty => crash "internal: IdIndex.remove found a key in an empty index"
			Filled(node) => { tree: remove_known(node, key), count: index.count - 1 }
		}
	}

	## A diagnostic-only structural comparison. Canonical forks make equality
	## independent of insertion order; cost is O(Q) plus value equality, never
	## part of an update. ReadyEntry equality also compares stored route paths.
	is_eq : IdIndex(a), IdIndex(a) -> Bool
		where [a.is_eq : a, a -> Bool]
	is_eq = |first, second| first.count == second.count and match (first.tree, second.tree) {
		(Empty, Empty) => True
		(Filled(left), Filled(right)) => same(left, right)
		_ => False
	}

	## Validate branch ordering, key separation and the exact live count. This
	## diagnostic walk costs O(Q); only expects and engine settled checks use it.
	is_valid : IdIndex(a) -> Bool
	is_valid = |index| match index.tree {
		Empty => index.count == 0
		Filled(node) => match validate(node, 64) {
			Ok(report) => report.count == index.count
			Err(InvalidIndex) => False
		}
	}
}

## Both fork children are nonempty by type; no tombstones or vacant slots can
## keep a removed owner alive. A box breaks the recursive layout, not ownership.
Node(a) := [Leaf({ key : U64, value : a }), Fork(Box({ bit : U8, left : Node(a), right : Node(a) }))]

has_bit : U64, U8 -> Bool
has_bit = |key, bit| key.shr_zf_wrap(bit).bitwise_and(1) == 1

split_bit : U64, U64 -> U8
split_bit = |first, second| {
	difference = first.bitwise_xor(second)
	var $bit = 63.U8
	while True {
		if has_bit(difference, $bit) {
			return $bit
		}
		if $bit == 0 {
			crash "internal: IdIndex.split_bit requires different keys"
		}
		$bit = $bit - 1
	}
}

find : Node(a), U64 -> Try(a, [Missing])
find = |node, key| match node {
	Leaf(entry) => if (entry.key == key) Ok(entry.value) else Err(Missing)
	Fork(boxed) => {
		fork = Box.unbox(boxed)
		find(if (has_bit(key, fork.bit)) fork.right else fork.left, key)
	}
}

add_values : List(a), Node(a) -> List(a)
add_values = |out, node| match node {
	Leaf(entry) => out.append(entry.value)
	Fork(boxed) => {
		fork = Box.unbox(boxed)
		add_values(add_values(out, fork.left), fork.right)
	}
}

nearest_key : Node(a), U64 -> U64
nearest_key = |node, key| match node {
	Leaf(entry) => entry.key
	Fork(boxed) => {
		fork = Box.unbox(boxed)
		nearest_key(if (has_bit(key, fork.bit)) fork.right else fork.left, key)
	}
}

replace : Node(a), { key : U64, value : a } -> Node(a)
replace = |node, entry| match node {
	Leaf(old) => {
		if old.key != entry.key {
			crash "internal: IdIndex.replace followed a different key"
		}
		Leaf(entry)
	}
	Fork(boxed) => {
		{ bit, left, right } = Box.unbox(boxed)
		if has_bit(entry.key, bit) {
			Fork(Box.box({ bit, left, right: replace(right, entry) }))
		} else {
			Fork(Box.box({ bit, left: replace(left, entry), right }))
		}
	}
}

insert_new : Node(a), { entry : { key : U64, value : a }, bit : U8 } -> Node(a)
insert_new = |node, { entry, bit: split }| match node {
	Leaf(_) => fork_at(node, { entry, bit: split })
	Fork(boxed) => {
		{ bit, left, right } = Box.unbox(boxed)
		if bit > split {
			if has_bit(entry.key, bit) {
				Fork(Box.box({ bit, left, right: insert_new(right, { entry, bit: split }) }))
			} else {
				Fork(Box.box({ bit, left: insert_new(left, { entry, bit: split }), right }))
			}
		} else {
			fork_at(Fork(Box.box({ bit, left, right })), { entry, bit: split })
		}
	}
}

ascending : List({ key : U64, value : a }) -> Bool
ascending = |entries| {
	var $last = Err(None)
	for entry in entries {
		match $last {
			Ok(key) if key >= entry.key => return False
			_ => {}
		}
		$last = Ok(entry.key)
	}
	True
}

key_at : List({ key : U64, value : a }), U64 -> U64
key_at = |entries, at| entries.get(at).map_ok(|entry| entry.key) ?? crash "internal: IdIndex.key_at: position"

## The tree of the entries from `from` up to `to`, whose keys ascend.
build : List({ key : U64, value : a }), U64, U64 -> Node(a)
build = |entries, from, to| {
	if to == from + 1 {
		Leaf(entries.get(from) ?? crash "internal: IdIndex.build: position")
	} else {
		bit = split_bit(key_at(entries, from), key_at(entries, to - 1))
		var $low = from
		var $high = to - 1
		while $low + 1 < $high {
			middle = ($low + $high) // 2
			if has_bit(key_at(entries, middle), bit) {
				$high = middle
			} else {
				$low = middle
			}
		}
		Fork(Box.box({ bit, left: build(entries, from, $high), right: build(entries, $high, to) }))
	}
}

any_key : Node(a) -> U64
any_key = |node| match node {
	Leaf(entry) => entry.key
	Fork(boxed) => any_key(Box.unbox(boxed).left)
}

## One tree of two that have no key in common. Only the forks above the places
## where they meet are new.
## TODO compiler: match `(first, second)` again once the pinned compiler fixes
## early box release on tuple matches (design.md, compiler limitations;
## related open issues roc-lang/roc#14025, #14092, #14337).
meet : Node(a), Node(a) -> Node(a)
meet = |first, second| match second {
	Leaf(entry) => insert_new(first, { entry, bit: split_bit(entry.key, nearest_key(first, entry.key)) })
	Fork(boxed) => match first {
		Leaf(entry) => insert_new(Fork(boxed), { entry, bit: split_bit(entry.key, nearest_key(Fork(boxed), entry.key)) })
		Fork(other) => meet_forks(Box.unbox(other), Box.unbox(boxed))
	}
}

meet_forks : Split(a), Split(a) -> Node(a)
meet_forks = |one, two| {
	key_one = any_key(one.left)
	key_two = any_key(two.left)
	apart = split_bit(key_one, key_two)
	if apart > one.bit and apart > two.bit {
		if has_bit(key_two, apart) {
			Fork(Box.box({ bit: apart, left: Fork(Box.box(one)), right: Fork(Box.box(two)) }))
		} else {
			Fork(Box.box({ bit: apart, left: Fork(Box.box(two)), right: Fork(Box.box(one)) }))
		}
	} else if one.bit > two.bit {
		under(one, Fork(Box.box(two)), key_two)
	} else if two.bit > one.bit {
		under(two, Fork(Box.box(one)), key_one)
	} else {
		Fork(Box.box({ bit: one.bit, left: meet(one.left, two.left), right: meet(one.right, two.right) }))
	}
}

## The fork with the tree `node`, which has `key`, joined to its side.
under : Split(a), Node(a), U64 -> Node(a)
under = |{ bit, left, right }, node, key| if has_bit(key, bit) {
	Fork(Box.box({ bit, left, right: meet(right, node) }))
} else {
	Fork(Box.box({ bit, left: meet(left, node), right }))
}

Split(a) : { bit : U8, left : Node(a), right : Node(a) }

fork_at : Node(a), { entry : { key : U64, value : a }, bit : U8 } -> Node(a)
fork_at = |node, { entry, bit }| if has_bit(entry.key, bit) {
	Fork(Box.box({ bit, left: node, right: Leaf(entry) }))
} else {
	Fork(Box.box({ bit, left: Leaf(entry), right: node }))
}

remove_known : Node(a), U64 -> [Empty, Filled(Node(a))]
remove_known = |node, key| match node {
	Leaf(entry) => {
		if entry.key != key {
			crash "internal: IdIndex.remove_known followed a different key"
		}
		Empty
	}
	Fork(boxed) => {
		{ bit, left, right } = Box.unbox(boxed)
		if has_bit(key, bit) {
			match remove_known(right, key) {
				Empty => Filled(left)
				Filled(next) => Filled(Fork(Box.box({ bit, left, right: next })))
			}
		} else {
			match remove_known(left, key) {
				Empty => Filled(right)
				Filled(next) => Filled(Fork(Box.box({ bit, left: next, right })))
			}
		}
	}
}

same : Node(a), Node(a) -> Bool
	where [a.is_eq : a, a -> Bool]
same = |first, second| match (first, second) {
	(Leaf(left), Leaf(right)) => left.key == right.key and left.value == right.value
	(Fork(left), Fork(right)) => {
		a = Box.unbox(left)
		b = Box.unbox(right)
		a.bit == b.bit and same(a.left, b.left) and same(a.right, b.right)
	}
	_ => False
}

validate : Node(a), U8 -> Try({ count : U64, representative : U64 }, [InvalidIndex])
validate = |node, limit| match node {
	Leaf(entry) => Ok({ count: 1, representative: entry.key })
	Fork(boxed) => {
		{ bit, left, right } = Box.unbox(boxed)
		if bit >= limit {
			return Err(InvalidIndex)
		}
		a = validate(left, bit)?
		b = validate(right, bit)?
		if has_bit(a.representative, bit) or !has_bit(b.representative, bit) {
			return Err(InvalidIndex)
		}
		if bit < 63 and a.representative.bitwise_xor(b.representative).shr_zf_wrap(bit + 1) != 0 {
			return Err(InvalidIndex)
		}
		Ok({ count: a.count + b.count, representative: a.representative })
	}
}

## High-bit boundaries, overwrites and every removal preserve exact lookup and
## release all forks when the last live entry is removed.
expect {
	keys = [0.U64, 1, 0x8000000000000000, 0xffffffffffffffff, 0x100000000, 0x100000001]
	var $index = IdIndex.empty()
	for key in keys {
		$index = $index.insert({ key, value: key })
		if !$index.is_valid() {
			crash "internal: IdIndex.expect: index insertion invariant"
		}
	}
	$index = $index.insert({ key: 1, value: 9 })
	if $index.len() != keys.len() or $index.get(1) != Ok(9) {
		crash "internal: IdIndex.expect: index overwrite changed count or failed lookup"
	}
	for key in keys {
		$index = $index.remove(key)
		if !$index.is_valid() or $index.contains(key) {
			crash "internal: IdIndex.expect: index removal invariant"
		}
	}
	$index == IdIndex.empty()
}

## Construction order cannot change the canonical key structure used by the
## settled diagnostic; overwriting and reinsert cycles do not retain history.
expect {
	keys = [5.U64, 0xffffffffffffffff, 0, 1, 256, 257, 0x8000000000000000]
	a = keys.fold(IdIndex.empty(), |out, key| out.insert({ key, value: key }))
	b = keys.fold([], |out, key| [key].concat(out)).fold(IdIndex.empty(), |out, key| out.insert({ key, value: key }))
	a == b and a.remove(5).insert({ key: 5, value: 5 }) == a
}

## An independent finite-map model checks every lookup after each edit, including
## absent keys, overwritten values and mixed high/low bit prefixes.
expect {
	keys = [0.U64, 1, 2, 3, 255, 256, 257, 0x7fffffffffffffff, 0x8000000000000000, 0x8000000000000001, 0xfffffffffffffffe, 0xffffffffffffffff]
	var $index = IdIndex.empty()
	var $model = Dict.empty()
	var $removed = Dict.empty()
	var $live_removals = 0.U64
	var $reinsertions = 0.U64
	for turn in 0.U64..<96 {
		key = keys.get((turn * 7) % keys.len()) ?? crash "internal: IdIndex.expect: fixed key position"
		if (turn // keys.len()) % 3 == 0 {
			if $model.contains(key) {
				$live_removals = $live_removals + 1
				$removed = $removed.insert(key, {})
			}
			$index = $index.remove(key)
			$model = $model.remove(key)
		} else {
			if $removed.contains(key) {
				$reinsertions = $reinsertions + 1
				$removed = $removed.remove(key)
			}
			$index = $index.insert({ key, value: turn })
			$model = $model.insert(key, turn)
		}
		in_order = $model.to_list().sort_with(|(a, _), (b, _)| if (a < b) Before else After).map(|(_, value)| value)
		if !$index.is_valid() or $index.len() != $model.len() or $index.values() != in_order {
			crash "internal: IdIndex.expect: ready index structure or live count differs from finite map"
		}
		for probe in keys.concat([42, 0x8000000000000042]) {
			if $index.get(probe) != $model.get(probe).map_err(|_| Missing) or $index.contains(probe) != $model.contains(probe) {
				crash "internal: IdIndex.expect: ready index lookup differs from finite map"
			}
		}
	}
	$live_removals > 0 and $reinsertions > 0
}

## Entries added together give the tree that they give one by one, whatever
## their order and whatever the index holds: apart, interleaved and in one
## another's gaps.
expect {
	sets = [[], [7.U64], [1, 2, 3, 4], [9, 5, 0, 12], [2147483649, 6, 2147483648], [0x8000000000000000, 255, 256], [20, 23, 26, 29, 32, 35, 38], [21, 24, 27, 30, 33, 36, 39]]
	for old in sets {
		before = old.fold(IdIndex.empty(), |out, key| out.insert({ key, value: key }))
		for new in sets {
			var $fresh = []
			var $one_by_one = before
			for key in new {
				if !before.contains(key) {
					$fresh = $fresh.append({ key, value: key })
					$one_by_one = $one_by_one.insert({ key, value: key })
				}
			}
			together = before.add_all($fresh)
			if !together.is_valid() or together != $one_by_one {
				crash "internal: IdIndex.expect: ${Str.inspect(new)} added to ${Str.inspect(old)}"
			}
		}
	}
	True
}

## A set of the serials a table gave its rows (`TableCore.Entry`): which rows
## of one table are selected.
##
## Serials are cut into chunks of 4,096 bits. A chunk without a member holds
## no words, so the set costs its members and one empty entry for every 4,096
## serials below the highest one it ever held. Nothing here is generic, so
## that a write changes its chunk in place in every lowering.
SerialSet :: { chunks : List(List(U64)), len : U64 }.{

	## The set without a member.
	none : SerialSet
	none = { chunks: [], len: 0 }

	## How many members the set has, kept as they come and go.
	len : SerialSet -> U64
	len = |set| set.len

	## Whether `serial` is a member.
	contains : SerialSet, U64 -> Bool
	contains = |set, serial| match set.chunks.get(serial // 4096) {
		Ok(words) => (words.get((serial % 4096) // 64) ?? 0).bitwise_and(bit(serial)) != 0
		Err(_) => False
	}

	## Add one serial. A member stays one.
	add : SerialSet, U64 -> SerialSet
	add = |set, serial| change(set, serial, True)

	## Take one serial out. One that is no member changes nothing.
	remove : SerialSet, U64 -> SerialSet
	remove = |set, serial| change(set, serial, False)

	## Add each serial of a list. Neighbours in the list that share a word of
	## 64 serials are written at once, so a list in the order of a table's rows
	## costs little more than a pass over it.
	add_all : SerialSet, List(U64) -> SerialSet
	add_all = |set, serials| {
		var $set = set
		var $place = 0
		var $bits = 0.U64
		var $at = 0
		while $at < serials.len() {
			serial = serials.get($at) ?? crash "internal: SerialSet.add_all: index"
			if serial // 64 != $place {
				$set = add_word($set, $place, $bits)
				$place = serial // 64
				$bits = 0
			}
			$bits = $bits.bitwise_or(bit(serial))
			$at = $at + 1
		}
		add_word($set, $place, $bits)
	}

	## Take each serial of a list out.
	remove_all : SerialSet, List(U64) -> SerialSet
	remove_all = |set, serials| serials.fold(set, SerialSet.remove)

	## Whether two sets have the same members.
	is_same : SerialSet, SerialSet -> Bool
	is_same = |a, b| {
		var $same = a.len == b.len
		var $at = 0
		while $same and $at < a.chunks.len() {
			$same = (a.chunks.get($at) ?? []) == (b.chunks.get($at) ?? [])
			$at = $at + 1
		}
		$same
	}

	## The entries and words the set holds, for tests of its memory.
	size : SerialSet -> U64
	size = |set| set.chunks.fold(set.chunks.len(), |sum, words| sum + words.len())
}

## The bit of a serial in its word.
bit : U64 -> U64
bit = |serial| (1.U64).shl_wrap((serial % 64).to_u8_wrap())

## Make `serial` a member or not.
change : SerialSet, U64, Bool -> SerialSet
change = |set, serial, wants| if (set.contains(serial) == wants) set else {
	at = serial // 4096
	place = (serial % 4096) // 64
	{ chunks: given, len } = set
	var $chunks = given
	while $chunks.len() <= at {
		$chunks = $chunks.append([])
	}
	# Take the words out of the list while they are written, so that they
	# have one owner and change in place.
	{ list, prev } = $chunks.replace(at, []) ?? crash "internal: SerialSet: no chunk"
	words = if (prev.is_empty()) List.repeat(0.U64, 64) else prev
	word = (words.get(place) ?? 0).bitwise_xor(bit(serial))
	written = words.set(place, word) ?? crash "internal: SerialSet: no word"
	kept = if (word == 0 and written.all(|other| other == 0)) [] else written
	{ chunks: list.set(at, kept) ?? crash "internal: SerialSet: no chunk", len: if (wants) len + 1 else len - 1 }
}

## Add the serials of one word, the 64 from `place * 64`, that `bits` names.
add_word : SerialSet, U64, U64 -> SerialSet
add_word = |{ chunks: given, len }, place, bits| if (bits == 0) { chunks: given, len } else {
	at = place // 64
	var $chunks = given
	while $chunks.len() <= at {
		$chunks = $chunks.append([])
	}
	# The words leave the list while they are written, as in `change`.
	{ list, prev } = $chunks.replace(at, []) ?? crash "internal: SerialSet: no chunk"
	words = if (prev.is_empty()) List.repeat(0.U64, 64) else prev
	old = words.get(place % 64) ?? 0
	new = old.bitwise_or(bits)
	written = words.set(place % 64, new) ?? crash "internal: SerialSet: no word"
	{ chunks: list.set(at, written) ?? crash "internal: SerialSet: no chunk", len: len + new.bitwise_xor(old).count_one_bits().to_u64() }
}

## A serial counts once, and only the serial itself is a member.
expect {
	set = SerialSet.none.add_all([5, 5, 9000])
	(set.len(), set.contains(9000), set.contains(8999), set.contains(1)) == (2, True, False, False)
}

## A list added at once gives the set that its serials give one by one, in any
## order, with doubles, over words and chunks, and to a set with members.
expect {
	serials = [130.U64, 131, 5, 5, 4100, 131, 63, 64, 0, 9000, 6]
	start = SerialSet.none.add(5).add(4101)
	together = start.add_all(serials)
	apart = serials.fold(start, SerialSet.add)
	(together.len(), together.size(), together.is_same(apart)) == (10, 3 + 3 * 64, True)
}

## Sets are the same by their members, whatever was in them before.
expect {
	set = SerialSet.none.add_all([1, 70])
	grown = set.add_all([9000]).remove(9000)
	(set.is_same(grown), grown.is_same(set), set.is_same(set.add(2)), set.is_same(SerialSet.none.add_all([1, 71]))) == (True, True, False, False)
}

## Taking out what is no member changes nothing, and an empty chunk holds no
## words.
expect {
	set = SerialSet.none.add_all([1, 2, 5000]).remove_all([5000, 7])
	(set.len(), set.size()) == (2, 2 + 64)
}

## Rows that come and go leave one empty entry for each chunk behind.
expect {
	var $set = SerialSet.none
	for serial in 0.U64..<20000 {
		$set = $set.add(serial)
		if serial >= 10 {
			$set = $set.remove(serial - 10)
		}
	}
	($set.len(), $set.size()) == (10, 5 + 64)
}

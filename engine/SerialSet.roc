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

	## Add each serial of a list.
	add_all : SerialSet, List(U64) -> SerialSet
	add_all = |set, serials| serials.fold(set, SerialSet.add)

	## Take each serial of a list out.
	remove_all : SerialSet, List(U64) -> SerialSet
	remove_all = |set, serials| serials.fold(set, SerialSet.remove)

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

## A serial counts once, and only the serial itself is a member.
expect {
	set = SerialSet.none.add_all([5, 5, 9000])
	(set.len(), set.contains(9000), set.contains(8999), set.contains(1)) == (2, True, False, False)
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

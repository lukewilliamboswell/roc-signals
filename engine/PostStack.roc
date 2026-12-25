## The posts of an outbox while a turn makes them. A write puts one in front of
## those that are there and copies none, whoever still holds the outbox as it was.
## A list would be copied by each write, because the store holds it meanwhile.
##
## The posts are in full binary trees whose sizes grow from the newest to the
## oldest, and only the first two may be of one size. A new post joins those two
## under it, or is a tree of its own. So n posts are in at most log2(n) + 1 trees
## of no more than that depth, and letting go of them never recurses deeper than
## twice that. A plain chain of posts would be let go of one inside the other,
## which overflows the stack when a turn makes many.
## Most turns post once, and `One` holds that post without a tree.
## TODO compiler: this entire module exists only to avoid copying a list on
## each post under Roc 0.1.0 Boxy. Replace it with a plain `List` and delete
## this module (and its `scripts/src/Release.roc` entry) once `effects-scaling`'s
## `posts-waiting` passes without it ("Boxy copies a sparse write of a large
## value" in design.md's compiler limitations).
PostStack(a) :: [Empty, One(a), Tree(Box({ size : U64, root : Node(a), older : PostStack(a) }))].{

	## A stack without items.
	empty : () -> PostStack(a)
	empty = || Empty

	## Whether the stack has no items. Costs the same at every size.
	is_empty : PostStack(a) -> Bool
	is_empty = |stack| match stack {
		Empty => True
		One(_) | Tree(_) => False
	}

	## Put `item` in front. Costs at most two nodes, however many there are.
	push : PostStack(a), a -> PostStack(a)
	push = |stack, item| match stack {
		Empty => One(item)
		One(first) => alone(item, alone(first, Empty))
		Tree(nearest) => {
			near = Box.unbox(nearest)
			match near.older {
				Empty | One(_) => alone(item, stack)
				Tree(next) => {
					far = Box.unbox(next)
					if near.size == far.size {
						Tree(Box.box({ size: near.size + far.size + 1, root: Fork(Box.box({ item, newer: near.root, old: far.root })), older: far.older }))
					} else {
						alone(item, stack)
					}
				}
			}
		}
	}

	## The items of the lists in a stack of them, the oldest list first.
	joined : PostStack(List(b)) -> List(b)
	joined = |stack| match stack {
		Empty => []
		One(items) => items
		Tree(_) => {
			newest_first = lists_of(stack)
			var $out = []
			var $at = newest_first.len()
			while $at > 0 {
				$at = $at - 1
				$out = $out.concat(newest_first.get($at) ?? crash "internal: PostStack.joined: position")
			}
			$out
		}
	}
}

Node(a) := [Leaf(a), Fork(Box({ item : a, newer : Node(a), old : Node(a) }))]

## A tree of one, in front of `older`.
alone : a, PostStack(a) -> PostStack(a)
alone = |item, older| Tree(Box.box({ size: 1, root: Leaf(item), older }))

lists_of : PostStack(a) -> List(a)
lists_of = |stack| {
	var $out = []
	var $rest = stack
	var $more = !stack.is_empty()
	while $more {
		match $rest {
			Tree(boxed) => {
				{ root, older, .. } = Box.unbox(boxed)
				var $due = [root]
				while !$due.is_empty() {
					next = $due.last() ?? crash "internal: PostStack.lists_of: a node"
					$due = $due.drop_last(1)
					match next {
						Leaf(item) => {
							$out = $out.append(item)
						}
						Fork(fork) => {
							{ item, newer, old } = Box.unbox(fork)
							$out = $out.append(item)
							$due = $due.append(old).append(newer)
						}
					}
				}
				$rest = older
			}
			One(item) => {
				$out = $out.append(item)
				$more = False
			}
			Empty => {
				$more = False
			}
		}
	}
	$out
}

## The sizes of the trees, the newest first.
sizes_of : PostStack(a) -> List(U64)
sizes_of = |stack| match stack {
	Empty => []
	One(_) => [1]
	Tree(boxed) => {
		{ size, older, .. } = Box.unbox(boxed)
		[size].concat(sizes_of(older))
	}
}

pushed : U64 -> PostStack(List(U64))
pushed = |count| (0.U64).until(count).fold(Empty, |stack, n| stack.push([n]))

expect (0.U64).until(200).fold(True, |ok, count| ok and pushed(count).joined() == (0.U64).until(count).collect())

expect sizes_of(pushed(6)) == [3, 3]

expect sizes_of(pushed(7)) == [7]

expect sizes_of(pushed(100_000)).len() <= 17

expect pushed(100_000).joined() == (0.U64).until(100_000).collect()

## A stack that is held stays as it was when more is put on it.
expect {
	held = pushed(5)
	more = held.push([5, 6]).push([]).push([7])
	(held.joined(), more.joined()) == ([0, 1, 2, 3, 4], [0, 1, 2, 3, 4, 5, 6, 7])
}

expect !pushed(1).is_empty() and pushed(0).is_empty()

import SerialSet
import TableCore exposing [Table]

## The rules of the selected rows of a table cell, as pure functions. The cell
## beside the table's holds a `Picks`; the rest are the steps it is made of.
##
## A selection is a set of the table's row serials, so a sort, a query and a
## window change nothing in it, and a row that a query hides stays a member.
## A row that leaves the table, or that can't be selected any more, leaves
## the selection. Only the end of a turn counts: a key that is taken out and
## put back in one turn keeps its state under its new serial. A replacement
## of the table ends the turn so far in this sense, and the keys that both
## tables have stay selected.
##
## Keys are looked up in loops that fill a list of serials, and one call then
## writes the set, for the reasons in design.md's compiler limitations.
SelectionCore := [].{

	## The selected rows of the table that cell `id` holds, and the epoch of
	## the table that gave the serials. Only the functions here make one, so
	## its serials are always those of its table.
	Selected :: { set : SerialSet, id : U64, epoch : U64 }.{

		## How many rows are selected, those that a query hides included.
		len : Selected -> U64
		len = |{ set, .. }| set.len()

		## Whether the row with this serial is selected.
		contains : Selected, U64 -> Bool
		contains = |{ set, .. }, serial| set.contains(serial)
	}

	## What a decision asks of a selection, by keys: only these rows, these
	## too, not these, or none at all.
	Ask(k) : [Select(List(k)), Add(List(k)), Remove(List(k)), Clear]

	## What the cell of a selection holds: the selected rows, what was asked
	## and waits for the end of the turn, newest first, and what the turn
	## changed. `version`
	## counts the changes, and `wrote` names the keys changed since `from`, or
	## `Many` if they are not known. `few` are keys that hold every selected
	## one, while they are few.
	Picks(k) :: { held : Selected, asks : Chain(Ask(k)), version : U64, from : U64, wrote : [Keys(Chain(List(k))), Many], few : [Few(List(k)), Lots] }.{

		## A selection of no row of `table`.
		none : Table(k, v) -> Picks(k)
		none = |table| { held: SelectionCore.nothing(table), asks: End, version: 0, from: 0, wrote: Keys(End), few: Few([]) }

		## Ask, for the end of the turn. Keys are looked up there, so a handler
		## can insert a row and select it in either order.
		ask : Picks(k), Ask(k) -> Picks(k)
		ask = |{ held, asks, version, from, wrote, few }, wanted| { held, asks: Link(wanted, asks), version, from, wrote, few }

		## The selected rows, as of the last end of a turn.
		selected : Picks(k) -> Selected
		selected = |picks| picks.held

		## How often the selection changed, and at which count the present turn
		## found it.
		version_of : Picks(k) -> U64
		version_of = |picks| picks.version

		## Whether the present turn changed the selection.
		is_changed : Picks(k) -> Bool
		is_changed = |picks| picks.version != picks.from

		## The keys changed since `seen`, if that is known.
		changed_since : Picks(k), U64 -> [Keys(List(k)), Many]
		changed_since = |picks, seen| if seen == picks.version {
			Keys([])
		} else if seen == picks.from {
			match picks.wrote {
				Keys(lists) => Keys(lists.joined())
				Many => Many
			}
		} else {
			Many
		}

		## Follow the table through what a turn did to it: the tables it
		## replaced, oldest first, and then the present one. The caller then
		## lets the table's record start again (`TableCore.followed`).
		follow : Picks(k), Table(k, v), (k, v -> Bool) -> Picks(k)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		follow = |{ held, asks, version, from, wrote, few }, table, selectable| {
			{ past, left, edited } = TableCore.went_through(table)
			now = SelectionCore.part(table, left)
			var $held = held
			var $at = 0
			while $at < past.len() {
				before = part_at(past, $at)
				next = if ($at + 1 < past.len()) part_at(past, $at + 1) else now
				$held = SelectionCore.replaced($held, before, next, selectable)
				$at = $at + 1
			}
			before = SelectionCore.Selected.len($held)
			{ selected: after, moved } = settled($held, now, edited, selectable)
			if moved or (!past.is_empty() and before > 0) or before != held.len() {
				{ held: after, asks, version: version + 1, from, wrote: Many, few }
			} else {
				{ held: after, asks, version, from, wrote, few }
			}
		}

		## Do what was asked, in order, on the table the turn leaves. What
		## was asked last about a key decides, so each key is looked up once,
		## however many writes named it.
		answer : Picks(k), Table(k, v), (k, v -> Bool) -> Picks(k)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		answer = |{ held, asks, version, from, wrote, few }, table, selectable| if asks.is_empty() {
			{ held, asks, version, from, wrote, few }
		} else {
			{ afresh, take, put } = last_words(asks)
			(start, known, dropped) = if (afresh) (SelectionCore.nothing(table), Few([]), named(few)) else (held, few, Keys(End))
			left = if (take.is_empty()) start else SelectionCore.without_keys(start, take, table)
			after = if (put.is_empty()) left else SelectionCore.with_keys(left, put, table, selectable)
			{
				held: after,
				asks: End,
				version: version + 1,
				from,
				wrote: also(also(both(wrote, dropped), take), put),
				few: few_after(known, take, put),
			}
		}

		## The end of a turn: every reader has seen what changed.
		rest : Picks(k) -> Picks(k)
		rest = |{ held, asks, version, few, .. }| { held, asks, version, from: version, wrote: Keys(End), few }

		## Whether the last turn ended: nothing asked waits, and nothing changed
		## is still named.
		is_ready : Picks(k) -> Bool
		is_ready = |{ asks, version, from, .. }| asks.is_empty() and version == from

		## The same selection for the same table under another identity, which a
		## store gives its tables when it starts.
		owned_by : Picks(k), Table(k, v) -> Picks(k)
		owned_by = |{ held, asks, version, from, wrote, few }, table| {
			{ held: selected_in(table, held.set), asks, version, from, wrote, few }
		}

		## What is wrong with the selection of a table between turns, or "".
		## Linear in the table, for the settle check.
		drift : Picks(k), Table(k, v), (k, v -> Bool) -> Str
		drift = |{ held, .. }, table, selectable| {
			count = TableCore.fold_entries(table, 0.U64, |n, key, { row, serial }| if (held.set.contains(serial) and selectable(key, row)) n + 1 else n)
			match same_table({ id: held.id, epoch: held.epoch }, owner(table)) {
				Err(why) => why
				Ok({}) => if (count == held.set.len()) "" else "${held.set.len().to_str()} rows are selected, and the table holds ${count.to_str()} of them that can be"
			}
		}
	}

	## A table a turn wrote, and the rows that left it since the turn began.
	## Made by `part`, which refuses what can't be true of the two.
	Part(k, v) :: { table : Table(k, v), left : Dict(k, U64) }

	## The rows of a view in its order. Made by `shown` from the view's table.
	Shown(k) :: { rows : List({ key : k, serial : U64, selectable : Bool }), id : U64, epoch : U64 }

	## Rows at positions of a view. What lies past its end names no row.
	Windows : List({ start : U64, count : U64 })

	## What a user asks for: only these rows, these too, not these, every row
	## the view shows, or none at all.
	Gesture : [Only(Windows), Add(Windows), Take(Windows), All, Nothing]

	## No row of `table`.
	nothing : Table(k, v) -> Selected
	nothing = |table| selected_in(table, SerialSet.none)

	## A table still in the turn that wrote it, and in `left` the serial of
	## each row it held at the start of the turn and that has been taken out
	## since. The table's own changes can't tell: `update_all` drops them, and
	## an ordered table does after many moves. A row that `left` names must
	## have been there at the start and be gone, and while the table still has
	## its changes they must name the same row. Linear in `left`.
	##
	## A selected row that left and that `left` does not name stops `replaced`
	## and `settle`, with one exception. If the turn replaced the table, and
	## then took a row out of the new one and put its key back, nothing in the
	## new table tells, and the row is no longer selected.
	part : Table(k, v), Dict(k, U64) -> Part(k, v)
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	part = |table, left| match sound_part(table, left) {
		Ok({}) => { table, left }
		Err(why) => crash why
	}

	## The rows of a view of `table` by their keys, in its order.
	shown : Table(k, v), List(k), (k, v -> Bool) -> Shown(k)
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	shown = |table, keys, selectable| {
		{ id, epoch, .. } = TableCore.mark(table)
		var $rows = List.with_capacity(keys.len())
		for key in keys {
			match TableCore.entry_get(table, key) {
				Ok({ row, serial }) => {
					$rows = $rows.append({ key, serial, selectable: selectable(key, row) })
				}
				Err(_) => {
					crash "internal: SelectionCore.shown: a view shows a row that its table does not hold"
				}
			}
		}
		{ rows: $rows, id, epoch }
	}

	## Apply a gesture to the rows a view shows. Rows a query hides change
	## only by `Only` and `Nothing`. In a turn that replaced the table it comes
	## after `settle`: until then the view and the selection name different
	## tables, which stops. Linear in the rows the gesture names.
	gesture : Selected, Shown(k), Gesture -> Selected
	gesture = |{ set, id, epoch }, view, asked| {
		expect_ok(same_table({ id, epoch }, { id: view.id, epoch: view.epoch }))
		after = match asked {
			Only(windows) => SerialSet.none.add_all(serials(view.rows, windows))
			Add(windows) => set.add_all(serials(view.rows, windows))
			Take(windows) => set.remove_all(serials(view.rows, windows))
			All => set.add_all(serials(view.rows, [{ start: 0, count: view.rows.len() }]))
			Nothing => SerialSet.none
		}
		{ set: after, id, epoch }
	}

	## Take the selection from a table a turn replaced to the next one, which
	## ends the turn so far: a row that left the old table, or can't be
	## selected there any more, is not selected in the next. The engine calls
	## it at the end of the turn for each replaced table, oldest first, and
	## then `settle`. Linear in the rows that left the two tables, and while
	## something is selected in all the rows the old one holds.
	replaced : Selected, Part(k, v), Part(k, v), (k, v -> Bool) -> Selected
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	replaced = |{ set, id, epoch }, before, next, selectable| {
		mark = TableCore.mark(next.table)
		expect_ok(same_table({ id, epoch }, owner(before.table)))
		expect_ok(follows({ id, epoch }, owner(next.table)))
		still = leave(set, before).set
		carried = if (still.len() == 0) still else {
			expect_ok(all_held(still, before.table))
			carry(still, before, next, selectable)
		}
		{ set: carried, id, epoch: mark.epoch }
	}

	## Bring the selection up to date with the table a turn left. Linear in
	## the rows that left and the rows written, and after a whole rewrite in
	## the table while something is selected.
	settle : Selected, Part(k, v), (k, v -> Bool) -> Selected
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	settle = |held, now, selectable| {
		edited = match TableCore.entry_changes(now.table) {
			Keyed(record) => Rows(record.keys())
			Rewritten => Every
		}
		settled(held, now, edited, selectable).selected
	}

	## The rows of `keys`, for an app that selects rows itself. A key that is
	## missing, or whose row can't be selected, names none. In a turn that
	## replaced the table it comes after `settle`: a selection made from the new
	## table can't follow the replacement again, which stops.
	of_keys : List(k), Table(k, v), (k, v -> Bool) -> Selected
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	of_keys = |keys, table, selectable| {
		selected_in(table, SerialSet.none.add_all(serials_of(keys, table, selectable)))
	}

	## The selection with the rows of `keys` too, as `of_keys` finds them.
	with_keys : Selected, List(k), Table(k, v), (k, v -> Bool) -> Selected
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	with_keys = |{ set, id, epoch }, keys, table, selectable| {
		expect_ok(same_table({ id, epoch }, owner(table)))
		{ set: set.add_all(serials_of(keys, table, selectable)), id, epoch }
	}

	## The selection without the rows of `keys`.
	without_keys : Selected, List(k), Table(k, v) -> Selected
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	without_keys = |{ set, id, epoch }, keys, table| {
		expect_ok(same_table({ id, epoch }, owner(table)))
		{ set: set.remove_all(serials_of(keys, table, |_, _| True)), id, epoch }
	}

	## What a command acts on: the selected rows a view shows, in its order.
	shown_keys : Selected, Shown(k) -> List(k)
	shown_keys = |{ set, id, epoch }, view| {
		expect_ok(same_table({ id, epoch }, { id: view.id, epoch: view.epoch }))
		view.rows.keep_if(|{ serial, .. }| set.contains(serial)).map(|{ key, .. }| key)
	}
}

## A list, newest first, that a write makes longer without copying it.
## TODO: use a list once builds that are not specialized append to one in a
## store cell in place ("Boxy copies a sparse write of a large value" under
## "Compiler Limitations" in design.md).
Chain(a) := [End, Link(a, Chain(a))].{
	is_empty : Chain(a) -> Bool
	is_empty = |chain| match chain {
		End => True
		Link(_, _) => False
	}

	## The items of the lists in a chain of them, once each time they occur.
	joined : Chain(List(b)) -> List(b)
	joined = |chain| {
		var $out = []
		var $rest = chain
		var $more = !chain.is_empty()
		while $more {
			match $rest {
				Link(items, before) => {
					$out = $out.concat(items)
					$rest = before
				}
				End => {
					$more = False
				}
			}
		}
		$out
	}
}

## How many keys a selection names one by one (`Picks`).
few_keys : U64
few_keys = 16

at_most : List(k) -> [Few(List(k)), Lots]
at_most = |keys| if (keys.len() <= few_keys) Few(keys) else Lots

named : [Few(List(k)), Lots] -> [Keys(Chain(List(k))), Many]
named = |few| match few {
	Few([]) => Keys(End)
	Few(keys) => Keys(Link(keys, End))
	Lots => Many
}

also : [Keys(Chain(List(k))), Many], List(k) -> [Keys(Chain(List(k))), Many]
also = |wrote, keys| match wrote {
	Keys(lists) => if (keys.is_empty()) Keys(lists) else Keys(Link(keys, lists))
	Many => Many
}

## What two steps of a turn changed. The second names one list at most.
both : [Keys(Chain(List(k))), Many], [Keys(Chain(List(k))), Many] -> [Keys(Chain(List(k))), Many]
both = |wrote, more| match (wrote, more) {
	(Keys(lists), Keys(End)) => Keys(lists)
	(Keys(lists), Keys(Link(keys, _))) => Keys(Link(keys, lists))
	_ => Many
}

## The keys that hold every selected one, once `take` left and `put` came.
few_after : [Few(List(k)), Lots], List(k), List(k) -> [Few(List(k)), Lots]
	where [k.is_eq : k, k -> Bool]
few_after = |few, take, put| match few {
	Few(known) if put.len() <= few_keys => {
		at_most(known.keep_if(|key| !take.contains(key) and !put.contains(key)).concat(put))
	}
	_ => Lots
}

## What a list of asks comes to: whether it starts from no row, the keys it
## takes out and the keys it puts in. No key is in both.
Words(k) : { afresh : Bool, take : List(k), put : List(k) }

last_words : Chain(SelectionCore.Ask(k)) -> Words(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
last_words = |asks| match asks {
	# One ask, or one that ignores those before it, names its keys itself.
	Link(Select(keys), _) => { afresh: True, take: [], put: keys }
	Link(Clear, _) => { afresh: True, take: [], put: [] }
	Link(Add(keys), End) => { afresh: False, take: [], put: keys }
	Link(Remove(keys), End) => { afresh: False, take: keys, put: [] }
	_ => {
		var $rest = asks
		var $said = Set.empty()
		var $take = []
		var $put = []
		var $afresh = False
		var $more = True
		while $more {
			(rest, keys, puts) = match $rest {
				End => (End, [], False)
				Link(Clear, _) => (End, [], False)
				Link(Select(named_keys), _) => (End, named_keys, True)
				Link(Add(named_keys), before) => (before, named_keys, True)
				Link(Remove(named_keys), before) => (before, named_keys, False)
			}
			$afresh = match $rest {
				Link(Select(_), _) | Link(Clear, _) => True
				_ => False
			}
			for key in keys {
				if !$said.contains(key) {
					$said = $said.insert(key)
					if puts {
						$put = $put.append(key)
					} else {
						$take = $take.append(key)
					}
				}
			}
			$rest = rest
			$more = !rest.is_empty()
		}
		{ afresh: $afresh, take: if ($afresh) [] else $take, put: $put }
	}
}

part_at : List({ table : Table(k, v), left : Dict(k, U64) }), U64 -> SelectionCore.Part(k, v)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
part_at = |past, at| match past.get(at) {
	Ok({ table, left }) => SelectionCore.part(table, left)
	Err(_) => crash "internal: SelectionCore.follow: index"
}

## The serials of the rows of `keys` that can be selected.
serials_of : List(k), Table(k, v), (k, v -> Bool) -> List(U64)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
serials_of = |keys, table, selectable| {
	var $found = List.with_capacity(keys.len())
	for key in keys {
		match TableCore.entry_get(table, key) {
			Ok({ row, serial }) if selectable(key, row) => {
				$found = $found.append(serial)
			}
			_ => {}
		}
	}
	$found
}

## `settle`, and whether a selected row left, came back or can't be selected
## any more.
settled : SelectionCore.Selected, SelectionCore.Part(k, v), TableCore.Edited(k), (k, v -> Bool) -> { selected : SelectionCore.Selected, moved : Bool }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
settled = |{ set, id, epoch }, now, edited, selectable| {
	expect_ok(same_table({ id, epoch }, owner(now.table)))
	{ set: still, moved } = leave(set, now)
	if still.len() == 0 {
		{ selected: { set: still, id, epoch }, moved }
	} else {
		count = still.len()
		gone = match edited {
			Rows(keys) => barred(keys, now.table, selectable)
			Every => TableCore.fold_entries(now.table, [], |out, key, { row, serial }| if (selectable(key, row)) out else out.append(serial))
		}
		after = still.remove_all(gone)
		{ selected: { set: after, id, epoch }, moved: moved or after.len() != count }
	}
}

## The cell that holds a table, and how often it was replaced.
Owner : { id : U64, epoch : U64 }

owner : Table(k, v) -> Owner
owner = |table| {
	{ id, epoch, .. } = TableCore.mark(table)
	{ id, epoch }
}

selected_in : Table(k, v), SerialSet -> SelectionCore.Selected
selected_in = |table, set| {
	{ id, epoch } = owner(table)
	{ set, id, epoch }
}

expect_ok : Try({}, Str) -> {}
expect_ok = |checked| match checked {
	Ok({}) => {}
	Err(why) => crash why
}

## A selection meets only the table it belongs to.
same_table : Owner, Owner -> Try({}, Str)
same_table = |held, table| if held.id != table.id {
	Err("internal: SelectionCore: the selection belongs to another cell's table")
} else if held.epoch != table.epoch {
	Err("internal: SelectionCore: the table was replaced, and the selection has not followed")
} else {
	Ok({})
}

## The table that replaced a selection's table is one replacement on.
follows : Owner, Owner -> Try({}, Str)
follows = |held, next| if (next == { id: held.id, epoch: held.epoch + 1 }) Ok({}) else Err("internal: SelectionCore.replaced: the next table does not follow the selection's")

## What must be true of a turn's table and the rows said to have left it.
sound_part : Table(k, v), Dict(k, U64) -> Try({}, Str)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
sound_part = |table, left| {
	if TableCore.is_ready(table) {
		return Err("internal: SelectionCore.part: the table's turn has ended")
	}
	start = TableCore.serials_start(table)
	changes = TableCore.entry_changes(table)
	comparable = TableCore.changes_match_left(table)
	for (key, serial) in left.to_list() {
		if serial >= start {
			return Err("internal: SelectionCore.part: a row that left was not there when the turn began")
		}
		match TableCore.serial_of(table, key) {
			Ok(now) if now < start => {
				return Err("internal: SelectionCore.part: a row that left is still there")
			}
			_ => {}
		}
		match changes {
			Keyed(record) if comparable => match record.get(key) {
				Ok(Was({ serial: was, .. })) if was == serial => {}
				_ => {
					return Err("internal: SelectionCore.part: a row that left is not the one the table's changes name")
				}
			}
			_ => {}
		}
	}
	Ok({})
}

strayed : Str
strayed = "internal: SelectionCore: a selected row left the table and is not among those that left"

## Every member is a row the table holds. Linear in the table.
all_held : SerialSet, Table(k, v) -> Try({}, Str)
all_held = |set, table| {
	held = TableCore.fold_entries(table, 0.U64, |count, _, { serial, .. }| if (set.contains(serial)) count + 1 else count)
	if (held == set.len()) Ok({}) else Err(strayed)
}

## The serials of the rows of `keys` that can't be selected.
barred : List(k), Table(k, v), (k, v -> Bool) -> List(U64)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
barred = |keys, table, selectable| serials_of(keys, table, |key, row| !selectable(key, row))

## Follow the rows that left a table since its start, and say whether one of
## them was selected.
leave : SerialSet, SelectionCore.Part(k, v) -> { set : SerialSet, moved : Bool }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
leave = |set, { table, left }| {
	var $gone = []
	var $back = []
	for (key, serial) in left.to_list() {
		if set.contains(serial) {
			$gone = $gone.append(serial)
			match TableCore.serial_of(table, key) {
				Ok(next) => {
					$back = $back.append(next)
				}
				Err(_) => {}
			}
		}
	}
	moved = !$gone.is_empty()
	{ set: set.remove_all($gone).add_all($back), moved }
}

## The keys selected in one table, under the serials the next table gave them
## at its start.
carry : SerialSet, SelectionCore.Part(k, v), SelectionCore.Part(k, v), (k, v -> Bool) -> SerialSet
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
carry = |set, before, next, selectable| {
	keys = TableCore.fold_entries(before.table, List.with_capacity(set.len()), |out, key, { row, serial }| if (set.contains(serial) and selectable(key, row)) out.append(key) else out)
	start = TableCore.serials_start(next.table)
	var $still = List.with_capacity(keys.len())
	for key in keys {
		match TableCore.serial_of(next.table, key) {
			Ok(serial) if serial < start => {
				$still = $still.append(serial)
			}
			_ => {}
		}
	}
	for (key, serial) in next.left.to_list() {
		match TableCore.entry_get(before.table, key) {
			Ok({ row, serial: was }) if set.contains(was) and selectable(key, row) => {
				$still = $still.append(serial)
			}
			_ => {}
		}
	}
	SerialSet.none.add_all($still)
}

## The serials of the rows at windows of a view that can be selected.
serials : List({ key : k, serial : U64, selectable : Bool }), SelectionCore.Windows -> List(U64)
serials = |rows, windows| {
	var $out = []
	for { start, count } in windows {
		# Counted, because a loop over a slice allocates once for each window.
		var $at = start
		end = if (start < rows.len()) start + U64.min(count, rows.len() - start) else start
		while $at < end {
			match rows.get($at) {
				Ok({ serial, selectable, .. }) if selectable => {
					$out = $out.append(serial)
				}
				_ => {}
			}
			$at = $at + 1
		}
	}
	$out
}

## Three rows with the serials 0, 1 and 2.
fresh : Table(U64, Str)
fresh = Table.from_list([1.U64, 2, 3].map(|key| { key, row: "row" })) ?? Table.empty({})

## The same rows in a turn of cell `id`.
begun : U64 -> Table(U64, Str)
begun = |id| TableCore.begin_changes(TableCore.with_id(fresh, id))

reason : Try(_, Str) -> Str
reason = |checked| match checked {
	Ok(_) => "accepted"
	Err(why) => why.split_on(": ").last() ?? why
}

## A selection meets its own table only: not another cell's, and not one that
## replaced it.
expect {
	table = begun(1)
	next = TableCore.kept(fresh, TableCore.mark(table))
	(reason(same_table(owner(table), owner(table))), reason(same_table(owner(table), owner(begun(2)))), reason(same_table(owner(table), owner(next)))) == ("accepted", "the selection belongs to another cell's table", "the table was replaced, and the selection has not followed")
}

## A selection follows its table one replacement at a time.
expect {
	table = begun(1)
	next = TableCore.kept(fresh, TableCore.mark(table))
	after = TableCore.kept(fresh, TableCore.mark(next))
	other = TableCore.kept(fresh, TableCore.mark(begun(2)))
	refused = "the next table does not follow the selection's"
	[next, table, after, other].map(|found| reason(follows(owner(table), owner(found)))) == ["accepted", refused, refused, refused]
}

## A row that left was there at the start, is gone, and is the one the changes
## name, and the turn is still open.
expect {
	table = begun(1)
	one = |serial| Dict.empty().insert(1, serial)
	{
		noted: reason(sound_part(table.remove(1), one(0))),
		returned: reason(sound_part(table.remove(1).insert(1, "new"), one(0))),
		later: reason(sound_part(table.remove(1), one(3))),
		there: reason(sound_part(table, one(0))),
		another: reason(sound_part(table.remove(1), one(1))),
		ended: reason(sound_part(TableCore.finish_changes(table), Dict.empty())),
	}
		== {
			noted: "accepted",
			returned: "accepted",
			later: "a row that left was not there when the turn began",
			there: "a row that left is still there",
			another: "a row that left is not the one the table's changes name",
			ended: "the table's turn has ended",
		}
}

## A selected row that left without a word is found when the table is
## replaced. Between turns `Picks.drift` finds it.
expect {
	table = begun(1)
	set = SerialSet.none.add_all([0, 1, 2])
	missing = "a selected row left the table and is not among those that left"
	[table.update(1, |_| "new"), table.remove(1), table.remove(1).insert(1, "new"), table.update_all(|_, row| row), table.remove(1).update_all(|_, row| row)].map(|now| reason(all_held(set, now))) == ["accepted", missing, missing, "accepted", missing]
}

## The last word on a key decides, across the writes of one decision, and
## what came before a `Select` or a `Clear` doesn't count.
expect {
	table = begun(1)
	held = |asks| {
		picks = asks.fold(SelectionCore.Picks.none(table), |out, asked| out.ask(asked)).answer(table, |_, _| True)
		chosen = picks.selected()
		[1.U64, 2, 3].keep_if(
			|key| match TableCore.serial_of(table, key) {
				Ok(serial) => chosen.contains(serial)
				Err(Missing) => False
			},
		)
	}
	{
		again: held([Add([1, 2]), Remove([1]), Add([1]), Remove([2])]),
		only: held([Add([1]), Select([2]), Add([3, 9])]),
		cleared: held([Add([1]), Clear, Add([3]), Remove([1])]),
		none: held([Select([1, 2, 3]), Clear]),
		all: held([Add([1]), Add([2]), Add([3]), Add([1])]),
	}
		== { again: [1], only: [2, 3], cleared: [3], none: [], all: [1, 2, 3] }
}

## A row that is selected and taken out again and again leaves the selection's
## short list of keys as it was, so the next `Clear` still names its keys.
expect {
	table = begun(1)
	turn = |picks, asked| picks.rest().ask(asked).answer(table, |_, _| True)
	toggled = (0.U64).until(40).fold(turn(SelectionCore.Picks.none(table), Select([3])), |picks, at| turn(picks, if (at % 2 == 0) Add([1]) else Remove([1])))
	cleared = turn(toggled, Clear)
	cleared.changed_since(cleared.version_of() - 1) == Keys([3])
}

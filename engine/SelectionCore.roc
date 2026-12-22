import SerialSet
import TableCore exposing [Table]

## The rules of the selected rows of a table cell, as pure functions. Nothing
## in the engine calls them yet.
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
		still = leave(set, before)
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
	settle = |{ set, id, epoch }, now, selectable| {
		expect_ok(same_table({ id, epoch }, owner(now.table)))
		moved = leave(set, now)
		after = if (moved.len() == 0) moved else match TableCore.entry_changes(now.table) {
			Keyed(record) => match unselectable(moved, record.to_list(), now.table, selectable) {
				Ok(gone) => moved.remove_all(gone)
				Err(why) => crash why
			}
			Rewritten => {
				expect_ok(all_held(moved, now.table))
				moved.remove_all(TableCore.fold_entries(now.table, [], |out, key, { row, serial }| if (selectable(key, row)) out else out.append(serial)))
			}
		}
		{ set: after, id, epoch }
	}

	## The rows of `keys`, for an app that selects rows itself. A key that is
	## missing, or whose row can't be selected, names none. In a turn that
	## replaced the table it comes after `settle`: a selection made from the new
	## table can't follow the replacement again, which stops.
	of_keys : List(k), Table(k, v), (k, v -> Bool) -> Selected
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	of_keys = |keys, table, selectable| {
		var $found = []
		for key in keys {
			match TableCore.entry_get(table, key) {
				Ok({ row, serial }) if selectable(key, row) => {
					$found = $found.append(serial)
				}
				_ => {}
			}
		}
		selected_in(table, SerialSet.none.add_all($found))
	}

	## What a command acts on: the selected rows a view shows, in its order.
	shown_keys : Selected, Shown(k) -> List(k)
	shown_keys = |{ set, id, epoch }, view| {
		expect_ok(same_table({ id, epoch }, { id: view.id, epoch: view.epoch }))
		view.rows.keep_if(|{ serial, .. }| set.contains(serial)).map(|{ key, .. }| key)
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
			Keyed(record) => match record.get(key) {
				Ok(Was({ serial: was, .. })) if was == serial => {}
				_ => {
					return Err("internal: SelectionCore.part: a row that left is not the one the table's changes name")
				}
			}
			Rewritten => {}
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

## Of the rows a turn wrote, the serials of those that can't be selected now.
## No member may be a row that the turn took out.
unselectable : SerialSet, List((k, [Absent, Was(TableCore.Entry(v))])), Table(k, v), (k, v -> Bool) -> Try(List(U64), Str)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
unselectable = |set, written, table, selectable| {
	var $out = []
	for (key, was) in written {
		found = TableCore.entry_get(table, key)
		match (was, found) {
			(Was({ serial, .. }), Ok({ serial: current, .. })) if serial == current => {}
			(Was({ serial, .. }), _) => {
				if set.contains(serial) {
					return Err(strayed)
				}
			}
			(Absent, _) => {}
		}
		match found {
			Ok({ row, serial }) if !selectable(key, row) => {
				$out = $out.append(serial)
			}
			_ => {}
		}
	}
	Ok($out)
}

## Follow the rows that left a table since its start.
leave : SerialSet, SelectionCore.Part(k, v) -> SerialSet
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
	set.remove_all($gone).add_all($back)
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

## A selected row that left without a word is found, in a turn that wrote rows
## and in one that rewrote them all.
expect {
	table = begun(1)
	set = SerialSet.none.add_all([0, 1, 2])
	written = |now| match TableCore.entry_changes(now) {
		Keyed(record) => reason(unselectable(set, record.to_list(), now, |_, _| True))
		Rewritten => reason(all_held(set, now))
	}
	missing = "a selected row left the table and is not among those that left"
	[table.update(1, |_| "new"), table.remove(1), table.remove(1).insert(1, "new"), table.update_all(|_, row| row), table.remove(1).update_all(|_, row| row)].map(written) == ["accepted", missing, missing, "accepted", missing]
}

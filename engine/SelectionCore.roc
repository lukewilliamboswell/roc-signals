import OrderedTableCore exposing [OrderedTable]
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
## TODO compiler: switch these loops back to `fold` once Boxy stops copying
## the table for a closure that looks up keys in it (design.md, compiler
## limitations: "Boxy copies a table for a closure that looks a key up in it";
## verified by `fuzz/settle-scaling`).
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

		## Whether two selections of one table select the same rows.
		is_same : Selected, Selected -> Bool
		is_same = |a, b| a.id == b.id and a.epoch == b.epoch and a.set.is_same(b.set)
	}

	## What a decision asks of a selection, by keys: only these rows, these
	## too, not these, or none at all.
	Ask(k) : [Select(List(k)), Add(List(k)), Remove(List(k)), Clear]

	## The ends of a range that the user selects in one list. `order` is the
	## revision of the list's order, and the places are of that order. A range
	## goes from the anchor to the focus. `version` is the selection's after
	## the gesture: as long as it stands, every row of the range that can be
	## selected is.
	##
	## Both rows are known by their keys: a row that an app sets again with
	## the same key is the same row. `was` says what the gesture did with the row
	## at the focus: `At` selected it, `Out` took it out from the keyboard, and
	## after `Beside` a step goes on from the first or the last block of selected
	## rows, not from the focus.
	##
	## `clear` says how far around the range the gesture found or left no other
	## selected row: from the place `from` up to `to`, while the table is at
	## `table`. The rows at its ends can be selected and aren't, or the list
	## ends there. An end that the range itself has reached says nothing.
	Ends(k) : [NoEnds, Ends({ list : List(U32), order : U64, version : U64, clear : { from : U64, to : U64, table : U64 }, anchor : [NoAnchor, Anchor({ key : k, place : U64 })], focus : { key : k, place : U64, was : [At, Out, Beside([First, Last])] } })]

	## The rows that the user drags, in the order of the list that they were
	## taken from, and that list's site. They stay until the next drag or a drop:
	## the page says nothing of a drag that was given up.
	Lifted(k) : [NoRows, Lifted({ list : List(U32), keys : List(k) })]

	## What the cell of a selection holds: the selected rows, what was asked
	## and waits for the end of the turn, newest first, and what the turn
	## changed. `version`
	## counts the changes, and `wrote` names the keys changed since `from`, or
	## `Many` if they are not known. `few` are keys that hold every selected
	## one, while they are few. `ends` are those of the range that the user
	## selects, for `Gestures`. `show` is a row that the app wants on screen at
	## the end of the turn, whether or not it is selected. `lifted` are the rows
	## that the user drags, for `Gestures`.
	Picks(k) :: { held : Selected, asks : Chain(Ask(k)), version : U64, from : U64, wrote : [Keys(Chain(List(k))), Many], few : [Few(List(k)), Lots], ends : Ends(k), lifted : Lifted(k), show : [NoRow, Row(k)] }.{

		## A selection of no row of `table`.
		none : Table(k, v) -> Picks(k)
		none = |table| { held: SelectionCore.nothing(table), asks: End, version: 0, from: 0, wrote: Keys(End), few: Few([]), ends: NoEnds, lifted: NoRows, show: NoRow }

		## Ask, for the end of the turn. Keys are looked up there, so a handler
		## can insert a row and select it in either order.
		ask : Picks(k), Ask(k) -> Picks(k)
		ask = |{ held, asks, version, from, wrote, few, ends, lifted, show }, wanted| { held, asks: Link(wanted, asks), version, from, wrote, few, ends, lifted, show }

		## The ends of the range that the user is selecting.
		ends_of : Picks(k) -> Ends(k)
		ends_of = |picks| picks.ends

		## The same selection with other ends for the next range and step.
		with_ends : Picks(k), Ends(k) -> Picks(k)
		with_ends = |{ held, asks, version, from, wrote, few, lifted, show, .. }, ends| { held, asks, version, from, wrote, few, ends, lifted, show }

		## The rows that the user drags.
		lifted_of : Picks(k) -> Lifted(k)
		lifted_of = |picks| picks.lifted

		## The same selection while other rows are dragged.
		with_lifted : Picks(k), Lifted(k) -> Picks(k)
		with_lifted = |{ held, asks, version, from, wrote, few, ends, show, .. }, lifted| { held, asks, version, from, wrote, few, ends, lifted, show }

		## Have the lists of this turn show a row. The last one asked for counts.
		showing : Picks(k), k -> Picks(k)
		showing = |{ held, asks, version, from, wrote, few, ends, lifted, .. }, key| { held, asks, version, from, wrote, few, ends, lifted, show: Row(key) }

		## The row that the lists of this turn are to show.
		to_show : Picks(k) -> [NoRow, Row(k)]
		to_show = |picks| picks.show

		## Whether no row is selected, known without a look at the table.
		is_none : Picks(k) -> Bool
		is_none = |picks| picks.held.set.len() == 0 and match picks.few {
			Few([]) => True
			Lots => True
			_ => False
		}

		## Keys that hold every selected one, while they are few.
		few_of : Picks(k) -> [Few(List(k)), Lots]
		few_of = |picks| picks.few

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

		## The keys changed since `seen`, if that is known and there are at most
		## `most`. A reader that would pass over everything for more of them
		## says so here, so that no list of every row is made for it.
		changed_since : Picks(k), { seen : U64, most : U64 } -> [Keys(List(k)), Many]
		changed_since = |picks, { seen, most }| if seen == picks.version {
			Keys([])
		} else if seen == picks.from {
			match picks.wrote {
				Keys(lists) if lists.item_count() <= most => Keys(lists.joined())
				_ => Many
			}
		} else {
			Many
		}

		## Follow the table through what a turn did to it: the tables it
		## replaced, oldest first, and then the present one. The caller then
		## lets the table's record start again (`TableCore.followed`).
		follow : Picks(k), Table(k, v), (k, v -> Bool) -> Picks(k)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		follow = |{ held, asks, version, from, wrote, few, ends, lifted, show }, table, selectable| if SelectionCore.Selected.len(held) == 0 {
			# No row of any table is selected, so there is none to look for.
			{ held: SelectionCore.nothing(table), asks, version, from, wrote, few, ends, lifted, show }
		} else {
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
			changed = if ((!past.is_empty() and before > 0) or before != held.len()) Many else moved
			match changed {
				Keys([]) => { held: after, asks, version, from, wrote, few, ends, lifted, show }
				Keys(keys) => { held: after, asks, version: version + 1, from, wrote: also(wrote, keys), few, ends, lifted, show }
				Many => { held: after, asks, version: version + 1, from, wrote: Many, few, ends, lifted, show }
			}
		}

		## Whether `follow` and `answer` would leave this as it is, because
		## nothing is selected, asked or changed.
		is_idle : Picks(k), Table(k, v) -> Bool
		is_idle = |{ held, asks, version, from, .. }, table| {
			{ id, epoch, .. } = TableCore.mark(table)
			SelectionCore.Selected.len(held) == 0 and asks.is_empty() and version == from and held.id == id and held.epoch == epoch and !TableCore.is_recorded(table)
		}

		## Do what was asked, in order, on the table the turn leaves. What
		## was asked last about a key decides, so each key is looked up once,
		## however many writes named it.
		answer : Picks(k), Table(k, v), (k, v -> Bool) -> Picks(k)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		answer = |{ held, asks, version, from, wrote, few, ends, lifted, show }, table, selectable| if asks.is_empty() {
			{ held, asks, version, from, wrote, few, ends, lifted, show }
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
				ends,
				lifted,
				show,
			}
		}

		## Select every row that `keep` lets through and that can be selected,
		## and no other, as `Select` does for their keys at the end of a turn.
		## One pass over the table, and a second if only a few rows are left,
		## for their keys.
		only_kept : Picks(k), Table(k, v), { keep : (k, v -> Bool), selectable : (k, v -> Bool) } -> Picks(k)
		only_kept = |{ version, from, wrote, few, ends, lifted, show, .. }, table, { keep, selectable }| {
			chosen = TableCore.fold_entries(table, List.with_capacity(table.len()), |out, key, { row, serial }| if (keep(key, row) and selectable(key, row)) out.append(serial) else out)
			held = selected_in(table, SerialSet.none.add_all(chosen))
			if chosen.len() > few_keys {
				{ held, asks: End, version: version + 1, from, wrote: Many, few: Lots, ends, lifted, show }
			} else {
				keys = TableCore.fold_entries(table, [], |out, key, { row, .. }| if (keep(key, row) and selectable(key, row)) out.append(key) else out)
				{ held, asks: End, version: version + 1, from, wrote: also(both(wrote, named(few)), keys), few: Few(keys), ends, lifted, show }
			}
		}

		## How many of the selected rows `keep` lets through, and which it is if
		## it is one, for a reader that counted before: `seen` is what it had
		## then, for the same `keep`, or for any if it counted a selection of
		## no row (`Tally.is_of_none`).
		##
		## A few selected rows are looked up. Otherwise the count is corrected
		## from the keys that the turn wrote or selected, if the reader saw the
		## state the turn began with. Any other count is one pass over the
		## table, which asks for the bit before it calls `keep`.
		tally : Picks(k), Table(k, v), (k, v -> Bool), [First, After(Tally(k))] -> Tally(k)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		tally = |picks, table, keep, seen| {
			set = picks.held.set
			table_version = TableCore.version(table)
			(count, only) = match picks.few {
				Few(keys) => counted(distinct(keys), set, table, keep)
				Lots => match seen {
					First => counted_all(set, table, keep)
					After(old) => {
						match to_look_up(picks, table, old) {
							Keys({ written: rows, selected: keys }) => {
								var $count = old.count
								var $came = NotOne
								for key in distinct(rows.concat(keys)) {
									now = TableCore.entry_get(table, key)
									was = if (rows.is_empty()) now else TableCore.entry_before(table, key)
									before = counts(old.set, was, key, keep)
									after = counts(set, now, key, keep)
									if after {
										$came = One(key)
									}
									if before and !after {
										$count = $count - 1
									} else if after and !before {
										$count = $count + 1
									}
								}
								match $came {
									One(key) if $count == 1 => (1, One(key))
									# A row that didn't change is the one that is left.
									_ if $count == 1 and old.count == 1 => (1, old.only)
									_ if $count == 1 => counted_all(set, table, keep)
									_ => ($count, NotOne)
								}
							}
							Many => counted_all(set, table, keep)
						}
					}
				}
			}
			{ count, only, set, version: picks.version, table_version }
		}

		## The keys of the selected rows that `keep` lets through, ordered by
		## `sort` and then by when they entered the table, as a table view
		## orders them. One pass over the table, or a lookup for each of a few
		## selected rows, and a sort of the rows it found.
		listed : Picks(k), Table(k, v), { keep : (k, v -> Bool), sort : (k, v -> s) } -> List(k)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
		listed = |picks, table, { keep, sort }| {
			set = picks.held.set
			found = match picks.few {
				Few(keys) => {
					var $out = []
					for key in distinct(keys) {
						match TableCore.entry_get(table, key) {
							Ok({ row, serial }) if set.contains(serial) and keep(key, row) => {
								$out = $out.append({ sort: sort(key, row), serial, key })
							}
							_ => {}
						}
					}
					$out
				}
				Lots => TableCore.fold_entries(table, [], |out, key, { row, serial }| if (set.contains(serial) and keep(key, row)) out.append({ sort: sort(key, row), serial, key }) else out)
			}
			found.sort_with(
				|a, b| match a.sort.order_relative_to(b.sort) {
					Same => if (a.serial < b.serial) Before else if (a.serial > b.serial) After else Same
					order => order
				},
			).map(|{ key, .. }| key)
		}

		## `listed` for an ordered table, in the order it keeps itself.
		listed_ordered : Picks(k), OrderedTable(k, v), (k, v -> Bool) -> List(k)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		listed_ordered = |picks, ordered, keep| {
			set = picks.held.set
			if set.len() == 0 {
				return []
			}
			table = OrderedTableCore.rows_of(ordered)
			chunks = OrderedTableCore.chunk_count(ordered)
			var $out = []
			var $place = 0.U64
			while $place < chunks {
				keys = OrderedTableCore.keys_in_chunk(ordered, $place)
				var $at = 0.U64
				while $at < keys.len() {
					key = keys.get($at) ?? crash "internal: SelectionCore.listed_ordered: key index"
					match TableCore.entry_get(table, key) {
						Ok({ row, serial }) if set.contains(serial) and keep(key, row) => {
							$out = $out.append(key)
						}
						_ => {}
					}
					$at = $at + 1
				}
				$place = $place + 1
			}
			$out
		}

		## Every selected key, in one pass over the table at most.
		keys_in : Picks(k), Table(k, v) -> List(k)
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		keys_in = |picks, table| {
			set = picks.held.set
			match picks.few {
				Few(keys) => {
					var $out = []
					for key in distinct(keys) {
						if picks.holds(table, key) {
							$out = $out.append(key)
						}
					}
					$out
				}
				Lots => TableCore.fold_entries(table, List.with_capacity(set.len()), |out, key, { serial, .. }| if (set.contains(serial)) out.append(key) else out)
			}
		}

		## Whether the row of `key` is selected.
		holds : Picks(k), Table(k, v), k -> Bool
			where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
		holds = |picks, table, key| match TableCore.serial_of(table, key) {
			Ok(serial) => picks.held.set.contains(serial)
			Err(Missing) => False
		}

		## The end of a turn: every reader has seen what changed.
		rest : Picks(k) -> Picks(k)
		rest = |{ held, asks, version, few, ends, lifted, .. }| { held, asks, version, from: version, wrote: Keys(End), few, ends, lifted, show: NoRow }

		## Whether the last turn ended: nothing asked waits, no row is to be
		## shown, and nothing changed is still named.
		is_ready : Picks(k) -> Bool
		is_ready = |{ asks, version, from, show, .. }| match show {
			NoRow => asks.is_empty() and version == from
			Row(_) => False
		}

		## The same selection for the same table under another identity, which a
		## store gives its tables when it starts.
		owned_by : Picks(k), Table(k, v) -> Picks(k)
		owned_by = |{ held, asks, version, from, wrote, few, ends, lifted, show }, table| {
			{ held: selected_in(table, held.set), asks, version, from, wrote, few, ends, lifted, show }
		}

		## What is wrong with the selection of a table between turns, or "".
		## Linear in the table, for the settle check.
		drift : Picks(k), Table(k, v), (k, v -> Bool) -> Str
		drift = |{ held, .. }, table, selectable| {
			count = TableCore.fold_entries(table, 0.U64, |n, key, { row, serial }| if (held.set.contains(serial) and selectable(key, row)) n + 1 else n)
			match same_table({ id: held.id, epoch: held.epoch }, owner(table)) {
				Err(why) => why
				Ok({}) if held.set.len() > 0 and !TableCore.is_recorded(table) => "rows are selected, and the table doesn't record what the selection has to follow"
				Ok({}) => if (count == held.set.len()) "" else "${held.set.len().to_str()} rows are selected, and the table holds ${count.to_str()} of them that can be"
			}
		}
	}

	## How many selected rows a view keeps, which it is if it is one, and what
	## was counted: the selection and the versions of it and of its table.
	Tally(k) :: { count : U64, only : [One(k), NotOne], set : SerialSet, version : U64, table_version : U64 }.{

		## Whether no row was selected at all, so that the count holds for any
		## table and any query.
		is_of_none : Tally(k) -> Bool
		is_of_none = |tally| tally.set.len() == 0

		## Whether the selection is still the one that was counted.
		is_of : Tally(k), Picks(k) -> Bool
		is_of = |tally, picks| tally.version == picks.version

		## The number counted.
		count_of : Tally(k) -> U64
		count_of = |tally| tally.count

		## The key of the row, if exactly one was counted.
		only_of : Tally(k) -> [One(k), NotOne]
		only_of = |tally| tally.only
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
	## A selected row that left and that `left` does not name stops `replaced`,
	## with one exception. If the turn replaced the table, and then took a row
	## out of the new one and put its key back, nothing in the new table tells,
	## and the row is no longer selected.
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
## TODO compiler: replace `Chain` with a plain `List` once
## `replaced-turn-scaling` passes with one in every lowering ("Boxy copies a
## sparse write of a large value" in design.md's compiler limitations).
Chain(a) := [End, Link(a, Chain(a))].{
	is_empty : Chain(a) -> Bool
	is_empty = |chain| match chain {
		End => True
		Link(_, _) => False
	}

	## How many items the lists in a chain of them hold.
	item_count : Chain(List(b)) -> U64
	item_count = |chain| {
		var $count = 0
		var $rest = chain
		var $more = !chain.is_empty()
		while $more {
			match $rest {
				Link(items, before) => {
					$count = $count + items.len()
					$rest = before
				}
				End => {
					$more = False
				}
			}
		}
		$count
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

## Whether an entry is a selected row that `keep` lets through.
counts : SerialSet, Try(TableCore.Entry(v), [Missing]), k, (k, v -> Bool) -> Bool
counts = |set, entry, key, keep| match entry {
	Ok({ row, serial }) => set.contains(serial) and keep(key, row)
	Err(_) => False
}

## How many of `keys`, and below of all rows, are such rows, and which it is
## if it is one.
counted : List(k), SerialSet, Table(k, v), (k, v -> Bool) -> (U64, [One(k), NotOne])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
counted = |keys, set, table, keep| {
	var $count = 0.U64
	var $last = NotOne
	for key in keys {
		if counts(set, TableCore.entry_get(table, key), key, keep) {
			$count = $count + 1
			$last = One(key)
		}
	}
	($count, if ($count == 1) $last else NotOne)
}

## The keys that can count otherwise than they did for `old`: those of rows
## written since and those selected or taken out since. `Many` if they aren't
## known, or are more than a quarter of the rows, for which one pass over the
## table is cheaper.
to_look_up : SelectionCore.Picks(k), Table(k, v), SelectionCore.Tally(k) -> [Keys({ written : List(k), selected : List(k) }), Many]
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
to_look_up = |picks, table, old| {
	# With no row selected then, none was counted, whatever was written since
	# and whatever the query was.
	written = if old.set.len() == 0 or old.table_version == TableCore.version(table) {
		Keys([])
	} else if old.table_version == TableCore.changes_start(table) {
		TableCore.written_keys(table)
	} else {
		Rewritten
	}
	match (written, picks.changed_since({ seen: old.version, most: table.len() // 4 })) {
		(Keys(rows), Keys(keys)) if (rows.len() + keys.len()) * 4 <= table.len() => Keys({ written: rows, selected: keys })
		_ => Many
	}
}

## The key takes a second pass, which only a single row pays for.
counted_all : SerialSet, Table(k, v), (k, v -> Bool) -> (U64, [One(k), NotOne])
counted_all = |set, table, keep| {
	count = if (set.len() == 0) 0 else TableCore.fold_entries(table, 0.U64, |n, key, { row, serial }| if (set.contains(serial) and keep(key, row)) n + 1 else n)
	only = if (count == 1) TableCore.fold_entries(table, NotOne, |found, key, { row, serial }| if (set.contains(serial) and keep(key, row)) One(key) else found) else NotOne
	(count, only)
}

## Each key once.
distinct : List(k) -> List(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
distinct = |keys| if (keys.len() < 2) keys else {
	var $seen = Set.with_capacity(keys.len())
	for key in keys {
		$seen = $seen.insert(key)
	}
	$seen.to_list()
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

## `settle`, and the keys of the selected rows that left, came back or can't
## be selected any more.
settled : SelectionCore.Selected, SelectionCore.Part(k, v), TableCore.Edited(k), (k, v -> Bool) -> { selected : SelectionCore.Selected, moved : [Keys(List(k)), Many] }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
settled = |{ set, id, epoch }, now, edited, selectable| {
	expect_ok(same_table({ id, epoch }, owner(now.table)))
	{ set: still, moved } = leave(set, now)
	if still.len() == 0 {
		{ selected: { set: still, id, epoch }, moved: Keys(moved) }
	} else match edited {
		Rows(keys) => {
			{ serials: gone, moved: too } = barred(keys, still, now.table, selectable, moved)
			{ selected: { set: still.remove_all(gone), id, epoch }, moved: Keys(too) }
		}
		Every => {
			after = still.remove_all(TableCore.fold_entries(now.table, [], |out, key, { row, serial }| if (selectable(key, row)) out else out.append(serial)))
			{ selected: { set: after, id, epoch }, moved: if (after.len() == still.len()) Keys(moved) else Many }
		}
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

## The selected rows of `keys` that can't be selected any more: their
## serials, and their keys after those of `moved`.
barred : List(k), SerialSet, Table(k, v), (k, v -> Bool), List(k) -> { serials : List(U64), moved : List(k) }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
barred = |keys, set, table, selectable, moved| {
	var $serials = []
	var $moved = moved
	for key in keys {
		match TableCore.entry_get(table, key) {
			Ok({ row, serial }) if set.contains(serial) and !selectable(key, row) => {
				$serials = $serials.append(serial)
				$moved = $moved.append(key)
			}
			_ => {}
		}
	}
	{ serials: $serials, moved: $moved }
}

## Follow the rows that left a table since its start, and name those that
## were selected.
leave : SerialSet, SelectionCore.Part(k, v) -> { set : SerialSet, moved : List(k) }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
leave = |set, { table, left }| {
	most = U64.min(left.len(), set.len())
	var $gone = List.with_capacity(most)
	var $back = List.with_capacity(most)
	var $moved = List.with_capacity(most)
	for (key, serial) in left.to_list() {
		if set.contains(serial) {
			$gone = $gone.append(serial)
			$moved = $moved.append(key)
			match TableCore.serial_of(table, key) {
				Ok(next) => {
					$back = $back.append(next)
				}
				Err(_) => {}
			}
		}
	}
	{ set: set.remove_all($gone).add_all($back), moved: $moved }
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
	(cleared.changed_since({ seen: cleared.version_of() - 1, most: 1 }), cleared.changed_since({ seen: cleared.version_of() - 1, most: 0 })) == (Keys([3]), Many)
}

## A count is corrected from the keys that changed. `keep` stops for any other
## key, so a pass over the table is an error here. More rows are selected than
## are looked up one by one.
expect {
	rows = Table.from_list((0.U64).until(100).fold([], |out, key| out.append({ key, row: "row" }))) ?? Table.empty({})
	table = TableCore.begin_changes(TableCore.with_id(TableCore.watch(rows), 1))
	turn = |picks, now, asked| SelectionCore.Picks.answer(SelectionCore.Picks.follow(asked.fold(picks.rest(), |held, wanted| held.ask(wanted)), now, |_, _| True), now, |_, _| True)
	only = |allowed| |key, _| if (allowed.contains(key)) key % 2 == 0 else crash "internal: key ${key.to_str()} was looked at"
	many = turn(SelectionCore.Picks.none(table), table, [Select((0.U64).until(40).fold([], |out, key| out.append(key)))])
	first = many.tally(table, |key, _| key % 2 == 0, First)
	added = turn(many, table, [Add([50, 51])])
	second = added.tally(table, only([50, 51]), After(first))
	written = table.remove(2).remove(3).update(4, |_| "new").insert(200, "new")
	removed = turn(added, written, [])
	third = removed.tally(written, only([2, 3, 4, 200]), After(second))
	cleared = turn(removed, written, [Select([6, 7, 8])])
	fourth = cleared.tally(written, only([6, 7, 8]), After(third))
	[first, second, third, fourth].map(SelectionCore.Tally.count_of) == [20, 21, 20, 2]
}

## After a count of no row, only the rows that are selected next are looked up,
## however old the count is: the table was written twice since, and the query is
## another one.
expect {
	rows = Table.from_list((0.U64).until(100).fold([], |out, key| out.append({ key, row: "row" }))) ?? Table.empty({})
	table = TableCore.begin_changes(TableCore.with_id(TableCore.watch(rows), 1))
	none = SelectionCore.Picks.none(table)
	old = none.tally(table, |_, _| True, First)
	written = |held, key| TableCore.begin_changes(TableCore.finish_changes(held)).update(key, |_| "new")
	later = written(written(table, 1), 2)
	picks = none.rest().ask(Select((0.U64).until(20).fold([], |out, key| out.append(key)))).answer(later, |_, _| True)
	even = |key, _| key % 2 == 0
	only_selected = match to_look_up(picks, later, old) {
		Keys({ written: rows_written, selected }) => rows_written.is_empty() and selected.len() == 20
		Many => False
	}
	only_selected and TableCore.changes_start(later) > TableCore.version(table) and picks.tally(later, even, After(old)).count == 10 and picks.tally(later, even, First).count == 10
}

## The one row that a view shows is named however it came to be alone: it was
## added, the others left, or another query shows no other. While it stays
## alone, no other row is looked at.
expect {
	rows = Table.from_list((0.U64).until(100).fold([], |out, key| out.append({ key, row: "row" }))) ?? Table.empty({})
	table = TableCore.begin_changes(TableCore.with_id(TableCore.watch(rows), 1))
	turn = |picks, asked| picks.rest().ask(asked).answer(table, |_, _| True)
	keys = (0.U64).until(80).fold([], |out, key| out.append(key))
	many = turn(SelectionCore.Picks.none(table), Select(keys))
	above = |least| |key, _| key >= least
	none = many.tally(table, above(80), First)
	came = turn(many, Add([90]))
	added = came.tally(table, |key, _| if (key == 90) True else crash "internal: key ${key.to_str()} was looked at", After(none))
	other = turn(came, Remove([3]))
	same = other.tally(table, |key, _| if (key == 3) False else crash "internal: key ${key.to_str()} was looked at", After(added))
	two = came.tally(table, above(79), First)
	left = turn(came, Remove([90])).tally(table, above(79), After(two))
	[none, added, same, two, left, many.tally(table, above(79), First)].map(SelectionCore.Tally.only_of) == [NotOne, One(90), One(90), NotOne, One(79), One(79)]
}

## An ordered table gives its selected rows in its own order, over several
## chunks, without those that `keep` leaves out.
expect {
	keys = (0.U64).until(1000).fold([], |out, at| out.append(at * 7 % 1000))
	ordered = OrderedTable.from_list(keys.map(|key| { key, row: key })) ?? OrderedTable.empty({})
	table = OrderedTableCore.rows_of(ordered)
	picks = SelectionCore.Picks.none(table).ask(Select((0.U64).until(1000).fold([], |out, key| if (key % 3 == 0) out.append(key) else out))).answer(table, |_, _| True)
	picks.listed_ordered(ordered, |_, row| row % 2 == 0) == keys.keep_if(|key| key % 6 == 0)
}

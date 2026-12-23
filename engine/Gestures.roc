import OrderedTableCore exposing [OrderedTable]
import OrderedView
import SelectionCore
import TableCore exposing [Table]
import View

## What a gesture on a list does to the selection of its table. The list is
## a view: an order of keys, read at windows. A gesture is applied at once,
## to the selection that the last turn left.
##
## A block is a run of selected rows, next to each other in the list's order.
## A heading, which can't be selected, doesn't end it.
##
## The two kinds of list are told apart here, and not by functions that their
## sites give, for the reasons in design.md's compiler limitations.
Gestures := [].{

	## What a list sends. The places are of the order it saw. `by` counts the
	## rows that can be selected, up if it is negative.
	Gesture : [Only(U64), Toggle(U64), ToggleAlone(U64), ToggleFocus, Extend(U64), Everything, Nothing, Step({ by : I64, extend : Bool }), Activate([Focus, At(U64)])]

	## A list on the page: a view of a table, sorted by the rows' values or in
	## the table's own order. `s` is what the first sorts by.
	Listing(k, v, s) : [Sorted(View(k, v, s), Table(k, v)), Placed(OrderedView(k, v), OrderedTable(k, v))]

	## Whether a gesture means the same in the order `now` as in the order
	## `saw`, which the list had when the user made it: one that names a place
	## does only in the same order.
	fits : Gesture, { saw : U64, now : U64 } -> Bool
	fits = |gesture, { saw, now }| match gesture {
		Only(_) | Toggle(_) | ToggleAlone(_) | Extend(_) | Activate(At(_)) => saw == now
		Everything | Nothing | Step(_) | ToggleFocus | Activate(Focus) => True
	}

	## What a gesture did: the selection, the place of the focus if the
	## gesture set one, and the row that it opens.
	Done(k) : { picks : SelectionCore.Picks(k), place : [At(U64), NoPlace], opens : [Row(k), NoRow] }

	## The selection after `gesture`, and the rest that it did. `list` names the view's site and `order` its
	## order.
	apply : SelectionCore.Picks(k), Gesture, { list : List(U32), order : U64 }, Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
	apply = |picks, gesture, where_, list_, selectable| match gesture {
		Nothing => { picks: done(picks.ask(Clear), list_, selectable).with_ends(NoEnds), place: NoPlace, opens: NoRow }
		Everything => {
			keys = keys_at(list_, [{ start: 0, count: length(list_) }]).first() ?? []
			ends = picks.ends_of()
			{ picks: done(picks.ask(Add(keys)), list_, selectable).with_ends(ends), place: NoPlace, opens: NoRow }
		}
		Only(place) => only(picks, place, where_, list_, selectable)
		Toggle(place) => toggled(picks, place, where_, list_, selectable)
		ToggleFocus => match focus_place(picks, where_, list_, selectable) {
			Ok(place) => toggled(picks, place, where_, list_, selectable)
			Err(_) => { picks, place: NoPlace, opens: NoRow }
		}
		ToggleAlone(place) => match row_at(place, picks, list_, selectable) {
			Ok({ key, serial, state: Selected }) => taken_out(picks, { key, serial, place }, where_, list_, selectable)
			_ => only(picks, place, where_, list_, selectable)
		}
		Extend(place) => match row_at(place, picks, list_, selectable) {
			Ok({ state: Heading, .. }) => { picks, place: NoPlace, opens: NoRow }
			Ok(_) => extended(picks, place, where_, list_, selectable)
			Err(_) => { picks, place: NoPlace, opens: NoRow }
		}
		Activate(At(place)) => match row_at(place, picks, list_, selectable) {
			Ok({ key, state, .. }) if state != Heading => { ..only(picks, place, where_, list_, selectable), opens: Row(key) }
			_ => { picks, place: NoPlace, opens: NoRow }
		}
		# The row at the focus, or else the last selected row that is shown.
		Activate(Focus) => {
			at_focus = match picks.ends_of() {
				Ends({ list: of, focus, .. }) if of == where_.list and picks.holds(rows_of(list_), focus.key) and place_of(list_, focus.key).is_ok() => Row(focus.key)
				_ => match last_block(picks, list_, selectable) {
					Ok({ last, .. }) => match row_at(last, picks, list_, selectable) {
						Ok({ key, .. }) => Row(key)
						Err(_) => NoRow
					}
					Err(_) => NoRow
				}
			}
			{ picks, place: NoPlace, opens: at_focus }
		}
		Step({ by, extend }) => {
			from = started(picks, extend, where_, list_, selectable)
			match stepped(from, by, picks, list_, selectable) {
				Err(_) => { picks, place: NoPlace, opens: NoRow }
				Ok(place) => if (extend) extended(picks, place, where_, list_, selectable) else only(picks, place, where_, list_, selectable)
			}
		}
	}
}

## The parts of a list, by its kind.
length : Gestures.Listing(k, v, s) -> U64
length = |list_| match list_ {
	Sorted(view, _) => view.len()
	Placed(view, _) => view.len()
}

keys_at : Gestures.Listing(k, v, s), List({ start : U64, count : U64 }) -> List(List(k))
keys_at = |list_, windows| match list_ {
	Sorted(view, _) => view.keys_at(windows).keys
	Placed(view, ordered) => view.keys_at(ordered, windows).keys
}

place_of : Gestures.Listing(k, v, s), k -> Try(U64, [Missing])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
place_of = |list_, key| match list_ {
	Sorted(view, table) => view.place_of(table, key)
	Placed(view, ordered) => view.place_of(ordered, key)
}

rows_of : Gestures.Listing(k, v, s) -> Table(k, v)
rows_of = |list_| match list_ {
	Sorted(_, table) => table
	Placed(_, ordered) => OrderedTableCore.rows_of(ordered)
}

## Whether a row is selected, isn't, or can't be.
State : [Selected, Free, Heading]

done : SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> SelectionCore.Picks(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
done = |picks, list_, selectable| picks.answer(rows_of(list_), selectable)

state_of : SelectionCore.Picks(k), Table(k, v), (k, v -> Bool), k -> { serial : U64, state : State }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
state_of = |picks, table, selectable, key| match TableCore.entry_get(table, key) {
	Ok({ row, serial }) => {
		state = if (picks.selected().contains(serial)) Selected else if (selectable(key, row)) Free else Heading
		{ serial, state }
	}
	Err(_) => crash "internal: Gestures: the view names a key without a row"
}

row_at : U64, SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> Try({ key : k, serial : U64, state : State }, [Missing])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
row_at = |place, picks, list_, selectable| match keys_at(list_, [{ start: place, count: 1 }]) {
	[[key]] => {
		{ serial, state } = state_of(picks, rows_of(list_), selectable, key)
		Ok({ key, serial, state })
	}
	_ => Err(Missing)
}

## A row joins the selection, or leaves it if it is there.
toggled : SelectionCore.Picks(k), U64, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
toggled = |picks, place, where_, list_, selectable| match row_at(place, picks, list_, selectable) {
	Ok({ key, serial, state: Selected }) => taken_out(picks, { key, serial, place }, where_, list_, selectable)
	Ok({ key, serial, state: Free }) => {
		after = done(picks.ask(Add([key])), list_, selectable)
		anchor = Anchor({ key, serial, place })
		{ picks: after.with_ends(Ends({ list: where_.list, order: where_.order, version: after.version_of(), anchor, focus: { key, serial, place, picked: True } })), place: At(place), opens: NoRow }
	}
	_ => { picks, place: NoPlace, opens: NoRow }
}

## Where the row is that the user went to last, selected or not, or else the
## last selected row that is shown.
focus_place : SelectionCore.Picks(k), { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Try(U64, [NoPlace])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
focus_place = |picks, where_, list_, selectable| {
	at_focus = match picks.ends_of() {
		Ends({ list: of, focus, .. }) if of == where_.list => match (TableCore.serial_of(rows_of(list_), focus.key), place_of(list_, focus.key)) {
			# A key that left and came back is another row.
			(Ok(serial), Ok(place)) if serial == focus.serial and (!focus.picked or picks.holds(rows_of(list_), focus.key)) => Ok(place)
			_ => Err(NoPlace)
		}
		_ => Err(NoPlace)
	}
	match at_focus {
		Ok(place) => Ok(place)
		Err(_) => last_block(picks, list_, selectable).map_ok(|{ last, .. }| last).map_err(|_| NoPlace)
	}
}

## A selected row leaves, and the next step starts at it.
taken_out : SelectionCore.Picks(k), { key : k, serial : U64, place : U64 }, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
taken_out = |picks, { key, serial, place }, { list, order }, list_, selectable| {
	after = done(picks.ask(Remove([key])), list_, selectable)
	focus = { key, serial, place, picked: False }
	{ picks: after.with_ends(Ends({ list, order, version: after.version_of(), anchor: NoAnchor, focus })), place: At(place), opens: NoRow }
}

only : SelectionCore.Picks(k), U64, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
only = |picks, place, { list, order }, list_, selectable| match row_at(place, picks, list_, selectable) {
	Ok({ state: Heading, .. }) | Err(_) => { picks, place: NoPlace, opens: NoRow }
	Ok({ key, serial, state }) => {
		alone = state == Selected and picks.selected().len() == 1
		after = if (alone) picks else done(picks.ask(Select([key])), list_, selectable)
		ends = Ends({ list, order, version: after.version_of(), anchor: Anchor({ key, serial, place }), focus: { key, serial, place, picked: True } })
		{ picks: after.with_ends(ends), place: At(place), opens: NoRow }
	}
}

## Rows of a list in turn from a place, a window at a time: each window is
## twice the one before, so a walk of n rows reads fewer than 2n + 32 keys.
first_look : U64
first_look = 16

last_look : U64
last_look = 4096

## The selected rows from `place` outward, up or down, as far as their block
## goes.
run_from : U64, [Up, Down], SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> { keys : List(k), last : U64 }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
run_from = |place, way, picks, list_, selectable| {
	table = rows_of(list_)
	total = length(list_)
	var $keys = []
	var $last = place
	var $at = place
	var $look = first_look
	var $goes = True
	while $goes and (way == Up or $at < total) {
		{ start, count } = window_of($at, way, $look, total)
		keys = keys_at(list_, [{ start, count }]).first() ?? []
		var $i = 0.U64
		while $goes and $i < keys.len() {
			index = if (way == Down) $i else keys.len() - 1 - $i
			key = keys.get(index) ?? crash "internal: Gestures.run_from: index"
			match state_of(picks, table, selectable, key).state {
				Selected => {
					$keys = $keys.append(key)
					$last = start + index
				}
				Heading => {}
				Free => {
					$goes = False
				}
			}
			$i = $i + 1
		}
		if way == Up and start == 0 {
			$goes = False
		}
		$at = if (way == Down) start + count else start - U64.min(1, start)
		$look = U64.min($look * 2, last_look)
	}
	{ keys: $keys, last: $last }
}

window_of : U64, [Up, Down], U64, U64 -> { start : U64, count : U64 }
window_of = |at, way, look, total| match way {
	Down => { start: at, count: U64.min(look, total - U64.min(at, total)) }
	Up => {
		end = U64.min(at + 1, total)
		start = end - U64.min(look, end)
		{ start, count: end - start }
	}
}

## Where the block that is last in the list starts and ends.
last_block : SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> Try({ first : U64, last : U64 }, [NothingShown])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
last_block = |picks, list_, selectable| {
	last = match picks.few_of() {
		Few(keys) => {
			table = rows_of(list_)
			var $most = Err(NothingShown)
			for key in keys {
				if picks.holds(table, key) {
					match (place_of(list_, key), $most) {
						(Ok(place), Ok(most)) if place <= most => {}
						(Ok(place), _) => {
							$most = Ok(place)
						}
						_ => {}
					}
				}
			}
			$most
		}
		Lots => {
			total = length(list_)
			if (total == 0) Err(NothingShown) else next_of(total - 1, Up, 1, [Selected], picks, list_, selectable).map_ok(|{ place, .. }| place).map_err(|_| NothingShown)
		}
	}
	match last {
		Err(_) => Err(NothingShown)
		Ok(place) => Ok({ first: run_from(place, Up, picks, list_, selectable).last, last: place })
	}
}

## The row that is `count`th from `place` on, itself included, among those in
## one of `wanted` states, or the last such row before the list ends.
next_of : U64, [Up, Down], U64, List(State), SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> Try({ place : U64, found : U64 }, [NoRow])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
next_of = |place, way, count, wanted, picks, list_, selectable| {
	table = rows_of(list_)
	total = length(list_)
	var $found = 0.U64
	var $place = place
	var $at = place
	var $look = first_look
	var $goes = count > 0 and total > 0
	while $goes and (way == Up or $at < total) {
		{ start, count: size } = window_of($at, way, $look, total)
		keys = keys_at(list_, [{ start, count: size }]).first() ?? []
		var $i = 0.U64
		while $goes and $i < keys.len() {
			index = if (way == Down) $i else keys.len() - 1 - $i
			key = keys.get(index) ?? crash "internal: Gestures.next_of: index"
			if wanted.contains(state_of(picks, table, selectable, key).state) {
				$found = $found + 1
				$place = start + index
				$goes = $found < count
			}
			$i = $i + 1
		}
		if way == Up and start == 0 {
			$goes = False
		}
		$at = if (way == Down) start + size else start - U64.min(1, start)
		$look = U64.min($look * 2, last_look)
	}
	if ($found == 0) Err(NoRow) else Ok({ place: $place, found: $found })
}

## Where a step starts: at a row, before the row at a place whose own row is
## gone, or at the end of the list that it goes away from.
Start : [Row(U64), Gap(U64), Edge]

started : SelectionCore.Picks(k), Bool, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Start
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
started = |picks, extend, { list, order }, list_, selectable| {
	block = |otherwise| match last_block(picks, list_, selectable) {
		Ok({ last, .. }) => Row(last)
		Err(_) => otherwise
	}
	match picks.ends_of() {
		Ends({ list: of, order: seen, focus, .. }) if of == list => {
			table = rows_of(list_)
			now = match TableCore.serial_of(table, focus.key) {
				Ok(serial) if serial == focus.serial => if (seen == order) Ok(focus.place) else place_of(list_, focus.key)
				_ => Err(Missing)
			}
			match now {
				Ok(place) => match state_of(picks, table, selectable, focus.key).state {
					Heading => Gap(place)
					_ if extend and seen != order => block(Row(place))
					Free if focus.picked => block(Edge)
					_ => Row(place)
				}
				Err(_) => if (extend) block(Gap(focus.place)) else Gap(focus.place)
			}
		}
		_ => block(Edge)
	}
}

## The place `by` rows on from `from`, or the nearest one that can be selected.
stepped : Start, I64, SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> Try(U64, [NoRow])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
stepped = |from, by, picks, list_, selectable| {
	total = length(list_)
	if total == 0 or by == 0 {
		return Err(NoRow)
	}
	way = if (by < 0) Up else Down
	count = by.abs_diff(0)
	back = if (way == Up) Down else Up
	walk = |place, onward, rows| next_of(place, onward, rows, [Selected, Free], picks, list_, selectable).map_ok(|{ place: at, .. }| at)
	# The first place that the step can reach, and the rows from there on.
	(first, ahead) = match (way, from) {
		(Down, Row(place)) => (place + 1, total - U64.min(place + 1, total))
		(Down, Gap(place)) => (place, total - U64.min(place, total))
		(Down, Edge) => (0, total)
		(Up, Row(place)) | (Up, Gap(place)) => (U64.min(place, total) - U64.min(1, U64.min(place, total)), U64.min(place, total))
		(Up, Edge) => (total - 1, total)
	}
	end = if (way == Down) total - 1 else 0
	reached = if (ahead == 0) Err(NoRow) else if (count >= ahead) walk(end, back, 1) else walk(first, way, count)
	match reached {
		Ok(place) => Ok(place)
		Err(_) => walk(end, back, 1)
	}
}

## The range from the anchor to `place`, in place of the blocks that hold
## either. The rows of the last range that stay in this one are not touched,
## if nothing else has changed the selection since.
extended : SelectionCore.Picks(k), U64, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
extended = |picks, place, { list, order }, list_, selectable| {
	(anchor_at, stands) = match picks.ends_of() {
		Ends({ list: of, order: seen, version, anchor: Anchor(anchor), focus }) if of == list and seen == order and picks.holds(rows_of(list_), anchor.key) =>
			(anchor.place, if (version == picks.version_of()) Between(U64.min(anchor.place, focus.place), U64.max(anchor.place, focus.place)) else Between(anchor.place, anchor.place))
		_ => match last_block(picks, list_, selectable) {
			Ok({ first, last }) => (first, Between(first, last))
			Err(_) => (place, None)
		}
	}
	low = U64.min(anchor_at, place)
	high = U64.max(anchor_at, place)
	# What to take out: the blocks around the old range and the new end, and
	# the part of the old range that the new one leaves.
	around = |at| {
		up = if (at == 0) [] else run_from(at - 1, Up, picks, list_, selectable).keys
		run_from(at, Down, picks, list_, selectable).keys.concat(up)
	}
	end_picked = row_at(place, picks, list_, selectable).map_ok(|{ state, .. }| state == Selected) ?? False
	(taken, new) = match stands {
		None => (if (end_picked) around(place) else [], [{ start: low, count: high - low + 1 }])
		Between(old_low, old_high) => {
			below = if (old_low == 0) [] else run_from(old_low - 1, Up, picks, list_, selectable).keys
			above = run_from(old_high + 1, Down, picks, list_, selectable).keys
			# Rows of that block towards the old range are in the new one.
			at_end = if (!end_picked) [] else if (place > old_high) run_from(place, Down, picks, list_, selectable).keys else if (place < old_low) run_from(place, Up, picks, list_, selectable).keys else []
			left = keys_at(
				list_,
				[
					{ start: old_low, count: U64.min(low, old_high + 1) - U64.min(old_low, U64.min(low, old_high + 1)) },
					{ start: U64.max(high + 1, old_low), count: old_high + 1 - U64.min(U64.max(high + 1, old_low), old_high + 1) },
				],
			).join()
			(
				below.concat(above).concat(at_end).concat(left),
				[
					{ start: low, count: U64.min(old_low, high + 1) - U64.min(low, U64.min(old_low, high + 1)) },
					{ start: U64.max(old_high + 1, low), count: high + 1 - U64.min(U64.max(old_high + 1, low), high + 1) },
				],
			)
		}
	}
	added = keys_at(list_, new).join()
	asked = if (taken.is_empty()) picks else picks.ask(Remove(taken))
	after = if (taken.is_empty() and added.is_empty()) picks else done(asked.ask(Add(added)), list_, selectable)
	named = |at| match row_at(at, picks, list_, selectable) {
		Ok({ key, serial, .. }) => { key, serial, place: at }
		Err(_) => crash "internal: Gestures.extended: an end of the range has no row"
	}
	{ key, serial, .. } = named(place)
	ends = Ends({ list, order, version: after.version_of(), anchor: Anchor(named(anchor_at)), focus: { key, serial, place, picked: True } })
	{ picks: after.with_ends(ends), place: At(place), opens: NoRow }
}

expect [Only(0), Toggle(0), ToggleAlone(0), Extend(0), Activate(At(0))].all(|gesture| Gestures.fits(gesture, { saw: 2, now: 2 }) and !Gestures.fits(gesture, { saw: 1, now: 2 }))
expect [Everything, Nothing, Step({ by: 1, extend: False }), Activate(Focus)].all(|gesture| Gestures.fits(gesture, { saw: 1, now: 2 }))

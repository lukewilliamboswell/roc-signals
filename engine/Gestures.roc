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
## TODO compiler: a function given to `fold` or `map_ok` may reach the table
## through a local function, copying its rows under Boxy; restore those calls
## once it copies no rows (design.md, compiler limitations; related open issue
## roc-lang/roc#14072).
Gestures := [].{

	## What a list sends. The places are of the order it saw. `by` counts the
	## rows that can be selected, up if it is negative. A drag goes from the row
	## that the user pressed to the one at the release. `Menu` asks for the menu
	## of the row at a place. `Show` asks where the row is that `Activate(Focus)`
	## opens. `Lift` begins to drag rows, and `Drop` lets them go
	## above a place.
	Gesture : [Only(U64), Toggle(U64), ToggleAlone(U64), ToggleFocus, Extend(U64), Drag({ from : U64, to : U64 }), Everything, Nothing, Step({ by : I64, extend : Bool }), Activate([Focus, At(U64)]), Show, Menu(U64), Lift(U64), Drop([At(U64), End])]

	## A list on the page: a view of a table, sorted by the rows' values or in
	## the table's own order. `s` is what the first sorts by.
	Listing(k, v, s) : [Sorted(View(k, v, s), Table(k, v)), Placed(OrderedView(k, v), OrderedTable(k, v))]

	## Whether a gesture means the same in the order `now` as in the order
	## `saw`, which the list had when the user made it: one that names a place
	## does only in the same order.
	fits : Gesture, { saw : U64, now : U64 } -> Bool
	fits = |gesture, { saw, now }| match gesture {
		Only(_) | Toggle(_) | ToggleAlone(_) | Extend(_) | Drag(_) | Activate(At(_)) | Menu(_) | Lift(_) | Drop(At(_)) => saw == now
		Everything | Nothing | Step(_) | ToggleFocus | Activate(Focus) | Show | Drop(End) => True
	}

	## What a gesture did: the selection, the place of the focus if the
	## gesture set one, and the row that it opens, the rows that its menu is
	## for, or the rows that were dropped and where.
	Done(k) : { picks : SelectionCore.Picks(k), place : [At(U64), NoPlace], opens : [Row(k), MenuOf(List(k)), Dropped({ keys : List(k), place : [First, Last, Before(k), After(k)] }), NoRow] }

	## The selection after `gesture`, and the rest that it did. `list` names
	## the view's site, `order` its order, and `saw` the order that the user
	## saw. A gesture that names a place in another order means no row.
	apply : SelectionCore.Picks(k), Gesture, { list : List(U32), order : U64, saw : U64 }, Listing(k, v, s), (k, v -> Bool) -> Try(Gestures.Done(k), [OldOrder])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
	apply = |picks, gesture, { list, order, saw }, list_, selectable| if (Gestures.fits(gesture, { saw, now: order })) Ok(applied(picks, gesture, { list, order }, list_, selectable)) else Err(OldOrder)
}

applied : SelectionCore.Picks(k), Gestures.Gesture, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
applied = |picks, gesture, where_, list_, selectable| match gesture {
	Nothing => {
		after = if (picks.selected().len() == 0) picks else done(picks.ask(Clear), list_, selectable)
		{ picks: after.with_ends(NoEnds), place: NoPlace, opens: NoRow }
	}
	Everything => {
		table = rows_of(list_)
		shown = length(list_)
		# A pass over the table costs less than to look up a quarter of its rows.
		after = if shown * 4 < table.len() {
			keys = keys_at(list_, [{ start: 0, count: shown }]).first() ?? []
			done(picks.ask(Select(keys)), list_, selectable)
		} else {
			picks.only_kept(table, { keep: keep_of(list_), selectable })
		}
		kept = if (after.selected().is_same(picks.selected())) picks else after
		# A Shift-click still starts where it did, and a step moves the end.
		ends = match picks.ends_of() {
			Ends({ list: of, order: seen, version, clear, anchor, focus }) if of == where_.list => Ends({ list: of, order: seen, version, clear, anchor, focus: { ..focus, was: Beside(Last) } })
			_ => NoEnds
		}
		{ picks: kept.with_ends(ends), place: NoPlace, opens: NoRow }
	}
	Only(place) => only(picks, place, where_, list_, selectable)
	Toggle(place) => toggled(picks, place, where_, list_, selectable)
	ToggleFocus => match focus_place(picks, where_, list_, selectable) {
		Ok(place) => match row_at(place, picks, list_, selectable) {
			Ok({ key, state: Selected }) => taken_out(picks, { key, place }, Out, where_, list_, selectable)
			_ => begun(picks, place, where_, list_, selectable)
		}
		Err(_) => { picks, place: NoPlace, opens: NoRow }
	}
	ToggleAlone(place) => match row_at(place, picks, list_, selectable) {
		Ok({ state: Selected, .. }) => toggled(picks, place, where_, list_, selectable)
		_ => only(picks, place, where_, list_, selectable)
	}
	Extend(place) => match row_at(place, picks, list_, selectable) {
		Ok({ state: Heading, .. }) => { picks, place: NoPlace, opens: NoRow }
		Ok(_) => clicked(picks, place, where_, list_, selectable)
		Err(_) => { picks, place: NoPlace, opens: NoRow }
	}
	Drag({ from, to }) => dragged(picks, { from, to }, where_, list_, selectable)
	Activate(At(place)) => match row_at(place, picks, list_, selectable) {
		Ok({ key, state, .. }) if state != Heading => { ..only(picks, place, where_, list_, selectable), opens: Row(key) }
		_ => { picks, place: NoPlace, opens: NoRow }
	}
	# The row at the focus, or else the last selected row that is shown.
	Activate(Focus) => match opened_place(picks, where_, list_, selectable) {
		At(place) => match row_at(place, picks, list_, selectable) {
			Ok({ key, .. }) => { picks, place: NoPlace, opens: Row(key) }
			Err(_) => { picks, place: NoPlace, opens: NoRow }
		}
		NoPlace => { picks, place: NoPlace, opens: NoRow }
	}
	Show => { picks, place: opened_place(picks, where_, list_, selectable), opens: NoRow }
	Menu(place) => {
		opens = match rows_at(place, picks, list_, selectable) {
			[] => NoRow
			keys => MenuOf(keys)
		}
		{ picks, place: NoPlace, opens }
	}
	Lift(place) => {
		lifted = match rows_at(place, picks, list_, selectable) {
			[] => NoRows
			keys => Lifted({ list: where_.list, keys })
		}
		{ picks: picks.with_lifted(lifted), place: NoPlace, opens: NoRow }
	}
	Drop(gap) => {
		opens = match picks.lifted_of() {
			Lifted({ list, keys }) => dropped(keys, gap, if (list == where_.list) Same else Other, list_)
			NoRows => NoRow
		}
		{ picks: picks.with_lifted(NoRows), place: NoPlace, opens }
	}
	Step({ by: 0, .. }) => { picks, place: NoPlace, opens: NoRow }
	Step({ by, extend: True }) => grown(picks, by, where_, list_, selectable)
	Step({ by, extend: False }) => match stepped(started(picks, where_, list_, selectable), by, picks, list_, selectable) {
		Err(_) => { picks, place: NoPlace, opens: NoRow }
		Ok(place) => only(picks, place, where_, list_, selectable)
	}
}

## Where the row is that Return opens.
opened_place : SelectionCore.Picks(k), { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> [At(U64), NoPlace]
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
opened_place = |picks, where_, list_, selectable| {
	at_focus = match picks.ends_of() {
		Ends({ list: of, focus, .. }) if of == where_.list and picks.holds(rows_of(list_), focus.key) => place_of(list_, focus.key).map_err(|_| None)
		_ => Err(None)
	}
	match at_focus {
		Ok(place) => At(place)
		Err(_) => match block_at(Last, picks, list_, selectable) {
			Ok({ last, .. }) => At(last)
			Err(_) => NoPlace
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

## Which rows of the table the list shows.
keep_of : Gestures.Listing(k, v, s) -> (k, v -> Bool)
keep_of = |list_| match list_ {
	Sorted(view, _) => view.keep_of()
	Placed(view, _) => view.keep_of()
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

state_of : SelectionCore.Picks(k), Table(k, v), (k, v -> Bool), k -> State
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
state_of = |picks, table, selectable, key| match TableCore.entry_get(table, key) {
	Ok({ row, serial }) => if (picks.selected().contains(serial)) Selected else if (selectable(key, row)) Free else Heading
	Err(_) => crash "internal: Gestures: the view names a key without a row"
}

row_at : U64, SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> Try({ key : k, state : State }, [Missing])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
row_at = |place, picks, list_, selectable| match keys_at(list_, [{ start: place, count: 1 }]) {
	[[key]] => Ok({ key, state: state_of(picks, rows_of(list_), selectable, key) })
	_ => Err(Missing)
}

## A row joins the selection, or leaves it if it is there.
toggled : SelectionCore.Picks(k), U64, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
toggled = |picks, place, where_, list_, selectable| match row_at(place, picks, list_, selectable) {
	Ok({ key, state: Selected }) => {
		# A range that went up goes on at the first block while it keeps the row
		# at its top, and any other at the last.
		block = match picks.ends_of() {
			Ends({ list: of, focus: { was: Beside(way), .. }, .. }) if of == where_.list => way
			Ends({ list: of, anchor: Anchor(anchor), focus, .. }) if of == where_.list and focus.place < anchor.place and focus.key != key => First
			_ => Last
		}
		taken_out(picks, { key, place }, Beside(block), where_, list_, selectable)
	}
	_ => begun(picks, place, where_, list_, selectable)
}

## A range starts at a row, beside the rows that are selected already.
begun : SelectionCore.Picks(k), U64, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
begun = |picks, place, { list, order }, list_, selectable| match row_at(place, picks, list_, selectable) {
	Ok({ key, state }) if state != Heading => {
		after = if (state == Selected) picks else done(picks.ask(Add([key])), list_, selectable)
		# The rows beside it can be selected already.
		clear = { from: place, to: place, table: TableCore.version(rows_of(list_)) }
		{ picks: after.with_ends(Ends({ list, order, version: after.version_of(), clear, anchor: Anchor({ key, place }), focus: { key, place, was: At } })), place: At(place), opens: NoRow }
	}
	_ => { picks, place: NoPlace, opens: NoRow }
}

## Where the row is that the user went to last, selected or not, or else the
## last selected row that is shown.
focus_place : SelectionCore.Picks(k), { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Try(U64, [NoPlace])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
focus_place = |picks, where_, list_, selectable| {
	at_focus = match picks.ends_of() {
		Ends({ list: of, focus, .. }) if of == where_.list => match place_of(list_, focus.key) {
			Ok(place) if focus.was != At or picks.holds(rows_of(list_), focus.key) => Ok(place)
			_ => Err(NoPlace)
		}
		_ => Err(NoPlace)
	}
	match at_focus {
		Ok(place) => Ok(place)
		Err(_) => block_at(Last, picks, list_, selectable).map_ok(|{ last, .. }| last).map_err(|_| NoPlace)
	}
}

## A selected row leaves.
taken_out : SelectionCore.Picks(k), { key : k, place : U64 }, [Out, Beside([First, Last])], { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
taken_out = |picks, { key, place }, was, { list, order }, list_, selectable| {
	after = done(picks.ask(Remove([key])), list_, selectable)
	focus = {
		key,
		place,
		was: match was {
			Out => Out
			Beside(way) => Beside(way)
		},
	}
	clear = { from: place, to: place, table: TableCore.version(rows_of(list_)) }
	{ picks: after.with_ends(Ends({ list, order, version: after.version_of(), clear, anchor: NoAnchor, focus })), place: At(place), opens: NoRow }
}

only : SelectionCore.Picks(k), U64, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
only = |picks, place, { list, order }, list_, selectable| match row_at(place, picks, list_, selectable) {
	Ok({ state: Heading, .. }) | Err(_) => { picks, place: NoPlace, opens: NoRow }
	Ok({ key, state }) => {
		already_alone = state == Selected and picks.selected().len() == 1
		after = if (already_alone) picks else done(picks.ask(Select([key])), list_, selectable)
		clear = { from: 0, to: length(list_), table: TableCore.version(rows_of(list_)) }
		ends = Ends({ list, order, version: after.version_of(), clear, anchor: Anchor({ key, place }), focus: { key, place, was: At } })
		{ picks: after.with_ends(ends), place: At(place), opens: NoRow }
	}
}

## The rows between two places that can be selected, and no others. The range
## starts at the one nearest to `from` and ends at the one nearest to `to`.
dragged : SelectionCore.Picks(k), { from : U64, to : U64 }, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
dragged = |picks, { from, to }, { list, order }, list_, selectable| {
	total = length(list_)
	start = U64.min(from, to)
	keys = if (start >= total) [] else keys_at(list_, [{ start, count: U64.min(U64.max(from, to), total - 1) - start + 1 }]).first() ?? []
	table = rows_of(list_)
	# A loop, because a function that reaches the table copies its rows.
	refused = |index| match keys.get(index) {
		Ok(key) => state_of(picks, table, selectable, key) == Heading
		Err(_) => False
	}
	var $first = 0.U64
	while refused($first) {
		$first = $first + 1
	}
	if $first >= keys.len() {
		return { picks, place: NoPlace, opens: NoRow }
	}
	var $last = keys.len() - 1
	while refused($last) {
		$last = $last - 1
	}
	before = picks.selected().len()
	after = done(picks.ask(Select(keys)), list_, selectable)
	# The same rows are selected if there are as many, and none is new.
	same = after.selected().len() == before and done(picks.ask(Add(keys)), list_, selectable).selected().len() == before
	next = if (same) picks else after
	end_at = |index| { key: keys.get(index) ?? crash "internal: Gestures.dragged: index", place: start + index }
	(anchor, focus) = if (from <= to) (end_at($first), end_at($last)) else (end_at($last), end_at($first))
	clear = { from: 0, to: total, table: TableCore.version(table) }
	ends = Ends({ list, order, version: next.version_of(), clear, anchor: Anchor(anchor), focus: { key: focus.key, place: focus.place, was: At } })
	{ picks: next.with_ends(ends), place: At(focus.place), opens: NoRow }
}

## Rows of a list in turn from a place, a window at a time: each window is
## twice the one before, so a walk of n rows reads fewer than 2n + 32 keys.
first_look : U64
first_look = 16

last_look : U64
last_look = 4096

## The selected rows from `place` outward, up or down, as far as their block
## goes: their keys, the place of the last one, and the place of the row that
## ends the block, or of the end of the list.
run_from : U64, [Up, Down], SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> { keys : List(k), last : U64, end : U64 }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
run_from = |place, way, picks, list_, selectable| {
	table = rows_of(list_)
	total = length(list_)
	var $keys = []
	var $last = place
	var $end = if (way == Down) total else 0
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
			match state_of(picks, table, selectable, key) {
				Selected => {
					$keys = $keys.append(key)
					$last = start + index
				}
				Heading => {}
				Free => {
					$end = start + index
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
	{ keys: $keys, last: $last, end: $end }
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

## The places of the selected rows, while they are few.
places_of : SelectionCore.Picks(k), Gestures.Listing(k, v, s) -> [Places(List(U64)), Lots]
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
places_of = |picks, list_| match picks.few_of() {
	Few(keys) => {
		table = rows_of(list_)
		var $places = []
		for key in keys {
			if picks.holds(table, key) {
				match place_of(list_, key) {
					Ok(place) => {
						$places = $places.append(place)
					}
					Err(_) => {}
				}
			}
		}
		Places($places)
	}
	Lots => Lots
}

## The keys of the selected rows that the list shows, in its order: a lookup
## for each of a few, or else one pass over the list.
chosen_keys : SelectionCore.Picks(k), Gestures.Listing(k, v, s) -> List(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
chosen_keys = |picks, list_| match places_of(picks, list_) {
	Places(places) => {
		var $before = Err(None)
		var $windows = List.with_capacity(places.len())
		for place in places.sort_with(|a, b| a.order_relative_to(b)) {
			# A key can stand there twice.
			if $before != Ok(place) {
				$windows = $windows.append({ start: place, count: 1 })
				$before = Ok(place)
			}
		}
		keys_at(list_, $windows).join()
	}
	Lots => {
		table = rows_of(list_)
		var $keys = []
		for key in keys_at(list_, [{ start: 0, count: length(list_) }]).first() ?? [] {
			if picks.holds(table, key) {
				$keys = $keys.append(key)
			}
		}
		$keys
	}
}

## The keys that a gesture on the row at a place is for: those of the selected
## rows that the list shows if the row is one of them, and otherwise that row
## alone. None if the row can't be selected.
rows_at : U64, SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> List(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
rows_at = |place, picks, list_, selectable| match row_at(place, picks, list_, selectable) {
	Ok({ state: Selected, .. }) => chosen_keys(picks, list_)
	Ok({ key, state: Free }) => [key]
	_ => []
}

## Where the lifted rows go that are still in the table: before the next row
## from the gap down that isn't one of them, or last. Nothing is dropped if
## they are there already, in the list that they came from. Costs the lifted
## rows plus the chunk-size walk to `gap` (`keys_at`).
dropped : List(k), [At(U64), End], [Same, Other], Gestures.Listing(k, v, s) -> [Row(k), MenuOf(List(k)), Dropped({ keys : List(k), place : [First, Last, Before(k), After(k)] }), NoRow]
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
dropped = |lifted, gap, from, list_| {
	table = rows_of(list_)
	var $keys = List.with_capacity(lifted.len())
	for key in lifted {
		if table.contains(key) {
			$keys = $keys.append(key)
		}
	}
	keys = $keys
	{ place, at } = next_staying(gap, Set.from_list(keys), list_)
	if (keys.is_empty() or (from == Same and ends_at(at, keys, list_))) NoRow else Dropped({ keys, place })
}

## The first row from the gap down that isn't one of `lifted`, with its place.
next_staying : [At(U64), End], Set(k), Gestures.Listing(k, v, s) -> { place : [First, Last, Before(k), After(k)], at : U64 }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
next_staying = |gap, lifted, list_| {
	total = length(list_)
	var $at = match gap {
		At(place) => U64.min(place, total)
		End => total
	}
	var $place = Last
	var $look = first_look
	while $place == Last and $at < total {
		for key in keys_at(list_, [{ start: $at, count: U64.min($look, total - $at) }]).first() ?? [] {
			if $place == Last {
				if lifted.contains(key) {
					$at = $at + 1
				} else {
					$place = Before(key)
				}
			}
		}
		$look = U64.min($look * 2, last_look)
	}
	{ place: $place, at: $at }
}

## Whether the list shows these rows next to each other, in this order, with
## the last of them just above a place.
ends_at : U64, List(k), Gestures.Listing(k, v, s) -> Bool
	where [k.is_eq : k, k -> Bool]
ends_at = |at, keys, list_| {
	count = keys.len()
	count <= at and (keys_at(list_, [{ start: at - count, count }]).first() ?? []) == keys
}

## Where the first or the last block of selected rows starts and ends.
block_at : [First, Last], SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> Try({ first : U64, last : U64 }, [NothingShown])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
block_at = |which, picks, list_, selectable| {
	edge = match places_of(picks, list_) {
		Places([]) => Err(NothingShown)
		Places([one, .. as more]) => Ok(more.fold(one, if (which == First) U64.min else U64.max))
		Lots => {
			total = length(list_)
			(start, way) = if (which == First) (0, Down) else (total - U64.min(1, total), Up)
			next_of(start, way, 1, [Selected], picks, list_, selectable).map_ok(|{ place, .. }| place).map_err(|_| NothingShown)
		}
	}
	match edge {
		Ok(place) => {
			far = run_from(place, if (which == First) Down else Up, picks, list_, selectable).last
			Ok(if (which == First) { first: place, last: far } else { first: far, last: place })
		}
		Err(_) => Err(NothingShown)
	}
}

## The selected row that is nearest below a place, or else nearest above it.
nearest : U64, SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> Try(U64, [NothingShown])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
nearest = |place, picks, list_, selectable| match places_of(picks, list_) {
	Places(places) => match places.keep_if(|at| at > place) {
		[one, .. as more] => Ok(more.fold(one, U64.min))
		[] => match places {
			[one, .. as more] => Ok(more.fold(one, U64.max))
			[] => Err(NothingShown)
		}
	}
	Lots => {
		from = |at, way| next_of(at, way, 1, [Selected], picks, list_, selectable).map_ok(|found| found.place).map_err(|_| NothingShown)
		match from(place + 1, Down) {
			Ok(at) => Ok(at)
			Err(_) => from(place, Up)
		}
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
			if wanted.contains(state_of(picks, table, selectable, key)) {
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

started : SelectionCore.Picks(k), { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Start
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
started = |picks, { list, order }, list_, selectable| {
	block = |which| match block_at(which, picks, list_, selectable) {
		Ok({ first, last }) => Row(if (which == First) first else last)
		Err(_) => Edge
	}
	match picks.ends_of() {
		Ends({ list: of, focus: { was: Beside(which), .. }, .. }) if of == list => block(which)
		Ends({ list: of, order: seen, focus, .. }) if of == list => match (if (seen == order) Ok(focus.place) else place_of(list_, focus.key)) {
			Ok(place) => match state_of(picks, rows_of(list_), selectable, focus.key) {
				Heading => Gap(place)
				Free if focus.was == At => block(Last)
				_ => Row(place)
			}
			Err(_) => Gap(focus.place)
		}
		_ => block(Last)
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

## A range of selected rows, and how far around it no other row is selected.
Span : { anchor : U64, focus : U64, clear : { from : U64, to : U64 } }

alone : U64 -> Span
alone = |place| { anchor: place, focus: place, clear: { from: place, to: place } }

## A Shift-click makes a range from the anchor to `place`. Without one it starts
## at the selected row nearest to the row just taken out, or at the last one, or
## at the first row if none is selected.
clicked : SelectionCore.Picks(k), U64, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
clicked = |picks, place, where_, list_, selectable| {
	last = || block_at(Last, picks, list_, selectable).map_ok(|block| alone(block.last))
	range = match picks.ends_of() {
		Ends({ list: of, order: seen, focus, anchor, .. }) if of == where_.list => {
			now = |{ key, place: was_at }| if (seen == where_.order) Ok(was_at) else place_of(list_, key)
			selected = |{ key, place: was_at }| if (picks.holds(rows_of(list_), key)) now({ key, place: was_at }) else Err(Missing)
			match anchor {
				NoAnchor => nearest(now({ key: focus.key, place: focus.place }) ?? focus.place, picks, list_, selectable).map_ok(alone)
				Anchor(held) => match (selected(held), selected({ key: focus.key, place: focus.place })) {
					(Ok(at), _) => Ok(if (focus.was == At and seen == where_.order) (standing(picks, list_) ?? alone(at)) else alone(at))
					# The anchor's row left, and the range that it began is still there.
					(Err(_), Ok(at)) => Ok(alone(run_from(at, if (held.place < focus.place) Up else Down, picks, list_, selectable).last))
					_ => match beside(held.place, now(held), Down, picks, list_, selectable) {
						Ok(at) => Ok(alone(at))
						Err(_) => last()
					}
				}
			}
		}
		_ => last()
	}
	match range {
		Ok(from) => extended(picks, from, place, where_, list_, selectable)
		Err(_) => match next_of(0, Down, 1, [Free], picks, list_, selectable) {
			Ok({ place: first, .. }) => extended(begun(picks, first, where_, list_, selectable).picks, alone(first), place, where_, list_, selectable)
			Err(_) => { picks, place: NoPlace, opens: NoRow }
		}
	}
}

## A selected row right beside the place of a row that left or can't be selected
## any more, first looked for in the direction `first`. `now` is where the row
## is, if it is still there.
beside : U64, Try(U64, [Missing]), [Up, Down], SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> Try(U64, [NoRow])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
beside = |was_at, now, first, picks, list_, selectable| {
	at = now ?? was_at
	look = |way| {
		start = if (way == Down) (if (now.is_ok()) at + 1 else at) else at - U64.min(1, at)
		if way == Up and at == 0 {
			Err(NoRow)
		} else match next_of(start, way, 1, [Selected, Free], picks, list_, selectable) {
			Ok({ place, .. }) if row_at(place, picks, list_, selectable).map_ok(|{ state, .. }| state) == Ok(Selected) => Ok(place)
			_ => Err(NoRow)
		}
	}
	match look(first) {
		Ok(place) => Ok(place)
		Err(_) => look(if (first == Up) Down else Up)
	}
}

## The range that the last gesture left, if nothing else has changed the
## selection since.
standing : SelectionCore.Picks(k), Gestures.Listing(k, v, s) -> Try(Span, [Changed])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
standing = |picks, list_| match picks.ends_of() {
	Ends({ version, clear, anchor: Anchor(anchor), focus, .. }) if version == picks.version_of() => {
		own = { from: U64.min(anchor.place, focus.place), to: U64.max(anchor.place, focus.place) }
		Ok({ anchor: anchor.place, focus: focus.place, clear: if (clear.table == TableCore.version(rows_of(list_))) { from: clear.from, to: clear.to } else own })
	}
	_ => Err(Changed)
}

## A step that extends moves one edge of a block of selected rows. No other row
## leaves the selection: a block that the range meets joins it. The anchor and
## the focus go with their rows. When one of the two rows has left, the range
## ends at the edge of the block that the other is in.
grown : SelectionCore.Picks(k), I64, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
grown = |picks, by, where_, list_, selectable| match picks.ends_of() {
	Ends({ list: of, order: seen, focus, anchor, .. }) if of == where_.list => {
		now = if (seen == where_.order) Ok(focus.place) else place_of(list_, focus.key)
		here = now ?? focus.place
		state = if (now.is_ok()) state_of(picks, rows_of(list_), selectable, focus.key) else Heading
		(from, up) = match anchor {
			Anchor(held) => (
				if (!picks.holds(rows_of(list_), held.key)) Err(Missing) else if (seen == where_.order) Ok(held.place) else place_of(list_, held.key),
				focus.place < held.place,
			)
			NoAnchor => (Err(Missing), Bool.False)
		}
		match (focus.was, state) {
			(Beside(which), _) => grown_block(which, Edge, by, picks, where_, list_, selectable)
			(_, Selected) => {
				range = match from {
					Ok(at) => {
						last = if (seen == where_.order) standing(picks, list_) else Err(Changed)
						last ?? { anchor: at, focus: here, clear: between(at, here) }
					}
					Err(_) => alone(here)
				}
				grown_range(range, by, picks, where_, list_, selectable)
			}
			(Out, Free) => grown_apart(Row(here), here, by, picks, where_, list_, selectable)
			(Out, Heading) => grown_apart(Gap(here), here, by, picks, where_, list_, selectable)
			# The app took the row out.
			(At, Free) => grown_block(Last, Edge, by, picks, where_, list_, selectable)
			(At, Heading) => match resumed(here, now, from, up, picks, list_, selectable) {
				Ok(at) => {
					start = from ?? at
					grown_range({ anchor: start, focus: at, clear: between(start, at) }, by, picks, where_, list_, selectable)
				}
				Err(_) => grown_block(Last, Gap(here), by, picks, where_, list_, selectable)
			}
		}
	}
	_ => grown_block(Last, Edge, by, picks, where_, list_, selectable)
}

between : U64, U64 -> { from : U64, to : U64 }
between = |a, b| { from: U64.min(a, b), to: U64.max(a, b) }

## Where a range goes on whose focus row left or can't be selected any more. A
## row that is still there tells where the user is. One that left had a place
## among rows that can have moved since, so the anchor's block tells more.
resumed : U64, Try(U64, [Missing]), Try(U64, [Missing]), Bool, SelectionCore.Picks(k), Gestures.Listing(k, v, s), (k, v -> Bool) -> Try(U64, [NoRow])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
resumed = |here, now, from, up, picks, list_, selectable| {
	near = beside(here, now, if (up) Down else Up, picks, list_, selectable)
	edge = match from {
		Ok(at) => Ok(run_from(at, if (up) Up else Down, picks, list_, selectable).last)
		Err(_) => Err(NoRow)
	}
	(first, second) = if (now.is_ok()) (near, edge) else (edge, near)
	if (first.is_ok()) first else second
}

## Move an edge of the first or the last block. Without one, a range starts a
## step from `otherwise`.
grown_block : [First, Last], Start, I64, SelectionCore.Picks(k), { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
grown_block = |which, otherwise, by, picks, where_, list_, selectable| match block_at(which, picks, list_, selectable) {
	Ok({ first, last }) => {
		(anchor, focus) = if (which == First) (last, first) else (first, last)
		moved({ anchor, focus, clear: { from: first, to: last } }, focus, by, picks, where_, list_, selectable)
	}
	Err(_) => match stepped(otherwise, by, picks, list_, selectable) {
		Ok(place) => begun(picks, place, where_, list_, selectable)
		Err(_) => { picks, place: NoPlace, opens: NoRow }
	}
}

## Move the edge of the block around a range at which its focus is.
grown_range : Span, I64, SelectionCore.Picks(k), { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
grown_range = |range, by, picks, where_, list_, selectable| {
	low = U64.min(range.anchor, range.focus)
	high = U64.max(range.anchor, range.focus)
	first = if (low == 0 or range.clear.from < low) low else run_from(low, Up, picks, list_, selectable).last
	last = if (range.clear.to > high) high else run_from(high, Down, picks, list_, selectable).last
	# One row at an edge of its block moves that edge.
	down = if low < high {
		range.anchor < range.focus
	} else match (first < low, last > high) {
		(True, False) => Bool.True
		(False, True) => Bool.False
		_ => by > 0
	}
	clear = if (first == low and last == high) range.clear else { from: first, to: last }
	(anchor, focus) = if (down) (first, last) else (last, first)
	moved({ anchor, focus, clear }, focus, by, picks, where_, list_, selectable)
}

## A row that was taken out at `at` stays out, and a range starts at the next
## one.
grown_apart : Start, U64, I64, SelectionCore.Picks(k), { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
grown_apart = |start, at, by, picks, where_, list_, selectable| {
	way = if (by < 0) Up else Down
	match stepped(start, if (way == Up) -1 else 1, picks, list_, selectable) {
		Ok(next) if (if (way == Up) next < at else (next > at or (next == at and start == Gap(at)))) => {
			joined = begun(picks, next, where_, list_, selectable).picks
			end = run_from(next, way, joined, list_, selectable).last
			# With the row gone, a block on its other side is this one too.
			begins = run_from(next, if (way == Up) Down else Up, joined, list_, selectable).last
			# A row that was selected already isn't what the user asked for.
			was_there = row_at(next, picks, list_, selectable).map_ok(|{ state, .. }| state) == Ok(Selected)
			reached = stepped(if (was_there) Row(end) else start, by, picks, list_, selectable) ?? end
			# The range can hold more than the step asks for.
			place = if (way == Up) U64.min(reached, end) else U64.max(reached, end)
			moved_to({ anchor: begins, focus: end, clear: between(begins, end) }, place, Bool.False, by, joined, where_, list_, selectable)
		}
		_ => { picks, place: NoPlace, opens: NoRow }
	}
}

## Move the focus of a range `by` rows, counted from `start`. A step past the
## anchor keeps the rows it goes over, so the other end becomes the anchor.
moved : Span, U64, I64, SelectionCore.Picks(k), { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
moved = |range, start, by, picks, where_, list_, selectable| match stepped(Row(start), by, picks, list_, selectable) {
	Err(_) => { picks, place: NoPlace, opens: NoRow }
	Ok(place) => {
		# At the end of the list a step can come out at the anchor and ask for more.
		one_less = if (by < 0) by + 1 else by - 1
		more = place == range.anchor and range.focus != range.anchor and one_less != 0 and stepped(Row(start), one_less, picks, list_, selectable) == Ok(place)
		moved_to(range, place, more, by, picks, where_, list_, selectable)
	}
}

## Move the focus of a range to the place that a step `by` rows reached.
moved_to : Span, U64, Bool, I64, SelectionCore.Picks(k), { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
moved_to = |{ anchor, focus, clear }, reached, more, by, picks, where_, list_, selectable| {
	way = if (by < 0) Up else Down
	state_at = |at| row_at(at, picks, list_, selectable).map_ok(|{ state, .. }| state)
	passes = more or (focus > anchor and reached < anchor) or (focus < anchor and reached > anchor)
	range = if (passes) { anchor: focus, focus: anchor, clear } else { anchor, focus, clear }
	outside = reached < U64.min(anchor, focus) or reached > U64.max(anchor, focus)
	end = match state_at(reached) {
		# A block that the range meets joins it.
		Ok(Selected) if outside => run_from(reached, way, picks, list_, selectable).last
		# A range that gets smaller goes past a row that arrived in it.
		Ok(Free) if !outside => next_of(reached, way, 1, [Selected], picks, list_, selectable).map_ok(|{ place, .. }| place) ?? anchor
		_ => reached
	}
	extended(picks, range, end, where_, list_, selectable)
}

## A range from its anchor to `place`, in place of the blocks that hold
## either. The rows of the last range that stay in this one are not touched.
extended : SelectionCore.Picks(k), Span, U64, { list : List(U32), order : U64 }, Gestures.Listing(k, v, s), (k, v -> Bool) -> Gestures.Done(k)
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
extended = |picks, { anchor: anchor_at, focus: was_at, clear }, place, { list, order }, list_, selectable| {
	table = rows_of(list_)
	stamp = TableCore.version(table)
	low = U64.min(anchor_at, place)
	high = U64.max(anchor_at, place)
	outward = |at, way| run_from(at, way, picks, list_, selectable)
	# What to take out: the rest of the blocks that hold an end of the old
	# range or the new end, and the part of the old range that the new one
	# leaves.
	old_low = U64.min(anchor_at, was_at)
	old_high = U64.max(anchor_at, was_at)
	below = if (clear.from < old_low or old_low == 0) { keys: [], end: clear.from } else {
		{ keys, end, .. } = outward(old_low - 1, Up)
		{ keys, end }
	}
	above = if (clear.to > old_high) { keys: [], end: clear.to } else {
		{ keys, end, .. } = outward(old_high + 1, Down)
		{ keys, end }
	}
	# Rows of that block towards the old range are in the new one.
	picked = (place < old_low or place > old_high) and row_at(place, picks, list_, selectable).map_ok(|{ state, .. }| state) == Ok(Selected)
	beyond = if picked {
		{ keys, end, .. } = outward(place, if (place > old_high) Down else Up)
		{ keys, end }
	} else { keys: [], end: place }
	left = keys_at(
		list_,
		[
			{ start: old_low, count: U64.min(low, old_high + 1) - U64.min(old_low, U64.min(low, old_high + 1)) },
			{ start: U64.max(high + 1, old_low), count: old_high + 1 - U64.min(U64.max(high + 1, old_low), old_high + 1) },
		],
	).join()
	taken = below.keys.concat(above.keys).concat(beyond.keys).concat(left)
	new = [
		{ start: low, count: U64.min(old_low, high + 1) - U64.min(low, U64.min(old_low, high + 1)) },
		{ start: U64.max(old_high + 1, low), count: high + 1 - U64.min(U64.max(old_high + 1, low), high + 1) },
	]
	around = { from: U64.min(below.end, beyond.end), to: U64.max(above.end, beyond.end) }
	added = keys_at(list_, new).join()
	asked = if (taken.is_empty()) picks else picks.ask(Remove(taken))
	named = taken.concat(added)
	after = if (named.is_empty()) picks else done(asked.ask(Add(added)), list_, selectable)
	# A range that comes to the same rows is no change.
	# TODO compiler: restore `named.any(...)` once Boxy stops copying `table`
	# (design.md, compiler limitations: "Boxy copies a table for a closure that
	# looks a key up in it").
	var $changed = False
	var $at = 0.U64
	while !$changed and $at < named.len() {
		key = named.get($at) ?? crash "internal: Gestures.extended: named index"
		$changed = picks.holds(table, key) != after.holds(table, key)
		$at = $at + 1
	}
	next = if ($changed) after else picks
	key_at = |at| match row_at(at, picks, list_, selectable) {
		Ok({ key, .. }) => key
		Err(_) => crash "internal: Gestures.extended: an end of the range has no row"
	}
	ends = Ends({ list, order, version: next.version_of(), clear: { from: around.from, to: around.to, table: stamp }, anchor: Anchor({ key: key_at(anchor_at), place: anchor_at }), focus: { key: key_at(place), place, was: At } })
	{ picks: next.with_ends(ends), place: At(place), opens: NoRow }
}

expect [Only(0), Toggle(0), ToggleAlone(0), Extend(0), Drag({ from: 0, to: 1 }), Activate(At(0)), Menu(0), Lift(0), Drop(At(0))].all(|gesture| Gestures.fits(gesture, { saw: 2, now: 2 }) and !Gestures.fits(gesture, { saw: 1, now: 2 }))
expect [Everything, Nothing, Step({ by: 1, extend: False }), Activate(Focus), Show, Drop(End)].all(|gesture| Gestures.fits(gesture, { saw: 1, now: 2 }))

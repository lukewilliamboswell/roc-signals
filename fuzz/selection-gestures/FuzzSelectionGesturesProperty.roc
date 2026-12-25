import engine.Core
import "appkit-selection.tsv" as appkit : Str
import engine.Engine
import engine.Gestures
import engine.OrderedTableCore exposing [OrderedTable]
import engine.OrderedView
import engine.SelectionCore
import engine.TableCore exposing [Table]
import engine.View
import pf.Dom
import star.Fuzz
import star.Star

## Gestures of a user on two lists: a table sorted by a value of its rows, and
## an ordered table. Between them the app selects rows itself, and rows come,
## go, move, turn into headings and are hidden by a query.
##
## The model is the selected keys as a plain list, the anchor's key, and the
## key and place of the focus. It reads the keys shown one at a time, with no
## windows, and does every range over again. After every step the same rows
## are selected, and a gesture says the same place for the focus.
##
## The same steps go to a page that draws the list, with the number of selected
## rows before it. After every step the page must show what the rules gave:
## which rows are selected, the two numbers, the answer to the gesture and the
## row it opened. An app that lets at most three rows be selected is checked
## on the same page.
##
## A session with no event is the directed one: short sessions whose results
## are written out, one for each rule (`sessions`), two lists on one table, an
## app that bars what is selected, and gestures made in an old order.

Row : { name : U64, heading : Bool }

## A step takes a row by its key or, as `at`, by its place in the list.
Op : [Gesture([Only, Toggle, ToggleAlone, ToggleFocus, Extend, Drag, Everything, Nothing]), Open([AtPlace, AtFocus, ItsPlace, ItsMenu]), Carry([Up, Down, Under]), Step(I64, Bool), Choose([Select, Add, Remove]), Insert, Delete, Return, Refresh, SetAgain, Turn, Rename, Move, Query]

Event : { kind : U8, a : U64, b : U64 }

Input : { events : List(Event), seed : U64, length : U8 }

key_space : U64
key_space = 24

op_of : Event -> Op
op_of = |{ kind, a, b }| match kind % 24 {
	0 => if (b % 4 == 1) Gesture(Drag) else Gesture(Only)
	1 => if (b % 2 == 0) Open(AtPlace) else Open(ItsMenu)
	2 | 3 => if (b % 4 == 3) Gesture(ToggleAlone) else if (b % 4 == 2) Gesture(ToggleFocus) else Gesture(Toggle)
	4 | 5 | 6 => Gesture(Extend)
	7 => if (b % 2 == 0) Gesture(Everything) else Gesture(Nothing)
	8 | 9 | 10 | 11 => Step(if (a % 2 == 0) 1 else -1, b % 4 != 0)
	12 => Step(if (a % 2 == 0) (b % 9).to_i64_wrap() else 0 - (b % 9).to_i64_wrap(), a % 4 < 2)
	13 => if (b % 2 == 0) Carry(Up) else if (b % 8 == 1) Carry(Under) else Carry(Down)
	14 => Step(if (a % 2 == 0) I64.highest else I64.lowest, b % 2 == 0)
	15 => if (b % 3 == 0) Choose(Select) else if (b % 3 == 1) Open(AtPlace) else if (a % 2 == 0) Open(AtFocus) else Open(ItsPlace)
	16 => if (b % 2 == 0) Choose(Add) else Choose(Remove)
	17 => Insert
	18 => Delete
	19 => if (b % 3 == 0) Refresh else if (b % 3 == 1) SetAgain else Return
	20 => Turn
	21 => Rename
	22 => Move
	_ => Query
}

selectable : U64, Row -> Bool
selectable = |_, row| !row.heading

hides : U64 -> (U64, Row -> Bool)
hides = |query| |key, _| query == 0 or key % (query + 1) != 0

## `lifted` are the rows that the user drags.
##
## `stands` says that nothing but gestures has changed the selection since the
## anchor and the focus were set. A range then goes on from the one before:
## a heading in it that an edit made an ordinary row stays unselected.
Model : { chosen : List(U64), anchor : Try({ key : U64, place : U64 }, [None]), focus : Try({ key : U64, place : U64, was : Was }, [None]), order : U64, stands : Bool, lifted : List(U64) }

## What the last gesture did at the focus: selected the row, took it out from
## the keyboard, or left the next step to the first or last block.
Was : [At, Out, Beside([First, Last])]

## What a list shows: its keys in order, and which can't be selected.
Shown : { keys : List(U64), headings : List(U64), table : List(U64) }

place_in : List(U64), U64 -> Try(U64, [NotFound])
place_in = |keys, key| keys.find_first_index(|other| other == key)

chosen_at : Shown, List(U64), U64 -> [Selected, Free, Heading, Outside]
chosen_at = |{ keys, headings, .. }, chosen, place| match keys.get(place) {
	Err(_) => Outside
	Ok(key) => if (chosen.contains(key)) Selected else if (headings.contains(key)) Heading else Free
}

## The places of the block that holds `place`.
block : Shown, List(U64), U64 -> List(U64)
block = |shown, chosen, place| if (chosen_at(shown, chosen, place) != Selected) [] else {
	var $out = [place]
	var $at = place + 1
	while chosen_at(shown, chosen, $at) == Selected or chosen_at(shown, chosen, $at) == Heading {
		$out = $out.append($at)
		$at = $at + 1
	}
	var $up = place
	while $up > 0 and (chosen_at(shown, chosen, $up - 1) == Selected or chosen_at(shown, chosen, $up - 1) == Heading) {
		$up = $up - 1
		$out = $out.append($up)
	}
	$out
}

last_block : Shown, List(U64) -> Try({ first : U64, last : U64 }, [None])
last_block = |shown, chosen| {
	places = (0.U64).until(shown.keys.len()).fold([], |out, place| if (chosen_at(shown, chosen, place) == Selected) out.append(place) else out)
	match places.last() {
		Err(_) => Err(None)
		Ok(last) => {
			rows = block(shown, chosen, last).keep_if(|place| chosen_at(shown, chosen, place) == Selected)
			Ok({ first: rows.fold(last, U64.min), last })
		}
	}
}

key_at : Shown, U64 -> U64
key_at = |{ keys, .. }, place| keys.get(place) ?? crash "selection-gestures: no row at ${place.to_str()}"

at_row : Shown, U64 -> Try({ key : U64, place : U64 }, [None])
at_row = |shown, place| Ok({ key: key_at(shown, place), place })

focus_at : Shown, U64, Was -> Try({ key : U64, place : U64, was : Was }, [None])
focus_at = |shown, place, was| Ok({ key: key_at(shown, place), place, was })

extend_to : Model, Shown, U64, U64 -> { model : Model, place : [At(U64), NoPlace] }
extend_to = |model, shown, order, place| {
	places = chosen_places(shown, model.chosen)
	last = places.last()
	# Where a row is that is shown and selected, or else the first selected row
	# that nothing but headings parts from its place, from there down or up.
	selected = |key| if (model.chosen.contains(key)) place_in(shown.keys, key).map_err(|_| ListWasEmpty) else Err(ListWasEmpty)
	touching = |{ key, place: was_at }| {
		gone = !shown.keys.contains(key)
		at = place_in(shown.keys, key) ?? was_at
		free = |other| chosen_at(shown, model.chosen, other) == Heading
		can_see = |other| (U64.min(at, other)).until(U64.max(at, other) + 1).fold(Bool.True, |clear, between| clear and (between == other or (between == at and !(gone and other > at)) or free(between)))
		down = places.keep_if(|other| other > at or (gone and other == at)).first() ?? at
		up = places.keep_if(|other| other < at).last() ?? at
		if ((down > at or (gone and places.contains(at))) and can_see(down)) Ok(down) else if (up < at and can_see(up)) Ok(up) else last
	}
	near = match (model.anchor, model.focus) {
		(Ok(anchor), Ok(focus)) => match (selected(anchor.key), selected(focus.key)) {
			(Ok(at), _) => Ok(at)
			(_, Ok(at)) => {
				whole = block(shown, model.chosen, at).keep_if(|other| chosen_at(shown, model.chosen, other) == Selected)
				if (anchor.place < focus.place) Ok(whole.fold(at, U64.min)) else Ok(whole.fold(at, U64.max))
			}
			_ => touching(anchor)
		}
		(Err(None), Ok({ key, place: out, .. })) => {
			at = place_in(shown.keys, key) ?? out
			match places.keep_if(|other| other > at).first() {
				Ok(other) => Ok(other)
				Err(_) => last
			}
		}
		_ => last
	}
	first = shown.keys.find_first_index(|key| !shown.headings.contains(key)) ?? place
	from = near ?? first
	between = |a, b| (U64.min(a, b)).until(U64.max(a, b) + 1).fold([], |out, at| out.append(at))
	range = between(from, place)
	old = match (model.anchor, model.focus) {
		(Ok({ key, .. }), Ok(focus)) if model.order == order and model.stands and focus.was == At and model.chosen.contains(key) => between(from, focus.place)
		_ => []
	}
	# A row of the old range that isn't selected now is one that an edit made
	# selectable. The blocks go on past it, as past a heading.
	passed = old.keep_if(|at| chosen_at(shown, model.chosen, at) == Free).map(|at| key_at(shown, at))
	as_was = { ..shown, headings: shown.headings.concat(passed) }
	gone = block(as_was, model.chosen, from).concat(block(as_was, model.chosen, place)).map(|at| key_at(shown, at))
	put = range.keep_if(|at| chosen_at(as_was, model.chosen, at) != Heading).map(|at| key_at(shown, at))
	chosen = model.chosen.drop_if(|key| gone.contains(key) or put.contains(key)).concat(put)
	{ model: { chosen, anchor: at_row(shown, from), focus: focus_at(shown, place, At), order, stands: True, lifted: model.lifted }, place: At(place) }
}

only_at : Model, Shown, U64, U64 -> { model : Model, place : [At(U64), NoPlace] }
only_at = |model, shown, order, place| {
	key = key_at(shown, place)
	{ model: { chosen: [key], anchor: at_row(shown, place), focus: focus_at(shown, place, At), order, stands: True, lifted: model.lifted }, place: At(place) }
}

chosen_places : Shown, List(U64) -> List(U64)
chosen_places = |shown, chosen| (0.U64).until(shown.keys.len()).fold([], |out, place| if (chosen_at(shown, chosen, place) == Selected) out.append(place) else out)

## A step that extends, over the rows that can be selected and nothing else:
## `at` counts only those. The rows between the anchor and the focus follow the
## focus, and every other row stays as it is.
stretched : Model, Shown, U64, I64 -> { model : Model, place : [At(U64), NoPlace] }
stretched = |model, shown, order, by| {
	rows = shown.keys.drop_if(|key| shown.headings.contains(key))
	end = rows.len().to_i64_wrap() - 1
	name = |at| rows.get(at.to_u64_wrap()) ?? crash "selection-gestures: no row at ${at.to_str()} that can be selected"
	is_on = |chosen, at| at >= 0 and at <= end and chosen.contains(name(at))
	edge = |chosen, at, way| {
		var $at = at
		while is_on(chosen, $at + way) {
			$at = $at + way
		}
		$at
	}
	way = if (by < 0) -1 else 1
	limit = |at| I64.max(0, I64.min(end, at))
	hop = |at| if (by > end) end else if (by < 0 - end) 0 else limit(at + by)
	within = |at, a, b| at >= I64.min(a, b) and at <= I64.max(a, b)
	all = (0.I64).until(end + 1).fold([], |out, at| out.append(at))
	# A range that gets smaller ends at a row that is selected.
	last_on = |chosen, from, anchor| {
		var $at = from
		while $at != anchor and !is_on(chosen, $at) {
			$at = $at + way
		}
		$at
	}
	settle = |chosen, anchor, focus, wanted| {
		more = wanted == anchor and by.abs_diff(0) > focus.abs_diff(anchor)
		start = if (focus != anchor and (more or (focus > anchor and wanted < anchor) or (focus < anchor and wanted > anchor))) focus else anchor
		goal = if (!within(wanted, anchor, focus) and is_on(chosen, wanted)) edge(chosen, wanted, way) else if (within(wanted, anchor, focus)) last_on(chosen, wanted, anchor) else wanted
		left = all.keep_if(|at| within(at, anchor, focus) and !within(at, start, goal)).map(name)
		come = all.keep_if(|at| within(at, start, goal) and !within(at, anchor, focus)).map(name)
		kept = chosen.drop_if(|key| left.contains(key) or come.contains(key)).concat(come)
		place_of = |at| place_in(shown.keys, name(at)) ?? crash "selection-gestures: a row isn't shown"
		place = place_of(goal)
		{ model: { chosen: kept, anchor: at_row(shown, place_of(start)), focus: focus_at(shown, place, At), order, stands: True, lifted: model.lifted }, place: At(place) }
	}
	ons = all.keep_if(|at| is_on(model.chosen, at))
	from_block = |which| match if (which == First) ons.first() else ons.last() {
		Err(_) => match walk_to(shown, step_from(model, shown), by) {
			Err(None) => { model, place: NoPlace }
			Ok(place) => {
				key = key_at(shown, place)
				{ model: { chosen: model.chosen.append(key), anchor: at_row(shown, place), focus: focus_at(shown, place, At), order, stands: True, lifted: model.lifted }, place: At(place) }
			}
		}
		Ok(focus) => settle(model.chosen, edge(model.chosen, focus, if (which == First) 1 else -1), focus, hop(focus))
	}
	at_of = |key| place_in(rows, key).map_ok(|at| at.to_i64_wrap())
	anchor_at = match model.anchor {
		Ok({ key, .. }) if model.chosen.contains(key) => at_of(key)
		_ => Err(NotFound)
	}
	rises = match (model.anchor, model.focus) {
		(Ok(anchor), Ok(focus)) => focus.place < anchor.place
		_ => Bool.False
	}
	# The whole block around the range moves its edge at the focus.
	range = |anchor, at| {
		low = edge(model.chosen, I64.min(anchor, at), -1)
		high = edge(model.chosen, I64.max(anchor, at), 1)
		down = if (anchor != at) anchor < at else if ((low == at) == (high == at)) way > 0 else high == at
		if (down) settle(model.chosen, low, high, hop(high)) else settle(model.chosen, high, low, hop(low))
	}
	# The next row, and as many as asked for from there, beside one taken out.
	apart = |next| if next < 0 or next > end {
		{ model, place: NoPlace }
	} else if is_on(model.chosen, next) {
		far = edge(model.chosen, next, way)
		settle(model.chosen, edge(model.chosen, next, 0 - way), far, hop(far))
	} else {
		chosen = model.chosen.append(name(next))
		far = edge(chosen, next, way)
		asked = hop(next - way)
		settle(chosen, edge(chosen, next, 0 - way), far, if (way > 0) I64.max(far, asked) else I64.min(far, asked))
	}
	match model.focus {
		Err(None) => from_block(Last)
		Ok({ was: Beside(which), .. }) => from_block(which)
		Ok({ key, place, was }) => match at_of(key) {
			Ok(at) => if (model.chosen.contains(key)) range(anchor_at ?? at, at) else if (was == Out) apart(at + way) else from_block(Last)
			# No row that can be selected: the user is between two that can.
			Err(_) => {
				here = place_in(shown.keys, key) ?? place
				below = shown.keys.take_first(here).keep_if(|other| !shown.headings.contains(other)).len().to_i64_wrap()
				if was == Out {
					apart(if (way > 0) below else below - 1)
				} else {
					sides = if (rises) [below, below - 1] else [below - 1, below]
					side = sides.keep_if(|at| is_on(model.chosen, at)).first().map_err(|_| NotFound)
					own = anchor_at.map_ok(|at| edge(model.chosen, at, if (rises) -1 else 1))
					stays = shown.keys.contains(key)
					match if (stays) (side, own) else (own, side) {
						(Ok(at), _) | (Err(_), Ok(at)) => range(anchor_at ?? at, at)
						_ => from_block(Last)
					}
				}
			}
		}
	}
}

## Where a step comes out, one row at a time.
walk_to : Shown, [Row(U64), Gap(U64), Edge], I64 -> Try(U64, [None])
walk_to = |shown, start, by| {
	can = (0.U64).until(shown.keys.len()).fold([], |out, place| if (shown.headings.contains(key_at(shown, place))) out else out.append(place))
	down = by > 0
	ahead = match start {
		Edge => can
		Row(place) => can.keep_if(|at| if (down) at > place else at < place)
		Gap(place) => can.keep_if(|at| if (down) at >= place else at < place)
	}
	steps = by.abs_diff(0)
	if by == 0 {
		Err(None)
	} else if down {
		(if (steps >= ahead.len()) can.last() else ahead.get(steps - 1)).map_err(|_| None)
	} else {
		(if (steps >= ahead.len()) can.first() else ahead.get(ahead.len() - steps)).map_err(|_| None)
	}
}

step_from : Model, Shown -> [Row(U64), Gap(U64), Edge]
step_from = |model, shown| {
	places = chosen_places(shown, model.chosen)
	last = places.last().map_ok(|at| Row(at)) ?? Edge
	match model.focus {
		Err(None) => last
		# The user knows a row by what it says, so a row that the app set again
		# is the same row, and one that is gone leaves its place.
		Ok({ key, place, was }) => match (was, place_in(shown.keys, key)) {
			(Beside(First), _) => places.first().map_ok(|at| Row(at)) ?? Edge
			(Beside(_), _) => last
			(_, Err(_)) => Gap(place)
			(_, Ok(at)) => if (shown.headings.contains(key)) Gap(at) else if (was == At and !model.chosen.contains(key)) last else Row(at)
		}
	}
}

gestured : Model, Gestures.Gesture, Shown, U64 -> { model : Model, place : [At(U64), NoPlace] }
gestured = |model, gesture, shown, order| {
	still = { model, place: NoPlace }
	can = |place| place < shown.keys.len() and !shown.headings.contains(key_at(shown, place))
	match gesture {
		Nothing => { model: { chosen: [], anchor: Err(None), focus: Err(None), order, stands: True, lifted: model.lifted }, place: NoPlace }
		Everything => {
			chosen = shown.keys.drop_if(|key| shown.headings.contains(key))
			same = chosen.len() == model.chosen.len() and chosen.all(|key| model.chosen.contains(key))
			{ model: { ..model, stands: model.stands and same, chosen, focus: model.focus.map_ok(|focus| { ..focus, was: Beside(Last) }) }, place: NoPlace }
		}
		Activate(Focus) | Menu(_) => still
		Show => match opened_by(model, Activate(Focus), shown) {
			Row(key) => { model, place: place_in(shown.keys, key).map_ok(|place| At(place)) ?? NoPlace }
			_ => still
		}
		Lift(place) => {
			lifted = match opened_by(model, Menu(place), shown) {
				MenuOf(keys) => keys
				_ => []
			}
			{ ..still, model: { ..model, lifted } }
		}
		Drop(_) => { ..still, model: { ..model, lifted: [] } }
		Only(place) | Activate(At(place)) => if (can(place)) only_at(model, shown, order, place) else still
		ToggleFocus => {
			at_focus = match model.focus {
				Ok({ key, was, .. }) if (was != At or model.chosen.contains(key)) => place_in(shown.keys, key).map_err(|_| None)
				_ => Err(None)
			}
			place = match at_focus {
				Ok(at) => Ok(at)
				Err(_) => last_block(shown, model.chosen).map_ok(|{ last, .. }| last)
			}
			match place {
				Ok(at) => {
					done = gestured(model, Toggle(at), shown, order)
					left = !done.model.chosen.contains(key_at(shown, at))
					{ ..done, model: { ..done.model, focus: focus_at(shown, at, if (left) Out else At) } }
				}
				Err(_) => still
			}
		}
		ToggleAlone(place) => if (can(place) and !model.chosen.contains(key_at(shown, place))) only_at(model, shown, order, place) else gestured(model, Toggle(place), shown, order)
		Extend(place) => if (can(place)) extend_to(model, shown, order, place) else still
		Drag({ from, to }) => {
			rows = (U64.min(from, to)).until(U64.max(from, to) + 1).fold([], |out, at| if (can(at)) out.append(at) else out)
			(first, last) = if (from <= to) (rows.first(), rows.last()) else (rows.last(), rows.first())
			match (first, last) {
				(Ok(start), Ok(end)) => { model: { chosen: rows.map(|at| key_at(shown, at)), anchor: at_row(shown, start), focus: focus_at(shown, end, At), order, stands: True, lifted: model.lifted }, place: At(end) }
				_ => still
			}
		}
		Toggle(place) => if (!can(place)) still else {
			key = key_at(shown, place)
			held = model.chosen.contains(key)
			side = match (model.anchor, model.focus) {
				(_, Ok({ was: Beside(which), .. })) => which
				(Ok(anchor), Ok(focus)) if focus.key != key and focus.place < anchor.place => First
				_ => Last
			}
			chosen = if (held) model.chosen.drop_if(|other| other == key) else model.chosen.append(key)
			{ model: { chosen, anchor: if (held) Err(None) else at_row(shown, place), focus: focus_at(shown, place, if (held) Beside(side) else At), order, stands: True, lifted: model.lifted }, place: At(place) }
		}
		Step({ by: 0, .. }) => still
		Step({ by, extend: True }) => stretched(model, shown, order, by)
		Step({ by, extend: False }) => match walk_to(shown, step_from(model, shown), by) {
			Err(None) => still
			Ok(place) => only_at(model, shown, order, place)
		}
	}
}

opened_by : Model, Gestures.Gesture, Shown -> [Row(U64), MenuOf(List(U64)), Dropped({ keys : List(U64), place : [First, Last, Before(U64), After(U64)] }), NoRow]
opened_by = |model, gesture, shown| match gesture {
	Activate(At(place)) => match shown.keys.get(place) {
		Ok(key) if !shown.headings.contains(key) => Row(key)
		_ => NoRow
	}
	Activate(Focus) => match model.focus {
		Ok({ key, .. }) if model.chosen.contains(key) and shown.keys.contains(key) => Row(key)
		_ => last_block(shown, model.chosen).map_ok(|{ last, .. }| Row(key_at(shown, last))) ?? NoRow
	}
	Menu(place) => match shown.keys.get(place) {
		Ok(key) if model.chosen.contains(key) => MenuOf(shown.keys.keep_if(|one| model.chosen.contains(one)))
		Ok(key) if !shown.headings.contains(key) => MenuOf([key])
		_ => NoRow
	}
	Drop(gap) => {
		keys = model.lifted.keep_if(|key| shown.table.contains(key))
		stays = |key| !keys.contains(key)
		(above, under) = match gap {
			At(place) => (shown.keys.take_first(place), shown.keys.drop_first(place))
			End => (shown.keys, [])
		}
		# What the list would show with the rows in the gap.
		after = above.keep_if(stays).concat(keys).concat(under.keep_if(stays))
		place = under.find_first(stays).map_ok(|key| Before(key)) ?? Last
		if (keys.is_empty() or after == shown.keys) NoRow else Dropped({ keys, place })
	}
	_ => NoRow
}

## One list: its table, its view, the selection and the model.
List_(tb, vw) : { table : tb, view : vw, order : U64, query : U64, picks : SelectionCore.Picks(U64), model : Model }

## How a kind of list does what the test needs.
Kind(tb, vw) : {
	list : (vw, tb -> Gestures.Listing(U64, Row, U64)),
	rows_of : (tb -> Table(U64, Row)),
	begin : (tb -> tb),
	close : (tb -> tb),
	start : (List({ key : U64, row : Row }) -> { table : tb, view : vw }),
	write : (tb, Change -> tb),
	follow : (vw, tb, [Same, New(U64)] -> { view : vw, moved : Bool }),
	keys : (vw, tb -> List(U64)),
}

window : { start : U64, count : U64 }
window = { start: 0, count: 5 }

sorted : Kind(Table(U64, Row), View.View(U64, Row, U64))
sorted = {
	start: |rows| {
		table = TableCore.with_id(TableCore.watch(by_key(rows)), 1)
		{ table, view: View.build(table, { query: { keep: hides(0), sort: |_, row| row.name }, window, limit: 4, site: "gestures" }) }
	},
	list: |view, table| Sorted(view, table),
	rows_of: |table| table,
	begin: |table| TableCore.begin_changes(table),
	close: |table| TableCore.finish_changes(TableCore.followed(table, True)),
	write: |table, change| match change {
		Insert(key) => table.insert(key, { name: key % 7, heading: False })
		Delete(key) => table.remove(key)
		Return(key) => match table.get(key) {
			Ok(row) => table.remove(key).insert(key, row)
			Err(_) => table
		}
		Refresh(key) => table.replace_all(by_key(refreshed(in_key_order(table.to_list()), key)))
		SetAgain => table.replace_all(by_key(in_key_order(table.to_list())))
		Turn(key) => table.update(key, |row| { ..row, heading: !row.heading })
		Rename(key, name) | Move(key, name) => table.update(key, |row| { ..row, name: name % 7 })
	},
	follow: |view, table, query| {
		{ view: next, reordered, wrote, .. } = view.follow(table)
		queried = match query {
			Same => next.draw(table, { query: Same, window, wrote })
			New(asked) => next.draw(table, { query: New({ keep: hides(asked), sort: |_, row| row.name }), window, wrote })
		}
		{ view: queried.view, moved: reordered or query != Same }
	},
	keys: |view, _| view.keys(),
}

ordered : Kind(OrderedTable(U64, Row), OrderedView.OrderedView(U64, Row))
ordered = {
	start: |rows| {
		table = OrderedTableCore.with_id(OrderedTableCore.watch(OrderedTableCore.from_list_limit(rows, 4) ?? OrderedTable.empty({})), 2)
		{ table, view: OrderedView.build(table, { filter: Every, window, limit: 4, site: "gestures" }).view }
	},
	list: |view, table| Placed(view, table),
	rows_of: |table| OrderedTableCore.rows_of(table),
	begin: |table| OrderedTableCore.begin_changes(table),
	close: |table| OrderedTableCore.finish_changes(OrderedTableCore.followed(table, True)),
	write: |table, change| match change {
		Insert(key) => table.insert_at(key, { name: key % 7, heading: False }, if (key % 2 == 0) First else Last)
		Delete(key) => table.remove(key)
		Return(key) => match table.get(key) {
			Ok(row) => table.remove(key).insert_at(key, row, First)
			Err(_) => table
		}
		Refresh(key) => table.replace_all(OrderedTable.from_list(refreshed(table.to_list(), key)) ?? OrderedTable.empty({}))
		SetAgain => table.replace_all(OrderedTable.from_list(table.to_list()) ?? OrderedTable.empty({}))
		Turn(key) => table.update(key, |row| { ..row, heading: !row.heading })
		Rename(key, name) => table.update(key, |row| { ..row, name: name % 7 })
		Move(key, other) => table.move(key, if (other % 3 == 0) First else if (other % 3 == 1) Last else After(other))
	},
	follow: |view, table, query| {
		{ view: next, reordered, wrote, .. } = view.follow(table, { drawn: |key| key < 5, ranged: True })
		queried = match query {
			Same => next.draw(table, { query: Same, window, wrote })
			New(asked) => next.draw(table, { query: New(if (asked == 0) Every else Kept(hides(asked))), window, wrote })
		}
		{ view: queried.view, moved: reordered or query != Same }
	},
	keys: |view, table| view.keys(table),
}

## The rows of a table set again: one more at the top, or one less.
refreshed : List({ key : U64, row : Row }), U64 -> List({ key : U64, row : Row })
refreshed = |rows, key| if (rows.any(|{ key: held, .. }| held == key)) rows.drop_if(|{ key: held, .. }| held == key) else [{ key, row: { name: 0, heading: False } }].concat(rows)

in_key_order : List({ key : U64, row : Row }) -> List({ key : U64, row : Row })
in_key_order = |rows| rows.sort_with(|a, b| a.key.order_relative_to(b.key))

by_key : List({ key : U64, row : Row }) -> Table(U64, Row)
by_key = |rows| Table.from_list(rows) ?? Table.empty({})

start_rows : List({ key : U64, row : Row })
start_rows = (0.U64).until(12).fold([], |out, key| out.append({ key, row: { name: key % 7, heading: key % 6 == 5 } }))

shown_of : Kind(tb, vw), tb, vw -> Shown
shown_of = |kind, table, view| {
	rows = (kind.rows_of)(table)
	keys = (kind.keys)(view, table)
	held = rows.to_list()
	{ keys, headings: held.keep_if(|{ row, .. }| row.heading).map(|{ key, .. }| key), table: held.map(|{ key, .. }| key) }
}

agree : Kind(tb, vw), List_(tb, vw), Str -> {}
agree = |kind, { table, view, picks, model, .. }, after| {
	rows = (kind.rows_of)(table)
	held = rows.to_list().map(|{ key, .. }| key).keep_if(|key| picks.holds(rows, key))
	wrong = held.any(|key| !model.chosen.contains(key)) or held.len() != model.chosen.len() or picks.selected().len() != held.len()
	if wrong {
		crash "selection-gestures: after ${after} the engine has ${Str.inspect(held)} and the model ${Str.inspect(model.chosen)} of ${Str.inspect((kind.keys)(view, table))}"
	}
}

## What the app asks, of the engine's selection and of the model's.
asked_all : SelectionCore.Picks(U64), List(SelectionCore.Ask(U64)) -> SelectionCore.Picks(U64)
asked_all = |picks, asked| asked.fold(picks, |held, ask| held.ask(ask))

chosen_after : List(U64), List(SelectionCore.Ask(U64)), (U64 -> Bool) -> List(U64)
chosen_after = |left, asked, can| asked.fold(
	left,
	|held, ask| match ask {
		Select(keys) => keys.keep_if(can)
		Add(keys) => held.concat(keys.keep_if(|k| can(k) and !held.contains(k)))
		Remove(keys) => held.drop_if(|k| keys.contains(k))
		Clear => []
	},
)

## What the app does to its rows. `Refresh` sets the whole table again, with
## a row more at its top, or without that row if it is there. `SetAgain` sets
## the same rows.
Change : [Insert(U64), Delete(U64), Return(U64), Refresh(U64), SetAgain, Turn(U64), Rename(U64, U64), Move(U64, U64)]

## What an event does: a gesture, the app's own choice of rows, a write, or
## another query.
Act : [Send(Gestures.Gesture), Ask(SelectionCore.Ask(U64)), Write(Change), Query(U64)]

act_of : Event, U64 -> Act
act_of = |event, shown| {
	{ a, b, .. } = event
	key = a % key_space
	other = b % key_space
	at = if (shown == 0) 0 else a % (shown + 1)
	match op_of(event) {
		Gesture(Only) => Send(Only(at))
		Gesture(Toggle) => Send(Toggle(at))
		Gesture(ToggleFocus) => Send(ToggleFocus)
		Gesture(ToggleAlone) => Send(ToggleAlone(at))
		Gesture(Extend) => Send(Extend(at))
		Gesture(Drag) => Send(Drag({ from: at, to: if (shown == 0) 0 else (b // 4) % (shown + 1) }))
		Gesture(Everything) => Send(Everything)
		Gesture(Nothing) => Send(Nothing)
		Open(AtPlace) => Send(Activate(At(at)))
		Open(AtFocus) => Send(Activate(Focus))
		Open(ItsPlace) => Send(Show)
		Open(ItsMenu) => Send(Menu(at))
		Carry(Up) => Send(Lift(at))
		Carry(Down) => Send(Drop(At(at)))
		Carry(Under) => Send(Drop(End))
		Step(by, extend) => Send(Step({ by, extend }))
		Choose(Select) => Ask(Select(if (key == other) [key] else [key, other]))
		Choose(Add) => Ask(Add([key]))
		Choose(Remove) => Ask(Remove([key]))
		Insert => Write(Insert(key))
		Delete => Write(Delete(key))
		Return => Write(Return(key))
		Refresh => Write(Refresh(key))
		SetAgain => Write(SetAgain)
		Turn => Write(Turn(key))
		Rename => Write(Rename(key, other))
		Move => Write(Move(key, other))
		Query => Query(b % 4)
	}
}

step : Kind(tb, vw), List_(tb, vw), Act -> { list : List_(tb, vw), did : [Did({ place : [At(U64), NoPlace], opens : [Row(U64), MenuOf(List(U64)), Dropped({ keys : List(U64), place : [First, Last, Before(U64), After(U64)] }), NoRow] }), NoGesture] }
step = |kind, list, act| {
	{ table, view, order, query, picks, model } = list
	gesture = |wanted| {
		{ picks: after, place, opens } = Gestures.apply(picks, wanted, { list: [3, 1], order, saw: order }, (kind.list)(view, table), selectable) ?? crash "selection-gestures: a gesture in the present order is refused"
		expected = gestured(model, wanted, shown_of(kind, table, view), order)
		opened = opened_by(model, wanted, shown_of(kind, table, view))
		if opens != opened {
			crash "selection-gestures: ${Str.inspect(wanted)} opens ${Str.inspect(opens)}, and in the model ${Str.inspect(opened)}, of ${Str.inspect((kind.keys)(view, table))} with ${Str.inspect(model)}"
		}
		if place != expected.place {
			crash "selection-gestures: ${Str.inspect(wanted)} leaves the focus at ${Str.inspect(place)}, and the model at ${Str.inspect(expected.place)}, of ${Str.inspect((kind.keys)(view, table))} with ${Str.inspect(model)}"
		}
		{ list: { ..list, picks: after.rest(), model: expected.model }, did: Did({ place, opens }) }
	}
	turn = |change, asked, next_query| {
		written = change((kind.begin)(table))
		rows = (kind.rows_of)(written)
		settled = asked_all(picks, asked).follow(rows, selectable).answer(rows, selectable).rest()
		closed = (kind.close)(written)
		followed = (kind.follow)(view, closed, if (next_query == query) Same else New(next_query))
		can = |k| rows.get(k).map_ok(|row| !row.heading) ?? False
		chosen = chosen_after(model.chosen.keep_if(can), asked, can)
		# A row taken out and put back is another row to the selection.
		back = match act {
			Write(Return(key)) => model.chosen.contains(key)
			Write(Refresh(_)) | Write(SetAgain) => !model.chosen.is_empty()
			_ => False
		}
		next = { table: closed, view: followed.view, order: if (followed.moved) order + 1 else order, query: next_query, picks: settled, model: { ..model, chosen, stands: model.stands and asked.is_empty() and chosen.len() == model.chosen.len() and !back } }
		{ list: next, did: NoGesture }
	}
	next = match act {
		Send(wanted) => gesture(wanted)
		Ask(ask) => turn(|held| held, [ask], query)
		Write(change) => turn(|held| (kind.write)(held, change), [], query)
		Query(asked) => turn(|held| held, [], asked)
	}
	agree(kind, next.list, "${Str.inspect(act)} with ${Str.inspect(model)}")
	next
}

## The page: one list of rows, whose texts say whether each is selected, after
## the numbers that a label shows.
Lists := [Lists]

store = Engine.store(
	Lists.Lists,
	{
		sorted: Engine.selectable_table({ rows: Engine.Table.from_list(start_rows) ?? Engine.Table.empty({}), selectable }),
		ordered: Engine.selectable_ordered_table({ rows: Engine.OrderedTable.from_list(start_rows) ?? Engine.OrderedTable.empty({}), selectable }),
		query: Engine.cell(0.U64),
		most: Engine.cell(1000.U64),
		opened: Engine.cell(""),
		changes: Engine.cell(0.U64),
	}.Engine.Cells,
)

cells : { sorted : Engine.SelectableTable(_, U64, Row), ordered : Engine.SelectableOrderedTable(_, U64, Row), query : Engine.Cell(_, U64), most : Engine.Cell(_, U64), opened : Engine.Cell(_, Str), changes : Engine.Cell(_, U64) }
cells = store.cells()

## An act of the app as the control's text, and back into writes: a code and
## two numbers.
coded : Act -> Str
coded = |act| {
	(code, a, b) = match act {
		Send(_) => crash "selection-gestures: a gesture goes to the list"
		Ask(Select(keys)) => (0, keys.first() ?? 0, keys.last() ?? 0)
		Ask(Add(keys)) => (1, keys.first() ?? 0, 0)
		Ask(Remove(keys)) => (2, keys.first() ?? 0, 0)
		Ask(Clear) => crash "selection-gestures: no event clears"
		Write(Insert(key)) => (3, key, 0)
		Write(Delete(key)) => (4, key, 0)
		Write(Return(key)) => (5, key, 0)
		Write(Turn(key)) => (6, key, 0)
		Write(Rename(key, name)) => (7, key, name)
		Write(Move(key, other)) => (8, key, other)
		Write(Refresh(key)) => (12, key, 0)
		Write(SetAgain) => (13, 0, 0)
		Query(query) => (9.U64, query, 0.U64)
	}
	"${code.to_str()} ${a.to_str()} ${b.to_str()}"
}

numbers_of : Str -> List(U64)
numbers_of = |text| text.split_on(" ").map(|word| U64.from_str(word) ?? crash "selection-gestures: ${text} is not numbers")

turned : Row -> Row
turned = |row| { ..row, heading: !row.heading }

## The row that the app shows with its write: one that it inserts or moves,
## also if it was there already or doesn't move.
shown_with : Act -> Try(U64, [NoRowShown])
shown_with = |act| match act {
	Write(Insert(key)) | Write(Move(key, _)) => Ok(key)
	_ => Err(NoRowShown)
}

## The row to show is named before the write that places it.
decided : [OfSorted, OfOrdered], Str -> List(Engine.Write(_))
decided = |which, text| match (numbers_of(text), which) {
	([3, key, _], OfSorted) | ([8, key, _], OfSorted) => [cells.sorted.selection.show(key)].concat(written(which, text))
	([3, key, _], OfOrdered) | ([8, key, _], OfOrdered) => [cells.ordered.selection.show(key)].concat(written(which, text))
	_ => written(which, text)
}

written : [OfSorted, OfOrdered], Str -> List(Engine.Write(_))
written = |which, text| match (numbers_of(text), which) {
	([0, key, other], OfSorted) => [cells.sorted.selection.select([key, other])]
	([0, key, other], OfOrdered) => [cells.ordered.selection.select([key, other])]
	([1, key, _], OfSorted) => [cells.sorted.selection.add([key])]
	([1, key, _], OfOrdered) => [cells.ordered.selection.add([key])]
	([2, key, _], OfSorted) => [cells.sorted.selection.remove([key])]
	([2, key, _], OfOrdered) => [cells.ordered.selection.remove([key])]
	([3, key, _], OfSorted) => [cells.sorted.rows.update(|t| t.insert(key, { name: key % 7, heading: False }))]
	([3, key, _], OfOrdered) => [cells.ordered.rows.update(|t| t.insert_at(key, { name: key % 7, heading: False }, if (key % 2 == 0) First else Last))]
	([4, key, _], OfSorted) => [cells.sorted.rows.update(|t| t.remove(key))]
	([4, key, _], OfOrdered) => [cells.ordered.rows.update(|t| t.remove(key))]
	([5, key, _], OfSorted) => [
		cells.sorted.rows.update(
			|t| match t.get(key) {
				Ok(row) => t.remove(key).insert(key, row)
				Err(_) => t
			},
		),
	]
	([5, key, _], OfOrdered) => [
		cells.ordered.rows.update(
			|t| match t.get(key) {
				Ok(row) => t.remove(key).insert_at(key, row, First)
				Err(_) => t
			},
		),
	]
	([6, key, _], OfSorted) => [cells.sorted.rows.update(|t| t.update(key, turned))]
	([6, key, _], OfOrdered) => [cells.ordered.rows.update(|t| t.update(key, turned))]
	([7, key, name], OfSorted) | ([8, key, name], OfSorted) => [cells.sorted.rows.update(|t| t.update(key, |row| { ..row, name: name % 7 }))]
	([7, key, name], OfOrdered) => [cells.ordered.rows.update(|t| t.update(key, |row| { ..row, name: name % 7 }))]
	([8, key, other], OfOrdered) => [cells.ordered.rows.update(|t| t.move(key, if (other % 3 == 0) First else if (other % 3 == 1) Last else After(other)))]
	([9, query, _], _) => [cells.query.set(query)]
	([10, most, _], _) => [cells.most.set(most)]
	([12, key, _], OfSorted) => [cells.sorted.rows.update(|t| t.replace_all(Engine.Table.from_list(refreshed(in_key_order(t.to_list()), key)) ?? Engine.Table.empty({})))]
	([12, key, _], OfOrdered) => [cells.ordered.rows.update(|t| t.replace_all(Engine.OrderedTable.from_list(refreshed(t.to_list(), key)) ?? Engine.OrderedTable.empty({})))]
	([13, _, _], OfSorted) => [cells.sorted.rows.update(|t| t.replace_all(Engine.Table.from_list(in_key_order(t.to_list())) ?? Engine.Table.empty({})))]
	([13, _, _], OfOrdered) => [cells.ordered.rows.update(|t| t.replace_all(Engine.OrderedTable.from_list(t.to_list()) ?? Engine.OrderedTable.empty({})))]
	_ => crash "selection-gestures: ${text} says nothing"
}

## A gesture as the list sends it: the number, the order, and the gesture.
sent : Gestures.Gesture -> Str
sent = |gesture| match gesture {
	Only(at) => "only ${at.to_str()}"
	Toggle(at) => "toggle ${at.to_str()}"
	ToggleFocus => "toggle"
	ToggleAlone(at) => "alone ${at.to_str()}"
	Extend(at) => "extend ${at.to_str()}"
	Drag({ from, to }) => "drag ${from.to_str()} ${to.to_str()}"
	Everything => "everything"
	Nothing => "nothing"
	Step({ by, extend }) => "${if (extend) "stretch" else "step"} ${by.to_str()}"
	Activate(Focus) => "open"
	Show => "show"
	Activate(At(at)) => "open ${at.to_str()}"
	Menu(at) => "menu ${at.to_str()}"
	Lift(at) => "lift ${at.to_str()}"
	Drop(At(at)) => "drop ${at.to_str()}"
	Drop(End) => "drop"
}

menu_text : List(U64) -> Str
menu_text = |keys| "menu:${Str.join_with(keys.map(U64.to_str), ",")}"

move_text : Engine.Moved(U64) -> Str
move_text = |{ keys, place }| {
	where_ = match place {
		Before(key) => "before-${key.to_str()}"
		Last => "last"
		First | After(_) => crash "selection-gestures: rows are dropped before a row or last"
	}
	"move:${Str.join_with(keys.map(U64.to_str), ",")}:${where_}"
}

read_sent : Str -> Engine.AskedGesture
read_sent = |text| match text.split_on(" ") {
	[number, order, .. as rest] => {
		place = |word| U64.from_str(word) ?? crash "selection-gestures: ${text} has no place"
		by = |word| I64.from_str(word) ?? crash "selection-gestures: ${text} has no step"
		gesture = match rest {
			["only", at] => Only(place(at))
			["toggle", at] => Toggle(place(at))
			["toggle"] => ToggleFocus
			["alone", at] => ToggleAlone(place(at))
			["extend", at] => Extend(place(at))
			["drag", from, to] => Drag({ from: place(from), to: place(to) })
			["everything"] => Everything
			["nothing"] => Nothing
			["step", n] => Step({ by: by(n), extend: False })
			["stretch", n] => Step({ by: by(n), extend: True })
			["open"] => Activate(Focus)
			["show"] => Show
			["open", at] => Activate(At(place(at)))
			["menu", at] => Menu(place(at))
			["lift", at] => Lift(place(at))
			["drop", at] => Drop(At(place(at)))
			["drop"] => Drop(End)
			_ => crash "selection-gestures: ${text} is no gesture"
		}
		{ number: place(number), order: place(order), gesture }
	}
	_ => crash "selection-gestures: ${text} is no gesture"
}

row_view = |chosen| |key, _| Engine.element("li", [Engine.attr_s("data-row", key.map(|k| k.to_str())), Engine.attr_s("data-chosen", chosen.select().map(|yes| if (yes) "yes" else "no"))], [])

page : [OfSorted, OfOrdered] -> Engine.Elem(Engine.StoreRoot(_))
page = |which| {
	label = |id, count| Engine.element("p", [Engine.test_id(id), Engine.attr_s("title", count.map(|n| n.to_str()))], [])
	query = cells.query.signal()
	all = Engine.const(Engine.every_row)
	props = {
		event: "gesture",
		order: "data-order",
		answer: "data-answer",
		read: read_sent,
	}
	opens = Runs(Engine.handle(|key| [cells.opened.update(|before| "${before} ${key.to_str()}")]))
	shows = Runs(Engine.handle(|keys| [cells.opened.update(|before| "${before} ${menu_text(keys)}")]))
	moves = Runs(Engine.handle(|moved| [cells.opened.update(|before| "${before} ${move_text(moved)}")]))
	# The app counts the times it hears of a change. It allows at most so many
	# rows, the first ones by key, and if it allows none it makes the rows
	# that are chosen headings.
	heard = [cells.changes.update(|n| n + 1)]
	first_keys = |chosen, most| if (chosen.len_with_hidden() <= most) Err(Fits) else Ok(chosen.keys_with_hidden().sort_with(|a, b| a.order_relative_to(b)).take_first(most))
	changes = |selection, bar| Runs(
		Engine.handle_by(
			cells.most.signal(),
			|most, chosen| if (most == 0) heard.concat([bar(chosen.keys_with_hidden())]) else match first_keys(chosen, most) {
				Ok(keys) => heard.concat([selection.select(keys)])
				Err(Fits) => heard
			},
		),
	)
	body = match which {
		OfSorted => {
			view = { query, plan: |asked| { keep: hides(asked), sort: |_, row| row.name } }
			[
				Engine.selected_in(cells.sorted, view, |{ count, .. }| label("shown", count)),
				label("all", cells.sorted.selection.len_with_hidden()),
				Engine.element("ul", [Engine.test_id("list")], [Engine.table_view(cells.sorted.rows, { query, plan: view.plan, window: all, ranges: Selecting(Engine.row_gestures(cells.sorted, { event: props.event, order: props.order, answer: props.answer, read: props.read, on_change: changes(cells.sorted.selection, |keys| cells.sorted.rows.update(|t| keys.fold(t, |held, key| held.update(key, turned)))), on_activate: opens, on_menu: shows, on_move: moves })) }, row_view(cells.sorted.selection.rows()))]),
			]
		}
		OfOrdered => {
			view = { query, keep: hides }
			[
				Engine.selected_in_ordered(cells.ordered, view, |{ count, .. }| label("shown", count)),
				label("all", cells.ordered.selection.len_with_hidden()),
				Engine.element("ul", [Engine.test_id("list")], [Engine.ordered_view_where(cells.ordered.rows, { query, keep: hides, window: all, ranges: Selecting(Engine.row_gestures(cells.ordered, { event: props.event, order: props.order, answer: props.answer, read: props.read, on_change: changes(cells.ordered.selection, |keys| cells.ordered.rows.update(|t| keys.fold(t, |held, key| held.update(key, turned)))), on_activate: opens, on_menu: shows, on_move: moves })) }, row_view(cells.ordered.selection.rows()))]),
			]
		}
	}
	Engine.element(
		"main",
		[],
		[
			Engine.element("input", [Engine.test_id("control"), Engine.on("input", Engine.handle(|text| decided(which, text)))], []),
			Engine.element("p", [Engine.test_id("opened"), Engine.attr_s("title", cells.opened.signal())], []),
			label("changes", cells.changes.signal()),
		].concat(body),
	)
}

Page(st) : { eng : Core.App(st), dom : Dom.Model, sent : U64 }

node_of : Dom.Model, Str -> U64
node_of = |dom, id| Dom.by_attr(dom, "data-testid", id) ?? crash "selection-gestures: no ${id} on the page"

text_of : Dom.Model, Str, Str -> Str
text_of = |dom, id, name| Dom.attr_of(Dom.node(dom, node_of(dom, id)), name)

open_page : [OfSorted, OfOrdered], List({ key : U64, row : Row }) -> Page(_)
open_page = |which, rows| open_with(which, rows, [])

## The page of a store that starts with the rows of `chosen` selected.
open_with : [OfSorted, OfOrdered], List({ key : U64, row : Row }), List(U64) -> Page(_)
open_with = |which, rows, chosen| open_of(page(which), rows, chosen)

open_of : Engine.Elem(Engine.StoreRoot(_)), List({ key : U64, row : Row }), List(U64) -> Page(_)
open_of = |view, rows, chosen| {
	filled = store.with_initial(cells.sorted.rows, Engine.Table.from_list(rows) ?? Engine.Table.empty({})).with_initial(cells.ordered.rows, Engine.OrderedTable.from_list(rows) ?? Engine.OrderedTable.empty({}))
	started = if (chosen.is_empty()) filled else filled.after([cells.sorted.selection.select(chosen), cells.ordered.selection.select(chosen)])
	program = Engine.program_store({ max_inflight: 8 }, || started, || view)
	(eng, cmds, _) = (Core.driver(program).init)([])
	{ eng, dom: Dom.apply(Dom.new({}), cmds), sent: 0 }
}

fire : Page(st), Str, Str, Str -> Page(st)
fire = |{ eng, dom, sent: number }, id, event, payload| {
	target = Dom.target(dom, node_of(dom, id), event, Bool.True) ?? crash "selection-gestures: ${id} does not handle ${event}"
	(next, cmds) = Core.take_cmds(Core.event(eng, target.node, target.handler, payload), [])
	match Core.settled(next) {
		Ok(_) => {}
		Err({ note, .. }) => crash "selection-gestures: after ${payload} the engine is not settled: ${note}"
	}
	{ eng: next, dom: Dom.apply(dom, cmds), sent: number + 1 }
}

played : Page(st), Act -> Page(st)
played = |shown, act| match act {
	Send(gesture) => fire(shown, "list", "gesture", "${(shown.sent + 1).to_str()} ${text_of(shown.dom, "list", "data-order")} ${sent(gesture)}")
	_ => fire(shown, "control", "input", coded(act))
}

## The keys drawn, and those drawn as selected.
drawn : Dom.Model -> { rows : List(U64), chosen : List(U64) }
drawn = |dom| {
	rows = Dom.node(dom, node_of(dom, "list")).kids.keep_if(|kid| Dom.node(dom, kid).tag == "li")
	key_of = |kid| U64.from_str(Dom.attr_of(Dom.node(dom, kid), "data-row")) ?? crash "selection-gestures: a row without a key"
	{ rows: rows.map(key_of), chosen: rows.keep_if(|kid| Dom.attr_of(Dom.node(dom, kid), "data-chosen") == "yes").map(key_of) }
}

## What a session did.
Tally : { gestures : U64, most : U64, opened : U64, dropped : U64, lost : U64 }

no_tally : Tally
no_tally = { gestures: 0, most: 0, opened: 0, dropped: 0, lost: 0 }

## What some walks must do, by name. A run whose sessions never do one of
## these fails, so a search that tries nothing can't pass.
goals : Tally -> List({ name : Str, reached : Bool })
goals = |tally| [
	{ name: "50 gestures", reached: tally.gestures >= 50 },
	{ name: "ten rows selected", reached: tally.most >= 10 },
	{ name: "five rows opened", reached: tally.opened >= 5 },
	{ name: "a drop that moves rows", reached: tally.dropped >= 1 },
	{ name: "five edits that took a selected row away", reached: tally.lost >= 5 },
]

mark! : Tally => {}
mark! = |tally| {
	for { name, reached } in goals(tally) {
		if reached {
			Star.mark!(name)
		}
	}
}

## One list and its page, and what the page must show beside the rows.
Session(tb, vw, st) : { list : List_(tb, vw), page : Page(st), answer : Str, opened : Str, changes : U64, tally : Tally }

opened_on : Kind(tb, vw), [OfSorted, OfOrdered], List({ key : U64, row : Row }), Tally -> Session(tb, vw, _)
opened_on = |kind, which, rows, tally| {
	{ table, view } = (kind.start)(rows)
	list = { table, view, order: 1, query: 0, picks: SelectionCore.Picks.none((kind.rows_of)(table)), model: { chosen: [], anchor: Err(None), focus: Err(None), order: 0, stands: True, lifted: [] } }
	{ list, page: open_page(which, rows), answer: "", opened: "", changes: 0, tally }
}

## One act, on the list and on its page, which must then show the same.
does : Kind(tb, vw), Session(tb, vw, st), Act -> Session(tb, vw, st)
does = |kind, before, act| {
	{ list, did } = step(kind, before.list, act)
	page_after = played(before.page, act)
	was = before.list.model.chosen
	now = list.model.chosen
	tally = { ..before.tally, most: U64.max(before.tally.most, now.len()) }
	after = match did {
		NoGesture => {
			lost = match act {
				Write(_) if now.len() < was.len() => 1
				_ => 0
			}
			# The place of a row that the app shows goes with the number of the last
			# gesture. One that the query hides, and any other write, say nothing.
			answer = match shown_with(act) {
				Ok(key) => match place_in((kind.keys)(list.view, list.table), key) {
					Ok(at) => "${if (before.answer.is_empty()) "0" else before.answer.split_on(" ").first() ?? "0"} ${at.to_str()}"
					Err(_) => before.answer
				}
				Err(_) => before.answer
			}
			{ ..before, list, page: page_after, answer, tally: { ..tally, lost: tally.lost + lost } }
		}
		Did({ place, opens }) => {
			list,
			page: page_after,
			answer: match place {
				At(at) => "${page_after.sent.to_str()} ${at.to_str()}"
				NoPlace => page_after.sent.to_str()
			},
			opened: match opens {
				Row(key) => "${before.opened} ${key.to_str()}"
				MenuOf(keys) => "${before.opened} ${menu_text(keys)}"
				Dropped(moved) => "${before.opened} ${move_text(moved)}"
				NoRow => before.opened
			},
			# The app hears of a gesture only if it changed the chosen rows.
			changes: if (now.len() != was.len() or now.any(|key| !was.contains(key))) before.changes + 1 else before.changes,
			tally: match opens {
				NoRow => { ..tally, gestures: tally.gestures + 1 }
				Dropped(_) => { ..tally, gestures: tally.gestures + 1, dropped: tally.dropped + 1 }
				_ => { ..tally, gestures: tally.gestures + 1, opened: tally.opened + 1 }
			},
		}
	}
	keys = (kind.keys)(list.view, list.table)
	chosen = keys.keep_if(|key| now.contains(key))
	dom = page_after.dom
	got = (drawn(dom), text_of(dom, "shown", "title"), text_of(dom, "all", "title"), (text_of(dom, "list", "data-answer"), text_of(dom, "opened", "title"), text_of(dom, "changes", "title")))
	wanted = ({ rows: keys, chosen }, chosen.len().to_str(), now.len().to_str(), (after.answer, after.opened, after.changes.to_str()))
	if got != wanted {
		crash "selection-gestures: after ${Str.inspect(act)} the page shows ${Str.inspect(got)}, and the rules give ${Str.inspect(wanted)}"
	}
	after
}

run_list : Kind(tb, vw), [OfSorted, OfOrdered], List(Event), Tally -> Tally
run_list = |kind, which, events, before| {
	var $session = opened_on(kind, which, start_rows, before)
	for event in events {
		{ view, table, .. } = $session.list
		$session = does(kind, $session, act_of(event, (kind.keys)(view, table).len()))
	}
	limited(which)
	starts_selected(which)
	$session.tally
}

## `count` rows whose places are their keys. Those from `from` on, `headings`
## of them, can't be selected.
numbered : U64, { from : U64, headings : U64 } -> List({ key : U64, row : Row })
numbered = |count, { from, headings }| (0.U64).until(count).fold([], |out, key| out.append({ key, row: { name: key, heading: key >= from and key < from + headings } }))

no_headings : { from : U64, headings : U64 }
no_headings = { from: 0, headings: 0 }

go : I64 -> Act
go = |by| Send(Step({ by, extend: False }))

stretch : I64 -> Act
stretch = |by| Send(Step({ by, extend: True }))

from_to : U64, U64 -> List(U64)
from_to = |first, last| first.until(last + 1).fold([], |out, key| out.append(key))

## Short sessions, each with the rows that a person expects to be selected at
## its end, written out rather than taken from the model. Each fails if one
## rule is left out, which its name says.
sessions : List({ name : Str, rows : List({ key : U64, row : Row }), acts : List(Act), chosen : List(U64) })
sessions = {
	short = numbered(12, no_headings)
	long = numbered(60, no_headings)
	[
		{ name: "down from a row that was set again below a new one", rows: short, acts: [Send(Only(2)), Write(Refresh(50)), go(1)], chosen: [3] },
		{ name: "up from a row that was set again", rows: short, acts: [Send(Only(2)), Write(SetAgain), go(-1)], chosen: [1] },
		{ name: "a range over rows that were set again", rows: short, acts: [Send(Only(2)), Send(Extend(4)), Write(SetAgain), stretch(1)], chosen: from_to(2, 5) },
		{ name: "down from where a row was", rows: short, acts: [Send(Only(4)), Write(Refresh(4)), go(1)], chosen: [5] },
		{ name: "the focus toggles a row that was set again", rows: short, acts: [Send(Only(6)), Send(Toggle(2)), Write(SetAgain), Send(ToggleFocus)], chosen: [6] },
		{ name: "a range takes the block below its anchor", rows: short, acts: [Send(Only(3)), Send(Toggle(4)), Send(Extend(5))], chosen: [4, 5] },
		{ name: "a range takes the block above its anchor", rows: short, acts: [Send(Only(5)), Send(Toggle(4)), Send(Extend(3))], chosen: [3, 4] },
		{ name: "a range takes the block at its new end", rows: short, acts: [Send(Only(6)), Send(Toggle(7)), Send(Toggle(2)), Send(Extend(6))], chosen: from_to(2, 6) },
		{ name: "a range takes the block at its new end, upward", rows: short, acts: [Send(Only(2)), Send(Toggle(3)), Send(Toggle(7)), Send(Extend(3))], chosen: from_to(3, 7) },
		{ name: "a range beside a row that the app chose", rows: short, acts: [Send(Only(5)), Ask(Add([4])), Send(Extend(6))], chosen: [5, 6] },
		{ name: "a range over a row that the app let go", rows: short, acts: [Send(Only(2)), Send(Extend(5)), Ask(Remove([4])), Send(Extend(6))], chosen: from_to(2, 6) },
		{ name: "a range after its end is gone", rows: short, acts: [Send(Only(6)), Send(Toggle(2)), Write(Delete(2)), stretch(1)], chosen: [6, 7] },
		{ name: "a range ends beside a chosen row and goes back", rows: short, acts: [Send(Toggle(6)), Send(Toggle(2)), Send(Extend(5)), Send(Extend(4))], chosen: from_to(2, 4) },
		{ name: "a range beside a row that became a heading", rows: short, acts: [Send(Toggle(6)), Send(Toggle(2)), Send(Extend(4)), Send(Extend(3)), Write(Turn(5)), Send(Extend(4)), Send(Extend(3))], chosen: [2, 3] },
		{ name: "a range goes on past a heading that became a row", rows: numbered(12, { from: 2, headings: 1 }), acts: [Send(Only(0)), Send(Extend(4)), Write(Turn(2)), Send(Extend(5))], chosen: [0, 1, 3, 4, 5] },
		{ name: "a range in a list that has another order", rows: short, acts: [Send(Only(6)), Write(Refresh(50)), Send(Extend(5))], chosen: from_to(4, 6) },
		{ name: "the place of a selected row, of a hidden one and of none", rows: short, acts: [Send(Only(4)), Send(Show), Send(Toggle(7)), Write(Delete(2)), Send(Show), Query(1), Send(Show), Send(Nothing), Send(Show)], chosen: [] },
		{ name: "Return opens no hidden row", rows: short, acts: [Send(Only(4)), Query(1), Send(Activate(Focus))], chosen: [4] },
		{ name: "a menu for some rows, some of them hidden", rows: short, acts: [Send(Toggle(6)), Send(Toggle(3)), Send(Toggle(2)), Query(1), Send(Menu(0)), Send(Menu(1)), Send(Menu(2)), Send(Menu(3))], chosen: [2, 3, 6] },
		{ name: "a menu for many rows, some of them hidden", rows: long, acts: [Send(Only(5)), Send(Extend(45)), Query(1), Send(Menu(0)), Send(Menu(9)), Send(Menu(10)), Send(Menu(99))], chosen: from_to(5, 45) },
		{ name: "no menu for a heading", rows: numbered(12, { from: 2, headings: 1 }), acts: [Send(Everything), Send(Menu(2)), Send(Menu(1))], chosen: [0, 1, 3, 4, 5, 6, 7, 8, 9, 10, 11] },
		{ name: "a long block below the anchor", rows: long, acts: [Send(Only(5)), Send(Extend(45)), Send(Toggle(46)), Send(Extend(47))], chosen: [46, 47] },
		{ name: "a long block above the anchor", rows: long, acts: [Send(Only(15)), Send(Extend(55)), Send(Toggle(14)), Send(Extend(13))], chosen: [13, 14] },
		{ name: "a long step down", rows: long, acts: [Send(Only(5)), go(30)], chosen: [35] },
		{ name: "a long step up", rows: long, acts: [Send(Only(55)), go(-30)], chosen: [25] },
		{ name: "down past many headings", rows: numbered(60, { from: 6, headings: 40 }), acts: [Send(Only(5)), go(1)], chosen: [46] },
		{ name: "up past many headings", rows: numbered(60, { from: 6, headings: 40 }), acts: [Send(Only(46)), go(-1)], chosen: [5] },
		{ name: "many rows, and a new order", rows: long, acts: [Send(Only(5)), Send(Extend(45)), Write(Refresh(99)), stretch(1), stretch(-3)], chosen: from_to(5, 43) },
		{ name: "nothing, twice, and everything, twice", rows: short, acts: [Send(Nothing), Send(Everything), Send(Everything), Send(Nothing), Send(Nothing)], chosen: [] },
		{ name: "the focus is at the rows that the app chose", rows: short, acts: [Send(Only(3)), Ask(Select([6, 7])), Send(ToggleFocus)], chosen: [6] },
		{ name: "down after the selection was cleared starts at the top", rows: short, acts: [Send(Only(3)), Send(Toggle(3)), Send(Nothing), go(1)], chosen: [0] },
		{ name: "down from the rows that the app chose", rows: short, acts: [Send(Only(3)), Ask(Select([6, 7])), go(1)], chosen: [8] },
		{ name: "a row taken out is no anchor when the app chooses it again", rows: short, acts: [Send(Only(3)), Send(Toggle(3)), Ask(Select([3, 8])), Send(Extend(5))], chosen: [3, 5, 6, 7, 8] },
		{ name: "the keyboard selects rows that are apart", rows: short, acts: [Send(Only(1)), stretch(1), Send(ToggleFocus), stretch(1)], chosen: [1, 3] },
		{ name: "the keyboard goes on with a range that is apart", rows: short, acts: [Send(Only(1)), stretch(1), Send(ToggleFocus), stretch(1), stretch(2)], chosen: [1, 3, 4, 5] },
		{ name: "a row taken out at the end stays out", rows: short, acts: [Send(Only(10)), stretch(1), Send(ToggleFocus), stretch(1)], chosen: [10] },
		{ name: "a row taken out at the top stays out", rows: short, acts: [Send(Only(1)), stretch(-1), Send(ToggleFocus), stretch(-1)], chosen: [1] },
		{ name: "a long step beside a row taken out", rows: short, acts: [Send(Only(1)), stretch(1), Send(ToggleFocus), stretch(4)], chosen: [1, 3, 4, 5, 6] },
		{ name: "a step to the end beside a row taken out", rows: short, acts: [Send(Only(1)), stretch(1), Send(ToggleFocus), stretch(I64.highest)], chosen: [1].concat(from_to(3, 11)) },
		{ name: "a step from a row taken out goes on above its block", rows: short, acts: [Send(Only(1)), Send(Extend(5)), Send(ToggleFocus), stretch(-1)], chosen: from_to(0, 4) },
		{ name: "a step from a row taken out goes on below its block", rows: short, acts: [Send(Only(6)), Send(Extend(8)), Send(Toggle(5)), Send(ToggleFocus), stretch(1)], chosen: from_to(6, 9) },
		{ name: "a range where a search hides every selected row", rows: short, acts: [Send(Only(4)), Query(1), Send(Extend(1))], chosen: [1, 3, 4] },
		{ name: "a step of no rows after a row was taken out", rows: short, acts: [Send(Only(1)), Send(Extend(3)), Send(ToggleFocus), stretch(0)], chosen: [1, 2] },
		{ name: "a step after the app took everything out", rows: short, acts: [Send(Only(3)), Ask(Remove([3])), stretch(1)], chosen: [0] },
		{ name: "a row arrives and the range grows", rows: short, acts: [Send(Only(8)), Send(Toggle(9)), Send(Toggle(2)), Send(Extend(4)), Write(Refresh(50)), stretch(1)], chosen: [2, 3, 4, 5, 8, 9] },
		{ name: "a row arrives and the range gets smaller", rows: short, acts: [Send(Only(8)), Send(Toggle(9)), Send(Toggle(2)), Send(Extend(4)), Write(Refresh(50)), stretch(-1)], chosen: [2, 3, 8, 9] },
		{ name: "another row leaves and the range grows", rows: short, acts: [Send(Only(8)), Send(Toggle(9)), Send(Toggle(2)), Send(Extend(4)), Write(Delete(11)), stretch(1)], chosen: [2, 3, 4, 5, 8, 9] },
		{ name: "the row at the end of the range leaves", rows: short, acts: [Send(Only(8)), Send(Toggle(9)), Send(Toggle(2)), Send(Extend(4)), Write(Delete(4)), stretch(1)], chosen: [2, 3, 5, 8, 9] },
		{ name: "the row at the start of the range leaves", rows: short, acts: [Send(Only(8)), Send(Toggle(9)), Send(Toggle(2)), Send(Extend(4)), Write(Delete(2)), stretch(1)], chosen: [3, 4, 5, 8, 9] },
		{ name: "a click after the row at the start of the range left", rows: short, acts: [Send(Only(8)), Send(Toggle(9)), Send(Toggle(2)), Send(Extend(4)), Write(Delete(2)), Send(Extend(5))], chosen: [3, 4, 5, 6, 8, 9] },
		{ name: "the row at the end of the range becomes a heading", rows: short, acts: [Send(Only(8)), Send(Toggle(9)), Send(Toggle(2)), Send(Extend(4)), Write(Turn(4)), stretch(1)], chosen: [2, 3, 5, 8, 9] },
		{ name: "a row arrives before a click that extends", rows: short, acts: [Send(Only(8)), Send(Toggle(9)), Send(Toggle(2)), Send(Extend(4)), Write(Refresh(50)), Send(Extend(6))], chosen: [2, 3, 4, 5, 8, 9] },
		{ name: "a range gets smaller past a row that arrived in it", rows: numbered(12, { from: 3, headings: 1 }), acts: [Send(Only(1)), Send(Extend(4)), Write(Turn(3)), stretch(-1)], chosen: [1, 2] },
		{ name: "a row arrives after one was taken out of a range that went up", rows: short, acts: [Send(Only(9)), Send(Toggle(6)), Send(Extend(3)), Send(Toggle(5)), Write(Refresh(50)), stretch(1)], chosen: [4, 6, 9] },
		{ name: "a row taken out at the end leaves, and nothing is below it", rows: short, acts: [Send(Only(10)), stretch(1), Send(ToggleFocus), Write(Delete(11)), stretch(1)], chosen: [10] },
		{ name: "a row taken out leaves, and the rows beside it join", rows: short, acts: [Send(Only(6)), stretch(-1), Send(ToggleFocus), Write(Delete(5)), stretch(-1)], chosen: [4, 6] },
		{ name: "a long step into a block takes all of it", rows: short, acts: [Send(Only(8)), Send(Toggle(9)), Send(Toggle(2)), stretch(6)], chosen: from_to(2, 9) },
		{ name: "a row taken out just above a block", rows: short, acts: [Send(Only(6)), Send(Extend(9)), Send(Toggle(4)), Send(ToggleFocus), stretch(1)], chosen: from_to(5, 9) },
		{ name: "everything in a search without a match", rows: numbered(1, no_headings), acts: [Send(Only(0)), Query(1), Send(Everything)], chosen: [] },
		{ name: "everything in a search leaves out what it hides", rows: short, acts: [Send(Only(4)), Query(1), Send(Everything)], chosen: [1, 3, 5, 7, 9, 11] },
		{ name: "everything in a long list leaves out its headings", rows: numbered(60, { from: 6, headings: 40 }), acts: [Send(Only(4)), Send(Everything)], chosen: from_to(0, 5).concat(from_to(46, 59)) },
		{ name: "everything in a search of a long list", rows: long, acts: [Send(Only(4)), Query(1), Send(Everything)], chosen: from_to(0, 29).map(|at| at * 2 + 1) },
		{ name: "everything in a search that shows a few of many rows", rows: numbered(60, { from: 5, headings: 1 }).drop_if(|{ key, .. }| key > 7 and key % 2 == 1), acts: [Send(Only(4)), Query(1), Send(Everything)], chosen: [1, 3, 7] },
		{ name: "a drag takes the place of every other row", rows: short, acts: [Send(Only(8)), Send(Toggle(10)), Send(Drag({ from: 2, to: 4 }))], chosen: from_to(2, 4) },
		{ name: "a range goes on from where a drag began", rows: short, acts: [Send(Drag({ from: 4, to: 2 })), Send(Extend(6))], chosen: from_to(4, 6) },
		{ name: "a step goes on from where a drag ended", rows: short, acts: [Send(Drag({ from: 4, to: 2 })), stretch(-1)], chosen: from_to(1, 4) },
		{ name: "a drag from a refused row forgets the range before it", rows: numbered(12, { from: 5, headings: 1 }), acts: [Send(Only(1)), Send(Drag({ from: 5, to: 7 }))], chosen: [6, 7] },
		{ name: "a drag from a refused row starts at the next one", rows: numbered(12, { from: 5, headings: 1 }), acts: [Send(Drag({ from: 5, to: 7 })), Send(Extend(9))], chosen: from_to(6, 9) },
		{ name: "a drag to a refused row ends before it", rows: numbered(12, { from: 5, headings: 1 }), acts: [Send(Drag({ from: 3, to: 5 })), stretch(-1)], chosen: [3] },
		{ name: "a drag up from a refused row to a refused row", rows: numbered(12, { from: 5, headings: 1 }), acts: [Write(Turn(8)), Send(Drag({ from: 8, to: 5 })), stretch(-1)], chosen: [4, 6, 7] },
		{ name: "a drag over refused rows only changes nothing", rows: numbered(12, { from: 5, headings: 3 }), acts: [Send(Only(1)), Send(Drag({ from: 5, to: 7 })), stretch(1)], chosen: [1, 2] },
		{ name: "a row that the app moves is shown where it is now", rows: short, acts: [Write(Move(3, 0)), Send(Only(5)), Write(Move(4, 0)), Write(Move(4, 0)), Query(1), Write(Insert(4)), Write(Insert(20))], chosen: [5] },
		{ name: "one of the dragged rows leaves", rows: short, acts: [Send(Only(2)), Send(Toggle(4)), Send(Lift(4)), Write(Delete(2)), Send(Drop(At(6)))], chosen: [4] },
		{ name: "every dragged row leaves", rows: short, acts: [Send(Only(2)), Send(Lift(4)), Write(Delete(4)), Send(Drop(At(6)))], chosen: [2] },
		{ name: "a search hides a dragged row", rows: short, acts: [Send(Only(4)), Send(Lift(4)), Query(1), Send(Drop(At(0)))], chosen: [4] },
		{ name: "a range over the rows that are chosen already", rows: short, acts: [Send(Only(3)), Send(Extend(5)), Ask(Add([5])), Send(Extend(5))], chosen: from_to(3, 5) },
	]
}

directed : Kind(tb, vw), [OfSorted, OfOrdered] -> {}
directed = |kind, which| for { name, rows, acts, chosen } in sessions {
	{ list, .. } = acts.fold(opened_on(kind, which, rows, no_tally), |session, act| does(kind, session, act))
	got = list.model.chosen.sort_with(|a, b| a.order_relative_to(b))
	if got != chosen {
		crash "selection-gestures: ${name}: selected are ${Str.inspect(got)}, and a person expects ${Str.inspect(chosen)}"
	}
}

## Two lists of one table share its selection. Each has its own ends: the one
## that the user comes to starts from the last block it shows, whichever row
## the user went to in the other.
two_lists : Kind(tb, vw) -> {}
two_lists = |kind| {
	{ table, view } = (kind.start)(numbered(12, no_headings))
	rows = (kind.rows_of)(table)
	in_list = |picks, name, gesture| Gestures.apply(picks, gesture, { list: [name], order: 1, saw: 1 }, (kind.list)(view, table), selectable) ?? crash "selection-gestures: a gesture in the present order is refused"
	begun = in_list(in_list(SelectionCore.Picks.none(rows), 1, Toggle(6)).picks.rest(), 1, Toggle(2)).picks.rest()
	after = |gesture| {
		{ picks, opens, .. } = in_list(begun, 2, gesture)
		(picks.keys_in(rows).sort_with(|a, b| a.order_relative_to(b)), opens)
	}
	got = [Step({ by: 1, extend: False }), Extend(8), Activate(Focus), ToggleFocus, Menu(6), Menu(7)].map(after)
	want = [([7], NoRow), ([2, 6, 7, 8], NoRow), ([2, 6], Row(6)), ([2], NoRow), ([2, 6], MenuOf([2, 6])), ([2, 6], MenuOf([7]))]
	if got != want {
		crash "selection-gestures: the second list of a table gives ${Str.inspect(got)}, and must give ${Str.inspect(want)}"
	}
}

## Rows that the user drags, with what the app is told, written out: the
## gestures of one list or of two, where each drop is the last one.
drags : Kind(tb, vw) -> {}
drags = |kind| {
	moved = |keys, place| Dropped({ keys, place })
	cases = [
		{ name: "one row down", rows: numbered(12, no_headings), acts: [(1, Lift(2)), (1, Drop(At(5)))], told: moved([2], Before(5)) },
		{ name: "one row up", rows: numbered(12, no_headings), acts: [(1, Lift(5)), (1, Drop(At(0)))], told: moved([5], Before(0)) },
		{ name: "one row to the end", rows: numbered(12, no_headings), acts: [(1, Lift(2)), (1, Drop(End))], told: moved([2], Last) },
		{ name: "above itself", rows: numbered(12, no_headings), acts: [(1, Lift(2)), (1, Drop(At(2)))], told: NoRow },
		{ name: "below itself", rows: numbered(12, no_headings), acts: [(1, Lift(2)), (1, Drop(At(3)))], told: NoRow },
		{ name: "the last row to the end", rows: numbered(12, no_headings), acts: [(1, Lift(11)), (1, Drop(End))], told: NoRow },
		{ name: "rows that are apart come together", rows: numbered(12, no_headings), acts: [(1, Only(7)), (1, Toggle(2)), (1, Toggle(4)), (1, Lift(4)), (1, Drop(At(4)))], told: moved([2, 4, 7], Before(5)) },
		{ name: "a row that isn't selected goes alone", rows: numbered(12, no_headings), acts: [(1, Only(7)), (1, Lift(4)), (1, Drop(At(1)))], told: moved([4], Before(1)) },
		{ name: "a heading stays", rows: numbered(12, { from: 4, headings: 1 }), acts: [(1, Lift(3)), (1, Lift(4)), (1, Drop(At(1)))], told: NoRow },
		{ name: "above a heading", rows: numbered(12, { from: 4, headings: 1 }), acts: [(1, Lift(8)), (1, Drop(At(4)))], told: moved([8], Before(4)) },
		{ name: "many rows, dropped among them", rows: numbered(60, no_headings), acts: [(1, Drag({ from: 5, to: 50 })), (1, Lift(9)), (1, Drop(At(5)))], told: NoRow },
		{ name: "many rows, dropped above them", rows: numbered(60, no_headings), acts: [(1, Drag({ from: 5, to: 50 })), (1, Lift(9)), (1, Drop(At(4)))], told: moved(from_to(5, 50), Before(4)) },
		{ name: "many rows and one that is apart", rows: numbered(60, no_headings), acts: [(1, Drag({ from: 5, to: 50 })), (1, Toggle(55)), (1, Lift(9)), (1, Drop(At(6)))], told: moved(from_to(5, 50).append(55), Before(51)) },
		{ name: "one drag has one drop", rows: numbered(12, no_headings), acts: [(1, Lift(2)), (1, Drop(At(5))), (1, Drop(At(7)))], told: NoRow },
		{ name: "another list hears of rows that are there already", rows: numbered(12, no_headings), acts: [(1, Lift(2)), (2, Drop(At(3)))], told: moved([2], Before(3)) },
	]
	for { name, rows, acts, told } in cases {
		{ table, view } = (kind.start)(rows)
		begun = { picks: SelectionCore.Picks.none((kind.rows_of)(table)), opens: NoRow }
		done = acts.fold(
			begun,
			|before, (list, gesture)| {
				{ picks, opens, .. } = Gestures.apply(before.picks, gesture, { list: [list], order: 1, saw: 1 }, (kind.list)(view, table), selectable) ?? crash "selection-gestures: a gesture in the present order is refused"
				{ picks: picks.rest(), opens }
			},
		)
		if done.opens != told {
			crash "selection-gestures: ${name}: the app is told ${Str.inspect(done.opens)}, and must be told ${Str.inspect(told)}"
		}
	}
}

## A page with two lists of one ordered table, each of the rows with one name.
## The app moves the rows that are dropped, and names them as the list that
## they are dropped on.
board_page : {} -> Engine.Elem(Engine.StoreRoot(_))
board_page = |_| {
	list = |id, name| Engine.element(
		"ul",
		[Engine.test_id(id)],
		[
			Engine.ordered_view_where(
				cells.ordered.rows,
				{
					query: Engine.const(name),
					keep: |wanted| |_, row| row.name == wanted,
					window: Engine.const(Engine.every_row),
					ranges: Selecting(
						Engine.row_gestures(
							cells.ordered,
							{
								event: "gesture",
								order: "data-order",
								answer: "data-answer",
								read: read_sent,
								on_move: Runs(Engine.handle(|{ keys, place }| [cells.ordered.rows.update(|table| keys.fold(table.apply(keys.map(|key| Move(key, place))), |held, key| held.update(key, |row| { ..row, name })))])),
							},
						),
					),
				},
				|key, _| Engine.element("li", [Engine.attr_s("data-row", key.map(|k| k.to_str()))], []),
			),
		],
	)
	Engine.element("main", [], [list("left", 0), list("right", 1)])
}

board : {} -> {}
board = |_| {
	rows = (0.U64).until(8).fold([], |out, key| out.append({ key, row: { name: if (key < 5) 0 else 1, heading: False } }))
	send = |page_, id, gesture| fire(page_, id, "gesture", "${(page_.sent + 1).to_str()} ${text_of(page_.dom, id, "data-order")} ${sent(gesture)}")
	keys_in = |page_, id| Dom.node(page_.dom, node_of(page_.dom, id)).kids.keep_if(|kid| Dom.node(page_.dom, kid).tag == "li").map(|kid| Dom.attr_of(Dom.node(page_.dom, kid), "data-row"))
	started = open_of(board_page({}), rows, [1, 3])
	# Rows 1 and 3 go to the end of their list, then above row 6 in the other.
	sorted_ = send(send(started, "left", Lift(1)), "left", Drop(End))
	across = send(send(sorted_, "left", Lift(4)), "right", Drop(At(1)))
	got = [started, sorted_, across].map(|page_| (keys_in(page_, "left"), keys_in(page_, "right")))
	want = [(["0", "1", "2", "3", "4"], ["5", "6", "7"]), (["0", "2", "4", "1", "3"], ["5", "6", "7"]), (["0", "2", "4"], ["5", "1", "3", "6", "7"])]
	if got != want {
		crash "selection-gestures: a board shows ${Str.inspect(got)}, and must show ${Str.inspect(want)}"
	}
}

expect Engine.table_number(cells.ordered) != Engine.table_number(cells.sorted)

## An app that makes the rows a gesture selected headings. They leave the
## selection in the same turn, so the list is told no place to scroll to.
barred : [OfSorted, OfOrdered] -> {}
barred = |which| {
	begun = fire(open_page(which, numbered(12, no_headings)), "control", "input", "10 0 0")
	after = played(begun, Send(Only(3)))
	got = (drawn(after.dom), text_of(after.dom, "list", "data-answer"))
	want = ({ rows: from_to(0, 11), chosen: [] }, after.sent.to_str())
	if got != want {
		crash "selection-gestures: an app that bars the selected row shows ${Str.inspect(got)}, and must show ${Str.inspect(want)}"
	}
}

## A page that opens its list and shows a row in one event, and then only
## shows rows. Its rows don't read the selection.
quiet_page : [OfSorted, OfOrdered] -> Engine.Elem(Engine.StoreRoot(_))
quiet_page = |which| {
	view = { query: Engine.const(0.U64), window: Engine.const(Engine.every_row) }
	row = |key, _| Engine.element("li", [Engine.attr_s("data-row", key.map(|k| k.to_str()))], [])
	list = || Engine.element(
		"ul",
		[Engine.test_id("list")],
		[
			match which {
				OfSorted => Engine.table_view(cells.sorted.rows, { query: view.query, plan: |_| { keep: |_, _| Bool.True, sort: |_, at| at.name }, window: view.window, ranges: Selecting(Engine.row_gestures(cells.sorted, { event: "gesture", order: "data-order", answer: "data-answer", read: read_sent })) }, row)
				OfOrdered => Engine.ordered_view_where(cells.ordered.rows, { query: view.query, keep: |_| |_, _| Bool.True, window: view.window, ranges: Selecting(Engine.row_gestures(cells.ordered, { event: "gesture", order: "data-order", answer: "data-answer", read: read_sent })) }, row)
			},
		],
	)
	show = |text| {
		key = U64.from_str(text) ?? crash "selection-gestures: ${text} is no key"
		[
			cells.most.set(0),
			match which {
				OfSorted => cells.sorted.selection.show(key)
				OfOrdered => cells.ordered.selection.show(key)
			},
		]
	}
	Engine.element(
		"main",
		[],
		[
			Engine.element("input", [Engine.test_id("control"), Engine.on("input", Engine.handle(show))], []),
			Engine.when(cells.most.signal().map(|most| most == 0), list, || Engine.element("p", [], [])),
		],
	)
}

quiet : [OfSorted, OfOrdered] -> {}
quiet = |which| {
	opened = fire(open_of(quiet_page(which), numbered(12, no_headings), []), "control", "input", "5")
	after = fire(opened, "control", "input", "7")
	got = [opened, after].map(|shown| text_of(shown.dom, "list", "data-answer"))
	if got != ["0 5", "0 7"] {
		crash "selection-gestures: a page whose rows don't read the selection shows ${Str.inspect(got)}, and must show rows 5 and 7"
	}
}

## A gesture that names a place means no row in a list of another order.
old_order : Kind(tb, vw) -> {}
old_order = |kind| {
	{ table, view } = (kind.start)(start_rows)
	refused = |gesture| Gestures.apply(SelectionCore.Picks.none((kind.rows_of)(table)), gesture, { list: [1], order: 2, saw: 1 }, (kind.list)(view, table), selectable).is_err()
	got = [Only(0), Toggle(0), ToggleAlone(0), Extend(0), Drag({ from: 0, to: 1 }), Activate(At(0)), Menu(0), Lift(0), Drop(At(0)), Drop(End), Everything, Nothing, ToggleFocus, Step({ by: 1, extend: False }), Activate(Focus), Show].map(refused)
	if got != [True, True, True, True, True, True, True, True, True, False, False, False, False, False, False, False] {
		crash "selection-gestures: of the gestures made in an old order, these are refused: ${Str.inspect(got)}"
	}
}

## What AppKit's own table selects after each click and key press, from
## `AppKitSelection.swift`. Each line of the file is a name, how many rows there
## are, and each act with the rows selected after it.
as_appkit : Kind(tb, vw) -> {}
as_appkit = |kind| for line in appkit.split_on("\n").keep_if(|text| !text.is_empty()) {
	match line.split_on("\t") {
		[name, count, .. as rest] => {
			{ table, view } = (kind.start)(numbered(number_in(count), no_headings))
			blank = { chosen: [], anchor: Err(None), focus: Err(None), order: 1, stands: True, lifted: [] }
			var $list = { table, view, order: 1, query: 0, picks: SelectionCore.Picks.none((kind.rows_of)(table)), model: blank }
			var $left = rest
			var $past = ""
			while !$left.is_empty() {
				match $left {
					[does_, shows, .. as more] => {
						$past = "${$past} ${does_}"
						$list = step(kind, $list, appkit_act(does_)).list
						wanted = match ours.find_first(|other| other.name == name and other.after == $past.trim()) {
							Ok({ selects, .. }) => selects
							Err(_) => if (shows.is_empty()) [] else numbers_of(shows)
						}
						if in_order($list.model.chosen) != in_order(wanted) {
							crash "selection-gestures: ${name}: after${$past} the rows are ${Str.inspect(in_order($list.model.chosen))} and not ${Str.inspect(wanted)}"
						}
						$left = more
					}
					_ => crash "selection-gestures: ${line} has an act without rows"
				}
			}
		}
		_ => crash "selection-gestures: ${line} is no session"
	}
}

## Where a list differs from AppKit's table on purpose. When a click joins two
## blocks, AppKit lets the next key press change nothing. Here every press moves
## the edge.
ours : List({ name : Str, after : Str, selects : List(U64) })
ours = [
	{ name: "shift-click into a block then up", after: "click 6 shift-click 8 command-click 3 shift-click 5 shift-up", selects: from_to(3, 7) },
	{ name: "shift-click 5 beside block then down", after: "click 6 shift-click 8 command-click 3 shift-click 5 shift-down", selects: from_to(3, 9) },
	{ name: "fills a gap, up", after: "click 3 command-click 5 command-click 4 shift-up", selects: from_to(2, 5) },
	{ name: "fills a gap, down", after: "click 3 command-click 5 command-click 4 shift-down", selects: from_to(3, 6) },
]

in_order : List(U64) -> List(U64)
in_order = |keys| keys.sort_with(|a, b| if (a < b) Before else if (a > b) After else Same)

number_in : Str -> U64
number_in = |text| U64.from_str(text) ?? crash "selection-gestures: ${text} is no number"

appkit_act : Str -> Act
appkit_act = |text| match text.split_on(" ") {
	["click", row] => Send(Only(number_in(row)))
	["command-click", row] => Send(Toggle(number_in(row)))
	["shift-click", row] => Send(Extend(number_in(row)))
	["down"] => go(1)
	["up"] => go(-1)
	["shift-down"] => stretch(1)
	["shift-up"] => stretch(-1)
	["shift-option-down"] => stretch(I64.highest)
	["shift-option-up"] => stretch(-I64.highest)
	["select-all"] => Send(Everything)
	["app", .. as rows] => Ask(Select(rows.map(number_in)))
	_ => crash "selection-gestures: no act is called ${text}"
}

## The first turn of a store that starts with a selection takes a selected row
## out, by a removal and by rows in place of the old ones.
starts_selected : [OfSorted, OfOrdered] -> {}
starts_selected = |which| for text in ["4 2 0", "12 2 0"] {
	after = in_order(drawn(fire(open_with(which, start_rows, [1, 2, 3]), "control", "input", text).dom).chosen)
	if after != [1, 3] {
		crash "selection-gestures: a store that starts with 1, 2 and 3 selected has ${Str.inspect(after)} after ${text}"
	}
}

## An app that allows three rows. A range of five leaves three, the page never
## draws a fourth, and the next range starts at a selected row.
limited : [OfSorted, OfOrdered] -> {}
limited = |which| {
	begun = fire(open_page(which, start_rows), "control", "input", "10 3 0")
	first = played(begun, Send(Only(0)))
	range = played(first, Send(Extend(4)))
	one = drawn(range.dom).chosen
	# The app keeps the three lowest keys: the range's end is among them in the
	# sorted list, and refused in the ordered one, whose page is told no place.
	told = text_of(range.dom, "list", "data-answer")
	expected = match which {
		OfSorted => "${range.sent.to_str()} 4"
		OfOrdered => range.sent.to_str()
	}
	if told != expected {
		crash "selection-gestures: a range that the app cut is answered ${told} and not ${expected}"
	}
	after = played(range, Send(Step({ by: -1, extend: True })))
	two = drawn(after.dom).chosen
	if one.len() != 3 or two.len() > 3 or two.is_empty() {
		crash "selection-gestures: an app that allows three rows has ${Str.inspect(one)} and then ${Str.inspect(two)}"
	}
}

run : List(Event) -> Tally
run = |events| run_list(ordered, OfOrdered, events, run_list(sorted, OfSorted, events, no_tally))

## The `length` events that a seed gives, the same in every run.
walk : U64, U8 -> List(Event)
walk = |seed, length| {
	var $state = seed % 2_147_483_648
	var $out = []
	next = |state| (state * 1_103_515_245 + 12_345) % 2_147_483_648
	for _ in 0.U64..<length.to_u64() {
		first = next($state)
		second = next(first)
		$state = next(second)
		$out = $out.append({ kind: ((first // 65_536) % 24).to_u8_wrap(), a: (second // 65_536) % 1024, b: ($state // 65_536) % 1024 })
	}
	$out
}

test! : Input => Fuzz.Outcome
test! = |{ events, seed, length }| {
	# A session with no event is the one that tries what each rule is for.
	if events.is_empty() and length == 0 {
		as_appkit(sorted)
		as_appkit(ordered)
		directed(sorted, OfSorted)
		directed(ordered, OfOrdered)
		two_lists(sorted)
		two_lists(ordered)
		drags(sorted)
		drags(ordered)
		board({})
		barred(OfSorted)
		barred(OfOrdered)
		quiet(OfSorted)
		quiet(OfOrdered)
		old_order(sorted)
		old_order(ordered)
	}
	Star.expect_no_leaks!(|| mark!(run(events.concat(walk(seed, length)))))
	Fuzz.keep
}

fuzz_target = Fuzz.target_with!({
	name: "selection-gestures",
	examples: [
		# Two rows, one of them let go, a click on the other, which was the only
		# one selected, and Down: the click moved the focus and nothing else.
		Fuzz.example({ name: "a-click-that-selects-nothing-new", revision: "1", make: || { events: [{ kind: 2, a: 3, b: 0 }, { kind: 2, a: 0, b: 0 }, { kind: 2, a: 0, b: 0 }, { kind: 0, a: 3, b: 0 }, { kind: 8, a: 0, b: 0 }], seed: 0, length: 0 } }),
		Fuzz.example({ name: "one-row-at-a-time", revision: "1", make: || { events: [{ kind: 2, a: 3, b: 0 }, { kind: 2, a: 0, b: 0 }, { kind: 2, a: 1, b: 3 }, { kind: 2, a: 1, b: 3 }, { kind: 2, a: 2, b: 3 }], seed: 0, length: 0 } }),
		Fuzz.example({ name: "out-and-in-at-the-focus", revision: "1", make: || { events: [{ kind: 2, a: 3, b: 0 }, { kind: 2, a: 0, b: 2 }, { kind: 2, a: 0, b: 2 }, { kind: 8, a: 0, b: 0 }, { kind: 2, a: 0, b: 2 }], seed: 0, length: 0 } }),
		Fuzz.example({ name: "each-rule", revision: "1", make: || { events: [], seed: 0, length: 0 } }),
		Fuzz.example({ name: "a-walk", revision: "1", make: || { events: [], seed: 31678268, length: 200 } }),
	],
	generator: {
		seed: Fuzz.u64_in(0, 2_147_483_647),
		length: Fuzz.u8,
		events: Fuzz.list({ kind: Fuzz.u8, a: Fuzz.u64_in(0, 1023), b: Fuzz.u64_in(0, 1023) }.Fuzz, 30),
	}.Fuzz,
	test!,
	show: Str.inspect,
}).with_goals(goals(no_tally).map(|{ name, .. }| name))

## The same property, model and saved inputs used by the standalone app and suite.
FuzzSelectionGesturesProperty := [].{
	target = fuzz_target
}

import engine.Core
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

Row : { name : U64, heading : Bool }

## A step takes a row by its key or, as `at`, by its place in the list.
Op : [Gesture([Only, Toggle, ToggleAlone, ToggleFocus, Extend, Everything, Nothing]), Open([AtPlace, AtFocus]), Step(I64, Bool), Choose([Select, Add, Remove]), Insert, Delete, Return, Turn, Rename, Move, Query]

Event : { kind : U8, a : U64, b : U64 }

Input : { events : List(Event), seed : U64, length : U8 }

key_space : U64
key_space = 24

op_of : Event -> Op
op_of = |{ kind, a, b }| match kind % 24 {
	0 => Gesture(Only)
	1 => Open(AtPlace)
	2 | 3 => if (b % 4 == 3) Gesture(ToggleAlone) else if (b % 4 == 2) Gesture(ToggleFocus) else Gesture(Toggle)
	4 | 5 | 6 => Gesture(Extend)
	7 => if (b % 2 == 0) Gesture(Everything) else Gesture(Nothing)
	8 | 9 | 10 | 11 => Step(if (a % 2 == 0) 1 else -1, b % 4 != 0)
	12 | 13 => Step(if (a % 2 == 0) (b % 9).to_i64_wrap() else 0 - (b % 9).to_i64_wrap(), a % 4 < 2)
	14 => Step(if (a % 2 == 0) I64.highest else I64.lowest, b % 2 == 0)
	15 => if (b % 3 == 0) Choose(Select) else if (b % 3 == 1) Open(AtPlace) else Open(AtFocus)
	16 => if (b % 2 == 0) Choose(Add) else Choose(Remove)
	17 => Insert
	18 => Delete
	19 => Return
	20 => Turn
	21 => Rename
	22 => Move
	_ => Query
}

selectable : U64, Row -> Bool
selectable = |_, row| !row.heading

hides : U64 -> (U64, Row -> Bool)
hides = |query| |key, _| query == 0 or key % (query + 1) != 0

## `stands` says that nothing but gestures has changed the selection since the
## anchor and the focus were set. A range then goes on from the one before:
## a heading in it that an edit made an ordinary row stays unselected.
Model : { chosen : List(U64), anchor : Try(U64, [None]), focus : Try({ key : U64, serial : U64, place : U64, picked : Bool }, [None]), order : U64, stands : Bool }

## What a list shows: its keys in order, and which can't be selected.
Shown : { keys : List(U64), headings : List(U64), serial : (U64 -> Try(U64, [Missing])) }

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

focus_at : Shown, U64, Bool -> Try({ key : U64, serial : U64, place : U64, picked : Bool }, [None])
focus_at = |shown, place, picked| {
	key = key_at(shown, place)
	Ok({ key, serial: (shown.serial)(key) ?? crash "selection-gestures: a shown key without a serial", place, picked })
}

extend_to : Model, Shown, U64, U64 -> { model : Model, place : [At(U64), NoPlace] }
extend_to = |model, shown, order, place| {
	from = match model.anchor {
		Ok(key) if model.order == order and model.chosen.contains(key) => place_in(shown.keys, key) ?? crash "selection-gestures: the anchor isn't shown"
		_ => last_block(shown, model.chosen).map_ok(|{ first, .. }| first) ?? place
	}
	between = |a, b| (U64.min(a, b)).until(U64.max(a, b) + 1).fold([], |out, at| out.append(at))
	range = between(from, place)
	old = match (model.anchor, model.focus) {
		(Ok(key), Ok(focus)) if model.order == order and model.stands and model.chosen.contains(key) => between(from, focus.place)
		_ => []
	}
	# A row of the old range that isn't selected now is one that an edit made
	# selectable. The blocks go on past it, as past a heading.
	passed = old.keep_if(|at| chosen_at(shown, model.chosen, at) == Free).map(|at| key_at(shown, at))
	as_was = { ..shown, headings: shown.headings.concat(passed) }
	gone = block(as_was, model.chosen, from).concat(block(as_was, model.chosen, place)).map(|at| key_at(shown, at))
	put = range.keep_if(|at| chosen_at(as_was, model.chosen, at) != Heading).map(|at| key_at(shown, at))
	chosen = model.chosen.drop_if(|key| gone.contains(key) or put.contains(key)).concat(put)
	{ model: { chosen, anchor: Ok(key_at(shown, from)), focus: focus_at(shown, place, True), order, stands: True }, place: At(place) }
}

only_at : Model, Shown, U64, U64 -> { model : Model, place : [At(U64), NoPlace] }
only_at = |_, shown, order, place| {
	key = key_at(shown, place)
	{ model: { chosen: [key], anchor: Ok(key), focus: focus_at(shown, place, True), order, stands: True }, place: At(place) }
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

step_from : Model, Shown, U64, Bool -> [Row(U64), Gap(U64), Edge]
step_from = |model, shown, order, extend| {
	block_or = |otherwise| last_block(shown, model.chosen).map_ok(|{ last, .. }| Row(last)) ?? otherwise
	match model.focus {
		Err(None) => block_or(Edge)
		Ok({ key, serial, place, picked }) => {
			now = if ((shown.serial)(key) == Ok(serial)) place_in(shown.keys, key) else Err(NotFound)
			match now {
				Err(_) => if (extend) block_or(Gap(place)) else Gap(place)
				Ok(at) => if shown.headings.contains(key) {
					Gap(at)
				} else if extend and model.order != order {
					block_or(Row(at))
				} else if picked and !model.chosen.contains(key) {
					block_or(Edge)
				} else {
					Row(at)
				}
			}
		}
	}
}

gestured : Model, Gestures.Gesture, Shown, U64 -> { model : Model, place : [At(U64), NoPlace] }
gestured = |model, gesture, shown, order| {
	still = { model, place: NoPlace }
	can = |place| place < shown.keys.len() and !shown.headings.contains(key_at(shown, place))
	match gesture {
		Nothing => { model: { chosen: [], anchor: Err(None), focus: Err(None), order, stands: True }, place: NoPlace }
		Everything => { model: { ..model, stands: False, chosen: model.chosen.drop_if(|key| shown.keys.contains(key)).concat(shown.keys.drop_if(|key| shown.headings.contains(key))) }, place: NoPlace }
		Activate(Focus) => still
		Only(place) | Activate(At(place)) => if (can(place)) only_at(model, shown, order, place) else still
		ToggleFocus => {
			at_focus = match model.focus {
				Ok({ key, serial, picked, .. }) if (shown.serial)(key) == Ok(serial) and (!picked or model.chosen.contains(key)) => place_in(shown.keys, key).map_err(|_| None)
				_ => Err(None)
			}
			place = match at_focus {
				Ok(at) => Ok(at)
				Err(_) => last_block(shown, model.chosen).map_ok(|{ last, .. }| last)
			}
			match place {
				Ok(at) => gestured(model, Toggle(at), shown, order)
				Err(_) => still
			}
		}
		ToggleAlone(place) => if (can(place) and !model.chosen.contains(key_at(shown, place))) only_at(model, shown, order, place) else gestured(model, Toggle(place), shown, order)
		Extend(place) => if (can(place)) extend_to(model, shown, order, place) else still
		Toggle(place) => if (!can(place)) still else {
			key = key_at(shown, place)
			held = model.chosen.contains(key)
			chosen = if (held) model.chosen.drop_if(|other| other == key) else model.chosen.append(key)
			{ model: { chosen, anchor: if (held) Err(None) else Ok(key), focus: focus_at(shown, place, !held), order, stands: True }, place: At(place) }
		}
		Step({ by, extend }) => match walk_to(shown, step_from(model, shown, order, extend), by) {
			Err(None) => still
			Ok(place) => if (extend) extend_to(model, shown, order, place) else only_at(model, shown, order, place)
		}
	}
}

opened_by : Model, Gestures.Gesture, Shown -> [Row(U64), NoRow]
opened_by = |model, gesture, shown| match gesture {
	Activate(At(place)) => match shown.keys.get(place) {
		Ok(key) if !shown.headings.contains(key) => Row(key)
		_ => NoRow
	}
	Activate(Focus) => match model.focus {
		Ok({ key, .. }) if model.chosen.contains(key) and shown.keys.contains(key) => Row(key)
		_ => last_block(shown, model.chosen).map_ok(|{ last, .. }| Row(key_at(shown, last))) ?? NoRow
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
	write : (tb, [Insert(U64), Delete(U64), Return(U64), Turn(U64), Rename(U64, U64), Move(U64, U64)] -> tb),
	follow : (vw, tb, [Same, New(U64)] -> { view : vw, moved : Bool }),
	keys : (vw, tb -> List(U64)),
}

window : { start : U64, count : U64 }
window = { start: 0, count: 5 }

sorted : Kind(Table(U64, Row), View.View(U64, Row, U64))
sorted = {
	list: |view, table| Sorted(view, table),
	rows_of: |table| table,
	begin: |table| TableCore.begin_changes(table),
	close: |table| TableCore.finish_changes(TableCore.followed(table)),
	write: |table, change| match change {
		Insert(key) => table.insert(key, { name: key % 7, heading: False })
		Delete(key) => table.remove(key)
		Return(key) => match table.get(key) {
			Ok(row) => table.remove(key).insert(key, row)
			Err(_) => table
		}
		Turn(key) => table.update(key, |row| { ..row, heading: !row.heading })
		Rename(key, name) | Move(key, name) => table.update(key, |row| { ..row, name: name % 7 })
	},
	follow: |view, table, query| {
		{ view: next, reordered, wrote, .. } = view.follow(table)
		drawn = match query {
			Same => next.draw(table, { query: Same, window, wrote })
			New(asked) => next.draw(table, { query: New({ keep: hides(asked), sort: |_, row| row.name }), window, wrote })
		}
		{ view: drawn.view, moved: reordered or query != Same }
	},
	keys: |view, _| view.keys(),
}

ordered : Kind(OrderedTable(U64, Row), OrderedView.OrderedView(U64, Row))
ordered = {
	list: |view, table| Placed(view, table),
	rows_of: |table| OrderedTableCore.rows_of(table),
	begin: |table| OrderedTableCore.begin_changes(table),
	close: |table| OrderedTableCore.finish_changes(OrderedTableCore.followed(table)),
	write: |table, change| match change {
		Insert(key) => table.insert_at(key, { name: key % 7, heading: False }, if (key % 2 == 0) First else Last)
		Delete(key) => table.remove(key)
		Return(key) => match table.get(key) {
			Ok(row) => table.remove(key).insert_at(key, row, First)
			Err(_) => table
		}
		Turn(key) => table.update(key, |row| { ..row, heading: !row.heading })
		Rename(key, name) => table.update(key, |row| { ..row, name: name % 7 })
		Move(key, other) => table.move(key, if (other % 3 == 0) First else if (other % 3 == 1) Last else After(other))
	},
	follow: |view, table, query| {
		{ view: next, reordered, wrote, .. } = view.follow(table, { drawn: |key| key < 5, ranged: True })
		drawn = match query {
			Same => next.draw(table, { query: Same, window, wrote })
			New(asked) => next.draw(table, { query: New(if (asked == 0) Every else Kept(hides(asked))), window, wrote })
		}
		{ view: drawn.view, moved: reordered or query != Same }
	},
	keys: |view, table| view.keys(table),
}

start_rows : List({ key : U64, row : Row })
start_rows = (0.U64).until(12).fold([], |out, key| out.append({ key, row: { name: key % 7, heading: key % 6 == 5 } }))

shown_of : Kind(tb, vw), tb, vw -> Shown
shown_of = |kind, table, view| {
	rows = (kind.rows_of)(table)
	keys = (kind.keys)(view, table)
	{ keys, headings: rows.to_list().keep_if(|{ row, .. }| row.heading).map(|{ key, .. }| key), serial: |key| TableCore.serial_of(rows, key) }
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

## What an event does: a gesture, the app's own choice of rows, a write, or
## another query.
Act : [Send(Gestures.Gesture), Ask(SelectionCore.Ask(U64)), Write([Insert(U64), Delete(U64), Return(U64), Turn(U64), Rename(U64, U64), Move(U64, U64)]), Query(U64)]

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
		Gesture(Everything) => Send(Everything)
		Gesture(Nothing) => Send(Nothing)
		Open(AtPlace) => Send(Activate(At(at)))
		Open(AtFocus) => Send(Activate(Focus))
		Step(by, extend) => Send(Step({ by, extend }))
		Choose(Select) => Ask(Select(if (key == other) [key] else [key, other]))
		Choose(Add) => Ask(Add([key]))
		Choose(Remove) => Ask(Remove([key]))
		Insert => Write(Insert(key))
		Delete => Write(Delete(key))
		Return => Write(Return(key))
		Turn => Write(Turn(key))
		Rename => Write(Rename(key, other))
		Move => Write(Move(key, other))
		Query => Query(b % 4)
	}
}

step : Kind(tb, vw), List_(tb, vw), Act -> { list : List_(tb, vw), did : [Did({ place : [At(U64), NoPlace], opens : [Row(U64), NoRow] }), NoGesture] }
step = |kind, list, act| {
	{ table, view, order, query, picks, model } = list
	gesture = |wanted| {
		where_ = { list: [3, 1], order }
		{ picks: after, place, opens } = Gestures.apply(picks, wanted, where_, (kind.list)(view, table), selectable)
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
	agree(kind, next.list, Str.inspect(act))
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
	}.Engine.Cells,
)

cells : { sorted : Engine.SelectableTable(_, U64, Row), ordered : Engine.SelectableOrderedTable(_, U64, Row), query : Engine.Cell(_, U64), most : Engine.Cell(_, U64), opened : Engine.Cell(_, Str) }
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
		Query(query) => (9.U64, query, 0.U64)
	}
	"${code.to_str()} ${a.to_str()} ${b.to_str()}"
}

numbers_of : Str -> List(U64)
numbers_of = |text| text.split_on(" ").map(|word| U64.from_str(word) ?? crash "selection-gestures: ${text} is not numbers")

turned : Row -> Row
turned = |row| { ..row, heading: !row.heading }

decided : [OfSorted, OfOrdered], Str -> List(Engine.Write(_))
decided = |which, text| match (numbers_of(text), which) {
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
	Everything => "everything"
	Nothing => "nothing"
	Step({ by, extend }) => "${if (extend) "stretch" else "step"} ${by.to_str()}"
	Activate(Focus) => "open"
	Activate(At(at)) => "open ${at.to_str()}"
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
			["everything"] => Everything
			["nothing"] => Nothing
			["step", n] => Step({ by: by(n), extend: False })
			["stretch", n] => Step({ by: by(n), extend: True })
			["open"] => Activate(Focus)
			["open", at] => Activate(At(place(at)))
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
	# At most so many rows: the first ones by key.
	limited = |chosen, most| if (chosen.len_with_hidden() <= most) Err(Fits) else Ok(chosen.keys_with_hidden().sort_with(|a, b| a.order_relative_to(b)).take_first(most))
	changes = |selection| Runs(
		Engine.handle_by(
			cells.most.signal(),
			|most, chosen| match limited(chosen, most) {
				Ok(keys) => [selection.select(keys)]
				Err(Fits) => []
			},
		),
	)
	body = match which {
		OfSorted => {
			view = { query, plan: |asked| { keep: hides(asked), sort: |_, row| row.name } }
			[
				Engine.selected_in(cells.sorted, view, |{ count, .. }| label("shown", count)),
				label("all", cells.sorted.selection.len_with_hidden()),
				Engine.element("ul", [Engine.test_id("list")], [Engine.table_view(cells.sorted.rows, { query, plan: view.plan, window: all, ranges: Selecting(Engine.row_gestures(cells.sorted, { event: props.event, order: props.order, answer: props.answer, read: props.read, on_change: changes(cells.sorted.selection), on_activate: opens })) }, row_view(cells.sorted.selection.rows()))]),
			]
		}
		OfOrdered => {
			view = { query, keep: hides }
			[
				Engine.selected_in_ordered(cells.ordered, view, |{ count, .. }| label("shown", count)),
				label("all", cells.ordered.selection.len_with_hidden()),
				Engine.element("ul", [Engine.test_id("list")], [Engine.ordered_view_where(cells.ordered.rows, { query, keep: hides, window: all, ranges: Selecting(Engine.row_gestures(cells.ordered, { event: props.event, order: props.order, answer: props.answer, read: props.read, on_change: changes(cells.ordered.selection), on_activate: opens })) }, row_view(cells.ordered.selection.rows()))]),
			]
		}
	}
	Engine.element(
		"main",
		[],
		[
			Engine.element("input", [Engine.test_id("control"), Engine.on("input", Engine.handle(|text| decided(which, text)))], []),
			Engine.element("p", [Engine.test_id("opened"), Engine.attr_s("title", cells.opened.signal())], []),
		].concat(body),
	)
}

Page(st) : { eng : Core.App(st), dom : Dom.Model, sent : U64 }

node_of : Dom.Model, Str -> U64
node_of = |dom, id| Dom.by_attr(dom, "data-testid", id) ?? crash "selection-gestures: no ${id} on the page"

text_of : Dom.Model, Str, Str -> Str
text_of = |dom, id, name| Dom.attr_of(Dom.node(dom, node_of(dom, id)), name)

open_page : [OfSorted, OfOrdered] -> Page(_)
open_page = |which| {
	program = Engine.program_store({ max_inflight: 8 }, || store, || page(which))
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
Tally : { gestures : U64, most : U64, opened : U64, lost : U64 }

no_tally : Tally
no_tally = { gestures: 0, most: 0, opened: 0, lost: 0 }

## What some walks must do, by name. A run whose sessions never do one of
## these fails, so a search that tries nothing can't pass.
goals : Tally -> List({ name : Str, reached : Bool })
goals = |tally| [
	{ name: "50 gestures", reached: tally.gestures >= 50 },
	{ name: "ten rows selected", reached: tally.most >= 10 },
	{ name: "five rows opened", reached: tally.opened >= 5 },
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

run_list : Kind(tb, vw), [OfSorted, OfOrdered], tb, vw, List(Event), Tally -> Tally
run_list = |kind, which, table, view, events, before| {
	begun = { table, view, order: 1, query: 0, picks: SelectionCore.Picks.none((kind.rows_of)(table)), model: { chosen: [], anchor: Err(None), focus: Err(None), order: 0, stands: True } }
	var $list = begun
	var $page = open_page(which)
	var $answer = ""
	var $opened = ""
	var $tally = before
	for event in events {
		act = act_of(event, (kind.keys)($list.view, $list.table).len())
		{ list, did } = step(kind, $list, act)
		$page = played($page, act)
		match did {
			NoGesture => {
				lost = match act {
					Write(_) if list.model.chosen.len() < $list.model.chosen.len() => 1
					_ => 0
				}
				$tally = { ..$tally, lost: $tally.lost + lost }
			}
			Did({ place, opens }) => {
				$tally = { ..$tally, gestures: $tally.gestures + 1, opened: $tally.opened + (if (opens == NoRow) 0 else 1) }
				$answer = match place {
					At(at) => "${$page.sent.to_str()} ${at.to_str()}"
					NoPlace => $page.sent.to_str()
				}
				$opened = match opens {
					Row(key) => "${$opened} ${key.to_str()}"
					NoRow => $opened
				}
			}
		}
		keys = (kind.keys)(list.view, list.table)
		chosen = keys.keep_if(|key| list.model.chosen.contains(key))
		dom = $page.dom
		got = (drawn(dom), text_of(dom, "shown", "title"), text_of(dom, "all", "title"), text_of(dom, "list", "data-answer"), text_of(dom, "opened", "title"))
		wanted = ({ rows: keys, chosen }, chosen.len().to_str(), list.model.chosen.len().to_str(), $answer, $opened)
		if got != wanted {
			crash "selection-gestures: after ${Str.inspect(act)} the page shows ${Str.inspect(got)}, and the rules give ${Str.inspect(wanted)}"
		}
		$tally = { ..$tally, most: U64.max($tally.most, list.model.chosen.len()) }
		$list = list
	}
	limited(which)
	$tally
}

## An app that allows three rows. A range of five leaves three, the page never
## draws a fourth, and the next range starts at a selected row.
limited : [OfSorted, OfOrdered] -> {}
limited = |which| {
	begun = fire(open_page(which), "control", "input", "10 3 0")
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
run = |events| {
	rows = TableCore.with_id(TableCore.watch(Table.from_list(start_rows) ?? Table.empty({})), 1)
	one = run_list(sorted, OfSorted, rows, View.build(rows, { query: { keep: hides(0), sort: |_, row| row.name }, window, limit: 4, site: "gestures" }), events, no_tally)
	steps = OrderedTableCore.with_id(OrderedTableCore.watch(OrderedTableCore.from_list_limit(start_rows, 4) ?? OrderedTable.empty({})), 2)
	run_list(ordered, OfOrdered, steps, OrderedView.build(steps, { filter: Every, window, limit: 4, site: "gestures" }).view, events, one)
}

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
		Fuzz.example({ name: "a-walk", revision: "1", make: || { events: [], seed: 7919317, length: 200 } }),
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

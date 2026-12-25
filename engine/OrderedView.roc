import PosSeq
import TableCore
import View
import OrderedTableCore exposing [OrderedTable]

## A windowed view of an ordered table, kept up to date from the table's
## changes. It is the storage of an `Engine.ordered_view` or
## `Engine.ordered_view_where` site, held by the site apart from the table.
##
## The table holds the order, so a view of every row (`Every`) keeps no
## order of its own: its window is a slice of the table, and mounting,
## scrolling and a rewrite cost the rows drawn, not the table. A filtered
## view (`Kept`) keeps the keys its `keep` lets through in a `PosSeq` of
## their own, in the table's order: a turn removes the keys whose place it
## changed, and the others keep the table's order among themselves. It inserts
## each again beside the table's key before or after it, or by a search
## against the table's order if the view holds neither.
##
## As with a table view, `follow` brings the view up to date and `draw`
## then changes the rows drawn once, for whatever the turn changed (the
## table, the filter, the window), as a comparison of the rows drawn before
## with the window after. A turn that leaves the window's keys as they were
## does not draw: it marks the drawn rows whose row it wrote.
OrderedView(k, v) :: {
	site : Str,
	filter : [Every, Kept({ keep : k, v -> Bool, seq : PosSeq(k) })],
	window : { start : U64, count : U64 },
	shown : List(k),
	count : U64,
	version : U64,
}.{

	## Build a view: a slice of the table for `Every`, or a pass over the
	## table in order with `keep` for `Kept`. `placed` is the rows `keep`
	## was asked of, which the engine counts as evaluations.
	build : OrderedTable(k, v), { filter : [Every, Kept((k, v -> Bool))], window : { start : U64, count : U64 }, limit : U64, site : Str } -> { view : OrderedView(k, v), placed : U64 }
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	build = |table, { filter, window, limit, site }| {
		{ held, placed } = filtered(table, filter, limit)
		view = { site, filter: held, window, shown: [], count: 0, version: OrderedTableCore.version(table) }
		{ view: { ..view, shown: slice_of(view, table, window), count: kept_count(held, table) }, placed }
	}

	## Bring the view up to date with the table, leaving the rows drawn as
	## they were (see `View.follow`, whose answer this mirrors).
	##
	## `Every`: a turn that only wrote rows marks the drawn rows of the keys
	## it wrote. One that changed the order reaches the window if a key it
	## placed was drawn or is now in the window, or the window's first key
	## or length changed: otherwise the window is a run of keys the turn did
	## not place, the same run as before. That costs a lookup of the place
	## of each key placed, never the rows drawn.
	##
	## `Kept`: a key whose row was written and whose place was not is kept
	## where it is, or removed or inserted as `keep` now answers; the keys
	## the turn placed are removed and then inserted again where the table
	## puts them. A change at or before the window's last position reaches
	## the window. A rewrite, missed writes and changes large next to the
	## table build the kept keys again.
	##
	## `drawn` says whether the site draws a row of a key. `reordered` says
	## whether the order of the kept keys differs from the one before,
	## wherever the window is, as `View.follow` does. A view of every row
	## keeps no order to compare, so there it says what the table knows
	## (`OrderedTableCore.reordered`). That costs the turn's changes of the
	## order, so it is asked only if `ranged`, for a view whose order the page
	## hears of. Without, a view of every row answers False.
	follow : OrderedView(k, v), OrderedTable(k, v), { drawn : (k -> Bool), ranged : Bool } -> { view : OrderedView(k, v), how : [Unchanged, Absorbed, Rebuilt([Many, Rewritten, Behind])], placed : U64, reached : Bool, touched : List(k), reordered : Bool, wrote : [NoRow, Rows(Dict(k, [Absent, Was(TableCore.Entry(v))])), EveryRow] }
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	follow = |view, table, { drawn, ranged }|
		if view.version == OrderedTableCore.version(table) {
			{ view, how: Unchanged, placed: 0, reached: False, touched: [], reordered: False, wrote: NoRow }
		} else if view.version != OrderedTableCore.changes_start(table) {
			again(view, table, Behind, EveryRow, ranged)
		} else {
			match OrderedTableCore.entry_changes(table) {
				Rewritten => again(view, table, Rewritten, EveryRow, ranged)
				Keyed(record) => {
					placed_keys = OrderedTableCore.relocated(table)
					if (record.len() + placed_keys.len()) * rebuild_ratio > table.len() + rebuild_floor {
						again(view, table, Many, Rows(record), ranged)
					} else {
						absorbed = absorb(view, table, record, placed_keys, { drawn, ranged })
						{ view: absorbed.view, how: Absorbed, placed: absorbed.placed, reached: absorbed.reached, touched: absorbed.touched, reordered: absorbed.reordered, wrote: Rows(record) }
					}
				}
			}
		}

	## Draw `window` of the view, once, from the rows drawn before (see
	## `View.draw`). `query` is `New(filter)` when the filter changed: the kept
	## keys are built again, in the size of the table, and `placed` counts
	## the rows `keep` was asked of. The view must be up to date with the
	## table first (`follow`).
	draw : OrderedView(k, v), OrderedTable(k, v), { query : [Same, New([Every, Kept((k, v -> Bool))])], window : { start : U64, count : U64 }, wrote : [NoRow, Rows(Dict(k, [Absent, Was(TableCore.Entry(v))])), EveryRow] } -> { view : OrderedView(k, v), changes : List([Left(k), Entered({ key : k, before : [Row(k), End] }), Moved({ key : k, before : [Row(k), End] }), Changed(k)]), placed : U64 }
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	draw = |view, table, { query, window, wrote }|
		if view.version != OrderedTableCore.version(table) {
			crash "internal: OrderedView.draw: follow the table before drawing the view"
		} else {
			{ site, filter, shown, version: at_version, .. } = view
			{ held, placed } = match query {
				Same => { held: filter, placed: 0 }
				New(next) => filtered(table, next, limit_of(filter))
			}
			next = { site, filter: held, window, shown: [], count: kept_count(held, table), version: at_version }
			next_shown = slice_of(next, table, window)
			changes = match wrote {
				NoRow => View.diff(shown, next_shown, |_| False)
				Rows(record) => View.diff(shown, next_shown, |key| record.contains(key))
				EveryRow => View.diff(shown, next_shown, |_| True)
			}
			{ view: { ..next, shown: next_shown }, changes, placed }
		}

	## The keys in the window, in order.
	shown_keys : OrderedView(k, v) -> List(k)
	shown_keys = |view| view.shown

	## The position of `key` in the view, counting from 0, if the view keeps
	## it. The view must be up to date with the table.
	place_of : OrderedView(k, v), OrderedTable(k, v), k -> Try(U64, [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	place_of = |view, table, key| match view.filter {
		Every => table.index_of(key)
		Kept({ seq, .. }) => seq.index_of(key)
	}

	## The keys at each of `windows` of the view's order, whatever window it
	## draws (`Seq.keys_at`). The view must be up to date with the table.
	keys_at : OrderedView(k, v), OrderedTable(k, v), List({ start : U64, count : U64 }) -> { keys : List(List(k)), passed : U64 }
	keys_at = |view, table, windows| match view.filter {
		Every => OrderedTableCore.keys_at(table, windows)
		Kept({ seq, .. }) => seq.keys_at(windows)
	}

	## Which rows of the table the view shows, in some window or other.
	keep_of : OrderedView(k, v) -> (k, v -> Bool)
	keep_of = |view| match view.filter {
		Every => |_, _| True
		Kept({ keep, .. }) => keep
	}

	## The window.
	window_of : OrderedView(k, v) -> { start : U64, count : U64 }
	window_of = |view| view.window

	## The version of the table the view is up to date with.
	version : OrderedView(k, v) -> U64
	version = |view| view.version

	## The number of rows the view keeps: every row of the table, or the
	## rows `keep` lets through, as of the version the view is at.
	len : OrderedView(k, v) -> U64
	len = |view| view.count

	## Every key the view keeps, in order: for the settle check and tests.
	keys : OrderedView(k, v), OrderedTable(k, v) -> List(k)
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	keys = |view, table| match view.filter {
		Every => table.to_list().map(|e| e.key)
		Kept({ seq, .. }) => seq.to_list()
	}

	## What differs between the view and one built from scratch for
	## `filter` and `window` at the table's version, or "": the settle
	## check of an ordered view site.
	drift : OrderedView(k, v), OrderedTable(k, v), [Every, Kept((k, v -> Bool))], { start : U64, count : U64 } -> Str
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	drift = |view, table, filter, window| {
		fresh = OrderedView.build(table, { filter, window, limit: default_limit, site: view.site }).view
		structure = match view.filter {
			Every => ""
			Kept({ seq, .. }) => seq.check()
		}
		if !OrderedTableCore.is_ready(table) {
			"its table was not rearmed when the last writing turn ended"
		} else if view.version != OrderedTableCore.version(table) {
			"it is at version ${view.version.to_str()} of its table, which is at version ${OrderedTableCore.version(table).to_str()}"
		} else if view.window != window {
			"its window is ${Str.inspect(view.window)} but the window's value is ${Str.inspect(window)}"
		} else if !structure.is_empty() {
			"its kept keys are not well formed: ${structure}"
		} else if view.keys(table) != fresh.keys(table) {
			"its kept keys are not those of a view built from scratch: ${Str.inspect(view.keys(table).take_first(40))} against ${Str.inspect(fresh.keys(table).take_first(40))} (first 40)"
		} else if view.shown != fresh.shown {
			"its window is ${Str.inspect(view.shown)} but a view built from scratch shows ${Str.inspect(fresh.shown)}"
		} else if view.count != fresh.count {
			"it counts ${view.count.to_str()} rows kept but a view built from scratch counts ${fresh.count.to_str()}"
		} else {
			""
		}
	}
}

## The chunk size of a filtered view's kept keys.
default_limit : U64
default_limit = 512

## Changes larger than the table's size divided by this, plus the floor,
## are cheaper to build again from (see `View`).
rebuild_ratio : U64
rebuild_ratio = 8

rebuild_floor : U64
rebuild_floor = 64

## The view's filter for the table: no kept keys for `Every`, or the keys
## `keep` lets through in order, with how many rows `keep` was asked of.
filtered : OrderedTable(k, v), [Every, Kept((k, v -> Bool))], U64 -> { held : [Every, Kept({ keep : k, v -> Bool, seq : PosSeq(k) })], placed : U64 }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
filtered = |table, filter, limit| match filter {
	Every => { held: Every, placed: 0 }
	Kept(keep) => {
		kept = table.fold(List.with_capacity(table.len()), |acc, key, row| if (keep(key, row)) acc.append(key) else acc)
		{ held: Kept({ keep, seq: PosSeq.from_list(kept, limit) }), placed: table.len() }
	}
}

## The chunk size of a filter's kept keys.
limit_of : [Every, Kept({ keep : k, v -> Bool, seq : PosSeq(k) })] -> U64
limit_of = |held| match held {
	Every => default_limit
	Kept({ seq, .. }) => seq.limit_of()
}

## How many rows a filter keeps.
kept_count : [Every, Kept({ keep : k, v -> Bool, seq : PosSeq(k) })], OrderedTable(k, v) -> U64
kept_count = |held, table| match held {
	Every => table.len()
	Kept({ seq, .. }) => seq.len()
}

## The keys of `window` of the view.
slice_of : OrderedView(k, v), OrderedTable(k, v), { start : U64, count : U64 } -> List(k)
slice_of = |view, table, window| match view.filter {
	Every => OrderedTableCore.slice_keys(table, window)
	Kept({ seq, .. }) => seq.slice(window)
}

## What `follow` answers when it builds the view again, for the reason
## `why`. A view of every row that missed writes can't tell what they did.
again : OrderedView(k, v), OrderedTable(k, v), [Many, Rewritten, Behind], [NoRow, Rows(Dict(k, [Absent, Was(TableCore.Entry(v))])), EveryRow], Bool -> { view : OrderedView(k, v), how : [Unchanged, Absorbed, Rebuilt([Many, Rewritten, Behind])], placed : U64, reached : Bool, touched : List(k), reordered : Bool, wrote : [NoRow, Rows(Dict(k, [Absent, Was(TableCore.Entry(v))])), EveryRow] }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
again = |view, table, why, wrote, ranged| {
	before = view.filter
	next = rebuilt(view, table)
	reordered = match (before, next.view.filter) {
		(Kept(old), Kept(new)) => ranged and !old.seq.same_keys(new.seq)
		_ => ranged and (why == Behind or OrderedTableCore.reordered(table))
	}
	{ view: next.view, how: Rebuilt(why), placed: next.placed, reached: True, touched: [], reordered, wrote }
}

## The view built again at the table's version, its rows drawn left as
## they were.
rebuilt : OrderedView(k, v), OrderedTable(k, v) -> { view : OrderedView(k, v), placed : U64 }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
rebuilt = |view, table| {
	{ site, filter, window, shown, .. } = view
	{ held, placed } = match filter {
		Every => { held: Every, placed: 0 }
		Kept({ keep, seq }) => filtered(table, Kept(keep), seq.limit_of())
	}
	{ view: { site, filter: held, window, shown, count: kept_count(held, table), version: OrderedTableCore.version(table) }, placed }
}

absorb : OrderedView(k, v), OrderedTable(k, v), Dict(k, [Absent, Was(TableCore.Entry(v))]), List(k), { drawn : (k -> Bool), ranged : Bool } -> { view : OrderedView(k, v), reached : Bool, touched : List(k), reordered : Bool, placed : U64 }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
absorb = |view, table, record, placed_keys, { drawn, ranged }| match view {
	# Taken apart by `match`, so the kept keys stay uniquely held and change
	# in place (destructure-sharing; see design.md's compiler limitations).
	{ site, filter, window, shown, .. } => {
		window_end = window.start + window.count.min(U64.highest - window.start)
		now_version = OrderedTableCore.version(table)
		written = record.fold([], |acc, key, _| acc.append(key))
		match filter {
			Every => {
				reached =
					if placed_keys.is_empty() {
						False
					} else {
						total = table.len()
						now_len = window.count.min(total - window.start.min(total))
						now_first = OrderedTableCore.slice_keys(table, { start: window.start, count: 1 }).first()
						placed_keys.any(
							|key|
								drawn(key)
									or (
										match table.index_of(key) {
											Ok(at_index) => at_index >= window.start and at_index < window_end
											Err(Missing) => False
										}
									),
						)
							or now_len != shown.len()
							or now_first != shown.first()
					}
				{
					view: { site, filter: Every, window, shown, count: table.len(), version: now_version },
					reached,
					touched: if (reached) [] else written.keep_if(drawn),
					reordered: ranged and OrderedTableCore.reordered(table),
					placed: 0,
				}
			}
			Kept({ keep, seq }) => {
				# Deduplicate in move order so reinserted neighbours stay adjacent
				# for `beside` instead of following hash order from `Set.to_list`.
				var $moving = Set.empty()
				var $ordered_moving = []
				for key in placed_keys {
					if !$moving.contains(key) {
						$moving = $moving.insert(key)
						$ordered_moving = $ordered_moving.append(key)
					}
				}
				moving = $moving
				ordered_moving = $ordered_moving
				reaches = |seq_now, key| match seq_now.index_of(key) {
					Ok(at_index) => at_index < window_end
					Err(Missing) => False
				}
				# The keys the turn placed leave first, so the keys left are in
				# the table's order and a search against it finds each place.
				var $reached = False
				var $reordered = False
				# The keys that leave to be placed again, each with the key it
				# followed: the order is the old one exactly when no key enters
				# or leaves and each of them follows that key again.
				var $stood = []
				for key in ordered_moving {
					if seq.contains(key) {
						$stood = $stood.append((key, key_before(seq, key)))
					}
				}
				var $seq = seq
				for (key, _) in $stood {
					$reached = $reached or reaches($seq, key)
					$seq = $seq.remove(key)
				}
				var $placed = 0
				var $touched = []
				for key in written {
					if !moving.contains(key) {
						now = match table.get(key) {
							Ok(row) => {
								$placed = $placed + 1
								keep(key, row)
							}
							Err(Missing) => False
						}
						was = $seq.contains(key)
						if was and now {
							if drawn(key) {
								$touched = $touched.append(key)
							}
						} else if was {
							$reached = $reached or reaches($seq, key)
							$seq = $seq.remove(key)
							$reordered = True
						} else if now {
							$seq = placed_in($seq, table, key)
							$reordered = True
							$reached = $reached or reaches($seq, key)
						}
					}
				}
				var $again = 0
				for key in ordered_moving {
					match table.get(key) {
						Ok(row) => {
							$placed = $placed + 1
							if keep(key, row) {
								$seq = placed_in($seq, table, key)
								$again = $again + 1
								$reached = $reached or reaches($seq, key)
							}
						}
						Err(Missing) => {}
					}
				}
				$reordered = $reordered or $again != $stood.len()
				var $i = 0
				while !$reordered and $i < $stood.len() {
					(key, followed) = $stood.get($i) ?? crash "internal: OrderedView.absorb: index"
					$reordered = !$seq.contains(key) or key_before($seq, key) != followed
					$i = $i + 1
				}
				{
					view: { site, filter: Kept({ keep, seq: $seq }), window, shown, count: $seq.len(), version: now_version },
					reached: $reached,
					touched: if ($reached) [] else $touched,
					reordered: $reordered,
					placed: $placed,
				}
			}
		}
	}
}

## Insert `key` where the table has it. The other keys are in the table's
## order.
placed_in : PosSeq(k), OrderedTable(k, v), k -> PosSeq(k) where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
placed_in = |seq, table, key| match beside(seq, table, key) {
	Found(place) => seq.insert(key, place)
	Unknown => seq.insert_by(key, |other| OrderedTableCore.compare_order(table, other, key) == Before)
}

## Where `key` goes, if the table's key just before or after it is in the
## sequence. One of them is, for all but one of the rows that move together,
## from the first to the last or the other way round. Otherwise the place has to
## be searched, which looks up the places of two keys at every step.
beside : PosSeq(k), OrderedTable(k, v), k -> [Found([First, Last, Before(k), After(k)]), Unknown] where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
beside = |seq, table, key| match table.neighbours(key) {
	Ok({ before: Err(First), .. }) => Found(First)
	Ok({ before: Ok(above), .. }) if seq.contains(above) => Found(After(above))
	Ok({ after: Err(Last), .. }) => Found(Last)
	Ok({ after: Ok(below), .. }) if seq.contains(below) => Found(Before(below))
	_ => Unknown
}

## The key just before `key`, which the sequence holds.
key_before : PosSeq(k), k -> Try(k, [First]) where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
key_before = |seq, key| match seq.neighbours(key) {
	Ok({ before, .. }) => before
	Err(Missing) => crash "internal: OrderedView.key_before: a key the view does not keep"
}

## A view of every row follows moves and inserts with one change of the
## rows drawn, marks a written row it draws, and leaves the window alone for
## a change after it.
expect {
	start = OrderedTableCore.begin_changes(OrderedTableCore.from_list_limit([0.U64, 1, 2, 3, 4, 5, 6, 7].map(|k| { key: k, row: k }), 4)?)
	built = OrderedView.build(start, { filter: Every, window: { start: 0, count: 4 }, limit: 4, site: "ordered expect" }).view
	drawn = |key| key < 4
	moved = start.move(3, First)
	after_move = built.follow(moved, { drawn, ranged: True })
	drawn_move = after_move.view.draw(moved, { query: Same, window: { start: 0, count: 4 }, wrote: after_move.wrote })
	valued = start.update(2, |row| row + 10)
	after_value = built.follow(valued, { drawn, ranged: True })
	later = start.move(6, Last)
	after_later = built.follow(later, { drawn, ranged: True })
	actual =
		\\move: ${Str.inspect(after_move.reached)} ${Str.inspect(drawn_move.changes)}
		\\value: ${Str.inspect(after_value.reached)} ${Str.inspect(after_value.touched)}
		\\later: ${Str.inspect(after_later.reached)} ${Str.inspect(after_later.touched)}
	expected =
		\\move: True [Moved({ before: Row(0), key: 3 })]
		\\value: False [2]
		\\later: False []
	actual == expected
}

## A filtered view keeps the kept keys in the table's order through moves,
## inserts, removals and rows that enter and leave the filter, equal to a
## view built from scratch.
expect {
	start = OrderedTableCore.begin_changes(OrderedTableCore.from_list_limit([0.U64, 1, 2, 3, 4, 5, 6, 7, 8, 9].map(|k| { key: k, row: k }), 4)?)
	even = |_key, row| row % 2 == 0
	built = OrderedView.build(start, { filter: Kept(even), window: { start: 0, count: 3 }, limit: 4, site: "ordered expect" }).view
	wrote = start.move(8, First).insert_at(12, 12, After(3)).remove(4).update(5, |row| row + 1).update(0, |row| row + 1).move(1, Last)
	followed = built.follow(wrote, { drawn: |key| key == 0 or key == 2 or key == 4, ranged: True })
	drawn = followed.view.draw(wrote, { query: Same, window: { start: 0, count: 3 }, wrote: followed.wrote })
	actual =
		\\keys: ${Str.inspect(followed.view.keys(wrote))}
		\\shown: ${Str.inspect(drawn.view.shown_keys())}
		\\drift: ${Str.inspect(drawn.view.drift(wrote, Kept(even), { start: 0, count: 3 }))}
	expected =
		\\keys: [8, 2, 12, 5, 6]
		\\shown: [8, 2, 12]
		\\drift: "its table was not rearmed when the last writing turn ended"
	actual == expected
}

## `reordered` says that a key the view keeps entered, left or changed
## places, however the view takes the changes and wherever its window is.
## Written rows that stay kept leave the order alone, few or all of them, and
## so does a move past rows the view does not keep. A view of every row asks
## the table, which knows it too when moves are taken back, before or after
## the rows are rewritten, and when they are too many to name.
expect {
	start = OrderedTableCore.begin_changes(OrderedTableCore.from_list_limit(upto(200), 8)?)
	keep = |_, row| row % 2 == 0
	reordered = |filter, table| {
		view = OrderedView.build(start, { filter, window: { start: 0, count: 2 }, limit: 8, site: "ordered expect" }).view
		view.follow(table, { drawn: |key| key < 2, ranged: True }).reordered
	}
	tables = [
		start,
		start.update(150, |row| row + 2),
		start.update(150, |row| row + 1),
		start.move(150, Last),
		start.move(151, Last),
		start.insert_at(300, 300, Last),
		start.remove(150),
		upto(80).fold(start, |acc, { key, .. }| acc.remove(key + 100)),
		start.update_all(|_, row| row),
		start.update_all(|_, row| row).move(150, Last),
		start.move(150, Last).update_all(|_, row| row),
		upto(80).fold(start, |acc, { key, .. }| acc.update(key, |row| row + 2)),
		start.move(150, After(151)),
		start.move(150, Last).move(150, Before(151)),
		start.remove(150).insert_at(150, 150, Before(151)),
		start.remove(150).insert_at(400, 400, Before(151)),
		start.insert_at(300, 300, First).remove(300),
		start.move(150, First).move(149, Last).move(149, After(148)).move(150, Before(151)),
		start.move(150, First).move(149, Last).move(149, After(148)).move(150, Before(149)),
		start.move(150, First).update_all(|_, row| row).move(150, After(149)),
		upto(80).fold(start, |acc, { key, .. }| acc.move(key + 100, First).move(key + 100, Before(key + 101))),
		upto(80).fold(start, |acc, { key, .. }| acc.move(key + 100, First)).replace_all(start),
		start.replace_all(start.move(150, Last)).update_all(|_, row| row),
		start.insert_at(300, 300, Last).insert_at(301, 301, Last),
		start.remove(198).remove(199),
		start.move(150, Last).replace_all(start),
		start.move(150, Last).replace_all(start.move(150, Last)),
	]
	(tables.map(|table| reordered(Every, table)), tables.map(|table| reordered(Kept(keep), table)))
		== (
			[False, False, False, True, True, True, True, True, False, True, True, False, True, False, False, True, False, False, True, False, False, False, True, True, True, False, True],
			[False, False, True, True, False, True, True, True, False, True, True, False, False, False, False, True, False, False, False, False, False, False, True, True, True, False, True],
		)
}

## `n` rows, each its own key.
upto : U64 -> List({ key : U64, row : U64 })
upto = |n| {
	var $out = List.with_capacity(n)
	for key in 0.U64..<n {
		$out = $out.append({ key, row: key })
	}
	$out
}

## Rows that move together are placed beside each other, in the order in which
## the turn moved them, and so are those that an undo moves back. Only the first
## can need a search, if the view hides the row beside it, as it does here at the
## end, before 20 and where the rows came from.
expect {
	hides = |key| key % 5 == 4
	moved = [10.U64, 11, 12, 13]
	start = OrderedTableCore.begin_changes(OrderedTableCore.from_list_limit(upto(40), 8)?)
	searches = |table| {
		placed = OrderedTableCore.relocated(table)
		stays = PosSeq.from_list(table.fold([], |keys, key, _| if (hides(key) or placed.contains(key)) keys else keys.append(key)), 8)
		{ seq, unknown } = placed.fold(
			{ seq: stays, unknown: 0.U64 },
			|{ seq: held, unknown: so_far }, key| { seq: placed_in(held, table, key), unknown: if (beside(held, table, key) == Unknown) so_far + 1 else so_far },
		)
		if (placed.len() == moved.len() and seq.to_list() == table.fold([], |keys, key, _| if (hides(key)) keys else keys.append(key))) Ok(unknown) else Err(Misplaced)
	}
	actual = [First, Last, Before(20), After(20)].map(
		|place| {
			dropped = moved.fold(start, |table, key| table.move(key, place))
			undone = OrderedTableCore.begin_changes(OrderedTableCore.finish_changes(dropped)).apply(dropped.inverse() ?? [])
			(searches(dropped), searches(undone))
		},
	)
	actual == [(Ok(0), Ok(1)), (Ok(1), Ok(1)), (Ok(1), Ok(1)), (Ok(0), Ok(1))]
}

## Absorbing a move of many rows keeps them in move order and produces the
## table's exact filtered sequence even when duplicates appear in `placed_keys`.
expect {
	hides = |key| key % 5 == 4
	start = OrderedTableCore.begin_changes(OrderedTableCore.from_list_limit(upto(40), 8)?)
	moved = [10.U64, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24]
	dropped = moved.fold(start, |table, key| table.move(key, Before(35)))
	built = OrderedView.build(start, { filter: Kept(|key, _| !hides(key)), window: { start: 0, count: 40 }, limit: 8, site: "test" })
	followed = OrderedView.follow(built.view, dropped, { drawn: |_| True, ranged: True })
	expected = dropped.fold([], |keys, key, _| if (hides(key)) keys else keys.append(key))
	OrderedView.keys(followed.view, dropped) == expected and followed.reordered
}

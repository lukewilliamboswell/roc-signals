import Reconcile
import Seq
import TableCore exposing [Table]

## A filtered, sorted, windowed view of a table, kept up to date from
## the table's changes, never by filtering, sorting or comparing
## the whole table again. It is the storage of an `Engine.table_view` site.
##
## A view holds the ordered keys of the rows that pass `keep`, each with the
## sort value it was placed by (`Seq`), the window (`start`, `count`) and the
## entries of the rows drawn: what the window showed when it was last drawn.
## The view's state is owned by the site that holds it, apart from the table.
##
## A site brings a view up to date in two steps. `follow` reads the table's
## changes. For each written key it computes the key's place under the old row
## (from the changes) and under the new row (from the table). If both are the
## same place, nothing in the sequence is touched. Otherwise the key is removed
## and reinserted: a binary search over the chunks and within one chunk, and a
## move within the chunk. The rows drawn are left as they were. `draw` then
## changes them, once, for whatever the turn changed (the table, the query, the
## window): its changes are a diff of the rows drawn before against the window
## now, which costs the two windows. A site that finds no write at or before
## its window's last row, and the same query and window, does not draw.
##
## Rows are ordered by `sort`'s own `order_relative_to`; ties where two sort
## values compare `Same` are broken by the table's monotonic entry serial, so
## the order is total by construction and two equal sort values never poison.
View(k, v, s) :: {
	site : Str,
	query : { keep : k, v -> Bool, sort : k, v -> s },
	seq : Seq(k, s),
	window : { start : U64, count : U64 },
	shown : List({ sort : s, serial : U64, key : k }),
	version : U64,
}.{

	## Build a view from scratch, in the size of the table: a pass to filter
	## and a sort of what is kept. `limit` is the chunk size of the ordered
	## keys (see `Seq`). The construction site is retained only for contract
	## diagnostics, so rebuilds and incremental insertions name the same site.
	build : Table(k, v), { query : { keep : k, v -> Bool, sort : k, v -> s }, window : { start : U64, count : U64 }, limit : U64, site : Str } -> View(k, v, s)
		where [s.order_relative_to : s, s -> [Before, Same, After]]
	build = |table, { query, window, limit, site }| {
		seq = scratch(table, query, limit)
		{ site, query, seq, window, shown: seq.slice(window), version: TableCore.version(table) }
	}

	## Bring the ordered keys up to date with the table, leaving the rows
	## drawn as they were: `draw` changes those, once the site knows the
	## query and the window the turn leaves.
	##
	## The view absorbs the changes when it has seen exactly the version the
	## changes start at and the changes are small next to the table. It builds
	## its ordered keys again when the changes are large (`Many`), when a bulk
	## write replaced the rows (`Rewritten`), or when it has missed writes
	## (`Behind`), as design.md's "Tables and views" states: a view that has
	## not seen exactly the count the changes start from builds again. The
	## engine's site reaches every view in the pass of each turn that writes
	## its table, so it never meets `Behind`; `Core.settled` checks a view's
	## version after every step and reports one that fell behind. `how` says
	## which case applied, for tests of this module.
	##
	## `placed` counts the rows whose place was worked out with the query's
	## `keep` and `sort`: two for each written key it absorbed (its row
	## before and after), or every row of the table for a rebuild. The engine
	## counts each as one evaluation.
	##
	## `reached` says whether the rows drawn may no longer be the window: a
	## rebuild, or a row that entered, left or moved at or before the
	## window's last row. The site then draws. When it does not, `touched`
	## are the rows drawn whose row was written in place, which it marks.
	## `wrote` is what `draw` needs of the changes: which rows were written.
	##
	## `reordered` says whether the order of the view differs from the one
	## before, wherever the window is: whether a key entered, left or
	## changed places. A row that is written, placed again or part of a
	## rebuild and comes out between the same rows is not a new order.
	## Finding out costs an absorbed key placed again two lookups, and a
	## rebuild a pass over the ordered keys to the first that differs.
	follow : View(k, v, s), Table(k, v) -> { view : View(k, v, s), how : [Unchanged, Absorbed, Rebuilt([Many, Rewritten, Behind])], placed : U64, reached : Bool, touched : List(k), reordered : Bool, wrote : [NoRow, Rows(Dict(k, [Absent, Was(TableCore.Entry(v))])), EveryRow] }
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
	follow = |view, table|
		if view.version == TableCore.version(table) {
			{ view, how: Unchanged, placed: 0, reached: False, touched: [], reordered: False, wrote: NoRow }
		} else if view.version != TableCore.changes_start(table) {
			again(view, table, Behind, EveryRow)
		} else {
			match TableCore.entry_changes(table) {
				Rewritten => again(view, table, Rewritten, EveryRow)
				Keyed(record) =>
					if record.len() * rebuild_ratio > table.len() + rebuild_floor {
						again(view, table, Many, Rows(record))
					} else {
						absorbed = absorb(view, table, record)
						{ view: absorbed.view, how: Absorbed, placed: absorbed.placed, reached: absorbed.reached, touched: absorbed.touched, reordered: absorbed.reordered, wrote: Rows(record) }
					}
			}
		}

	## Draw `window` of the view: the one change of the rows drawn that a
	## turn makes, whatever it changed. The changes say which rows left,
	## which entered and where, which moved, and which of the rows drawn
	## before and after had their row written (`wrote`, from `follow`).
	## Applied in order to the rows drawn before, they give the window. A
	## row drawn before and after is never in `Left` or `Entered`, so it
	## keeps what is its own.
	##
	## `query` is `New` when the filter or the order changed: the ordered
	## keys are then built again, in the size of the table. The view must be
	## up to date with the table first (`follow`). With the same query the
	## cost is a pass over the chunk sizes and the two windows.
	draw : View(k, v, s), Table(k, v), { query : [Same, New({ keep : k, v -> Bool, sort : k, v -> s })], window : { start : U64, count : U64 }, wrote : [NoRow, Rows(Dict(k, [Absent, Was(TableCore.Entry(v))])), EveryRow] } -> { view : View(k, v, s), changes : List([Left(k), Entered({ key : k, before : [Row(k), End] }), Moved({ key : k, before : [Row(k), End] }), Changed(k)]) }
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
	draw = |view, table, { query: asked, window, wrote }|
		if view.version != TableCore.version(table) {
			crash "internal: View.draw: follow the table before drawing the view"
		} else {
			{ site, query: held, seq: old_seq, shown, version: held_version, .. } = view
			(query, seq) = match asked {
				Same => (held, old_seq)
				New(next) => (next, scratch(table, next, old_seq.limit_of()))
			}
			next_shown = seq.slice(window)
			changes = match wrote {
				NoRow => window_changes(shown.map(|e| e.key), next_shown.map(|e| e.key), |_| False)
				Rows(record) => window_changes(shown.map(|e| e.key), next_shown.map(|e| e.key), |key| record.contains(key))
				EveryRow => window_changes(shown.map(|e| e.key), next_shown.map(|e| e.key), |_| True)
			}
			{ view: { site, query, seq, window, shown: next_shown, version: held_version }, changes }
		}

	## The position of `key` in the view, counting from 0, if the view keeps
	## it. The view must be up to date with the table.
	place_of : View(k, v, s), Table(k, v), k -> Try(U64, [Missing])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
	place_of = |view, table, key| {
		{ keep, sort } = view.query
		match TableCore.entry_get(table, key) {
			Ok({ row, serial }) if keep(key, row) => view.seq.index_of({ sort: sort(key, row), serial }, |a, b| a.order_relative_to(b))
			_ => Err(Missing)
		}
	}

	## The rows just before and just after `key` in the view, as their keys,
	## sort values and serials: what giving a row a place between two others
	## needs. The view must be up to date with the table, and `key` must be in
	## it. Costs a lookup and two binary searches.
	neighbours : View(k, v, s), Table(k, v), k -> { before : Try({ sort : s, serial : U64, key : k }, [First]), after : Try({ sort : s, serial : U64, key : k }, [Last]) }
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
	neighbours = |view, table, key| {
		{ keep, sort } = view.query
		{ row, serial } = match TableCore.entry_get(table, key) {
			Ok(entry) => entry
			Err(Missing) => crash "internal: View.neighbours: the key has no row"
		}
		if view.version != TableCore.version(table) or !keep(key, row) {
			crash "internal: View.neighbours: the view is behind the table, or the row is not in it"
		} else {
			view.seq.neighbours({ sort: sort(key, row), serial }, |a, b| a.order_relative_to(b))
		}
	}

	## The keys in the window, in order.
	shown_keys : View(k, v, s) -> List(k)
	shown_keys = |view| view.shown.map(|e| e.key)

	## The keys at each of `windows` of the view's order, whatever window it
	## draws (`Seq.keys_at`). The view must be up to date with the table.
	keys_at : View(k, v, s), List({ start : U64, count : U64 }) -> { keys : List(List(k)), passed : U64 }
	keys_at = |view, windows| view.seq.keys_at(windows)

	## Every key in the view, in order: for tests.
	keys : View(k, v, s) -> List(k)
	keys = |view| view.seq.to_list().map(|e| e.key)

	## Which rows of the table the view shows, in some window or other.
	keep_of : View(k, v, s) -> (k, v -> Bool)
	keep_of = |view| view.query.keep

	## The window: the position of its first row and how many rows it holds.
	window_of : View(k, v, s) -> { start : U64, count : U64 }
	window_of = |view| view.window

	## The version of the table the view is up to date with.
	version : View(k, v, s) -> U64
	version = |view| view.version

	## The number of rows that pass the filter.
	len : View(k, v, s) -> U64
	len = |view| view.seq.len()

	## The number of chunks holding the ordered keys, for measuring.
	chunk_count : View(k, v, s) -> U64
	chunk_count = |view| view.seq.chunk_count()

	## The changes that turn the rows drawn `old` into `new`, marking the
	## rows in both that `is_changed` (see `window_changes`). An ordered
	## view, which keeps no sort values, draws its window with this too.
	diff : List(k), List(k), (k -> Bool) -> List([Left(k), Entered({ key : k, before : [Row(k), End] }), Moved({ key : k, before : [Row(k), End] }), Changed(k)])
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	diff = |old, new, is_changed| window_changes(old, new, is_changed)

	## Apply window changes to a list of keys: the oracle a test holds the
	## changes to, and what the engine does to its rows.
	apply_changes : List(k), List([Left(k), Entered({ key : k, before : [Row(k), End] }), Moved({ key : k, before : [Row(k), End] }), Changed(k)]) -> List(k)
		where [k.is_eq : k, k -> Bool]
	apply_changes = |start_keys, changes| changes.fold(
		start_keys,
		|current, change| match change {
			Left(key) => current.drop_if(|x| x == key)
			Entered({ key, before }) => place(current, key, before)
			Moved({ key, before }) => place(current.drop_if(|x| x == key), key, before)
			Changed(_) => current
		},
	)
}

## Changes larger than the table's size divided by this, plus the floor, are
## cheaper to rebuild from than to absorb: absorbing costs a search and a
## move in the ordered keys for each written row, and rebuilding one pass
## over the table and one sort. The table's size is what a rebuild costs,
## however few of its rows the view keeps.
rebuild_ratio : U64
rebuild_ratio = 8

rebuild_floor : U64
rebuild_floor = 64

place : List(k), k, [Row(k), End] -> List(k) where [k.is_eq : k, k -> Bool]
place = |keys, key, before| match before {
	End => keys.append(key)
	Row(anchor) =>
		match keys.find_first_index(|x| x == anchor) {
			Ok(at) =>
				match keys.insert(at, key) {
					Ok(placed) => placed
					Err(_) => crash "internal: View.place: index"
				}
			Err(_) => crash "internal: View.place: the anchor row is not in the window"
		}
}

## Compare two places by their sort value's `order_relative_to`, breaking ties
## by table entry serial.
compare_place : { sort : s, serial : U64 }, { sort : s, serial : U64 } -> [Before, Same, After]
	where [s.order_relative_to : s, s -> [Before, Same, After]]
compare_place = |left, right| match left.sort.order_relative_to(right.sort) {
	Same =>
		if left.serial < right.serial {
			Before
		} else if left.serial > right.serial {
			After
		} else {
			Same
		}
	other => other
}

## The ordered entries of the rows that pass the query's filter.
scratch : Table(k, v), { keep : k, v -> Bool, sort : k, v -> s }, U64 -> Seq(k, s)
	where [s.order_relative_to : s, s -> [Before, Same, After]]
scratch = |table, { keep, sort }, limit| {
	kept = TableCore.fold_entries(
		table,
		List.with_capacity(table.len()),
		|acc, key, { row, serial }| if (keep(key, row)) acc.append({ sort: sort(key, row), serial, key }) else acc,
	)
	sorted = kept.sort_with(|a, b| compare_place({ sort: a.sort, serial: a.serial }, { sort: b.sort, serial: b.serial }))
	Seq.from_sorted(sorted, limit)
}

## What `follow` answers when it builds the ordered keys again, for the
## reason `why`.
again : View(k, v, s), Table(k, v), [Many, Rewritten, Behind], [NoRow, Rows(Dict(k, [Absent, Was(TableCore.Entry(v))])), EveryRow] -> { view : View(k, v, s), how : [Unchanged, Absorbed, Rebuilt([Many, Rewritten, Behind])], placed : U64, reached : Bool, touched : List(k), reordered : Bool, wrote : [NoRow, Rows(Dict(k, [Absent, Was(TableCore.Entry(v))])), EveryRow] }
	where [k.is_eq : k, k -> Bool, s.order_relative_to : s, s -> [Before, Same, After]]
again = |view, table, why, wrote| {
	before = view.seq
	next = resorted(view, table)
	{ view: next, how: Rebuilt(why), placed: table.len(), reached: True, touched: [], reordered: !before.same_keys(next.seq), wrote }
}

## The view with its ordered keys built again from the table, at the table's
## version. The rows drawn are left as they were.
resorted : View(k, v, s), Table(k, v) -> View(k, v, s)
	where [s.order_relative_to : s, s -> [Before, Same, After]]
resorted = |view, table| {
	{ site, query, seq: old_seq, window, shown, .. } = view
	{ site, query, seq: scratch(table, query, old_seq.limit_of()), window, shown, version: TableCore.version(table) }
}

absorb : View(k, v, s), Table(k, v), Dict(k, [Absent, Was(TableCore.Entry(v))]) -> { view : View(k, v, s), reached : Bool, touched : List(k), reordered : Bool, placed : U64 }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
absorb = |view, table, record| {
	{ site, query, seq, window, shown, .. } = view
	{ keep, sort } = query
	compare = |a, b| a.order_relative_to(b)
	full = shown.len() >= window.count
	first = shown.first()
	last = shown.last()
	# A change at or before the window's last row shifts or changes the
	# window; one after it cannot, unless the window is not full.
	reaches_window = |at| if (full)
		match last {
			Ok(boundary) => compare_place(at, { sort: boundary.sort, serial: boundary.serial }) != After
			Err(_) => True
		}
	else
		True
	in_window = |at| match (first, last) {
		(Ok(low), Ok(high)) => compare_place({ sort: low.sort, serial: low.serial }, at) != After and compare_place(at, { sort: high.sort, serial: high.serial }) != After
		_ => False
	}
	placed = |key, { row, serial }| if (keep(key, row)) Placed({ sort: sort(key, row), serial }) else Out
	# Loops over the written keys, not folds whose state was a record
	# holding the ordered keys: under Boxy that state reached each step
	# shared, so every placement copied the chunk it changed and the list
	# of chunks, a cost in the table's size (roc-lang/roc#13624; the
	# keyed-turn scaling gate holds it).
	#
	# The first reads where each key stands before any of them moves. With
	# no key entering or leaving, the order is the old one exactly when each
	# key placed again still follows the key it followed.
	var $reordered = False
	var $touched = []
	var $placed = 0
	var $steps = []
	for (key, before) in record.to_list() {
		(old, was) = match before {
			Was(entry) => (placed(key, entry), 1)
			Absent => (Out, 0)
		}
		(new, is) = match TableCore.entry_get(table, key) {
			Ok(entry) => (placed(key, entry), 1)
			Err(Missing) => (Out, 0)
		}
		$placed = $placed + was + is
		match (old, new) {
			(Placed(a), Placed(b)) =>
				if compare_place(a, b) == Same {
					if in_window(b) {
						$touched = $touched.append(key)
					}
				} else {
					$steps = $steps.append({ key, old, new, follows: if ($reordered) Err(First) else key_before(seq, a, compare) })
				}
			(Out, Out) => {}
			_ => {
				$steps = $steps.append({ key, old, new, follows: Err(First) })
				$reordered = True
			}
		}
	}
	var $seq = seq
	var $moved = False
	# Counted, because a loop over a list allocates once, also over none.
	var $i = 0
	while $i < $steps.len() {
		{ key, old, new, .. } = $steps.get($i) ?? crash "internal: View.absorb: step index"
		$i = $i + 1
		match old {
			Placed(a) => {
				$seq = $seq.remove(a, compare, site)
				$moved = $moved or reaches_window(a)
			}
			Out => {}
		}
		match new {
			Placed(b) => {
				$seq = $seq.insert({ sort: b.sort, serial: b.serial, key }, compare, site)
				$moved = $moved or reaches_window(b)
			}
			Out => {}
		}
	}
	var $j = 0
	while !$reordered and $j < $steps.len() {
		$reordered = match $steps.get($j) {
			Ok({ new: Placed(at), follows, .. }) => key_before($seq, at, compare) != follows
			_ => True
		}
		$j = $j + 1
	}
	{ view: { site, query, seq: $seq, window, shown, version: TableCore.version(table) }, reached: $moved, touched: if ($moved) [] else $touched, reordered: $reordered, placed: $placed }
}

## The key just before the one held at `at`.
key_before : Seq(k, s), { sort : s, serial : U64 }, (s, s -> [Before, Same, After]) -> Try(k, [First])
key_before = |seq, at, compare| seq.neighbours(at, compare).before.map_ok(|e| e.key)

## The changes that turn the window `old` into `new`: `Left` for rows that
## left, then `Entered` and `Moved` from the first row to the last, each placed
## before the next row that stays put (or at the end), then `Changed` for rows
## in both windows that `is_changed`. Rows that enter together are therefore
## created in the view's order, as the rows of a mount are. Rows on a longest
## increasing run of the old order stay put, so a row moving within the window
## is one `Moved`. Costs the size of the two windows.
window_changes : List(k), List(k), (k -> Bool) -> List([Left(k), Entered({ key : k, before : [Row(k), End] }), Moved({ key : k, before : [Row(k), End] }), Changed(k)])
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
window_changes = |old, new, is_changed| {
	# The rows that both windows start with and end with stay put. A turn
	# that changes rows where they are has no other row.
	shorter = if (old.len() < new.len()) old.len() else new.len()
	var $front = 0.U64
	while $front < shorter and old.get($front) == new.get($front) {
		$front = $front + 1
	}
	var $back = 0.U64
	while $back < shorter - $front and old.get(old.len() - 1 - $back) == new.get(new.len() - 1 - $back) {
		$back = $back + 1
	}
	front = $front
	new_end = new.len() - $back
	{ lefts, placed, stays } = if front == new_end and old.len() == new.len() {
		{ lefts: [], placed: [], stays: |_| True }
	} else {
		moved_rows(
			old.sublist({ start: front, len: old.len() - $back - front }),
			new.sublist({ start: front, len: new_end - front }),
			match new.get(new_end) {
				Ok(key) => Row(key)
				Err(_) => End
			},
		)
	}
	var $changed = []
	var $at = 0.U64
	for key in new {
		if is_changed(key) and ($at < front or $at >= new_end or stays(key)) {
			$changed = $changed.append(Changed(key))
		}
		$at = $at + 1
	}
	lefts.concat(placed).concat($changed)
}

## The rows that leave, enter and move where the windows differ, and whether a
## key was there before. `end` is what the last of these rows is placed before.
moved_rows : List(k), List(k), [Row(k), End] -> { lefts : List([Left(k), Entered({ key : k, before : [Row(k), End] }), Moved({ key : k, before : [Row(k), End] }), Changed(k)]), placed : List([Left(k), Entered({ key : k, before : [Row(k), End] }), Moved({ key : k, before : [Row(k), End] }), Changed(k)]), stays : (k -> Bool) }
	where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
moved_rows = |old, new, end| {
	# Each new row's position, by a loop over the dictionary itself: a fold
	# whose state was a record of the dictionary and the position read the
	# state's fields before inserting, which under Boxy copied the
	# dictionary for every row (roc-lang/roc#13624).
	var $new_at = Dict.with_capacity(new.len())
	var $next = 0.U64
	for key in new {
		$new_at = $new_at.insert(key, $next)
		$next = $next + 1
	}
	new_at = $new_at
	var $old_set = Dict.with_capacity(old.len())
	for key in old {
		$old_set = $old_set.insert(key, {})
	}
	old_set = $old_set
	lefts = old.keep_if(|key| !new_at.contains(key)).map(|key| Left(key))
	retained = old.keep_if(|key| new_at.contains(key))
	# Each retained row's new position plus one: the run is of nonzero values.
	marks = Reconcile.longest_run(retained.map(|key| (new_at.get(key) ?? crash "internal: View.window_changes: a retained key has no position") + 1))
	var $staying = Dict.with_capacity(retained.len())
	var $r = 0
	for key in retained {
		if marks.get($r) ?? Bool.False {
			$staying = $staying.insert(key, {})
		}
		$r = $r + 1
	}
	staying = $staying
	# The row each position is placed before: the next row after it that
	# stays put, or the end. Found from the last row to the first, so
	# `anchors` is in reverse.
	var $anchors = List.with_capacity(new.len())
	var $anchor = end
	var $i = new.len()
	while $i > 0 {
		$i = $i - 1
		key = new.get($i) ?? crash "internal: View.window_changes: index"
		$anchors = $anchors.append($anchor)
		if staying.contains(key) {
			$anchor = Row(key)
		}
	}
	var $placed = List.with_capacity(if (new.len() > staying.len()) new.len() - staying.len() else 0)
	var $j = 0
	while $j < new.len() {
		key = new.get($j) ?? crash "internal: View.window_changes: index"
		before = $anchors.get(new.len() - 1 - $j) ?? crash "internal: View.window_changes: anchor"
		if !old_set.contains(key) {
			$placed = $placed.append(Entered({ key, before }))
		} else if !staying.contains(key) {
			$placed = $placed.append(Moved({ key, before }))
		} else {
			{}
		}
		$j = $j + 1
	}
	{ lefts, placed: $placed, stays: |key| old_set.contains(key) }
}

## The keys `lo` up to `hi`, as rows of a table whose row is its key.
numbered : U64, U64 -> List({ key : U64, row : U64 })
numbered = |lo, hi| {
	var $out = List.with_capacity(hi - lo)
	var $i = lo
	while $i < hi {
		$out = $out.append({ key: $i, row: $i })
		$i = $i + 1
	}
	$out
}

## Every row, or the rows whose key is below `below`, in the order of their
## keys.
by_key : U64 -> { keep : U64, U64 -> Bool, sort : U64, U64 -> U64 }
by_key = |below| {
	keep: |key, _| key < below,
	sort: |key, _| key,
}

## Rows that enter together are placed from the first to the last, each
## before the next row that stays put, and a row that moves is one move.
expect {
	entered = window_changes([1.U64, 2, 3], [7, 1, 8, 9, 2, 3, 10], |_| False)
	moved = window_changes([1.U64, 2, 3, 4], [4, 1, 2, 3], |key| key == 2)
	entered == [Entered({ key: 7, before: Row(1) }), Entered({ key: 8, before: Row(2) }), Entered({ key: 9, before: Row(2) }), Entered({ key: 10, before: End })]
		and View.apply_changes([1, 2, 3], entered) == [7, 1, 8, 9, 2, 3, 10]
		and moved == [Moved({ key: 4, before: Row(1) }), Changed(2)]
		and View.apply_changes([1, 2, 3, 4], moved) == [4, 1, 2, 3]
}

## A run of rows that is taken out or replaced at any place, the ends
## included, gives the new window, and touches no row that stays put.
expect {
	old = [1.U64, 2, 3, 4, 5]
	var $right = True
	for from in [0.U64, 1, 2, 3, 4, 5] {
		for to in [0.U64, 1, 2, 3, 4, 5] {
			for put in [[], [6.U64], [6, 7, 8]] {
				if from <= to {
					new = old.take_first(from).concat(put).concat(old.drop_first(to))
					changes = window_changes(old, new, |key| key == 1)
					first_changed = if (from > 0 or to == 0) 1 else 0
					$right = $right and View.apply_changes(old, changes) == new
						and changes.len() == to - from + put.len() + first_changed
				}
			}
		}
	}
	$right
}

## Rows that change at both ends and one that moves between them, a window that
## opens or closes, and one that stays as it is.
expect {
	at_ends = window_changes([1.U64, 2, 3, 4, 5], [1, 4, 2, 3, 5], |key| key == 1 or key == 5)
	at_ends == [Moved({ key: 4, before: Row(2) }), Changed(1), Changed(5)]
		and View.apply_changes([1, 2, 3, 4, 5], at_ends) == [1, 4, 2, 3, 5]
		and window_changes([], [1.U64, 2], |_| True) == [Entered({ key: 1, before: End }), Entered({ key: 2, before: End })]
		and window_changes([1.U64, 2], [], |_| True) == [Left(1), Left(2)]
		and window_changes(List.repeat(1.U64, 0), [], |_| True) == []
		and window_changes([1.U64, 2], [1, 2], |_| False) == []
}

## One event that inserts a row above the window and moves the window down
## by one draws the same rows: a single draw changes nothing, where a draw
## for the table and another for the window would remove a row and create
## it again.
expect {
	table = Table.from_list(numbered(10, 20))?
	view = View.build(table, { query: by_key(U64.highest), window: { start: 0, count: 4 }, limit: 8, site: "view expect" })
	written = table.insert(5, 5)
	followed = view.follow(written)
	once = followed.view.draw(written, { query: Same, window: { start: 1, count: 4 }, wrote: followed.wrote })
	first = followed.view.draw(written, { query: Same, window: { start: 0, count: 4 }, wrote: followed.wrote })
	second = first.view.draw(written, { query: Same, window: { start: 1, count: 4 }, wrote: NoRow })
	followed.reached
		and once.changes == []
		and once.view.shown_keys() == [10, 11, 12, 13]
		and first.changes == [Left(13), Entered({ key: 5, before: Row(10) })]
		and second.changes == [Left(5), Entered({ key: 13, before: End })]
}

## A view that keeps few rows of a larger table absorbs changes of all of
## them: what a rebuild costs is the table, so the changes are weighed against
## the table. Changes large next to the table cause a rebuild.
expect {
	table = Table.from_list(numbered(0, 200))?
	view = View.build(table, { query: by_key(10), window: { start: 0, count: U64.highest }, limit: 8, site: "view expect" })
	few = numbered(0, 10).fold(table, |acc, { key, row }| acc.put(key, row + 1))
	many = numbered(0, 40).fold(table, |acc, { key, row }| acc.put(key, row + 1))
	absorbed = view.follow(few)
	rebuilt = view.follow(many)
	absorbed.how == Absorbed
		and absorbed.placed == 20
		and absorbed.touched == numbered(0, 10).map(|e| e.key)
		and rebuilt.how == Rebuilt(Many)
		and rebuilt.placed == 200
}

## Rows with equal sort values never poison: ties keep the order their keys
## entered the table, survive `put`/`update` in place, move to the end on
## remove+reinsert (both across turns and within one turn), and always match
## a view built from scratch.
expect {
	by_score = { keep: |_, _| True, sort: |_, score| score }
	window = { start: 0.U64, count: 2.U64 }
	t0 = TableCore.begin_changes(Table.from_list([{ key: "c", row: 10.U64 }, { key: "a", row: 10 }, { key: "b", row: 10 }])?)
	v0 = View.build(t0, { query: by_score, window, limit: 4, site: "tie expect" })
	# Put/update on existing keys keep entry serial order ("c", "a", "b").
	t1 = TableCore.begin_changes(TableCore.finish_changes(t0)).put("a", 10).update("c", |n| n)
	f1 = v0.follow(t1)
	d1 = f1.view.draw(t1, { query: Same, window, wrote: f1.wrote })
	# Inserting a tied row after a full window does not reach the window.
	t2 = TableCore.begin_changes(TableCore.finish_changes(t1)).insert("d", 10)
	f2 = d1.view.follow(t2)
	# Same-turn remove + reinsert gives "c" a fresh serial, moving it after "d".
	t3 = TableCore.begin_changes(TableCore.finish_changes(t2)).remove("c").insert("c", 10)
	f3 = f2.view.follow(t3)
	d3 = f3.view.draw(t3, { query: Same, window, wrote: f3.wrote })
	fresh3 = View.build(t3, { query: by_score, window, limit: 4, site: "tie expect" })
	# Across turns: remove "a", then reinsert "a" in the next turn.
	t4 = TableCore.begin_changes(TableCore.finish_changes(t3)).remove("a")
	f4 = d3.view.follow(t4)
	d4 = f4.view.draw(t4, { query: Same, window, wrote: f4.wrote })
	t5 = TableCore.begin_changes(TableCore.finish_changes(t4)).insert("a", 10)
	f5 = d4.view.follow(t5)
	d5 = f5.view.draw(t5, { query: Same, window, wrote: f5.wrote })
	fresh5 = View.build(t5, { query: by_score, window, limit: 4, site: "tie expect" })
	actual = {
		initial: v0.keys(),
		initial_shown: v0.shown_keys(),
		edit_reached: f1.reached,
		after_edit: d1.view.keys(),
		insert_reached: f2.reached,
		after_insert: f2.view.keys(),
		cycle_reached: f3.reached,
		after_cycle: d3.view.keys(),
		cycle_matches_fresh: d3.view.keys() == fresh3.keys(),
		cycle_shown: d3.view.shown_keys(),
		after_reinsert: d5.view.keys(),
		reinsert_matches_fresh: d5.view.keys() == fresh5.keys(),
		reinsert_shown: d5.view.shown_keys(),
	}
	expected = {
		initial: ["c", "a", "b"],
		initial_shown: ["c", "a"],
		edit_reached: False,
		after_edit: ["c", "a", "b"],
		insert_reached: False,
		after_insert: ["c", "a", "b", "d"],
		cycle_reached: True,
		after_cycle: ["a", "b", "d", "c"],
		cycle_matches_fresh: True,
		cycle_shown: ["a", "b"],
		after_reinsert: ["b", "d", "c", "a"],
		reinsert_matches_fresh: True,
		reinsert_shown: ["b", "d"],
	}
	actual == expected
}

## `reordered` says that a key entered, left or changed places, however the
## view takes the changes and wherever its window is. Rows that are written,
## placed again or part of a rebuild and come out where they were leave the
## order alone.
expect {
	table = TableCore.begin_changes(Table.from_list(numbered(0, 200).map(|{ key, .. }| { key, row: key * 10 }))?)
	view = View.build(table, { query: { keep: |_, _| True, sort: |_, row| row }, window: { start: 0, count: 2 }, limit: 8, site: "view expect" })
	many = |keys, write| keys.fold(table, |acc, { key, .. }| write(acc, key))
	answers = [
		table,
		table.put(150, 1500),
		table.put(150, 1505),
		table.put(150, 1515),
		table.put(150, 1515).put(151, 1520).put(152, 1525),
		table.put(150, 1510).put(151, 1500),
		table.insert(300, 3000),
		table.remove(150),
		table.remove(150).insert(150, 1500),
		table.remove(150).insert(300, 1500),
		many(numbered(100, 180), |acc, key| acc.remove(key)),
		many(numbered(100, 180), |acc, key| acc.put(key, key * 10 + 5)),
		table.update_all(|_, row| row + 1),
		table.update_all(|_, row| 5000 - row),
	].map(
		|written| {
			{ how, reached, reordered, .. } = view.follow(written)
			(how, reached, reordered)
		},
	)
	answers == [
		(Unchanged, False, False),
		(Absorbed, False, False),
		(Absorbed, False, False),
		(Absorbed, False, True),
		(Absorbed, False, False),
		(Absorbed, False, True),
		(Absorbed, False, True),
		(Absorbed, False, True),
		(Absorbed, False, False),
		(Absorbed, False, True),
		(Rebuilt(Many), True, True),
		(Rebuilt(Many), True, False),
		(Rebuilt(Rewritten), True, False),
		(Rebuilt(Rewritten), True, True),
	]
}

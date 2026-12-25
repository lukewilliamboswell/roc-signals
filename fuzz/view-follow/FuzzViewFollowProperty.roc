import star.Fuzz
import star.Star
import engine.TableCore exposing [Table]
import engine.View
import star.Model

## A table view kept from its table's changes, held to a filter, a sort and
## a slice of a plain list: bytes decode into turns over one table cell and
## one view of it, and after every turn the view's ordered keys, its window
## and the rows its site draws must be the model's, reached in one change.
##
## The table holds up to 24 keys, and the view's ordered keys are held in
## chunks of four (`limit: 4`), so a session splits and merges chunks. A turn
## is, in order:
## - a write of the table through what a table cell's generated modifier
##   does (`begin_changes`, the function, `kept`, then `finish_changes` when
##   the turn ends): keyed operations, runs of puts and removes long enough
##   that the view rebuilds rather than absorbs (`Many`), `update_all`, or a
##   new table from `from_list` followed by keyed operations (`Rewritten`);
## - a change of the view's query (which rows, in what order) and of its
##   window, each optional, read by the site in the same pass;
## - or the site sitting the turn out, so that the next turn finds the view
##   behind its table (`Behind`), which the engine never does but `follow`
##   must answer.
## The site does what an `Engine.table_view` site does on `Changed`: `follow`
## the table, read the query and the window, and `draw` once if anything
## reached the rows drawn.
##
## After every turn the site takes part in:
## - the ordered keys are the rows the query keeps, in its order, and the
##   window shows the slice of them the window names; the view is at the
##   table's count;
## - the rows drawn, the rows drawn before with the turn's changes applied,
##   are that slice;
## - the rows entered and left are exactly the keys the slice gained and
##   lost, once each, so a row in both is never removed and created again;
##   a row moved is one in both, and the moves are the rows in both off one
##   longest run that kept its order;
## - the rows marked changed are exactly the rows in both whose row the turn
##   wrote (every one after a rebuild for a whole rewrite or missed writes);
## - `follow` says that the order is new exactly when the ordered keys differ
##   from those before, whatever it did to find out;
## - `follow` says how it brought the view up to date as the model expects,
##   and absorbing places at most two rows for each written key.
## A seeded series must reach `Absorbed` and each reason to rebuild.
##
## Under `roc test` the same turns run as a `Model.Machine` over a small
## world (`small_machine`): every session of four turns drawn from a menu of
## keyed writes, a long run, a whole rewrite, a new table, query and window
## changes and a turn the site sits out keeps every rule and reaches every
## way `follow` answers. A `follow` that never says a change reached the
## window, and a site that draws once for the table and again for the
## window, each break a rule there within two turns.

# ------------------------------------------------------------------ steps

Op : [Insert(U64, U64), Put(U64, U64), Replace(U64, U64), Update(U64), Remove(U64), Fill(U64, U64), Clear(U64, U64), All]

## A view's window: `count` is 0 to 8, or every row from `start` on.
Window : { start : U64, count : U64 }

## One turn. `query` and `window` are what the pass brings, if the turn
## changes them; `fresh` starts the table's write from a new table; `ops`
## follow it. A turn with neither writes the table not at all.
Step : { skip : Bool, query : Try(U64, [Same]), window : Try(Window, [Same]), fresh : Try(U64, [Kept]), ops : List(Op) }

key_space : U64
key_space = 24

row_space : U64
row_space = 8

bump : U64 -> U64
bump = |row| (row + 1) % row_space

## The rows `from_list` builds for `Fresh(seed)`.
fresh_rows : U64 -> List((U64, U64))
fresh_rows = |seed| range(0, key_space).keep_if(|key| (seed * 7 + key * 13) % 3 == 0).map(|key| (key, (seed + key) % row_space))

range : U64, U64 -> List(U64)
range = |lo, hi| {
	var $out = []
	var $i = lo
	while $i < hi {
		$out = $out.append($i)
		$i = $i + 1
	}
	$out
}

## The keys a run starting at `key` covers.
run_of : U64, U64 -> List(U64)
run_of = |key, n| range(0, n).map(|i| (key + i) % key_space)

## A window's count from its code: 0 to 8, or every row.
count_of : U64 -> U64
count_of = |code| if (code >= 9) U64.highest else code

code_of : U64 -> U64
code_of = |count| if (count == U64.highest) 9 else count

first_rows : List((U64, U64))
first_rows = range(0, 10).map(|key| ((key * 5) % key_space, key % row_space)).sort_with(by_key)

first_window : Window
first_window = { start: 1, count: 4 }

# ---------------------------------------------------------------- queries

## The six queries a session moves between, including two tie-producing
## orders whose equal sort values are broken by the table's entry serial.
Rank := [Asc(U64, U64), Desc(U64, U64), Tie(U64)].{
	is_eq : _

	order_relative_to : Rank, Rank -> [Before, Same, After]
	order_relative_to = |left, right| match (left, right) {
		(Asc(a1, a2), Asc(b1, b2)) => ascending((a1, a2), (b1, b2))
		(Desc(a1, a2), Desc(b1, b2)) => descending((a1, a2), (b1, b2))
		(Tie(a), Tie(b)) => if (a < b) Before else if (a > b) After else Same
		(Asc(_, _), _) => Before
		(_, Asc(_, _)) => After
		(Desc(_, _), Tie(_)) => Before
		(Tie(_), Desc(_, _)) => After
	}
}

Plan : { keep : U64, U64 -> Bool, sort : U64, U64 -> Rank }

ascending : (U64, U64), (U64, U64) -> [Before, Same, After]
ascending = |(a1, a2), (b1, b2)| if (a1 < b1) Before else if (a1 > b1) After else if (a2 < b2) Before else if (a2 > b2) After else Same

descending : (U64, U64), (U64, U64) -> [Before, Same, After]
descending = |a, b| ascending(b, a)

plan : U64 -> Plan
plan = |q| match q % 6 {
	0 => { keep: |_, _| Bool.True, sort: |key, _| Rank.Asc(0, key) }
	1 => { keep: |_, row| row % 2 == 0, sort: |key, row| Rank.Asc(row, key) }
	2 => { keep: |_, _| Bool.True, sort: |key, row| Rank.Desc(row, key) }
	3 => { keep: |_, row| row >= 2, sort: |key, _| Rank.Desc(0, key) }
	4 => { keep: |_, _| Bool.True, sort: |_, row| Rank.Tie(row % 3) }
	_ => { keep: |_, row| row % 2 == 0, sort: |_, row| Rank.Tie(row // 4) }
}

# ------------------------------------------------------------- the codec

byte : List(U8), U64 -> Try(U64, [End])
byte = |bytes, at| match bytes.get(at) {
	Ok(b) => Ok(b.to_u64())
	Err(_) => Err(End)
}

## Read the turns the bytes hold; a turn cut short by the end is dropped.
steps_of : List(U8) -> List(Step)
steps_of = |bytes| {
	var $at = 0
	var $out = []
	var $more = Bool.True
	while $more {
		match step_at(bytes, $at) {
			Ok({ step, next }) => {
				$out = $out.append(step)
				$at = next
			}
			Err(End) => {
				$more = Bool.False
			}
		}
	}
	$out
}

step_at : List(U8), U64 -> Try({ step : Step, next : U64 }, [End])
step_at = |bytes, at| {
	head = byte(bytes, at)?
	var $next = at + 1
	query =
		if (head // 2) % 2 == 1 {
			q = byte(bytes, $next)?
			$next = $next + 1
			Ok(q % 6)
		} else {
			Err(Same)
		}
	window =
		if (head // 4) % 2 == 1 {
			start = byte(bytes, $next)?
			code = byte(bytes, $next + 1)?
			$next = $next + 2
			Ok({ start: start % 12, count: count_of(code % 10) })
		} else {
			Err(Same)
		}
	fresh =
		if (head // 8) % 2 == 1 {
			seed = byte(bytes, $next)?
			$next = $next + 1
			Ok(seed)
		} else {
			Err(Kept)
		}
	count = (head // 16) % 8
	var $ops = []
	var $i = 0
	while $i < count {
		kind = byte(bytes, $next)?
		arg = byte(bytes, $next + 1)?
		key = arg % key_space
		row = (arg // key_space) % row_space
		op = match kind % 8 {
			0 => Insert(key, row)
			1 => Put(key, row)
			2 => Replace(key, row)
			3 => Update(key)
			4 => Remove(key)
			5 => Fill(key, 4 + 2 * row)
			6 => Clear(key, 4 + 2 * row)
			_ => All
		}
		$ops = $ops.append(op)
		$next = $next + 2
		$i = $i + 1
	}
	Ok({ step: { skip: head % 2 == 1, query, window, fresh, ops: $ops }, next: $next })
}

## The bytes a session is written as: what `steps_of` reads back.
bytes_of : List(Step) -> List(U8)
bytes_of = |steps| steps.fold([], |out, step| step_bytes(out, step))

step_bytes : List(U8), Step -> List(U8)
step_bytes = |out, step| {
	flag = |b, n| if (b) n else 0
	head = flag(step.skip, 1) + flag(step.query.is_ok(), 2) + flag(step.window.is_ok(), 4) + flag(step.fresh.is_ok(), 8) + 16 * step.ops.len()
	with_query = match step.query {
		Ok(q) => out.append(head.to_u8_wrap()).append(q.to_u8_wrap())
		Err(Same) => out.append(head.to_u8_wrap())
	}
	with_window = match step.window {
		Ok({ start, count }) => with_query.append(start.to_u8_wrap()).append(code_of(count).to_u8_wrap())
		Err(Same) => with_query
	}
	with_fresh = match step.fresh {
		Ok(seed) => with_window.append(seed.to_u8_wrap())
		Err(Kept) => with_window
	}
	arg = |key, row| (key + key_space * row).to_u8_wrap()
	step.ops.fold(
		with_fresh,
		|acc, op| {
			(kind, a) = match op {
				Insert(k, r) => (0, arg(k, r))
				Put(k, r) => (1, arg(k, r))
				Replace(k, r) => (2, arg(k, r))
				Update(k) => (3, arg(k, 0))
				Remove(k) => (4, arg(k, 0))
				Fill(k, n) => (5, arg(k, (n - 4) // 2))
				Clear(k, n) => (6, arg(k, (n - 4) // 2))
				All => (7, 0)
			}
			acc.append(kind).append(a)
		},
	)
}

# --------------------------------------------------------------- the model

## One row in the model with its monotonic table entry serial.
ModelRow : { key : U64, row : U64, serial : U64 }

by_key : (U64, U64), (U64, U64) -> [Before, Same, After]
by_key = |(a, _), (b, _)| if (a < b) Before else if (a > b) After else Same

by_row_key : ModelRow, ModelRow -> [Before, Same, After]
by_row_key = |a, b| if (a.key < b.key) Before else if (a.key > b.key) After else Same

serialised : List((U64, U64)) -> { rows : List(ModelRow), next_serial : U64 }
serialised = |pairs| {
	var $rows = List.with_capacity(pairs.len())
	var $serial = 0.U64
	for (key, row) in pairs {
		$rows = $rows.append({ key, row, serial: $serial })
		$serial = $serial + 1
	}
	{ rows: $rows.sort_with(by_row_key), next_serial: $serial }
}

rget : List(ModelRow), U64 -> Try(ModelRow, [Missing])
rget = |rows, key| match rows.find_first(|entry| entry.key == key) {
	Ok(entry) => Ok(entry)
	Err(_) => Err(Missing)
}

## The model's rows within a turn, with its next entry serial, the keys written
## and whether the table was rewritten whole.
Written : { rows : List(ModelRow), next_serial : U64, keys : List(U64), whole : Bool }

note : Written, U64, Try(U64, [Missing]) -> Written
note = |t, key, after| {
	existing = rget(t.rows, key)
	without = t.rows.drop_if(|entry| entry.key == key)
	(rows, next_serial) = match after {
		Ok(row) =>
			match existing {
				Ok(old) => (without.append({ key, row, serial: old.serial }).sort_with(by_row_key), t.next_serial)
				Err(Missing) => (without.append({ key, row, serial: t.next_serial }).sort_with(by_row_key), t.next_serial + 1)
			}
		Err(Missing) => (without, t.next_serial)
	}
	{ ..t, rows, next_serial, keys: if (t.keys.contains(key)) t.keys else t.keys.append(key) }
}

model_op : Written, Op -> Written
model_op = |t, op| {
	present = |key| rget(t.rows, key).is_ok()
	match op {
		Insert(k, r) => if (present(k)) t else note(t, k, Ok(r))
		Put(k, r) => note(t, k, Ok(r))
		Replace(k, r) => if (present(k)) note(t, k, Ok(r)) else t
		Update(k) => match rget(t.rows, k) {
			Ok(entry) => note(t, k, Ok(bump(entry.row)))
			Err(Missing) => t
		}
		Remove(k) => if (present(k)) note(t, k, Err(Missing)) else t
		Fill(k, n) => run_of(k, n).fold(t, |acc, key| note(acc, key, Ok((key + n) % row_space)))
		Clear(k, n) => run_of(k, n).fold(t, |acc, key| if (rget(acc.rows, key).is_ok()) note(acc, key, Err(Missing)) else acc)
		All => { ..t, rows: t.rows.map(|entry| { ..entry, row: bump(entry.row) }), whole: Bool.True }
	}
}

## The keys a query keeps, in its order: a filter and a sort of the rows,
## breaking equal sort ties by table entry serial.
spec_keys : U64, List(ModelRow) -> List(U64)
spec_keys = |q, rows| plan_keys(plan(q), rows)

## The keys a plan keeps, in its order.
plan_keys : Plan, List(ModelRow) -> List(U64)
plan_keys = |{ keep, sort }, rows| {
	rows
		.keep_if(|entry| keep(entry.key, entry.row))
		.map(|entry| (sort(entry.key, entry.row), entry.serial, entry.key))
		.sort_with(
			|(sa, na, _), (sb, nb, _)| match sa.order_relative_to(sb) {
				Before => Before
				After => After
				Same => if (na < nb) Before else if (na > nb) After else Same
			},
		)
		.map(|(_, _, k)| k)
}

spec_window : List(U64), Window -> List(U64)
spec_window = |keys, { start, count }| keys.drop_first(start).take_first(count)

## Length of a longest strictly increasing subsequence, by the quadratic
## rule.
lis_length : List(U64) -> U64
lis_length = |values| {
	ends = values.fold([], |acc, x| acc.append((x, acc.keep_if(|(y, _)| y < x).fold(0, |m, (_, l)| if (l > m) l else m) + 1)))
	ends.fold(0, |m, (_, l)| if (l > m) l else m)
}

## A change of the rows drawn, applied to them.
Change : [Left(U64), Entered({ key : U64, before : [Row(U64), End] }), Moved({ key : U64, before : [Row(U64), End] }), Changed(U64)]

put_before : List(U64), U64, [Row(U64), End] -> Try(List(U64), Str)
put_before = |keys, key, before| match before {
	End => Ok(keys.append(key))
	Row(anchor) =>
		match keys.find_first_index(|x| x == anchor) {
			Ok(at) => Ok(keys.take_first(at).append(key).concat(keys.drop_first(at)))
			Err(_) => Err("a change places ${key.to_str()} before ${anchor.to_str()}, which is not drawn")
		}
}

apply_changes : List(U64), List(Change) -> Try(List(U64), Str)
apply_changes = |start, changes| {
	var $keys = start
	for change in changes {
		$keys = match change {
			Left(key) => $keys.drop_if(|x| x == key)
			Entered({ key, before }) => put_before($keys, key, before)?
			Moved({ key, before }) => put_before($keys.drop_if(|x| x == key), key, before)?
			Changed(_) => $keys
		}
	}
	Ok($keys)
}

# ------------------------------------------------------------- the session

## What a site holds between turns, beside the model.
Site : { view : View(U64, U64, Rank), q : U64, drawn : List(U64) }

## How a session's `follow` calls went: the tally the seeded series is
## held to.
Tally : { absorbed : U64, many : U64, rewritten : U64, behind : U64, unchanged : U64, split : U64 }

no_tally : Tally
no_tally = { absorbed: 0, many: 0, rewritten: 0, behind: 0, unchanged: 0, split: 0 }

sorted : List(U64) -> List(U64)
sorted = |keys| keys.sort_with(|a, b| if (a < b) Before else if (a > b) After else Same)

## The table the cell holds at a session's start.
first_table : Table(U64, U64)
first_table = TableCore.with_id(TableCore.clear_changes(Table.from_list(first_rows.map(|(key, row)| { key, row })) ?? crash "view-follow: the first rows repeat a key"), 1)

run_op : Table(U64, U64), Op -> Table(U64, U64)
run_op = |table, op| match op {
	Insert(k, r) => table.insert(k, r)
	Put(k, r) => table.put(k, r)
	Replace(k, r) => table.replace(k, r)
	Update(k) => table.update(k, bump)
	Remove(k) => table.remove(k)
	Fill(k, n) => run_of(k, n).fold(table, |t, key| t.put(key, (key + n) % row_space))
	Clear(k, n) => run_of(k, n).fold(table, |t, key| t.remove(key))
	All => table.update_all(|_, r| bump(r))
}

## One turn's write of the table, as a table cell's modifier makes it.
write_table : Table(U64, U64), Step -> Table(U64, U64)
write_table = |table, step| {
	began = TableCore.begin_changes(table)
	mark = TableCore.mark(began)
	from = match step.fresh {
		Ok(seed) => Table.from_list(fresh_rows(seed).map(|(key, row)| { key, row })) ?? crash "view-follow: fresh rows repeat a key"
		Err(Kept) => began
	}
	TableCore.finish_changes(TableCore.kept(step.ops.fold(from, run_op), mark))
}

entered_key : Change -> Try(U64, [Other])
entered_key = |change| match change {
	Entered({ key, .. }) => Ok(key)
	_ => Err(Other)
}

left_key : Change -> Try(U64, [Other])
left_key = |change| match change {
	Left(key) => Ok(key)
	_ => Err(Other)
}

moved_key : Change -> Try(U64, [Other])
moved_key = |change| match change {
	Moved({ key, .. }) => Ok(key)
	_ => Err(Other)
}

changed_key : Change -> Try(U64, [Other])
changed_key = |change| match change {
	Changed(key) => Ok(key)
	_ => Err(Other)
}

## The rules after one turn the site took part in.
check : { site : Site, after : Site, changes : List(Change), how : [Unchanged, Absorbed, Rebuilt([Many, Rewritten, Behind])], placed : U64, table : Table(U64, U64), rows : List(ModelRow), window : Window, written : List(U64), every : Bool, want_how : [Unchanged, Absorbed, Rebuilt([Many, Rewritten, Behind])], recorded : U64 } -> Try({}, Str)
check = |{ site, after, changes, how, placed, table, rows, window, written, every, want_how, recorded }| {
	keys = spec_keys(after.q, rows)
	shown = spec_window(keys, window)
	if after.view.keys() != keys {
		return Err("the view's ordered keys are ${Str.inspect(after.view.keys())}; the query keeps ${Str.inspect(keys)}")
	}
	if after.view.shown_keys() != shown or after.view.window_of() != window {
		return Err("the view shows ${Str.inspect(after.view.shown_keys())} through ${Str.inspect(after.view.window_of())}; the window ${Str.inspect(window)} holds ${Str.inspect(shown)}")
	}
	if after.view.version() != TableCore.version(table) {
		return Err("the view is at count ${after.view.version().to_str()}, its table at ${TableCore.version(table).to_str()}")
	}
	if after.drawn != shown {
		return Err("the site draws ${Str.inspect(after.drawn)}; the window holds ${Str.inspect(shown)}")
	}
	drawn_rules({ before: site.drawn, shown, changes, written, every })?
	if how != want_how {
		return Err("follow brought the view up to date by ${Str.inspect(how)}; the model expects ${Str.inspect(want_how)}")
	}
	if how == Absorbed and placed > 2 * recorded {
		return Err("absorbing ${recorded.to_str()} written keys placed ${placed.to_str()} rows")
	}
	Ok({})
}

## The rules for the changes of the rows drawn, from `before` to `shown`:
## rows entered and left once each, moves minimal, and the rows marked
## changed those in both the turn wrote (every one when `every`).
drawn_rules : { before : List(U64), shown : List(U64), changes : List(Change), written : List(U64), every : Bool } -> Try({}, Str)
drawn_rules = |{ before, shown, changes, written, every }| {
	entered = changes.keep_oks(entered_key)
	left = changes.keep_oks(left_key)
	moved = changes.keep_oks(moved_key)
	marked = changes.keep_oks(changed_key)
	both = before.keep_if(|k| shown.contains(k))
	if sorted(entered) != sorted(shown.drop_if(|k| before.contains(k))) or sorted(left) != sorted(before.drop_if(|k| shown.contains(k))) {
		return Err("the rows entered are ${Str.inspect(entered)} and left ${Str.inspect(left)}; from ${Str.inspect(before)} to ${Str.inspect(shown)} they are ${Str.inspect(shown.drop_if(|k| before.contains(k)))} and ${Str.inspect(before.drop_if(|k| shown.contains(k)))}")
	}
	if !moved.all(|k| both.contains(k)) or moved.len() != Set.from_list(moved).len() {
		return Err("the rows moved, ${Str.inspect(moved)}, are not each a row drawn before and after (${Str.inspect(both)}) once")
	}
	positions = both.map(|k| shown.find_first_index(|x| x == k) ?? 0)
	if moved.len() != both.len() - lis_length(positions) {
		return Err("${moved.len().to_str()} rows moved, where ${(both.len() - lis_length(positions)).to_str()} of ${Str.inspect(both)} are off a longest run of ${Str.inspect(shown)}")
	}
	want_marked = if (every) both else both.keep_if(|k| written.contains(k))
	if sorted(marked) != sorted(want_marked) {
		return Err("the rows marked changed are ${Str.inspect(marked)}; of the rows drawn before and after, the turn wrote ${Str.inspect(want_marked)}")
	}
	Ok({})
}

## How `follow` must bring a view up to date that last followed its table
## before `since`, the turns that wrote it since, and the turn whose changes
## it reads. A turn that wrote no row leaves the count; the next turn's first
## modifier still starts the changes again at the count. So the view reads
## the changes only when the one turn that changed rows is the last that ran
## a modifier; otherwise it has missed writes.
expected_how : List(Written) -> { how : [Unchanged, Absorbed, Rebuilt([Many, Rewritten, Behind])], last : Written }
expected_how = |since| {
	none = { rows: [], next_serial: 0, keys: [], whole: Bool.False }
	last = since.last() ?? none
	changed = since.keep_if(|w| w.whole or !w.keys.is_empty())
	how =
		if changed.is_empty() {
			Unchanged
		} else if changed.len() > 1 or !(last.whole or !last.keys.is_empty()) {
			Rebuilt(Behind)
		} else if last.whole {
			Rebuilt(Rewritten)
		} else if last.keys.len() * 8 > last.rows.len() + 64 {
			Rebuilt(Many)
		} else {
			Absorbed
		}
	{ how, last }
}

## A session between turns: the table, the model's rows (with serials), the site
## and its window, the turns that wrote the table since the site last followed
## it, and the tally so far.
Session : { table : Table(U64, U64), rows : List(ModelRow), next_serial : U64, site : Site, window : Window, since : List(Written), tally : Tally }

## A session's start.
first_session : Session
first_session = {
	started = serialised(first_rows)
	{
		table: first_table,
		rows: started.rows,
		next_serial: started.next_serial,
		site: { view: View.build(first_table, { query: plan(0), window: first_window, limit: 4, site: "view-follow" }), q: 0, drawn: spec_window(spec_keys(0, started.rows), first_window) },
		window: first_window,
		since: [],
		tally: no_tally,
	}
}

## One turn of a session: the session after it, or the first rule it broke.
advance : Session, Step -> Try(Session, Str)
advance = |session, step| {
	writing = step.fresh.is_ok() or !step.ops.is_empty()
	start = match step.fresh {
		Ok(seed) => {
			seeded_rows = serialised(fresh_rows(seed))
			{ rows: seeded_rows.rows, next_serial: seeded_rows.next_serial, keys: [], whole: Bool.True }
		}
		Err(Kept) => { rows: session.rows, next_serial: session.next_serial, keys: [], whole: Bool.False }
	}
	model = step.ops.fold(start, model_op)
	table = if (writing) write_table(session.table, step) else session.table
	since = if (writing) session.since.append(model) else session.since
	if step.skip and writing {
		Ok({ ..session, table, rows: model.rows, next_serial: model.next_serial, since })
	} else {
		q2 = step.query ?? session.site.q
		w2 = step.window ?? session.window
		recorded = match table.changes() {
			Keyed(record) => record.len()
			Rewritten => 0
		}
		{ how: want_how, last } = expected_how(since)
		# What an `Engine.table_view` site does on `Changed`.
		old = session.site
		followed = old.view.follow(table)
		if followed.reordered != (old.view.keys() != followed.view.keys()) {
			return Err("follow says ${Str.inspect(followed.reordered)} for a new order; the keys were ${Str.inspect(old.view.keys())} and are ${Str.inspect(followed.view.keys())}")
		}
		draws = followed.reached or (step.query.is_ok() and q2 != old.q) or (step.window.is_ok() and w2 != session.window)
		(view, changes) =
			if !draws {
				(followed.view, followed.touched.map(|key| Changed(key)))
			} else if q2 == old.q {
				drawn = followed.view.draw(table, { query: Same, window: w2, wrote: followed.wrote })
				(drawn.view, drawn.changes)
			} else {
				drawn = followed.view.draw(table, { query: New(plan(q2)), window: w2, wrote: followed.wrote })
				(drawn.view, drawn.changes)
			}
		drawn_after = apply_changes(old.drawn, changes)?
		after = { view, q: q2, drawn: drawn_after }
		every = want_how == Rebuilt(Behind) or want_how == Rebuilt(Rewritten)
		check({ site: old, after, changes, how: followed.how, placed: followed.placed, table, rows: model.rows, window: w2, written: last.keys, every, want_how, recorded })?
		tally = session.tally
		counted = match followed.how {
			Absorbed => { ..tally, absorbed: tally.absorbed + 1 }
			Rebuilt(Many) => { ..tally, many: tally.many + 1 }
			Rebuilt(Rewritten) => { ..tally, rewritten: tally.rewritten + 1 }
			Rebuilt(Behind) => { ..tally, behind: tally.behind + 1 }
			Unchanged => { ..tally, unchanged: tally.unchanged + 1 }
		}
		Ok({ table, rows: model.rows, next_serial: model.next_serial, site: after, window: w2, since: [], tally: if (view.chunk_count() >= 3) { ..counted, split: counted.split + 1 } else counted })
	}
}

## Run one session and give its tally; the first broken rule crashes with
## the turn it broke at.
run : List(Step) -> Tally
run = |steps| {
	var $session = first_session
	var $n = 0
	for step in steps {
		match advance($session, step) {
			Ok(next) => {
				$session = next
			}
			Err(problem) => crash "view-follow: at turn ${$n.to_str()} (${Str.inspect(step)}): ${problem}"
		}
		$n = $n + 1
	}
	$session.tally
}

# ------------------------------------------------------- the small world

## What a search remembers a session by: the table's rows, changes, count,
## start and phase, the model's rows, the site's query, window and drawn
## rows, the view's ordered keys, window, count and chunks, and the writes
## the site has not followed. The table and the view have no hash.
observed : { session : Session, broken : Try({}, Str) } -> Str
observed = |{ session, broken }| {
	t = session.table
	v = session.site.view
	changes = match t.changes() {
		Rewritten => "rewritten"
		Keyed(record) => Str.inspect(record.fold([], |acc, key, before| acc.append((key, before))).sort_with(|(a, _), (b, _)| if (a < b) Before else if (a > b) After else Same))
	}
	Str.inspect((broken, (sorted_rows(t), changes, TableCore.version(t), TableCore.changes_start(t), TableCore.is_ready(t)), session.rows, (session.site.q, session.window, session.site.drawn), (v.keys(), v.shown_keys(), View.version(v), v.chunk_count()), session.since))
}

sorted_rows : Table(U64, U64) -> List((U64, U64))
sorted_rows = |table| table.to_list().map(|{ key, row }| (key, row)).sort_with(by_key)

## The small world's turns: keyed writes inside, before and after the
## window and of a key not drawn, a run long enough to rebuild, a whole
## rewrite, a new table, a change of the query and of the window (alone and
## with a write), and a write the site sits out.
small_steps : List(Step)
small_steps = [
	writes([Put(5, 7)]),
	writes([Insert(1, 0)]),
	writes([Remove(0)]),
	writes([Update(45 % key_space)]),
	writes([Replace(10, 0), Remove(15)]),
	writes([Fill(0, 16)]),
	writes([All]),
	{ ..writes([Insert(2, 2)]), fresh: Ok(4) },
	{ ..writes([]), query: Ok(2) },
	{ ..writes([]), query: Ok(1) },
	{ ..writes([]), query: Ok(4) },
	writes([Remove(0), Insert(0, 0)]),
	{ ..writes([Put(20, 1)]), window: Ok({ start: 0, count: 2 }) },
	{ ..writes([]), window: Ok({ start: 2, count: U64.highest }) },
	{ ..writes([Put(10, 5)]), skip: Bool.True },
]

small_machine : Model.Machine({ session : Session, broken : Try({}, Str) }, Step)
small_machine = {
	init: { session: first_session, broken: Ok({}) },
	enabled: |_| small_steps,
	step: |state, step| match state.broken {
		Err(_) => state
		Ok(_) => match advance(state.session, step) {
			Ok(session) => { session, broken: Ok({}) }
			Err(problem) => { ..state, broken: Err(problem) }
		}
	},
	rules: [
		Model.always("every turn draws the window of the model's query", |state| state.broken.is_ok()),
		Model.sometimes("a view absorbs its table's changes", |state| state.session.tally.absorbed > 0),
		Model.sometimes("a view rebuilds for many changes", |state| state.session.tally.many > 0),
		Model.sometimes("a view rebuilds for a whole rewrite", |state| state.session.tally.rewritten > 0),
		Model.sometimes("a view finds itself behind its table", |state| state.session.tally.behind > 0),
		Model.sometimes("a view finds its table unchanged", |state| state.session.tally.unchanged > 0),
	],
}

## Every session of four turns of the small world keeps every rule and
## reaches every way `follow` answers.
expect {
	report = Model.explore(small_machine, { depth: 4, key: observed, verify: EveryStep })
	match report.verdict {
		Holds(_) => Bool.True
		_ => crash Model.explain(report)
	}
}

# ---------------------------------------------------------------- examples

## A turn that only writes the table.
writes : List(Op) -> Step
writes = |ops| { skip: Bool.False, query: Err(Same), window: Err(Same), fresh: Err(Kept), ops }

## A row inserted above the window in the event that moves the window down
## by one: one change of the rows drawn, which keeps every row.
one_change_steps : List(Step)
one_change_steps = [
	{ ..writes([Insert(1, 3)]), window: Ok({ start: 2, count: 4 }) },
	{ ..writes([Remove(1)]), window: Ok({ start: 1, count: 4 }) },
	{ ..writes([Put(4, 6), Put(9, 0)]), query: Ok(2), window: Ok({ start: 0, count: 5 }) },
]

## Absorbed writes inside, before and after the window; a run that rebuilds;
## a whole rewrite; a new table; and a turn the site sits out.
reasons_steps : List(Step)
reasons_steps = [
	writes([Update(5), Put(15, 7), Remove(20)]),
	writes([Fill(0, 18)]),
	writes([All]),
	{ ..writes([Insert(2, 1)]), fresh: Ok(5) },
	{ ..writes([Put(3, 3)]), skip: Bool.True },
	writes([Replace(3, 4)]),
	{ ..writes([]), window: Ok({ start: 0, count: U64.highest }) },
	writes([Clear(0, 18)]),
	writes([Fill(3, 10), Insert(23, 2)]),
]

## Chunks of four split and merge under inserts and removes across the
## order, with every row drawn.
chunks_steps : List(Step)
chunks_steps = [
	{ ..writes([Fill(0, 18)]), window: Ok({ start: 0, count: U64.highest }) },
	writes([Remove(3), Remove(4), Remove(5), Remove(6), Remove(7)]),
	writes([Insert(4, 1), Insert(5, 2), Insert(6, 3)]),
	{ ..writes([Update(0), Update(10), Update(17)]), query: Ok(1) },
	{ ..writes([Put(11, 0), Put(12, 4)]), query: Ok(3), window: Ok({ start: 3, count: 5 }) },
]

## Equal-sort ties broken by table entry serial: updating a row keeps its
## serial, removing and reinserting (both same-turn and cross-turn) assigns a
## fresh serial moving it after earlier tied entries, `update_all` preserves
## serials, and a fresh table assigns serials in `from_list` order.
ties_steps : List(Step)
ties_steps = [
	{ ..writes([]), query: Ok(4), window: Ok({ start: 0, count: U64.highest }) },
	writes([Put(0, 3), Replace(5, 3)]),
	writes([Remove(0), Insert(0, 3)]),
	writes([Remove(5)]),
	writes([Insert(5, 3)]),
	writes([All]),
	{ ..writes([Put(1, 0), Put(2, 0)]), query: Ok(5) },
	{ ..writes([Remove(1), Insert(1, 0)]), fresh: Ok(2) },
]

written_cases : List({ name : Str, steps : List(Step) })
written_cases = [
	{ name: "one-change", steps: one_change_steps },
	{ name: "reasons", steps: reasons_steps },
	{ name: "chunks", steps: chunks_steps },
	{ name: "ties", steps: ties_steps },
]

expect written_cases.all(|written| steps_of(bytes_of(written.steps)) == written.steps)

seeded : U64, U64 -> List(U8)
seeded = |seed, n| {
	var $x = seed
	var $out = List.with_capacity(n)
	while $out.len() < n {
		$x = $x.times_wrap(6364136223846793005).plus_wrap(1442695040888963407)
		$out = $out.append($x.shr_zf_wrap(40).to_u8_wrap())
	}
	$out
}

## The tally of a seeded series of `count` sessions.
series : U64 -> Tally
series = |count| range(0, count).fold(
	no_tally,
	|acc, k| {
		t = run(steps_of(seeded(k + 1, 300)))
		{
			absorbed: acc.absorbed + t.absorbed,
			many: acc.many + t.many,
			rewritten: acc.rewritten + t.rewritten,
			behind: acc.behind + t.behind,
			unchanged: acc.unchanged + t.unchanged,
			split: acc.split + t.split,
		}
	},
)

## The seeded series reaches `Absorbed`, every reason to rebuild, an
## unchanged table and a view of three chunks or more.
expect {
	t = series(20)
	t.absorbed > 0 and t.many > 0 and t.rewritten > 0 and t.behind > 0 and t.unchanged > 0 and t.split > 0
}

## The written sessions reach each way `follow` answers.
expect {
	t = run(reasons_steps)
	t.absorbed > 0 and t.many > 0 and t.rewritten > 0 and t.behind > 0 and t.unchanged > 0
}

## A session's bytes, and then as many more as `length` steps take, which
## `seed` stands for. A fuzzer makes short inputs, and a seed stands for a
## long one.
Input : { events : List(U8), seed : U64, length : U8 }

session_of : Input -> List(Step)
session_of = |{ events, seed, length }| steps_of(events.concat(seeded(seed, length.to_u64() * 8)))

## What some walks must do, by name: every way that `follow` can answer. A
## run whose sessions never do one of these fails, so a search that tries
## nothing can't pass.
goals : Tally -> List({ name : Str, reached : Bool })
goals = |tally| [
	{ name: "ten writes absorbed", reached: tally.absorbed >= 10 },
	{ name: "a view rebuilt after many writes", reached: tally.many > 0 },
	{ name: "a view rebuilt after a whole rewrite", reached: tally.rewritten > 0 },
	{ name: "a view rebuilt from too far behind", reached: tally.behind > 0 },
	{ name: "a table that did not change", reached: tally.unchanged > 0 },
	{ name: "a view of three chunks", reached: tally.split > 0 },
]

mark! : Tally => {}
mark! = |tally| {
	for { name, reached } in goals(tally) {
		if reached {
			Star.mark!(name)
		}
	}
}

test! : Input => Fuzz.Outcome
test! = |input| {
	Star.expect_no_leaks!(|| mark!(run(session_of(input))))
	Fuzz.keep
}

ex : Str, List(Step) -> Fuzz.Example(Input)
ex = |name, steps| Fuzz.example({ name, revision: "1", make: || { events: bytes_of(steps), seed: 0, length: 0 } })

fuzz_target = Fuzz.target_with!({
	name: "view-follow",
	examples: written_cases.map(|written| ex(written.name, written.steps)).append(Fuzz.example({ name: "a-walk", revision: "1", make: || { events: [], seed: 12, length: 200 } })),
	generator: {
		seed: Fuzz.u64_in(0, 2_147_483_647),
		length: Fuzz.u8,
		events: Fuzz.list(Fuzz.u8, 400),
	}.Fuzz,
	test!,
	show: |input| Str.inspect({ input, steps: session_of(input) }),
}).with_goals(goals(no_tally).map(|{ name, .. }| name))

## The same property, model and saved inputs used by the standalone app and suite.
FuzzViewFollowProperty := [].{
	target = fuzz_target
}

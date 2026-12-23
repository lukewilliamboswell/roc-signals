import star.Fuzz
import star.Star
import engine.Engine exposing [OrderedTable, Table]
import harness.EngineTurn

## A table that is kept stays as it was, whatever is written to it after.
##
## A write changes a table where it lies when nothing else holds it, so each
## write depends on the count of its holders. An app keeps an old version in
## many ways, and here each way holds a table while each kind of write makes a
## new one from it: in the name that the write read, in a record, in a tag, in a
## list of versions as an undo has them, in a function, in a cell, in the value
## that `update` gives, in a walk, and in a page whose turn sets one cell to the
## old table and writes another. Then the kept table must hold its own rows, and
## the new one the rows of a model.
##
## `WithRecord` gives a function a record and its table, and the function writes the
## one and reads the other. Roc 0.1.0 gets that wrong in a development build
## (`Scaling.known_defects`). It is one example, and the generator never makes it.
##
## The rows are texts on the heap, so that a row that is freed too early or
## changed where it lies is seen too. The measurement around each case must give
## back all that it took.
Op : [Insert, Put, PutNew, Replace, Update, Remove, Apply, UpdateAll, ReplaceAll]

Way : [Named, InRecord, InTag, Versions, InFunction, InCell, InUpdate, Walked, InPage, WithRecord]

Kind : [Keyed, Ordered]

Input : { kind : Kind, op : Op, way : Way, count : U64 }

Item : { key : U64, row : Str }

Rows : List(Item)

## The kept table and the new one, as the rows they hold.
Both : { kept : Rows, next : Rows }

row_at : U64 -> Str
row_at = |key| "row number ${key.to_str()} of the table"

written : U64 -> Str
written = |key| "row number ${key.to_str()} after it was written"

grown : Str -> Str
grown = |row| row.concat(" and grew")

items : U64 -> Rows
items = |n| (0.U64).until(n).fold(List.with_capacity(n), |acc, key| acc.append({ key, row: row_at(key) }))

keyed : U64 -> Table(U64, Str)
keyed = |n| Table.from_list(items(n)) ?? crash "table-versions: distinct keys refused"

ordered : U64 -> OrderedTable(U64, Str)
ordered = |n| OrderedTable.from_list(items(n)) ?? crash "table-versions: distinct keys refused"

# ------------------------------------------------------------ the writes

## Each op writes at `key`, which the table holds, or at a key that it doesn't
## hold: `new_key(key)`.
new_key : U64 -> U64
new_key = |key| key + 1000

write_keyed : Op, Table(U64, Str), U64 -> Table(U64, Str)
write_keyed = |op, table, key| match op {
	Insert => table.insert(new_key(key), written(key))
	Put => table.put(key, written(key))
	PutNew => table.put(new_key(key), written(key))
	Replace => table.replace(key, written(key))
	Update => table.update(key, grown)
	Remove => table.remove(key)
	Apply => table.apply([Put(key, written(key)), Remove(key + 1)])
	UpdateAll => table.update_all(|_, row| grown(row))
	ReplaceAll => table.replace_all(keyed(key))
}

write_ordered : Op, OrderedTable(U64, Str), U64 -> OrderedTable(U64, Str)
write_ordered = |op, table, key| match op {
	Insert => table.insert_at(new_key(key), written(key), Before(key))
	Put => table.put_at(key, written(key), Last)
	PutNew => table.put_at(new_key(key), written(key), Last)
	Replace => table.replace(key, written(key))
	Update => table.update(key, grown)
	Remove => table.remove(key)
	Apply => table.apply([Move(key, Last), Remove(key + 1)])
	UpdateAll => table.update_all(|_, row| grown(row))
	ReplaceAll => table.replace_all(ordered(key))
}

## The same writes in the model. An ordered table takes the place into account.
model : Kind, Op, Rows, U64 -> Rows
model = |kind, op, rows, key| {
	added = { key: new_key(key), row: written(key) }
	at = |change| rows.map(|item| if (item.key == key) { key, row: change(item.row) } else item)
	match op {
		Insert => match kind {
			Keyed => rows.append(added)
			Ordered => rows.map(|item| if (item.key == key) [added, item] else [item]).join()
		}
		PutNew => rows.append(added)
		Put | Replace => at(|_| written(key))
		Update => at(grown)
		Remove => rows.drop_if(|item| item.key == key)
		Apply => match kind {
			Keyed => at(|_| written(key)).drop_if(|item| item.key == key + 1)
			Ordered => rows.drop_if(|item| item.key == key or item.key == key + 1).append({ key, row: row_at(key) })
		}
		UpdateAll => rows.map(|item| { key: item.key, row: grown(item.row) })
		ReplaceAll => items(key)
	}
}

# --------------------------------------------------- one write, by its name

## The table is a name that the function reads again after the write.
named_keyed : Op, Table(U64, Str), U64 -> Both
named_keyed = |op, table, key| match op {
	Insert => {
		next = table.insert(new_key(key), written(key))
		{ kept: table.to_list(), next: next.to_list() }
	}
	Put => {
		next = table.put(key, written(key))
		{ kept: table.to_list(), next: next.to_list() }
	}
	PutNew => {
		next = table.put(new_key(key), written(key))
		{ kept: table.to_list(), next: next.to_list() }
	}
	Replace => {
		next = table.replace(key, written(key))
		{ kept: table.to_list(), next: next.to_list() }
	}
	Update => {
		next = table.update(key, grown)
		{ kept: table.to_list(), next: next.to_list() }
	}
	Remove => {
		next = table.remove(key)
		{ kept: table.to_list(), next: next.to_list() }
	}
	Apply | UpdateAll | ReplaceAll => {
		next = write_keyed(op, table, key)
		{ kept: table.to_list(), next: next.to_list() }
	}
}

named_ordered : Op, OrderedTable(U64, Str), U64 -> Both
named_ordered = |op, table, key| match op {
	Insert => {
		next = table.insert_at(new_key(key), written(key), Before(key))
		{ kept: table.to_list(), next: next.to_list() }
	}
	Put => {
		next = table.put_at(key, written(key), Last)
		{ kept: table.to_list(), next: next.to_list() }
	}
	PutNew => {
		next = table.put_at(new_key(key), written(key), Last)
		{ kept: table.to_list(), next: next.to_list() }
	}
	Replace => {
		next = table.replace(key, written(key))
		{ kept: table.to_list(), next: next.to_list() }
	}
	Update => {
		next = table.update(key, grown)
		{ kept: table.to_list(), next: next.to_list() }
	}
	Remove => {
		next = table.remove(key)
		{ kept: table.to_list(), next: next.to_list() }
	}
	Apply | UpdateAll | ReplaceAll => {
		next = write_ordered(op, table, key)
		{ kept: table.to_list(), next: next.to_list() }
	}
}

# ------------------------------------------------------ the ways to keep one

Room := [Room]

store = Engine.store(
	Room.Room,
	{
		before: Engine.table(Table.empty({})),
		now: Engine.table(Table.empty({})),
		steps_before: Engine.ordered_table(OrderedTable.empty({})),
		steps: Engine.ordered_table(OrderedTable.empty({})),
		asked: Engine.cell(Bool.False),
	}.Engine.Cells,
)

cells = store.cells()

kept_keyed : Op, Way, U64 -> Both
kept_keyed = |op, way, n| {
	key = n // 2
	table = keyed(n)
	match way {
		Named => named_keyed(op, table, key)
		InRecord => {
			was = { label: written(0), table }
			now = { ..was, table: write_keyed(op, was.table, key) }
			{ kept: was.table.to_list(), next: now.table.to_list() }
		}
		InTag => match some_keyed(table) {
			None => { kept: [], next: [] }
			Some(held) => {
				next = write_keyed(op, held, key)
				{ kept: held.to_list(), next: next.to_list() }
			}
		}
		Versions => {
			var $now = table
			var $versions = []
			for at in [0, 1, 2].map(|i| key + i) {
				$versions = $versions.append($now)
				$now = if (at == key) write_keyed(op, $now, at) else $now.put(at, grown(written(at))).remove(at)
			}
			# An undo goes back over the two last versions.
			{ kept: ($versions.get(0) ?? $now).to_list(), next: ($versions.get(1) ?? $now).to_list() }
		}
		InFunction => {
			read = || table.to_list()
			next = write_keyed(op, table, key)
			{ kept: read(), next: next.to_list() }
		}
		InCell => {
			both = store.with_initial(cells.before, table).with_initial(cells.now, table)
			after = both.after([cells.now.update(|was| write_keyed(op, was, key))])
			if after.read(cells.before).to_list() != both.read(cells.now).to_list() {
				crash "table-versions ${Str.inspect(op)}: a store that was kept changed"
			}
			{ kept: after.read(cells.before).to_list(), next: after.read(cells.now).to_list() }
		}
		InUpdate => {
			after = store.with_initial(cells.now, table).after([
				cells.now.update(
					|was| {
						next = write_keyed(op, was, key)
						if (was.to_list() == keyed(n).to_list()) next else crash "table-versions ${Str.inspect(op)}: the table that `update` gave changed"
					},
				),
			])
			{ kept: table.to_list(), next: after.read(cells.now).to_list() }
		}
		Walked => {
			# The walk starts from the table itself, which is read again after it.
			next = table.fold(table, |acc, at, _| if (at == key) write_keyed(op, acc, at) else acc)
			{ kept: table.to_list(), next: next.to_list() }
		}
		InPage => paged(
			{
				start: || store.with_initial(cells.now, table),
				writes: |was| [cells.before.set(was), cells.now.update(|held| write_keyed(op, held, key)), cells.asked.set(Bool.True)],
				now: cells.now.signal(),
				shown: { kept: cells.before.signal(), next: cells.now.signal() }.Engine.Signal.map(|{ kept, next }| { kept: kept.to_list(), next: next.to_list() }),
			},
			judged({ kind: Keyed, op, way, count: n }),
		)
		WithRecord => {
			page = { table, name: written(key) }
			with_record(page.table, page, key)
		}
	}
}

## Writes the row that the record names, and then reads the table beside it.
with_record : Table(U64, Str), { table : Table(U64, Str), name : Str }, U64 -> Both
with_record = |old, page, key| {
	name = page.name
	next = page.table.put(key, name)
	{ kept: old.to_list(), next: next.to_list() }
}

some_keyed : Table(U64, Str) -> [None, Some(Table(U64, Str))]
some_keyed = |table| if (table.len() == 0) None else Some(table)

kept_ordered : Op, Way, U64 -> Both
kept_ordered = |op, way, n| {
	key = n // 2
	table = ordered(n)
	match way {
		Named => named_ordered(op, table, key)
		InRecord => {
			was = { label: written(0), table }
			now = { ..was, table: write_ordered(op, was.table, key) }
			{ kept: was.table.to_list(), next: now.table.to_list() }
		}
		InTag => match some_ordered(table) {
			None => { kept: [], next: [] }
			Some(held) => {
				next = write_ordered(op, held, key)
				{ kept: held.to_list(), next: next.to_list() }
			}
		}
		Versions => {
			var $now = table
			var $versions = []
			for at in [0, 1, 2].map(|i| key + i) {
				$versions = $versions.append($now)
				$now = if (at == key) write_ordered(op, $now, at) else $now.put_at(at, grown(written(at)), First).remove(at)
			}
			{ kept: ($versions.get(0) ?? $now).to_list(), next: ($versions.get(1) ?? $now).to_list() }
		}
		InFunction => {
			read = || table.to_list()
			next = write_ordered(op, table, key)
			{ kept: read(), next: next.to_list() }
		}
		InCell => {
			both = store.with_initial(cells.steps_before, table).with_initial(cells.steps, table)
			after = both.after([cells.steps.update(|was| write_ordered(op, was, key))])
			if after.read(cells.steps_before).to_list() != both.read(cells.steps).to_list() {
				crash "table-versions ${Str.inspect(op)}: a store that was kept changed"
			}
			{ kept: after.read(cells.steps_before).to_list(), next: after.read(cells.steps).to_list() }
		}
		InUpdate => {
			after = store.with_initial(cells.steps, table).after([
				cells.steps.update(
					|was| {
						next = write_ordered(op, was, key)
						if (was.to_list() == items(n)) next else crash "table-versions ${Str.inspect(op)}: the table that `update` gave changed"
					},
				),
			])
			{ kept: table.to_list(), next: after.read(cells.steps).to_list() }
		}
		Walked => {
			next = table.fold(table, |acc, at, _| if (at == key) write_ordered(op, acc, at) else acc)
			{ kept: table.to_list(), next: next.to_list() }
		}
		InPage => paged(
			{
				start: || store.with_initial(cells.steps, table),
				writes: |was| [cells.steps_before.set(was), cells.steps.update(|held| write_ordered(op, held, key)), cells.asked.set(Bool.True)],
				now: cells.steps.signal(),
				shown: { kept: cells.steps_before.signal(), next: cells.steps.signal() }.Engine.Signal.map(|{ kept, next }| { kept: kept.to_list(), next: next.to_list() }),
			},
			judged({ kind: Ordered, op, way, count: n }),
		)
		WithRecord => crash "table-versions: no example writes an ordered table beside its record"
	}
}

some_ordered : OrderedTable(U64, Str) -> [None, Some(OrderedTable(U64, Str))]
some_ordered = |table| if (table.len() == 0) None else Some(table)

## One click on a page keeps the old table in a cell and writes the other. The
## page reads both when it draws, and `judge` crashes when one is wrong.
paged = |{ start, writes, now, shown }, judge| {
	page = Engine.program_store(
		{},
		start,
		|| Engine.element(
			"div",
			[],
			[
				Engine.element("button", [Engine.test_id("write"), Engine.on("click", Engine.handle_by(now, |was, _| writes(was)))], []),
				Engine.text_s({ asked: cells.asked.signal(), shown }.Engine.Signal.map(|{ asked, shown: both }| if (asked) judge(both) else "")),
			],
		),
	)
	at = EngineTurn.turn(EngineTurn.mount(page, { before: [], aimed: "write" }))
	if at.buf.is_empty() {
		crash "table-versions: the page drew nothing after the write"
	}
	right
}

## What `paged` gives: the page judged the rows itself.
right : Both
right = { kept: [], next: [] }

# --------------------------------------------------------------- the check

case_of : Input -> Str
case_of = |{ kind, op, way, .. }| "table-versions ${Str.inspect(kind)}-${Str.inspect(op)}-${Str.inspect(way)}"

## The rows of `rows` that `wanted` doesn't have, for a message.
other_rows : Rows, Rows -> Str
other_rows = |rows, wanted| Str.inspect(rows.drop_if(|item| wanted.contains(item)))

by_key : Item, Item -> [Before, Same, After]
by_key = |a, b| if (a.key < b.key) Before else if (a.key > b.key) After else Same

judged : Input -> (Both -> Str)
judged = |input| |{ kept, next }| {
	in_order = |rows| match input.kind {
		Keyed => rows.sort_with(by_key)
		Ordered => rows
	}
	was = items(input.count)
	if in_order(kept) != was {
		crash "${case_of(input)}: the kept table of ${input.count.to_str()} rows changed, now ${kept.len().to_str()} with ${other_rows(in_order(kept), was)}"
	}
	wanted = in_order(model(input.kind, input.op, was, input.count // 2))
	if in_order(next) != wanted {
		crash "${case_of(input)}: the new table of ${input.count.to_str()} rows is not the model's, it has ${next.len().to_str()} with ${other_rows(in_order(next), wanted)}"
	}
	"right"
}

test! : Input => Fuzz.Outcome
test! = |input| {
	{ value, stats } = Star.measure!(
		"versions",
		|| {
			both = match input.kind {
				Keyed => kept_keyed(input.op, input.way, input.count)
				Ordered => kept_ordered(input.op, input.way, input.count)
			}
			if (input.way == InPage) "right" else judged(input)(both)
		},
	)
	if value != "right" or stats.entry_live_allocs != stats.exit_live_allocs or stats.entry_live_bytes != stats.exit_live_bytes {
		crash "${case_of(input)}: kept allocations: ${Str.inspect(stats)}"
	}
	Fuzz.keep
}

ops : List(Op)
ops = [Insert, Put, PutNew, Replace, Update, Remove, Apply, UpdateAll, ReplaceAll]

ways : List(Way)
ways = [Named, InRecord, InTag, Versions, InFunction, InCell, InUpdate, Walked, InPage]

fuzz_target = Fuzz.target_with!({
	name: "table-versions",
	examples: [Keyed, Ordered].map(|kind| ops.map(|op| ways.map(|way| Fuzz.example({ name: "${Str.inspect(kind)}-${Str.inspect(op)}-${Str.inspect(way)}", revision: "1", make: || { kind, op, way, count: 8 } }))).join()).join().append(Fuzz.example({ name: "Keyed-Put-WithRecord", revision: "1", make: || { kind: Keyed, op: Put, way: WithRecord, count: 8 } })),
	generator: {
		kind: Fuzz.map(Fuzz.u8, |byte| if (byte % 2 == 0) Keyed else Ordered),
		op: Fuzz.map(Fuzz.u8, |byte| ops.get(byte.to_u64() % ops.len()) ?? Put),
		way: Fuzz.map(Fuzz.u8, |byte| ways.get(byte.to_u64() % ways.len()) ?? Named),
		count: Fuzz.u64_in(3, 40),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## The same property and saved inputs used by the standalone app and suite.
FuzzTableVersionsProperty := [].{
	target = fuzz_target
}

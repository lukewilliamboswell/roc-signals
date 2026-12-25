import star.Fuzz
import star.Star
import engine.Core
import engine.Engine exposing [OrderedTable, Table]
import engine.EngineHost
import harness.EngineTurn

## What an app's function makes of the value that the engine gives it is right.
##
## An update gets the value of a cell or of a state and may write it where it
## lies. A function that uses its value twice, in a fold over the value itself or
## as two arguments, depends on the count of its holders, and Roc 0.1.0 counts one
## too few when nothing else holds the value (design.md, "Compiler limitations").
## So the engine must keep a holder of its own while the function runs, or give it
## a copy. Each case is plain app code on each kind of value that an app can keep:
## a list, a record, `Rows`, the tables, and what a request, a post, a service's
## update or an event brings.
##
## A case makes its value in one turn and writes it in the next. The page then
## shows the value and how often the write ran, and both must be what the case
## wants: a second run would give another value, and that isn't the engine's fault.
## The first turn makes the value inside its update. A handler that captured a
## finished value would hold it as well, and the case would test nothing.
Case : [
	ListPair,
	ListFold,
	ListClear,
	RecordFold,
	TablePair,
	TableRecord,
	TableClear,
	OrderedPair,
	SelectablePair,
	StatePair,
	StateFold,
	StateClear,
	StateBy,
	RowsPair,
	Answered,
	AnsweredBySelf,
	Posted,
	Resolved,
	Watched,
	OnResult,
	OnPost,
	Mapped,
	MappedOk,
	MappedErr,
	Arrived,
	Updated,
	Dropped,
	Typed,
	InnerShared,
	InnerApart,
]

cases : List(Case)
cases = [ListPair, ListFold, ListClear, RecordFold, TablePair, TableRecord, TableClear, OrderedPair, SelectablePair, StatePair, StateFold, StateClear, StateBy, RowsPair, Answered, AnsweredBySelf, Posted, Resolved, Watched, OnResult, OnPost, Mapped, MappedOk, MappedErr, Arrived, Updated, Dropped, Typed, InnerShared, InnerApart]

Shelf := [Shelf]

Page : { items : List(U64), name : Str }

Group : { id : U64, items : List(U64) }

store = Engine.store(
	Shelf.Shelf,
	{
		groups: Engine.cell([]),
		list: Engine.cell([]),
		page: Engine.cell({ items: [], name: "" }),
		keyed: Engine.table(Table.empty({})),
		ordered: Engine.ordered_table(OrderedTable.empty({})),
		chosen: Engine.selectable_table({ rows: Table.empty({}), selectable: |_, _| Bool.True }),
		bytes: Engine.cell([]),
		text: Engine.cell(""),
		ran: Engine.cell(0),
	}.Engine.Cells,
)

cells : {
	groups : Engine.Cell(_, List(Group)),
	list : Engine.Cell(_, List(U64)),
	page : Engine.Cell(_, Page),
	keyed : Engine.Cell(_, Table(U64, Str)),
	ordered : Engine.Cell(_, OrderedTable(U64, Str)),
	chosen : Engine.SelectableTable(_, U64, Str),
	bytes : Engine.Cell(_, List(U8)),
	text : Engine.Cell(_, Str),
	ran : Engine.Cell(_, U64),
}
cells = store.cells()

# ------------------------------------------------- the functions of the app

## Writes the one list and then reads the other.
write_then_read : List(U64), List(U64) -> List(U64)
write_then_read = |list, state| {
	written = set(state, 3, 100)
	written.append(list.get(3) ?? 0)
}

set : List(U64), U64, U64 -> List(U64)
set = |list, at, value| list.set(at, value) ?? crash "update-values: the list has no place ${at.to_str()}"

## The first step writes 100 at the end. Only a fold that walks the list that it
## writes meets the 100, and then writes 7.
step : List(U64), U64 -> List(U64)
step = |state, value| if (value == 100) set(state, 0, 7) else set(state, 3, 100)

fold : List(U64) -> List(U64)
fold = |list| list.fold(list, step)

fold_record : Page -> Page
fold_record = |page| page.items.fold(page, |{ items, name }, value| { name, items: step(items, value) })

## Takes the odd ones away, as a command that clears the finished tasks does.
clear : List(U64) -> List(U64)
clear = |list| list.fold(list, |left, id| if (id % 2 == 1) left.drop_if(|other| other == id) else left)

clear_table : Table(U64, Str) -> Table(U64, Str)
clear_table = |table| table.fold(table, |left, key, _| if (key % 2 == 1) left.remove(key) else left)

row_at : U64 -> Str
row_at = |key| "row number ${key.to_str()} of the table"

numbers : List(U64)
numbers = [0, 1, 2, 3, 4, 5, 6, 7]

items_of : List(U64) -> List({ key : U64, row : Str })
items_of = |keys| keys.map(|key| { key, row: row_at(key) })

keyed : {} -> Table(U64, Str)
keyed = |{}| Table.from_list(items_of(numbers)) ?? crash "update-values: distinct keys refused"

ordered : {} -> OrderedTable(U64, Str)
ordered = |{}| OrderedTable.from_list(items_of(numbers)) ?? crash "update-values: distinct keys refused"

## Writes the one table and then puts what the other has into it.
write_then_read_keyed : Table(U64, Str), Table(U64, Str) -> Table(U64, Str)
write_then_read_keyed = |old, table| {
	next = table.put(3, "a text after the write, long enough for the heap")
	next.put(9, old.get(3) ?? "gone")
}

write_then_read_ordered : OrderedTable(U64, Str), OrderedTable(U64, Str) -> OrderedTable(U64, Str)
write_then_read_ordered = |old, table| {
	next = table.replace(3, "a text after the write, long enough for the heap")
	next.put_at(9, old.get(3) ?? "gone", Last)
}

## Writes the table of a record with the record's text, beside the table itself.
with_record : Table(U64, Str), { table : Table(U64, Str), name : Str } -> Table(U64, Str)
with_record = |old, page| {
	name = page.name
	next = page.table.put(3, name)
	next.put(9, old.get(3) ?? "gone")
}

## Adds a row to the one page of rows and then the length of the other.
write_then_read_rows : Engine.Rows(U64), Engine.Rows(U64) -> Engine.Rows(U64)
write_then_read_rows = |old, rows| {
	next = rows.union(row_of(70))
	next.union(row_of(old.len()))
}

row_of : U64 -> Engine.Rows(U64)
row_of = |item| Engine.Rows.distinct([item], |own| "row ${own.to_str()}")

# --------------------------------------------------------------- the pages

button = |id, handler| Engine.element("button", [Engine.test_id(id), Engine.on("click", handler)], [])

## A page with a value of the store.
stored = |{ make, write, shown }| Engine.element(
	"div",
	[],
	[
		button("make", Engine.does([make])),
		button("write", Engine.does([write, ran_once])),
		result(shown),
	],
)

ran_once = cells.ran.update(|ran| ran + 1)

## The value and how often the write ran, in one text.
result = |shown| Engine.text_s({ shown, ran: cells.ran.signal() }.Engine.Signal.map(|{ shown: text, ran }| summary(text, ran)))

summary : Str, U64 -> Str
summary = |text, ran| "[${text}] after ${ran.to_str()} writes"

## A page with a list in a local state.
local = |made, write| Engine.state(
	[],
	|own| Engine.element(
		"div",
		[],
		[
			button("make", own.update(|_| made({}))),
			button("write", write(own).also(Engine.does([ran_once]))),
			result(own.signal().map(Str.inspect)),
		],
	),
)

rows_page = || Engine.state(
	Engine.Rows.by_position([]),
	|own| Engine.element(
		"div",
		[],
		[
			button("make", own.update(|_| Engine.Rows.distinct(numbers.map(|n| n + 10), |item| "row ${item.to_str()}"))),
			button("write", own.update(|rows| write_then_read_rows(rows, rows)).also(Engine.does([ran_once]))),
			result(own.signal().map(|rows| Str.inspect(rows.to_list()))),
		],
	),
)

## A request whose answer is a list that nothing else holds.
ask : Engine.Ask(List(U64), [Refused])
ask = asking(OneShot)

## A request whose error is such a list.
failing : Engine.Ask({}, List(U64))
failing = asking(OneShot).map(|_| Err(List.repeat(5, 4)))

asking : [OneShot, OneShotWithProgress] -> Engine.Ask(List(U64), [Refused])
asking = |delivery| EngineHost.service_ask(
	{
		kind: 1000,
		payload: [],
		handles: [],
		policy: {
			dispose: Keep,
			supersede: Cancel,
			keep_current: Allow,
			delivery: match delivery {
				OneShot => OneShot
				OneShotWithProgress => OneShotWithProgress
			},
			exclusive: 0,
		},
		local_refusal: None,
	},
	|_| Ok(List.repeat(5, 4)),
)

## A list in a local state, which the button posts. The post holds the list while
## the answer writes the state, with `react` of the state and the posted list.
posted = |react| Engine.state(
	[],
	|own| Engine.outbox(
		Engine.on_post(|_| [ask], own.on_result(|list, item, _| react(list, item)).also(Engine.react(|_, _| [ran_once]))),
		|box| Engine.element(
			"div",
			[],
			[
				button("make", own.lift().update(|_| List.repeat(5, 4))),
				button("post", box.post_by(own.lift().signal(), |list, _| [list])),
				result(own.lift().signal().map(Str.inspect)),
			],
		),
	),
)

## What `use` makes of the answer's own list.
of_answer : Try(List(U64), [Refused]), (List(U64) -> List(U64)) -> List(U64)
of_answer = |answered, use| match answered {
	Ok(list) => use(list)
	Err(Refused) => crash "update-values: the request was refused"
}

pair : List(U64) -> List(U64)
pair = |list| write_then_read(list, list)

## Pages that ask when they mount. The reaction isn't one of two (`also`), because
## the second would hold the answer while the first uses it.
watched = Engine.watch(Engine.const(1.U64), |_| [ask], Engine.react(|_, answered| [cells.list.set(of_answer(answered, fold)), ran_once]))

resolved = |asked, use| Engine.resource(
	Engine.const(1.U64),
	{ init: { list: [], ran: 0 }, pending: |old, _| old, plan: |_| [asked], resolve: |{ list: _, ran }, _, answered| { list: use(answered), ran: ran + 1 } },
	|own| Engine.element("p", [], [Engine.text_s(own.map(|{ list, ran }| summary(Str.inspect(list), ran)))]),
)

own_result = Engine.state(
	{ list: [], ran: 0 },
	|own| Engine.element(
		"p",
		[],
		[
			Engine.text_s(own.signal().map(|{ list, ran }| summary(Str.inspect(list), ran))),
			Engine.watch(Engine.const(1.U64), |_| [ask], own.on_result(|{ list: _, ran }, _, answered| { list: of_answer(answered, fold), ran: ran + 1 })),
		],
	),
)

post_result = Engine.outbox(
	Engine.on_post(|_| [ask], Engine.react(|_, answered| [cells.list.set(of_answer(answered, pair)), ran_once])),
	|box| Engine.element("div", [], [button("post", box.post_by(Engine.const({}), |_, _| [{}])), result(cells.list.signal().map(Str.inspect))]),
)

## A page with a request that goes on and sends its updates first.
updated = Engine.watch(
	Engine.const(1.U64),
	|_| [asking(OneShotWithProgress)],
	EngineHost.with_updates(Engine.ignore({}), {}, EngineHost.react_update(|_, update| [cells.bytes.set(update.payload.fold(update.payload, |state, value| if (value == 100) (state.set(0, 7) ?? state) else (state.set(3, 100) ?? state))), ran_once])),
)

## A list that arrives with an event, as dropped files do.
dropped = EngineHost.on_handles({ event: "drop", kind: 2, policy: { prevent: False, stop: False }, decode: |_, _| Ok(List.repeat(5, 4)) }, Engine.handle(|list| [cells.list.set(fold(list)), ran_once]))

typed : Str
typed = "a text that is typed into a field, long enough for the heap"

twice : Str, Str -> Str
twice = |text, own| {
	louder = own.with_ascii_uppercased()
	"${louder}; ${text}"
}

## A list of groups, and in each row a list of that group alone, whose button writes
## the numbers of its item and then reads them. The outer row holds the same numbers.
nested = |inner| Engine.element(
	"div",
	[],
	[
		button("make", Engine.does([cells.groups.update(|_| [1, 2].map(|id| { id, items: List.repeat(5, 4) }))])),
		result({ list: cells.list.signal(), groups: cells.groups.signal() }.Engine.Signal.map(|{ list, groups }| "${Str.inspect(list)} of ${Str.inspect(groups.map(|group| group.items))}")),
		Engine.each(cells.groups.signal().map(|groups| Engine.Rows.distinct(groups, |group| group.id.to_str())), |row| Engine.element("section", [], [inner(row)])),
	],
)

inner_of = |row| Engine.each(
	row.field(|group| Engine.Rows.distinct([group], |own| own.id.to_str())),
	|item| Engine.element(
		"button",
		[
			Engine.test_id_s(item.key().map(|key| if (key == "1") "write" else "other")),
			Engine.on("click", Engine.handle_by(item.field(|group| group), |group, _| [cells.list.set(write_then_read(group.items, group.items)), ran_once])),
		],
		[],
	),
)

view = |case| match case {
	ListPair => stored({ make: cells.list.update(|_| List.repeat(5, 4)), write: cells.list.update(|list| write_then_read(list, list)), shown: listed })
	ListFold => stored({ make: cells.list.update(|_| List.repeat(5, 4)), write: cells.list.update(fold), shown: listed })
	ListClear => stored({ make: cells.list.update(|_| numbers.map(|n| n)), write: cells.list.update(clear), shown: listed })
	RecordFold => stored({ make: cells.page.update(|page| { ..page, items: List.repeat(5, 4) }), write: cells.page.update(fold_record), shown: cells.page.signal().map(|page| Str.inspect(page.items)) })
	TablePair => stored({ make: cells.keyed.update(|table| table.replace_all(keyed({}))), write: cells.keyed.update(|table| write_then_read_keyed(table, table)), shown: cells.keyed.signal().map(keyed_text) })
	TableRecord => stored({
		make: cells.keyed.update(|table| table.replace_all(keyed({}))),
		write: cells.keyed.update(
			|table| {
				page = { table, name: row_at(77) }
				with_record(page.table, page)
			},
		),
		shown: cells.keyed.signal().map(keyed_text),
	})
	TableClear => stored({ make: cells.keyed.update(|table| table.replace_all(keyed({}))), write: cells.keyed.update(clear_table), shown: cells.keyed.signal().map(keyed_text) })
	OrderedPair => stored({ make: cells.ordered.update(|table| table.replace_all(ordered({}))), write: cells.ordered.update(|table| write_then_read_ordered(table, table)), shown: cells.ordered.signal().map(|table| rows_text(table.to_list())) })
	SelectablePair => stored({ make: cells.chosen.rows.update(|table| table.replace_all(keyed({}))), write: cells.chosen.rows.update(|table| write_then_read_keyed(table, table)), shown: cells.chosen.rows.signal().map(keyed_text) })
	StatePair => local(|{}| List.repeat(5, 4), |own| own.update(|list| write_then_read(list, list)))
	StateFold => local(|{}| List.repeat(5, 4), |own| own.update(fold))
	StateClear => local(|{}| numbers.map(|n| n), |own| own.update(clear))
	StateBy => local(|{}| List.repeat(5, 4), |own| own.update_by(own.signal(), |list, read| write_then_read(read, list)))
	RowsPair => rows_page()
	Answered => posted(|list, _| fold(list))
	AnsweredBySelf => posted(|list, _| write_then_read(list, list))
	Posted => posted(|list, item| write_then_read(item, list))
	Resolved => resolved(ask, |answered| of_answer(answered, fold))
	Mapped => resolved(ask.map(|answered| Ok(of_answer(answered, fold))), |answered| answered ?? [])
	MappedOk => resolved(ask.map_ok(fold), |answered| answered ?? [])
	MappedErr => resolved(
		failing.map_err(fold),
		|answered| match answered {
			Ok({}) => []
			Err(list) => list
		},
	)
	Arrived => Engine.element("div", [], [result(listed)])
	Watched => Engine.element("div", [], [result(listed), watched])
	OnResult => own_result
	OnPost => post_result
	Updated => Engine.element("div", [], [result(cells.bytes.signal().map(Str.inspect)), updated])
	Dropped => Engine.element("div", [Engine.test_id("at"), dropped], [result(listed)])
	Typed => Engine.element("div", [Engine.test_id("at"), Engine.on("input", Engine.handle(|text| [cells.text.set(twice(text, text)), ran_once]))], [result(cells.text.signal())])
	InnerShared => nested(inner_of)
	InnerApart => nested(|row| Engine.remount_on(Engine.const(0.U64), || inner_of(row)))
}

listed = cells.list.signal().map(Str.inspect)

by_key : { key : U64, row : Str }, { key : U64, row : Str } -> [Before, Same, After]
by_key = |a, b| if (a.key < b.key) Before else if (a.key > b.key) After else Same

keyed_text : Table(U64, Str) -> Str
keyed_text = |table| rows_text(table.to_list().sort_with(by_key))

## The keys, and the texts at the two keys that a case writes.
rows_text : List({ key : U64, row : Str }) -> Str
rows_text = |rows| {
	at = |key| rows.keep_if(|item| item.key == key).map(|item| item.row)
	"${Str.inspect(rows.map(|item| item.key))} ${Str.join_with(at(3).concat(at(9)), "; ")}"
}

# --------------------------------------------------------------- the check

## What the page shows after the one write.
wanted : Case -> Str
wanted = |case| match case {
	ListPair | StatePair | StateBy | AnsweredBySelf | Posted | OnPost => "[5, 5, 5, 100, 5]"
	ListFold | RecordFold | StateFold | Answered | Resolved | Mapped | MappedOk | MappedErr | Arrived | Watched | OnResult | Updated | Dropped => "[5, 5, 5, 100]"
	ListClear | StateClear => "[0, 2, 4, 6]"
	TablePair | OrderedPair | SelectablePair => "[0, 1, 2, 3, 4, 5, 6, 7, 9] a text after the write, long enough for the heap; row number 3 of the table"
	TableRecord => "[0, 1, 2, 3, 4, 5, 6, 7, 9] row number 77 of the table; row number 3 of the table"
	TableClear => "[0, 2, 4, 6] "
	RowsPair => "[10, 11, 12, 13, 14, 15, 16, 17, 70, 8]"
	Typed => "A TEXT THAT IS TYPED INTO A FIELD, LONG ENOUGH FOR THE HEAP; ${typed}"
	InnerShared | InnerApart => "[5, 5, 5, 100, 5] of [[5, 5, 5, 5], [5, 5, 5, 5]]"
}

test! : Case => Fuzz.Outcome
test! = |case| {
	program = Engine.program_store({ max_inflight: 4 }, || store.with_initial(cells.ran, 0), || Engine.element("main", [], [button("none", Engine.does([])), view(case)]))
	aimed = match case {
		Answered | AnsweredBySelf | Posted => answered(EngineTurn.turn(EngineTurn.mount(program, { before: ["make"], aimed: "post" })))
		OnPost => answered(EngineTurn.turn(EngineTurn.mount(program, { before: [], aimed: "post" })))
		Resolved | Mapped | MappedOk | MappedErr | Watched | OnResult => answered(EngineTurn.mount(program, { before: [], aimed: "none" }))
		Updated => {
			at = EngineTurn.mount(program, { before: [], aimed: "none" })
			EngineTurn.result(at, Core.fx_live(at.page).last() ?? crash "update-values: no request in flight", update)
		}
		Arrived => {
			receiving = EngineHost.with_root_ingress(program, { expect_initial: False, decode: |_, _, _| Ok(List.repeat(5, 4)), handler: Engine.handle(|list| [cells.list.set(fold(list)), ran_once]) })
			at = EngineTurn.mount(receiving, { before: [], aimed: "none" })
			{ ..at, event: |page, buf, wbuf, _, _, record| EngineHost.deliver_ingress(page, buf, wbuf, 1, record, []) }
		}
		Dropped => {
			at = EngineTurn.mount_on(program, { before: [], aimed: "at", event: "drop", payload: [] })
			{ ..at, event: |page, buf, wbuf, node, handler, record| Core.handle_ingress(page, buf, wbuf, node, handler, record, []) }
		}
		Typed => EngineTurn.mount_on(program, { before: [], aimed: "at", event: "input", payload: typed.to_utf8() })
		_ => EngineTurn.mount(program, { before: ["make"], aimed: "write" })
	}
	drawn = Str.from_utf8_lossy(EngineTurn.turn(aimed).buf)
	text = summary(wanted(case), 1)
	if !drawn.contains(text) {
		crash "update-values ${Str.inspect(case)}: the page must show ${text}, and it wrote ${drawn}"
	}
	Fuzz.keep
}

## An update of a service, with four fives as its body.
update : List(U8)
update = [32, 0, 1, 0, 0, 0, 0, 0, 4, 0, 0, 0, 5, 5, 5, 5]

## The page with the answer of its one request as the next turn.
answered = |at| EngineTurn.result(at, Core.fx_live(at.page).last() ?? crash "update-values: no request in flight", answer)

## A service's last answer, without a body.
answer : List(U8)
answer = [32, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]

fuzz_target = Fuzz.target_with!({
	name: "update-values",
	examples: cases.map(|case| Fuzz.example({ name: Str.inspect(case), revision: "1", make: || case })),
	generator: Fuzz.map(Fuzz.u8, |byte| cases.get(byte.to_u64() % cases.len()) ?? ListPair),
	test!,
	show: Str.inspect,
})

## The same property and saved inputs used by the standalone app and suite.
FuzzUpdateValuesProperty := [].{
	target = fuzz_target
}

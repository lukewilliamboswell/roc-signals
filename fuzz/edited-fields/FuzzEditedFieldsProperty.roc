import star.Fuzz
import engine.Engine
import engine.EngineHost
import pf.Dom

## After every turn, a field shows what the app holds, whatever the user typed
## and whatever the app made of it (`Engine.attr_edited`).
##
## The page has two fields on one store cell; one on a local state, in a
## branch that comes and goes; and in each row of a table one on the row and
## one whose text never changes. The app stores an edit as typed, trims it,
## puts another text in its place or refuses it, by a rule on the text alone.
##
## The test keeps the host's side of the contract. Before it sends an edit,
## the field's attribute takes the typed text. When the user types on before
## the host has applied an earlier turn, of an edit or of a button, it leaves
## this field's attribute out of that turn's commands. It keeps the app's side
## in a plain record, which the page must equal after each turn.
##
## The low three bits of `step` say what one step does: an edit, a write or an
## edit answered after the user typed on, a branch or a row that comes or
## goes, so that the next row takes a used place, or a button that writes
## every text in one turn. The others name the field or the row, and `text`
## the texts.
Input : List({ step : U8, text : U8 })

Room := [Room]

store = Engine.store(
	Room.Room,
	{
		text: Engine.cell("start"),
		on: Engine.cell(True),
		rows: Engine.table(Engine.Table.empty({})),
		query: Engine.cell({}),
	}.Engine.Cells,
)

cells = store.cells()

starting : Engine.Table(U64, Str)
starting = Engine.Table.from_list([{ key: 0, row: "zero" }, { key: 1, row: "one" }, { key: 2, row: "two" }]) ?? crash "edited-fields: distinct keys refused"

fixed : Str
fixed = "fixed"

## What the app stores for an edit from `held` to `typed`.
rule : Str, Str -> Str
rule = |held, typed| if typed.starts_with("!") {
	held
} else if typed.starts_with("=") {
	"other"
} else {
	typed.trim()
}

typed_texts : List(Str)
typed_texts = ["a", "ab", "ab ", " ", "", "!no", "=", "other"]

typed_at : U64 -> Str
typed_at = |at| typed_texts.get(at % 8) ?? crash "edited-fields: eight texts"

field = |name, value, on_edit| Engine.element("ui-field", [Engine.test_id(name), Engine.attr_edited({ name: "value", value, event: "input", shown: |sent| sent, on_edit })], [])

button = |name, handler| Engine.element("button", [Engine.test_id(name), Engine.on("click", handler)], [])

## Every text of the store, written by one decision.
write_all = Engine.handle(|text| [cells.text.set(text), cells.rows.update(|table| table.update_all(|_, _| text))])

view = || Engine.element(
	"main",
	[],
	[
		field("left", cells.text.signal(), Engine.handle_by(cells.text.signal(), |held, typed| [cells.text.set(rule(held, typed))])),
		field("right", cells.text.signal(), Engine.handle_by(cells.text.signal(), |held, typed| [cells.text.set(rule(held, typed))])),
		button("branch", Engine.does([cells.on.update(|on| !on)])),
		button("all", write_all),
		button("add", Engine.handle(|key| [cells.rows.update(|table| table.put(U64.from_str(key) ?? 0, "new"))])),
		button("drop", Engine.handle(|key| [cells.rows.update(|table| table.remove(U64.from_str(key) ?? 0))])),
		Engine.when(
			cells.on.signal(),
			|| Engine.state("own", |own| Engine.element("div", [], [field("own", own.signal(), own.set_value(rule))])),
			|| Engine.text(""),
		),
		Engine.element(
			"ul",
			[],
			[
				Engine.table_view(
					cells.rows,
					{ query: cells.query.signal(), plan: |_| { keep: |_, _| True, sort: |key, _| key }, window: Engine.const(Engine.every_row) },
					|key, row| Engine.element(
						"li",
						[Engine.test_id_s(key.map(|at| "row ${at.to_str()}"))],
						[
							field("text", row.signal(), Engine.handle_by(key, |at, typed| [cells.rows.update(|table| table.update(at, |held| rule(held, typed)))])),
							field("fixed", Engine.const(fixed), Engine.does([])),
						],
					),
				),
			],
		),
	],
)

program = |_| Engine.program_store({}, || store.with_initial(cells.rows, starting), view)

## What the app holds.
Held : { text : Str, own : [Gone, Own(Str)], rows : List({ key : U64, text : Str }) }

## A field of the page.
Field : [Left, Right, OwnField, RowText(U64), RowFixed(U64)]

fields : Held -> List(Field)
fields = |{ own, rows, .. }| [Left, Right].concat(if (own == Gone) [] else [OwnField]).concat(rows.map(|{ key, .. }| [RowText(key), RowFixed(key)]).join())

text_of : Held, Field -> Str
text_of = |held, at| match at {
	Left | Right => held.text
	OwnField => match held.own {
		Own(text) => text
		Gone => crash "edited-fields: the branch is gone"
	}
	RowText(key) => held.rows.find_first(|row| row.key == key).map_ok(|row| row.text) ?? crash "edited-fields: no such row"
	RowFixed(_) => fixed
}

stored : Held, Field, Str -> Held
stored = |held, at, typed| {
	text = rule(text_of(held, at), typed)
	match at {
		Left | Right => { ..held, text }
		OwnField => { ..held, own: Own(text) }
		RowText(key) => { ..held, rows: held.rows.map(|row| if (row.key == key) { ..row, text } else row) }
		RowFixed(_) => held
	}
}

named : Dom.Model, U64, Str -> U64
named = |dom, from, name| Dom.find(dom, from, |node| Dom.attr_of(node, "data-testid") == name) ?? crash "edited-fields: no ${name}"

node_of : Dom.Model, Field -> U64
node_of = |dom, at| match at {
	Left => named(dom, dom.root, "left")
	Right => named(dom, dom.root, "right")
	OwnField => named(dom, dom.root, "own")
	RowText(key) => named(dom, named(dom, dom.root, "row ${key.to_str()}"), "text")
	RowFixed(key) => named(dom, named(dom, dom.root, "row ${key.to_str()}"), "fixed")
}

shows : Dom.Model, Field -> Str
shows = |dom, at| Dom.attr_of(Dom.node(dom, node_of(dom, at)), "value")

played : Input -> {}
played = |steps| {
	driver = EngineHost.driver(program({}))
	(page, mounted, _) = (driver.init)([])
	send = |held, dom, node, event, text| {
		target = Dom.target(dom, node, event, True) ?? crash "edited-fields: no ${event} handler"
		(next, commands, _) = (driver.event)(held, [], [], target.node, target.handler, text.to_utf8())
		(next, commands)
	}
	press = |{ page: before, dom, .. }, name, text| {
		(after, commands) = send(before, dom, named(dom, dom.root, name), "click", text)
		(after, Dom.apply(dom, commands))
	}
	edit = |{ page: before, dom, held }, at, texts| {
		node = node_of(dom, at)
		texts.fold(
			{ page: before, dom, held },
			|now, typed| {
				typing = Dom.set_attr_on(now.dom, node, "value", typed)
				(after, commands) = send(now.page, typing, node, "input", typed)
				{ page: after, dom: Dom.apply(typing, commands), held: stored(now.held, at, typed) }
			},
		)
	}
	start = { page, dom: Dom.apply(Dom.with_own_controls({}), mounted), held: { text: "start", own: Own("own"), rows: [{ key: 0, text: "zero" }, { key: 1, text: "one" }, { key: 2, text: "two" }] } }
	write = |{ page: before, dom: was, held }, text| {
		(after, dom) = press({ page: before, dom: was, held }, "all", text)
		{ page: after, dom, held: { ..held, text, rows: held.rows.map(|row| { ..row, text }) } }
	}
	_ = steps.fold(
		start,
		|now, { step, text: texts }| {
			chosen = (step // 8).to_u64()
			first = typed_at(texts.to_u64())
			second = typed_at((texts // 8).to_u64())
			all = fields(now.held)
			at = all.get(chosen % all.len()) ?? crash "edited-fields: no field"
			next = match step % 8 {
				0 => {
					(after, dom) = press(now, "branch", "")
					{ page: after, dom, held: { ..now.held, own: if (now.held.own == Gone) Own("own") else Gone } }
				}
				1 => write(now, first)
				2 => {
					key = chosen % 4
					if now.held.rows.any(|row| row.key == key) {
						(after, dom) = press(now, "drop", key.to_str())
						{ page: after, dom, held: { ..now.held, rows: now.held.rows.drop_if(|row| row.key == key) } }
					} else {
						(after, dom) = press(now, "add", key.to_str())
						{ page: after, dom, held: { ..now.held, rows: now.held.rows.append({ key, text: "new" }) } }
					}
				}
				3 => edit(write(now, first), at, [second])
				4 => edit(now, at, [first, second])
				_ => edit(now, at, [first])
			}
			match (driver.settled)(next.page) {
				Ok(_) => {}
				Err({ note, .. }) => crash "edited-fields: ${Str.inspect(step)} in ${Str.inspect(steps)} left the page unsettled: ${note}"
			}
			for each in fields(next.held) {
				if shows(next.dom, each) != text_of(next.held, each) {
					crash "edited-fields: after ${Str.inspect(step)} in ${Str.inspect(steps)} the field ${Str.inspect(each)} shows ${Str.inspect(shows(next.dom, each))} and the app holds ${Str.inspect(text_of(next.held, each))}"
				}
			}
			next
		},
	)
	{}
}

test! : Input => Fuzz.Outcome
test! = |steps| {
	played(steps.take_first(32))
	Fuzz.keep
}

example : Str, Input -> Fuzz.Example(Input)
example = |name, steps| Fuzz.example({ name, revision: "2", make: || steps })

## The steps by name. A field is named by its place in `fields`: the two on
## the cell, the one in the branch while it is there, then two for each row.
type_in : U8, U8 -> { step : U8, text : U8 }
type_in = |place, text| { step: place * 8 + 5, text }

type_twice : U8, U8, U8 -> { step : U8, text : U8 }
type_twice = |place, first, second| { step: place * 8 + 4, text: second * 8 + first }

## A write of every text, applied after the user has typed into a field. To
## the engine this is a write and then an edit, an order other steps reach
## too. It shows the host's side: the write's text for this field may be left
## out, and the field still ends with what the app holds.
write_then_type : U8, U8, U8 -> { step : U8, text : U8 }
write_then_type = |place, first, second| { step: place * 8 + 3, text: second * 8 + first }

write_every : U8 -> { step : U8, text : U8 }
write_every = |text| { step: 1, text }

flip_branch : { step : U8, text : U8 }
flip_branch = { step: 0, text: 0 }

flip_row : U8 -> { step : U8, text : U8 }
flip_row = |key| { step: key * 8 + 2, text: 0 }

texts_in : List(U8) -> Input
texts_in = |places| places.map(|place| [0, 1, 2, 3, 4, 5, 6, 7].map(|text| type_in(place, text))).join()

fuzz_target = Fuzz.target_with!({
	name: "edited-fields",
	examples: [
		example("each-text", texts_in([0, 1, 2])),
		example("each-text-in-a-row", texts_in([3, 4, 5, 6])),
		# Stored, stored again, refused twice, and replaced twice.
		example("again", [type_in(0, 1), type_in(0, 1), type_in(0, 5), type_in(0, 5), type_in(1, 6), type_in(1, 6)]),
		# "ab " is trimmed and "ab" typed before the answer is applied.
		example("early", [type_twice(0, 2, 1), type_twice(2, 2, 5), type_twice(3, 5, 0), type_twice(4, 0, 1), write_then_type(0, 0, 1), write_then_type(3, 0, 5), write_then_type(6, 3, 4)]),
		# The branch's own field edited, then again after it came back.
		example("branch", [type_in(2, 1), flip_branch, type_in(0, 1), flip_branch, type_in(2, 5), type_in(2, 1), type_in(2, 2)]),
		# Row 1 edited and dropped, put in the used place, and edited there,
		# where it is the last of three. Then row 3 in the place of row 0.
		example("places", [type_in(5, 1), type_in(6, 1), flip_row(1), flip_row(1), type_in(7, 5), type_in(7, 2), type_in(8, 0), type_in(8, 1), flip_row(0), flip_row(3), type_in(7, 5), type_in(8, 0), type_in(7, 1)]),
		example("every", [write_every(0), type_in(5, 5), write_every(0), write_every(3), type_in(0, 6), write_every(7), type_in(3, 1), write_every(7)]),
	],
	generator: Fuzz.list({ step: Fuzz.u8, text: Fuzz.u8 }.Fuzz, 32),
	test!,
	show: Str.inspect,
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzEditedFieldsProperty := [].{
	target = fuzz_target
}

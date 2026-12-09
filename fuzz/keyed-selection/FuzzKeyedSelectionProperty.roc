import star.Fuzz
import star.Star
import engine.Core
import pf.Dom
import engine.Engine exposing [Elem, Table]

## Keyed selections read by drawn rows: bytes decode into a session of
## decisions over one app, and after every decision the page must be what
## a model of the selections says, the engine must be settled, and the
## work must be what the write names.
##
## The app draws a table view of sixteen rows through a window, inside a
## `when`, and an `each` of eight text keys. Each drawn row of the view
## reads two selections: `keyed_table` over a table of picked keys (its
## class) and `keyed_maybe` over a focused key (its `data-focus`); each row
## of the `each` reads `keyed` over the focused key as text. A decision
## toggles one or two keys of the picks (keyed writes), rewrites the picks
## whole, undoes the last turn that wrote them through their inverse,
## moves or clears the focus, scrolls the window (alone, or with a toggle
## in the same event), or shows or hides the view.
##
## After every step:
## - every drawn row's class and `data-focus`, and every `each` row's
##   `data-focus`, are the model's;
## - the engine is settled (`Core.settled`): no reader is stale and every
##   selector is up to date with what it reads;
## - a decision that writes only the picks evaluates exactly the drawn
##   rows of the keys it wrote when they are fewer than the rows drawn, and
##   every drawn row otherwise (a rewrite, or as many keys as rows), and
##   no row for keys outside the window; a focus change evaluates the rows
##   of the key it left and the key it selects, in both sites; in both
##   cases the attribute writes are the rows whose reading changed;
## - live allocations return to where they were (`Star.expect_no_leaks!`).

Tag := [KeyedSelection]

## The keys of the drawn table: 0 to 15.
key_space : U64
key_space = 16

## The keys of the `each`, as text: "0" to "7".
name_keys : List(Str)
name_keys = ["0", "1", "2", "3", "4", "5", "6", "7"]

## The rows of the drawn table.
items : Table(U64, Str)
items = match Table.from_list([0.U64, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15].map(|key| { key, row: "item ${key.to_str()}" })) {
	Ok(table) => table
	Err(DuplicateKey(_)) => crash "keyed-selection: the item keys repeat"
}

store = Engine.store(
	Tag.KeyedSelection,
	{
		items: Engine.table(items),
		picked: Engine.table(Table.empty({})),
		focus: Engine.cell(Unselected),
		window: Engine.cell({ start: 0.U64, count: 4.U64 }),
		shown: Engine.cell(True),
	}.Engine.Cells,
)

cells = store.cells()

## One decision of the session.
Op : [Toggle(List(U64)), Rewrite(List(U64)), Undo, Focus(U64), Unfocus, Scroll({ start : U64, count : U64 }), ScrollToggle({ start : U64, count : U64 }, U64), Show, Hide]

## Decode one decision from two bytes.
op_of : U8, U8 -> Op
op_of = |a, b| {
	low = b.to_u64() % key_space
	high = (b.to_u64() // key_space) % key_space
	at = { start: low, count: 1 + high % 6 }
	match a % 12 {
		0 | 1 | 2 => Toggle([low])
		3 => Toggle([low, high])
		4 => Rewrite(distinct([low, high]))
		5 => Undo
		6 | 7 => Focus(low)
		8 => Unfocus
		9 => Scroll(at)
		10 => ScrollToggle(at, high)
		_ => if (b % 2 == 0) Show else Hide
	}
}

## The distinct members of a list, in increasing order.
distinct : List(U64) -> List(U64)
distinct = |keys| keys.sort_with(|x, y| if (x < y) Before else if (x > y) After else Same).fold([], |seen, key| if (seen.last() == Ok(key)) seen else seen.append(key))

## The text a decision travels as, through the control's `input` event.
payload_of : Op -> Str
payload_of = |op| match op {
	Toggle(keys) => "t${words(keys)}"
	Rewrite(keys) => "r${words(keys)}"
	Undo => "u"
	Focus(key) => "f${words([key])}"
	Unfocus => "n"
	Scroll(at) => "s${words([at.start, at.count])}"
	ScrollToggle(at, key) => "b${words([at.start, at.count, key])}"
	Show => "w"
	Hide => "h"
}

## Numbers as a comma-separated text.
words : List(U64) -> Str
words = |keys| Str.join_with(keys.map(|key| key.to_str()), ",")

## The decision a payload names.
op_from : Str -> Op
op_from = |payload| {
	bytes = payload.to_utf8()
	numbers = (Str.from_utf8(bytes.drop_first(1)) ?? "").split_on(",").keep_oks(|part| U64.from_str(part))
	at = { start: numbers.get(0) ?? 0, count: numbers.get(1) ?? 1 }
	match bytes.first() ?? 0 {
		't' => Toggle(numbers)
		'r' => Rewrite(numbers)
		'u' => Undo
		'f' => Focus(numbers.first() ?? 0)
		'n' => Unfocus
		's' => Scroll(at)
		'b' => ScrollToggle(at, numbers.get(2) ?? 0)
		'w' => Show
		_ => Hide
	}
}

## The picks with every key of `written` toggled, one keyed write each.
toggled : Table(U64, {}), List(U64) -> Table(U64, {})
toggled = |table, written| written.fold(table, |held, key| if (held.contains(key)) held.remove(key) else held.insert(key, {}))

## The writes a decision makes, given the picks before it writes.
writes_of : Op, Table(U64, {}) -> List(Engine.Write(_))
writes_of = |op, before| match op {
	Toggle(keys) => [cells.picked.update(|table| toggled(table, keys))]
	Rewrite(keys) =>
		match Table.from_list(keys.map(|key| { key, row: {} })) {
			Ok(table) => [cells.picked.set(table)]
			Err(DuplicateKey(_)) => crash "keyed-selection: a rewrite names one key twice"
		}
	Undo =>
		match before.inverse() {
			Ok(writes) => [cells.picked.update(|table| table.apply(writes))]
			Err(Rewritten) => []
		}
	Focus(key) => [cells.focus.set(Selected(key))]
	Unfocus => [cells.focus.set(Unselected)]
	Scroll(at) => [cells.window.set(at)]
	ScrollToggle(at, key) => [cells.picked.update(|table| toggled(table, [key])), cells.window.set(at)]
	Show => [cells.shown.set(True)]
	Hide => [cells.shown.set(False)]
}

## The page: the control, the view in its `when`, and the `each`.
page : {} -> Elem(Engine.StoreRoot(_))
page = |{}| {
	picked = Engine.keyed_table(cells.picked, |held| if (held.is_ok()) "picked" else "")
	focused = Engine.keyed_maybe(cells.focus.signal(), "focused", "")
	named = Engine.keyed(
		cells.focus.signal().map(
			|held| match held {
				Selected(key) => key.to_str()
				Unselected => ""
			},
		),
		"focused",
		"",
	)
	Engine.element(
		"main",
		[],
		[
			Engine.element("input", [Engine.test_id("control"), Engine.on("input", Engine.handle_by(cells.picked.signal(), |before, payload| writes_of(op_from(payload), before)))], []),
			Engine.when(
				cells.shown.signal(),
				|| Engine.element(
					"ul",
					[Engine.test_id("rows")],
					[
						Engine.table_view(
							cells.items,
							{ query: Engine.const({}), plan: |_| { keep: |_, _| True, sort: |key, _| key }, window: cells.window.signal() },
							|key, _row| Engine.element("li", [Engine.test_id_s(key.map(|k| k.to_str())), Engine.class_s(picked.select()), Engine.attr_s("data-focus", focused.select())], []),
						),
					],
				),
				|| Engine.text(""),
			),
			Engine.element("ol", [Engine.test_id("names")], [Engine.each(Engine.const(Engine.Rows.distinct(name_keys, |key| key)), |row| Engine.element("li", [Engine.test_id_s(row.key()), Engine.attr_s("data-focus", row.select(named))], []))]),
		],
	)
}

## The model: the picks, what undoing their last writing turn gives, the
## focus, the window and whether the view is shown.
Model : { picked : List(U64), before : [Keyed(List(U64)), Rewritten], focus : [Selected(U64), Unselected], window : { start : U64, count : U64 }, shown : Bool }

model_start : Model
model_start = { picked: [], before: Keyed([]), focus: Unselected, window: { start: 0, count: 4 }, shown: True }

## The picks with each of `keys` toggled.
model_toggled : List(U64), List(U64) -> List(U64)
model_toggled = |picked, keys| distinct(keys.fold(picked, |held, key| if (held.contains(key)) held.drop_if(|k| k == key) else held.append(key)))

## The model after a decision.
model_after : Model, Op -> Model
model_after = |m, op| match op {
	Toggle(keys) => { ..m, picked: model_toggled(m.picked, keys), before: Keyed(m.picked) }
	Rewrite(keys) => { ..m, picked: distinct(keys), before: Rewritten }
	Undo =>
		match m.before {
			Keyed(earlier) => { ..m, picked: earlier, before: Keyed(m.picked) }
			Rewritten => m
		}
	Focus(key) => { ..m, focus: Selected(key) }
	Unfocus => { ..m, focus: Unselected }
	Scroll(at) => { ..m, window: at }
	ScrollToggle(at, key) => { ..m, picked: model_toggled(m.picked, [key]), before: Keyed(m.picked), window: at }
	Show => { ..m, shown: True }
	Hide => { ..m, shown: False }
}

## The keys the view draws.
drawn : Model -> List(U64)
drawn = |m| {
	var $keys = []
	if m.shown {
		for key in m.window.start..<(m.window.start + m.window.count) {
			if key < key_space {
				$keys = $keys.append(key)
			}
		}
	}
	$keys
}

## The keys a decision wrote in the picks, when it wrote them by key.
written : Model, Op -> List(U64)
written = |m, op| match op {
	Toggle(keys) => distinct(keys)
	Undo =>
		match m.before {
			Keyed(earlier) => distinct(earlier.concat(m.picked)).keep_if(|key| earlier.contains(key) != m.picked.contains(key))
			Rewritten => []
		}
	_ => []
}

## The engine and the oracle's DOM.
S(st) : { eng : Core.App(st), dom : Dom.Model }

## The node with test id `name`.
named_node : Dom.Model, Str -> Try(U64, [NotFound])
named_node = |dom, name| Dom.by_attr(dom, "data-testid", name)

## What one site's rows show: key, class and focus.
shown_rows : Dom.Model, Str -> List(Str)
shown_rows = |dom, list| match named_node(dom, list) {
	Err(NotFound) => []
	Ok(node) => Dom.node(dom, node).kids.keep_if(|kid| Dom.node(dom, kid).tag == "li").map(
		|kid| {
			row = Dom.node(dom, kid)
			"${Dom.attr_of(row, "data-testid")}:${Dom.attr_of(row, "class")}:${Dom.attr_of(row, "data-focus")}"
		},
	)
}

## What the model says the view's rows and the `each`'s rows show.
model_rows : Model -> { rows : List(Str), names : List(Str) }
model_rows = |m| {
	focused = |key| m.focus == Selected(key)
	{
		rows: drawn(m).map(|key| "${key.to_str()}:${if (m.picked.contains(key)) "picked" else ""}:${if (focused(key)) "focused" else ""}"),
		names: name_keys.map(|name| "${name}::${if (m.focus == Selected(U64.from_str(name) ?? 99)) "focused" else ""}"),
	}
}

## The evaluations and attribute writes a decision's selections cost, or
## nothing to say for a decision that also changes the rows drawn.
expected_work : Model, Model, Op -> [Exactly({ evals : U64, attrs : U64 }), Unchecked]
expected_work = |before, after, op| {
	rows = drawn(before)
	changed = |key| (before.picked.contains(key) != after.picked.contains(key))
	match op {
		Toggle(_) | Undo => {
			keys = written(before, op)
			evals = if (keys.is_empty()) 0 else if (keys.len() < rows.len()) keys.keep_if(|key| rows.contains(key)).len() else rows.len()
			Exactly({ evals, attrs: rows.keep_if(changed).len() })
		}
		Rewrite(_) => Exactly({ evals: rows.len(), attrs: rows.keep_if(changed).len() })
		Focus(_) | Unfocus =>
			if before.focus == after.focus {
				Exactly({ evals: 0, attrs: 0 })
			} else {
				touched = [before.focus, after.focus].keep_oks(
					|held| match held {
						Selected(key) => Ok(key)
						Unselected => Err(None)
					},
				)
				in_rows = touched.keep_if(|key| rows.contains(key)).len()
				in_names = touched.keep_if(|key| key < name_keys.len()).len()
				Exactly({ evals: in_rows + in_names, attrs: in_rows + in_names })
			}
		_ => Unchecked
	}
}

## Mount the app through its program's driver, as a host does.
mount : {} -> S(_)
mount = |{}| {
	program = Engine.program_store({ max_inflight: 8 }, || store, || page({}))
	(eng, cmds, _) = (Core.driver(program).init)([])
	{ eng, dom: Dom.apply(Dom.new({}), cmds) }
}

## Run one session, checking every step.
run : List(Op) -> {}
run = |ops| {
	var $s = mount({})
	var $m = model_start
	for op in ops {
		control = named_node($s.dom, "control") ?? crash "keyed-selection: the control is not drawn"
		target = match Dom.target($s.dom, control, "input", Bool.True) {
			Ok(found) => found
			Err(NoHandler) => crash "keyed-selection: the control has no input handler"
		}
		evals_before = Core.evals($s.eng)
		attrs_before = Core.work_counters($s.eng).get(3) ?? 0
		(eng, cmds) = Core.take_cmds(Core.event($s.eng, target.node, target.handler, payload_of(op)), [])
		dom = Dom.apply($s.dom, cmds)
		after = model_after($m, op)
		match expected_work($m, after, op) {
			Exactly(work) => {
				got = { evals: Core.evals(eng) - evals_before, attrs: (Core.work_counters(eng).get(3) ?? 0) - attrs_before }
				if got != work {
					crash "keyed-selection: ${Str.inspect(op)} from ${Str.inspect($m)} cost ${Str.inspect(got)}, but the write names ${Str.inspect(work)}"
				}
			}
			Unchecked => {}
		}
		match Core.settled(eng) {
			Ok(_) => {}
			Err({ note, .. }) => crash "keyed-selection: after ${Str.inspect(op)} the engine is not settled: ${note}"
		}
		expected = model_rows(after)
		got = { rows: shown_rows(dom, "rows"), names: shown_rows(dom, "names") }
		if got != expected {
			crash "keyed-selection: after ${Str.inspect(op)} the page shows ${Str.inspect(got)} but the model says ${Str.inspect(expected)}"
		}
		$s = { eng, dom }
		$m = after
	}
	{}
}

## The decisions a session's bytes name, two bytes each.
ops_of : List(U8) -> List(Op)
ops_of = |bytes| {
	var $ops = []
	var $i = 0.U64
	while $i + 1 < bytes.len() {
		$ops = $ops.append(op_of(bytes.get($i) ?? 0, bytes.get($i + 1) ?? 0))
		$i = $i + 2
	}
	$ops
}

Input : { events : List(U8) }

test! : Input => Fuzz.Outcome
test! = |{ events }| {
	Star.expect_no_leaks!(|| run(ops_of(events)))
	Fuzz.keep
}

## A saved session, by its decisions.
ex : Str, List(Op) -> Fuzz.Example(Input)
ex = |name, ops| Fuzz.example({ name, revision: "1", make: || { events: bytes_of(ops) } })

## Two bytes that decode to `op` (inverse of `op_of` for the ops below).
bytes_of : List(Op) -> List(U8)
bytes_of = |ops| ops.fold(
	[],
	|acc, op| match op {
		Toggle([key]) => acc.concat([0, key.to_u8_wrap()])
		Toggle([low, high]) => acc.concat([3, (high * key_space + low).to_u8_wrap()])
		Rewrite([low, high]) => acc.concat([4, (high * key_space + low).to_u8_wrap()])
		Rewrite([key]) => acc.concat([4, (key * key_space + key).to_u8_wrap()])
		Undo => acc.concat([5, 0])
		Focus(key) => acc.concat([6, key.to_u8_wrap()])
		Unfocus => acc.concat([8, 0])
		Scroll({ start, count }) => acc.concat([9, ((count - 1) * key_space + start).to_u8_wrap()])
		ScrollToggle({ start, count }, key) => acc.concat([10, ((count - 1) * key_space + start).to_u8_wrap()]).concat(if (key == count - 1) [] else [])
		Show => acc.concat([11, 0])
		Hide => acc.concat([11, 1])
		_ => acc
	},
)

fuzz_target = Fuzz.target_with!({
	name: "keyed-selection",
	examples: [
		ex("toggle-in-and-out-of-the-window", [Toggle([2]), Toggle([9]), Toggle([2]), Undo, Undo]),
		ex("two-keys-and-a-rewrite", [Toggle([1, 3]), Rewrite([0, 5]), Undo, Toggle([0, 0])]),
		ex("focus-across-both-sites", [Focus(2), Focus(7), Focus(12), Unfocus, Focus(3)]),
		ex("hidden-then-shown", [Toggle([1]), Hide, Toggle([2]), Rewrite([1, 2]), Show, Toggle([2]), Undo]),
		ex("scroll-with-a-pick", [ScrollToggle({ start: 2, count: 4 }, 0), Scroll({ start: 0, count: 2 }), Toggle([0, 1]), Toggle([5, 6])]),
	],
	generator: Fuzz.map(Fuzz.list(Fuzz.u8, 160), |bytes| { events: bytes }),
	test!,
	show: |{ events }| Str.inspect(ops_of(events)),
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzKeyedSelectionProperty := [].{
	target = fuzz_target
}

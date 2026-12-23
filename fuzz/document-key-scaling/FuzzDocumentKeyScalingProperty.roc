import star.Fuzz
import star.Target
import engine.Engine
import harness.EngineTurn

## A document key handler costs its own mount and its own release, however
## many others are live. `engine/design.md`'s complexity budget states both as
## one lookup, and a program has no limit on them.
##
## The page has n handlers, four to a window as an app that opens many
## documents has them, and one window more behind a `when`. Each measured
## turn is one of:
##
## - `open`: the window's four handlers mount;
## - `close`: they are released;
## - `key`: a key of the last of the n handlers, delivered to it;
## - `open-all`, `close-all`: the n handlers themselves mount or are released.
##
## Each is measured at n and 4n (`EngineTurn.gate_work!`): `open`, `close` and
## `key` request at most a fixed 64 more bytes, and the other two stay below
## five times. `key` draws the same commands. Opening and closing the window again
## leaves nothing behind (`EngineTurn.cycle!`).
Case : [Open, Close, Key, OpenAll, CloseAll]

Input : { case : Case, size : U64 }

KeyRoom := [KeyRoom]

store = Engine.store(KeyRoom.KeyRoom, { shown: Engine.cell(Bool.False), all: Engine.cell(Bool.True), heard: Engine.cell(0.U64) }.Engine.Cells)

cells = store.cells()

## Four handlers in one element, as `main.roc` of an app would give each
## document of its own the same four shortcuts.
window : U64 -> Engine.Elem(_)
window = |index| Engine.element(
	"section",
	[],
	["a", "b", "c", "d"].map(
		|name| Engine.element(
			"span",
			[
				Engine.test_id("${name}-${index.to_str()}"),
				Engine.on_document_key({ keymap: Engine.const(Engine.Keymap.keep([Engine.Chord.plain(name)])) }, Engine.does([cells.heard.update(|n| n + 1)])),
			],
			[],
		),
	),
)

program : Input -> Engine.Program(_)
program = |{ case, size: n }| Engine.program_store(
	{},
	|| store,
	|| {
		write = if (case == OpenAll or case == CloseAll) cells.all.update(|on| !on) else cells.shown.update(|on| !on)
		Engine.element(
			"div",
			[],
			[
				Engine.element("button", [Engine.test_id("turn"), Engine.on("click", Engine.does([write]))], []),
				Engine.text_s(cells.heard.signal().map(U64.to_str)),
				Engine.when(cells.all.signal(), || Engine.element("div", [], (0.U64).until(n // 4).map(window).collect()), || Engine.text("")),
				Engine.when(cells.shown.signal(), || window(n), || Engine.text("")),
			],
		)
	},
)

## The page before its measured turn, after a cycle that took it there and back.
turned : Case -> (U64 -> EngineTurn.Mounted(_))
turned = |case| |n| {
	page = program({ case, size: n })
	match case {
		Open | CloseAll => EngineTurn.mount(page, { before: ["turn", "turn"], aimed: "turn" })
		Close | OpenAll => EngineTurn.mount(page, { before: ["turn", "turn", "turn"], aimed: "turn" })
		Key => EngineTurn.mount_on(page, { before: ["turn", "turn"], aimed: "d-${(n // 4 - 1).to_str()}", event: "keydown", payload: key_record })
	}
}

## The key `d` without modifiers, as the host stages it.
key_record : List(U8)
key_record = put_str(put_str(put_str([0], "d"), "KeyD").append(0), "d")

put_str : List(U8), Str -> List(U8)
put_str = |bytes, text| {
	utf8 = text.to_utf8()
	bytes.concat([utf8.len().to_u8_wrap(), 0, 0, 0]).concat(utf8)
}

## Every turn but a key swaps one scope and reads the signal of its `when`, and
## each handler that mounts reads its keymap. A key is read by the one text.
work : Case -> (U64 -> EngineTurn.Work)
work = |case| |n| {
	none = { rows_created: 0, rows_removed: 0, rows_reused: 0, rows_updated: 0, rows_moved: 0, scopes_created: 0, scopes_disposed: 0, evals: 1 }
	swap = { ..none, scopes_created: 1, scopes_disposed: 1 }
	match case {
		Key => none
		Open => { ..swap, evals: 1 + 4 }
		OpenAll => { ..swap, evals: 1 + n }
		Close | CloseAll => swap
	}
}

name_of : Case -> Str
name_of = |case| match case {
	Open => "open"
	Close => "close"
	Key => "key"
	OpenAll => "open-all"
	CloseAll => "close-all"
}

test! : Input => Fuzz.Outcome
test! = |{ case, size: n }| {
	name = "document-key-scaling ${name_of(case)}"
	every = case == OpenAll or case == CloseAll
	_ = EngineTurn.gate_work!({
		name,
		n,
		setup: turned(case),
		bytes: if (every) Below(5) else Flat(64),
		retains: if (every) Below(5) else Flat(64),
		commands: if (case == Key) Same else Any,
		work: work(case),
	})
	if (case == Open) EngineTurn.cycle!({ name, n, setup: turned(case), turns: 2 }) else Fuzz.keep
}

cases : List(Case)
cases = [Open, Close, Key, OpenAll, CloseAll]

fuzz_target = Fuzz.target_with!({
	name: "document-key-scaling",
	examples: cases.map(|case| [16.U64, 64].map(|n| Fuzz.example({ name: "${name_of(case)}-${n.to_str()}", revision: "1", make: || { case, size: n } }))).join(),
	generator: {
		case: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 5 {
				0 => Open
				1 => Close
				2 => Key
				3 => OpenAll
				_ => CloseAll
			},
		),
		size: Fuzz.map(Fuzz.u64_in(4, 32), |windows| 4 * windows),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## A walk of the other handlers allocates nothing, so only the instructions of a
## turn show it. One `bench` workload for each case fits them.
bench_workloads : List(Target)
bench_workloads = cases.map(|case| EngineTurn.workload({ name: "document-key ${name_of(case)}", cases: [64, 256, 1024], setup: turned(case), max_growth: if (case == OpenAll or case == CloseAll) Linear else Constant }))

## The same property, model and saved inputs used by the standalone app and
## suite, and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzDocumentKeyScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}

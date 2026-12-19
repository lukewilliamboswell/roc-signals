import pf.Engine
import pf.Html

## Development entry for an app whose view uses local input and scalar Store cells.
## Use the same Store and view in the ordinary shipping entry.
StoreReload := [].{
	Binding(st, h) :: {
		name : Str,
		key : Str,
		restore : (Engine.Store(st, h), Str -> Engine.Store(st, h)),
		observer : Engine.Elem(Engine.StoreRoot(st)),
	}

	## A U32 cell with a stable name such as "scoreboard.count".
	u32 : Str, Engine.Cell(st, U32) -> Binding(st, h)
	u32 = |name, cell| binding({ name, cell, kind: "u32", encode: U32.to_str, decode: |text| U32.from_str(text).map_err(|_| Invalid) })

	## A text cell with a stable name.
	str : Str, Engine.Cell(st, Str) -> Binding(st, h)
	str = |name, cell| binding({ name, cell, kind: "str", encode: |text| text, decode: |text| Ok(text) })

	## A Boolean cell with a stable name.
	bool : Str, Engine.Cell(st, Bool) -> Binding(st, h)
	bool = |name, cell| binding({
		name,
		cell,
		kind: "bool",
		encode: |value| if (value) "true" else "false",
		decode: |text| match text {
			"true" => Ok(True)
			"false" => Ok(False)
			_ => Err(Invalid)
		},
	})

	## Restore values before drawing. The browser adapter supplies private
	## in-memory session storage for the declared names.
	program : {
		start : (Engine.Boot -> Engine.Store(st, h)),
		view : (Engine.Boot -> Engine.Elem(Engine.StoreRoot(st))),
		cells : List(Binding(st, h)),
	} -> Engine.Program(st)
	program = |{ start, view, cells }| {
		if cells.is_empty() or cells.len() > 64 {
			crash "contract: StoreReload.program requires 1 to 64 scalar cells"
		}
		names = cells.map(|Binding.({ name, .. })| name)
		if Set.from_list(names).len() != names.len() {
			crash "contract: StoreReload.program has a duplicate cell name"
		}
		Engine.program_store(
			{ session_keys: cells.map(|Binding.({ key, .. })| key) },
			|boot| cells.fold(
				start(boot),
				|store, Binding.({ key, restore, .. })| match Engine.boot_session(boot, key) {
					Ok(text) => restore(store, text)
					Err(Missing) => store
				},
			),
			|boot| Html.div("", cells.map(|Binding.({ observer, .. })| observer).append(view(boot))),
		)
	}
}

binding : {
	name : Str,
	cell : Engine.Cell(st, a),
	kind : Str,
	encode : (a -> Str),
	decode : (Str -> Try(a, [Invalid])),
} -> StoreReload.Binding(st, h)
	where [a.is_eq : a, a -> Bool]
binding = |{ name, cell, kind, encode, decode }| {
	if name.is_empty() or name.count_utf8_bytes() > 96 {
		crash "contract: StoreReload cell names must contain 1 to 96 UTF-8 bytes"
	}
	key = "roc-dev-store/${kind}/${name}"
	StoreReload.Binding.{
		name,
		key,
		restore: |store, text| match decode(text) {
			Ok(value) => store.with_initial(cell, value)
			Err(Invalid) => crash "contract: invalid development Store value for ${name}"
		},
		observer: Engine.watch(
			cell.signal(),
			|value| [Engine.command(Engine.storage_set(Session, { key, value: encode(value) }))],
			Engine.ignore({}),
		),
	}
}

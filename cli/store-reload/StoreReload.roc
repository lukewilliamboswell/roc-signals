import pf.Engine
import pf.Html
import Scalars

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
	u32 = |name, cell| binding({ name, cell })

	## A text cell with a stable name.
	str : Str, Engine.Cell(st, Str) -> Binding(st, h)
	str = |name, cell| binding({ name, cell })

	## A Boolean cell with a stable name.
	bool : Str, Engine.Cell(st, Bool) -> Binding(st, h)
	bool = |name, cell| binding({ name, cell })

	## A record encoder visits the fields of Store.cells, including nested records.
	Paths :: {}.{
		rename_field : Paths, Str -> Str
		rename_field = |_, name| name

		encode_record : Walk(st, h), U64, (Walk(st, h), (Walk(st, h), Str, (Walk(st, h) -> Try(Walk(st, h), err)) -> Try(Walk(st, h), err)) -> Try(Walk(st, h), err)) -> Try(Walk(st, h), err)
		encode_record = |walk, _count, fields| {
			parent = walk.path
			fields(
				walk,
				|current, name, visit| {
					path = if (parent.is_empty()) name else "${parent}.${name}"
					next = visit({ path, cells: current.cells })?
					Ok({ path: parent, cells: next.cells })
				},
			)
		}

		encode_cell : Paths, Engine.Cell(st, a), Walk(st, h) -> Try(Walk(st, h), [])
			where [
				a.is_eq : a, a -> Bool,
				a.encoder_for : Scalars.Format -> (a, Str -> Try(Str, [])),
				a.parser_for : Scalars.Format -> (Scalars.Input -> Try({ value : a, rest : Scalars.Input }, Scalars.Error)),
			]
		encode_cell = |_, cell, { path, cells }| Ok({ path, cells: cells.append(binding({ name: path, cell })) })
	}

	Walk(st, h) : { path : Str, cells : List(Binding(st, h)) }

	## Build a development entry from a Store whose handles form records of
	## U32, Str and Bool cells. Field paths and scalar types identify the cells.
	program_derived : { store : Engine.Store(st, h), view : (h -> Engine.Elem(Engine.StoreRoot(st))) } -> Engine.Program(st)
		where [h.encoder_for : Paths -> (h, Walk(st, h) -> Try(Walk(st, h), []))]
	program_derived = |{ store, view }| {
		Shape : h
		handles = store.cells()
		encoded = Shape.encoder_for(Paths.{})(handles, { path: "", cells: [] })
		match encoded {
			Ok(walk) => StoreReload.program({ start: |_| store, view: |_| view(handles), cells: walk.cells })
		}
	}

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

binding : { name : Str, cell : Engine.Cell(st, a) } -> StoreReload.Binding(st, h)
	where [
		a.is_eq : a, a -> Bool,
		a.encoder_for : Scalars.Format -> (a, Str -> Try(Str, [])),
		a.parser_for : Scalars.Format -> (Scalars.Input -> Try({ value : a, rest : Scalars.Input }, Scalars.Error)),
	]
binding = |{ name, cell }| {
	if name.is_empty() or name.count_utf8_bytes() > 96 {
		crash "contract: StoreReload cell names must contain 1 to 96 UTF-8 bytes"
	}
	Scalar : a
	encode = Scalar.encoder_for(Scalars.format)
	parse = Scalar.parser_for(Scalars.format)
	kind = match parse(Describe) {
		Err(Kind(label)) => label
		_ => crash "contract: StoreReload scalar codec must identify its type"
	}
	key = "roc-dev-store/${kind}/${name}"
	StoreReload.Binding.{
		name,
		key,
		restore: |store, text| match parse(Read(text)) {
			Ok({ value, .. }) => store.with_initial(cell, value)
			Err(_) => crash "contract: invalid development Store value for ${name}"
		},
		observer: Engine.watch(
			cell.signal(),
			|value| match encode(value, "") {
				Ok(text) => [Engine.command(Engine.storage_set(Session, { key, value: text }))]
			},
			Engine.ignore({}),
		),
	}
}

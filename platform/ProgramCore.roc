import PortRegistry
import Handoff
import FileInternal
import engine.Engine as Shared
import engine.EngineHost
import WebBoot
import WebEnvironment
import WebServiceWire
import WorkerRuntime

## The Web program owns its declarations and authenticates Web input before
## handing it to the pure engine. It stores no mounted application data.
ProgramCore := [].{

	## The shared program plus the Web declarations and worker registrations used at the host boundary.
	Program(st) :: { shared : Shared.Program(st), snapshot_declarations : List(U8), has_handoffs : Bool, ports : PortRegistry.Registry, workers : List(WorkerRuntime.Registration), worker_names : List(Str) }.{

		## Declare the named services that mount's JavaScript supplies. They are
		## checked as the program is built, and again when a site issues a request.
		with_ports : Program(st), List(PortRegistry.Registration) -> Program(st)
		with_ports = |held, entries| { ..held, ports: checked_ports(held.ports.registrations.concat(entries)) }

		## Register the worker tasks the program's requests may use. A worker and
		## the page both read the same compiled catalogue.
		with_workers : Program(st), List(WorkerRuntime.Registration) -> Program(st)
		with_workers = |held, registrations| {
			combined = held.workers.concat(registrations)
			catalogue = match WorkerRuntime.catalogue(combined) {
				Ok(task_names) => task_names
				Err(reason) => crash reason
			}
			{ ..held, workers: combined, worker_names: catalogue }
		}

		## Receive opened files and links for the instance's lifetime. Initial
		## payloads arrive only after the first fixed frame has committed.
		## The handler is a store decision shared by every view of that store.
		with_handoffs : Program(Shared.Stored(tag, st)), Handoff.Catalogue(kind), Shared.HandlerOf(Shared.StoreRoot(Shared.Stored(tag, st)), Handoff.Handed(kind)) -> Program(Shared.Stored(tag, st))
		with_handoffs = |held, kinds, handler| { ..held, shared: Handoff.attach(held.shared, kinds, handler), has_handoffs: True }
	}

	## An app can omit boot facts while still supplying a view.
	program : (() -> Shared.Elem(Shared.Root)) -> Program({})
	program = |view| ProgramCore.program_boot({}, |_| view())

	## A legacy page initializes directly from the sample taken at mount.
	program_boot : WebBoot.ProgramProps, (WebBoot.Boot -> Shared.Elem(Shared.Root)) -> Program({})
	program_boot = |props, view| wrap(props, EngineHost.program_raw({ max_inflight: props.max_inflight }, |bytes| view(boot_facts(props, bytes))))

	## A legacy page's store and view receive the same checked sample.
	program_store : WebBoot.ProgramProps, (WebBoot.Boot -> Shared.Store(st, h)), (WebBoot.Boot -> Shared.Elem(Shared.StoreRoot(st))) -> Program(st)
	program_store = |props, start, view| wrap(
		props,
		EngineHost.program_raw_store(
			{ max_inflight: props.max_inflight },
			|bytes| {
				facts = boot_facts(props, bytes)
				{ start: start(facts), view: view(facts) }
			},
		),
	)

	## Validate the Web input without making live facts available to the frame.
	program_startup : WebBoot.ProgramProps, Shared.Entries(route), (route -> Shared.Elem(Shared.Root)) -> Program({})
	program_startup = |props, entries, view| wrap(
		props,
		EngineHost.program_startup(
			{ max_inflight: props.max_inflight },
			entries,
			{
				check: |bytes| {
					_ = boot_facts(props, bytes)
					{}
				},
				view,
			},
		),
	)

	## The fixed route constructs both the initial store and the view.
	program_startup_store : WebBoot.ProgramProps, Shared.Entries(route), (route -> Shared.Store(st, h)), (route -> Shared.Elem(Shared.StoreRoot(st))) -> Program(st)
	program_startup_store = |props, entries, start, view| wrap(
		props,
		EngineHost.program_startup_store(
			{ max_inflight: props.max_inflight },
			entries,
			{
				check: |bytes| {
					_ = boot_facts(props, bytes)
					{}
				},
				start,
				view,
			},
		),
	)

	## The entries of `EngineHost.Driver` that this platform calls. It gives each
	## answer a turn of its own, so it has no `collect` and `settle`, whose
	## records would also need the preparation that `answer` does.
	Driver(st) : {
		version : U32,
		keys : () -> List(U8),
		init : List(U8) -> (EngineHost.App(st), List(U8), List(U8)),
		event : EngineHost.App(st), List(U8), List(U8), U32, U32, List(U8) -> (EngineHost.App(st), List(U8), List(U8)),
		handles : EngineHost.App(st), List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> (EngineHost.App(st), List(U8), List(U8)),
		answer : EngineHost.App(st), List(U8), List(U8), U64, List(U8), List(Box(U64)) -> (EngineHost.App(st), List(U8), List(U8)),
		ingress : EngineHost.App(st), List(U8), List(U8), U8, List(U8), List(Box(U64)) -> (EngineHost.App(st), List(U8), List(U8)),
		settled : EngineHost.App(st) -> Try({}, { cmds : List(U8), note : Str }),
		live : EngineHost.App(st) -> List(U64),
	}

	## The driver that the native spec runner calls. The page's own entries mount
	## with it, and then call the engine and `deliver_answer` directly, as
	## this driver does.
	driver : Program(st) -> Driver(st)
	driver = |held| {
		Program.({ shared, has_handoffs, ports, worker_names, .. }) = held
		handoffs = if (has_handoffs) shared else EngineHost.with_declaration(shared, { section: 16, bytes: Handoff.empty_declaration, entries: [] })
		ports_declared = EngineHost.with_declaration(handoffs, { section: 5, bytes: ports.bytes, entries: [] })
		declared = if worker_names.is_empty() {
			ports_declared
		} else {
			EngineHost.with_declaration(ports_declared, { section: 17, bytes: names(worker_names), entries: [] })
		}
		checked = EngineHost.with_service_check(
			declared,
			|kind, bytes| {
				PortRegistry.check(ports, { kind, payload: bytes })?
				FileInternal.check_service(kind, bytes)?
				WorkerRuntime.check(worker_names, kind, bytes)
			},
		)
		plain = EngineHost.driver(checked)
		do_init = plain.init
		{
			version: plain.version,
			keys: plain.keys,
			ingress: plain.ingress,
			settled: plain.settled,
			live: plain.live,
			init: |boot| {
				if boot.first() == Ok(13) {
					crash "contract: boot section 1 (location) missing section"
				}
				do_init(boot)
			},
			event: EngineHost.deliver_event,
			handles: EngineHost.deliver_handles,
			answer: |state, cmds, work, id, record, handles| ProgramCore.deliver_answer(held, state, cmds, work, { id, record, handles }),
		}
	}

	## Give an answer to its request, after the platform has added to an answer of
	## its environment service what this program declared.
	deliver_answer : Program(st), EngineHost.App(st), List(U8), List(U8), { id : U64, record : List(U8), handles : List(Box(U64)) } -> (EngineHost.App(st), List(U8), List(U8))
	deliver_answer = |Program.({ snapshot_declarations, .. }), state, cmds, work, { id, record, handles }| EngineHost.deliver_answer(state, cmds, work, id, WebEnvironment.prepare_result(snapshot_declarations, record), handles)

	## The Web catalogue a worker instance uses without mounting a page.
	workers : Program(st) -> List(WorkerRuntime.Registration)
	workers = |Program.({ workers: catalogue, .. })| catalogue

	## Exercise the actual default Web mounting path at compile time.
	mounts : Program(st) -> U64
	mounts = |held| {
		(_, commands, _) = (ProgramCore.driver(held).init)([])
		commands.len()
	}
}

wrap : WebBoot.ProgramProps, Shared.Program(st) -> ProgramCore.Program(st)
wrap = |props, shared| {
	if props.zone_days > 7305 {
		crash "contract: ProgramProps.zone_days must be at most 7305"
	}
	media = match WebBoot.media_catalogue(props.media) {
		Ok(queries) => queries
		Err(reason) => crash reason
	}
	declarations = [
		{ section: 2, bytes: names(props.storage_keys), entries: [] },
		{ section: 6, bytes: names(media), entries: [] },
		{ section: 10, bytes: [props.zone_days.to_u8_wrap(), props.zone_days.shr_zf_wrap(8).to_u8_wrap()], entries: [] },
		{ section: 11, bytes: names(props.session_keys), entries: [] },
	]
	declared = declarations.fold(shared, EngineHost.with_declaration)
	checked = EngineHost.with_service_check(
		declared,
		|kind, bytes| {
			if kind == WebEnvironment.media_kind {
				query = WebEnvironment.media_query(bytes)?
				if !media.contains(query) {
					return Err("media query ${Str.inspect(query)} is not declared")
				}
			}
			Ok({})
		},
	)
	budgeted = EngineHost.with_service_budget(
		checked,
		|bytes| {
			files = match WebBoot.read(bytes, media) {
				Ok(facts) => facts.files
				Err(reason) => crash reason
			}
			cap = files.max_save_bytes
			|request| FileInternal.inline_budget(cap, request)
		},
	)
	ProgramCore.Program.({ shared: budgeted, snapshot_declarations: WebEnvironment.snapshot_declarations(props), has_handoffs: False, ports: checked_ports([]), workers: [], worker_names: [] })
}

names : List(Str) -> List(U8)
names = |declared| declared.fold(WebServiceWire.put_u32([], declared.len().to_u32_wrap()), WebServiceWire.put_str)

boot_facts : WebBoot.ProgramProps, List(U8) -> WebBoot.Boot
boot_facts = |props, bytes| {
	facts = match WebBoot.read_environment(bytes, props.media) {
		Ok(boot) => boot
		Err(reason) => crash reason
	}
	match WebBoot.check_keys(facts, { local_keys: props.storage_keys, session_keys: props.session_keys }) {
		Ok(_) => facts
		Err(reason) => crash reason
	}
}

## Web mount facts attach ascending declaration sections while the engine
## independently contributes the startup profile.
expect {
	program = ProgramCore.program_boot({ storage_keys: ["theme", "theme"] }, |_| Shared.text(""))
	keys = WebServiceWire.put_str(WebServiceWire.put_str([2, 0, 0, 0], "theme"), "theme")
	expected = [
		{ section: 2.U8, bytes: keys },
		{ section: 5, bytes: [0, 0, 0, 0] },
		{ section: 6, bytes: [0, 0, 0, 0] },
		{ section: 10, bytes: [110, 1] },
		{ section: 11, bytes: [0, 0, 0, 0] },
		{ section: 14, bytes: [0] },
		{ section: 16, bytes: Handoff.empty_declaration },
	].fold([], |out, part| WebServiceWire.put_u32(out.append(part.section), part.bytes.len().to_u32_wrap()).concat(part.bytes))
	(ProgramCore.driver(program).keys)() == expected
}

checked_ports : List(PortRegistry.Registration) -> PortRegistry.Registry
checked_ports = |entries| match PortRegistry.registry(entries) {
	Ok(port_catalogue) => port_catalogue
	Err(reason) => crash reason
}

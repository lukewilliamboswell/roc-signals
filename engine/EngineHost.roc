import Core
import Engine
import Services
import HandlerCore

## Turn entry points for a platform that supplies its own host. Pass
## wire records for the declared protocol version and apply the returned
## command batch only after the call succeeds.
EngineHost := [].{

	## The engine instance. Move it into each turn and keep only the returned instance.
	App(st) : Core.App(st)

	## The site tree, separate from the store while a platform holds its opaque box.
	Sites(st) : Core.Sites(st)

	## One reference-counted handle minted by the platform's host.
	HostHandle : Services.HostHandle

	## Move a minted resource box into the platform's typed decoder.
	handle_from_box : Box(U64) -> HostHandle
	handle_from_box = Services.from_box

	## Lifecycle policy the engine evaluates before a service is admitted.
	ServicePolicy : Services.Policy

	## One service answer or the reason the engine refused to admit it.
	ServiceOutcome : Services.Outcome

	## Set the platform's deployment limits from its opaque mount bytes.
	## The result checks requests after their own refusal and before exclusivity
	## and the in-flight cap. A refusal writes no service command bytes.
	ServiceBudget : Services.Budget

	with_service_budget : Engine.Program(st), (List(U8) -> ServiceBudget) -> Engine.Program(st)
	with_service_budget = Core.with_service_budget

	## The sent request for a typed platform asker using the shared
	## request/result protocol.
	service_request : Services.RequestData -> Engine.Request
	service_request = |data| ServiceRequest(Services.request(data))

	## Read platform outcomes from the raw request/result protocol. The
	## typed adapter still validates the service-specific answer itself.
	service_outcome : Engine.Result -> Try(ServiceOutcome, [UnrelatedResult])
	service_outcome = |raw| match raw {
		ServiceResult(result) => Ok(Services.outcome(result))
		Refused => Ok(Refused)
		_ => Err(UnrelatedResult)
	}

	## A resource over any typed request/result protocol.
	follow : asker -> { init : Engine.Remote(output, error), pending : (Engine.Remote(output, error), input -> Engine.Remote(output, error)), plan : (input -> List(Engine.Ask(output, error))), resolve : (Engine.Remote(output, error), input, Try(output, error) -> Engine.Remote(output, error)) }
		where [asker.request : asker, input -> Engine.Request, asker.result : asker, Engine.Result -> Try(output, error)]
	follow = Core.follow

	## A resource whose source sometimes asks no question.
	follow_when : asker -> { init : Engine.Remote(output, error), pending : (Engine.Remote(output, error), [Run(input), Skip] -> Engine.Remote(output, error)), plan : ([Run(input), Skip] -> List(Engine.Ask(output, error))), resolve : (Engine.Remote(output, error), [Run(input), Skip], Try(output, error) -> Engine.Remote(output, error)) }
		where [asker.request : asker, input -> Engine.Request, asker.result : asker, Engine.Result -> Try(output, error)]
	follow_when = Core.follow_when

	## Construct a typed request. Its data crosses the host boundary only
	## after admission, and its reader stays with the request's owning scope.
	service_ask : Services.RequestData, (ServiceOutcome -> Try(output, error)) -> Engine.Ask(output, error)
	service_ask = |data, read| Core.make_ask(
		EngineHost.service_request(data),
		|raw_result| match raw_result {
			ServiceResult(result) => read(Services.outcome(result))
			Refused => read(Refused)
			_ => crash "contract: a platform request received an unrelated effect result"
		},
	)

	## Read the opaque result a platform request received. Typed service
	## modules also use this to expose their raw request/result protocol.
	service_outcome : Engine.Result -> Try(ServiceOutcome, [Unrelated])
	service_outcome = |result| match result {
		ServiceResult(answer) => Ok(Services.outcome(answer))
		Refused => Ok(Refused)
		_ => Err(Unrelated)
	}

	## Use the engine's asynchronous layer policy for a typed service.
	follow : asker -> { init : Engine.Remote(output, error), pending : (Engine.Remote(output, error), input -> Engine.Remote(output, error)), plan : (input -> List(Engine.Ask(output, error))), resolve : (Engine.Remote(output, error), input, Try(output, error) -> Engine.Remote(output, error)) }
		where [asker.request : asker, input -> Engine.Request, asker.result : asker, Engine.Result -> Try(output, error)]
	follow = Core.follow

	## Use the same asynchronous layer when some inputs have no request.
	follow_when : asker -> { init : Engine.Remote(output, error), pending : (Engine.Remote(output, error), [Run(input), Skip] -> Engine.Remote(output, error)), plan : ([Run(input), Skip] -> List(Engine.Ask(output, error))), resolve : (Engine.Remote(output, error), [Run(input), Skip], Try(output, error) -> Engine.Remote(output, error)) }
		where [asker.request : asker, input -> Engine.Request, asker.result : asker, Engine.Result -> Try(output, error)]
	follow_when = Core.follow_when

	## Construct a command that crosses the host boundary without admission
	## or a result. The host keeps its tokens valid through the batch.
	service_command : Services.CommandData -> [ServiceCommand(Engine.ServiceCommand)]
	service_command = |data| ServiceCommand(Services.command(data))

	## Install a platform-declared listener kind with a typed payload decoder.
	on_handles : { event : Engine.EventType, kind : U8, policy : Engine.Policy, decode : (List(U8), List(HostHandle) -> Try(p, Str)) }, Engine.HandlerOf(ctx, p) -> Engine.Attr(ctx)
	on_handles = |{ event, kind, policy, decode }, handler| Core.on_handles({ event: event.text(), kind, policy, decode }, HandlerCore.unwrap(handler))

	## A worker's prepared state, held by a worker instance between jobs.
	Kept : Core.Kept

	## The closed set of hosted operations for a worker job. Each operation
	## must refuse outside its job. A platform supplies these as callbacks.
	JobEffects : Core.JobEffects

	## The file builder's name, media type and optional source file.
	BuildProps : Core.BuildProps

	## Move the store and sites into the platform's opaque handle.
	split : App(st) -> (st, Sites(st))
	split = Core.split

	## Reunite the store and sites after the host returns the handle.
	join : st, Sites(st) -> App(st)
	join = Core.join

	## The declarations are the engine's sections before any platform-specific
	## declaration sections. Each turn returns the instance, command bytes and
	## work bytes in that order. Move the previous command and work buffers
	## into the next turn for reuse. Teardown releases the state and buffers in Roc.
	Driver(st) : {
		version : U32,
		tasks : List(Str),
		keys : () -> List(U8),
		init : List(U8) -> (App(st), List(U8), List(U8)),
		event : App(st), List(U8), List(U8), U32, U32, List(U8) -> (App(st), List(U8), List(U8)),
		files : App(st), List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8)),
		handles : App(st), List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8)),
		ingress : App(st), List(U8), List(U8), U8, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8)),
		settled : App(st) -> Try({}, { cmds : List(U8), note : Str }),
		live : App(st) -> List(U32),
	}

	## Initial is the one startup occurrence. Later occurrences are ordered
	## with the ordinary inputs the host delivers.
	IngressPhase : Core.IngressPhase

	## Attach one instance-lifetime receiver to a program with a store.
	## The decoder consumes the platform's record and handles after the
	## bootstrap barrier. A decoder error is a contract error.
	with_root_ingress : Engine.Program(Engine.Stored(tag, st)), { expect_initial : Bool, decode : (IngressPhase, List(U8), List(Services.HostHandle) -> Try(payload, Str)), handler : Engine.HandlerOf(Engine.StoreRoot(Engine.Stored(tag, st)), payload) } -> Engine.Program(Engine.Stored(tag, st))
	with_root_ingress = |program, { expect_initial, decode, handler }| Core.with_root_ingress(program, { expect_initial, decode, handler: HandlerCore.unwrap(handler) })

	## Attach a bounded immutable section to a program's declaration bytes.
	## Tags 13 and 14 belong to the engine. Duplicate tags and bodies longer
	## than 65,536 bytes are contract errors. Fixed startup catalogues must
	## declare every entry path the section references.
	with_declaration : Engine.Program(st), { section : U8, bytes : List(U8), entries : List(Engine.EntryPath) } -> Engine.Program(st)
	with_declaration = Core.with_declaration

	## Check service operands against declarations before each command batch is
	## published. An error is classified with the requesting site's diagnostics.
	with_service_check : Engine.Program(st), (U16, List(U8) -> Try({}, Str)) -> Engine.Program(st)
	with_service_check = Core.with_service_check

	## The identity measured for the mount container.
	MountRoot : Core.MountRoot

	## Engine-owned startup facts. A concrete bind consumes an entry index;
	## a fresh profile can supply an index or an exact pathname for selection.
	StartupBoot : Core.StartupBoot

	## Decode the core mount sections, leaving the platform's sections opaque.
	read_boot_raw : List(U8) -> Try({ adapter : List(U8), root : MountRoot, startup : StartupBoot }, Str)
	read_boot_raw = Core.read_boot_raw

	## Encode the two core sections after an already encoded adapter prefix.
	## A harness appends any later adapter sections in their original order.
	write_mount_raw : List(U8), MountRoot, StartupBoot -> List(U8)
	write_mount_raw = Core.write_mount_raw

	## Engine options shared by legacy and fixed startup. Platform inputs are
	## declared separately and arrive as the adapter's owned byte sections.
	ProgramProps : Core.MountProps

	## Construct a store-less legacy view from the platform's own boot bytes.
	program_raw : ProgramProps, (List(U8) -> Engine.Elem(Engine.Root)) -> Engine.Program({})
	program_raw = |props, view| Core.program_raw(props, |bytes| { start: Core.no_store, view: view(bytes) })

	## Construct a legacy view and store from the platform's own boot bytes.
	program_raw_store : ProgramProps, (List(U8) -> { start : Engine.Store(st, h), view : Engine.Elem(Engine.StoreRoot(st)) }) -> Engine.Program(st)
	program_raw_store = Engine.ProgramBuilder.raw_store

	## Construct a deterministic first frame. The platform validates its boot
	## bytes at the boundary; the app view receives only the typed entry route.
	program_startup : ProgramProps, Engine.Entries(route), { check : List(U8) -> {}, view : route -> Engine.Elem(Engine.Root) } -> Engine.Program({})
	program_startup = |props, entries, { check, view }| Core.program_startup_raw(props, entries, { check, view, start: |_| Core.no_store })

	## Construct a deterministic first frame and a fresh store from the typed
	## entry route, after the platform validates its boot bytes.
	program_startup_store : ProgramProps, Engine.Entries(route), { check : List(U8) -> {}, start : route -> Engine.Store(st, h), view : route -> Engine.Elem(Engine.StoreRoot(st)) } -> Engine.Program(st)
	program_startup_store = Engine.ProgramBuilder.startup_store

	## Bind the host's ingress to the app's program without mounting it.
	driver : Engine.Program(st) -> Driver(st)
	driver = Core.driver

	## Run a registered job with its payload and freshly minted file handles.
	work! : Engine.Program(st), JobEffects, List(U8), List(Box(U64)) => List(U8)
	work! = Core.work!

	## Prepare a worker's state from its input and files.
	work_prepare! : Engine.Program(st), JobEffects, List(U8), List(Box(U64)) => Kept
	work_prepare! = Core.work_prepare!

	## Run a task of the held preparation. The platform returns the same
	## prepared state to the worker host with the answer.
	work_ask! : Kept, List(U8), List(Box(U64)) => List(U8)
	work_ask! = Core.work_ask!

	## Open a builder in the current job using the platform's hosted operations.
	open_builder! : JobEffects, BuildProps => Engine.Builder
	open_builder! = Core.open_builder!

	## Give an adapter request its typed reader before it enters a plan.
	make_ask : Engine.Request, (Engine.Result -> Try(output, error)) -> Engine.Ask(output, error)
	make_ask = Core.make_ask
}

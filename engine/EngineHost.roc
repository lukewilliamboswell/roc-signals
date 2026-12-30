import Core
import Engine
import Services
import SignalCore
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

	## One framed message from a platform service: tag, bytes and owned handles.
	ServiceFrame : Services.Frame

	## A non-final frame delivered while a service request stays live.
	ServiceUpdate : Services.Update

	## One service answer, non-final update, or the reason the engine refused to admit it.
	ServiceOutcome : Services.Outcome

	## Encoded platform service request operands, owned handles and admission policy.
	ServiceRequestData : Services.RequestData

	## Encoded fire-and-forget platform service command operands and owned handles.
	ServiceCommandData : Services.CommandData

	## Sampling interval requested for non-final service frames (minimum 16 ms).
	UpdateProps : Core.ProgressProps

	## A platform reaction to non-final service frames, separate from a request's final result.
	UpdateReaction(ctx, a) : Core.UpdateReaction(ctx, a)

	## Turn a non-final service frame into a pure decision over store cells.
	react_update : (a, ServiceUpdate -> List(Engine.Write(st))) -> UpdateReaction(ctx, a)
		where [ctx.store : () -> Engine.Reach(ctx, st)]
	react_update = Core.store_update

	## Ask all requests at an effect site that support non-final frames to
	## deliver them at the requested sampling interval.
	with_updates : Engine.Reaction(ctx, a, result), UpdateProps, UpdateReaction(ctx, a) -> Engine.Reaction(ctx, a, result)
	with_updates = Core.with_updates

	## Set the platform's deployment limits from its opaque mount bytes.
	## The result checks requests after their own refusal and before exclusivity
	## and the in-flight cap. A refusal writes no service command bytes.
	ServiceBudget : Services.Budget

	## Install the platform's function from mount bytes to request admission limits.
	with_service_budget : Engine.Program(st), (List(U8) -> ServiceBudget) -> Engine.Program(st)
	with_service_budget = Core.with_service_budget

	## The sent request for a typed platform asker using the shared
	## request/result protocol.
	service_request : ServiceRequestData -> Engine.Request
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

	## Configuration for `resource_with_updates`: a resource whose layer is
	## chosen by the platform and folds non-final service frames.
	ResourceUpdates(a, s, output, error) : Core.ResourceUpdates(a, s, output, error)

	## Configuration for `resource_at_with_updates`: an indexed resource whose
	## layer folds non-final service frames per request position in `plan(a)`.
	ResourceAtUpdates(a, s, output, error) : Core.ResourceAtUpdates(a, s, output, error)

	## Platform-chosen layer transitions for `follow_with` and `follow_when_with`.
	FollowWith(input, layer, output, error) : Core.FollowWith(input, layer, output, error)

	## What a platform-typed `gather_with` holds: `jobs` in input order in the
	## platform's chosen per-job state, and `all` as a [Remote] of the whole list.
	GatheredOf(job, output, error) : Core.GatheredOf(job, output, error)

	## Platform-defined per-job transitions for `gather_with`.
	GatherWith(input, job, output, error) : Core.GatherWith(input, job, output, error)

	## Build a resource configuration over an asker with a platform-chosen layer
	## type that folds non-final service frames.
	follow_with : asker, FollowWith(input, layer, output, error) -> ResourceUpdates(input, layer, output, error)
		where [asker.request : asker, input -> Engine.Request, asker.result : asker, Engine.Result -> Try(output, error)]
	follow_with = Core.follow_with

	## Like `follow_with`, for an input that is sometimes `Skip`.
	follow_when_with : asker, FollowWith([Run(input), Skip], layer, output, error) -> ResourceUpdates([Run(input), Skip], layer, output, error)
		where [asker.request : asker, input -> Engine.Request, asker.result : asker, Engine.Result -> Try(output, error)]
	follow_when_with = Core.follow_when_with

	## A resource that folds non-final service frames into a platform-chosen
	## layer at the configured sampling interval.
	resource_with_updates : Engine.Signal(ctx, a), ResourceUpdates(a, s, output, error), (Engine.Signal(Engine.In(ctx, s), s) -> Engine.Elem(Engine.In(ctx, s))) -> Engine.Elem(ctx)
		where [a.is_eq : a, a -> Bool, s.is_eq : s, s -> Bool]
	resource_with_updates = |input, config, body| Core.resource_with_updates(SignalCore.to_core(input), config, |v| body(SignalCore.varying(v)))

	## An indexed resource that folds non-final service frames per request
	## position in `plan(a)` into a platform-chosen layer.
	resource_at_with_updates : Engine.Signal(ctx, a), ResourceAtUpdates(a, s, output, error), (Engine.Signal(Engine.In(ctx, s), s) -> Engine.Elem(Engine.In(ctx, s))) -> Engine.Elem(ctx)
		where [a.is_eq : a, a -> Bool, s.is_eq : s, s -> Bool]
	resource_at_with_updates = |input, config, body| Core.resource_at_with_updates(SignalCore.to_core(input), config, |v| body(SignalCore.varying(v)))

	## Like `Engine.gather`, where each job's state is a platform-chosen type
	## that folds non-final service frames per job in input order.
	gather_with : asker, GatherWith(input, job, output, error), Engine.Signal(ctx, List(input)), (Engine.Signal(Engine.In(ctx, GatheredOf(job, output, error)), GatheredOf(job, output, error)) -> Engine.Elem(Engine.In(ctx, GatheredOf(job, output, error)))) -> Engine.Elem(ctx)
		where [asker.request : asker, input -> Engine.Request, asker.result : asker, Engine.Result -> Try(output, error), input.is_eq : input, input -> Bool, job.is_eq : job, job -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	gather_with = |asker, config, inputs, body| Core.gather_with(asker, config, SignalCore.to_core(inputs), |v| body(SignalCore.varying(v)))

	## Construct a typed request. Its data crosses the host boundary only
	## after admission, and its reader stays with the request's owning scope.
	service_ask : ServiceRequestData, (ServiceOutcome -> Try(output, error)) -> Engine.Ask(output, error)
	service_ask = |data, read| Core.make_ask(
		EngineHost.service_request(data),
		|raw_result| match raw_result {
			ServiceResult(result) => read(Services.outcome(result))
			Refused => read(Refused)
			_ => crash "contract: a platform request received an unrelated effect result"
		},
	)

	## Construct a command that crosses the host boundary without admission
	## or a result. The host keeps its tokens valid through the batch.
	service_command : ServiceCommandData -> [ServiceCommand(Engine.ServiceCommand)]
	service_command = |data| ServiceCommand(Services.command(data))

	## The value of a signal that can never change: [Engine.const], a text
	## literal, or a reading made of nothing else. A platform's builder can then
	## treat a prop that is a signal as one that is fixed, and leave out an
	## attribute whose value is the host's default:
	##
	## ```
	## match EngineHost.constant_value(props.enabled) {
	##     Ok(True) => []
	##     _ => [Engine.attr_s("enabled", props.enabled.map(word))]
	## }
	## ```
	##
	## `Err(Varies)` is the answer for every other signal, also for one that has
	## not changed yet and for a row's key. Nothing is read to find out, so the
	## answer does not depend on the state of the page.
	constant_value : Engine.Signal(ctx, a) -> Try(a, [Varies])
	constant_value = |signal| match SignalCore.representation(signal) {
		Constant(value) => Ok(value)
		Reading(_) => Err(Varies)
	}

	## Several attributes that follow one reading: their names, and the function
	## that gives a value for each from it, in the same order. A platform's
	## builder uses it for props that come as one signal. A write works the
	## reading out once, and sends only the attributes that changed:
	##
	## ```
	## EngineHost.attrs_s(
	##     look,
	##     ["fill", "border"],
	##     |l| [Present(l.fill), if (l.selected) Present("accent") else Absent],
	## )
	## ```
	##
	## The function of a constant runs once, and it needs no reader. A list of
	## values that is not as long as the names is a contract error.
	attrs_s : Engine.Signal(ctx, a), List(Engine.AttrName), (a -> List([Absent, Present(Str)])) -> Engine.Attr(ctx)
	attrs_s = |signal, names, values| match SignalCore.representation(signal) {
		Constant(value) => Core.attrs_named(names, values(value))
		Reading(reading) => Core.attrs_named_s(names, reading.map(values))
	}

	## Install a platform-declared listener kind with a typed payload decoder.
	on_handles : { event : Engine.EventType, kind : U8, policy : Engine.Policy, decode : (List(U8), List(HostHandle) -> Try(p, Str)) }, Engine.HandlerOf(ctx, p) -> Engine.Attr(ctx)
	on_handles = |{ event, kind, policy, decode }, handler| Core.on_handles({ event: event.text(), kind, policy, decode }, HandlerCore.unwrap(handler))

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
		keys : () -> List(U8),
		init : List(U8) -> (App(st), List(U8), List(U8)),
		event : App(st), List(U8), List(U8), U32, U32, List(U8) -> (App(st), List(U8), List(U8)),
		handles : App(st), List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8)),
		answer : App(st), List(U8), List(U8), U64, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8)),
		ingress : App(st), List(U8), List(U8), U8, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8)),

		## For service answers that arrived together: `collect` runs the handler
		## of each, in order, and `settle` then refreshes once and answers the
		## one batch of commands. Call `settle` before any other entry.
		collect : App(st), U64, List(U8), List(Box(U64)) -> App(st),
		settle : App(st), List(U8), List(U8) -> (App(st), List(U8), List(U8)),
		settled : App(st) -> Try({}, { cmds : List(U8), note : Str }),
		live : App(st) -> List(U64),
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

	## Deliver an event as one turn. Like the five functions after it, this is
	## the driver's call into a mounted instance. It needs only the instance, so
	## a host that makes one call for each input builds no driver for it. A
	## platform that adds to a record in its own driver, as for an answer of its
	## environment service, must do it before these calls too.
	deliver_event : App(st), List(U8), List(U8), U32, U32, List(U8) -> (App(st), List(U8), List(U8))
	deliver_event = Core.deliver_event

	## Deliver an event that brings handles, as one turn.
	deliver_handles : App(st), List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8))
	deliver_handles = Core.handle_ingress

	## Deliver the answer to request `id`, which its command gave, or a report of
	## its transfer, as one turn.
	deliver_answer : App(st), List(U8), List(U8), U64, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8))
	deliver_answer = Core.deliver_answer

	## Deliver one occurrence that names no node to the program's root receiver.
	deliver_ingress : App(st), List(U8), List(U8), U8, List(U8), List(Box(U64)) -> (App(st), List(U8), List(U8))
	deliver_ingress = Core.deliver_ingress

	## Take one of several answers that arrived together. Its handler runs now,
	## and `settle_answers` must follow the last one before any other input.
	collect_answer : App(st), U64, List(U8), List(Box(U64)) -> App(st)
	collect_answer = Core.collect

	## Refresh what the collected answers wrote, and hand over the commands of
	## all of them as one batch.
	settle_answers : App(st), List(U8), List(U8) -> (App(st), List(U8), List(U8))
	settle_answers = Core.settle_collected

	## Give an adapter request its typed reader before it enters a plan.
	make_ask : Engine.Request, (Engine.Result -> Try(output, error)) -> Engine.Ask(output, error)
	make_ask = Core.make_ask

	## Unwrap an [Engine.Ask] into its raw request and result reader, so a
	## peer frontend sharing platform services can dispatch it without wrapping.
	unwrap_ask : Engine.Ask(output, error) -> { request : Engine.Request, read : (Engine.Result -> Try(output, error)) }
	unwrap_ask = Core.unwrap_ask

	## Read a platform service request's encoded operands, owned handles and admission policy.
	service_request_data : Engine.ServiceRequest -> ServiceRequestData
	service_request_data = Services.request_data

	## Read a platform service command's encoded operands and owned handles.
	service_command_data : Engine.ServiceCommand -> ServiceCommandData
	service_command_data = Services.command_data

	## Encode a platform [ServiceOutcome] as an [Engine.Result] matching the
	## engine's own admission and service delivery conventions (`Refused` maps
	## to `Refused`, and all other outcomes wrap in `ServiceResult`).
	service_result : ServiceOutcome -> Engine.Result
	service_result = |outcome| match outcome {
		Refused => Refused
		_ => ServiceResult(Services.result(outcome))
	}
}

HostTestAsker := [Live].{
	request : HostTestAsker, Str -> Engine.Request
	request = |_, input| EngineHost.service_request({
		kind: 500,
		payload: input.to_utf8(),
		handles: [],
		policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShotWithProgress, exclusive: 0 },
		local_refusal: None,
	})

	result : HostTestAsker, Engine.Result -> Try(Str, Str)
	result = |_, raw| match EngineHost.service_outcome(raw) {
		Ok(Answered({ tag: 1, payload, handles: [] })) => Ok(Str.from_utf8(payload) ?? "bad")
		Ok(Answered({ tag: 2, payload, handles: [] })) => Err(Str.from_utf8(payload) ?? "bad")
		Ok(Refused) => Err("refused")
		_ => crash "internal: EngineHost.result: host test asker received unexpected outcome"
	}
}

host_envelope : { kind : [Final, NonFinal], tag : U16, payload : List(U8) } -> List(U8)
host_envelope = |{ kind, tag, payload }| {
	length = payload.len().to_u32_wrap()
	final_byte = match kind {
		Final => 1
		NonFinal => 0
	}
	[
		32,
		final_byte,
		tag.to_u8_wrap(),
		tag.shr_wrap(8).to_u8_wrap(),
		0,
		0,
		0,
		0,
		length.to_u8_wrap(),
		length.shr_wrap(8).to_u8_wrap(),
		length.shr_wrap(16).to_u8_wrap(),
		length.shr_wrap(24).to_u8_wrap(),
	].concat(payload)
}

## EngineHost.service_outcome delivers non-final Update frames beside Answered.
expect {
	frame = { tag: 9, payload: [1, 2], handles: [EngineHost.handle_from_box(Box.box(77.U64))] }
	raw_update = ServiceResult(Services.result(Update(frame)))
	raw_answer = ServiceResult(Services.result(Answered(frame)))
	EngineHost.service_outcome(raw_update) == Ok(Update(frame)) and EngineHost.service_outcome(raw_answer) == Ok(Answered(frame))
}

## EngineHost.follow_with, follow_when_with, resource_with_updates and gather_with
## fold platform-defined non-final frames through EngineHost.driver.
expect {
	show_layer = |layer| {
		r = match layer.request {
			Idle => "idle"
			Waiting(code) => "wait:${code.to_str()}"
			Running => "run"
		}
		a = match layer.answer {
			Unanswered => "none"
			Answered(value) => "ok:${value}"
			Failed(err) => "err:${err}"
		}
		"${r}|${a}"
	}
	resource_config = EngineHost.follow_with(
		HostTestAsker.Live,
		{
			init: { request: Idle, answer: Unanswered },
			pending: |layer, _| { ..layer, request: Waiting(1.U8) },
			update: |layer, _, frame| match frame {
				{ tag: 20, payload: [code], handles: [] } => { ..layer, request: Waiting(code) }
				{ tag: 21, payload: [], handles: [] } => { ..layer, request: Running }
				_ => layer
			},
			resolve: |_, _, outcome| match outcome {
				Ok(value) => { request: Idle, answer: Answered(value) }
				Err(err) => { request: Idle, answer: Failed(err) }
			},
		},
	)
	view = |_| Engine.element(
		"main",
		[],
		[
			EngineHost.resource_with_updates(Engine.const("one"), resource_config, |layer| Engine.text_s(layer.map(show_layer))),
			EngineHost.gather_with(
				HostTestAsker.Live,
				{
					pending: |_| Waiting(1.U8),
					update: |job, _, frame| match frame {
						{ tag: 21, payload: [], handles: [] } => Running
						_ => job
					},
					resolve: |_, _, outcome| match outcome {
						Ok(value) => Answered(value)
						Err(err) => Failed(err)
					},
					settled: |job| match job {
						Answered(value) => Answered(value)
						Failed(err) => Failed(err)
						_ => Working
					},
				},
				Engine.const(["p", "q"]),
				|gathered| Engine.text_s(
					gathered.map(
						|state| {
							parts = state.jobs.map(
								|job| match job {
									Waiting(code) => "W${code.to_str()}"
									Running => "R"
									Answered(value) => "A:${value}"
									Failed(error) => "F:${error}"
								},
							)
							Str.join_with(parts, ",")
						},
					),
				),
			),
		],
	)
	driver = EngineHost.driver(EngineHost.program_raw({}, view))
	(s0, _, _) = (driver.init)([])
	# id 1 belongs to resource_with_updates; ids 2 and 3 belong to gather_with.
	(s1, _, _) = (driver.answer)(s0, [], [], 1, host_envelope({ kind: NonFinal, tag: 20, payload: [4] }), [])
	(s2, _, _) = (driver.answer)(s1, [], [], 1, host_envelope({ kind: NonFinal, tag: 21, payload: [] }), [])
	(s3, _, _) = (driver.answer)(s2, [], [], 1, host_envelope({ kind: Final, tag: 1, payload: "done".to_utf8() }), [])
	(s4, c4, _) = (driver.answer)(s3, [], [], 3, host_envelope({ kind: NonFinal, tag: 21, payload: [] }), [])
	(s5, c5, _) = (driver.answer)(s4, [], [], 2, host_envelope({ kind: Final, tag: 1, payload: "P".to_utf8() }), [])
	(s6, c6, _) = (driver.answer)(s5, [], [], 3, host_envelope({ kind: Final, tag: 1, payload: "Q".to_utf8() }), [])
	{
		live_mid: (driver.live)(s2),
		live_after_res: (driver.live)(s3),
		live_end: (driver.live)(s6),
		c4_nonempty: !c4.is_empty(),
		c5_nonempty: !c5.is_empty(),
		c6_nonempty: !c6.is_empty(),
		settled: (driver.settled)(s2).is_ok() and (driver.settled)(s4).is_ok() and (driver.settled)(s6).is_ok(),
	} == {
		live_mid: [1, 2, 3],
		live_after_res: [2, 3],
		live_end: [],
		c4_nonempty: True,
		c5_nonempty: True,
		c6_nonempty: True,
		settled: True,
	}
}

## EngineHost.follow_when_with issues nothing on Skip and folds updates on Run.
expect {
	config = EngineHost.follow_when_with(
		HostTestAsker.Live,
		{
			init: { request: Idle, answer: Unanswered },
			pending: |layer, want| match want {
				Run(_) => { ..layer, request: Waiting(0.U8) }
				Skip => { request: Idle, answer: Unanswered }
			},
			update: |layer, _, frame| match frame {
				{ tag: 21, payload: [], handles: [] } => { ..layer, request: Running }
				_ => layer
			},
			resolve: |_, _, outcome| match outcome {
				Ok(value) => { request: Idle, answer: Answered(value) }
				Err(err) => { request: Idle, answer: Failed(err) }
			},
		},
	)
	view = |_| Engine.state(
		Skip,
		|want| Engine.element(
			"main",
			[],
			[
				Engine.element("button", [Engine.on("click", want.update(|_| Run("go")))], []),
				EngineHost.resource_with_updates(
					want.signal(),
					config,
					|layer| Engine.text_s(
						layer.map(
							|current| match (current.request, current.answer) {
								(Idle, Unanswered) => "skip"
								(Waiting(_), _) => "wait"
								(Running, _) => "run"
								(Idle, Answered(value)) => "ok:${value}"
								(Idle, Failed(error)) => "err:${error}"
							},
						),
					),
				),
			],
		),
	)
	driver = EngineHost.driver(EngineHost.program_raw({}, view))
	(s0, _, _) = (driver.init)([])
	(s1, _, _) = (driver.event)(s0, [], [], 2, 0, [])
	(s2, _, _) = (driver.answer)(s1, [], [], 1, host_envelope({ kind: NonFinal, tag: 21, payload: [] }), [])
	(s3, _, _) = (driver.answer)(s2, [], [], 1, host_envelope({ kind: Final, tag: 1, payload: "yes".to_utf8() }), [])
	{
		live_skip: (driver.live)(s0),
		live_run: (driver.live)(s1),
		live_update: (driver.live)(s2),
		live_done: (driver.live)(s3),
		settled: (driver.settled)(s0).is_ok() and (driver.settled)(s2).is_ok() and (driver.settled)(s3).is_ok(),
	} == {
		live_skip: [],
		live_run: [1],
		live_update: [1],
		live_done: [],
		settled: True,
	}
}

## Attributes that follow one reading send what the same ones send when each
## reads it by itself, in a block, in a row and in a branch of a row: at the mount, when one changes,
## when all do, when one goes away, and nothing when none does. They work the
## reading out once each time, and the others once each. A page with rows also
## works out its list, and only the row that changed.
expect {
	word = |digit| if (digit == 0) Absent else Present(digit.to_str())
	names = ["data-a", "data-b", "data-c"]
	words = |n| [word(n % 10), word(n // 10 % 10), word(n // 100 % 10)]
	apart = |signal| [Engine.attr_presence("data-a", signal.map(|n| word(n % 10))), Engine.attr_presence("data-b", signal.map(|n| word(n // 10 % 10))), Engine.attr_presence("data-c", signal.map(|n| word(n // 100 % 10)))]
	block = |attrs| Engine.element("main", [], [Engine.state(121.U64, |look| Engine.element("p", [Engine.attr("id", "x"), Engine.on("next", look.update(following))].concat(attrs(look.signal())), []))])
	rows = |attrs| Engine.element(
		"main",
		[],
		[Engine.state(121.U64, |look| Engine.element("p", [Engine.on("next", look.update(following))], [Engine.each(look.signal().map(|n| Engine.Rows.distinct([{ key: "a", n }, { key: "b", n: 121 }], |row| row.key)), |row| Engine.element("i", attrs(row.field(|item| item.n)), []))]))],
	)
	# The same rows, with the element in a branch of each.
	branches = |attrs| Engine.element(
		"main",
		[],
		[Engine.state(121.U64, |look| Engine.element("p", [Engine.on("next", look.update(following))], [Engine.each(look.signal().map(|n| Engine.Rows.distinct([{ key: "a", n }, { key: "b", n: 121 }], |row| row.key)), |row| Engine.element("i", [], [Engine.when(row.field(|item| item.n > 0), || Engine.element("b", attrs(row.field(|item| item.n)), []), || Engine.text("none"))]))]))],
	)
	# The row a selection names has another look, and "a" and "b" take turns.
	picks = |attrs| Engine.element(
		"main",
		[],
		[
			Engine.state(
				121.U64,
				|look| {
					picked = Engine.keyed(look.signal().map(|n| if (n % 2 == 0) "b" else "a"), 121.U64, 340)
					Engine.element("p", [Engine.on("next", look.update(following))], [Engine.each(Engine.const(Engine.Rows.distinct(["a", "b", "c"], |key| key)), |row| Engine.element("i", attrs(row.select(picked)), []))])
				},
			),
		],
	)
	run = |page| {
		(first, mounted) = Core.take_cmds(Core.mount(page), [])
		var $app = first
		var $sent = [mounted]
		var $evals = [Core.evals(first)]
		while $sent.len() < 6 {
			before = Core.evals($app)
			(next, commands) = Core.take_cmds(Core.event($app, 2, 0, ""), [])
			$app = next
			$sent = $sent.append(commands)
			$evals = $evals.append(Core.evals(next) - before)
		}
		{ sent: $sent, evals: $evals, settled: Core.settled($app).is_ok() }
	}
	one = run(block(|signal| [EngineHost.attrs_s(signal, names, words)]))
	three = run(block(apart))
	row_one = run(rows(|signal| [EngineHost.attrs_s(signal, names, words)]))
	row_three = run(rows(apart))
	branch_one = run(branches(|signal| [EngineHost.attrs_s(signal, names, words)]))
	branch_three = run(branches(apart))
	pick_one = run(picks(|signal| [EngineHost.attrs_s(signal, names, words)]))
	pick_three = run(picks(apart))
	one.settled and row_one.settled and branch_one.settled and pick_one.settled
		and one.sent == three.sent and row_one.sent == row_three.sent and branch_one.sent == branch_three.sent and pick_one.sent == pick_three.sent
		and one.evals == [1, 1, 1, 1, 1, 1] and three.evals == [3, 3, 3, 3, 3, 3]
		and row_one.evals == [3, 2, 2, 2, 2, 1] and row_three.evals == [7, 4, 4, 4, 4, 1]
		and branch_one.evals == [5, 3, 3, 3, 3, 1] and branch_three.evals == [9, 5, 5, 5, 5, 1]
		and pick_one.evals == [4, 2, 2, 2, 0, 0] and pick_three.evals == [10, 6, 6, 6, 0, 0]
}

## What the page of the test above shows next: one attribute, all of them, one
## that goes away, a look with the same words, and the same look again.
following : U64 -> U64
following = |n| match n {
	121 => 122
	122 => 343
	343 => 340
	340 => 1340
	_ => 1340
}

## A constant is mounted as fixed attributes, without a reader, and an absent
## one is left out.
expect {
	(joined, sent) = Core.take_cmds(Core.mount(Engine.element("p", [EngineHost.attrs_s(Engine.const(1.U64), ["data-a", "data-b"], |n| [Present(n.to_str()), Absent])], [])), [])
	(_, fixed) = Core.take_cmds(Core.mount(Engine.element("p", [Engine.attr("data-a", "1")], [])), [])
	sent == fixed and Core.evals(joined) == 0
}

## EngineHost.constant_value answers for a constant and for what is made of constants alone.
expect {
	on = Engine.const(Bool.True)
	name : Engine.Signal(Engine.Root, Str)
	name = "Save"
	(
		EngineHost.constant_value(on),
		EngineHost.constant_value(on.map(|is_on| if (is_on) "true" else "false")),
		EngineHost.constant_value(on.map2(name, |is_on, text| (is_on, text))),
		EngineHost.constant_value(name),
		EngineHost.constant_value(on.lift()),
	) == (Ok(Bool.True), Ok("true"), Ok((Bool.True, "Save")), Ok("Save"), Ok(Bool.True))
}

## A state that still has its first value varies, and so does all that reads it.
## A builder that leaves out a default attribute therefore sends that one, and
## its change arrives.
expect {
	enabled = |signal| match EngineHost.constant_value(signal) {
		Ok(True) => []
		_ => [Engine.attr_s("enabled", signal.map(|is_on| if (is_on) "true" else "false"))]
	}
	kinds = |signal| [
		EngineHost.constant_value(signal).is_ok(),
		EngineHost.constant_value(signal.map(|_| Bool.True)).is_ok(),
		EngineHost.constant_value(signal.map2(Engine.const(Bool.True), |_, fixed| fixed)).is_ok(),
		EngineHost.constant_value(Engine.const(Bool.True).map2(signal, |fixed, _| fixed)).is_ok(),
		EngineHost.constant_value(signal.lift()).is_ok(),
	]
	view = |_| Engine.state(
		Bool.True,
		|is_on| {
			if kinds(is_on.signal()).any(|constant| constant) {
				crash "internal: a state was read as a constant"
			}
			Engine.element(
				"main",
				[],
				[
					Engine.element("button", [Engine.on("click", is_on.update(|value| !value))], []),
					Engine.element("native-fixed", enabled(Engine.const(Bool.True)), []),
					Engine.element("native-state", enabled(is_on.signal()), []),
				],
			)
		},
	)
	driver = EngineHost.driver(EngineHost.program_raw({}, view))
	(page, mounted, _) = (driver.init)([])
	(_, changed, _) = (driver.event)(page, [], [], 2, 0, [])
	sent = Str.from_utf8_lossy(mounted)
	sent.split_on("enabled").len() == 2 and sent.contains("true") and Str.from_utf8_lossy(changed).contains("false")
}

## A row's key varies between rows although no turn changes it.
expect {
	view = |_| Engine.element(
		"main",
		[],
		[
			Engine.each(
				Engine.const(Engine.Rows.distinct(["a", "b"], |item| item)),
				|row| {
					if EngineHost.constant_value(row.key()).is_ok() {
						crash "internal: a row's key was read as a constant"
					}
					Engine.element("li", [], [Engine.text_s(row.key())])
				},
			),
		],
	)
	(_, commands, _) = (EngineHost.driver(EngineHost.program_raw({}, view)).init)([])
	!commands.is_empty()
}

## Unwrapping a platform Ask exposes its encoded request data, command operands
## and typed reader for peer runtimes without adding a wrapper type.
expect {
	policy : EngineHost.ServicePolicy
	policy = { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }
	ask = EngineHost.service_ask(
		{ kind: 99, payload: [1, 2], handles: [], policy, local_refusal: None },
		|outcome| match outcome {
			Answered({ tag: 100, payload: [n], handles: [] }) => Ok(n)
			Refused => Err(Refused)
			_ => Err(Bad)
		},
	)
		.map_ok(|n| n.to_u64() * 10)
	unwrapped = EngineHost.unwrap_ask(ask)
	ask_ok = match unwrapped.request {
		ServiceRequest(req) => {
			data = EngineHost.service_request_data(req)
			data.kind == 99
				and data.payload == [1, 2]
				and (unwrapped.read)(EngineHost.service_result(Answered({ tag: 100, payload: [7], handles: [] }))) == Ok(70)
				and (unwrapped.read)(EngineHost.service_result(Refused)) == Err(Refused)
		}
		_ => Bool.False
	}
	cmd_ask = Engine.command(EngineHost.service_command({ kind: 231, payload: [9], handles: [] }))
	cmd_ok = match EngineHost.unwrap_ask(cmd_ask).request {
		ServiceCommand(cmd) => {
			data = EngineHost.service_command_data(cmd)
			data.kind == 231 and data.payload == [9]
		}
		_ => Bool.False
	}
	again_unwrapped = EngineHost.unwrap_ask(Engine.again({}))
	again_ok = again_unwrapped.request == Self and (again_unwrapped.read)(Now) == Ok({})
	outcomes_ok = [
		Answered({ tag: 100, payload: [7], handles: [] }),
		Update({ tag: 101, payload: [8], handles: [] }),
		LocalRefused([3]),
		Busy,
		Refused,
	].all(|outcome| EngineHost.service_outcome(EngineHost.service_result(outcome)) == Ok(outcome))
	refused_direct = EngineHost.service_result(Refused) == Refused
	ask_ok and cmd_ok and again_ok and outcomes_ok and refused_direct
}

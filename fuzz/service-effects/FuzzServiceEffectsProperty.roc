import engine.Core
import engine.EngineHost
import star.Fuzz
import star.Model
import star.Star

## The fixture issues one progress-capable service each time its conditional
## scope mounts. A separate handle listener sends an unawaited command just
## as it consumes that handle. This platform mints boxes in the test process
## so the allocation counters can check they leave with the owning state.
Slot : [None, Held(EngineHost.HostHandle)]

Ui : { shown : Bool, step : U64, slot : Slot }

Event : [Toggle, Answer(U32), Progress(U32), Handle(U8)]

token : { generation : U64, kind : U64, index : U64 } -> U64
token = |{ generation, kind, index }| generation * 16777216 + kind * 65536 + index

hold : { generation : U64, kind : U64, index : U64 } -> EngineHost.HostHandle
hold = |data| EngineHost.handle_from_box(Box.box(token(data)))

kind_of : EngineHost.HostHandle -> U64
kind_of = |handle| (handle.token() // 65536) % 256

request : U64, Bool -> Core.Ask(EngineHost.HostHandle, [Busy, Refused])
request = |step, keep| {
	issued = hold({ generation: step + 1, kind: 1, index: step % 64 })
	EngineHost.service_ask(
		{
			kind: 1000,
			payload: [],
			handles: [issued],
			policy: { dispose: if (keep) Keep else Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShotWithProgress, exclusive: 1 },
			local_refusal: None,
		},
		|response| match response {
			Answered({ tag: 2, payload: [seen], handles: [received] }) if kind_of(received) == 2 and seen.to_u64() == issued.token() // 16777216 =>
				Ok(received)
			Busy => Err(Busy)
			Refused => Err(Refused)
			_ => crash "contract: service answer has the wrong handle kind or belongs to a different reader"
		},
	)
}

view : Bool -> Core.Elem(Core.Root({}))
view = |keep| {
	initial : Ui
	initial = { shown: True, step: 0, slot: None }
	Core.state(
		initial,
		|ui| {
			showing = ui.signal().map(|current| current.shown)
			watch_slot = Core.watch_changes(
				ui.signal().map(|current| current.slot),
				|slot| match slot {
					Held(resource) => [Core.command(EngineHost.service_command({ kind: 1001, payload: [], handles: [resource] }))]
					None => []
				},
				Core.ignore({}),
			)
			Core.element(
				"div",
				[
					Core.on("click", ui.update(|current| { shown: !current.shown, step: current.step + 1, slot: None })),
					Core.on_handles(
						{
							event: "drop",
							kind: 2,
							policy: {},
							decode: |record, handles| match (record, handles) {
								([1], [handle]) if kind_of(handle) == 3 => Ok(handle)
								_ => Err("test platform drop has the wrong handle kind")
							},
						},
						ui.set_value(|current, resource| { ..current, slot: Held(resource) }),
					),
				],
				[
					watch_slot,
					Core.when(
						showing,
						|| Core.state(
							None,
							|latest| {
								react = latest.on_result(
									|slot, _, result| match result {
										Ok(resource) => Held(resource)
										Err(_) => slot
									},
								).with_progress({}, latest.on_progress(|slot, _, _| slot))
								Core.watch(ui.signal().lift().map(|current| current.step), |step| [request(step, keep)], react)
							},
						),
						|| Core.text(""),
					),
				],
			)
		},
	)
}

Stats : { issued : U64, delivered : U64, stale : U64, refused : U64, cancelled : U64, live : U64, reparented : U64, skipped : U64 }

Lease : [Vacant, Occupied({ id : U32, orphan : Bool, generation : U8 })]

Oracle : { stats : Stats, progress : U64, shown : Bool, keep : Bool, step : U64, next : U32, next_handle : U8, lease : Lease }

Fixture := { page : EngineHost.App({}), model : Oracle, command_ok : Bool }.{
	# Model.apply compares its states only to detect a rest state at the end
	# of the path. The rules below check every step's actual observations.
	is_eq : Fixture, Fixture -> Bool
	is_eq = |before, after| before.model == after.model and Core.fx_stats(before.page) == Core.fx_stats(after.page)
}

on_toggle : Oracle -> Oracle
on_toggle = |model| {
	step = model.step + 1
	stats = model.stats
	if model.shown {
		match model.lease {
			Occupied(entry) if !entry.orphan and model.keep =>
				{ ..model, shown: False, step, lease: Occupied({ ..entry, orphan: True }), stats: { ..stats, reparented: stats.reparented + 1 } }
			Occupied(entry) if !entry.orphan =>
				{ ..model, shown: False, step, lease: Vacant, stats: { ..stats, cancelled: stats.cancelled + 1, live: 0 } }
			_ => { ..model, shown: False, step }
		}
	} else {
		match model.lease {
			Vacant => {
				..model,
				shown: True,
				step,
				next: model.next + 1,
				lease: Occupied({ id: model.next, orphan: False, generation: (step + 1).to_u8_wrap() }),
				stats: { ..stats, issued: stats.issued + 1, live: 1 },
			}
			Occupied(_) =>
				{ ..model, shown: True, step, next: model.next + 1, stats: { ..stats, refused: stats.refused + 1, delivered: stats.delivered + 1 } }
		}
	}
}

advance : Fixture, Event -> Fixture
advance = |{ page, model, .. }, event| {
	stats = model.stats
	match event {
		Toggle =>
			Fixture.{ page: Core.event(page, 1, 0, ""), model: on_toggle(model), command_ok: True }
		Handle(index) => {
			generation = model.next_handle
			boxed = Box.box(token({ generation: generation.to_u64(), kind: 3, index: index.to_u64() }))
			(next, commands, _) = Core.handle_ingress(page, [], [], 1, 1, [1], [boxed])
			expected = [0, 33, 233, 3, 1, 0, 0, 0, index, 0, 3, generation, 0, 0, 0, 0, 0, 0, 0, 0]
			Fixture.{ page: next, model: { ..model, next_handle: generation + 1 }, command_ok: commands == expected }
		}
		Answer(id) => {
			{ generation, expected, kind } = match model.lease {
				Occupied(entry) if entry.id == id =>
					{
						generation: entry.generation,
						kind: 2.U64,
						expected: { ..model, lease: Vacant, stats: { ..stats, delivered: stats.delivered + 1, live: 0, skipped: stats.skipped + (if (entry.orphan) 1 else 0) } },
					}
				_ => { generation: 0, kind: 3, expected: { ..model, stats: { ..stats, stale: stats.stale + 1 } } }
			}
			boxed = Box.box(token({ generation: 1, kind, index: id.to_u64() % 64 }))
			frame = [32, 1, 2, 0, 1, 0, 0, 0, 1, 0, 0, 0, generation]
			(next, _, _) = Core.handle_ingress(page, [], [], 0xffffffff, id, frame, [boxed])
			Fixture.{ page: next, model: expected, command_ok: True }
		}
		Progress(id) => {
			expected = match model.lease {
				Occupied(entry) if entry.id == id =>
					{ ..model, progress: model.progress + 1, stats: { ..stats, skipped: stats.skipped + (if (entry.orphan) 1 else 0) } }
				_ => { ..model, stats: { ..stats, stale: stats.stale + 1 } }
			}
			next = Core.progress(page, id, { direction: Receiving, done: 1, total: Known(2) })
			Fixture.{ page: next, model: expected, command_ok: True }
		}
	}
}

machine : Bool -> Model.Machine(Fixture, Event)
machine = |keep| {
	page = Core.mount(view(keep))
	{
		init: Fixture.{
			page,
			command_ok: True,
			model: {
				stats: { issued: 1, live: 1, delivered: 0, stale: 0, refused: 0, cancelled: 0, reparented: 0, skipped: 0 },
				progress: 0,
				shown: True,
				keep,
				step: 0,
				next: 2,
				next_handle: 1,
				lease: Occupied({ id: 1, orphan: False, generation: 1 }),
			},
		},
		enabled: |_| [Toggle],
		step: advance,
		rules: [
			Model.always(
				"every issued id and lifecycle count equals the reference",
				|{ page: current, model, .. }| {
					live = match model.lease {
						Occupied(entry) => [entry.id]
						Vacant => []
					}
					Core.fx_live(current) == live and Core.fx_stats(current) == model.stats and Core.work_counters(current).get(47) == Ok(model.progress)
				},
			),
			Model.always("the platform's command names the incoming handle", |{ command_ok, .. }| command_ok),
			Model.always("each service turn settles the reactive tree", |{ page: current, .. }| Core.settled(current).is_ok()),
		],
	}
}

decode : List(U8) -> List(Event)
decode = |bytes| bytes.take_first(64).map(
	|byte| match byte % 4 {
		0 => Toggle
		1 => Answer((byte // 4).to_u32())
		2 => Progress((byte // 4).to_u32())
		_ => Handle(byte // 4)
	},
)

exercise : List(U8), Bool -> {}
exercise = |bytes, keep| {
	run = Model.apply(machine(keep), decode(bytes))
	if run.verdict != Completed {
		crash "service lifecycle violated ${Str.inspect(run.verdict)} after ${Str.inspect(run.trace)}"
	}
	{}
}

test! : List(U8) => Fuzz.Outcome
test! = |bytes| {
	measurement = Star.start_measure!("service scopes and their handles")
	exercise(bytes, True)
	exercise(bytes, False)
	stats = measurement.finish!()
	# Keep the invocation input alive across the measurement boundary by reading
	# it in the check afterwards, so its own release cannot hide a leaked
	# allocation or make exit_live drop below entry_live.
	if stats.entry_live_allocs != stats.exit_live_allocs or stats.entry_live_bytes != stats.exit_live_bytes {
		crash "a balanced sequence retained an engine allocation for ${Str.inspect(bytes)}"
	}
	Fuzz.keep
}

FuzzServiceEffectsProperty := [].{
	target = Fuzz.target_with!({
		name: "service-effects",
		generator: Fuzz.raw_bytes,
		examples: [
			Fuzz.saved({ name: "reparent-busy-terminal-and-remount", revision: "1", bytes: [0, 0, 6, 5, 0, 0, 13] }),
			Fuzz.saved({ name: "handle-ingress-and-disposal", revision: "1", bytes: [7, 11, 0, 7, 0, 5, 5] }),
		],
		test!,
		show: |bytes| Str.inspect(decode(bytes)),
	})
}

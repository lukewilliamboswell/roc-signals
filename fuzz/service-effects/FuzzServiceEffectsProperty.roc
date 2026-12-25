import engine.Core
import engine.Engine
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

Event : [Toggle, Answer(U64), Progress(U64), Handle(U8)]

token : { generation : U64, kind : U64, index : U64 } -> U64
token = |{ generation, kind, index }| generation * 16777216 + kind * 65536 + index

hold : { generation : U64, kind : U64, index : U64 } -> EngineHost.HostHandle
hold = |data| EngineHost.handle_from_box(Box.box(token(data)))

kind_of : EngineHost.HostHandle -> U64
kind_of = |handle| (handle.token() // 65536) % 256

watch_request : U64, Bool -> Core.Ask(EngineHost.HostHandle, [Busy, Refused])
watch_request = |step, keep| {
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
								Core.watch(ui.signal().lift().map(|current| current.step), |step| [watch_request(step, keep)], react)
							},
						),
						|| Core.text(""),
					),
				],
			)
		},
	)
}

Stats : { issued : U64, delivered : U64, stale : U64, refused : U64, cancelled : U64, live : U64, reparented : U64, skipped : U64, waited : U64, dropped : U64, waiting : U64 }

Lease : [Vacant, Occupied({ id : U64, orphan : Bool, generation : U8 })]

Oracle : { stats : Stats, progress : U64, shown : Bool, keep : Bool, step : U64, next : U64, next_handle : U8, lease : Lease }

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
			(next, _, _) = Core.deliver_answer(page, [], [], id, frame, [boxed])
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
				stats: { issued: 1, live: 1, delivered: 0, stale: 0, refused: 0, cancelled: 0, reparented: 0, skipped: 0, waited: 0, dropped: 0, waiting: 0 },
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
		1 => Answer((byte // 4).to_u64())
		2 => Progress((byte // 4).to_u64())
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

## Second fixture: `EngineHost.resource_with_updates` (via `follow_with`) and
## `EngineHost.gather_with` (two jobs) inside a toggleable `when` branch.
## Exercises non-final `Services.Update` frames (including with handles),
## equality pruning on repeated updates, supersession discarding stale updates,
## and kept-request reparenting vs cancellation on disposal.
UpdateAsker := [Keep, Cancel].{
	request : UpdateAsker, U64 -> Engine.Request
	request = |mode, input| EngineHost.service_request({
		kind: 1002,
		payload: [input.to_u8_wrap()],
		handles: [],
		policy: {
			dispose: match mode {
				Keep => Keep
				Cancel => Cancel
			},
			supersede: Cancel,
			keep_current: Allow,
			delivery: OneShotWithProgress,
			exclusive: 0,
		},
		local_refusal: None,
	})

	result : UpdateAsker, Engine.Result -> Try(U8, U8)
	result = |_, raw| match EngineHost.service_outcome(raw) {
		Ok(Answered({ tag: 1, payload: [value], handles: [] })) => Ok(value)
		Ok(Answered({ tag: 2, payload: [err], handles: [] })) => Err(err)
		Ok(Refused) => Err(255)
		_ => crash "contract: update asker received unexpected outcome"
	}
}

UpdateLayer : { phase : [Idle, Wait(U8), Run(U64)], answer : [Unanswered, OkVal(U8), ErrVal(U8)] }

UpdateJob : [Wait(U8), Run(U64), Done(U8), Failed(U8)]

UpdateEvent : [ToggleScope, BumpInput, NonFinal(U64, U8, U8), Finish(U64, Bool, U8)]

UpdateKind : [Res, Gather(U64)]

LiveReq : { id : U64, kind : UpdateKind, orphan : Bool }

UpdateOracle : {
	stats : Stats,
	progress : U64,
	shown : Bool,
	keep : Bool,
	step : U64,
	next : U64,
	live : List(LiveReq),
	res_layer : UpdateLayer,
	gather_jobs : List(UpdateJob),
	gather_all : [Unanswered, OkAll(List(U8)), ErrAll(U8)],
}

UpdateFixture := { page : EngineHost.App({}), model : UpdateOracle, commands_ok : Bool }.{
	is_eq : UpdateFixture, UpdateFixture -> Bool
	is_eq = |before, after| before.model == after.model and Core.fx_stats(before.page) == Core.fx_stats(after.page)
}

fold_update_layer : UpdateLayer, EngineHost.ServiceFrame -> UpdateLayer
fold_update_layer = |layer, frame| match frame {
	{ tag: 10, payload: [code], handles: [] } => { ..layer, phase: Wait(code) }
	{ tag: 11, payload: [], handles: [handle] } => { ..layer, phase: Run(handle.token() % 4) }
	_ => layer
}

fold_update_job : UpdateJob, EngineHost.ServiceFrame -> UpdateJob
fold_update_job = |job, frame| match frame {
	{ tag: 10, payload: [code], handles: [] } => Wait(code)
	{ tag: 11, payload: [], handles: [handle] } => Run(handle.token() % 4)
	_ => job
}

gather_all_after : [Unanswered, OkAll(List(U8)), ErrAll(U8)], List(UpdateJob) -> [Unanswered, OkAll(List(U8)), ErrAll(U8)]
gather_all_after = |prev, jobs| {
	var $oks = []
	for job in jobs {
		match job {
			Wait(_) | Run(_) => {
				return prev
			}
			Failed(err) => {
				return ErrAll(err)
			}
			Done(value) => {
				$oks = $oks.append(value)
			}
		}
	}
	OkAll($oks)
}

show_update_layer : UpdateLayer -> Str
show_update_layer = |layer| {
	p = match layer.phase {
		Idle => "i"
		Wait(c) => "w${c.to_str()}"
		Run(h) => "r${h.to_str()}"
	}
	a = match layer.answer {
		Unanswered => "u"
		OkVal(v) => "o${v.to_str()}"
		ErrVal(e) => "e${e.to_str()}"
	}
	"${p}:${a}"
}

show_update_job : UpdateJob -> Str
show_update_job = |job| match job {
	Wait(c) => "w${c.to_str()}"
	Run(h) => "r${h.to_str()}"
	Done(v) => "d${v.to_str()}"
	Failed(e) => "f${e.to_str()}"
}

updates_view : Bool -> Engine.Elem(Engine.Root)
updates_view = |keep| {
	asker = if (keep) UpdateAsker.Keep else UpdateAsker.Cancel
	res_cfg = EngineHost.follow_with(
		asker,
		{
			init: { phase: Idle, answer: Unanswered },
			pending: |layer, _| { ..layer, phase: Wait(0) },
			update: |layer, _, frame| fold_update_layer(layer, frame),
			every_ms: 16,
			resolve: |_, _, outcome| match outcome {
				Ok(v) => { phase: Idle, answer: OkVal(v) }
				Err(e) => { phase: Idle, answer: ErrVal(e) }
			},
		},
	)
	gather_cfg = {
		pending: |_| Wait(0),
		update: |job, _, frame| fold_update_job(job, frame),
		every_ms: 16,
		resolve: |_, _, outcome| match outcome {
			Ok(v) => Done(v)
			Err(e) => Failed(e)
		},
		settled: |job| match job {
			Done(v) => Answered(v)
			Failed(e) => Failed(e)
			_ => Working
		},
	}
	Engine.state(
		{ shown: True, step: 0.U64 },
		|ui| {
			step_sig = ui.signal().map(|s| s.step)
			Engine.element(
				"div",
				[
					Engine.on("click", ui.update(|s| { ..s, shown: !s.shown })),
					Engine.on("input", ui.update(|s| { ..s, step: s.step + 1 })),
				],
				[
					Engine.when(
						ui.signal().map(|s| s.shown),
						|| Engine.element(
							"section",
							[],
							[
								EngineHost.resource_with_updates(step_sig, res_cfg, |layer| Engine.text_s(layer.map(show_update_layer))),
								EngineHost.gather_with(
									asker,
									gather_cfg,
									step_sig.map(|n| [n * 2, n * 2 + 1]),
									|g| Engine.text_s(g.map(|st| Str.join_with(st.jobs.map(show_update_job), ","))),
								),
							],
						),
						|| Engine.text("off"),
					),
				],
			)
		},
	)
}

update_envelope : Bool, U16, List(U8), U32 -> List(U8)
update_envelope = |final, tag, payload, handle_count| {
	n = payload.len().to_u32_wrap()
	[
		32,
		if (final) 1 else 0,
		tag.to_u8_wrap(),
		tag.shr_wrap(8).to_u8_wrap(),
		handle_count.to_u8_wrap(),
		handle_count.shr_wrap(8).to_u8_wrap(),
		handle_count.shr_wrap(16).to_u8_wrap(),
		handle_count.shr_wrap(24).to_u8_wrap(),
		n.to_u8_wrap(),
		n.shr_wrap(8).to_u8_wrap(),
		n.shr_wrap(16).to_u8_wrap(),
		n.shr_wrap(24).to_u8_wrap(),
	].concat(payload)
}

live_ids_of : List(LiveReq) -> List(U64)
live_ids_of = |reqs| reqs.map(|r| r.id)

admit_triple : UpdateOracle -> UpdateOracle
admit_triple = |model| {
	var $next = model.next
	var $live = model.live
	var $stats = model.stats
	var $res_layer = model.res_layer
	var $gather_jobs = model.gather_jobs
	var $gather_all = model.gather_all
	for kind in [Res, Gather(0), Gather(1)] {
		id = $next
		$next = $next + 1
		if $live.len() < 32 {
			$live = $live.append({ id, kind, orphan: False })
			$stats = { ..$stats, issued: $stats.issued + 1, live: $live.len() }
		} else {
			$stats = { ..$stats, refused: $stats.refused + 1, delivered: $stats.delivered + 1 }
			match kind {
				Res => {
					$res_layer = { phase: Idle, answer: ErrVal(255) }
				}
				Gather(at) => {
					$gather_jobs = $gather_jobs.set(at, Failed(255)) ?? $gather_jobs
					$gather_all = gather_all_after($gather_all, $gather_jobs)
				}
			}
		}
	}
	{ ..model, next: $next, live: $live, stats: $stats, res_layer: $res_layer, gather_jobs: $gather_jobs, gather_all: $gather_all }
}

on_toggle_updates : UpdateOracle -> UpdateOracle
on_toggle_updates = |model| {
	stats = model.stats
	if model.shown {
		owned = model.live.keep_if(|r| !r.orphan)
		if model.keep {
			live = model.live.map(|r| { ..r, orphan: True })
			{
				..model,
				shown: False,
				live,
				stats: { ..stats, reparented: stats.reparented + owned.len() },
			}
		} else {
			live = model.live.keep_if(|r| r.orphan)
			{
				..model,
				shown: False,
				live,
				stats: { ..stats, cancelled: stats.cancelled + owned.len(), live: live.len() },
			}
		}
	} else {
		admit_triple({
			..model,
			shown: True,
			res_layer: { phase: Wait(0), answer: Unanswered },
			gather_jobs: [Wait(0), Wait(0)],
			gather_all: Unanswered,
		})
	}
}

on_bump_updates : UpdateOracle -> UpdateOracle
on_bump_updates = |model| {
	step = model.step + 1
	if !model.shown {
		{ ..model, step }
	} else {
		owned = model.live.keep_if(|r| !r.orphan)
		kept_orphans = model.live.keep_if(|r| r.orphan)
		stats = model.stats
		admit_triple({
			..model,
			step,
			live: kept_orphans,
			res_layer: { ..model.res_layer, phase: Wait(0) },
			gather_jobs: [Wait(0), Wait(0)],
			stats: { ..stats, cancelled: stats.cancelled + owned.len(), live: kept_orphans.len() },
		})
	}
}

advance_updates : UpdateFixture, UpdateEvent -> UpdateFixture
advance_updates = |{ page, model, .. }, event| {
	stats = model.stats
	match event {
		ToggleScope =>
			UpdateFixture.{ page: Core.event(page, 1, 0, ""), model: on_toggle_updates(model), commands_ok: True }
		BumpInput =>
			UpdateFixture.{ page: Core.event(page, 1, 1, ""), model: on_bump_updates(model), commands_ok: True }
		NonFinal(id, mode, code) => {
			tag_kind = mode % 3
			(frame_bytes, boxes, frame) = match tag_kind {
				0 => {
					val = code % 4
					(update_envelope(False, 10, [val], 0), [], { tag: 10.U16, payload: [val], handles: [] })
				}
				1 => {
					tok = (code % 4).to_u64()
					(update_envelope(False, 11, [], 1), [Box.box(tok)], { tag: 11.U16, payload: [], handles: [EngineHost.handle_from_box(Box.box(tok))] })
				}
				_ => (update_envelope(False, 12, [], 0), [], { tag: 12.U16, payload: [], handles: [] })
			}
			(next, commands, _) = Core.deliver_answer(page, [], [], id, frame_bytes, boxes)
			match model.live.find_first(|r| r.id == id) {
				Err(_) =>
					UpdateFixture.{
						page: next,
						model: { ..model, stats: { ..stats, stale: stats.stale + 1 } },
						commands_ok: commands.is_empty(),
					}
				Ok(entry) if entry.orphan =>
					UpdateFixture.{
						page: next,
						model: { ..model, progress: model.progress + 1, stats: { ..stats, skipped: stats.skipped + 1 } },
						commands_ok: commands.is_empty(),
					}
				Ok(entry) => match entry.kind {
					Res => {
						after_layer = fold_update_layer(model.res_layer, frame)
						changed = after_layer != model.res_layer
						UpdateFixture.{
							page: next,
							model: { ..model, progress: model.progress + 1, res_layer: after_layer },
							commands_ok: if (changed) !commands.is_empty() else commands.is_empty(),
						}
					}
					Gather(at) => {
						old_job = model.gather_jobs.get(at) ?? Wait(0)
						new_job = fold_update_job(old_job, frame)
						changed = new_job != old_job
						jobs = model.gather_jobs.set(at, new_job) ?? model.gather_jobs
						UpdateFixture.{
							page: next,
							model: { ..model, progress: model.progress + 1, gather_jobs: jobs },
							commands_ok: if (changed) !commands.is_empty() else commands.is_empty(),
						}
					}
				}
			}
		}
		Finish(id, is_ok, val) => {
			tag = if (is_ok) 1.U16 else 2.U16
			frame_bytes = update_envelope(True, tag, [val % 4], 0)
			(next, commands, _) = Core.deliver_answer(page, [], [], id, frame_bytes, [])
			match model.live.find_first(|r| r.id == id) {
				Err(_) =>
					UpdateFixture.{
						page: next,
						model: { ..model, stats: { ..stats, stale: stats.stale + 1 } },
						commands_ok: commands.is_empty(),
					}
				Ok(entry) => {
					remaining = model.live.drop_if(|r| r.id == id)
					base_stats = { ..stats, delivered: stats.delivered + 1, live: remaining.len(), skipped: stats.skipped + (if (entry.orphan) 1 else 0) }
					if entry.orphan {
						UpdateFixture.{
							page: next,
							model: { ..model, live: remaining, stats: base_stats },
							commands_ok: commands.is_empty(),
						}
					} else {
						match entry.kind {
							Res => {
								after_layer = { phase: Idle, answer: if (is_ok) OkVal(val % 4) else ErrVal(val % 4) }
								UpdateFixture.{
									page: next,
									model: { ..model, live: remaining, stats: base_stats, res_layer: after_layer },
									commands_ok: True,
								}
							}
							Gather(at) => {
								new_job = if (is_ok) Done(val % 4) else Failed(val % 4)
								jobs = model.gather_jobs.set(at, new_job) ?? model.gather_jobs
								all = gather_all_after(model.gather_all, jobs)
								UpdateFixture.{
									page: next,
									model: { ..model, live: remaining, stats: base_stats, gather_jobs: jobs, gather_all: all },
									commands_ok: True,
								}
							}
						}
					}
				}
			}
		}
	}
}

updates_machine : Bool -> Model.Machine(UpdateFixture, UpdateEvent)
updates_machine = |keep| {
	page = Core.mount(updates_view(keep))
	{
		init: UpdateFixture.{
			page,
			commands_ok: True,
			model: {
				stats: { issued: 3, live: 3, delivered: 0, stale: 0, refused: 0, cancelled: 0, reparented: 0, skipped: 0, waited: 0, dropped: 0, waiting: 0 },
				progress: 0,
				shown: True,
				keep,
				step: 0,
				next: 4,
				live: [{ id: 1, kind: Res, orphan: False }, { id: 2, kind: Gather(0), orphan: False }, { id: 3, kind: Gather(1), orphan: False }],
				res_layer: { phase: Wait(0), answer: Unanswered },
				gather_jobs: [Wait(0), Wait(0)],
				gather_all: Unanswered,
			},
		},
		enabled: |_| [ToggleScope, BumpInput],
		step: advance_updates,
		rules: [
			Model.always(
				"every update resource and gather id and lifecycle count equals the reference",
				|{ page: current, model, .. }|
					Core.fx_live(current) == live_ids_of(model.live)
						and Core.fx_stats(current) == model.stats
						and Core.work_counters(current).get(47) == Ok(model.progress),
			),
			Model.always("update frames respect equality pruning and stale/orphan silence", |{ commands_ok, .. }| commands_ok),
			Model.always("each update resource turn settles the reactive tree", |{ page: current, .. }| Core.settled(current).is_ok()),
		],
	}
}

decode_updates : List(U8) -> List(UpdateEvent)
decode_updates = |bytes| bytes.take_first(48).map(
	|byte| match byte % 6 {
		0 => ToggleScope
		1 => BumpInput
		2 | 3 => NonFinal(((byte // 6) % 10 + 1).to_u64(), (byte // 60) % 3, (byte // 18) % 4)
		_ => Finish(((byte // 6) % 10 + 1).to_u64(), (byte // 60) % 2 == 0, (byte // 18) % 4)
	},
)

exercise_updates : List(U8), Bool -> {}
exercise_updates = |bytes, keep| {
	run = Model.apply(updates_machine(keep), decode_updates(bytes))
	if run.verdict != Completed {
		crash "update resource lifecycle violated ${Str.inspect(run.verdict)} after ${Str.inspect(run.trace)}"
	}
	{}
}

test! : List(U8) => Fuzz.Outcome
test! = |bytes| {
	measurement = Star.start_measure!("service scopes and their handles")
	exercise(bytes, True)
	exercise(bytes, False)
	exercise_updates(bytes, True)
	exercise_updates(bytes, False)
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
			Fuzz.saved({ name: "updates-pruning-supersede-and-reparent", revision: "1", bytes: [2, 2, 62, 14, 74, 1, 2, 62, 20, 86, 0, 20, 22, 0, 100] }),
		],
		test!,
		show: |bytes| "${Str.inspect(decode(bytes))} | ${Str.inspect(decode_updates(bytes))}",
	})
}

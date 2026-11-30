## The roc-signals Web platform wraps the shared pure Roc engine package.
## It exposes the app authoring vocabulary, supplies hosted worker operations,
## and connects the same engine driver to the Wasm and native spec hosts.
##
## An app binds a `program` as `main`. One entry builds for two targets:
##
## - `roc build --target=wasm32` gives the module the browser runs. The Zig
##   host (`host/host.zig`) holds one opaque box of the store and sites, and the
##   command buffer between calls; JavaScript (`runtime.mjs`) reads the buffer
##   straight from linear memory.
## - `roc build --target=x64musl` (Linux), `arm64mac` or `x64mac` (macOS) or
##   `x64win` (Windows) gives the app's native `.scm` spec runner:
##   `SpecRunner.roc` drives the same `main` and checks it against the
##   `Dom.roc` oracle, and the native host (`host/spec.zig`) supplies the
##   process entry, the allocator, the `Cli` file and output services and
##   worker jobs in child processes. Run it as `RUNNER FILE.scm...`.
platform ""
	requires {
		[Store : st] for main : Engine.Program(st)
	}
	exposes [Base64, Clipboard, Engine, FileType, Files, Html, Layout, Order, Port, PortJson, Svg, Url, Web, WebCrypto, Wire, Worker]
	packages { cbor: "https://github.com/lukewilliamboswell/roc-cbor/releases/download/0.6.3/J3xX4n61WoMZKK3tdWTnZBdKaVbi8SvXvmtC5i3qDAER.tar.zst", engine: "../engine/main.roc", parser: "https://github.com/lukewilliamboswell/roc-parser/releases/download/6.0.0-rc.5/822J9njyNR1vgyX1KG4ck496dBx3AnLfvn2zHXn15Ksw.tar.zst", unicode: "https://github.com/roc-lang/unicode/releases/download/4.3.3/AJfFMmhvmbgn7THAF1E1sofC3dZaVWPFmVV7GH8Bc7k7.tar.zst" }
	provides {
		"roc_engine_ask": ask_for_host!,
		"roc_engine_drop": drop_for_host,
		"roc_engine_event": event_for_host,
		"roc_engine_files": files_for_host,
		"roc_engine_forget": forget_for_host,
		"roc_engine_handles": handles_for_host,
		"roc_engine_ingress": ingress_for_host,
		"roc_engine_init": init_for_host,
		"roc_engine_key": key_for_host,
		"roc_engine_keys": keys_for_host,
		"roc_engine_prepare": prepare_for_host!,
		"roc_engine_version": version_for_host,
		"roc_engine_work": work_for_host!,
		"roc_spec_main": spec_main_for_host!,
	}
	hosted {
		"roc_task_append": Hosted.append!,
		"roc_task_append_file": Hosted.append_file!,
		"roc_task_finish": Hosted.finish!,
		"roc_task_mint": Hosted.mint!,
		"roc_task_open": Hosted.open!,
		"roc_task_read": Hosted.read!,
		"roc_task_size": Hosted.size!,
		"roc_test_crypto": Cli.crypto!,
		"roc_test_file_exists": Cli.file_exists!,
		"roc_test_hold_key": Cli.hold_key!,
		"roc_test_live_allocations": Cli.live_allocations!,
		"roc_test_live_bytes": Cli.live_bytes!,
		"roc_test_live_files": Cli.live_files!,
		"roc_test_live_keys": Cli.live_keys!,
		"roc_test_live_targets": Cli.live_targets!,
		"roc_test_mint_files": Cli.mint_files!,
		"roc_test_mint_targets": Cli.mint_targets!,
		"roc_test_mute_dbg": Cli.mute_dbg!,
		"roc_test_now_ns": Cli.now_ns!,
		"roc_test_read_file": Cli.read_file!,
		"roc_test_released_files": Cli.released_files!,
		"roc_test_released_targets": Cli.released_targets!,
		"roc_test_sha256": Cli.sha256!,
		"roc_test_stderr": Cli.stderr!,
		"roc_test_stdout": Cli.stdout!,
		"roc_test_work": Cli.work!,
	}
	targets: {
		inputs_dir: "targets/",
		wasm32: {
			inputs: ["host.wasm", app],
			exports: ["protocol_version", "fault", "boot_keys", "init", "event", "event_files", "event_key", "event_handles", "event_service", "ingress", "handles_begin", "handles_stage", "handles_tokens", "handles_released", "keys_stage", "keys_tokens", "keys_released", "files_stage", "files_tokens", "files_released", "drop", "payload_reserve", "work", "prepare", "ask", "forget", "cmd_ptr", "cmd_len", "work_ptr", "work_len", "metric", "reset_metrics", "err_ptr", "err_len", "dbg_ptr", "dbg_len"],
		},
		x64musl: { inputs: ["rcrt1.o", "spec.o", app, "libc.a", "libzigc.a", "libcompiler_rt.a"] },
		arm64mac: { inputs: ["libhost.a", app] },
		x64mac: { inputs: ["libhost.a", app] },
		x64win: { inputs: ["host.lib", app, "kernel32.lib"] },
	}

import Base64
import Cli
import Clipboard
import WebCrypto
import engine.EngineHost
import Effects
import Engine
import Layout
import Port
import PortJson
import Url
import Web
import Wire
import Worker
import Files
import FileType
import ProgramCore
import Hosted
import Html
import Svg
import Order
import ProtocolFacts
import SpecRunner

## One host call's result: the state (owned by the host until the next call),
## this turn's command bytes and the instance's work record (both owned
## by the host, lent to JS, and passed back into the next call for reuse).
Step : { cmds : List(U8), state : Handle, work : List(U8) }

## The host owns one opaque box containing the store as plain Roc data and
## the site tree beside it. The host neither inspects nor shares either part.
## The nested boxed Iter is the narrow #12953 workaround for sites containing
## functions: https://github.com/roc-lang/roc/issues/12953.
## TODO https://github.com/roc-lang/roc/issues/13012: keeping the store outside
## that closure avoids borrowed capture updates;
## local site storage remains affected by https://github.com/roc-lang/roc/issues/13012.
Handle : Box({ store : Store, sites : Box(Iter(EngineHost.Sites(Store))) })

## The handle over the state the host keeps until its next call.
hold : EngineHost.App(Store) -> Handle
hold = |engine| {
	(store, sites) = EngineHost.split(engine)
	Box.box({
		store,
		sites: Box.box(
			Iter.custom(
				Some(sites),
				Ok(1),
				|seed|
					match seed {
						Some(state) => Ok((state, None))
						None => Err(NoMore)
					},
			),
		),
	})
}

## The state a handle holds; the host passes each handle back once.
release : Handle -> EngineHost.App(Store)
release = |handle| {
	{ store, sites } = Box.unbox(handle)
	match Box.unbox(sites).next() {
		One({ item, rest: _ }) => EngineHost.join(store, item)
		_ => crash "internal: the host passed an engine handle whose state was already taken"
	}
}

## The wire protocol version the engine speaks (design.md, Appendix B).
version_for_host : () -> U32
version_for_host = || ProgramCore.driver(main).version

## The storage keys the app declares, encoded count:u32 (key:str)*; the host
## reads their values before mount.
keys_for_host : () -> List(U8)
keys_for_host = || ProtocolFacts.append_declaration((ProgramCore.driver(main).keys)())

## Mount with the boot bytes (URL and declared storage values).
init_for_host : List(U8) -> Step
init_for_host = |boot| {
	(state, cmds, work) = (ProgramCore.driver(main).init)(boot)
	{ cmds, state: hold(state), work }
}

## Route a DOM event (node id, handler number, payload bytes) through one
## turn, reusing the previous call's command and work buffers.
event_for_host : Handle, List(U8), List(U8), U32, U32, List(U8) -> Step
event_for_host = |boxed, buf, wbuf, node, handler, payload| {
	(next, cmds, work) = (ProgramCore.driver(main).event)(release(boxed), buf, wbuf, node, handler, payload)
	{ cmds, state: hold(next), work }
}

## Move one untargeted occurrence's staged record and handles into the store
## root turn. Only a successful return publishes its command batch.
ingress_for_host : Handle, List(U8), List(U8), U8, List(U8), List(Box(U64)) -> Step
ingress_for_host = |boxed, buf, wbuf, phase, record, handles| {
	(next, cmds, work) = (ProgramCore.driver(main).ingress)(release(boxed), buf, wbuf, phase, record, handles)
	{ cmds, state: hold(next), work }
}

## A derived key's result. The typed key handles move from the host's one
## staged set into Roc; an event of another kind may never carry them.
key_for_host : Handle, List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> Step
key_for_host = |boxed, buf, wbuf, node, handler, payload, handles| {
	(next, cmds, work) = (ProgramCore.driver(main).key)(release(boxed), buf, wbuf, node, handler, payload, handles)
	{ cmds, state: hold(next), work }
}

## A files-kind event: the file record and the handles the host minted for its
## files, which move into the engine with the call.
files_for_host : Handle, List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> Step
files_for_host = |boxed, buf, wbuf, node, handler, record, blobs| {
	(next, cmds, work) = (ProgramCore.driver(main).files)(release(boxed), buf, wbuf, node, handler, record, blobs)
	{ cmds, state: hold(next), work }
}

## Move staged boxes into a platform DOM event or an ordinary service
## result turn. Roc takes ownership of every listed box, even on a stale route.
handles_for_host : Handle, List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> Step
handles_for_host = |boxed, buf, wbuf, node, handler, record, handles| {
	(next, cmds, work) = (ProgramCore.driver(main).handles)(release(boxed), buf, wbuf, node, handler, record, handles)
	{ cmds, state: hold(next), work }
}

## A worker instance's job (design.md, "Workers"): run the task named in
## the payload (`name:str input:rest`) with the handles the host minted for
## the job's files, which move into Roc with the call, and return its
## answer, `n:u32 (token:u64)* output:rest`, which the host keeps readable
## until the next call. The engine gets the platform's hosted effects with
## the call (`Effects.job`), and the job's files and builders carry them;
## nothing else that runs in an instance can reach them. A worker instance never
## mounts.
work_for_host! : List(U8), List(Box(U64)) => List(U8)
work_for_host! = |payload, handles| EngineHost.work!(ProgramCore.shared_program(main), Effects.job, payload, handles)

## A worker instance's preparation (design.md, "Prepared state"): run the
## preparation named in `prep:str init:rest` with the handles of its files
## and return the state the instance keeps, which the host owns until a
## job runs a task on it or the instance forgets it.
prepare_for_host! : List(U8), List(Box(U64)) => Box(EngineHost.Kept)
prepare_for_host! = |payload, handles| Box.box(EngineHost.work_prepare!(ProgramCore.shared_program(main), Effects.job, payload, handles))

## A job of a preparation's task on the held state: the state moves in and
## back out with the job's answer, so the host owns it again after the call.
ask_for_host! : Box(EngineHost.Kept), List(U8), List(Box(U64)) => { held : Box(EngineHost.Kept), out : List(U8) }
ask_for_host! = |boxed, payload, handles| {
	state = Box.unbox(boxed)
	out = EngineHost.work_ask!(state, payload, handles)
	{ held: Box.box(state), out }
}

## Let go of the held state: the instance evicts it or prepares another.
forget_for_host : Box(EngineHost.Kept) -> {}
forget_for_host = |_boxed| {}

## Teardown: the state and both buffers are released with the call.
drop_for_host : Handle, List(U8), List(U8) -> {}
drop_for_host = |_boxed, _buf, _wbuf| {}

## The native spec runner: `SpecRunner.main!` over this app's `main`, with
## the native host's file and output services.
spec_main_for_host! : List(Str) => I32
spec_main_for_host! = |args| SpecRunner.main!(ProgramCore.driver(main), { read_file!: Cli.read_file!, stdout!: Cli.stdout!, stderr!: Cli.stderr!, now_ns!: Cli.now_ns!, work!: Cli.work!, mint_files!: Cli.mint_files!, live_files!: Cli.live_files!, mint_targets!: Cli.mint_targets!, live_targets!: Cli.live_targets!, released_targets!: Cli.released_targets!, released_files!: Cli.released_files!, sha256!: Cli.sha256!, crypto!: Cli.crypto!, hold_key!: Cli.hold_key!, live_keys!: Cli.live_keys!, live_allocations!: Cli.live_allocations!, live_bytes!: Cli.live_bytes!, mute_dbg!: Cli.mute_dbg! }, args)

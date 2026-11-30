#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	engine: "../engine/main-fuzz.roc",
	pf: "../platform/main-fuzz.roc",
	roc: "nightly-2026-11-27-f79ae91",
}

import cli.OsStr
import pf.Dom
import pf.SpecRunner

## Exercise the runner's real hosted worker-answer path. Recording wraps the
## Program entries, so the test observes calls rather than restating dispatch.
main! : List(OsStr) => Try({}, _)
main! = |_args| {
	program = SpecRunner.recording(probe({}))
	(inst, _, _) = (program.init)([])
	base = SpecRunner.fresh(inst, SpecRunner.fresh_browser({}))
	output = [42.U8, 0]
	empty = SpecRunner.put_u64(SpecRunner.put_u32([10], 0), output.len()).concat(output)
	metadata = SpecRunner.put_str(SpecRunner.put_str(SpecRunner.put_u64(SpecRunner.put_u32([10], 1), 3), "answer.txt"), "text/plain")
	with_file = SpecRunner.put_u64(metadata, output.len()).concat(output).concat([97, 98, 99])
	mint! = |count| List.repeat(Box.box(0x1010001.U64), count)
	plain = SpecRunner.deliver_work!(program, base, 7, empty, mint!) ? WorkerAnswerDeliveryFailed
	files = SpecRunner.deliver_work!(program, base, 7, with_file, mint!) ? WorkerAnswerDeliveryFailed
	refused = SpecRunner.deliver_work!(program, base, 7, with_file, |_count| []) ? WorkerAnswerDeliveryFailed
	actual = {
		plain: describe(plain.inst.calls),
		files: describe(files.inst.calls),
		refused: describe(refused.inst.calls),
		file_bytes: files.browser.files.map(|file| file.bytes),
	}
	expected = {
		plain: [{ entry: "handles", target: InFlight(0), payload: answer(SpecRunner.put_u32([10], 0).concat(output), 0), kinds: [] }],
		files: [{ entry: "handles", target: InFlight(0), payload: answer(metadata.concat(output), 1), kinds: [1] }],
		refused: [{ entry: "handles", target: InFlight(0), payload: answer([11, 2], 0), kinds: [] }],
		file_bytes: [[97, 98, 99]],
	}
	if actual == expected {
		Ok({})
	} else {
		Err(WorkerAnswerEntryMismatch(actual))
	}
}

## A minimal Program has a live request and no command or worker simulation.
## Its actual entry is observed by SpecRunner.recording's ordinary wrappers.
probe : {} -> SpecRunner.Program({})
probe = |_props| {
	version: Dom.protocol_version,
	keys: || [],
	init: |_boot| ({}, [], List.repeat(0, 8)),
	event: |_, _, _, _, _, _| crash "worker answer entered an event without its service envelope",
	files: |_, _, _, _, _, _, _| crash "worker answer entered the legacy file result entry",
	handles: |inst, _buf, _work, _node, _handler, _payload, _handles| (inst, [], List.repeat(0, 8)),
	ingress: |_, _, _, _, _, _| crash "worker answer entered the root ingress",
	settled: |_inst| Ok({}),
	live: |_inst| [7],
}

## Build the independently expected service envelope.
answer : List(U8), U32 -> List(U8)
answer = |payload, count| {
	head = SpecRunner.put_u32([32, 1, payload.first() ?? 0, 0], count)
	body = payload.drop_first(1)
	SpecRunner.put_u32(head, body.len().to_u32_wrap()).concat(body)
}

## Observe the selected entry and staged handle kinds without retaining boxes.
describe : List(SpecRunner.Call) -> List({ entry : Str, target : SpecRunner.Target, payload : List(U8), kinds : List(U8) })
describe = |calls| calls.map(
	|call| {
		(entry, kinds) = match call.files {
			Event => ("event", [])
			Files(_) => ("files", [])
			ServiceHandles(held) => ("handles", held)
			ServiceKey(_) => ("key", [])
		}
		{ entry, kinds, target: call.target, payload: call.payload }
	},
)

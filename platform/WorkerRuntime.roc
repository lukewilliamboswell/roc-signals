import engine.Engine
import engine.EngineHost
import FileInternal
import WebServiceWire

## Web worker registration and the adapters at the page and worker
## boundaries. It preserves the prepared state's one opaque box.
WorkerRuntime := [].{

	## The Web platform file whose Blob handle the worker adapter transfers.
	File : FileInternal.File

	## Hosted file operations supplied by the Web platform to a running job.
	JobEffects : FileInternal.JobEffects

	## Worker faults are platform results, apart from a task's own answer.
	WorkFault : [Contract, ResourceLimit, OutOfMemory, AppCrash, ExpectFailed, Unavailable, Executor, Internal]

	## A worker task as the catalogue holds it (design.md, "Workers"): a
	## namespaced name (`"example.org/search/filter"`) and its effectful
	## entry `run!`, from input bytes and the handles the worker's host minted
	## for the job's files to its answer, `n:u32 (token:u64)* output:rest`.
	## `Worker` makes one from a typed task; apps list it in `with_workers`.
	##
	## A preparation registers under its own name with the names of the
	## tasks that read its state (`tasks`), and `prepare!` builds the
	## [Prepared] value those tasks read; a task that is not a preparation's has no
	## `tasks`. A preparation's `run!`, and a task's `prepare!`, are contract
	## errors.
	Registration :: { name : Str, is_preparation : Bool, tasks : List(Str), run! : (List(U8), List(File) => List(U8)), prepare! : (List(U8), List(File) => Prepared) }

	## For the worker adapter: the task `name`, whose effectful entry `run!`
	## turns a request's input bytes and the handles of its files into its
	## answer, `n:u32 (token:u64)* output:rest`. It runs in a worker
	## instance, where it may call the platform's hosted effects on those
	## handles and on builders it opens.
	registration : Str, (List(U8), List(File) => List(U8)) -> Registration
	registration = |name, run!| { name, is_preparation: False, tasks: [], run!, prepare!: not_prepared }

	## For the worker adapter: the preparation `name`, whose state the tasks
	## `tasks` read. `prepare!` turns the preparation's input bytes and its
	## files into the [Prepared] value a worker instance may keep between
	## jobs; every answer must be what preparing afresh and asking would give.
	registration_prepared : Str, List(Str), (List(U8), List(File) => Prepared) -> Registration
	registration_prepared = |name, tasks, prepare!| { name, is_preparation: True, tasks, run!: |_, _| crash "contract: worker task \"${name}\" is a preparation; ask one of its tasks", prepare! }

	## A preparation's state as the worker adapter builds it: the
	## preparation's name and `ask!`, a closure over the typed state that
	## runs one of its tasks, `ask!(task, input_bytes, files)`, and answers as
	## a task's entry does. `work_prepare!` turns it into the [Kept] value
	## the worker's host holds.
	Prepared :: { prep : Str, ask! : (Str, List(U8), List(File) => List(U8)) }

	## For the worker adapter: the prepared state of the preparation `prep`.
	kept : Str, (Str, List(U8), List(File) => List(U8)) -> Prepared
	kept = |prep, ask!| { prep, ask! }

	## A preparation's state as a worker instance holds it between jobs
	## (design.md, "Prepared state"): the preparation's name and `ask!`,
	## which runs one of its tasks on the job's handles, `ask!(task,
	## input_bytes, handles)`. It takes handles, not files, and captures the
	## job effects `work_prepare!` was handed, so no function value appears
	## in its type but the one the host boundary requires boxed. The state
	## never crosses a boundary; the worker's host keeps one `Box(Kept)` as
	## the page's host keeps one opaque instance handle, and every answer is what preparing
	## afresh would give. Compiler workaround
	## (https://github.com/roc-lang/roc/issues/12953): the host boundary
	## rejects `Box(Kept)` while `ask!` is a bare function, so `ask!` is boxed
	## on its own (`work_prepare!` boxes it, `work_ask!` unboxes it) until
	## the plain box is accepted again.
	Kept :: { prep : Str, ask! : Box((Str, List(U8), List(Box(U64)) => List(U8))) }

	## For the platform's hosts: a worker instance's job entry (design.md,
	## "Workers"). It runs the task named in `name:str input:rest` with the
	## handles the instance's host minted for the job's files, in the
	## request's order, and returns its answer, `n:u32 (token:u64)*
	## output:rest`: the instance's tokens of the files the answer holds,
	## then the answer's bytes. A name that is not a task registered in this
	## module, or the name of a preparation's task (those run through
	## `work_prepare!` and `work_ask!`), is a contract error that poisons this
	## worker instance only.
	work! : List(Registration), JobEffects, List(U8), List(Box(U64)) => List(U8)
	work! = |registrations, effects, payload, handles| {
		(name, at) = get_str(payload, 0, "job payload")
		match registrations.find_first(|r| r.name == name) {
			Ok(r) if !r.is_preparation => {
				run! = r.run!
				owned_bytes(run!(payload.drop_first(at), FileInternal.job_files(handles, effects)))
			}
			Ok(_) => crash "contract: worker task \"${name}\" is a preparation; ask one of its tasks"
			Err(_) =>
				if registrations.any(|r| r.tasks.contains(name)) {
					crash "contract: worker task \"${name}\" belongs to a preparation; its jobs run through the preparation"
				} else {
					crash "contract: worker task \"${name}\" is not registered in this module"
				}
		}
	}

	## For the platform's hosts: a worker instance's preparation entry
	## (design.md, "Prepared state"). It runs the preparation named in
	## `prep:str init:rest` on that input and the handles of the
	## preparation's files and returns the state the instance keeps. A name
	## that is not a preparation registered in this module is a contract
	## error that poisons this worker instance only.
	work_prepare! : List(Registration), JobEffects, List(U8), List(Box(U64)) => Kept
	work_prepare! = |registrations, effects, payload, handles| {
		(prep, at) = get_str(payload, 0, "prepare payload")
		match registrations.find_first(|r| r.name == prep and r.is_preparation) {
			Ok(r) => {
				prepare! = r.prepare!
				prepared = prepare!(payload.drop_first(at), FileInternal.job_files(handles, effects))
				ask! = prepared.ask!
				{ prep: prepared.prep, ask!: Box.box(|task, bytes, task_handles| ask!(task, bytes, FileInternal.job_files(task_handles, effects))) }
			}
			Err(_) => crash "contract: worker task \"${prep}\" is not a preparation registered in this module"
		}
	}

	## For the platform's hosts: a job of a preparation's task on the state an
	## instance keeps, `task:str input:rest` with the handles of the task's
	## own files, answering as `work!` does.
	work_ask! : Kept, List(U8), List(Box(U64)) => List(U8)
	work_ask! = |held, payload, handles| {
		(task, at) = get_str(payload, 0, "job payload")
		ask! = Box.unbox(held.ask!)
		owned_bytes(ask!(task, payload.drop_first(at), handles))
	}

	## For the worker layer: a job's answer as its entry returns it,
	## `n:u32 (token:u64)* output:rest`, from the answer's bytes and the
	## files it holds, in the order the bytes refer to them. Each must be a
	## handle the job holds. An answer may hold at most `answer_file_limit`
	## files (design.md, "Boundedness"): the worker layer answers more as
	## `TooManyFiles` before it gets here, so more here is a platform bug.
	task_answer : Str, List(U8), List(File) -> List(U8)
	task_answer = |name, bytes, files| {
		if files.len() > WorkerRuntime.answer_file_limit {
			crash "internal: worker task \"${name}\" answered with ${files.len().to_str()} files past the bound of ${WorkerRuntime.answer_file_limit.to_str()} the worker layer refuses"
		}
		var $b = put_u32(List.with_capacity(4 + 8 * files.len() + bytes.len()), files.len().to_u32_wrap())
		for f in files {
			$b = put_u64($b, FileInternal.file_ref(f).token)
		}
		$b.concat(bytes)
	}

	## For the worker layer: how many files one job's answer may hold (16).
	answer_file_limit : U64
	answer_file_limit = 16

	## For test platforms and harnesses: the catalogue rule `with_workers`
	## enforces, as a value: the registered names in order, or the contract
	## diagnostic for a duplicate name or more than 64 registrations.
	catalogue : List(Registration) -> Try(List(Str), Str)
	catalogue = |registrations| {
		var $names = []
		for r in registrations {
			for name in [r.name].concat(r.tasks) {
				if $names.len() >= 64 {
					return Err("contract: with_workers registers more than ${(64.U64).to_str()} worker tasks (task \"${name}\" is over the bound)")
				}
				if $names.contains(name) {
					return Err("contract: worker task \"${name}\" is registered twice in with_workers")
				}
				$names = $names.append(name)
			}
		}
		Ok($names)
	}

	## The one worker request kind. The bytes stay independent of its Blob
	## handles and each provided range is checked when the batch applies.
	service_kind : U16
	service_kind = 8

	## Encoded task input and its file handles, timeout and lifetime rules.
	RequestProps : {
		task : Str,
		input : List(U8),
		files : List(File),
		timeout_ms : U32,
		on_dispose : [Stop, Keep],
		on_cancel : [Stop, Finish],
		prepared : [Unprepared, Prepared({ name : Str, input_len : U64, input_files : U64 })],
		refusal : [None, TooDeep, NanKeys],
	}

	## Frame a worker request, carrying any codec or file-count refusal to admission.
	request : RequestProps -> Engine.Request
	request = |props| {
		local_refusal = match props.refusal {
			None if props.files.len() > 192 => Refused([3])
			None => None
			TooDeep => Refused([1])
			NanKeys => Refused([2])
		}
		payload = if (local_refusal == None) request_payload(props) else WebServiceWire.put_str([], props.task)
		policy : EngineHost.ServicePolicy
		policy = { dispose: if (props.on_dispose == Keep) Keep else Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }
		EngineHost.service_request({ kind: WorkerRuntime.service_kind, payload, handles: if (local_refusal == None) props.files.map(FileInternal.blob_handle) else [], policy, local_refusal })
	}

	## Service framing gives this adapter the name first. Construction
	## checks it against the current Web program's task catalogue before
	## the engine publishes an effect.
	check : List(Str), U16, List(U8) -> Try({}, Str)
	check = |names, kind, payload| {
		if kind != WorkerRuntime.service_kind {
			return Ok({})
		}
		(name, _) = read_text(payload, 0)?
		if (names.contains(name)) Ok({}) else Err("worker task ${Str.inspect(name)} is not registered; add its registration to with_workers")
	}

	## A worker completion or the reason no task answer was delivered.
	Outcome : [Reply({ output : List(U8), files : List(File) }), Timeout, Refused, TooDeep, NanKeys, Lost(WorkFault)]

	## Strictly interpret a worker answer from the generic effect channel.
	outcome : Engine.Result -> Outcome
	outcome = |raw| match EngineHost.service_outcome(raw) {
		Ok(Refused) => Refused
		Ok(LocalRefused([1])) => TooDeep
		Ok(LocalRefused([2])) => NanKeys
		Ok(LocalRefused([3])) => Lost(ResourceLimit)
		Ok(Answered({ tag: 7, payload: [], handles: [] })) => Timeout
		Ok(Answered({ tag: 11, payload: [kind], handles: [] })) => Lost(work_fault(kind))
		Ok(Answered({ tag: 10, payload, handles })) => {
			complete = FileInternal.decode_worker_answer(payload, handles) ?? crash "contract: malformed worker answer"
			Reply(complete)
		}
		_ => crash "contract: Worker.result was given a result that is not from a worker request"
	}
}

## A plain task cannot be called as a preparation.
not_prepared : List(U8), List(WorkerRuntime.File) => WorkerRuntime.Prepared
not_prepared = |_, _| crash "internal: a task that is not a preparation was prepared"

request_payload : WorkerRuntime.RequestProps -> List(U8)
request_payload = |props| {
	{ task, input, files, timeout_ms, on_cancel, prepared, .. } = props
	var $bytes = put_u32(put_u32(put_str([], task), input.len().to_u32_wrap()).concat(input), files.len().to_u32_wrap())
	for file in files {
		{ start, len, .. } = FileInternal.file_ref(file)
		$bytes = put_u64(put_u64($bytes, start), len)
	}
	cancel : U8
	cancel = match on_cancel {
		Stop => 1
		Finish => 2
	}
	next = put_u32($bytes, timeout_ms.min(600000)).append(cancel)
	match prepared {
		Unprepared => next.append(0)
		Prepared({ name, input_len, input_files }) => {
			if input_len > input.len() or input_files > files.len() {
				crash "contract: worker task ${Str.inspect(task)} says its preparation exceeds the request"
			}
			put_u32(put_u32(put_str(next.append(1), name), input_len.to_u32_wrap()), input_files.to_u32_wrap())
		}
	}
}

put_u32 : List(U8), U32 -> List(U8)
put_u32 = WebServiceWire.put_u32

put_u64 : List(U8), U64 -> List(U8)
put_u64 = |bytes, value| put_u32(put_u32(bytes, value.to_u32_wrap()), value.shr_zf_wrap(32).to_u32_wrap())

put_str : List(U8), Str -> List(U8)
put_str = WebServiceWire.put_str

read_text : List(U8), U64 -> Try((Str, U64), Str)
read_text = |bytes, at| match bytes.drop_first(at) {
	[a, b, c, d, .. as rest] => {
		count = a.to_u64() + b.to_u64().shl_wrap(8) + c.to_u64().shl_wrap(16) + d.to_u64().shl_wrap(24)
		if count > rest.len() {
			return Err("truncated worker name")
		}
		name = Str.from_utf8(rest.take_first(count)) ? |_| "invalid UTF-8 in worker name"
		Ok((name, at + 4 + count))
	}
	_ => Err("truncated worker payload")
}

get_str : List(U8), U64, Str -> (Str, U64)
get_str = |bytes, at, at_name| read_text(bytes, at) ?? crash "contract: malformed ${at_name}"

owned_bytes : List(U8) -> List(U8)
owned_bytes = |out| match out {
	[] => []
	[first, .. as rest] => List.with_capacity(out.len()).append(first).concat(rest)
}

work_fault : U8 -> WorkerRuntime.WorkFault
work_fault = |class| match class {
	1 => Contract
	2 => ResourceLimit
	3 => OutOfMemory
	4 => AppCrash
	5 => ExpectFailed
	6 => Unavailable
	7 => Executor
	8 => Internal
	_ => crash "contract: effect result tag 11 carries unknown fault class ${class.to_str()}"
}

## The worker catalogue lists its names in order, and a duplicate name or a
## 65th registration is the contract error that names the task.
expect {
	reg = |name| WorkerRuntime.registration(name, |b, _| b)
	var $many = []
	var $i = 0.U64
	while $i < 65 {
		$many = $many.append(reg("p${$i.to_str()}"))
		$i = $i + 1
	}
	actual = [
		Str.inspect(WorkerRuntime.catalogue([reg("a"), reg("b")])),
		Str.inspect(WorkerRuntime.catalogue([reg("a"), reg("b"), reg("a")])),
		Str.inspect(WorkerRuntime.catalogue($many.take_first(64)).is_ok()),
		Str.inspect(WorkerRuntime.catalogue($many)),
	]
	expected = [
		"Ok([\"a\", \"b\"])",
		"Err(\"contract: worker task \\\"a\\\" is registered twice in with_workers\")",
		"True",
		"Err(\"contract: with_workers registers more than 64 worker tasks (task \\\"p64\\\" is over the bound)\")",
	]
	actual == expected
}

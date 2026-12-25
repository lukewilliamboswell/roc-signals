import engine.EngineHost
import WorkerRuntime
import FileInternal
import engine.Engine exposing [Elem, In, Signal]
import FileWire as Wire
import engine.WireCodec

## Worker tasks: registered Roc functions an app runs off the page's thread.
##
## A [Task] is a name and a function `run!` from an input to a `Try` of an
## output and the task's own error, made with `task` from a props record.
## The app lists each task's `registration` in `Program.with_workers`, and
## an effect site asks for a job with `request`; the answer comes back as an
## ordinary result, read with `result`. `resource` wraps both in a resource that
## follows the answers for an input, for the common case of showing a value
## computed from other values.
##
## `run!` may be a plain calculation (`run!: |text| Ok(count_words(text))`)
## or it may call the platform's hosted effects on the files its input
## holds: read them (`file.read!`, `file.contents!`) and write new files
## (`Files.build!`, from the platform's `Files` module), which its answer
## may hold. A job's files carry its effects, which the platform hands them
## when the job starts. A job's effects are synchronous and act
## only on files. A writable snapshot arrives as a read-only file. Keep its
## save target on the page and save the job's output from a result turn.
## A job cannot wait for a timer, an event or a network
## response, and it reports nothing until it answers.
##
## The page and each worker run the same compiled module, so both know the
## types of every task: inputs, outputs and errors cross as `Wire` payloads
## the compiler derives, and an app writes no codec. A type crosses if it is
## `Wire.Sendable`: numbers, `Bool`, `Str`, lists, sets, dictionaries,
## records, tuples, tag unions, files (as handles, never their bytes), and
## nominal types that declare `parser_for : _` and `encoder_for : _`.
## Functions, states and signals do not, and using one is a
## compile error at the task's declaration. Send bulk bytes as `Wire.Bytes`,
## which crosses as one block. A task that cannot fail names its error
## [Never].
##
## One execution of a task is a job, and a job runs in an instance that
## shares nothing with the page but the input it is sent, possibly one that
## ran other jobs before. A job is stopped when its site is disposed (unless
## the task says `on_dispose: Keep`), when a `watch_latest` or `resource` site moves
## on to a newer input, or when its timeout expires: a job still waiting
## for a worker is dropped, and a running one is stopped by ending its
## instance, so the next job starts a new one (a task that says `on_cancel:
## Finish` instead lets a cancelled job complete and drops its answer). A
## job that is stopped, times out or fails leaves nothing the page can see:
## the files it was building go with it.
##
## A [Preparation] is an optional shared step, from an input to a state that
## several of its tasks read; a worker may keep that state between jobs,
## which changes how long an answer takes and never what it is.
Worker := [].{

	## Why a job has no output: the task answered with its own `error`
	## (`Failed`), its timeout expired and it was stopped (`Timeout`), the
	## in-flight bound turned the request away (`Refused`), its input or its
	## answer nested containers deeper than a payload may hold, 128 levels of
	## lists, sets, dictionaries, records, tuples, tags with a payload and
	## files (`TooDeep`: nothing was sent, or nothing answered, and the
	## worker and its prepared state are kept), its input or its answer
	## held a dictionary with more than one NaN key, which a payload cannot
	## tell apart (`NanKeys`, likewise), its answer held more than
	## 16 files (`TooManyFiles`: nothing was answered, the worker is kept, and
	## the files stay the job's), or the worker could not run
	## it or failed running it (`Lost`, with the fault class; the diagnostic
	## goes to the page's console). `Lost(ResourceLimit)` includes a request
	## or a job that exceeded a file attachment limit. A crash in a job is `Lost`, never
	## `Failed`: `Failed` is only what `run!` chose to answer.
	Error(error) : [Failed(error), Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkerRuntime.WorkFault)]

	## The error of a task that cannot fail: a type with no values.
	## `Worker.Task(Str, U64, Worker.Never)` declares a task that always
	## answers `Ok`, and a `match` on its `result` needs no `Failed` arm.
	## (The empty union `[]` says the same, but `Wire` derives no codec for
	## it, so a task's error is never `[]`.)
	Never := [].{

		## Equal, vacuously: there are no values to compare.
		is_eq : _

		## Never called: there is no value to encode.
		encoder_for : WireCodec.Format -> (Never, WireCodec.Enc(scope) -> Try(WireCodec.Enc(scope), []))
		encoder_for = |_| |_, _| crash "internal: a Never value was encoded, and Never has no values"

		## Any bytes are not a `Never`: there is no value to decode.
		parser_for : WireCodec.Format -> (WireCodec.State(scope) -> Try({ value : Never, rest : WireCodec.State(scope) }, WireCodec.Error))
		parser_for = |format| |state| Err(WireCodec.Format.invalid_value(format, state))
	}

	## What `task` is told about a task.
	##
	## - `name`: namespaced and unversioned (`"example.org/search/filter"`).
	##   Every instance runs the same module, so a name means one function,
	##   and two tasks with one name are a contract error.
	## - `run!`: what a job does with its input. It answers `Ok(output)`, or
	##   `Err(error)` for a failure the app expects (input that does not
	##   parse, a file the browser can no longer read, a builder over its
	##   bound). A pure calculation is written as a lambda,
	##   `run!: |text| Ok(count_words(text))`.
	## - `timeout`: `Ms(ms)` stops a job that has not answered `ms`
	##   milliseconds after it was requested and answers `Timeout`; the time a
	##   request waits for a free worker counts, and the platform caps it at
	##   ten minutes. `Unlimited`, the default, lets a job run until it
	##   answers or its site stops it. `Ms(0)` does not compile; use
	##   `Unlimited` explicitly for no timeout.
	## - `on_dispose`: what disposing the site that asked for a job does to
	##   it: `Stop` it (the default), or `Keep` it running and deliver its
	##   answer to the nearest surviving ancestor, for a job whose work must
	##   not be lost when a panel closes.
	## - `on_cancel`: what a running job whose request is cancelled (its site
	##   disposed, or a `watch_latest` or `resource` site moving on) does: `Stop`, the
	##   default, ends the worker running it; `Finish` lets the job complete
	##   and drops its answer, so the worker, and any prepared state it
	##   holds, is kept for the next job. A timeout always stops the job, a
	##   finishing one included, and a finishing job of a task with no
	##   timeout is stopped ten minutes after it was asked for.
	TaskProps(input, output, error) := {
		name : Str,
		run! : input => Try(output, error),
		timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
		on_dispose : [Stop, Keep] ?? Stop,
		on_cancel : [Stop, Finish] ?? Stop,
	}

	## A worker task from `input` to `output` that may fail with `error`.
	## Make one with `task`, register it once with `registration`, and use
	## the same value wherever the app asks for a job, so a request can only
	## name a task with the right types.
	Task(input, output, error) :: {
		name : Str,
		timeout_ms : U32,
		on_dispose : [Stop, Keep],
		on_cancel : [Stop, Finish],
		send : (input -> Try({ bytes : List(U8), files : List(FileInternal.File) }, [TooDeep, NanKeys])),
		receive : (List(U8), List(FileInternal.File) -> Answer(output, error)),
		entry! : (List(U8), List(FileInternal.File) => List(U8)),
	}.{

		## The task's entry for `Program.with_workers`. Register each task
		## once, in the `Program` the app binds as `main`: a name registered
		## twice is a contract error when the app mounts, and a request for a
		## task that is not registered is a contract error naming it and the
		## site.
		registration : Task(input, output, error) -> WorkerRuntime.Registration
		registration = |t| WorkerRuntime.registration(t.name, t.entry!)

		## Ask for a job and carry this task's output reader with its input.
		ask : Task(input, output, error), input -> Engine.Ask(output, Error(error))
		ask = |t, input| EngineHost.make_ask(t.request(input), |raw| t.result(raw))

		## The task's name, as the props record gave it: what a request
		## carries, what the monitor and a spec's `expect-pending-work` name
		## the task's jobs by, and what a stand-in dispatches on.
		name : Task(input, output, error) -> Str
		name = |t| t.name

		## The raw request of a job on `input`, for the asker protocol and pure
		## tests. Use `ask` in a typed plan. The input is encoded when the request is
		## issued, and later changes to the state it came from do not reach
		## the job. The files it holds travel as handles. An input nested past
		## the payload bound is not sent: the request is refused, and its result
		## is `TooDeep`; one with two NaN keys in a dictionary likewise, and its
		## result is `NanKeys`.
		request : Task(input, output, error), input -> Engine.Request
		request = |t, input| match (t.send)(input) {
			Ok({ bytes, files }) => WorkerRuntime.request({ task: t.name, input: bytes, files, timeout_ms: t.timeout_ms, on_dispose: t.on_dispose, on_cancel: t.on_cancel, prepared: Unprepared, refusal: None })
			Err(why) => WorkerRuntime.request({ task: t.name, input: [], files: [], timeout_ms: t.timeout_ms, on_dispose: t.on_dispose, on_cancel: t.on_cancel, prepared: Unprepared, refusal: refusal_of(why) })
		}

		## Read a raw result through the task's declared protocol: the
		## task's output, whose files are now handles the page holds, or why
		## there is none (see [Error]). A result that is not from a worker
		## request is a contract error.
		result : Task(input, output, error), Engine.Result -> Try(output, Error(error))
		result = |t, res| answered(res, t.receive)
	}

	## The task a props record describes:
	## `Worker.task({ name: "example.org/words/count", run!: |text| Ok(count_words(text)) })`.
	## A job runs `run!` on the input it is sent and answers with what it
	## returns. The input, the output and the error must be `Wire.Sendable`;
	## a file in any of them crosses as a handle. Names share the
	## catalogue's namespace with preparations and their tasks.
	task : TaskProps(input, output, error) -> Task(input, output, error)
		where [input.Wire.Sendable, output.Wire.Sendable, error.Wire.Sendable]
	task = |props| {
		{ name, run!, timeout, on_dispose, on_cancel } = props
		{
			name,
			timeout_ms: timeout_ms_of(timeout),
			on_dispose,
			on_cancel,
			send: |input| sent(name, input),
			receive: |bytes, files| received(name, bytes, files),
			entry!: |bytes, files| answer_of(name, run!(held_input(name, bytes, files))),
		}
	}

	## `resource(task, input, body)` follows the task's answers as `input`
	## changes. It gives `body` a signal holding the task's answer for the
	## current input, an `Engine.Remote(output, Worker.Error(error))`.
	##
	## The job for the first input starts at mount. When `input` changes to an
	## unequal value, the job for the old one is stopped and one for the new
	## value starts, in the same turn, so no answer for an old input is ever
	## shown and the app keeps no request serial. Meanwhile the layer is
	## `Pending` and keeps the previous answer. An equal input asks nothing,
	## so a job that failed (`Refused`, say) is asked for again only when the
	## input changes. Disposing the site stops its job. Readers of the layer do
	## no work while it is unchanged.
	##
	## `task` is a [Task] or a preparation's [PreparedTask]: anything with
	## `request` and `result`.
	resource : work, Signal(ctx, input), (Signal(In(ctx, Engine.Remote(output, Error(error))), Engine.Remote(output, Error(error))) -> Elem(In(ctx, Engine.Remote(output, Error(error))))) -> Elem(ctx)
		where [work.request : work, input -> Engine.Request, work.result : work, Engine.Result -> Try(output, Error(error)), input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	resource = |work, input, body| Engine.resource(input, EngineHost.follow(work), body)

	## Like `resource`, for an input that is sometimes not a question: `Run(i)`
	## asks for a job on `i`, and `Skip` stops any job and clears the answer
	## (an empty search box, a form that is not valid yet).
	resource_when : work, Signal(ctx, [Run(input), Skip]), (Signal(In(ctx, Engine.Remote(output, Error(error))), Engine.Remote(output, Error(error))) -> Elem(In(ctx, Engine.Remote(output, Error(error))))) -> Elem(ctx)
		where [work.request : work, input -> Engine.Request, work.result : work, Engine.Result -> Try(output, Error(error)), input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	resource_when = |work, input, body| Engine.resource(input, EngineHost.follow_when(work), body)

	## `gather(task, inputs, body)` asks the task one job per input (the
	## shards, ranges or batches of one question, which the pool spreads
	## over its workers) and gives `body` an `Engine.Gathered` layer: each
	## job's state as it settles, and the whole list in input order once
	## every job has answered. A new list of inputs stops the old
	## question's jobs, as `resource` does; with `on_cancel: Finish` a worker
	## keeps its prepared state. Each job takes a slot of the in-flight
	## bound, so split a question into no more parts than it allows; the
	## pool queues the jobs beyond `maxWorkers` by itself.
	gather : work, Signal(ctx, List(input)), (Signal(In(ctx, Engine.Gathered(output, Error(error))), Engine.Gathered(output, Error(error))) -> Elem(In(ctx, Engine.Gathered(output, Error(error))))) -> Elem(ctx)
		where [work.request : work, input -> Engine.Request, work.result : work, Engine.Result -> Try(output, Error(error)), input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	gather = |work, inputs, body| Engine.gather(|input| EngineHost.make_ask(work.request(input), |raw| work.result(raw)), inputs, body)

	## How a resource that follows a task stands, in one match: no job asked
	## for yet (`Unasked`), a job `Working`, its answer, or why there is
	## none: the task's own error (`Failed`) beside the platform's.
	Status(output, error) : [Unasked, Working, Answered(output), Failed(error), Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkerRuntime.WorkFault)]

	## A worker resource's value as a [Status], so a view matches one flat union
	## instead of `Failed(Failed(problem))`. While a newer job is `Working`,
	## `remote.answered()` still gives the previous answer.
	status : Engine.Remote(output, Error(error)) -> Status(output, error)
	status = |remote| match (remote.request, remote.answer) {
		(Pending, _) => Working
		(Idle, Answered(output)) => Answered(output)
		(Idle, Failed(Failed(error))) => Failed(error)
		(Idle, Failed(Timeout)) => Timeout
		(Idle, Failed(Refused)) => Refused
		(Idle, Failed(TooDeep)) => TooDeep
		(Idle, Failed(NanKeys)) => NanKeys
		(Idle, Failed(TooManyFiles)) => TooManyFiles
		(Idle, Failed(Lost(fault))) => Lost(fault)
		(Idle, Unanswered) => Unasked
	}

	# -- Preparations ---------------------------------------------------------

	## What `preparation` is told about a preparation: its `name`, namespaced
	## like a task's, and `prepare!`, which turns its input into the state its
	## tasks read, or fails with `error`, the error its tasks share. It may
	## read the files its input holds, and its answer must be a function of
	## its input alone, as every job's is. The input must be
	## `Wire.Sendable`; the state need not be.
	PreparationProps(init, state, error) := {
		name : Str,
		prepare! : init => Try(state, error),
	}

	## A preparation: a possibly expensive step from an input of type `init`
	## (a parsed document, an index) to a `state` that several of its tasks
	## read. Make one with `preparation`, make its tasks with `task`, and
	## register it once with `registration`, listing its tasks' entries.
	##
	## Keeping the state is an optimisation the runtime may or may not
	## achieve: a worker that prepared an input may keep the state and run
	## later jobs over the same input from it, so they cost the task, not the
	## preparation. It shows in time and in the monitor, never in an answer:
	## a job's answer is exactly what preparing afresh and running the task
	## would give, and a task never changes the state. A preparation that
	## fails (`prepare!` answers `Err(error)`) answers each of its tasks'
	## jobs `Failed(error)`. The state never crosses to the page.
	Preparation(init, state, error) : WorkerPreparation(init, state, error)

	## The preparation a props record describes:
	## `Worker.preparation({ name: "example.org/notes/document", prepare!: |text| Ok(lines_of(text)) })`.
	##
	## Whether a worker holds the state for an input is decided by the
	## input's exact bytes and the handles and ranges of its files: a job
	## over an equal input in a worker that kept the state reuses it.
	## Comparing those bytes costs the page time proportional to the input
	## on each job, so a large input should be a `File` (or a slice of one),
	## whose identity is its handle and range, not its bytes, and which
	## `prepare!` reads with `contents!`.
	preparation : PreparationProps(init, state, error) -> Preparation(init, state, error)
		where [init.Wire.Sendable, error.Wire.Sendable]
	preparation = |props| {
		{ name, prepare! } = props
		{
			name,
			build!: |bytes, files| prepare!(held_input(name, bytes, files)),
			send: |init| Wire.encode_with_files(name, init, ForLookup),
			fail: |error| encoded_answer(name, error, 1),
		}
	}

	## What a preparation's `task` is told about a task: as [TaskProps],
	## with `run!` taking the preparation's state beside the job's own
	## input. A timeout includes the time a worker spends preparing.
	PreparedTaskProps(state, input, output, error) := {
		name : Str,
		run! : (state, input => Try(output, error)),
		timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
		on_dispose : [Stop, Keep] ?? Stop,
		on_cancel : [Stop, Finish] ?? Stop,
	}

	## What a preparation's task is asked: the preparation's `init` and the
	## task's own `input`, for `request`, `resource` and `resource_when`.
	Question(init, input) : { init : init, input : input }

	## A preparation's task's entry for its preparation's `registration`,
	## from the task's `registration()`: the task's name and how it runs on
	## the typed state.
	PreparedTaskEntry(state) :: { name : Str, run! : (state, List(U8), List(FileInternal.File) => List(U8)) }

	## A task of a preparation, from a `Question(init, input)` to `output`,
	## failing with the preparation's `error`. Use it as a [Task] is used:
	## `ask` in an effect site, or `Worker.resource` and
	## `Worker.resource_when`.
	PreparedTask(init, state, input, output, error) :: {
		name : Str,
		prep : Str,
		timeout_ms : U32,
		on_dispose : [Stop, Keep],
		on_cancel : [Stop, Finish],
		send_init : (init -> Try({ bytes : List(U8), files : List(FileInternal.File) }, [TooDeep, NanKeys])),
		send_input : (input -> Try({ bytes : List(U8), files : List(FileInternal.File) }, [TooDeep, NanKeys])),
		receive : (List(U8), List(FileInternal.File) -> Answer(output, error)),
		entry : PreparedTaskEntry(state),
	}.{

		## The task's entry for its preparation's `registration`.
		registration : PreparedTask(init, state, input, output, error) -> PreparedTaskEntry(state)
		registration = |t| t.entry

		## The task's name, as `Task.name` gives a task's.
		name : PreparedTask(init, state, input, output, error) -> Str
		name = |t| t.name

		## Ask over a preparation with this task's own result reader retained.
		ask : PreparedTask(init, state, input, output, error), Question(init, input) -> Engine.Ask(output, Error(error))
		ask = |t, input| EngineHost.make_ask(t.request(input), |raw| t.result(raw))

		## The raw request to run the task on `input` over the preparation's
		## `init`, for the asker protocol and pure tests. Both are snapshots,
		## encoded when the request is made. Use `ask` in a typed plan. If
		## either is nested past the payload bound, nothing is sent and the
		## result is `TooDeep`; if either holds two NaN keys in a dictionary,
		## `NanKeys`.
		request : PreparedTask(init, state, input, output, error), Question(init, input) -> Engine.Request
		request = |t, { init, input }| match ((t.send_init)(init), (t.send_input)(input)) {
			(Ok(initialized), Ok(asked)) => {
				of = Prepared({ name: t.prep, input_len: initialized.bytes.len(), input_files: initialized.files.len() })
				WorkerRuntime.request({ task: t.name, input: initialized.bytes.concat(asked.bytes), files: initialized.files.concat(asked.files), timeout_ms: t.timeout_ms, on_dispose: t.on_dispose, on_cancel: t.on_cancel, prepared: of, refusal: None })
			}
			(Err(why), _) | (_, Err(why)) => WorkerRuntime.request({ task: t.name, input: [], files: [], timeout_ms: t.timeout_ms, on_dispose: t.on_dispose, on_cancel: t.on_cancel, prepared: Prepared({ name: t.prep, input_len: 0, input_files: 0 }), refusal: refusal_of(why) })
		}

		## The answer to a `request`, as `Task.result`.
		result : PreparedTask(init, state, input, output, error), Engine.Result -> Try(output, Error(error))
		result = |t, res| answered(res, t.receive)
	}
}

## The public preparation aliases this opaque implementation. Its methods
## have a distinct lexical scope from Worker.task while retaining the same
## bytes, file readers and one captured preparation state.
WorkerPreparation(init, state, error) :: {
	name : Str,
	build! : (List(U8), List(FileInternal.File) => Try(state, error)),
	send : (init -> Try({ bytes : List(U8), files : List(FileInternal.File) }, [TooDeep, NanKeys])),
	fail : (error -> List(U8)),
}.{

	## The task a props record describes, over this preparation's state:
	## `document.task({ name, run!: |lines, input| Ok(search(lines, input)) })`
	## answers `run!(state, input)` from the state the preparation
	## built. The input and the output must be `Wire.Sendable`, and the
	## task shares the preparation's error type. Names share the
	## catalogue's namespace with every other task.
	task : Worker.Preparation(init, state, error), Worker.PreparedTaskProps(state, input, output, error) -> Worker.PreparedTask(init, state, input, output, error)
		where [input.Wire.Sendable, output.Wire.Sendable, error.Wire.Sendable]
	task = |p, props| {
		{ name, run!, timeout, on_dispose, on_cancel } = props
		{
			name,
			prep: p.name,
			timeout_ms: timeout_ms_of(timeout),
			on_dispose,
			on_cancel,
			send_init: p.send,
			send_input: |input| sent(name, input),
			receive: |bytes, files| received(name, bytes, files),
			entry: {
				name,
				run!: |state, bytes, files| answer_of(name, run!(state, held_input(name, bytes, files))),
			},
		}
	}

	## The preparation's entry for `Program.with_workers`, with the
	## entries of the tasks that read its state
	## (`document.registration([summary.registration(), search.registration()])`).
	## It registers the preparation's name and each task's name; a name
	## registered twice is a contract error when the app mounts, and a job
	## of a task the preparation does not list is a contract error in the
	## worker.
	registration : Worker.Preparation(init, state, error), List(Worker.PreparedTaskEntry(state)) -> WorkerRuntime.Registration
	registration = |p, entries| {
		name = p.name
		build! = p.build!
		fail = p.fail
		WorkerRuntime.registration_prepared(
			name,
			entries.map(|e| e.name),
			|bytes, handles| {
				built = build!(bytes, handles)
				WorkerRuntime.kept(
					name,
					|asked, tbytes, thandles| match entries.find_first(|e| e.name == asked) {
						Ok(e) =>
							match built {
								Ok(state) => {
									run! = e.run!
									run!(state, tbytes, thandles)
								}
								Err(error) => fail(error)
							}
						Err(_) => crash "contract: worker task \"${asked}\" is not a task of the preparation \"${name}\""
					},
				)
			},
		)
	}
}

## A job's input, decoded with the files its worker's host minted handles
## for, in the request's order, which carry the job's effects. The page
## wrote it with the same compiled module, and the reader accepts every
## value the writer writes (`WireCodec.max_cbor_depth`), so a refusal is
## a platform bug, or a handwritten codec whose parser does not read what
## its encoder writes: the app's contract error.
held_input : Str, List(U8), List(FileInternal.File) -> input where [input.Wire.Sendable]
held_input = |name, bytes, files| match Wire.decode_with_held(bytes, files) {
	Ok(input) => input
	Err(_) => crash "contract: worker task \"${name}\" was sent bytes that are not its input type, or its encoder wrote a key twice"
}

## A job's answer as its entry returns it: the tokens of the files it
## holds, then its bytes and a byte that says whether it is `Ok` (0) or
## `Err` (1). An answer nested past the payload bound is the one byte `2`
## with no files (its files drop with the value), which the page reads as
## `TooDeep`; the worker and its prepared state are kept. One holding a
## dictionary with two NaN keys is the one byte `4`, read as `NanKeys`,
## likewise. An answer holding more files than an answer may is the one
## byte `3` with no files, read as `TooManyFiles`; its files stay the job's
## and drop with it.
answer_of : Str, Try(output, error) -> List(U8) where [output.Wire.Sendable, error.Wire.Sendable]
answer_of = |name, answer| match answer {
	Ok(value) => encoded_answer(name, value, 0)
	Err(error) => encoded_answer(name, error, 1)
}

## One side of an answer, with its flag byte.
encoded_answer : Str, value, U8 -> List(U8) where [value.Wire.Sendable]
encoded_answer = |name, value, flag| match Wire.encode_with_files(name, value, AsGiven) {
	Ok({ files, .. }) if files.len() > WorkerRuntime.answer_file_limit => WorkerRuntime.task_answer(name, [3], [])
	Ok({ bytes, files }) => WorkerRuntime.task_answer(name, bytes.append(flag), files)
	Err(TooDeep) => WorkerRuntime.task_answer(name, [2], [])
	Err(NanKeys) => WorkerRuntime.task_answer(name, [4], [])
}

## A job's answer as the page reads it: the task's output, its own error,
## or that its answer was nested past the payload bound, held two NaN keys
## in a dictionary or held more files than an answer may.
Answer(output, error) : [Value(output), TaskError(error), TooDeep, NanKeys, TooManyFiles]

## A job's answer as the page reads it, with the files the page now holds
## for it. The decode failures are platform bugs: both instances are one
## compiled module, and the reader accepts every value the writer writes
## (`WireCodec.max_cbor_depth`). The one exception is a handwritten codec
## whose parser does not read what its encoder writes, the app's contract
## error.
received : Str, List(U8), List(FileInternal.File) -> Answer(output, error) where [output.Wire.Sendable, error.Wire.Sendable]
received = |name, bytes, files| {
	body = bytes.drop_last(1)
	match bytes.last() {
		Ok(0) => match Wire.decode_with_held(body, files) {
			Ok(value) => Value(value)
			Err(_) => crash "contract: worker task \"${name}\" answered with bytes that are not its output type, or its encoder wrote a key twice"
		}
		Ok(1) => match Wire.decode_with_held(body, files) {
			Ok(error) => TaskError(error)
			Err(_) => crash "contract: worker task \"${name}\" answered with bytes that are not its error type, or its encoder wrote a key twice"
		}
		Ok(2) if body.is_empty() => TooDeep
		Ok(3) if body.is_empty() => TooManyFiles
		Ok(4) if body.is_empty() => NanKeys
		_ => crash "contract: worker task \"${name}\" answered without saying whether it succeeded"
	}
}

## A worker request's result as a task's: its answer, or why there is none.
answered : Engine.Result, (List(U8), List(FileInternal.File) -> Answer(output, error)) -> Try(output, [Failed(error), Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkerRuntime.WorkFault)])
answered = |res, receive| answer_from(WorkerRuntime.outcome(res), receive)

answer_from : WorkerRuntime.Outcome, (List(U8), List(FileInternal.File) -> Answer(output, error)) -> Try(output, [Failed(error), Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkerRuntime.WorkFault)])
answer_from = |outcome, receive| match outcome {
	Reply({ output, files }) =>
		match receive(output, files) {
			Value(value) => Ok(value)
			TaskError(error) => Err(Failed(error))
			TooDeep => Err(TooDeep)
			NanKeys => Err(NanKeys)
			TooManyFiles => Err(TooManyFiles)
		}
	TooDeep => Err(TooDeep)
	NanKeys => Err(NanKeys)
	Lost(fault) => Err(Lost(fault))
	Timeout => Err(Timeout)
	Refused => Err(Refused)
}

## A request's payload and the files it refers to, or why it is not sent:
## `TooDeep` when the input is nested past the payload bound, `NanKeys` when
## a dictionary in it holds two NaN keys.
sent : Str, input -> Try({ bytes : List(U8), files : List(FileInternal.File) }, [TooDeep, NanKeys]) where [input.Wire.Sendable]
sent = |name, input| Wire.encode_with_files(name, input, AsGiven)

## Why a request's input is not sent, as the request's `refusal`.
refusal_of : [TooDeep, NanKeys] -> [None, TooDeep, NanKeys]
refusal_of = |why| match why {
	TooDeep => TooDeep
	NanKeys => NanKeys
}

## Use the shared timeout conversion so Ms(ms) stays positive.
timeout_ms_of : [Unlimited, Ms(Engine.Milliseconds)] -> U32
timeout_ms_of = |timeout| match timeout {
	Unlimited => 0
	Ms(ms) => ms.to_u32()
}

## The two request forms expose the same engine request through ask and request.
expect {
	task : Worker.Task(U64, U64, Worker.Never)
	task = Worker.task({ name: "test/ask", run!: |n| Ok(n + 1) })
	preparation : Worker.Preparation(Str, U64, Worker.Never)
	preparation = Worker.preparation({ name: "test/prepare", prepare!: |text| Ok(text.count_utf8_bytes()) })
	prepared = preparation.task({ name: "test/prepare/add", run!: |length, n| Ok(length + n) })
	question = { init: "input", input: 7.U64 }
	{ task: task.ask(7).sent(), prepared: prepared.ask(question).sent() } == { task: task.request(7), prepared: prepared.request(question) }
}

## A preparation finds a kept state by the bytes of its input, so equal
## inputs make equal requests, however their dictionaries were built.
expect {
	preparation : Worker.Preparation(Dict(Str, U8), U64, Worker.Never)
	preparation = Worker.preparation({ name: "test/lookup", prepare!: |counts| Ok(counts.len()) })
	prepared = preparation.task({ name: "test/lookup/add", run!: |length, n| Ok(length + n) })
	one = Dict.from_list([("b", 2.U8), ("a", 1)])
	other = Dict.from_list([("a", 1.U8), ("b", 2)])
	prepared.request({ init: one, input: 7.U64 }) == prepared.request({ init: other, input: 7.U64 })
}

Chain := [Link(Chain), End].{
	parser_for : _
	encoder_for : _
	is_eq : _
}

chain : U64 -> Chain
chain = |levels| {
	var $value = Chain.End
	for _ in (0.U64).until(levels) {
		$value = Chain.Link($value)
	}
	$value
}

## The task writer bounds depth and file attachments and rejects ambiguous NaN keys.
expect {
	deep : Try(Chain, Worker.Never)
	deep = Ok(chain(129))
	files : Try(List(FileInternal.File), Worker.Never)
	files = Ok((0.U64).until(17).fold([], |held, i| held.append(FileInternal.held_file(Box.box(0x1010001 + i)))))
	keys : Try(Dict(F64, U8), Worker.Never)
	keys = Ok(Dict.empty().insert(F64.nan, 1).insert(F64.nan, 2))
	{ at_bound: sent("chain", chain(128)).is_ok(), past_bound: sent("chain", chain(129)).is_err(), deep: answer_of("chain", deep), many: answer_of("files", files), nan: answer_of("keys", keys) } == {
		at_bound: True,
		past_bound: True,
		deep: [0, 0, 0, 0, 2],
		many: [0, 0, 0, 0, 3],
		nan: [0, 0, 0, 0, 4],
	}
}

## A task that cannot fail matches its result without a Failed arm.
expect {
	receive : List(U8), List(FileInternal.File) -> Answer(U64, Worker.Never)
	receive = |bytes, files| received("test/double", bytes, files)
	outcome = Reply({ output: WireCodec.encode(42.U64).append(0), files: [] })
	shown = match answer_from(outcome, receive) {
		Ok(n) => n.to_str()
		Err(Timeout) => "late"
		Err(Refused) => "refused"
		Err(TooDeep) => "too deep"
		Err(NanKeys) => "NaN keys"
		Err(TooManyFiles) => "too many files"
		Err(Lost(_)) => "lost"
	}
	shown == "42"
}

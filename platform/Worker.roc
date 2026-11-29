import engine.Worker as SharedWorker
import Engine exposing [Elem, In, Signal]
import Wire

## The Web platform’s Worker API forwards to the shared engine package.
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
	## goes to the page's console). A crash in a job is `Lost`, never
	## `Failed`: `Failed` is only what `run!` chose to answer.
	Error(error) : SharedWorker.Error(error)

	## The error of a task that cannot fail: a type with no values.
	## `Worker.Task(Str, U64, Worker.Never)` declares a task that always
	## answers `Ok`, and a `match` on its `result` needs no `Failed` arm.
	## (The empty union `[]` says the same, but `Wire` derives no codec for
	## it, so a task's error is never `[]`.)
	Never : SharedWorker.Never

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
	##   answers or its site stops it. `Ms(0)` is a contract error; use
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
	TaskProps(input, output, error) : SharedWorker.TaskProps(input, output, error)

	## A worker task from `input` to `output` that may fail with `error`.
	## Make one with `task`, register it once with `registration`, and use
	## the same value wherever the app asks for a job, so a request can only
	## name a task with the right types.
	Task(input, output, error) : SharedWorker.Task(input, output, error)

	## The task a props record describes:
	## `Worker.task({ name: "example.org/words/count", run!: |text| Ok(count_words(text)) })`.
	## A job runs `run!` on the input it is sent and answers with what it
	## returns. The input, the output and the error must be `Wire.Sendable`;
	## a file in any of them crosses as a handle. Names share the
	## catalogue's namespace with preparations and their tasks.
	task : TaskProps(input, output, error) -> Task(input, output, error)
		where [input.Wire.Sendable, output.Wire.Sendable, error.Wire.Sendable]
	task = SharedWorker.task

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
	resource = SharedWorker.resource

	## Like `resource`, for an input that is sometimes not a question: `Run(i)`
	## asks for a job on `i`, and `Skip` stops any job and clears the answer
	## (an empty search box, a form that is not valid yet).
	resource_when : work, Signal(ctx, [Run(input), Skip]), (Signal(In(ctx, Engine.Remote(output, Error(error))), Engine.Remote(output, Error(error))) -> Elem(In(ctx, Engine.Remote(output, Error(error))))) -> Elem(ctx)
		where [work.request : work, input -> Engine.Request, work.result : work, Engine.Result -> Try(output, Error(error)), input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	resource_when = SharedWorker.resource_when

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
	gather = SharedWorker.gather

	## How a resource that follows a task stands, in one match: no job asked
	## for yet (`Unasked`), a job `Working`, its answer, or why there is
	## none: the task's own error (`Failed`) beside the platform's.
	Status(output, error) : SharedWorker.Status(output, error)

	## A worker resource's value as a [Status], so a view matches one flat union
	## instead of `Failed(Failed(problem))`. While a newer job is `Working`,
	## `remote.answered()` still gives the previous answer.
	status : Engine.Remote(output, Error(error)) -> Status(output, error)
	status = SharedWorker.status

	## What `preparation` is told about a preparation: its `name`, namespaced
	## like a task's, and `prepare!`, which turns its input into the state its
	## tasks read, or fails with `error`, the error its tasks share. It may
	## read the files its input holds, and its answer must be a function of
	## its input alone, as every job's is. The input must be
	## `Wire.Sendable`; the state need not be.
	PreparationProps(init, state, error) : SharedWorker.PreparationProps(init, state, error)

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
	Preparation(init, state, error) : SharedWorker.Preparation(init, state, error)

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
	preparation = SharedWorker.preparation

	## What a preparation's `task` is told about a task: as [TaskProps],
	## with `run!` taking the preparation's state beside the job's own
	## input. A timeout includes the time a worker spends preparing.
	PreparedTaskProps(state, input, output, error) : SharedWorker.PreparedTaskProps(state, input, output, error)

	## What a preparation's task is asked: the preparation's `init` and the
	## task's own `input`, for `request`, `resource` and `resource_when`.
	Question(init, input) : SharedWorker.Question(init, input)

	## A preparation's task's entry for its preparation's `registration`,
	## from the task's `registration()`: the task's name and how it runs on
	## the typed state.
	PreparedTaskEntry(state) : SharedWorker.PreparedTaskEntry(state)

	## A task of a preparation, from a `Question(init, input)` to `output`,
	## failing with the preparation's `error`. Use it as a [Task] is used:
	## `ask` in an effect site, or `Worker.resource` and
	## `Worker.resource_when`.
	PreparedTask(init, state, input, output, error) : SharedWorker.PreparedTask(init, state, input, output, error)

}

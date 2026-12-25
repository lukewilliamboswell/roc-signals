import cli.Env
import cli.Sleep
import cli.Cmd
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout

## Running child processes and reporting progress, for the Roc scripts.
Proc := [].{

	## A program and its arguments, run from `cwd`.
	Job : { program : Str, args : List(Str), cwd : Str }

	show : Job -> Str
	show = |{ program, args, cwd }| "(cd ${cwd} && ${Str.join_with([program].concat(args), " ")})"

	cmd : Job -> Cmd.Command
	cmd = |{ program, args, cwd }| Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)).cwd(Path.utf8(cwd))

	## Run with the terminal inherited; a non-zero exit is an error.
	run! : Job => Try({}, [CommandFailed(Str)])
	run! = |job| {
		Stdout.line!("RUN ${Proc.show(job)}") ?? {}
		output = Proc.cmd(job).inherit_stdio().run!() ? |e| CommandFailed("${Proc.show(job)}: ${Str.inspect(e)}")
		match output.status {
			Exited(0) => Ok({})
			Exited(code) => Err(CommandFailed("${Proc.show(job)} exited with ${code.to_str()}"))
			Signaled(signal) => Err(CommandFailed("${Proc.show(job)} ended by signal ${signal.to_str()}"))
		}
	}

	## Run with the terminal inherited and return the exit code, for a caller
	## that judges the result itself.
	status! : Job => Try(I32, [CommandFailed(Str)])
	status! = |job| {
		Stdout.line!("RUN ${Proc.show(job)}") ?? {}
		output = Proc.cmd(job).inherit_stdio().run!() ? |e| CommandFailed("${Proc.show(job)}: ${Str.inspect(e)}")
		match output.status {
			Exited(code) => Ok(code)
			Signaled(signal) => Err(CommandFailed("${Proc.show(job)} ended by signal ${signal.to_str()}"))
		}
	}

	## Run and return the exit code and captured stdout, with stderr passed
	## through, for a caller that judges the result itself.
	output! : Job => Try({ code : I32, stdout : List(U8) }, [CommandFailed(Str)])
	output! = |job| {
		output = Proc.cmd(job).stderr(Inherit).output_limit(MaxBytes(256 * 1024 * 1024)).run!() ? |e| CommandFailed("${Proc.show(job)}: ${Str.inspect(e)}")
		match output.status {
			Exited(code) => Ok({ code, stdout: output.stdout_bytes })
			Signaled(signal) => Err(CommandFailed(Proc.signaled(job, signal, output.stdout_bytes)))
		}
	}

	## What to say of a program that a signal ended: with the last 4 KB of what it
	## printed until then, which shows how far it came.
	signaled : Job, I32, List(U8) -> Str
	signaled = |job, signal, printed| {
		said = Str.from_utf8_lossy(printed.take_last(4096)).trim_end()
		until = if (said.is_empty()) "It had printed nothing." else "It had printed:\n${said}"
		"${Proc.show(job)} ended by signal ${signal.to_str()}. ${until}"
	}

	## Run and return the exit code and stdout and stderr together, in order.
	merged! : Job => Try({ code : I32, stdout : List(U8) }, [CommandFailed(Str)])
	merged! = |job| {
		output = Proc.cmd(job).stderr(MergeWithStdout).output_limit(MaxBytes(256 * 1024 * 1024)).run!() ? |e| CommandFailed("${Proc.show(job)}: ${Str.inspect(e)}")
		match output.status {
			Exited(code) => Ok({ code, stdout: output.stdout_bytes })
			Signaled(signal) => Err(CommandFailed(Proc.signaled(job, signal, output.stdout_bytes)))
		}
	}

	## Run at most limit children, replacing a finished child immediately.
	## Captured output is printed whole in input order; results retain that
	## order too. Finished output may wait for an earlier job, but a vacant
	## process slot never waits for the rest of a batch. Child handles stay
	## owned until polling reports completion; an observation error fails the
	## batch and normal handle cleanup reaps its remaining children.
	parallel! : List(Job), U64 => Try(List({ code : I32, output : Str }), [CommandFailed(Str)])
	parallel! = |jobs, limit| Proc.parallel_with!(jobs, limit, Whole)

	## `parallel!`, choosing what is printed for each finished job, in input
	## order: `Whole` prints its command and its captured output, as
	## `parallel!` does; `Line` prints one line, its command and exit code,
	## for a batch whose caller judges each output and reports the ones that
	## matter (a batch of fixtures that must fail to compile, whose expected
	## diagnostics would bury the log). The results hold every output either
	## way.
	parallel_with! : List(Job), U64, [Whole, Line] => Try(List({ code : I32, output : Str }), [CommandFailed(Str)])
	parallel_with! = |jobs, limit, report| {
		capacity = if limit == 0 {
			1
		} else {
			limit
		}
		var $next = 0.U64
		var $complete = 0.U64
		var $reported = 0.U64
		var $running = []
		var $finished = List.repeat(None, jobs.len())
		while $complete < jobs.len() {
			while $running.len() < capacity and $next < jobs.len() {
				job = jobs.get($next) ?? crash "internal: parallel job index"
				child = Proc.cmd(job).stdout(Capture).stderr(MergeWithStdout).spawn!() ? |error| CommandFailed("${Proc.show(job)}: ${Str.inspect(error)}")
				$running = $running.append({ job, index: $next, child })
				$next = $next + 1
			}
			var $waiting = []
			for running in $running {
				match running.child.poll!() ? |error| CommandFailed("${Proc.show(running.job)}: ${Str.inspect(error)}") {
					Running => {
						$waiting = $waiting.append(running)
					}
					Finished(output) => {
						code = match output.status {
							Exited(value) => value
							Signaled(_) => -1
						}
						value = { code, output: Str.from_utf8_lossy(output.stdout_bytes), bytes: output.stdout_bytes }
						$finished = $finished.set(running.index, Some(value)) ?? crash "internal: parallel result index"
						$complete = $complete + 1
					}
				}
			}
			$running = $waiting
			var $blocked = False
			while $reported < jobs.len() and !$blocked {
				match $finished.get($reported) ?? crash "internal: parallel report index" {
					None => {
						$blocked = True
					}
					Some(result) => {
						job = jobs.get($reported) ?? crash "internal: parallel reported job"
						match report {
							Whole => {
								Stdout.line!("RUN ${Proc.show(job)}") ?? {}
								Stdout.write_bytes!(result.bytes) ?? {}
							}
							Line => {
								Stdout.line!("RAN ${Proc.show(job)}: exit ${result.code.to_str()}") ?? {}
							}
						}
						$finished = $finished.set($reported, Some({ ..result, bytes: [] })) ?? crash "internal: parallel reported result"
						$reported = $reported + 1
					}
				}
			}
			if $complete < jobs.len() and ($running.len() == capacity or $next == jobs.len()) {
				Sleep.millis!(10) ? |_| CommandFailed("parallel job polling was interrupted")
			}
		}
		Ok(
			$finished.map(
				|item| match item {
					Some(result) => { code: result.code, output: result.output }
					None => crash "internal: parallel result missing after completion"
				},
			),
		)
	}

	## How much memory one compiler process of a batch is given, by what it
	## compiles. `App` is `roc check`, `roc test` or `roc build` (at any
	## `--opt`) of an app, a docs sample or a fixture that imports the
	## platform: 4 GiB, from peaks measured on nightly-2026-11-14-a87808d
	## (macOS arm64, `/usr/bin/time -l`): 3.1 GB for a development native
	## runner of tests/apps/tasks, 3.5 GB for a development Wasm build of
	## tests/apps/files, 3.3 GB for a `--opt=size` Wasm build of the Kanban
	## board, 1.0 GB for `roc test` of the Kanban board. `FuzzTarget` is a
	## fuzz target's build or `roc test`, whose optimized builds of the whole
	## engine package were observed far above that: 16 GiB.
	Footprint : [App, FuzzTarget]

	## The bytes `footprint` reserves per compiler process.
	reserve : Footprint -> U64
	reserve = |footprint| match footprint {
		App => 4294967296
		FuzzTarget => 17179869184
	}

	## Limit compiler processes by CPU and memory capacity, reserving
	## `Proc.reserve(footprint)` per process. This is scheduling headroom,
	## not a compiler memory guarantee. ROC_SIGNALS_BUILD_JOBS explicitly
	## overrides the memory choice, still capped by available CPUs. Runtime
	## replays use cpus! instead.
	compiler_jobs! : Footprint => Try(U64, _)
	compiler_jobs! = |footprint| {
		probe = Proc.capture!({ program: "node", args: ["-p", "const os = require('node:os'); const bound = process.constrainedMemory(); [os.availableParallelism(), Math.min(os.totalmem(), bound || Infinity)].join(' ')"], cwd: "." })?
		(cpus, memory) = match Str.from_utf8_lossy(probe).trim().split_on(" ") {
			[cores, bytes] => (
				U64.from_str(cores).map_err(|_| CapacityProbeFailed)?,
				U64.from_str(bytes).map_err(|_| CapacityProbeFailed)?,
			)
			_ => return Err(CapacityProbeFailed)
		}
		if cpus == 0 or memory == 0 {
			return Err(CapacityProbeFailed)
		}
		requested = match Env.var_str!("ROC_SIGNALS_BUILD_JOBS") {
			Err(VarNotFound(_)) => Proc.memory_jobs(memory, footprint)
			Err(_) => return Err(InvalidBuildJobs)
			Ok(text) => {
				if text.is_empty() or !text.to_utf8().all(|byte| byte >= '0' and byte <= '9') {
					return Err(InvalidBuildJobs)
				}
				value = U64.from_str(text).map_err(|_| InvalidBuildJobs)?
				if value == 0 {
					return Err(InvalidBuildJobs)
				}
				value
			}
		}
		Ok(requested.min(cpus))
	}

	## How many compiler processes of `footprint` fit in `memory` bytes: at
	## least one, so a small machine still runs the batch, one at a time.
	memory_jobs : U64, Footprint -> U64
	memory_jobs = |memory, footprint| (memory // Proc.reserve(footprint)).max(1)

	## How many jobs to run at once: the machine's online CPUs.
	cpus! : () => U64
	cpus! = || {
		out = Proc.cmd({ program: "getconf", args: ["_NPROCESSORS_ONLN"], cwd: "." }).run!() ?? crash "getconf"
		U64.from_str(Str.from_utf8_lossy(out.stdout_bytes).trim()) ?? 1
	}

	## Run and return stdout; a non-zero exit is an error.
	capture! : Job => Try(List(U8), [CommandFailed(Str)])
	capture! = |job| {
		{ code, stdout } = Proc.output!(job)?
		if (code == 0) Ok(stdout) else Err(CommandFailed("${Proc.show(job)} exited with ${code.to_str()}"))
	}

	note! : Str => {}
	note! = |line| Stdout.line!(line) ?? {}

	warn! : Str => {}
	warn! = |line| Stderr.line!(line) ?? {}
}

## A GitHub-hosted 16 GB runner, whose kernel reports about 15.6 GiB, runs
## three app compilers at once and one fuzz target's; a machine with less
## memory than one reservation still runs one.
expect (Proc.memory_jobs(16_757_000_000, App), Proc.memory_jobs(16_757_000_000, FuzzTarget), Proc.memory_jobs(2_000_000_000, App)) == (3, 1, 1)

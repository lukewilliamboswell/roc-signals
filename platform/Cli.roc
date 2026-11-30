## Host services for the native spec runner (`roc build --target=x64musl`,
## `arm64mac`, `x64mac` or `x64win` of an app): it reads `.scm` files and
## reports one JSON line per spec.
##
## They are served by the native host, `host/spec.zig`, alike on every
## system (its system services are `host/os_posix.zig` and
## `host/os_windows.zig`). The browser module
## never calls them, and the Wasm link must drop them. Official upstream
## artifact `release-fast-e17a7826` retains these dead imports in development
## Wasm (https://github.com/roc-lang/roc/issues/13195); workers correctly
## refuse that module. Keep the closed worker vocabulary intact while the
## compiler defect is unresolved. A failed read or write ends
## the process with a message: a runner that cannot read its input or report
## its result has nothing correct left to do.
Cli := [].{

	## The bytes of the file at `path`. A file that cannot be read ends the
	## process with exit code 2 and a message naming the path.
	read_file! : Str => List(U8)

	## Whether `path` names a readable regular file.
	file_exists! : Str => Bool

	## Write text to standard output, unbuffered.
	stdout! : Str => {}

	## Write text to standard error, unbuffered.
	stderr! : Str => {}

	## Monotonic time in nanoseconds, for the `duration_ns` of a result.
	now_ns! : () => U64

	## How many of Roc's allocations are live in this process: the soak's
	## leak check around each replayed round trip (`--soak`).
	live_allocations! : () => U64

	## How many bytes the live allocations asked for.
	live_bytes! : () => U64

	## Suppress only native settle-oracle reader evaluations; restoring False
	## leaves ordinary evaluations and child task output unchanged.
	mute_dbg! : Bool => {}

	## Run one worker job in a child process, as a browser runs it in a Web
	## Worker (design.md, "Workers"): a fresh process of the runner's own
	## executable, which reads the job and writes its answer through pipes,
	## on every system. The child mints a handle for each file
	## of `prepare_files` and runs the preparation `prepare` (`prep:str
	## init:rest`) on them when it is not empty, then mints a handle for each
	## file of `files` and runs the job `payload` (`name:str input:rest`):
	## on the prepared state, or as a task of its own when there is none.
	## Each file is the whole file the request names, and the child performs
	## the job's hosted effects against those bytes and builders of its own,
	## which may append at most `max_output` bytes. A builder the preparation
	## opened is closed when it returns, as in the browser.
	##
	## The result is the runner's own record of the answer: tag 10, `n:u32
	## (size:u64 name:str type:str)*`, the output's length (`u64`) and bytes,
	## then each answer file's bytes in order; or tag 11 and the fault class
	## when the job's instance faulted; or empty when the job did not finish
	## within the runner's bound (30 s). The child's crash ends only the
	## child.
	work! : List(U8), List(List(U8)), List(U8), List(List(U8)), U64 => List(U8)

	## Mint up to `n` file handles in the host's handle heap, as the page's
	## host does for an event's files: fewer when the heap is nearly full.
	## Each is a `Box(U64)` whose last release the host observes.
	mint_files! : U64 => List(Box(U64))

	## How many file handles are live in the host's heap, after letting go of
	## those Roc has released since the last call.
	live_files! : () => U64

	## Mint up to the requested number of save-target handles. The runner
	## associates each returned token with its model entry before delivery.
	mint_targets! : U64 => List(Box(U64))

	## Count target handles still owned by Roc, excluding retired slots.
	live_targets! : () => U64

	## Reclaim retired slots after interpreting the batch and applying effects.
	## The runner removes its model entries for the returned tokens.
	released_targets! : () => List(U64)

	## Reclaim retired file handle slots after applying each batch.
	released_files! : () => List(U64)

	## The SHA-256 digest of `bytes` (32 bytes), as the browser's WebCrypto
	## computes it for a file's digest, so a spec gets the same digest in
	## both runners.
	sha256! : List(U8) => List(U8)

	## Perform one native crypto primitive for the spec runner. `request` is the
	## checked FX-kind-21 operand record. Key material remains in the host's
	## typed heaps; `held` is the private pending request's zero-or-one handle.
	## The deterministic spec stream starts at `random_offset` and the answer
	## reports how many bytes it consumed. Returned handles and payload have
	## one reference owned by Roc, including a key discarded by its reaction.
	crypto! : List(U8), U64, List(Box(U64)), U64, U32 => { keys : List(Box(U64)), payload : List(U8), random_used : U64 }

	## Capture the browser request's key at batch application, before draining
	## page-key releases. This mints a private hold, never a second page key.
	## An empty list means the bounded native pending heap refused the hold.
	hold_key! : U64 => List(Box(U64))

	## Drain retired page keys and pending holds, erasing their native material,
	## then count page-key handles only, as the browser's key gauge does.
	live_keys! : () => U64
}

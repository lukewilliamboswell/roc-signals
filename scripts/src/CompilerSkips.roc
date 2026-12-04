## Every spec a compiler defect keeps from meaning what it says, each keyed to
## the exact compiler versions it was verified to fail on (contributing.md,
## "Compilers"). The suite prints a `SKIP` line for each one it applies and
## counts it as skipped, never as passed. On any other compiler the spec runs
## as usual, so the next nightly retries it and the skip lapses by itself
## when the fix lands; remove the entry then, with its note in design.md's
## compiler limitations. Do not add a compiler version that was not verified.
CompilerSkips := [].{

	## One skipped spec: the app (`example`, as the suite names apps) and the spec id, which runner and which build
	## skip it (only Chrome on the development Wasm build so far), the package
	## compilers (`roc version`) it fails on, the upstream issue and why.
	Skip : { example : Str, spec : Str, runner : [Browser], build : [Development], compilers : List(Str), issue : Str, link : Str, reason : Str }

	## The skips. Empty while no compiler the repository uses keeps a spec
	## from passing.
	skips : List(Skip)
	skips = []
}

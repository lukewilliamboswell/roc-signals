# This generic lookup adapter stays inside the script package root. The
# complete policy is the shared TSV also read by cli/ and the Node driver.
import "../../cli/compiler-profiles.tsv" as profile_data : Str

## Internal build compatibility, not engine semantics. Each row names an
## exact compiler, target, requested option, effective option and issue. Keeping
## the entire match in one data file lets the Node CI driver use the same
## rule. Remove a row once no compiler the repository builds with (the
## scripts' pinned `roc-stable` and CI's latest nightly) is affected;
## unknown compilers always retry the requested build.
CompilerProfile :: [].{

	## The actual optimisation mode. Native and shipping requests are unchanged
	## unless a row explicitly names them. Native-fuzz and native-walk are
	## tooling purposes, so their rows cannot affect an ordinary native
	## application build.
	effective : { compiler : Str, target : Str, requested : Str } -> Str
	effective = |given| effective_in(rows, given)

	## The flags and notice for the app build cache on this exact compiler.
	build_cache : Str -> { flags : List(Str), notice : Str }
	build_cache = |compiler| build_cache_in(rows, compiler)

	## Lowering flags for an affected app on this exact compiler: an
	## `app-lowering` row applies to every build of the app, a
	## `native-lowering` row to its native builds, and a
	## `wasm-dev-lowering` row only to its development Wasm build.
	app_lowering : Str, Str, { target : Str, opt : Str } -> List(Str)
	app_lowering = |compiler, main, profile| app_lowering_in(rows, compiler, main, profile)

	## Name the unavailable profile and the actual one before compiling. This
	## skips a compiler profile, never a story, assertion or worker operation.
	notice : { compiler : Str, target : Str, requested : Str } -> Str
	notice = |given| notice_in(rows, given)
}

Row : { compiler : Str, target : Str, requested : Str, effective : Str, issue : Str }

rows : List(Row)
rows = read_rows(profile_data) ?? crash "CompilerProfile: invalid or duplicate compatibility row"

## The lookups take their table, so the expects below check the rules on a
## fixed table whatever rows the checked-in one holds.
effective_in : List(Row), { compiler : Str, target : Str, requested : Str } -> Str
effective_in = |table, given|
	match table.find_first(|row| row.compiler == given.compiler and row.target == given.target and row.requested == given.requested) {
		Ok(row) => row.effective
		Err(_) => given.requested
	}

build_cache_in : List(Row), Str -> { flags : List(Str), notice : Str }
build_cache_in = |table, compiler| match table.find_first(|row| row.compiler == compiler and row.target == "app-build" and row.requested == "cache") {
	Ok(row) => { flags: [row.effective], notice: "SKIP cached app builds on ${compiler}: ${row.issue}; using ${row.effective}." }
	Err(_) => { flags: [], notice: "" }
}

app_lowering_in : List(Row), Str, Str, { target : Str, opt : Str } -> List(Str)
app_lowering_in = |table, compiler, main, profile| {
	is_native = profile.target != "wasm32"
	wasm_dev = profile.target == "wasm32" and profile.opt == "dev"
	match table.find_first(|row| row.compiler == compiler and row.requested == main and (row.target == "app-lowering" or (is_native and row.target == "native-lowering") or (wasm_dev and row.target == "wasm-dev-lowering"))) {
		Ok(row) => [row.effective]
		Err(_) => []
	}
}

notice_in : List(Row), { compiler : Str, target : Str, requested : Str } -> Str
notice_in = |table, given|
	match table.find_first(|row| row.compiler == given.compiler and row.target == given.target and row.requested == given.requested) {
		Ok(row) if row.effective != given.requested => "SKIP ${given.target} --opt=${given.requested} on ${given.compiler}: ${row.issue}; using --opt=${row.effective}, with every behavior check retained."
		_ => ""
	}

## The table is checked-in build input. Refuse malformed or ambiguous rules;
## an empty table is valid when the final workaround has been removed.
read_rows : Str -> Try(List(Row), [InvalidProfileTable])
read_rows = |text| {
	var $rows = []
	for line in text.trim().split_on("\n").drop_if(Str.is_empty) {
		row = match line.split_on("\t") {
			[compiler, target, requested, effective, issue] if !compiler.is_empty() and !target.is_empty() and !requested.is_empty() and !effective.is_empty() and !issue.is_empty() => { compiler, target, requested, effective, issue }
			_ => return Err(InvalidProfileTable)
		}
		if $rows.any(|other| other.compiler == row.compiler and other.target == row.target and other.requested == row.requested) {
			return Err(InvalidProfileTable)
		}
		$rows = $rows.append(row)
	}
	Ok($rows)
}

## One row of each kind, on a compiler no table names, for the expects.
fixture : List(Row)
fixture = read_rows(
	Str.join_with(
		[
			"nightly-old\twasm32\tdev\tsize\tissue-wasm",
			"nightly-old\tnative-fuzz\tspeed\tsize\tissue-fuzz",
			"nightly-old\tnative-walk\tspeed\tsize\tissue-walk",
			"nightly-old\tapp-build\tcache\t--no-cache\tissue-cache",
			"nightly-old\tapp-lowering\texamples/log-explorer/main.roc\t--specialize=yes\tissue-lowering",
			"nightly-old\tnative-lowering\ttests/apps/native-only/main.roc\t--specialize=yes\tissue-native",
			"nightly-old\twasm-dev-lowering\ttests/apps/workers/main.roc\t--specialize=yes\tissue-stack",
		],
		"\n",
	),
) ?? []

## The checked-in table parses, and each row names a purpose a lookup reads.
expect {
	purposes = ["wasm32", "native-fuzz", "native-walk", "app-build", "app-lowering", "native-lowering", "wasm-dev-lowering"]
	read_rows(profile_data).is_ok() and rows.all(|row| purposes.contains(row.target))
}

## Only the reproduced compiler and requested target/profile select size.
expect {
	given = { compiler: "nightly-old", target: "wasm32", requested: "dev" }
	[
		effective_in(fixture, given),
		effective_in(fixture, { ..given, compiler: "nightly-next" }),
		effective_in(fixture, { ..given, target: "arm64mac" }),
		effective_in(fixture, { ..given, requested: "size" }),
		effective_in(fixture, { ..given, requested: "speed" }),
	] == ["size", "dev", "dev", "size", "speed"]
}

## Notices distinguish substituted profiles from requested builds that ran.
expect {
	given = { compiler: "nightly-old", target: "wasm32", requested: "dev" }
	notice_in(fixture, given) == "SKIP wasm32 --opt=dev on nightly-old: issue-wasm; using --opt=size, with every behavior check retained."
		and notice_in(fixture, { ..given, compiler: "nightly-next" }) == ""
}

## Broken table rows never silently disable a workaround; removing all rows
## restores requested builds without needing a special placeholder entry.
expect {
	bad = ["a\tb\tc\td", "a\tb\tc\td\t", "a\tb\tc\t\tissue", "a\tb\tc\td\tissue\na\tb\tc\te\tissue"]
	bad.all(|text| read_rows(text).is_err()) and read_rows("") == Ok([])
}

## The fuzz and walk fallbacks apply only to the exact compiler and tooling
## purpose: an ordinary native build at speed on that compiler is unchanged.
expect {
	["native-fuzz", "native-walk"].all(
		|purpose| {
			given = { compiler: "nightly-old", target: purpose, requested: "speed" }
			effective_in(fixture, given) == "size" and
				effective_in(fixture, { ..given, compiler: "nightly-next" }) == "speed" and
					["arm64mac", "x64musl", "x64mac", "x64win"].all(|target| effective_in(fixture, { ..given, target }) == "speed")
		},
	)
}

## The build cache flag is the exact compiler's alone.
expect build_cache_in(fixture, "nightly-old") == { flags: ["--no-cache"], notice: "SKIP cached app builds on nightly-old: issue-cache; using --no-cache." }
	and build_cache_in(fixture, "nightly-next") == { flags: [], notice: "" }

## An app-lowering row reaches every build of its app; a native-lowering row
## reaches only native builds; a development-Wasm row keeps the app's native
## and shipping build flags.
expect {
	log = "examples/log-explorer/main.roc"
	native_only = "tests/apps/native-only/main.roc"
	workers = "tests/apps/workers/main.roc"
	[
		app_lowering_in(fixture, "nightly-old", log, { target: "wasm32", opt: "size" }),
		app_lowering_in(fixture, "nightly-old", log, { target: "arm64mac", opt: "dev" }),
		app_lowering_in(fixture, "nightly-old", native_only, { target: "wasm32", opt: "size" }),
		app_lowering_in(fixture, "nightly-old", native_only, { target: "arm64mac", opt: "dev" }),
		app_lowering_in(fixture, "nightly-old", "examples/counter/main.roc", { target: "wasm32", opt: "dev" }),
		app_lowering_in(fixture, "nightly-old", workers, { target: "wasm32", opt: "dev" }),
		app_lowering_in(fixture, "nightly-old", workers, { target: "wasm32", opt: "size" }),
		app_lowering_in(fixture, "nightly-old", workers, { target: "arm64mac", opt: "dev" }),
		app_lowering_in(fixture, "nightly-next", workers, { target: "wasm32", opt: "dev" }),
	] == [["--specialize=yes"], ["--specialize=yes"], [], ["--specialize=yes"], [], ["--specialize=yes"], [], [], []]
}

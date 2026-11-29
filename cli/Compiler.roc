import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stdout
import Bundle
import CompilerProfile
import Text

## Running the Roc compiler on the app: every build the tool makes goes
## through here, so each one names the same entry point, reports failures the
## same way, and knows which compiler the release was tested with.
Compiler :: [].{

	## A build of the app's `main.roc`, from the app's directory: for which
	## target, at which optimisation level, into which file.
	Build : { target : Str, opt : Str, output : Str }

	## The compiler's version, from `roc version` (for example
	## `nightly-2026-11-10-f7d1f19`). Fails with `RocMissing` when no `roc`
	## is on the PATH, which is the first thing every command that builds
	## checks.
	version! : () => Try(Str, [RocMissing])
	version! = || {
		output = Cmd.new("roc").args(["version"]).run!() ? |_| RocMissing
		Ok(Compiler.version_of(Str.from_utf8_lossy(output.stdout_bytes)))
	}

	## The version word of `roc version`'s output.
	version_of : Str -> Str
	version_of = |text| {
		# TODO https://github.com/roc-lang/roc/issues/13221: extracting a
		# split_on element corrupts interior text in x64mac dev builds.
		trimmed = text.trim()
		match trimmed.split_last(" ") {
			Ok({ after, .. }) => after
			Err(_) => trimmed
		}
	}

	## A sentence to add to a failed build's report when the compiler is not
	## the one the release was tested with, since a compiler change can
	## break an app that has no error of its own. Empty when they agree.
	mismatch_note : Str -> Str
	mismatch_note = |version|
		if version == Bundle.nightly {
			""
		} else {
			"This release of roc-signals (${Bundle.version}) was built and tested with Roc ${Bundle.nightly}, and `roc version` says ${version}. If the errors are not in your code, install ${Bundle.nightly} from https://github.com/roc-lang/nightlies/releases and put it first on your PATH."
		}

	## The command for a build. `ROC_SIGNALS_PLATFORM`, when set, names a
	## platform `main.roc` to use in place of the release's bundle: it is
	## how roc-signals' own tests run the tool against a working tree.
	command! : Build => Try(Cmd.Command, _)
	command! = |{ target, opt, output }| {
		compiler = Compiler.version!()?
		profile = { compiler, target, requested: opt }
		actual = CompilerProfile.effective(profile)
		cache = CompilerProfile.build_cache(compiler)
		if !cache.notice.is_empty() {
			Stdout.line!(cache.notice)?
		}
		notice = CompilerProfile.notice(profile)
		if !notice.is_empty() {
			Stdout.line!(notice)?
		}
		replace = match Env.var_str!("ROC_SIGNALS_PLATFORM") {
			Ok(path) if !path.is_empty() => ["--replace-dep", Bundle.platform_url, path]
			_ => []
		}
		args = ["build", "--target=${target}", "--opt=${actual}"].concat(cache.flags).concat(replace).concat(["main.roc", "--output=${output}"])
		Ok(Cmd.new("roc").args(args.map(OsStr.from_str)).stdout(Capture).stderr(MergeWithStdout))
	}

	## Build and wait. Answers `Built(report)` when the compiler finished
	## without errors (warnings are allowed), with what it printed, or
	## `Failed(report)`. The output file is written only on success: the
	## compiler writes its output even when the app has errors, so the build
	## goes to a side file that replaces `output` only when it succeeds.
	build! : Build => Try([Built(Str), Failed(Str)], _)
	build! = |build| {
		side = Compiler.side_of(build.output)
		command = Compiler.command!({ ..build, output: side })?
		result = command.run!() ? |_| RocMissing
		Compiler.finish!(build.output, result.status, result.stdout_bytes)
	}

	## Judge a finished build: on success move the side file over `output`.
	finish! : Str, Cmd.ExitStatus, List(U8) => Try([Built(Str), Failed(Str)], [BuildIoFailed(Str)])
	finish! = |output, status, bytes| {
		report = Compiler.tidy(Str.from_utf8_lossy(bytes))
		match Compiler.verdict(status) {
			Succeeded => {
				Path.rename!(Path.utf8(Compiler.side_of(output)), Path.utf8(output)) ? |_| BuildIoFailed(output)
				Ok(Built(report))
			}
			Failed => Ok(Failed(report))
		}
	}

	## The compiler's report without its closing "while successfully
	## building" and the path of the side file, which would read as a
	## success and name a file the author never sees.
	tidy : Str -> Str
	tidy = |report|
		match report.split_on(" while successfully building:") {
			[before, _, ..] => "${before}."
			_ => report
		}

	## The report an author should see after a successful build. Suppress the
	## compiler's explicit clean summary; keep every other report visible so
	## warnings and changes to the compiler's report format cannot disappear.
	report_on_success : Str -> Str
	report_on_success = |report| if (report.contains("0 errors and 0 warnings")) "" else report.trim()

	## The side file a build writes before it replaces `output`: `.next`
	## before the extension, so a Windows program keeps its `.exe`.
	side_of : Str -> Str
	side_of = |output| {
		# TODO https://github.com/roc-lang/roc/issues/13221: preserve path
		# components without extracting interior strings from split_on's list.
		{ prefix, name } = match output.split_last("/") {
			Ok({ before, after }) => { prefix: "${before}/", name: after }
			Err(_) => { prefix: "", name: output }
		}
		side_name = match name.split_first(".") {
			Ok({ before, after }) => "${before}.next.${after}"
			Err(_) => "${name}.next"
		}
		"${prefix}${side_name}"
	}

	## The compiler exits 0 for a clean build, 2 when there are only
	## warnings, and 1 when there are errors.
	verdict : Cmd.ExitStatus -> [Succeeded, Failed]
	verdict = |status|
		match status {
			Exited(0) => Succeeded
			Exited(2) => Succeeded
			_ => Failed
		}

	## The compiler's report as plain text: its colour codes removed, for the
	## page's overlay.
	plain : Str -> Str
	plain = |report| {
		var $out = []
		var $state = Text
		for byte in report.to_utf8() {
			(next, kept) = match $state {
				Text => if (byte == 27) (Escape, Dropped) else (Text, Kept)
				Escape => if (byte == '[') (Sequence, Dropped) else (Text, Dropped)
				Sequence => if (byte >= 64 and byte <= 126) (Text, Dropped) else (Sequence, Dropped)
			}
			$state = next
			if kept == Kept {
				$out = $out.append(byte)
			}
		}
		Str.from_utf8_lossy($out)
	}

	## The platform `main.roc` names, read from its header: a URL or a path.
	platform_of : Str -> Try(Str, [NoPlatform])
	platform_of = |source|
		match source.split_on("platform \"") {
			# TODO https://github.com/roc-lang/roc/issues/13221: a sliced long
			# release URL otherwise includes the closing quote on x64mac dev.
			[_, rest, ..] => Text.split(rest, '"').first().map_err(|_| NoPlatform)
			_ => Err(NoPlatform)
		}
}

## The version is the last word of `roc version`.
expect Compiler.version_of("Roc compiler version nightly-2026-11-10-f7d1f19\n") == "nightly-2026-11-10-f7d1f19"

## Warnings alone are a successful build; errors and signals are not.
expect [Compiler.verdict(Exited(0)), Compiler.verdict(Exited(2)), Compiler.verdict(Exited(1)), Compiler.verdict(Signaled(9))] == [Succeeded, Succeeded, Failed, Failed]

## A side file keeps its extension, and a program without one gets none.
expect ["a/app.wasm", ".signals/test/runner", ".signals/test/runner.exe"].map(Compiler.side_of) == ["a/app.next.wasm", ".signals/test/runner.next", ".signals/test/runner.next.exe"]

## The report's closing line keeps its count and drops the side file.
expect Compiler.tidy("x\n1 error and 0 warnings found in 9ms while successfully building:\n\n    a.wasm.next\n") == "x\n1 error and 0 warnings found in 9ms."

## Colour codes are removed from a report.
expect Compiler.plain("\u(1b)[31mError\u(1b)[0m: [x]") == "Error: [x]"

## The header's platform is found.
expect Compiler.platform_of("app [main] { pf: platform \"https://x/y.tar.zst\" }\n") == Ok("https://x/y.tar.zst")

## A module with no platform says so.
expect Compiler.platform_of("Counter := [].{}") == Err(NoPlatform)

## Successful reports suppress only the compiler's explicit clean marker.
expect [
	"0 errors and 0 warnings found in 1ms.",
	"\n  warning: dbg in optimized build\n",
	"new compiler report format",
	"  ",
].map(Compiler.report_on_success) == ["", "warning: dbg in optimized build", "new compiler report format", ""]

## Compiler version output preserves long words, whitespace and a bare version.
expect ["  Roc compiler version nightly-2026-11-18-a520eed\n", "nightly-2026-11-18-a520eed", "Roc  compiler  version  nightly-2026-11-18-a520eed", "  ", ""].map(Compiler.version_of) == ["nightly-2026-11-18-a520eed", "nightly-2026-11-18-a520eed", "nightly-2026-11-18-a520eed", "", ""]

## Side paths preserve long and Unicode components and the first extension boundary.
expect ["a/long-basename-abcdefghijklmnopqrstuvwxyz-123456789.wasm", "a/éñ.wasm", "/a//runner.debug.exe", "", "/", ".hidden"].map(Compiler.side_of) == ["a/long-basename-abcdefghijklmnopqrstuvwxyz-123456789.next.wasm", "a/éñ.next.wasm", "/a//runner.next.debug.exe", ".next", "/.next", ".next.hidden"]

## Released platform URLs exclude the quote that ends their header field.
expect {
	url = "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.7.0-rc1/long-released-platform-bundle-name-123456789.tar.zst"
	Compiler.platform_of("app [main] { pf: platform \"${url}\" }\n\nimport Counter\n\nmain = Counter.program\n") == Ok(url)
}

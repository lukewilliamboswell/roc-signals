import cli.Path
import CompilerProfile
import PlatformTest
import Proc
import SpecSuite
import ToolRelease
import Targets

## What a release publishes, built the same way for a dry run (in `check`)
## and for the release workflow:
##
## - the platform bundle, `<hash>.tar.zst`: one platform for both targets,
##   `platform/main.roc` pinned to the same release's engine URL, the Web
##   adapters, the Wasm host, the native
##   spec runner's link inputs for every system it builds for (Linux
##   x86-64, macOS on Apple silicon and Intel, Windows x86-64),
##   `runtime.mjs`, its fact readers `environment.mjs`, startup binder
##   `startup.mjs`, `file-service.mjs`, `handoffs.mjs` and `worker.mjs`;
## - the pure engine package, `engine-<hash>.tar.zst`, for other platforms;
## - The runtime's JavaScript modules on their own, for pages that load an app
##   (the runtime loads the worker script from beside itself);
## - the `signals.roc` tool: its package, `signals-<hash>.tar.zst` (`cli/`
##   with the runtime files, the scaffold and a generated `Bundle.roc`
##   naming this release), and `signals.roc`, the small app an app's author
##   downloads to run it;
## - the examples archive, `roc-signals-examples-<version>.zip`, which the
##   shared nightly-compatibility runner builds with the latest Roc nightly:
##   each example's `main.roc` naming the bundle's release URL, with its
##   modules, its specs and its own files beside them (the JavaScript its
##   author wrote, a page that mounts it, data it downloads), the JavaScript
##   several examples share in `examples/shared/`, a `spec.json`
##   and the `runtime/check.mjs` helper that mounts each app;
## - `release-notes.md`, the draft release's body.
Release := [].{
	repo_url = "https://github.com/lukewilliamboswell/roc-signals"

	## The versioned engine URL shared by the Web root and downstream platforms.
	engine_asset_url : Str, Str -> Str
	engine_asset_url = |version, archive| "${Release.repo_url}/releases/download/${version}/${archive}"

	## The platform files a bundle carries, relative to `platform/`.
	bundle_files : List(Str)
	bundle_files = ["main.roc", "Base64.roc", "Engine.roc", "Layout.roc", "Port.roc", "PortJson.roc", "PortJsonBody.roc", "PortRegistry.roc", "PortWire.roc", "Url.roc", "Web.roc", "Wire.roc", "Worker.roc", "WorkerRuntime.roc", "MarkupLiteral.roc", "Clipboard.roc", "WebCrypto.roc", "WebServiceWire.roc", "ProgramCore.roc", "WebBoot.roc", "WebEnvironment.roc", "WebEffects.roc", "Html.roc", "Svg.roc", "Order.roc", "Protocol.roc", "ProtocolFacts.roc", "Effects.roc", "Files.roc", "FileType.roc", "FileCapabilities.roc", "FileInternal.roc", "FileWire.roc", "Handoff.roc", "Hosted.roc", "Cli.roc", "SpecRunner.roc", "SpecFiles.roc", "PicturePage.roc", "Scm.roc", "Dom.roc", "JsonOut.roc", "host/crypto.zig", "host/crypto_result.zig", "host/crypto_abi.zig", "targets/wasm32/host.wasm"].concat(SpecSuite.web_source_assets).concat(PlatformTest.spec_inputs).concat(SpecSuite.runtime_files)

	## The production package's pure source closure, relative to engine/.
	engine_files : List(Str)
	engine_files = ["Core", "Engine", "EngineHost", "EngineMarkup", "EntryRoutes", "FxCore", "Gestures", "HandlerCore", "IdIndex", "Layout", "MarkupAdvice", "OrderedTableCore", "OrderedView", "PosSeq", "PostStack", "Readers", "Reconcile", "SelectionCore", "Seq", "SerialSet", "Services", "Sig", "SignalCore", "Spelling", "TableCore", "Text", "Url", "View", "Web", "Wire", "WireCodec"].map(|name| "${name}.roc")

	## One problem for each Roc file that a release would leave out, and for
	## each it names that is gone. `engine_files` and `bundle_files` are
	## written out, so that the tool can hold them as values, and each must
	## name every module of its folder but the roots that no app builds with.
	list_problems! : {} => Try(List(Str), _)
	list_problems! = |_| {
		engine_modules = SpecSuite.files_with!("engine", ".roc")?
		platform_modules = SpecSuite.files_with!("platform", ".roc")?
		Ok(
			Release.unequal({ name: "engine_files", listed: Release.engine_files.map(|file| "engine/${file}"), found: engine_modules.drop_if(|file| file == "engine/main.roc" or file == "engine/main-fuzz.roc") })
				.concat(Release.unequal({ name: "bundle_files", listed: Release.bundle_files.keep_if(|file| file.ends_with(".roc")).map(|file| "platform/${file}"), found: platform_modules.drop_if(|file| file == "platform/crypto-abi.roc" or file == "platform/main-fuzz.roc") })),
		)
	}

	unequal : { name : Str, listed : List(Str), found : List(Str) } -> List(Str)
	unequal = |{ name, listed, found }| {
		left_out = found.drop_if(|file| listed.contains(file)).map(|file| "Release.${name} leaves out ${file}, so a release would not carry it")
		gone = listed.drop_if(|file| found.contains(file)).map(|file| "Release.${name} names ${file}, which is not there")
		var $seen = Set.empty()
		var $duplicates = []
		for file in listed {
			if $seen.contains(file) {
				$duplicates = $duplicates.append("Release.${name} lists ${file} more than once")
			} else {
				$seen = $seen.insert(file)
			}
		}
		left_out.concat(gone).concat($duplicates)
	}

	engine_bundle! : SpecSuite.Options, Str => Try(Str, _)
	engine_bundle! = |o, out| {
		stage = "${o.build_dir}/release-engine"
		packed = "${o.build_dir}/release-engine-packed"
		SpecSuite.fresh_dir!(stage)?
		SpecSuite.fresh_dir!(packed)?
		Path.copy!(Path.utf8("${o.root}/engine/main.roc"), Path.utf8("${stage}/main.roc"))?
		Path.copy!(Path.utf8("${o.root}/LICENSE"), Path.utf8("${stage}/LICENSE"))?
		for file in Release.engine_files {
			Path.copy!(Path.utf8("${o.root}/engine/${file}"), Path.utf8("${stage}/${file}"))?
		}
		Proc.run!({ program: o.compiler, args: ["bundle", "main.roc", "LICENSE"].concat(Release.engine_files).concat(["--output-dir", packed]), cwd: stage })?
		match SpecSuite.files_with!(packed, ".tar.zst")? {
			[archive] => {
				name = "engine-${archive.split_on("/").last() ?? archive}"
				Path.copy!(Path.utf8(archive), Path.utf8("${out}/${name}"))?
				Ok(name)
			}
			found => Err(EngineBundleNotFound(Str.inspect(found)))
		}
	}

	## Write a staging root that pins the engine asset. The checked-in root
	## keeps the local path so contributors build against this checkout.
	pin_engine! : Str, Str, Str => Try({}, _)
	pin_engine! = |root, stage, engine_url| {
		source = Path.read_utf8!(Path.utf8("${root}/platform/main.roc"))?
		local = "engine: \"../engine/main.roc\""
		if source.split_on(local).len() != 2 {
			return Err(NoEnginePath)
		}
		Path.write_utf8!(Path.utf8("${stage}/main.roc"), source.replace_each(local, "engine: \"${engine_url}\""))
	}

	## Bundle only the Web platform's own files. The released root points to
	## the engine archive from the same release; the checkout uses its source.
	web_bundle! : SpecSuite.Options, Str, Str, Str => Try(Str, _)
	web_bundle! = |o, engine_archive, engine_url, out| {
		stage = "${o.build_dir}/release-platform"
		packed = "${o.build_dir}/release-platform-packed"
		SpecSuite.fresh_dir!(stage)?
		SpecSuite.fresh_dir!(packed)?
		for file in Release.bundle_files.drop_if(|name| name == "main.roc") {
			destination = "${stage}/${file}"
			{ before: parent, .. } = destination.split_last("/") ?? crash "release platform file has no parent"
			Path.create_all!(Path.utf8(parent))?
			Path.copy!(Path.utf8("${o.root}/platform/${file}"), Path.utf8(destination))?
		}
		Release.pin_engine!(o.root, stage, engine_url)?
		Proc.run!({
			program: o.node,
			args: ["scripts/with_engine_archive.mjs", o.compiler, engine_archive, engine_url, stage, "${o.build_dir}/release-package-cache", "bundle"].concat(Release.bundle_files).concat(["--output-dir", packed]),
			cwd: o.root,
		})?
		match SpecSuite.files_with!(packed, ".tar.zst")? {
			[archive] => {
				name = archive.split_on("/").last() ?? archive
				Path.copy!(Path.utf8(archive), Path.utf8("${out}/${name}"))?
				Ok(name)
			}
			found => Err(BundleNotFound(Str.inspect(found)))
		}
	}

	archive_name : Str -> Str
	archive_name = |version| "roc-signals-examples-${version}"

	## The examples archive omits an example's fuzz targets of its own logic
	## (`fuzz-<subject>.roc`), which depend on a roc-star release rather than
	## on the released platform.
	is_archived : Str -> Bool
	is_archived = |file| {
		name = file.split_on("/").last() ?? file
		!(name.starts_with("fuzz-") and name.ends_with(".roc")) and !Targets.fuzz_targets.any(|member| member.property == file)
	}

	## An example's own files beside its Roc modules, directly in `dir`: the
	## JavaScript its author wrote (port handlers, a custom element), a page
	## that mounts the app with them, data the app downloads. They are the
	## app's, not the platform's, so they travel with the example.
	own_files! : Str => Try(List(Str), _)
	own_files! = |dir| {
		var $out = []
		for entry in Path.list!(Path.utf8(dir))? {
			name = Path.display(entry)
			if !Path.is_dir!(entry)? and !name.ends_with(".roc") {
				$out = $out.append(name)
			}
		}
		Ok($out.sort_with(|a, b| SpecSuite.compare_str(a, b)))
	}

	## An example's entry point with the working-tree platform path
	## replaced by the released bundle.
	released_main : Str, Str -> Try(Str, [NoPlatformPath])
	released_main = |source, bundle_url| {
		local = "platform \"../../platform/main.roc\""
		if (source.contains(local)) Ok(source.replace_each(local, "platform \"${bundle_url}\"")) else Err(NoPlatformPath)
	}

	## A JSON string literal.
	json_str : Str -> Str
	json_str = |s| {
		escaped = s.replace_each("\\", "\\\\").replace_each("\"", "\\\"").replace_each("\n", "\\n").replace_each("\t", "\\t")
		"\"${escaped}\""
	}

	## The suite contract the shared runner reads: one wasm32 case per app,
	## run by the archive's own `check.mjs`. The runner builds each app at
	## `--opt=dev`; an app whose development Wasm the release's compiler can
	## only lower specialized (an `app-lowering` or `wasm-dev-lowering` row
	## of `cli/compiler-profiles.tsv`) carries those flags as `build_args`,
	## so the runner builds what the release itself built and checked. The
	## archive is fixed at release, so the flags stay with it on every later
	## nightly; `--specialize=yes` changes how the app is lowered, never what
	## it means.
	spec_json : Str, Str, List({ example : Str, stdout : Str, build_args : List(Str) }) -> Str
	spec_json = |version, bundle_url, apps| {
		entries = apps.map(
			|{ example, stdout, build_args }| {
				flags = if (build_args.is_empty()) "" else ", \"build_args\": [${Str.join_with(build_args.map(Release.json_str), ", ")}]"
				"    {\"path\": ${Release.json_str("examples/${example}/main.roc")}, \"target\": \"wasm32\"${flags}, \"run\": [\"node\", \"{suite}/runtime/check.mjs\", \"{executable}\"], \"cases\": [{\"name\": \"mount\", \"args\": [], \"stdin\": \"\", \"stdout\": ${Release.json_str(stdout)}, \"stderr\": \"\", \"exit_code\": 0}]}"
			},
		)
		"{\n  \"schema_version\": 1,\n  \"release\": ${Release.json_str(version)},\n  \"dependencies\": [${Release.json_str(bundle_url)}],\n  \"apps\": [\n${Str.join_with(entries, ",\n")}\n  ]\n}\n"
	}

	## Build every release asset into `out` (emptied first) for `version`.
	## The examples' browser builds must already exist (`SpecSuite.build!`),
	## so the caller prepares the platform inputs before building them.
	## Returns problems found while testing the assets.
	## Check the assets `build!` wrote into `out` with `roc-stable`, the
	## numbered Roc release, as the release workflow's `stable` job checks a
	## release before it is published (`tests/release/candidate.mjs`): every
	## archived example checked, built and mounted, and the engine package
	## contract, against the candidate bundles served from loopback. Run on
	## `check`'s dry run, it shows a change that breaks the numbered release
	## while the nightly still builds it, in the pull request that makes it.
	candidate! : SpecSuite.Options, Str => Try(List(Str), _)
	candidate! = |o, out| {
		code = Proc.status!({ program: o.node, args: ["tests/release/candidate.mjs", o.tooling, out], cwd: o.root })?
		Ok(if (code == 0) [] else ["the release dry run fails with ${o.tooling} (tests/release/candidate.mjs exited with ${code.to_str()})"])
	}

	build! : SpecSuite.Options, Str, Str => Try(List(Str), _)
	build! = |o, version, out| {
		SpecSuite.fresh_dir!(out)?
		SpecSuite.build_web_platform!(o)?
		PlatformTest.prepare!({ root: o.root, build_dir: o.build_dir, zig: o.zig })?
		engine_bundle = Release.engine_bundle!(o, out)?
		engine_url = Release.engine_asset_url(version, engine_bundle)
		bundle = Release.web_bundle!(o, "${out}/${engine_bundle}", engine_url, out)?
		SpecSuite.copy_runtime!(o.root, out)?
		bundle_url = "${Release.repo_url}/releases/download/${version}/${bundle}"
		compiler = Str.from_utf8_lossy(Proc.capture!({ program: o.compiler, args: ["version"], cwd: o.root })?).trim()
		ToolRelease.build!(o, { version, download_url: "${Release.repo_url}/releases/download/${version}", platform_url: bundle_url, bundle_files: Release.bundle_files, nightly: compiler.split_on(" ").last() ?? compiler }, out)?

		# The examples archive.
		name = Release.archive_name(version)
		stage = "${o.build_dir}/release-stage"
		root = "${stage}/${name}"
		SpecSuite.fresh_dir!(stage)?
		Path.create_all!(Path.utf8("${root}/runtime"))?
		SpecSuite.copy_runtime!(o.root, "${root}/runtime")?
		Path.copy!(Path.utf8("${o.root}/tests/release/check.mjs"), Path.utf8("${root}/runtime/check.mjs"))?
		var $problems = []
		engine_status = Proc.status!({ program: o.node, args: ["tests/release/engine-package.mjs", o.compiler, "${out}/${engine_bundle}", "${out}/${bundle}", engine_url], cwd: o.root })?
		if engine_status != 0 {
			$problems = $problems.append("released engine package contract failed (exit ${engine_status.to_str()})")
		}
		var $cases = []
		for example in SpecSuite.apps {
			dir = "${root}/examples/${example}"
			Path.create_all!(Path.utf8(dir))?
			for file in SpecSuite.roc_files!("examples/${example}")?.keep_if(Release.is_archived) {
				target = "${dir}/${file.split_on("/").last() ?? file}"
				if file.ends_with("/main.roc") {
					source = Path.read_utf8!(Path.utf8(file))?
					released = Release.released_main(source, bundle_url) ? |_| NoPlatformPath(file)
					Path.write_utf8!(Path.utf8(target), released)?
				} else {
					Path.copy!(Path.utf8(file), Path.utf8(target))?
				}
			}
			for file in Release.own_files!("examples/${example}")? {
				Path.copy!(Path.utf8(file), Path.utf8("${dir}/${file.split_on("/").last() ?? file}"))?
			}
			Path.create_all!(Path.utf8("${dir}/specs"))?
			for spec in SpecSuite.files_with!("examples/${example}/specs", ".scm")? {
				Path.copy!(Path.utf8(spec), Path.utf8("${dir}/specs/${spec.split_on("/").last() ?? spec}"))?
			}
			{ code, stdout } = Proc.output!({ program: o.node, args: ["tests/release/check.mjs", SpecSuite.wasm_of(o, example), SpecSuite.runtime], cwd: o.root })?
			if code != 0 {
				$problems = $problems.append("release: ${example} does not mount: ${Str.from_utf8_lossy(stdout)}")
			}
			build_args = CompilerProfile.app_lowering(o.nightly, "examples/${example}/main.roc", { target: "wasm32", opt: "dev" })
			$cases = $cases.append({ example, stdout: Str.from_utf8_lossy(stdout), build_args })
		}
		# JavaScript several examples load (a custom element), kept once.
		Path.create_all!(Path.utf8("${root}/examples/shared"))?
		for file in Release.own_files!("examples/shared")? {
			Path.copy!(Path.utf8(file), Path.utf8("${root}/examples/shared/${file.split_on("/").last() ?? file}"))?
		}
		Path.write_utf8!(Path.utf8("${root}/spec.json"), Release.spec_json(version, bundle_url, $cases))?
		Path.write_utf8!(Path.utf8("${root}/README.md"), Release.archive_readme(version))?
		Proc.run!({ program: "zip", args: ["-q", "-r", "-X", "${out}/${name}.zip", name], cwd: stage })?

		tooling = Str.from_utf8_lossy(Proc.capture!({ program: o.tooling, args: ["version"], cwd: o.root })?).trim()
		Path.write_utf8!(Path.utf8("${out}/release-notes.md"), Release.notes(version, bundle_url, { compiler, tooling }).concat("\n## Standalone engine package\n\nDownload [the Roc engine package](${Release.repo_url}/releases/download/${version}/${engine_bundle}). The compiler listed above built and checked both the platform and the engine package.\n"))?
		Proc.note!("release ${version}: ${out}")
		Ok($problems)
	}

	archive_readme : Str -> Str
	archive_readme = |version|
		\\# Roc Signals ${version} examples
		\\
		\\The examples of Roc Signals ${version}, each naming that release's platform
		\\bundle. Build one for the browser with
		\\`roc build --target=wasm32 examples/<app>/main.roc`, or its native spec
		\\runner with `roc build --target=x64musl examples/<app>/main.roc` (or
		\\`arm64mac`, `x64mac`, `x64win`) and run it on `examples/<app>/specs/*.scm`.
		\\An example's other files are its own: JavaScript its author wrote (port
		\\handlers, a simulated service), a page that mounts it, data it downloads.
		\\JavaScript several examples load (custom elements) is in `examples/shared/`.
		\\The platform's browser runtime modules are separate release assets.
		\\`spec.json` and `runtime/check.mjs` are the compatibility suite the
		\\nightly workflow runs against the latest Roc nightly.

	## The draft release body. The maintainer writes the narrative on GitHub
	## before publishing; both compilers and the platform URL are filled in here.
	notes : Str, Str, { compiler : Str, tooling : Str } -> Str
	notes = |version, bundle_url, { compiler, tooling }|
		\\# Roc Signals ${version}
		\\
		\\## Breaking: an outbox is made with what sends it
		\\
		\\An outbox was a value in a state or a cell, and an `Engine.on_post` on the page sent it. A second post in a turn ended the app, and a post while no `on_post` was on the page was lost. Now an outbox and its sender are made together, and every post is sent.
		\\
		\\For an outbox of the store, the list of senders is what changes most. Before:
		\\
		\\```roc
		\\store = Engine.store(App, { importing: Engine.cell(Engine.outbox({})), saving: Engine.cell(Engine.outbox({})), left_out: Engine.cell(0) }.Engine.Cells)
		\\cells : { importing : Engine.Cell(_, Engine.Outbox(Import)), saving : Engine.Cell(_, Engine.Outbox(File)), left_out : Engine.Cell(_, U64) }
		\\
		\\# In a decision:
		\\[cells.saving.update(|box| box.post(file)), cells.left_out.set(left_out)]
		\\
		\\# On the page:
		\\Engine.on_post(
		\\	cells.saving.signal(),
		\\	|file| [Files.save_file(file, { suggested_name: file.name() })],
		\\	Engine.react_by(cells.left_out.signal(), |left_out, _, answer| saved(left_out, answer)),
		\\),
		\\Engine.on_post_by(cells.importing.signal(), cells.book.signal(), import_request, Engine.react(imported)),
		\\```
		\\
		\\After:
		\\
		\\```roc
		\\store = Engine.store(App, { importing: Engine.outbox_cell({}), saving: Engine.outbox_cell({}), left_out: Engine.cell(0) }.Engine.Cells)
		\\cells : { importing : Engine.OutboxCell(_, Import), saving : Engine.OutboxCell(_, File), left_out : Engine.Cell(_, U64) }
		\\
		\\# In a decision:
		\\[cells.saving.post(file), cells.left_out.set(left_out)]
		\\
		\\# Where the program starts, as `|boot| start(boot).sending(senders())`:
		\\senders : () -> List(Engine.StoreSender(_))
		\\senders = || [
		\\	cells.saving.sent_by(
		\\		Engine.on_post(
		\\			|file| [Files.save_file(file, { suggested_name: file.name() })],
		\\			Engine.react_by(cells.left_out.signal(), |left_out, _, answer| saved(left_out, answer)),
		\\		),
		\\	),
		\\	cells.importing.sent_by(Engine.on_post_by(cells.book.signal(), import_request, Engine.react(imported))),
		\\]
		\\```
		\\
		\\- **An outbox of a component or a row:** write `Engine.outbox(Engine.on_post(plan, reaction), |box| body)` in place of the field in its state. A handler posts with `box.post(item)`, or with `box.post_by(signal, |value, payload| [item])`, and is joined to one that writes a state with `also`. States from around the outbox need one more `lift` in `body`.
		\\- **An outbox of the store for a component:** a component that takes an outbox takes `cells.saving.outbox()` too.
		\\- **No sender, or two:** an app whose store has such an outbox doesn't start, and the message names it. `Engine.mounts(main)` finds it when the app compiles.
		\\- **Tests:** `store.after(writes).posted(cells.saving)` is the list of what the writes posted. `box.last()` is gone.
		\\- **Order:** all posts of a turn are sent in the order in which they were made, whichever outbox they went to. The order of the list of senders and the place on the page mean nothing. What watching sites ask for in the same turn now goes before the posts. In an app that has both, requests can get other numbers, which the `run-effect` steps of its specs name.
		\\- **Several posts in a turn** are all sent. An outbox of a list, kept only because one turn took one post, can become an outbox of the items.
		\\- **When a part of the page goes away,** its kept requests, such as HTTP requests and port calls, are still answered, and what those answers post is sent. Requests that stop with their part, such as timers and worker jobs, have no answer.
		\\- **`sender.restarted_by(signal)`** starts a sender afresh when a value changes. It replaces a `remount_on` around an `on_post`.
		\\- **Group resets:** the `reset` of a group of cells takes no post back. A write that emptied an outbox can go.
		\\
		\\A posted request also waits for a slot now, where it was answered `Refused` with too many in flight. A queue that an app kept for that can go. Subscriptions have slots of their own, as many as `max_inflight`, so an app that left one free for an interval can use it for its requests.
		\\
		\\For a host, protocol 28 adds `SERVICE_WAIT` (34), `SERVICE_SEND` (35), `SERVICE_DROP` (36) and `NOTICE` (37). The first hands over a request that waits, the next two start or forget it by its ticket, and the last is a sentence for the developer's log. Tickets are neither consecutive nor in the order of the requests.
		\\
		\\## Breaking: typed safety upgrades across views, tables, timers and requests
		\\
		\\Runtime data can no longer poison an app on duplicate `each` keys, tied table-view sort keys, zero timer/interval periods, oversized HTTP/upload/worker responses, repeated storage-write failures, or malformed synthetic pointer events. Rebuild modules with this release's protocol 28 runtime, startup helper and worker.
		\\
		\\- **Keyed `Engine.Rows` for `each` and `Html.select`:** `Engine.each` and `Html.select` now take `Signal(ctx, Engine.Rows(item))` instead of a plain list and key function. Construct rows with `Engine.Rows.from_list` (returning `Err(DuplicateKey(key))` at the door), `Engine.Rows.distinct` (keeping the first item per key), or `Engine.Rows.by_position`.
		\\- **Total-order table views:** A table assigns each key a monotonic entry serial when it enters (preserved by `put` and `update`, renewed on remove+reinsert). `Engine.QueryPlan` is now `{ keep : k, v -> Bool, sort : k, v -> s }` ordered by `s.order_relative_to`, breaking equal-sort ties by entry serial so tied sort values never poison. `QueryPlan.compare` and `Engine.sort_by` are removed.
		\\- **Removed-row reads and stale orphans:** Reading a drawn row removed by a keyed operation in the same turn (`also` chains, `on_cleanup`) falls back to the turn's recorded earlier row instead of poisoning. Orphaned row reactions carry the row's `{ epoch, serial }` stamp and are skipped if the key left the table, was removed and re-inserted, or was replaced by a whole table rewrite.
		\\- **Non-zero `Engine.Milliseconds` and chunked long timers:** Timeouts (`Ms(Milliseconds)`) and `Engine.interval` now require `Engine.Milliseconds`, rejecting `0` while compiling and validating computed values with `Engine.Milliseconds.from_u32`. Timers and intervals longer than 2,147,483,647 ms are scheduled in bounded chunks in the browser runtime instead of crashing.
		\\- **Bounded HTTP, upload and worker responses:** `HttpProps` and `UploadProps` gain `max_bytes : U64 ?? 8388608` (capped by `maxFileBytes`); `HttpFailure` and `HttpError` gain `TooLarge`, answered by a streaming reader without exhausting Wasm memory. Worker answers exceeding `maxOutputBytes` fail as `WorkLost(ResourceLimit)`.
		\\- **Typed request builders:** `Engine.raw` and `Engine.ask_of` leave the public API; `Engine.gather` now takes `(input -> Ask(output, error))`.
		\\- **Internal fault class (class 8):** Protocol 26 appends `"internal"` as fault class 8 (`WorkFault.Internal`), distinguishing platform invariant bugs from `app_crash`. Every crash literal in `engine/` and `platform/` carries a host fault prefix, enforced by `check`.
		\\
		\\## Engine performance and non-terminal service frames
		\\
		\\- **256-cell exact read signatures and zero-copy `Engine.state`:** Store-cell read signatures widen from 64 bits to 256 exact bits (4 inline words, zero heap allocation), eliminating mod-64 false-positive wakeups for medium and large stores. `Root(store)` is transiently boxed across turns so nested `Engine.state` / `Row` / `ViewRow` traversals never copy large stores by value, and layer sites skip passes that do not intersect their reads.
		\\- **Platform-defined non-terminal service frames:** `Services.Outcome` delivers non-final frames as `Update({ tag, payload, handles })` beside `Answered`. Downstream platforms can fold non-final updates into custom `resource` and `gather` layers via `EngineHost.follow_with`, `follow_when_with`, `resource_with_updates`, `resource_at_with_updates`, `gather_with` and `with_updates`, preserving previous answers while newer requests run and discarding superseded updates. Existing `Engine.Remote`, `JobState` and HTTP `Transfer` callers are unchanged.
		\\
		\\## Runtime containment, spec runner conformance and dev servers
		\\
		\\- **Call-stack exhaustion containment:** Stack exhaustion in the browser (`RangeError` / shadow-stack traps) and in native worker child processes (`sigaltstack` on POSIX, `EXCEPTION_STACK_OVERFLOW` on Windows) is classified as `resource_limit` (`WorkLost(ResourceLimit)`) rather than `executor`.
		\\- **Coalesced storage-write failures and synthetic pointer safety:** Storage-write failures coalesce in place per `(subscription, store, key)` in both the browser runtime and native spec runner instead of poisoning past 4,096 refused writes. Malformed script-dispatched pointer events (such as `new Event("pointerdown")`) are ignored cleanly and counted (`page.pointerRefused`).
		\\- **Spec runner assignment `fill` and close watcher manager:** `fill` now supports `date`, `time`, `datetime-local`, `month`, `week`, `color` and `range` inputs in both runners with exact calendar, canonicalization and range step-base validation, separate `input` and `change` turns, no duplicate blur `change` and no user activation. Modal dialog `Escape` cancellation follows HTML's close watcher manager model in both runners.
		\\- **HTTP byte ranges in development servers:** `www/serve.mjs` and `signals.roc serve` support single byte-range requests (`206 Partial Content`, `416 Range Not Satisfiable`, `Accept-Ranges: bytes`, `Content-Range`, body-free `HEAD`) and native media MIME types including `video/webm`.
		\\
		\\## Standalone Roc engine and Web platform
		\\
		\\The pure Roc engine ships as a separate package. Web apps continue to import `pf.Engine` and the other Web modules from the platform bundle. The Web bundle resolves its engine from this same release. Other platforms can depend on the engine package directly.
		\\
		\\A platform's own builder can ask whether a signal is a constant: `EngineHost.constant_value(signal)` gives its value, or `Err(Varies)` for any signal that can change. The builder can then leave out an attribute that has the host's default. A builder that takes its props as one signal declares its attributes with `EngineHost.attrs_s(signal, names, values)`: a write works the signal out once for all of them, and sends those that changed.
		\\
		\\## A part of a keyed list
		\\
		\\`Engine.Rows.slice(rows, { start, count })` is a part of rows whose keys were already checked. It copies no row and compares no key, so a list can draw a part of a large page at the cost of that part. `Engine.Rows.union(rows, more)` adds the rows of `more` whose keys `rows` doesn't have, and `Engine.Rows.keys(rows)` gives the keys in order.
		\\
		\\## Keyed selections and ordered tables
		\\
		\\Use `Engine.keyed`, `Engine.keyed_maybe` and `Engine.keyed_table` to read selections by row key. A table view's row callbacks use `Engine.ViewRow` for their context.
		\\
		\\`Engine.OrderedTable` keeps an explicit order. Use `Engine.ordered_table` for the store cell and `Engine.ordered_view` or `Engine.ordered_view_where` to draw a window of its rows. Its inverse operations restore both rows and their order.
		\\
		\\## Web files and handoffs
		\\
		\\Apps can open and save files through browser pickers, download files, and detect conflicts when saving back to a file. Declare file and link handoff routes for an installable app. `signals.roc build` generates its installation manifest from those declarations.
		\\
		\\## Deterministic startup and deferred content
		\\
		\\`Engine.entries` supplies one finite typed route catalogue. New sites use `Engine.program_startup` or `Engine.program_startup_store`; `signals.roc build` prerenders every declared entry by default. Serve matching generated HTML and module assets together. `--no-prerender` builds a plain page; existing Boot-dependent initializers must migrate before using annotated startup.
		\\
		\\Ordinary initial content survives startup. `Html.placeholder` combines checked `Html.Static` content with a deferred live body; readiness and browser-task opportunities activate it through ordinary scoped turns. Use `Engine.environment` for live browser facts after startup.
		\\
		\\The compiler infers the store's type from `main`; a separate app-level `Store` declaration is no longer required. This needs a Roc compiler containing roc-lang/roc#13142.
		\\
		\\Port JSON refuses repeated decoded dictionary property names, including names written with different JSON escapes. Handwritten port codecs pass decoder cursors returned by the format's hooks; applications cannot construct a cursor themselves.
		\\
		\\## Compiler compatibility and contributor checks
		\\
		\\Checked markup uses published roc-parser 8.0.0. Contributor fuzz checks use roc-star 0.9.0 suites, sharing builds while retaining each property's examples, corpus and strict leak checks. Compiler workarounds carry upstream TODOs and remain separate from application semantics.
		\\
		\\## Checked links and typed clicks
		\\
		\\`Html.link` requires `Web.Link`. Literal destinations are checked during compilation; computed destinations use `Web.Link.from_str` and explicitly handle `UnsupportedScheme`. `Html.href` and `Html.href_s` support custom layouts and explicit absence. Raw attributes keep their semantics.
		\\
		\\`Engine.on_click` and button helpers receive `Engine.Click`, carrying modifiers and nearest-link authored href, target and download presence. Use `on_click_with` for synchronous policies. Generic `on("click", ...)` retains its text payload.
		\\
		\\`Html.unsafe_html` imports HTML into a stable wrapper without escaping, validation or sanitization. Imported descendants are opaque to specs and receive no engine lifecycle. Pictures containing the wrapper are refused, including empty initial content.
		\\
		\\## Debug output
		\\
		\\A deployed app containing `dbg` prints its values on the browser console. Remove each `dbg` before deploying; optimized builds retain it and warn. Mount with `dbg: "off"` to silence values and keep them off faults, but formatting still costs work.
		\\
		\\## Upgrading specs
		\\
		\\A step that passes because the thing it names is absent, or counts zero of it, now needs evidence that the name is spelt right. A spec without it fails to parse at that step, in both runners and `--emit-steps`, even if it passed before. The evidence is another step of the same spec, before or after, or a marker saying the story never has the thing. A marker requires positive evidence in another spec of the app's suite, and is refused when its own story already has that evidence.
		\\
		\\- `(expect-absent LOC)` needs a step that requires `LOC` to match, such as `expect-visible` or `click`. Add one where the story draws the element, or write `(expect-absent LOC :never-drawn)`.
		\\- `(expect-no-attr LOC NAME)` needs an `expect-attr` or `expect-has-attr` of `NAME`, on any locator. Add `(expect-has-attr LOC NAME)` where the story writes the attribute with a value the spec cannot state, or write `(expect-no-attr LOC NAME :never-written)`.
		\\- `(expect-cleanup NAME 0)` needs an `expect-cleanup` count of at least one for `NAME`, or write `(expect-cleanup NAME 0 :never-runs)`.
		\\- `(expect-interval MS 0)` and `(tick-interval-if-active MS)` need a `tick-interval MS` or an `expect-interval MS` count of at least one, or end with `:never-started`.
		\\
		\\A port, worker task or media query that a step names must be one the program declares, of the kind the step uses, and a key in `expect-no-local-storage` or `expect-no-session-storage` one the program declares or the spec seeds or shows. These fail the same way, at the step, before anything runs; correct the name.
		\\
		\\## Upgrading worker payloads
		\\
		\\`Wire.encode`, `Wire.try_encode` and `Wire.decode` are removed, with `Wire`'s format types. Worker tasks keep deriving their codecs through `Wire.Sendable` and need no change. An app that wrote CBOR bytes of its own with them depends on roc-cbor instead and chooses its own schema and persistence contract.
		\\
		\\## Use this release
		\\
		\\```roc
		\\app [main] { pf: platform "${bundle_url}" }
		\\```
		\\
		\\Load apps with this release's `runtime.mjs`, served beside `environment.mjs`, `startup.mjs`, `file-service.mjs`, `handoffs.mjs` and `worker.mjs`.
		\\
		\\## Start an app
		\\
		\\```sh
		\\curl -LO ${Release.repo_url}/releases/download/${version}/signals.roc
		\\roc signals.roc init my-app
		\\```
		\\
		\\`signals.roc` creates, serves, builds and tests an app on this release.
		\\
		\\## Compilers
		\\
		\\- Built and tested with `${compiler}`, the Roc nightly resolved for this release.
		\\- Release tooling ran on `${tooling}` (`roc-stable`), which also checked, built and mounted the archived examples against this release's bundles before it was published.
		\\${Release.store_ownership}

	## What the platform cannot yet promise about in-place writes, under every
	## compiler a release can be built with: the Boxy sparse-write limitation
	## that `design.md` lists among its compiler limitations. It is in every
	## release's notes while that limitation is, and is removed, with its
	## `expect`, in the commit that removes its row from `design.md`.
	store_ownership : Str
	store_ownership =
		\\
		\\## Store ownership
		\\
		\\The instance holds its store as plain data beside its sites and moves it through each turn. A check compares the bytes a sparse write requests at two sizes, in a development and a shipping (`--opt=size`) build. Built with `--specialize=yes`, a keyed write of a table, a write of one element of a list in a store cell or in a local state, and a small write are all in place. Built with Boxy, which Roc 0.1.0 uses for development and `--opt=size` builds by default, only the small write is in place: the other three copy the value they write. This is a limitation of Roc 0.1.0 that later compilers fix, not different reactive semantics.
}

## Examples name the released bundle instead of the working tree.
expect {
	source = "app [main] { pf: platform \"../../platform/main.roc\" }\n"
	Release.released_main(source, "https://x/1.0.0/h.tar.zst") == Ok("app [main] { pf: platform \"https://x/1.0.0/h.tar.zst\" }\n")
}

## An entry point that does not name the working-tree platform is refused.
expect Release.released_main("app [main] { pf: platform \"https://y\" }", "u") == Err(NoPlatformPath)

## Recorded output is escaped as JSON.
expect Release.json_str("a\"b\nc") == "\"a\\\"b\\nc\""

## Every release's notes disclose the open store-ownership limitation,
## whatever compiler built it; this goes with `Release.store_ownership`.
expect {
	text = Release.notes("1.0.0", "https://x/1.0.0/h.tar.zst", { compiler: "roc nightly-x", tooling: "roc nightly-y" })
	text.contains("\n## Store ownership\n") and text.contains("Built with Boxy")
}

## The notes tell a spec's author each evidence rule that now refuses a
## previously passing spec, with the step or marker that satisfies it.
expect {
	text = Release.notes("1.0.0", "https://x/1.0.0/h.tar.zst", { compiler: "roc nightly-x", tooling: "roc nightly-y" })
	steps = ["(expect-absent LOC)", "(expect-no-attr LOC NAME)", "(expect-has-attr LOC NAME)", "(expect-cleanup NAME 0)", "(expect-interval MS 0)", "(tick-interval-if-active MS)"]
	markers = [":never-drawn)", ":never-written)", ":never-runs)", ":never-started`"]
	text.contains("\n## Upgrading specs\n") and steps.all(|step| text.contains("`${step}`")) and markers.all(|marker| text.contains(marker))
}

## A module that a release would leave out is a problem, and so is one it
## names that is gone.
expect Release.unequal({ name: "files", listed: ["a.roc", "b.roc"], found: ["b.roc", "c.roc"] }) == ["Release.files leaves out c.roc, so a release would not carry it", "Release.files names a.roc, which is not there"]

## The entry point and its modules are archived; a fuzz target is not.
expect [Release.is_archived("e/main.roc"), Release.is_archived("e/fuzz-csv.roc"), Release.is_archived("e/Api.roc"), Release.is_archived("e/Fuzzy.roc")] == [True, False, True, True]

## Shared fuzz properties depend on roc-star, so they do not ship as app modules.
expect !Release.is_archived("examples/csv-converter/FuzzCsvConverterProperty.roc") and !Release.is_archived("examples/csv-converter/fuzz-package.roc") and Release.is_archived("examples/csv-converter/Csv.roc")

## A domain module with a similar name is preserved unless explicitly registered.
expect Release.is_archived("examples/csv-converter/FuzzHelperProperty.roc")

## An app the release's compiler lowers specialized names its flags for the
## shared runner; any other app keeps the ordinary build.
expect {
	json = Release.spec_json("1.0.0", "https://b", [{ example: "a", stdout: "ok\n", build_args: [] }, { example: "b", stdout: "ok\n", build_args: ["--specialize=yes"] }])
	json.contains("{\"path\": \"examples/a/main.roc\", \"target\": \"wasm32\", \"run\"")
		and json.contains("{\"path\": \"examples/b/main.roc\", \"target\": \"wasm32\", \"build_args\": [\"--specialize=yes\"], \"run\"")
}

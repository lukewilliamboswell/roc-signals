# Development environment and tasks for Roc Signals, realised by roc-blueprint.
#
#     blueprint run check                  # the pull-request gate
#     blueprint run spec -- --browser kanban-board
#     blueprint run site                   # build the site into dist/
#     blueprint run serve                  # serve dist/ on localhost
#     blueprint run fuzz -- --time 600     # a fuzz campaign, never run in CI
#     blueprint run scaling                # the engine's scaling gates, never run in CI
#     blueprint run runtime-scaling        # the runtime's and host's batch work at scale, never run in CI
#     blueprint tasks                      # list every task
#     blueprint update                     # refresh Blueprint.lock
#
# Every pinned tool is a fetched release, so no environment starts Nix. Two
# Roc compilers have two jobs (roc-automation's model): `roc-stable`, the
# numbered Roc release pinned below, runs the scripts and checks each release
# before it is published; `roc`, the latest Roc nightly, checks, builds and
# tests the platform, the examples and the tests. `roc` is never pinned: CI
# installs it with roc-lang/setup-roc, and a contributor installs the current
# nightly as `roc`, so the environments expect it on PATH.
app [config] { pf: platform "https://github.com/lukewilliamboswell/roc-blueprint/releases/download/0.15.0-rc.1/FwWWY6PczB7QsUoWKgaLTuBGGajLjfA4MhaLD36sJxrN.tar.zst" }

import pf.Config
import pf.Recipes
import pf.System

zig_program = Fetch("zig", zig)

zola_program = Fetch("zola", zola)

node_program = Fetch("node", node)

# Test-only automation, kept whole so cli.js and index.mjs share their package.
playwright_program = Fetch("playwright-core", |_| Archive("https://registry.npmjs.org/playwright-core/-/playwright-core-1.65.1.tgz", TarGz, "package/cli.js"))

# The roc-automation documentation renderer, which generates the API docs.
roc_docs_program = Fetch("roc-docs", Recipes.file("https://github.com/lukewilliamboswell/roc-automation/releases/download/tools-0.10.0/roc-docs-{system}"))

# The scripts' tooling compiler (`roc-stable`), the numbered Roc release
# `roc_stable` below downloads: every script's `roc` header field names this
# release, and `check` fails until they match. The release workflow also
# checks the release it builds with it (`release-candidate`), and `check`
# runs the same check on its release dry run. Nothing else is pinned to it.
roc_stable_program = Fetch("roc-stable", roc_stable)

# RocPackages includes transitive bundles. The Blueprint configuration's own
# dependencies are resolved before any environment and share the same cache.
roc_packages = [
	"https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	"https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	"https://github.com/lukewilliamboswell/roc-parser/releases/download/8.0.0/QPjv6NUUjYwRwr35Xfj1pjfTLRMre7ZnWq2zyQpxs7M.tar.zst",
	"https://github.com/roc-lang/unicode/releases/download/4.3.3/AJfFMmhvmbgn7THAF1E1sofC3dZaVWPFmVV7GH8Bc7k7.tar.zst",
	"https://github.com/lukewilliamboswell/roc-cbor/releases/download/0.6.4-rc.1/32L5k5DXadhmQePQrTHxBbc2hnjPCMgB8mHp7xEDvcX.tar.zst",
	"https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
	"https://github.com/lukewilliamboswell/plume/releases/download/0.6.0/CQJyEgus7V9Wsoh8JHi5mbHXubm7woVbqFhCYLrd8sch.tar.zst",
	"https://github.com/lukewilliamboswell/rocsat/releases/download/0.0.2/3vAUWAXKSUvBxELd63BG4FjmGjgrJoHscu2GVFQTHhu.tar.zst",
]

config = [
	Name("roc-signals"),
	Systems(["x86_64-linux", "aarch64-linux", "aarch64-darwin"]),
	Environment("roc-packages", [RocPackages(roc_packages)]),
	Task("cache-roc-packages", [Use("roc-packages"), Run(["true"])]),
	# The engine's environment: native and browser spec runs, the platform's
	# native inputs, and the scripts that drive them. The pinned Zig builds
	# matching PIC startup and runtime libraries for the native runner.
	#
	# Chrome is the machine's `google-chrome` for now. Chrome for Testing ships
	# only zip archives, and blueprint lists and unpacks a `Zip` download with
	# `tar`, which GNU tar cannot read; the pinned recipe is ready
	# below as `chrome` and replaces this Expect once blueprint unpacks zips on
	# Linux.
	Environment("engine", [Extend("roc-packages"), Programs([roc_stable_program, zig_program, node_program]), Expect(["roc", "git", "curl", "tar", "zstd", "sha256sum", "getconf", "google-chrome", "zip", "unzip"])]),
	Environment("startup-browsers", [Extend("roc-packages"), Programs([roc_stable_program, zig_program, node_program, playwright_program]), Expect(["roc", "git", "curl", "tar", "zstd", "sha256sum", "getconf"])]),
	# Building the documentation site, its API docs and its live examples.
	Environment("site", [Extend("roc-packages"), Programs([roc_stable_program, zig_program, zola_program, roc_docs_program, node_program, Fetch("tailwindcss", tailwind)]), Expect(["roc", "sha256sum", "google-chrome"])]),
	# Building the release assets, API docs included.
	Environment("release", [Extend("roc-packages"), Programs([roc_stable_program, zig_program, node_program, roc_docs_program]), Expect(["roc", "zip", "curl", "tar", "zstd", "sha256sum"])]),
	# Checking built release assets with `roc-stable` alone: no `roc` here.
	Environment("release-candidate", [Programs([roc_stable_program, node_program]), Expect(["unzip", "tar"])]),
	Shell("default", [Use("engine")]),
	# The per-pull-request gate: formatting, roc test, every fuzz target's
	# fixed examples, the docs samples, every app's specs natively and in
	# Chrome, the broken-spec self-check, the runtime contract tests, the jfb
	# check, and the release dry run with its check by `roc-stable`
	# (`release-candidate`'s check, on the dry run's assets). CI runs it as parallel legs of
	# `check -- --without-fuzz --without-sizes --part K/N` beside
	# `fuzz-smoke -- --shard K/N` and the `site` task, which reports the sizes;
	# `startup-browsers` is an opt-in local check of browser-engine boundaries.
	# `check -- --plan` prints what each part runs.
	Task("check", [Use("engine"), Run(["scripts/check_all.roc", "--"])]),
	# Declaration rejections and compile-time default-mount contracts.
	Task("compile-fixtures", [Use("engine"), Run(["scripts/compile_fixtures.roc"])]),
	# Too slow for every pull request, and never run in CI: every fuzz
	# target's fixed examples on its instrumented build, and the long walks
	# and leak-checked soaks, natively and in Chrome.
	Task("check-slow", [Use("engine"), Run(["scripts/check_slow.roc"])]),
	# One or more apps' specs: `blueprint run spec -- --browser kanban-board`.
	Task("spec", [Use("engine"), Run(["scripts/spec.roc", "--"])]),
	# A bounded startup boundary corpus in Chromium, Firefox and WebKit.
	Task("startup-browsers", [Use("startup-browsers"), Run(["scripts/startup_browsers.roc", "--"])]),
	# Build the platform's native inputs (the spec runner's host and
	# libc), for building an app's native spec runner by hand.
	Task("platform", [Use("engine"), Run(["scripts/build_platform.roc"])]),
	# Build the js-framework-benchmark app and check it in Chrome.
	Task("jfb", [Use("engine"), Run(["scripts/jfb.roc"])]),
	# Measure how worker jobs scale in Chrome, on both candidate shipping
	# builds of the Worker Lab; prints tables for a pull request.
	Task("workers-scaling", [Use("engine"), Run(["scripts/workers_scaling.roc"])]),
	# Every fuzz target's fixed examples on ordinary optimized native builds,
	# or the named ones, or `-- --shard K/N` of them as CI runs them.
	Task("fuzz-smoke", [Use("engine"), Run(["scripts/fuzz_smoke.roc", "--"])]),
	Task("sizes", [Use("engine"), Run(["scripts/check_sizes.roc", "--"])]),
	# The engine's scaling gates in every lowering, local only:
	# `blueprint run scaling -- [--smoke] [--lowering size] [GATE...]`.
	Task("scaling", [Use("engine"), Run(["scripts/scaling.roc", "--"])]),
	# The browser runtime's and the Wasm host's work for a batch at large
	# sizes, and the js-framework-benchmark's per-operation counts, local only.
	Task("runtime-scaling", [Use("engine"), Run(["scripts/runtime_scaling.roc"])]),
	# A fuzz campaign, local only: `blueprint run fuzz -- --time 600 [TARGET...]`.
	# `-- --walks 300 TARGET` tries random sessions on development builds.
	Task("fuzz", [Use("engine"), Run(["scripts/fuzz.roc", "--"])]),
	# The release assets: `blueprint run release -- --version 0.3.0`.
	Task("release", [Use("release"), Run(["scripts/release.roc", "--"])]),
	# The built release with `roc-stable`, the numbered Roc release, before it
	# is published: `blueprint run release-candidate -- dist-release`.
	Task("release-candidate", [Use("release-candidate"), Run(["node", "tests/release/candidate.mjs", "roc-stable", "--"])]),
	# Build the site into dist/: `-- --base-url http://127.0.0.1:8000/roc-signals` for serve.
	Task("site", [Use("site"), Run(["scripts/site.roc", "--"])]),
	# API documentation and coverage alone, without shipping app builds.
	Task("api", [Use("release"), Run(["scripts/api.roc"])]),
	# Serve dist/ at 127.0.0.1:8000/roc-signals/, or `-- DIR` at the root (`--port N`).
	Task("serve", [Use("engine"), Run(["node", "www/serve.mjs", "--"])]),
]

# Roc 0.1.0 from roc-lang/roc's releases. The archive is kept whole: on macOS
# `roc` links with the `darwin` directory beside it.
roc_stable : System -> Config.Download
roc_stable = |system| {
	base = "https://github.com/roc-lang/roc/releases/download/0.1.0"
	match system {
		"x86_64-linux" => Archive("${base}/roc-linux_x86_64-0.1.0.tar.gz", TarGz, "roc-linux_x86_64-0.1.0/roc")
		"aarch64-linux" => Archive("${base}/roc-linux_arm64-0.1.0.tar.gz", TarGz, "roc-linux_arm64-0.1.0/roc")
		"aarch64-darwin" => Archive("${base}/roc-macos_apple_silicon-0.1.0.tar.gz", TarGz, "roc-macos_apple_silicon-0.1.0/roc")
		_ => Unavailable
	}
}

zig : System -> Config.Download
zig = |system| {
	base = "https://ziglang.org/download/0.17.1"
	match system {
		"x86_64-linux" => Mirrored(Archive("https://pkg.hexops.org/zig/zig-x86_64-linux-0.17.1.tar.xz", TarXz, "zig-x86_64-linux-0.17.1/zig"), ["${base}/zig-x86_64-linux-0.17.1.tar.xz"])
		"aarch64-linux" => Archive("${base}/zig-aarch64-linux-0.17.1.tar.xz", TarXz, "zig-aarch64-linux-0.17.1/zig")
		"aarch64-darwin" => Archive("${base}/zig-aarch64-macos-0.17.1.tar.xz", TarXz, "zig-aarch64-macos-0.17.1/zig")
		_ => Unavailable
	}
}

node : System -> Config.Download
node = |system| {
	base = "https://nodejs.org/dist/v23.9.0"
	match system {
		"x86_64-linux" => Archive("${base}/node-v23.9.0-linux-x64.tar.xz", TarXz, "node-v23.9.0-linux-x64/bin/node")
		"aarch64-linux" => Archive("${base}/node-v23.9.0-linux-arm64.tar.xz", TarXz, "node-v23.9.0-linux-arm64/bin/node")
		"aarch64-darwin" => Archive("${base}/node-v23.9.0-darwin-arm64.tar.xz", TarXz, "node-v23.9.0-darwin-arm64/bin/node")
		_ => Unavailable
	}
}

zola : System -> Config.Download
zola = |system| {
	base = "https://github.com/getzola/zola/releases/download/v0.22.1"
	match system {
		"x86_64-linux" => Archive("${base}/zola-v0.22.1-x86_64-unknown-linux-gnu.tar.gz", TarGz, "zola")
		"aarch64-linux" => Archive("${base}/zola-v0.22.1-aarch64-unknown-linux-gnu.tar.gz", TarGz, "zola")
		"aarch64-darwin" => Archive("${base}/zola-v0.22.1-aarch64-apple-darwin.tar.gz", TarGz, "zola")
		_ => Unavailable
	}
}

# The standalone Tailwind CSS CLI, which needs no npm install.
tailwind : System -> Config.Download
tailwind = |system| {
	base = "https://github.com/tailwindlabs/tailwindcss/releases/download/v3.4.17"
	match system {
		"x86_64-linux" => File("${base}/tailwindcss-linux-x64")
		"aarch64-linux" => File("${base}/tailwindcss-linux-arm64")
		"aarch64-darwin" => File("${base}/tailwindcss-macos-arm64")
		_ => Unavailable
	}
}

# Chrome for Testing, for the browser spec runner (tests/browser/replay.mjs).
# No build exists for aarch64 Linux. Not yet used: see the `engine`
# environment.
chrome : System -> Config.Download
chrome = |system| {
	base = "https://storage.googleapis.com/chrome-for-testing-public/157.0.8103.38"
	match system {
		"x86_64-linux" => Archive("${base}/linux64/chrome-linux64.zip", Zip, "chrome-linux64/chrome")
		"aarch64-darwin" => Archive("${base}/mac-arm64/chrome-mac-arm64.zip", Zip, "chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing")
		_ => Unavailable
	}
}

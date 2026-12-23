import cli.Path
import cli.Monotonic
import Proc
import SpecSuite
import CompilerProfile
import Scaling

## The roc-star targets, the browser contract tests, the soak runs and the
## js-framework-benchmark check.
##
## Every property remains beside the modules and saved inputs it tests, with a
## thin standalone roc-star app. The apps in fuzz/suites share the compiler
## work; the member registry names its standalone root, canonical property
## module and suite explicitly. Selection, reports and failures stay per member.
## Platform properties use the private engine package; example properties
## continue to test only their app's pure modules.
Targets := [].{
	Fuzz : { name : Str, main : Str, property : Str, suite : Str }

	fuzz_targets : List(Fuzz)
	fuzz_targets = [
		{ name: "links", main: "fuzz/links/main.roc", property: "fuzz/links/FuzzLinksProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "file-type", main: "fuzz/file-type/main.roc", property: "fuzz/file-type/FuzzFileTypeProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "base64", main: "fuzz/base64/main.roc", property: "fuzz/base64/FuzzBase64Property.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "crypto", main: "fuzz/crypto/main.roc", property: "fuzz/crypto/FuzzCryptoProperty.roc", suite: "fuzz/suites/FuzzCodecs.roc" },
		{ name: "boot", main: "fuzz/boot/main.roc", property: "fuzz/boot/FuzzBootProperty.roc", suite: "fuzz/suites/FuzzCodecs.roc" },
		{ name: "scm-parse", main: "fuzz/scm-parse/main.roc", property: "fuzz/scm-parse/FuzzScmParseProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "protocol-facts", main: "fuzz/protocol-facts/main.roc", property: "fuzz/protocol-facts/FuzzProtocolFactsProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "service-effects", main: "fuzz/service-effects/main.roc", property: "fuzz/service-effects/FuzzServiceEffectsProperty.roc", suite: "fuzz/service-effects/main.roc" },
		{ name: "shared-answers", main: "fuzz/shared-answers/main.roc", property: "fuzz/shared-answers/FuzzSharedAnswersProperty.roc", suite: "fuzz/shared-answers/main.roc" },
		{ name: "gathered-answers", main: "fuzz/gathered-answers/main.roc", property: "fuzz/gathered-answers/FuzzGatheredAnswersProperty.roc", suite: "fuzz/gathered-answers/main.roc" },
		{ name: "service-wire", main: "fuzz/service-wire/main.roc", property: "fuzz/service-wire/FuzzServiceWireProperty.roc", suite: "fuzz/service-wire/main.roc" },
		{ name: "wire", main: "fuzz/wire/main.roc", property: "fuzz/wire/FuzzWireProperty.roc", suite: "fuzz/suites/FuzzCodecs.roc" },
		{ name: "wire-encode-scaling", main: "fuzz/wire-encode-scaling/main.roc", property: "fuzz/wire-encode-scaling/FuzzWireEncodeScalingProperty.roc", suite: "fuzz/suites/FuzzScalingData.roc" },
		{ name: "turns", main: "fuzz/turns/main.roc", property: "fuzz/turns/FuzzTurnsProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "structure", main: "fuzz/structure/main.roc", property: "fuzz/structure/FuzzStructureProperty.roc", suite: "fuzz/structure/main.roc" },
		{ name: "block-readers", main: "fuzz/block-readers/main.roc", property: "fuzz/block-readers/FuzzBlockReadersProperty.roc", suite: "fuzz/suites/FuzzCodecs.roc" },
		{ name: "branch-templates", main: "fuzz/branch-templates/main.roc", property: "fuzz/branch-templates/FuzzBranchTemplatesProperty.roc", suite: "fuzz/suites/FuzzCodecs.roc" },
		{ name: "edited-fields", main: "fuzz/edited-fields/main.roc", property: "fuzz/edited-fields/FuzzEditedFieldsProperty.roc", suite: "fuzz/suites/FuzzCodecs.roc" },
		{ name: "dom", main: "fuzz/dom/main.roc", property: "fuzz/dom/FuzzDomProperty.roc", suite: "fuzz/suites/FuzzRendering.roc" },
		{ name: "markup", main: "fuzz/markup/main.roc", property: "fuzz/markup/FuzzMarkupProperty.roc", suite: "fuzz/suites/FuzzRendering.roc" },
		{ name: "ingress-phases", main: "fuzz/ingress-phases/main.roc", property: "fuzz/ingress-phases/FuzzIngressPhasesProperty.roc", suite: "fuzz/ingress-phases/main.roc" },
		{ name: "declarations", main: "fuzz/declarations/main.roc", property: "fuzz/declarations/FuzzDeclarationsProperty.roc", suite: "fuzz/declarations/main.roc" },
		{ name: "root-ingress", main: "fuzz/root-ingress/main.roc", property: "fuzz/root-ingress/FuzzRootIngressProperty.roc", suite: "fuzz/root-ingress/main.roc" },
		{ name: "startup-placeholders", main: "fuzz/startup-placeholders/main.roc", property: "fuzz/startup-placeholders/FuzzStartupPlaceholdersProperty.roc", suite: "fuzz/suites/FuzzLifecycle.roc" },
		{ name: "table-view", main: "fuzz/table-view/main.roc", property: "fuzz/table-view/FuzzTableViewProperty.roc", suite: "fuzz/suites/FuzzLifecycle.roc" },
		{ name: "keyed-selection", main: "fuzz/keyed-selection/main.roc", property: "fuzz/keyed-selection/FuzzKeyedSelectionProperty.roc", suite: "fuzz/suites/FuzzLifecycle.roc" },
		{ name: "selectable-table", main: "fuzz/selectable-table/main.roc", property: "fuzz/selectable-table/FuzzSelectableTableProperty.roc", suite: "fuzz/suites/FuzzLifecycle.roc" },
		{ name: "masks", main: "fuzz/masks/main.roc", property: "fuzz/masks/FuzzMasksProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "selection-algebra", main: "fuzz/selection-algebra/main.roc", property: "fuzz/selection-algebra/FuzzSelectionAlgebraProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "ordered-place-matrix", main: "fuzz/ordered-place-matrix/main.roc", property: "fuzz/ordered-place-matrix/FuzzOrderedPlaceMatrixProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "ordered-table-changes", main: "fuzz/ordered-table-changes/main.roc", property: "fuzz/ordered-table-changes/FuzzOrderedTableChangesProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "selected-rows", main: "fuzz/selected-rows/main.roc", property: "fuzz/selected-rows/FuzzSelectedRowsProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "ordered-view", main: "fuzz/ordered-view/main.roc", property: "fuzz/ordered-view/FuzzOrderedViewProperty.roc", suite: "fuzz/suites/FuzzLifecycle.roc" },
		{ name: "selection-gestures", main: "fuzz/selection-gestures/main.roc", property: "fuzz/selection-gestures/FuzzSelectionGesturesProperty.roc", suite: "fuzz/suites/FuzzLifecycle.roc" },
		{ name: "view-ranges", main: "fuzz/view-ranges/main.roc", property: "fuzz/view-ranges/FuzzViewRangesProperty.roc", suite: "fuzz/suites/FuzzLifecycle.roc" },
		{ name: "result-readers", main: "fuzz/result-readers/main.roc", property: "fuzz/result-readers/FuzzResultReadersProperty.roc", suite: "fuzz/suites/FuzzCodecs.roc" },
		{ name: "handoff-wire", main: "fuzz/handoff-wire/main.roc", property: "fuzz/handoff-wire/FuzzHandoffWireProperty.roc", suite: "fuzz/handoff-wire/main.roc" },
		{ name: "port-json", main: "fuzz/port-json/main.roc", property: "fuzz/port-json/FuzzPortJsonProperty.roc", suite: "fuzz/suites/FuzzCodecs.roc" },
		{ name: "url", main: "fuzz/url/main.roc", property: "fuzz/url/FuzzUrlProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "names", main: "fuzz/names/main.roc", property: "fuzz/names/FuzzNamesProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "form-builder", main: "examples/form-builder/fuzz-rules.roc", property: "examples/form-builder/FuzzFormBuilderProperty.roc", suite: "fuzz/suites/FuzzExampleData.roc" },
		{ name: "kanban-board", main: "examples/kanban-board/fuzz-board.roc", property: "examples/kanban-board/FuzzKanbanBoardProperty.roc", suite: "fuzz/suites/FuzzExampleData.roc" },
		{ name: "data-grid", main: "examples/data-grid/fuzz-rows.roc", property: "examples/data-grid/FuzzDataGridProperty.roc", suite: "fuzz/suites/FuzzExampleData.roc" },
		{ name: "markdown-editor", main: "examples/markdown-editor/fuzz-sections.roc", property: "examples/markdown-editor/FuzzMarkdownEditorProperty.roc", suite: "fuzz/suites/FuzzExampleText.roc" },
		{ name: "markdown-html", main: "examples/markdown-editor/fuzz-html.roc", property: "examples/markdown-editor/FuzzMarkdownHtmlProperty.roc", suite: "fuzz/suites/FuzzExampleText.roc" },
		{ name: "conduit", main: "examples/conduit/fuzz-routes.roc", property: "examples/conduit/FuzzConduitProperty.roc", suite: "fuzz/suites/FuzzExampleText.roc" },
		{ name: "field-notes", main: "examples/field-notes/fuzz-outbox.roc", property: "examples/field-notes/FuzzFieldNotesProperty.roc", suite: "fuzz/suites/FuzzExampleText.roc" },
		{ name: "spreadsheet-lite", main: "examples/spreadsheet-lite/fuzz-formulas.roc", property: "examples/spreadsheet-lite/FuzzSpreadsheetLiteProperty.roc", suite: "fuzz/suites/FuzzExampleData.roc" },
		{ name: "fx-channel", main: "tests/apps/effects/fuzz-channel.roc", property: "tests/apps/effects/FuzzFxChannelProperty.roc", suite: "fuzz/suites/FuzzLifecycle.roc" },
		{ name: "controls", main: "tests/apps/controls/fuzz-controls.roc", property: "tests/apps/controls/FuzzControlsProperty.roc", suite: "fuzz/suites/FuzzLifecycle.roc" },
		{ name: "csv-converter", main: "examples/csv-converter/fuzz-csv.roc", property: "examples/csv-converter/FuzzCsvConverterProperty.roc", suite: "fuzz/suites/FuzzExampleText.roc" },
		{ name: "log-explorer", main: "examples/log-explorer/fuzz-index.roc", property: "examples/log-explorer/FuzzLogExplorerProperty.roc", suite: "fuzz/suites/FuzzExampleData.roc" },
		{ name: "log-scroll-map", main: "examples/log-explorer/fuzz-scroll-map.roc", property: "examples/log-explorer/FuzzLogScrollMapProperty.roc", suite: "fuzz/suites/FuzzExampleData.roc" },
		{ name: "table-changes", main: "fuzz/table-changes/main.roc", property: "fuzz/table-changes/FuzzTableChangesProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "table-write-matrix", main: "fuzz/table-write-matrix/main.roc", property: "fuzz/table-write-matrix/FuzzTableWriteMatrixProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "row-mount-scaling", main: "fuzz/row-mount-scaling/main.roc", property: "fuzz/row-mount-scaling/FuzzRowMountScalingProperty.roc", suite: "fuzz/suites/FuzzScalingViews.roc" },
		{ name: "table-write-scaling", main: "fuzz/table-write-scaling/main.roc", property: "fuzz/table-write-scaling/FuzzTableWriteScalingProperty.roc", suite: "fuzz/suites/FuzzScalingData.roc" },
		{ name: "table-walk-scaling", main: "fuzz/table-walk-scaling/main.roc", property: "fuzz/table-walk-scaling/FuzzTableWalkScalingProperty.roc", suite: "fuzz/suites/FuzzScalingData.roc" },
		{ name: "table-versions", main: "fuzz/table-versions/main.roc", property: "fuzz/table-versions/FuzzTableVersionsProperty.roc", suite: "fuzz/suites/FuzzScalingData.roc" },
		{ name: "update-values", main: "fuzz/update-values/main.roc", property: "fuzz/update-values/FuzzUpdateValuesProperty.roc", suite: "fuzz/suites/FuzzScalingData.roc" },
		{ name: "follow-scaling", main: "fuzz/follow-scaling/main.roc", property: "fuzz/follow-scaling/FuzzFollowScalingProperty.roc", suite: "fuzz/suites/FuzzScalingData.roc" },
		{ name: "settle-scaling", main: "fuzz/settle-scaling/main.roc", property: "fuzz/settle-scaling/FuzzSettleScalingProperty.roc", suite: "fuzz/suites/FuzzScalingData.roc" },
		{ name: "oracle-scaling", main: "fuzz/oracle-scaling/main.roc", property: "fuzz/oracle-scaling/FuzzOracleScalingProperty.roc", suite: "fuzz/suites/FuzzScalingData.roc" },
		{ name: "keyed-turn-scaling", main: "fuzz/keyed-turn-scaling/main.roc", property: "fuzz/keyed-turn-scaling/FuzzKeyedTurnScalingProperty.roc", suite: "fuzz/suites/FuzzScalingTurns.roc" },
		{ name: "ordered-write-scaling", main: "fuzz/ordered-write-scaling/main.roc", property: "fuzz/ordered-write-scaling/FuzzOrderedWriteScalingProperty.roc", suite: "fuzz/suites/FuzzScalingData.roc" },
		{ name: "ordered-turn-scaling", main: "fuzz/ordered-turn-scaling/main.roc", property: "fuzz/ordered-turn-scaling/FuzzOrderedTurnScalingProperty.roc", suite: "fuzz/suites/FuzzScalingTurns.roc" },
		{ name: "cell-turn-scaling", main: "fuzz/cell-turn-scaling/main.roc", property: "fuzz/cell-turn-scaling/FuzzCellTurnScalingProperty.roc", suite: "fuzz/suites/FuzzScalingTurns.roc" },
		{ name: "view-window-scaling", main: "fuzz/view-window-scaling/main.roc", property: "fuzz/view-window-scaling/FuzzViewWindowScalingProperty.roc", suite: "fuzz/suites/FuzzScalingViews.roc" },
		{ name: "view-query-scaling", main: "fuzz/view-query-scaling/main.roc", property: "fuzz/view-query-scaling/FuzzViewQueryScalingProperty.roc", suite: "fuzz/suites/FuzzScalingViews.roc" },
		{ name: "view-selection-scaling", main: "fuzz/view-selection-scaling/main.roc", property: "fuzz/view-selection-scaling/FuzzViewSelectionScalingProperty.roc", suite: "fuzz/suites/FuzzScalingViews.roc" },
		{ name: "replaced-turn-scaling", main: "fuzz/replaced-turn-scaling/main.roc", property: "fuzz/replaced-turn-scaling/FuzzReplacedTurnScalingProperty.roc", suite: "fuzz/suites/FuzzScalingTurns.roc" },
		{ name: "table-reclaim-scaling", main: "fuzz/table-reclaim-scaling/main.roc", property: "fuzz/table-reclaim-scaling/FuzzTableReclaimScalingProperty.roc", suite: "fuzz/suites/FuzzScalingViews.roc" },
		{ name: "effects-scaling", main: "fuzz/effects-scaling/main.roc", property: "fuzz/effects-scaling/FuzzEffectsScalingProperty.roc", suite: "fuzz/suites/FuzzScalingTurns.roc" },
		{ name: "port-json-scaling", main: "fuzz/port-json-scaling/main.roc", property: "fuzz/port-json-scaling/FuzzPortJsonScalingProperty.roc", suite: "fuzz/suites/FuzzScalingData.roc" },
		{ name: "boot-scaling", main: "fuzz/boot-scaling/main.roc", property: "fuzz/boot-scaling/FuzzBootScalingProperty.roc", suite: "fuzz/suites/FuzzScalingTurns.roc" },
		{ name: "each-turn-scaling", main: "fuzz/each-turn-scaling/main.roc", property: "fuzz/each-turn-scaling/FuzzEachTurnScalingProperty.roc", suite: "fuzz/suites/FuzzScalingViews.roc" },
		{ name: "dispose-scaling", main: "fuzz/dispose-scaling/main.roc", property: "fuzz/dispose-scaling/FuzzDisposeScalingProperty.roc", suite: "fuzz/suites/FuzzScalingViews.roc" },
		{ name: "document-key-scaling", main: "fuzz/document-key-scaling/main.roc", property: "fuzz/document-key-scaling/FuzzDocumentKeyScalingProperty.roc", suite: "fuzz/suites/FuzzScalingTurns.roc" },
		{ name: "mount-cost", main: "fuzz/mount-cost/main.roc", property: "fuzz/mount-cost/FuzzMountCostProperty.roc", suite: "fuzz/suites/FuzzScalingViews.roc" },
		{ name: "row-cost", main: "fuzz/row-cost/main.roc", property: "fuzz/row-cost/FuzzRowCostProperty.roc", suite: "fuzz/suites/FuzzScalingViews.roc" },
		{ name: "turn-cost", main: "fuzz/turn-cost/main.roc", property: "fuzz/turn-cost/FuzzTurnCostProperty.roc", suite: "fuzz/suites/FuzzScalingTurns.roc" },
		{ name: "row-width-scaling", main: "fuzz/row-width-scaling/main.roc", property: "fuzz/row-width-scaling/FuzzRowWidthScalingProperty.roc", suite: "fuzz/suites/FuzzScalingViews.roc" },
		{ name: "view-follow", main: "fuzz/view-follow/main.roc", property: "fuzz/view-follow/FuzzViewFollowProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "fx-admission", main: "fuzz/fx-admission/main.roc", property: "fuzz/fx-admission/FuzzFxAdmissionProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "fx-core", main: "fuzz/fx-core/main.roc", property: "fuzz/fx-core/FuzzFxCoreProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "reconcile", main: "fuzz/reconcile/main.roc", property: "fuzz/reconcile/FuzzReconcileProperty.roc", suite: "fuzz/suites/FuzzSyntax.roc" },
		{ name: "million-row-explorer-aggregates", main: "examples/million-row-explorer/fuzz-aggregates.roc", property: "examples/million-row-explorer/FuzzMillionRowExplorerAggregatesProperty.roc", suite: "fuzz/suites/FuzzExampleData.roc" },
	]

	## How a suite is lowered when it is built at speed: `Specialized`, which
	## is what the compiler does by itself, or `General`, the `--specialize=no`
	## that an app ships with. A development or size build is always general.
	Lowering : [Specialized, General]

	Suite : { main : Str, lowering : Lowering }

	## The suites whose lowering is chosen. Every other suite is `Specialized`.
	## `contributing.md` ("What runs where") says why, and what is then not
	## covered.
	chosen_lowerings : List(Suite)
	chosen_lowerings = [
		{ main: "fuzz/structure/main.roc", lowering: General },
	]

	lowering_of : List(Suite), Str -> Lowering
	lowering_of = |chosen, main| match chosen.find_first(|suite| suite.main == main) {
		Ok(suite) => suite.lowering
		Err(_) => Specialized
	}

	## One compiler job for each selected suite, in first-member order. Members
	## keep their own inventory, reports and accounting; only the build is shared.
	suite_builds : List(Fuzz) -> List(Fuzz)
	suite_builds = |members| members.fold(
		[],
		|known, member|
			if known.any(|suite| suite.main == member.suite) {
				known
			} else {
				known.append({ name: member.suite.drop_suffix(".roc"), main: member.suite, property: member.suite, suite: member.suite })
			},
	)

	## An executable must expose exactly its registered members, even when a
	## command selects just one. A missing or extra member is a broken suite.
	suite_inventory_problems : List(Str), I32, Str -> List(Str)
	suite_inventory_problems = |expected, code, output| {
		actual = output.trim().split_on("\n").drop_if(Str.is_empty)
		if code != 0 or actual.sort_with(SpecSuite.compare_str) != expected.sort_with(SpecSuite.compare_str) {
			["fuzz suite inventory mismatch: expected ${Str.inspect(expected)}, got exit ${code.to_str()} ${Str.inspect(actual)}"]
		} else {
			[]
		}
	}

	## Check the published host's inventory after each successful new build.
	## Never reuse an old executable or infer membership from a passed message.
	check_suite_builds! : SpecSuite.Options, List(Fuzz), List({ code : I32, output : Str }), Bool => Try(List({ code : I32, output : Str }), _)
	check_suite_builds! = |o, suites, built, plain| {
		var $results = []
		for (suite, result) in List.map2(suites, built, |suite, result| (suite, result)) {
			executable = if plain {
				Targets.smoke_exe_of(o, suite)
			} else {
				Targets.exe_of(o, suite)
			}
			if result.code != 0 {
				$results = $results.append(result)
			} else if !(Path.exists!(Path.utf8(executable))?) {
				$results = $results.append({ code: 1, output: "${result.output}\nfuzz compiler produced no suite executable" })
			} else {
				inventory = Proc.output!({ program: executable, args: ["--list-targets"], cwd: o.root })?
				expected = Targets.fuzz_targets.keep_if(|member| member.suite == suite.main).map(|member| member.name)
				problems = Targets.suite_inventory_problems(expected, inventory.code, Str.from_utf8_lossy(inventory.stdout))
				$results = $results.append({
					code: if problems.is_empty() {
						0
					} else {
						1
					},
					output: Str.join_with([result.output].concat(problems), "\n"),
				})
			}
		}
		Ok($results)
	}

	## A member's private package manifest, kept beside its source and models.
	package_of : Fuzz -> Str
	package_of = |member| "${Str.join_with(member.main.split_on("/").drop_last(1), "/")}/fuzz-package.roc"

	## Exact compiler compatibility is shared with the CLI and Node drivers:
	## a `native-fuzz` row of `cli/compiler-profiles.tsv` names a compiler
	## whose speed build of a fuzz target cannot be used. Every run asks for
	## speed but `fuzz-smoke -- --dev`, which asks for a development build.
	fuzz_opt : SpecSuite.Options -> Str
	fuzz_opt = |o| CompilerProfile.effective({ compiler: o.nightly, target: "native-fuzz", requested: o.fuzz_opt })

	## A suite's own build, by the label `Scaling.lowerings` gives it, and the
	## flags that select it.
	fuzz_build : SpecSuite.Options, Str -> Scaling.Lowering
	fuzz_build = |o, main| Targets.build_of(Targets.fuzz_opt(o), Targets.lowering_of(Targets.chosen_lowerings, main))

	build_of : Str, Lowering -> Scaling.Lowering
	build_of = |opt, lowering| {
		label = if (opt == "speed" and lowering == General) "speed-specialize-no" else opt
		Scaling.lowerings.find_first(|build| build.label == label) ?? crash "no lowering is named ${label}"
	}

	## The profile a report carries. It names the build, so a report never
	## stands for another one.
	fuzz_profile : SpecSuite.Options, Str -> Str
	fuzz_profile = |o, main| {
		{ label, .. } = Targets.fuzz_build(o, main)
		if label == "speed" {
			"fixed-examples-plain"
		} else {
			"fixed-examples-plain-${label}"
		}
	}

	fuzz_notice! : SpecSuite.Options => {}
	fuzz_notice! = |o| {
		notice = CompilerProfile.notice({ compiler: o.nightly, target: "native-fuzz", requested: o.fuzz_opt })
		if !notice.is_empty() {
			Proc.note!(notice)
		}
	}

	## The directories a fuzz target may live in.
	target_dirs : List(Str)
	target_dirs = ["fuzz", "examples", "tests"]

	## Whether a Roc file is a fuzz target, from its path and its text: a
	## `main.roc` one directory below `fuzz/`, a file named `fuzz-<subject>.roc`,
	## a suite app in fuzz/suites, or an app with a roc-star release in its
	## opening lines.
	is_target : Str, Str -> Bool
	is_target = |path, text| {
		first = text.split_on("\n").find_first(|line| !line.trim().is_empty() and !line.trim().starts_with("#")) ?? ""
		if path.ends_with("/fuzz-package.roc") and first.starts_with("package ") {
			return False
		}
		parts = path.split_on("/")
		name = parts.last() ?? path
		under_fuzz = parts.len() == 3 and parts.first() == Ok("fuzz") and name == "main.roc"
		under_suites = parts.len() == 3 and parts.first() == Ok("fuzz") and parts.get(1) == Ok("suites") and first.starts_with("app ")
		header = text.split_on("\n").take_first(4)
		under_fuzz or under_suites or (name.starts_with("fuzz-") and name.ends_with(".roc")) or header.any(|line| line.contains("/roc-star/releases/download/"))
	}

	## A fuzz target in the tree that no task builds or replays, with the
	## reason, which `check` prints as a `SKIP` line every time it runs. This
	## is the only way to leave a target out: a target file that is neither
	## here nor in `fuzz_targets` fails `check`.
	Skipped : { main : Str, reason : Str }

	fuzz_skipped : List(Skipped)
	fuzz_skipped = []

	## Roc-star apps of `bench` workloads, which the local `scaling` task
	## builds and runs (`Scaling.suite`); no fuzz task builds them, and
	## `fuzz_expects!` tests them so they keep compiling.
	bench_suites : List(Str)
	bench_suites = [Scaling.suite]

	## Shared fuzz-only helper packages under `fuzz/` that targets and bench
	## suites import, which may name `main-fuzz.roc`.
	fuzz_helpers : List(Str)
	fuzz_helpers = ["fuzz/scaling-harness/fuzz-package.roc"]

	## The `SKIP` line printed for a target left out.
	skip_line : Skipped -> Str
	skip_line = |{ main, reason }| "SKIP fuzz target ${main}: ${reason}"

	## Every way the registry and the tree disagree: a target file neither
	## listed, skipped nor a bench suite, a registered app that is not a target in
	## the tree, a file both listed and skipped, a skip without a reason, and
	## any name or file listed twice. Any other task that accounts for fuzz
	## targets uses this same comparison.
	registry_problems : List(Fuzz), List(Skipped), List(Str), List(Str) -> List(Str)
	registry_problems = |listed, skipped, benches, found| {
		mains = listed.map(|t| t.main)
		names = listed.map(|t| t.name)
		skips = skipped.map(|t| t.main)
		known = mains.concat(skips)
		shared_suites = Targets.suite_builds(listed).map(|suite| suite.main).drop_if(|main| known.contains(main))
		registered_apps = known.concat(shared_suites).concat(benches)
		unlisted = found.keep_if(|f| !registered_apps.contains(f)).map(|f| "${f} is a fuzz target that neither Targets.fuzz_targets lists nor Targets.fuzz_skipped skips with a reason, so no task builds or replays it")
		gone = registered_apps.keep_if(|m| !found.contains(m)).map(|m| "the Targets registry names ${m}, which is not a fuzz target in the tree")
		both = skips.keep_if(|m| mains.contains(m)).map(|m| "${m} is both listed in Targets.fuzz_targets and skipped in Targets.fuzz_skipped")
		reasonless = skipped.keep_if(|t| t.reason.trim() == "").map(|t| "Targets.fuzz_skipped skips ${t.main} without a reason")
		twice = |list, what| list.keep_if(|x| list.keep_if(|y| y == x).len() > 1).fold([], |acc, x| if (acc.contains(x)) acc else acc.append(x)).map(|x| "the Targets registry names the ${what} ${x} more than once")
		unlisted.concat(gone).concat(both).concat(reasonless).concat(twice(names, "name")).concat(twice(known, "file"))
	}

	## The `check` stage over the tree: every fuzz target is listed or skipped
	## with a printed reason, and everything the registry names exists.
	registry! : () => Try(List(Str), _)
	registry! = || {
		var $found = []
		for dir in Targets.target_dirs {
			for file in SpecSuite.files_under!(dir, ".roc")? {
				if Targets.is_target(file, Path.read_utf8!(Path.utf8(file))?) {
					$found = $found.append(file)
				}
			}
		}
		for skip in Targets.fuzz_skipped {
			Proc.note!(Targets.skip_line(skip))
		}
		Ok(Targets.registry_problems(Targets.fuzz_targets, Targets.fuzz_skipped, Targets.bench_suites, $found))
	}

	## Run the top-level `expect`s of every registered fuzz target with
	## `roc test`: a target's own pure tests (its model, its saved seeds
	## against independent bytes) are no replay's business, since a build
	## and replay of the target runs its examples, not its `expect`s. Each
	## suite root imports every selected member's unchanged tests, including
	## model and saved-byte tests. Shared imports are tested once per suite.
	fuzz_expects! : SpecSuite.Options => Try(List(Str), _)
	fuzz_expects! = |o| {
		suites = Targets.suite_builds(Targets.fuzz_targets).concat(Targets.bench_suites.map(|main| { name: main.drop_suffix(".roc"), main, property: main, suite: main }))
		cache = CompilerProfile.build_cache(o.nightly).flags
		results = Proc.parallel!(suites.map(|suite| { program: o.compiler, args: ["test"].concat(cache).append(suite.main), cwd: o.root }), Proc.compiler_jobs!(FuzzTarget)?)?
		Ok(
			List.map2(
				suites,
				results,
				|suite, result| if result.code == 0 {
					[]
				} else {
					["roc test ${suite.main} failed: ${result.output.trim()}"]
				},
			).join(),
		)
	}

	## Where a target's executable is built.
	exe_of : SpecSuite.Options, Fuzz -> Str
	exe_of = |o, member| "${o.build_dir}/fuzz-suites/${member.suite.drop_suffix(".roc")}/target"

	## Build each selected suite once with coverage instrumentation. Optimized
	## profiles use LLVM; the exact-version compatibility policy can select size
	## instead of speed. A failed suite build fails every selected member in it,
	## and independent suites are still built.
	build_fuzz_all! : SpecSuite.Options, List(Fuzz) => Try(List({ name : Str, problems : List(Str) }), _)
	build_fuzz_all! = |o, fuzzes| {
		Targets.fuzz_notice!(o)
		suites = Targets.suite_builds(fuzzes)
		for member in fuzzes {
			SpecSuite.fresh_dir!("${o.build_dir}/fuzz/${member.name}")?
		}
		var $jobs = []
		for suite in suites {
			SpecSuite.fresh_dir!("${o.build_dir}/fuzz-suites/${suite.name}")?
			$jobs = $jobs.append({ program: o.compiler, args: ["build", "--fuzz"].concat(Targets.fuzz_build(o, suite.main).flags).concat(["--timings", suite.main, "--output=${Targets.exe_of(o, suite)}"]), cwd: o.root })
		}
		raw_results = Proc.parallel!($jobs, Proc.compiler_jobs!(FuzzTarget)?)?
		results = Targets.check_suite_builds!(o, suites, raw_results, False)?
		Ok(
			fuzzes.map(
				|member| {
					index = suites.find_first_index(|suite| suite.main == member.suite) ?? crash "fuzz suite missing compiler job"
					result = results.get(index) ?? crash "fuzz suite missing compiler result"
					{
						name: member.name,
						problems: if result.code == 0 {
							[]
						} else {
							["fuzz ${member.name}: suite ${member.suite} build exited ${result.code.to_str()}: ${result.output.trim()}"]
						},
					}
				},
			),
		)
	}

	check_job : SpecSuite.Options, Fuzz -> Proc.Job
	check_job = |o, t| { program: Targets.exe_of(o, t), args: ["--target=${t.name}", "check", "--timeout=1800"], cwd: "${o.build_dir}/fuzz/${t.name}" }

	## A target's check, judged: a finding (a failed property, a leak, a soak
	## cycle that does not return to flat live bytes) is a problem. Exact
	## allocation counts are not compared: there are no committed baselines.
	judge : Str, I32, Str -> List(Str)
	judge = |name, code, out|
		if code != 0 or !out.contains("${name}: passed") {
			["fuzz ${name}: ${out.trim()}"]
		} else {
			[]
		}

	## Build every target instrumented, then check the declared examples and
	## saved regressions of each one that built, in parallel (the checks are
	## independent processes). One outcome per target: the failed builds',
	## then the checks'; `FuzzPlan.account` holds a run to exactly one each.
	fuzz_check_all! : SpecSuite.Options, List(Fuzz) => Try(List({ name : Str, problems : List(Str) }), _)
	fuzz_check_all! = |o, fuzzes| {
		built = Targets.build_fuzz_all!(o, fuzzes)?
		ready = List.map2(fuzzes, built, |t, b| (t, b)).keep_if(|(_, b)| b.problems.is_empty()).map(|(t, _)| t)
		results = Proc.parallel!(ready.map(|t| Targets.check_job(o, t)), Proc.cpus!())?
		checked = List.map2(ready, results, |t, r| { name: t.name, problems: Targets.judge(t.name, r.code, r.output) })
		Ok(built.keep_if(|b| !b.problems.is_empty()).concat(checked))
	}

	## The explicit fixed-example lane has its own executables. Campaigns and
	## covered checks continue to use exe_of and never consult this directory.
	smoke_exe_of : SpecSuite.Options, Fuzz -> Str
	smoke_exe_of = |o, member| "${o.build_dir}/fuzz-smoke-suites/${member.suite.drop_suffix(".roc")}/target"

	## A plain optimized build of the actual suite app. This job is separate
	## from covered build_fuzz_all!; it never supplies a campaign.
	smoke_build_job : SpecSuite.Options, Fuzz -> Proc.Job
	smoke_build_job = |o, t| {
		args = ["build"].concat(Targets.fuzz_build(o, t.suite).flags).concat(CompilerProfile.build_cache(o.nightly).flags).concat(["--timings", t.suite, "--output=${Targets.smoke_exe_of(o, t)}"])
		{ program: o.compiler, args, cwd: o.root }
	}

	## Build the suites of the selected targets without coverage, each once.
	## A target whose suite did not build is an outcome; the others are ready.
	smoke_builds! : SpecSuite.Options, List(Fuzz) => Try({ outcomes : List({ name : Str, problems : List(Str) }), ready : List(Fuzz), elapsed : _ }, _)
	smoke_builds! = |o, fuzzes| {
		for target in fuzzes {
			SpecSuite.fresh_dir!("${o.build_dir}/fuzz-smoke/${target.name}")?
		}
		Targets.fuzz_notice!(o)
		suites = Targets.suite_builds(fuzzes)
		for suite in suites {
			SpecSuite.fresh_dir!("${o.build_dir}/fuzz-smoke-suites/${suite.name}")?
			own = Targets.fuzz_build(o, suite.main)
			if own.label == "speed-specialize-no" {
				Proc.note!("== fuzz-smoke ${suite.main}: ${Str.join_with(own.flags, " ")}, so no result of it is for a specialized build")
			}
		}
		build_start = Monotonic.now!()
		raw_suites = Proc.parallel!(suites.map(|suite| Targets.smoke_build_job(o, suite)), Proc.compiler_jobs!(FuzzTarget)?)?
		built_suites = Targets.check_suite_builds!(o, suites, raw_suites, True)?
		built = fuzzes.map(
			|member| {
				index = suites.find_first_index(|suite| suite.main == member.suite) ?? crash "fuzz smoke suite missing compiler job"
				built_suites.get(index) ?? crash "fuzz smoke suite missing compiler result"
			},
		)
		build_elapsed = build_start.elapsed!()
		Proc.note!("== fuzz-smoke compiler batch: ${build_elapsed.to_str()}")
		var $outcomes = []
		var $ready = []
		for outcome in List.map2(fuzzes, built, |target, result| { target, code: result.code, output: result.output }) {
			dir = "${o.build_dir}/fuzz-smoke/${outcome.target.name}"
			Path.write_utf8!(Path.utf8("${dir}/build.log"), outcome.output)?
			if outcome.code != 0 {
				$outcomes = $outcomes.append({ name: outcome.target.name, problems: ["fuzz smoke ${outcome.target.name}: compiler/linker exited ${outcome.code.to_str()}; see ${dir}/build.log"] })
			} else if !(Path.exists!(Path.utf8(Targets.smoke_exe_of(o, outcome.target)))?) {
				$outcomes = $outcomes.append({ name: outcome.target.name, problems: ["fuzz smoke ${outcome.target.name}: compiler produced no executable"] })
			} else {
				$ready = $ready.append(outcome.target)
			}
		}
		Ok({ outcomes: $outcomes, ready: $ready, elapsed: build_elapsed })
	}

	## Check every declared example of each selected target. A failed build
	## result blocks only its own replay; other built targets are checked.
	## One outcome per target: the failed builds', then the replays'.
	## Process spawn/poll and filesystem errors remain fatal batch errors,
	## as in Proc.parallel!. Durable reports, saved input
	## hashes, traces and outer allocation balance are judged by one helper.
	## Compiler and replay batch wall times are reported separately; neither
	## is a per-target timing when the scheduler admits several processes.
	fuzz_smoke_all! : SpecSuite.Options, List(Fuzz) => Try(List({ name : Str, problems : List(Str) }), _)
	fuzz_smoke_all! = |o, fuzzes| {
		if fuzzes.is_empty() {
			return Err(NoFuzzTargets)
		}
		{ outcomes: unbuilt, ready, elapsed: build_elapsed } = Targets.smoke_builds!(o, fuzzes)?
		check_start = Monotonic.now!()
		checked = Proc.parallel!(
			ready.map(|target| { program: Targets.smoke_exe_of(o, target), args: ["--target=${target.name}", "check", "--timeout=1800", "--profile=${Targets.fuzz_profile(o, target.suite)}", "--report-dir=${o.build_dir}/fuzz-smoke/${target.name}/report"], cwd: "${o.build_dir}/fuzz-smoke/${target.name}" }),
			Proc.cpus!(),
		)?
		check_elapsed = check_start.elapsed!()
		Proc.note!("== fuzz-smoke fixed replay batch: ${check_elapsed.to_str()}")
		var $judges = []
		var $known = []
		for outcome in List.map2(ready, checked, |target, result| { target, code: result.code, output: result.output }) {
			dir = "${o.build_dir}/fuzz-smoke/${outcome.target.name}"
			Path.write_utf8!(Path.utf8("${dir}/check.log"), outcome.output)?
			build = Targets.smoke_build_job(o, outcome.target)
			# A scaling gate a known compiler defect fails in this build is
			# judged against that defect (`Scaling.judge_check`) rather than
			# held to a clean report.
			own = Targets.fuzz_build(o, outcome.target.suite).label
			known = Scaling.expected_for_member(Scaling.known_defects, { compiler: o.nightly, suite: outcome.target.suite, lowering: own, member: outcome.target.name })
			if !known.is_empty() {
				verdict = Targets.judge_known!(outcome.target.name, "${own}, ${o.nightly}", outcome.code, "${dir}/report", known)?
				$known = $known.append({ name: outcome.target.name, problems: verdict })
			} else {
				$judges = $judges.append({
					program: o.node,
					args: [
						"tests/fuzz/check-report.mjs",
						"--report-dir",
						"${dir}/report",
						"--target",
						outcome.target.name,
						"--member-entry",
						outcome.target.property,
						"--profile",
						Targets.fuzz_profile(o, outcome.target.suite),
						"--requested",
						Targets.build_of(o.fuzz_opt, Targets.lowering_of(Targets.chosen_lowerings, outcome.target.suite)).label,
						"--binary",
						Targets.smoke_exe_of(o, outcome.target),
						"--build-exit",
						"0",
						"--check-exit",
						outcome.code.to_str(),
						"--build-log",
						"${dir}/build.log",
						"--check-log",
						"${dir}/check.log",
						"--compiler-version",
						o.nightly,
						"--build-cwd",
						o.root,
						"--build-batch-ns",
						build_elapsed.to_nanos().to_str(),
						"--check-batch-ns",
						check_elapsed.to_nanos().to_str(),
						"--build-command",
						build.program,
					].concat(build.args),
					cwd: o.root,
				})
			}
		}
		judged = Proc.parallel!($judges, Proc.cpus!())?
		var $outcomes = unbuilt.concat($known)
		for outcome in List.map2(ready.drop_if(|t| $known.any(|k| k.name == t.name)), judged, |target, result| { target, code: result.code, output: result.output }) {
			$outcomes = $outcomes.append({ name: outcome.target.name, problems: if (outcome.code == 0) [] else ["fuzz smoke ${outcome.target.name}: ${outcome.output.trim()}; see ${o.build_dir}/fuzz-smoke/${outcome.target.name}"] })
		}
		mounted = Targets.mount_problems!(ready.map(|target| { name: target.name, label: Targets.fuzz_build(o, target.suite).label, report: "${o.build_dir}/fuzz-smoke/${target.name}/report" }), o.nightly)
		lowered = Targets.lowered_replays!(o, fuzzes)?.concat(mounted)
		Ok($outcomes.map(|outcome| { ..outcome, problems: outcome.problems.concat(lowered.keep_if(|l| l.name == outcome.name).map(|l| l.problems).join()) }))
	}

	## Suites whose fixed examples `fuzz-smoke` also replays on builds in
	## these lowerings, but for the one its own profile is. Their members are
	## allocation-scaling gates: a lost hold on a column, the route list or
	## a table's rows has shown under Boxy (`--specialize=no`, the default
	## of the development and shipping builds) and not in a specialized
	## build, so each must pass in every lowering an app may ship
	## (roc-lang/roc#13624).
	lowered_suites : List({ suite : Str, builds : List({ label : Str, flags : List(Str) }) })
	lowered_suites = Scaling.gates.map(|suite| { suite, builds: Scaling.lowerings })

	## Build each selected member's lowered suite once per lowering and
	## replay the member's fixed examples on each build. A failed build, or
	## a replay that does not pass, is a problem of the member; the profile
	## its own replay used is still judged by `fuzz_smoke_all!`. A run that
	## asked for a development build replays that build alone, and says so.
	lowered_replays! : SpecSuite.Options, List(Fuzz) => Try(List({ name : Str, problems : List(Str) }), _)
	lowered_replays! = |o, fuzzes| {
		if o.fuzz_opt == "dev" {
			for entry in Targets.lowered_suites.keep_if(|entry| fuzzes.any(|member| member.suite == entry.suite)) {
				Proc.note!("SKIP ${entry.suite} (${Str.join_with(entry.builds.map(|build| build.label).drop_if(|label| label == "dev"), ", ")}): --dev replays the development build alone; CI replays every lowering")
			}
			return Ok([])
		}
		var $builds = []
		for entry in Targets.lowered_suites {
			if fuzzes.any(|member| member.suite == entry.suite) {
				suite_dir = "${o.build_dir}/fuzz-lowered/${entry.suite.drop_suffix(".roc")}"
				for build in entry.builds {
					if build.label == Targets.fuzz_build(o, entry.suite).label {
						# The suite's own build is this one, and is judged by
						# `fuzz_smoke_all!`.
						{}
					} else if build.label == "speed" and Targets.fuzz_opt(o) != "speed" {
						Proc.note!("SKIP ${entry.suite} (speed) on ${o.nightly}: native-fuzz profile substitutes --opt=${Targets.fuzz_opt(o)}")
					} else {
						SpecSuite.fresh_dir!("${suite_dir}/${build.label}")?
						$builds = $builds.append({ suite: entry.suite, label: build.label, exe: "${suite_dir}/${build.label}/target", job: { program: o.compiler, args: ["build"].concat(build.flags).concat(CompilerProfile.build_cache(o.nightly).flags).concat(["--timings", entry.suite, "--output=${suite_dir}/${build.label}/target"]), cwd: o.root } })
					}
				}
			}
		}
		if $builds.is_empty() {
			return Ok([])
		}
		built = Proc.parallel!($builds.map(|b| b.job), Proc.compiler_jobs!(FuzzTarget)?)?
		var $problems = []
		var $replays = []
		for (b, result) in List.map2($builds, built, |b, result| (b, result)) {
			for member in fuzzes.keep_if(|m| m.suite == b.suite) {
				if result.code != 0 {
					$problems = $problems.append({ name: member.name, problems: ["fuzz smoke ${member.name} (${b.label}): suite build exited ${result.code.to_str()}: ${result.output.trim()}"] })
				} else {
					dir = "${o.build_dir}/fuzz-lowered/${member.name}/${b.label}"
					SpecSuite.fresh_dir!(dir)?
					$replays = $replays.append({ name: member.name, suite: member.suite, label: b.label, report: "${dir}/report", job: { program: b.exe, args: ["--target=${member.name}", "check", "--timeout=1800", "--report-dir=${dir}/report"], cwd: dir } })
				}
			}
		}
		checked = Proc.parallel!($replays.map(|r| r.job), Proc.cpus!())?
		for (r, result) in List.map2($replays, checked, |r, result| (r, result)) {
			Proc.note!("== fuzz-smoke ${r.name} (${r.label}): exit ${result.code.to_str()}")
			known = Scaling.expected_for_member(Scaling.known_defects, { compiler: o.nightly, suite: r.suite, lowering: r.label, member: r.name })
			found = if known.is_empty() {
				Targets.judge("${r.name}", result.code, result.output).map(|p| "${p} (${r.label})")
			} else {
				Targets.judge_known!(r.name, "${r.label}, ${o.nightly}", result.code, r.report, known)?
			}
			$problems = $problems.append({ name: r.name, problems: found })
		}
		Ok($problems.concat(Targets.mount_problems!($replays.map(|r| { name: r.name, label: r.label, report: r.report }), o.nightly)))
	}

	## Judge what a view costs to mount in each build that ran the
	## `mount-cost`, `row-cost` or `turn-cost` gate, printing each part's cost
	## beside its limit (`Scaling.judge_mount`).
	mount_problems! : List({ name : Str, label : Str, report : Str }), Str => List({ name : Str, problems : List(Str) })
	mount_problems! = |replays, compiler| {
		var $found = []
		for { name, label, report } in replays {
			if Scaling.mount_limits.any(|limit| limit.gate == name) {
				json = Path.read_utf8!(Path.utf8("${report}/report.json")) ?? ""
				verdict = Scaling.judge_mount({ gate: name, lowering: label, build: "${label}, ${compiler}", report: json })
				for note in verdict.notes {
					Proc.note!(note)
				}
				$found = $found.append({ name, problems: verdict.problems })
			}
		}
		$found
	}

	## Judge a scaling gate's replay against the known compiler defects of
	## its build, printing an `XFAIL` line for each expected failure; the
	## problems are the failures no defect explains and the defects that no
	## longer show.
	judge_known! : Str, Str, I32, Str, List({ subject : Str, excuses : Scaling.Excuse, defect : Str }) => Try(List(Str), _)
	judge_known! = |member, build, code, report, known| {
		log = Path.read_utf8!(Path.utf8("${report}/run.log")) ?? ""
		json = Path.read_utf8!(Path.utf8("${report}/report.json")) ?? ""
		verdict = Scaling.judge_check({ member, build, code, log, report: json, known })
		for note in verdict.notes {
			Proc.note!(note)
		}
		Ok(verdict.problems)
	}

	browser! : SpecSuite.Options, Str, List(Str) => Try(List(Str), _)
	browser! = |o, script, args| {
		code = Proc.status!({ program: o.node, args: ["tests/browser/${script}", "--runtime", SpecSuite.runtime, "--chrome", o.chrome].concat(args), cwd: o.root })?
		Ok(if (code == 0) [] else ["${script} ${Str.join_with(args, " ")} failed (exit ${code.to_str()})"])
	}

	## Exercise the monitor's bounded aggregation and environment facts, including
	## time-zone probes in UTC and Sydney, the documented port handlers
	## with bounded queues and browser-resource cleanup, and the ingress
	## queue's rules over seeded sessions, without a browser.
	## A second fixture, tests/apps/runtime-scaling, guards the runtime's
	## and the host's work for a batch at small sizes (the `runtime-scaling`
	## task runs it at large ones).
	## A Wasm fixture, tests/apps/write-scaling, also guards sparse-write
	## allocation scaling on its development build (the one its specs use)
	## and on a shipping build (`--opt=size`), and its declared protocol
	## facts must be exactly the test-owned fixture.
	runtime_unit! : SpecSuite.Options => Try(List(Str), _)
	runtime_unit! = |o| {
		var $failures = []
		Proc.run!({ program: o.tooling, args: ["scripts/test_parallel.roc"], cwd: o.root })?
		Proc.run!({ program: o.tooling, args: ["scripts/test_protocol.roc"], cwd: o.root })?
		Proc.run!({ program: o.tooling, args: ["scripts/test_worker_entries.roc"], cwd: o.root })?
		runtime_scripts = [
			"monitor-unit.mjs",
			"environment-unit.mjs",
			"port-recipes-unit.mjs",
			"protocol-facts.mjs",
			"boot-fault-unit.mjs",
			"forget-fault-unit.mjs",
			"work-request-unit.mjs",
			"crypto-unit.mjs",
			"file-service.test.mjs",
			"handoffs-unit.mjs",
			"storage-text-unit.mjs",
			"storage-failure-coalesce-unit.mjs",
			"synthetic-pointer-unit.mjs",
			"document-keys-unit.mjs",
			"stack-exhaustion-unit.mjs",
			"serve-range-unit.mjs",
			"long-timer-unit.mjs",
			"answer-routes-unit.mjs",
			"port-answer-unit.mjs",
			"ingress-unit.mjs",
			"conduit-urls.mjs",
			"dbg.test.mjs",
			"replay-errors.test.mjs",
			"compiler-profile.test.mjs",
			"http-request-unit.mjs",
			"response-bounds-unit.mjs",
		]
		for script in runtime_scripts {
			code = Proc.status!({ program: o.node, args: ["tests/runtime/${script}"], cwd: o.root })?
			if code != 0 {
				$failures = $failures.append("${script} failed (exit ${code.to_str()})")
			}
		}
		report_units = Proc.status!({ program: o.node, args: ["tests/fuzz/check-report-unit.mjs"], cwd: o.root })?
		if report_units != 0 {
			$failures = $failures.append("fixed-report transport contracts failed (exit ${report_units.to_str()})")
		}
		Path.create_all!(Path.utf8(o.build_dir))?
		# Both builds come from the caller's batch (`CheckPlan.needs`): the
		# development build the app's specs use, and its shipping build.
		dev = SpecSuite.wasm_of(o, "write-scaling")
		# Each artifact is measured once, against the guarantees of the
		# lowering it was built with: Boxy copies three kinds of write that a
		# specialized build makes in place.
		for build in SpecSuite.allocation_builds(o, "write-scaling") {
			lowering = SpecSuite.lowering_of(o, "tests/apps/write-scaling/main.roc", build.opt)
			code = Proc.status!({ program: o.node, args: ["tests/runtime/write-scaling.mjs", build.wasm, build.opt, lowering], cwd: o.root })?
			if code != 0 {
				$failures = $failures.append("write-scaling.mjs ${build.opt} ${lowering} failed (exit ${code.to_str()})")
			}
		}
		# The runtime's scaling guard, smoke sizes, on the development build.
		rs_opt = SpecSuite.web_opt(o, "dev")
		rs_lowering = SpecSuite.lowering_of(o, "tests/apps/runtime-scaling/main.roc", rs_opt)
		scaling = Proc.status!({ program: o.node, args: ["tests/runtime/runtime-scaling.mjs", SpecSuite.wasm_of(o, "runtime-scaling"), rs_opt, "smoke", rs_lowering, o.nightly], cwd: o.root })?
		if scaling != 0 {
			$failures = $failures.append("runtime-scaling.mjs smoke ${rs_opt} ${rs_lowering} failed (exit ${scaling.to_str()})")
		}
		facts = Proc.status!({ program: o.node, args: ["tests/runtime/protocol-production.mjs", dev], cwd: o.root })?
		if facts != 0 {
			$failures = $failures.append("protocol-production.mjs failed (exit ${facts.to_str()})")
		}
		Ok($failures)
	}

	## Run file specs in deliberate process-local orders so a page's teardown
	## and worker answers cannot consume the next page's handle capacity.
	native_contracts! : SpecSuite.Options => Try(List(Str), _)
	native_contracts! = |o| {
		code = Proc.status!({ program: o.node, args: ["tests/native/file-lifetimes.mjs", "--runner", SpecSuite.runner_of(o, "files")], cwd: o.root })?
		debug_code = Proc.status!({ program: o.node, args: ["tests/native/dbg-output.mjs", "--runner", SpecSuite.runner_of(o, "dbg")], cwd: o.root })?
		suite_code = Proc.status!({ program: o.node, args: ["tests/native/suite-evidence.mjs", "--runner", SpecSuite.runner_of(o, "dbg")], cwd: o.root })?
		Ok((if (code == 0) [] else ["native file lifetime contracts failed (exit ${code.to_str()})"]).concat(if (debug_code == 0) [] else ["native dbg output contracts failed (exit ${debug_code.to_str()})"]).concat(if (suite_code == 0) [] else ["native suite evidence contracts failed (exit ${suite_code.to_str()})"]))
	}

	## Build the deliberately crashing app only for its native query contract.
	## The query must avoid init; the same runner's prerender path proves that
	## init is not silently disabled. The real app supplies native and Wasm frames.
	prerender_contract! : SpecSuite.Options => Try(List(Str), _)
	prerender_contract! = |o| {
		dir = "${o.build_dir}/prerender-query"
		Path.create_all!(Path.utf8(dir))?
		fixture = Path.read_utf8!(Path.utf8("${o.root}/tests/key-contracts/picture-path-no-init.roc.txt"))?
		up = Str.join_with(List.repeat("..", dir.split_on("/").keep_if(|part| !part.is_empty()).len()), "/")
		main = "${dir}/main.roc"
		runner = "${dir}/runner"
		Path.write_utf8!(Path.utf8(main), fixture.replace_each("<PLATFORM>", "${up}/${o.root.drop_prefix("/")}/platform/main.roc"))?
		build = SpecSuite.build_job(o, "dev", main, o.target, runner)
		Proc.run!({ ..build, args: build.args.append("--timings") })?
		Targets.browser!(o, "prerender-stage1-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "prerender"), "--runner", SpecSuite.runner_of(o, "prerender"), "--no-init-runner", runner, "--template", "tests/apps/prerender/index.html"])
	}

	## The script root that exports the native keyboard oracle's bits. It
	## imports the platform package, so `roc`, the package compiler, builds it
	## like an app, and like an app it names no compiler: a `roc` header field
	## that differs from the running compiler is a warning, which fails the
	## build that `browser_contracts!` runs.
	unicode_symbols_root : Str
	unicode_symbols_root = "scripts/unicode_symbols.roc"

	## Run allocation/lifetime controls once per effective artifact, identifying
	## its actual profile rather than replaying one size artifact as dev too.
	profile_contract! : SpecSuite.Options, { example : Str, script : Str } => Try(List(Str), _)
	profile_contract! = |o, { example, script }| {
		var $problems = []
		for build in SpecSuite.allocation_builds(o, example) {
			Proc.note!("== ${script}: --opt=${build.opt}")
			$problems = $problems.concat(Targets.browser!(o, script, ["--wasm", build.wasm])?)
		}
		Ok($problems)
	}

	## The runtime contract tests in Chrome, on test apps built by
	## `SpecSuite.build!`: the protocol facts, names, namespaces and Unicode
	## classes against the native oracle; the effect channel
	## (tests/apps/effects), controlled inputs, focus and containment
	## (tests/apps/controls), worker jobs in real Web Workers and the work
	## monitor (tests/apps/workers), file handles (tests/apps/files),
	## operations on files (tests/apps/file-effects), preparations and the
	## pool's placement (tests/apps/prepared), ports with real handlers
	## (tests/apps/ports), worker tasks, their handles and the page's stubs
	## (tests/apps/tasks), and worker payloads at their nesting bound. The
	## examples' journeys are `example_journeys!`.
	browser_contracts! : SpecSuite.Options => Try(List(Str), _)
	browser_contracts! = |o| {
		fx = SpecSuite.wasm_of(o, "effects")
		controls = SpecSuite.wasm_of(o, "controls")
		services = SpecSuite.wasm_of(o, "services")
		workers = SpecSuite.wasm_of(o, "workers")
		files = SpecSuite.wasm_of(o, "files")
		file_effects = SpecSuite.wasm_of(o, "file-effects")
		ports = SpecSuite.wasm_of(o, "ports")
		# The native oracle classifies every scalar; Chrome compares independently.
		unicode_runner = "${o.build_dir}/unicode-symbols"
		unicode_bits = "${o.build_dir}/unicode-symbols.bin"
		Path.create_all!(Path.utf8(o.build_dir))?
		Proc.run!({ program: o.compiler, args: ["build", "--opt=dev", Targets.unicode_symbols_root, "--output=${unicode_runner}"], cwd: o.root })?
		bits = Proc.capture!({ program: unicode_runner, args: [], cwd: o.root })?
		Path.write_bytes!(Path.utf8(unicode_bits), bits)?
		Ok(
			Targets.browser!(o, "page-profile.test.mjs", [])?
				.concat(Targets.browser!(o, "public-assets.test.mjs", [])?)
				.concat(Targets.browser!(o, "protocol-facts-browser.mjs", [])?)
				.concat(Targets.browser!(o, "picture-browser.mjs", [])?)
				.concat(Targets.browser!(o, "startup-annotations-browser.mjs", [])?)
				.concat(Targets.browser!(o, "startup-corpus-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "startup-corpus"), "--runner", SpecSuite.runner_of(o, "startup-corpus"), "--template", "tests/apps/startup-corpus/index.html"])?)
				.concat(Targets.browser!(o, "picture-parent-browser.mjs", [])?)
				.concat(Targets.prerender_contract!(o)?)
				.concat(Targets.browser!(o, "names-browser.mjs", [])?)
				.concat(Targets.browser!(o, "namespaces-browser.mjs", [])?)
				.concat(Targets.browser!(o, "unicode-symbols-browser.mjs", ["--oracle", unicode_bits])?)
				.concat(Targets.browser!(o, "fx-browser.mjs", ["--wasm", fx])?)
				.concat(Targets.browser!(o, "controls-browser.mjs", ["--wasm", controls])?)
				.concat(Targets.browser!(o, "effective-types-refusals.mjs", ["--wasm", controls, "--native", SpecSuite.runner_of(o, "controls")])?)
				.concat(Targets.browser!(o, "unsafe-html-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "unsafe-html"), "--runner", SpecSuite.runner_of(o, "unsafe-html")])?)
				.concat(Targets.browser!(o, "markup-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "markup")])?)
				.concat(Targets.profile_contract!(o, { example: "startup-queue", script: "placeholder-queue-cost.mjs" })?)
				.concat(Targets.profile_contract!(o, { example: "placeholder-retention", script: "placeholder-retention.mjs" })?)
				.concat(Targets.browser!(o, "description-preparation.mjs", ["--wasm", SpecSuite.wasm_of(o, "description-preparation")])?)
				.concat(Targets.browser!(o, "construction-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "construction")])?)
				.concat(Targets.browser!(o, "pointer-browser.mjs", ["--wasm", controls])?)
				.concat(Targets.browser!(o, "keys-browser.mjs", ["--wasm", controls])?)
				.concat(Targets.browser!(o, "dialogs-browser.mjs", ["--wasm", controls, "--runner", SpecSuite.runner_of(o, "controls")])?)
				.concat(Targets.browser!(o, "layout-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "table"), "--runner", SpecSuite.runner_of(o, "table")])?)
				.concat(Targets.browser!(o, "services-browser.mjs", ["--wasm", services])?)
				.concat(Targets.browser!(o, "environment-browser.mjs", ["--wasm", services])?)
				.concat(Targets.browser!(o, "persistence-browser.mjs", ["--wasm", services, "--runner", SpecSuite.runner_of(o, "services")])?)
				.concat(Targets.browser!(o, "transitions-browser.mjs", ["--wasm", services])?)
				.concat(Targets.browser!(o, "workers-browser.mjs", ["--wasm", workers])?)
				.concat(Targets.browser!(o, "dbg-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "dbg"), "--job-only-wasm", SpecSuite.wasm_of(o, "dbg-job-only")])?)
				.concat(Targets.browser!(o, "monitor-browser.mjs", ["--wasm", workers])?)
				.concat(Targets.browser!(o, "files-browser.mjs", ["--wasm", files])?)
				.concat(Targets.browser!(o, "table-file-lifetime-browser.mjs", ["--wasm", files])?)
				.concat(Targets.browser!(o, "file-effects-browser.mjs", ["--wasm", file_effects])?)
				.concat(Targets.browser!(o, "handoffs-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "handoffs"), "--runner", SpecSuite.runner_of(o, "handoffs")])?)
				.concat(Targets.browser!(o, "http-progress-browser.mjs", ["--wasm", file_effects])?)
				.concat(Targets.browser!(o, "file-transfer-memory-browser.mjs", [])?)
				.concat(Targets.browser!(o, "crypto-browser.mjs", [])?)
				.concat(Targets.browser!(o, "crypto-empty-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "crypto")])?)
				.concat(Targets.browser!(o, "prepared-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "prepared")])?)
				.concat(Targets.browser!(o, "ports-browser.mjs", ["--wasm", ports])?)
				.concat(Targets.browser!(o, "reports-browser.mjs", ["--wasm", ports])?)
				.concat(Targets.browser!(o, "tasks-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "tasks")])?)
				.concat(Targets.browser!(o, "deep-payload-browser.mjs", ["--wasm", SpecSuite.wasm_of(o, "deep-payload")])?),
		)
	}

	## The examples in Chrome, each against its own JavaScript, on the
	## builds `SpecSuite.build!` made: the worker scaling smoke on the Worker
	## Lab (correctness, robustness sequences and memory; no timing ratios),
	## the Reading List's own port handlers against real IndexedDB in two
	## tabs, the Status Page's stream, the Log Explorer over a 64 MiB log, the
	## Million-Row Explorer at two million orders with its own feed, and
	## Conduit's user journey against the RealWorld mock backend.
	example_journeys! : SpecSuite.Options => Try(List(Str), _)
	example_journeys! = |o|
		Ok(
			Targets.browser!(o, "workers-scaling.mjs", ["--wasm", SpecSuite.wasm_of(o, "worker-lab"), "--mode", "smoke"])?
				.concat(Targets.browser!(o, "reading-list-journey.mjs", ["--wasm", SpecSuite.wasm_of(o, "reading-list")])?)
				.concat(Targets.browser!(o, "status-page-journey.mjs", ["--wasm", SpecSuite.wasm_of(o, "status-page")])?)
				.concat(Targets.browser!(o, "log-explorer-journey.mjs", ["--wasm", SpecSuite.wasm_of(o, "log-explorer")])?)
				.concat(Targets.browser!(o, "million-row-explorer-journey.mjs", ["--wasm", SpecSuite.wasm_of(o, "million-row-explorer")])?)
				.concat(Targets.browser!(o, "conduit-journey.mjs", ["--wasm", SpecSuite.wasm_of(o, "conduit")])?),
		)

	## The worker scaling measurement (tests/browser/workers-scaling.mjs) on
	## the Worker Lab, in full, for each of the two candidate shipping builds:
	## `--opt=size`, and `--opt=size --specialize=no`. Each run checks
	## correctness against an independent implementation, speedup by pool
	## size (where the machine has the cores), responsiveness, payloads,
	## robustness sequences and memory, and prints tables to paste into a pull
	## request. `check` runs its smoke on the development build instead.
	workers_scaling! : SpecSuite.Options => Try(List(Str), _)
	workers_scaling! = |o| {
		var $problems = []
		# Compiler workaround (https://github.com/roc-lang/roc/issues/12945): a
		# derived record decode leaks on every worker job under
		# `--specialize=no`, so that run is told to expect its worker
		# instances to grow, and fails once they no longer do.
		leak = "https://github.com/roc-lang/roc/issues/12945"
		for build in [{ label: "size", flags: [], known: [] }, { label: "size-specialize-no", flags: ["--specialize=no"], known: ["--known-leak", leak] }] {
			dir = "${o.build_dir}/workers-scaling/${build.label}"
			Path.create_all!(Path.utf8(dir))?
			job = SpecSuite.build_job(o, "size", "examples/worker-lab/main.roc", "wasm32", "${dir}/app.wasm")
			Proc.run!({ ..job, args: job.args.concat(build.flags) })?
			Proc.note!("== workers scaling, ${build.label}")
			$problems = $problems.concat(Targets.browser!(o, "workers-scaling.mjs", ["--wasm", "${dir}/app.wasm", "--mode", "full", "--label", build.label].concat(build.known))?)
		}
		Ok($problems)
	}

	## A long session of one app in Chrome: a seeded random walk without a
	## fault, then 30 round trips with flat Wasm pages and live allocations.
	browser_soak! : SpecSuite.Options, Str, Str => Try(List(Str), _)
	browser_soak! = |o, example, wasm| Targets.browser!(o, "soak.mjs", ["--wasm", wasm, "--app", example])

	jfb_dir = "benchmarks/js-framework-benchmark/roc-signals-keyed"

	## Build the js-framework-benchmark app into its `dist/` and run the
	## keyed-operation checks. `Measured` builds it `--opt=speed`, as the
	## benchmark measures it, for the `jfb` task whose `dist/` is what gets
	## timed. `Checked` builds it `--opt=dev` for `check`, which only asks
	## whether the keyed operations are right: that answer is the same in
	## either build, and the optimized build costs minutes.
	jfb! : SpecSuite.Options, [Measured, Checked] => Try(List(Str), _)
	jfb! = |o, build| {
		dist = "${o.root}/${Targets.jfb_dir}/dist"
		Path.create_all!(Path.utf8(dist))?
		opt = match build {
			Measured => "speed"
			Checked => "dev"
		}
		SpecSuite.note_profile!(o, opt)
		Proc.run!(SpecSuite.build_job(o, opt, "${Targets.jfb_dir}/app/main.roc", "wasm32", "${dist}/app.wasm"))?
		SpecSuite.copy_runtime!(o.root, dist)?
		Path.copy!(Path.utf8("${o.root}/${Targets.jfb_dir}/src/main.mjs"), Path.utf8("${dist}/main.mjs"))?
		# `check` also counts each keyed operation's work at about 1,000 and
		# 2,000 rows; the `runtime-scaling` task counts it at 10,000.
		counts = match build {
			Measured => []
			Checked => ["--counts", "smoke"]
		}
		code = Proc.status!({ program: o.node, args: ["tests/browser/jfb-check.mjs", "--dist", dist, "--chrome", o.chrome].concat(counts), cwd: o.root })?
		Ok(if (code == 0) [] else ["jfb-check failed (exit ${code.to_str()})"])
	}

	## The `runtime-scaling` task, local only: the browser runtime's and the
	## Wasm host's work for a batch at large sizes. It builds
	## tests/apps/runtime-scaling in development and `--opt=size` builds,
	## each with Boxy (the optimizers' default) and with `--specialize=yes`,
	## and runs `tests/runtime/runtime-scaling.mjs` at 2,500 to 10,000 rows
	## on each; then it builds the js-framework-benchmark app `--opt=size`
	## into its own directory and counts each keyed operation's work at
	## 1,000 and 10,000 rows in Chrome (`jfb-check.mjs --counts full`).
	runtime_scaling! : SpecSuite.Options => Try(List(Str), _)
	runtime_scaling! = |o| {
		var $problems = []
		main = "tests/apps/runtime-scaling/main.roc"
		# The development optimizer the compiler profile gives Wasm, which may
		# be `size` itself, and `size`.
		opts = [SpecSuite.web_opt(o, "dev"), "size"].fold([], |kept, opt| if (kept.contains(opt)) kept else kept.append(opt))
		for opt in opts {
			profile_lowering = SpecSuite.lowering_of(o, main, opt)
			for lowering in [{ label: "boxy", flags: ["--specialize=no"] }, { label: "specialized", flags: ["--specialize=yes"] }] {
				if lowering.label == "boxy" and profile_lowering == "specialized" {
					Proc.note!("SKIP runtime scaling (--opt=${opt}, boxy) on ${o.nightly}: compiler profile requires --specialize=yes for ${main}")
				} else {
					dir = "${o.build_dir}/runtime-scaling/${opt}-${lowering.label}"
					SpecSuite.fresh_dir!(dir)?
					wasm = "${dir}/app.wasm"
					job = SpecSuite.build_job(o, opt, main, "wasm32", wasm)
					Proc.run!({ ..job, args: job.args.drop_if(|arg| arg.starts_with("--specialize=")).concat(lowering.flags) })?
					Proc.note!("== runtime scaling: --opt=${opt}, ${lowering.label}")
					code = Proc.status!({ program: o.node, args: ["tests/runtime/runtime-scaling.mjs", wasm, opt, "full", lowering.label, o.nightly], cwd: o.root })?
					if code != 0 {
						$problems = $problems.append("runtime-scaling.mjs ${opt} ${lowering.label} failed (exit ${code.to_str()})")
					}
				}
			}
		}
		dist = "${o.build_dir}/runtime-scaling/jfb"
		SpecSuite.fresh_dir!(dist)?
		Proc.run!(SpecSuite.build_job(o, "size", "${Targets.jfb_dir}/app/main.roc", "wasm32", "${dist}/app.wasm"))?
		SpecSuite.copy_runtime!(o.root, dist)?
		Path.copy!(Path.utf8("${o.root}/${Targets.jfb_dir}/src/main.mjs"), Path.utf8("${dist}/main.mjs"))?
		Proc.note!("== runtime scaling: js-framework-benchmark, --opt=size")
		code = Proc.status!({ program: o.node, args: ["tests/browser/jfb-check.mjs", "--dist", dist, "--chrome", o.chrome, "--counts", "full"], cwd: o.root })?
		Ok(if (code == 0) $problems else $problems.append("jfb-check --counts full failed (exit ${code.to_str()})"))
	}
}

## A target in the tree that is not listed is named, and so is a listed one
## that is gone.
expect Targets.registry_problems([{ name: "a", main: "fuzz/a/main.roc", property: "fuzz/a/main.roc", suite: "fuzz/a/main.roc" }, { name: "b", main: "examples/b/fuzz-b.roc", property: "examples/b/fuzz-b.roc", suite: "examples/b/fuzz-b.roc" }], [], [], ["examples/b/fuzz-b.roc", "tests/apps/c/fuzz-c.roc"]) == ["tests/apps/c/fuzz-c.roc is a fuzz target that neither Targets.fuzz_targets lists nor Targets.fuzz_skipped skips with a reason, so no task builds or replays it", "the Targets registry names fuzz/a/main.roc, which is not a fuzz target in the tree"]

## Equal lists in any order agree, and a skip with a reason accounts for its
## target.
expect Targets.registry_problems([{ name: "a", main: "fuzz/a/main.roc", property: "fuzz/a/main.roc", suite: "fuzz/a/main.roc" }], [{ main: "examples/b/fuzz-b.roc", reason: "needs a browser" }], [], ["examples/b/fuzz-b.roc", "fuzz/a/main.roc"]) == []

## A skip without a reason, a file both listed and skipped, and a name or file
## named twice are each reported once.
expect Targets.registry_problems([{ name: "a", main: "fuzz/a/main.roc", property: "fuzz/a/main.roc", suite: "fuzz/a/main.roc" }, { name: "a", main: "fuzz/a/main.roc", property: "fuzz/a/main.roc", suite: "fuzz/a/main.roc" }], [{ main: "fuzz/a/main.roc", reason: " " }], [], ["fuzz/a/main.roc"]) == ["fuzz/a/main.roc is both listed in Targets.fuzz_targets and skipped in Targets.fuzz_skipped", "Targets.fuzz_skipped skips fuzz/a/main.roc without a reason", "the Targets registry names the name a more than once", "the Targets registry names the file fuzz/a/main.roc more than once"]

## A skipped target is printed with its reason.
expect Targets.skip_line({ main: "fuzz/a/main.roc", reason: "needs a browser" }) == "SKIP fuzz target fuzz/a/main.roc: needs a browser"

## A target is known by its place, its name or its platform; a module beside
## it, and a main deeper under `fuzz/`, are not targets by place alone.
expect [
	Targets.is_target("fuzz/z/main.roc", ""),
	Targets.is_target("examples/x/fuzz-y.roc", ""),
	Targets.is_target("tests/apps/x/fuzz-y.roc", ""),
	Targets.is_target("examples/x/Rules.roc", "app [target] {\n\tstar: platform \"https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0-rc1/h.tar.zst\",\n}\n"),
	Targets.is_target("fuzz/wire/Saved.roc", "module [saved]\n"),
	Targets.is_target("fuzz/z/lib/main.roc", ""),
	Targets.is_target("examples/x/main.roc", "app [main] { pf: platform \"../../platform/main.roc\" }\n"),
] == [True, True, True, True, False, False, False]

## A suite's complete inventory is exact, independent of presentation order.
expect Targets.suite_inventory_problems(["a", "b"], 0, "b\na\n") == []
expect !Targets.suite_inventory_problems(["a", "b"], 0, "a\n").is_empty()
expect !Targets.suite_inventory_problems(["a"], 0, "a\na\n").is_empty()
expect !Targets.suite_inventory_problems(["a"], 0, "a\nb\n").is_empty()
expect !Targets.suite_inventory_problems(["a"], 1, "a\n").is_empty()

## Build grouping never coalesces member reports or drops a selected member.
expect {
	members = [
		{ name: "a", main: "fuzz/a/main.roc", property: "fuzz/a/main.roc", suite: "One.roc" },
		{ name: "b", main: "fuzz/b/main.roc", property: "fuzz/b/main.roc", suite: "Two.roc" },
		{ name: "c", main: "fuzz/c/main.roc", property: "fuzz/c/main.roc", suite: "One.roc" },
	]
	Targets.suite_builds(members).map(|suite| suite.main) == ["One.roc", "Two.roc"]
}

## A chosen lowering is of a registered suite, and changes a speed build only.
expect Targets.chosen_lowerings.all(|suite| Targets.fuzz_targets.any(|member| member.suite == suite.main))
expect Targets.lowering_of([{ main: "One.roc", lowering: General }], "One.roc") == General
expect Targets.lowering_of([{ main: "One.roc", lowering: General }], "Two.roc") == Specialized
expect Targets.build_of("speed", General) == { label: "speed-specialize-no", flags: ["--opt=speed", "--specialize=no"] }
expect Targets.build_of("speed", Specialized) == { label: "speed", flags: ["--opt=speed", "--specialize=yes"] }
expect Targets.build_of("dev", General) == { label: "dev", flags: ["--opt=dev"] }

## A known defect names suites that hold the member it excuses.
expect Scaling.known_defects.all(
	|known| known.subjects.all(
		|subject| {
			member = subject.split_on(" ").first() ?? ""
			match Targets.fuzz_targets.find_first(|target| target.name == member) {
				Ok(target) => known.suites.contains(target.suite)
				Err(_) => known.suites.contains(Scaling.suite)
			}
		},
	),
)

## Only real package manifests bypass app discovery, never an app with that name.
expect !Targets.is_target("fuzz/dom/fuzz-package.roc", "## Private members\npackage [Property] { star: platform \"release\" }\n")
expect Targets.is_target("fuzz/dom/fuzz-package.roc", "app [target] {}\n")

## Discovery accounts for a shared suite and still requires its registered file.
expect {
	entry = "fuzz/suites/FuzzSyntax.roc"
	member = { name: "links", main: "fuzz/links/main.roc", property: "fuzz/links/FuzzLinksProperty.roc", suite: entry }
	Targets.registry_problems([member], [], [], [member.main, entry]).is_empty() and
		Targets.registry_problems([member], [], [], [member.main]) == ["the Targets registry names fuzz/suites/FuzzSyntax.roc, which is not a fuzz target in the tree"]
}

## A suite is discovered even when its platform appears after its member packages.
expect Targets.is_target("fuzz/suites/FuzzSyntax.roc", "## Suite app\napp [target] {\n\tp0: \"../links/fuzz-package.roc\",\n\tp1: \"../base64/fuzz-package.roc\",\n\tstar: platform \"https://example.org/roc-star/releases/download/v1/star.tar.zst\",\n}\n")

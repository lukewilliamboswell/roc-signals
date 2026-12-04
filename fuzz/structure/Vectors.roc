import "trees.txt" as trees_source : Str
import turns.Incremental
import Reference
import Translation

## The structure target's trees (`trees.txt`) and the traces the turn
## kernel writes for them (`Translation`): the reference traces, the page
## and the evaluations due after every click, and the known-bad traces,
## what each known-bad algorithm of `Incremental` shows on the same clicks,
## with the first observation at which the kernel rejects it. The value
## model (`Reference`) is held to them here and the count model in
## `Counts`; the target runs the same trees and clicks through the engine
## (`FuzzStructureProperty`, mode 6).
##
## The comparison is the value model's: the page's texts in document order,
## button labels included, and the number of buttons. A trace's evaluation
## counts are the count model's to compare (`Counts.replay`, the kernel's
## count): a known-bad trace that only a count rejects is accepted by the
## page, and is listed as such (`seen_by`).
##
## `trees.txt` holds one entry per tree, a line starting with `#` is a
## comment, and tokens are separated by spaces:
##
## ```
## tree <name>
## prog <node> ...
## clicks <k> ...
## ```
##
## `prog` is the tree as a list of `Reference.Node` values in its own tag
## names: `(Show i)`, `(Guard i)`, `(Control i)`, `(Bump i)`, `(Bump2 i j)`,
## `(Pair i j)`, `(Watch k i)`, `(When sel (yes...) (no...))`,
## `(Switch sel (a...) (b...) (c...))`, `(Layer kind i (body...))` and
## `(Each sel (body...))`, where a selector `sel` is `(One i)` or
## `(Two i j)`. `clicks` are the choices of a session, each the index of a
## live button in document order, counting from 0. The trees are the
## target's valued byte examples decoded, hand-written trees for shapes
## those do not hold, seeded trees, and a tree on which the known-bad
## algorithm `NoWalk`, which the others do not expose, is rejected.
Vectors := [].{

	## How a known-bad trace is rejected: by the page, by the evaluation count,
	## or by a click on a button the reference does not draw.
	Observation : [Page, Count, Button]

	## A trace's label: written by the reference, or observed by a known-bad
	## algorithm and rejected by the reference at a step (0 is the mount).
	Label : [Reference, KnownBad({ algorithm : Str, observation : Observation, step : U64 })]

	## One click: the button clicked (the k-th in document order), the page's
	## texts after it, and the evaluations the turn makes by the reference.
	Step : { button : U64, page : List(Str), evaluations : [Counted(U64), Uncounted] }

	## A trace: a generated tree, its page at mount and its clicks.
	Trace : { name : Str, label : Label, tree : List(Reference.Node), page : List(Str), steps : List(Step) }

	## What the value model says of a trace: every page agrees, or the first
	## step at which the page differs or the click names no button.
	Verdict : [Accepted, Rejected({ observation : [Page, Button], step : U64 })]

	## The reference trace of every tree.
	good : List(Trace)
	good = trees.map(
		|t| {
			seen = Translation.reference(t.tree, t.clicks)
			{ name: t.name, label: Reference, tree: t.tree, page: seen.page, steps: seen.steps.map(|step| { button: step.button, page: step.page, evaluations: Counted(step.evaluations) }) }
		},
	)

	## What each known-bad algorithm shows on the trees' clicks, where the
	## kernel rejects it: at most three traces per algorithm, from the first
	## trees that expose it.
	bad : List(Trace)
	bad = Incremental.bugs.join_map(
		|bug| {
			rejected = trees.keep_oks(
				|t| {
					seen = Translation.observed(bug, t.tree, t.clicks)
					match Translation.rejection(t.tree, seen) {
						Ok({ observation, step }) =>
							Ok({ name: t.name, label: KnownBad({ algorithm: Incremental.bug_name(bug), observation, step }), tree: t.tree, page: seen.page, steps: seen.steps.map(|s| { button: s.button, page: s.page, evaluations: Counted(s.evaluations) }) })
						Err(Accepted) => Err(Accepted)
					}
				},
			)
			rejected.take_first(3)
		},
	)

	## Replay a trace against the value model alone, with no engine.
	replay : Trace -> Verdict
	replay = |trace| {
		if !agrees(trace.tree, [], trace.page) {
			return Rejected({ observation: Page, step: 0 })
		}
		var $held = []
		var $n = 0.U64
		for step in trace.steps {
			$n = $n + 1
			if step.button >= Reference.buttons(Reference.page(trace.tree, $held)) {
				return Rejected({ observation: Button, step: $n })
			}
			$held = Reference.clicked(trace.tree, $held, step.button)
			if !agrees(trace.tree, $held, step.page) {
				return Rejected({ observation: Page, step: $n })
			}
		}
		Accepted
	}

	## The trace's clicks as the target's valued session reads its event
	## bytes: every second byte chooses the button.
	clicks : Trace -> List(U8)
	clicks = |trace| trace.steps.fold([], |out, step| out.append(0).append(step.button.to_u8_wrap()))

	## The known-bad algorithms of `bad`, each with the
	## observations the value model rejects its traces by: `[Count]` when the
	## page agrees on every one of them, so only a count model sees it.
	seen_by : List(Trace) -> List({ algorithm : Str, observations : List(Observation) })
	seen_by = |traces| traces.fold(
		[],
		|acc, trace| match trace.label {
			Reference => acc
			KnownBad({ algorithm, .. }) => {
				seen = match replay(trace) {
					Rejected({ observation: Page, .. }) => Page
					Rejected({ observation: Button, .. }) => Button
					Accepted => Count
				}
				match acc.find_first_index(|entry| entry.algorithm == algorithm) {
					Ok(at) =>
						acc.update(
							at,
							|entry| if (entry.observations.contains(seen)) entry else { ..entry, observations: entry.observations.append(seen) },
						) ?? crash "Vectors.seen_by: an index find_first_index gave is out of bounds"
					Err(_) => acc.append({ algorithm, observations: [seen] })
				}
			}
		},
	)
}

## Whether the page drawn for `held` shows `texts` and as many buttons.
agrees : List(Reference.Node), Reference.Held, List(Str) -> Bool
agrees = |tree, held, texts| {
	drawn = Reference.page(tree, held)
	Reference.texts(drawn) == texts and Reference.buttons(drawn) == texts.keep_if(is_button).len()
}

## A button's label is one `+` per write its click makes.
is_button : Str -> Bool
is_button = |text| !text.is_empty() and text.to_utf8().all(|byte| byte == '+')

# ------------------------------------------------------------------ parsing

## A tree and the click choices its session makes.
Tree : { name : Str, tree : List(Reference.Node), clicks : List(U64) }

## The trees of `trees.txt`. A line that does not fit the grammar crashes
## naming it: a tree the replay cannot read is never skipped.
trees : List(Tree)
trees = {
	empty = { name: "", tree: [], clicks: [] }
	var $out = []
	var $entry = empty
	var $line_number = 0.U64
	for line in trees_source.split_on("\n") {
		$line_number = $line_number + 1
		at = "trees.txt: line ${$line_number.to_str()}"
		words = line.split_on(" ").keep_if(|word| !word.is_empty())
		match words {
			[] => {}
			[first, ..] if first.starts_with("#") => {}
			["tree", .. as rest] => {
				$entry = { ..empty, name: Str.join_with(rest, " ") }
			}
			["prog", .. as rest] => {
				$entry = { ..$entry, tree: tree_of(Str.join_with(rest, " "), at) }
			}
			["clicks", .. as rest] => {
				$out = $out.append({ ..$entry, clicks: rest.map(|word| number(word, at)) })
				$entry = empty
			}
			_ => crash "${at} is not a tree line: ${line}"
		}
	}
	$out
}

number : Str, Str -> U64
number = |word, at| match U64.from_str(word) {
	Ok(value) => value
	Err(_) => crash "${at}: ${word} is not a number"
}

## A tree in the Roc tag names, as `prog` writes it.
tree_of : Str, Str -> List(Reference.Node)
tree_of = |text, at| {
	tokens = tokens_of(text)
	var $nodes = []
	var $pos = 0.U64
	while $pos < tokens.len() {
		(node, next) = node_at(tokens, $pos, at)
		$nodes = $nodes.append(node)
		$pos = next
	}
	$nodes
}

## Parentheses and words.
tokens_of : Str -> List(Str)
tokens_of = |text| {
	var $out = []
	var $word = []
	for byte in text.to_utf8() {
		if byte == '(' or byte == ')' or byte == ' ' {
			if !$word.is_empty() {
				$out = $out.append(Str.from_utf8($word) ?? crash "Vectors: a tree is not UTF-8")
				$word = []
			}
			if byte != ' ' {
				$out = $out.append(if (byte == '(') "(" else ")")
			}
		} else {
			$word = $word.append(byte)
		}
	}
	if ($word.is_empty()) $out else $out.append(Str.from_utf8($word) ?? crash "Vectors: a tree is not UTF-8")
}

token : List(Str), U64, Str -> Str
token = |tokens, pos, at| tokens.get(pos) ?? crash "${at}: a tree ends early"

expect_token : List(Str), U64, Str, Str -> U64
expect_token = |tokens, pos, want, at| {
	got = token(tokens, pos, at)
	if got != want {
		crash "${at}: expected ${want} at token ${pos.to_str()}, found ${got}"
	}
	pos + 1
}

number_at : List(Str), U64, Str -> (U64, U64)
number_at = |tokens, pos, at| (number(token(tokens, pos, at), at), pos + 1)

## `(One i)` or `(Two i j)`.
sel_at : List(Str), U64, Str -> (Reference.Sel, U64)
sel_at = |tokens, pos, at| {
	p1 = expect_token(tokens, pos, "(", at)
	match token(tokens, p1, at) {
		"One" => {
			(i, p2) = number_at(tokens, p1 + 1, at)
			(One(i), expect_token(tokens, p2, ")", at))
		}
		"Two" => {
			(i, p2) = number_at(tokens, p1 + 1, at)
			(j, p3) = number_at(tokens, p2, at)
			(Two(i, j), expect_token(tokens, p3, ")", at))
		}
		other => crash "${at}: ${other} is not a selector"
	}
}

## A `List(Node)`: its nodes in parentheses.
list_at : List(Str), U64, Str -> (List(Reference.Node), U64)
list_at = |tokens, pos, at| {
	var $pos = expect_token(tokens, pos, "(", at)
	var $nodes = []
	while token(tokens, $pos, at) != ")" {
		(node, next) = node_at(tokens, $pos, at)
		$nodes = $nodes.append(node)
		$pos = next
	}
	($nodes, $pos + 1)
}

node_at : List(Str), U64, Str -> (Reference.Node, U64)
node_at = |tokens, pos, at| {
	p1 = expect_token(tokens, pos, "(", at)
	tag = token(tokens, p1, at)
	p2 = p1 + 1
	(node, p_end) = match tag {
		"Show" | "Guard" | "Control" | "Bump" => {
			(i, p3) = number_at(tokens, p2, at)
			one = match tag {
				"Show" => Show(i)
				"Guard" => Guard(i)
				"Control" => Control(i)
				_ => Bump(i)
			}
			(one, p3)
		}
		"Bump2" | "Pair" | "Watch" => {
			(i, p3) = number_at(tokens, p2, at)
			(j, p4) = number_at(tokens, p3, at)
			two = match tag {
				"Bump2" => Bump2(i, j)
				"Pair" => Pair(i, j)
				_ => Watch(i, j)
			}
			(two, p4)
		}
		"When" => {
			(sel, p3) = sel_at(tokens, p2, at)
			(yes, p4) = list_at(tokens, p3, at)
			(no, p5) = list_at(tokens, p4, at)
			(When(sel, yes, no), p5)
		}
		"Switch" => {
			(sel, p3) = sel_at(tokens, p2, at)
			(a, p4) = list_at(tokens, p3, at)
			(b, p5) = list_at(tokens, p4, at)
			(c, p6) = list_at(tokens, p5, at)
			(Switch(sel, a, b, c), p6)
		}
		"Layer" => {
			(kind, p3) = number_at(tokens, p2, at)
			(i, p4) = number_at(tokens, p3, at)
			(body, p5) = list_at(tokens, p4, at)
			(Layer(kind, i, body), p5)
		}
		"Each" => {
			(sel, p3) = sel_at(tokens, p2, at)
			(body, p4) = list_at(tokens, p3, at)
			(Each(sel, body), p4)
		}
		_ => crash "${at}: ${tag} is not a node"
	}
	(node, expect_token(tokens, p_end, ")", at))
}

# -------------------------------------------------------------------- checks

## The traces whose verdict is not the one their label asks for, one line
## each naming the trace and the step: a trace of the reference must be
## accepted; a known-bad trace must be rejected by the observation and at
## the step its label names, or, for a count, accepted by the page.
misjudged : List(Vectors.Trace) -> List(Str)
misjudged = |traces| traces.fold(
	[],
	|out, trace| {
		verdict = Vectors.replay(trace)
		wanted = match trace.label {
			Reference => Accepted
			KnownBad({ observation: Count, .. }) => Accepted
			KnownBad({ observation: Page, step, .. }) => Rejected({ observation: Page, step })
			KnownBad({ observation: Button, step, .. }) => Rejected({ observation: Button, step })
		}
		if verdict == wanted {
			out
		} else {
			out.append("trace ${trace.name}: the value model says ${verdict_text(verdict)}, the vector ${verdict_text(wanted)}")
		}
	},
)

verdict_text : Vectors.Verdict -> Str
verdict_text = |verdict| match verdict {
	Accepted => "every page agrees"
	Rejected({ observation: Page, step }) => "the page differs at step ${step.to_str()}"
	Rejected({ observation: Button, step }) => "step ${step.to_str()} clicks a button not drawn"
}

## Crash naming every misjudged trace, so the failure says which and where.
held_to : List(Vectors.Trace), Str -> Bool
held_to = |traces, file| {
	wrong = misjudged(traces)
	if !wrong.is_empty() {
		crash "${file}:\n${Str.join_with(wrong, "\n")}"
	}
	!traces.is_empty()
}

## The value model draws every page the kernel draws for every tree: the
## structure target's reference agrees with the turn kernel on the trees
## the generator builds.
expect held_to(Vectors.good, "the reference traces")

## The value model rejects every known-bad trace by the page at the step
## the kernel names, and accepts by the page every trace only a count
## rejects.
expect held_to(Vectors.bad, "the known-bad traces")

## Which known-bad algorithm the value model sees, and by what. Those seen
## only by `Count` need the count model (`Counts.replay`); the page
## comparison cannot see them.
## Removing an algorithm's traces, or every rejection the page makes of
## one, changes this report.
expect {
	actual = Str.join_with(Vectors.seen_by(Vectors.bad).map(|entry| "${entry.algorithm}: ${Str.inspect(entry.observations)}"), "\n")
	expected =
		\\two-pass-inner: [Count, Page]
		\\two-pass-outer: [Count]
		\\no-join-keep: [Count]
		\\no-join-clear: [Page]
		\\per-write: [Page]
		\\row-reset: [Page]
		\\row-resurrect: [Page]
		\\no-walk: [Page]
		\\under-sig: [Count, Page]
		\\prune-wakes: [Count]
	if actual != expected {
		crash "the known-bad traces: the value model sees the known-bad algorithms as\n${actual}"
	}
	True
}

## A tree's text splits into parentheses and words.
expect tokens_of("(When (Two 1 128) ((Layer 0 0 ())) ())") == ["(", "When", "(", "Two", "1", "128", ")", "(", "(", "Layer", "0", "0", "(", ")", ")", ")", "(", ")", ")"]

## A tree's text reads back as the nodes it names.
expect {
	want : List(Reference.Node)
	want = [Each(One(0), [Layer(0, 0, [])]), Pair(2, 1)]
	Str.inspect(tree_of("(Each (One 0) ((Layer 0 0 ()))) (Pair 2 1)", "test")) == Str.inspect(want)
}

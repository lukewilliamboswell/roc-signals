import turns.Kernel
import turns.Meaning
import turns.Work
import turns.Incremental
import Reference

## What a generated tree means in the turn target's kernel
## (`fuzz/turns`), and the traces the kernel writes for it: the page after
## each click by the kernel's reference (`Meaning`), the evaluations the
## turn must make by its second specification (`Work`), and what each
## known-bad algorithm of `Incremental` shows instead. `Vectors` holds the
## structure target's value model (`Reference`) and count model (`Counts`)
## to these traces, and the target runs the same trees through the engine,
## so the engine and both models are held to one kernel that shares no code
## with any of them.
##
## The translation follows the generator in its valued modes, as the value
## model draws it: every state starts at 0 and is written by clicks; a
## `resource` issues nothing and holds `pending`, its input plus 7; a
## selector reads one value or the sum of two; indices follow
## `Reference.place`; a `derive` layer computes `Reference.derived`; rows
## follow `Reference.rows_of`, which is the kernel's `rows_of`; and the typed
## levels put a layer's and a row's body where `level_below` says. `Guard`,
## `Control` and `Watch` draw no text and become nothing, so they are
## neither on the page nor counted by the kernel; the wrapper elements of
## every block and the document shortcuts, which draw no text, are not
## modelled.
Translation := [].{

	## How a trace's last observation is rejected by the kernel: by the
	## page, by the evaluation count, or by a click on a button the
	## reference does not draw. `step` 0 is the mount.
	Rejection : { observation : [Page, Count, Button], step : U64 }

	## One observed click: the button (k-th in document order), the page's
	## texts after it, and the evaluations the turn made.
	Observed : { button : U64, page : List(Str), evaluations : U64 }

	## A tree's page at mount and after each click.
	Observation : { page : List(Str), steps : List(Observed) }

	## The page `view` builds, as a kernel program: the root state at 0, its
	## text and its button, then the tree at the first level. The store has
	## no cells.
	program : List(Reference.Node) -> Kernel.Prog
	program = |tree| {
		cells: [],
		body: [State(0, [Show(Rd(Layer(0))), Bump([plus_one(0)])].concat(block({ depth: 1, wrs: [0] }, Root, tree)))],
	}

	## What the kernel's reference draws for a tree and a list of click
	## choices, each taken modulo the live buttons, with the evaluations
	## each click must make.
	reference : List(Reference.Node), List(U64) -> Observation
	reference = |tree, clicks| {
		p = program(tree)
		var $w = Meaning.start(p)
		var $steps = []
		for r in clicks {
			drawn = Meaning.view(p, $w)
			live = Meaning.buttons_of(drawn)
			if live.is_empty() {
				break
			}
			k = r % live.len()
			ev = live.get(k) ?? []
			ws = Meaning.clicked_writes(p, $w, ev) ?? []
			match Meaning.step(p, $w, ev) {
				Ok(w1) => {
					$steps = $steps.append({ button: k, page: texts(Meaning.leaves(p, w1)), evaluations: Work.due_count(p, $w, w1, ws) })
					$w = w1
				}
				Err(NoButton) => break
			}
		}
		{ page: texts(Meaning.leaves(p, Meaning.start(p))), steps: $steps }
	}

	## What the incremental algorithm `bug` shows for the same click choices,
	## driven on its own page: its page and its evaluation count after each.
	observed : Incremental.Bug, List(Reference.Node), List(U64) -> Observation
	observed = |bug, tree, clicks| {
		p = program(tree)
		g = { alpha: Kernel.exact, bug }
		mounted = Incremental.mount(g, p)
		var $instance = mounted.instance
		var $dom = mounted.dom
		var $steps = []
		for r in clicks {
			live = Incremental.flat($dom).keep_oks(
				|entry| match entry.leaf {
					Button(_) => Ok(entry.id)
					_ => Err(NotAButton)
				},
			)
			if live.is_empty() {
				break
			}
			k = r % live.len()
			match Incremental.turn(g, p, $instance, live.get(k) ?? []) {
				Ok({ instance, tx }) => {
					$instance = instance
					$dom = Incremental.apply_cmds($dom, tx.cmds) ?? $dom
					$steps = $steps.append({ button: k, page: texts(Incremental.flat($dom).map(|entry| entry.leaf)), evaluations: tx.log.len() })
				}
				Err(NoRoute) => break
			}
		}
		{ page: texts(Incremental.flat(mounted.dom).map(|entry| entry.leaf)), steps: $steps }
	}

	## The first observation of a trace the kernel rejects, or
	## `Err(Accepted)`. A page that differs ends the replay; an evaluation
	## count that differs is kept while the pages go on agreeing.
	rejection : List(Reference.Node), Observation -> Try(Rejection, [Accepted])
	rejection = |tree, seen| {
		p = program(tree)
		var $w = Meaning.start(p)
		if texts(Meaning.leaves(p, $w)) != seen.page {
			return Ok({ observation: Page, step: 0 })
		}
		var $n = 0
		var $count = Err(Accepted)
		for s in seen.steps {
			$n = $n + 1
			drawn = Meaning.view(p, $w)
			ev = match Meaning.buttons_of(drawn).get(s.button) {
				Ok(found) => found
				Err(_) => return Ok({ observation: Button, step: $n })
			}
			ws = Meaning.clicked_writes(p, $w, ev) ?? []
			w1 = match Meaning.step(p, $w, ev) {
				Ok(next) => next
				Err(NoButton) => return Ok({ observation: Button, step: $n })
			}
			if texts(Meaning.leaves(p, w1)) != s.page {
				return Ok({ observation: Page, step: $n })
			}
			if $count == Err(Accepted) and Work.due_count(p, $w, w1, ws) != s.evaluations {
				$count = Ok({ observation: Count, step: $n })
			}
			$w = w1
		}
		$count
	}

	## The page's texts as the value model draws them: a `Joined` text is
	## `pair x~d~y`, a row's text `key:item`, a button one `+` per write.
	texts : List(Meaning.Leaf) -> List(Str)
	texts = |leaves| leaves.map(
		|leaf| match leaf {
			Text(v) => v.to_str()
			Texts(vs) => "pair ${Str.join_with(vs.map(|v| v.to_str()), "~")}"
			KeyedText(k, v) => "${k.to_str()}:${v.to_str()}"
			Button(n) => Str.repeat("+", n.max(1))
		},
	)
}

## Where the generator's typed levels put a body. Below `Last`, and below a
## row's own layer, a `Layer` or an `Each` draws its body in place and adds
## no scope.
Level : [Root, Second, Third, Last, InRow, Flat]

level_below : Level -> Try({ layer : Level, row : Level }, [InPlace])
level_below = |level| match level {
	Root => Ok({ layer: Second, row: InRow })
	Second => Ok({ layer: Third, row: InRow })
	Third => Ok({ layer: Last, row: InRow })
	Last => Ok({ layer: Flat, row: Flat })
	InRow => Ok({ layer: Last, row: Flat })
	Flat => Err(InPlace)
}

## What a node can read and write where it is built: how many layers are on
## its path (the generator's values, one per layer, so a kernel layer index
## is a position among them) and which of those are states.
Scope : { depth : U64, wrs : List(U64) }

## The layer a node's index names.
val_of : Scope, U64 -> Kernel.Expr
val_of = |scope, i| Rd(Layer(Reference.place(scope.depth, i)))

## The state a button's index names. The root is always writable.
wrote : Scope, U64 -> U64
wrote = |scope, i| Reference.pick(scope.wrs, i, 0)

## What a `When`, a `Switch` or an `Each` follows.
chosen : Scope, Reference.Sel -> Kernel.Expr
chosen = |scope, sel| match sel {
	One(i) => val_of(scope, i)
	Two(i, j) => Add(val_of(scope, i), val_of(scope, j))
}

## A click's write of one state: add 1.
plus_one : U64 -> Kernel.Write
plus_one = |d| { at: Layer(d), value: Add(Rd(Layer(d)), Lit(1)) }

## The kernel nodes one generated node becomes, spliced into its block.
nodes : Scope, Level, Reference.Node -> List(Kernel.Node)
nodes = |scope, level, n| match n {
	Show(i) => [Show(val_of(scope, i))]
	Guard(_) | Control(_) | Watch(_, _) => []
	Bump(i) => [Bump([plus_one(wrote(scope, i))])]
	Bump2(i, j) => [Bump([plus_one(wrote(scope, i)), plus_one(wrote(scope, j))])]
	Pair(i, j) =>
	# A `derive` of value `i` as `2x + 1`, and below it one text of value
	# `i`, the derived value and value `j`.
		[Derive(Add(Mul(val_of(scope, i), Lit(2)), Lit(1)), [Joined([val_of(scope, i), Rd(Layer(scope.depth)), val_of(scope, j)])])]
	When(sel, yes, no) => [When(Eq(Mod(chosen(scope, sel), Lit(2)), Lit(0)), block(scope, level, yes), block(scope, level, no))]
	Switch(sel, a, b, c) => [Switch(chosen(scope, sel), block(scope, level, a), block(scope, level, b), block(scope, level, c))]
	Layer(kind, i, body) => match level_below(level) {
		Err(InPlace) => block(scope, level, body)
		Ok(below) => {
			d = scope.depth
			if kind % 5 == 0 {
				[State(0, [Show(Rd(Layer(d))), Bump([plus_one(d)])].concat(block({ depth: d + 1, wrs: scope.wrs.append(d) }, below.layer, body)))]
			} else {
				x = val_of(scope, i)
				e = if kind % 5 != 1 {
					Add(x, Lit(7))
				} else if (kind // 5) % 2 == 0 {
					Add(Mul(x, Lit(2)), Lit(1))
				} else {
					Div(x, Lit(2))
				}
				[Derive(e, [Show(Rd(Layer(d)))].concat(block({ ..scope, depth: d + 1 }, below.layer, body)))]
			}
		}
	}
	Each(sel, body) => match level_below(level) {
		Err(InPlace) => block(scope, level, body)
		Ok(below) => [Each(chosen(scope, sel), [Keyed(Rd(Layer(scope.depth)))].concat(block({ ..scope, depth: scope.depth + 1 }, below.row, body)))]
	}
}

block : Scope, Level, List(Reference.Node) -> List(Kernel.Node)
block = |scope, level, ns| ns.fold([], |acc, n| acc.concat(nodes(scope, level, n)))

## The kernel draws a tree's mount as the value model does.
expect {
	tree : List(Reference.Node)
	tree = [Layer(0, 0, [Layer(0, 0, [Pair(2, 1), Bump2(1, 2)])])]
	Translation.reference(tree, []).page == Reference.texts(Reference.page(tree, []))
}

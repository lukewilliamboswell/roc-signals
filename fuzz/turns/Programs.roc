import Kernel exposing [Node, Prog, Ref]

## Programs from a stream of choices. Arbitrary digits give an arbitrary
## program, so a fuzzer's bytes decode into one; counting through every
## stream the generator can ask for (`next_digits`) gives every program
## within the bounds (a program repeats where the size bound cuts a block
## short of the length chosen for it).
##
## This generator is the kernel's own, wider than the structure target's:
## store cells, selectors over two reads, `Switch`, and writes of any
## amount. It drives the turn target; the structure target's generated
## trees reach the kernel through that target's translation.
Programs := [].{

	## The bounds of a program.
	## - `depth`: nesting of sites; `length`: children of a block; `fuel`:
	##   sites in a program;
	## - `cells`: store cells; `menu`: reader expressions (2 has one read,
	##   5 has two); `kinds`: site kinds (6 leaves out `Switch`);
	## - `inits`: a state starts at 0 to `inits - 1`; `amounts`: a write adds
	##   1 to `amounts`;
	## - `own`: whether a state shows itself and has a button of its own,
	##   and a row shows its key and item.
	Bounds : { depth : U64, length : U64, fuel : U64, cells : U64, menu : U64, kinds : U64, inits : U64, amounts : U64, own : [Own, Bare] }

	## The bounds a fuzzer's bytes decode under.
	wide : Bounds
	wide = { depth: 4, length: 3, fuel: 14, cells: 2, menu: 5, kinds: 7, inits: 2, amounts: 2, own: Own }

	## The program a stream of digits decodes to, and the radix of every
	## choice it asked.
	decode : Bounds, List(U64) -> { prog : Prog, radices : List(U64) }
	decode = |bounds, digits| {
		(body, g) = gen_block(bounds, [], bounds.depth, { digits, pos: 0, radices: [], fuel: bounds.fuel })
		{ prog: { cells: List.repeat(0, bounds.cells), body }, radices: g.radices }
	}

	## The next stream in the count through every stream, or `Err(Done)`
	## after the last.
	next_digits : List(U64), List(U64) -> Try(List(U64), [Done])
	next_digits = |digits, radices| {
		var $i = radices.len()
		while $i > 0 {
			$i = $i - 1
			radix = radices.get($i) ?? 1
			d = (digits.get($i) ?? 0) % radix
			if d + 1 < radix {
				var $prefix = []
				for j in 0.U64..<$i {
					$prefix = $prefix.append((digits.get(j) ?? 0) % (radices.get(j) ?? 1))
				}
				return Ok($prefix.append(d + 1))
			}
		}
		Err(Done)
	}

	## The programs of the first `limit` streams of the count through every
	## stream within the bounds, in the order the count reaches them. A
	## program the size bound cuts short can come more than once.
	every : Bounds, U64 -> List(Prog)
	every = |bounds, limit| {
		var $digits = []
		var $out = []
		var $n = 0
		while $n < limit {
			{ prog, radices } = decode(bounds, $digits)
			$out = $out.append(prog)
			$n = $n + 1
			match next_digits($digits, radices) {
				Ok(next) => {
					$digits = next
				}
				Err(Done) => {
					$n = limit
				}
			}
		}
		$out
	}
}

## The generator's state: the digits, how many it has read, the radix of
## each choice and the sites it may still add.
Gen : { digits : List(U64), pos : U64, radices : List(U64), fuel : U64 }

## A choice among `n`, recorded with its radix so that the streams that
## reach different programs can be counted through.
choose : Gen, U64 -> (U64, Gen)
choose = |g, n|
	if n <= 1 {
		(0, g)
	} else {
		((g.digits.get(g.pos) ?? 0) % n, { ..g, pos: g.pos + 1, radices: g.radices.append(n) })
	}

## A read of a layer in scope or a cell, innermost layers first, so a short
## stream reads what is nearest. `scope` holds `Bool.True` for a state.
pick_ref : Gen, List(Bool), U64 -> (Try(Ref, [Nothing]), Gen)
pick_ref = |g, scope, cells| {
	n = scope.len() + cells
	if n == 0 {
		(Err(Nothing), g)
	} else {
		(k, g1) = choose(g, n)
		(Ok(if (k < scope.len()) Layer(scope.len() - 1 - k) else Cell(k - scope.len())), g1)
	}
}

gen_expr : Programs.Bounds, List(Bool), Gen -> (Kernel.Expr, Gen)
gen_expr = |bounds, scope, g| match pick_ref(g, scope, bounds.cells) {
	(Err(Nothing), g1) => (Lit(1), g1)
	(Ok(a), g1) => {
		(k, g2) = choose(g1, bounds.menu)
		match k {
			0 => (Rd(a), g2)
			1 => (Mod(Rd(a), Lit(2)), g2)
			_ => match pick_ref(g2, scope, bounds.cells) {
				(Err(Nothing), g3) => (Rd(a), g3)
				(Ok(b), g3) => {
					e = match k {
						2 => Add(Rd(a), Rd(b))
						3 => Eq(Rd(a), Rd(b))
						_ => Mod(Add(Rd(a), Rd(b)), Lit(2))
					}
					(e, g3)
				}
			}
		}
	}
}

bump_of : Ref, U64 -> Kernel.Write
bump_of = |r, amount| { at: r, value: Add(Rd(r), Lit((amount + 1).to_i64_wrap())) }

gen_handler : Programs.Bounds, List(Bool), Gen -> (Try(List(Kernel.Write), [Nothing]), Gen)
gen_handler = |bounds, scope, g| {
	# The states in scope, innermost first, then the cells.
	var $choices = []
	var $at = scope.len()
	while $at > 0 {
		$at = $at - 1
		if scope.get($at) == Ok(Bool.True) {
			$choices = $choices.append(Layer($at))
		}
	}
	for c in 0.U64..<bounds.cells {
		$choices = $choices.append(Cell(c))
	}
	choices = $choices
	if choices.is_empty() {
		(Err(Nothing), g)
	} else {
		(a, g1) = choose(g, choices.len())
		(amount, g2) = choose(g1, bounds.amounts)
		first = choices.get(a) ?? Cell(0)
		(two, g3) = if (choices.len() > 1) choose(g2, 2) else (0, g2)
		if two == 1 {
			rest = choices.drop_if(|t| t == first)
			(b, g4) = choose(g3, rest.len())
			(Ok([bump_of(first, amount), bump_of(rest.get(b) ?? Cell(0), amount)]), g4)
		} else {
			(Ok([bump_of(first, amount)]), g3)
		}
	}
}

gen_node : Programs.Bounds, List(Bool), U64, Gen -> (Node, Gen)
gen_node = |bounds, scope, depth, g| {
	(kind, g1) = choose(g, if (depth == 0) 2 else bounds.kinds)
	below = if (depth == 0) 0 else depth - 1
	match kind {
		0 => {
			(e, g2) = gen_expr(bounds, scope, g1)
			(Show(e), g2)
		}
		1 => match gen_handler(bounds, scope, g1) {
			(Ok(h), g2) => (Bump(h), g2)
			(Err(Nothing), g2) => {
				(e, g3) = gen_expr(bounds, scope, g2)
				(Show(e), g3)
			}
		}
		2 => {
			(init, g2) = choose(g1, bounds.inits)
			d = scope.len()
			own = match bounds.own {
				Own => [Show(Rd(Layer(d))), Bump([bump_of(Layer(d), 0)])]
				Bare => []
			}
			(body, g3) = gen_block(bounds, scope.append(Bool.True), below, g2)
			(State(init.to_i64_wrap(), own.concat(body)), g3)
		}
		3 => {
			(e, g2) = gen_expr(bounds, scope, g1)
			(body, g3) = gen_block(bounds, scope.append(Bool.False), below, g2)
			(Derive(e, body), g3)
		}
		4 => {
			(sel, g2) = gen_expr(bounds, scope, g1)
			(yes, g3) = gen_block(bounds, scope, below, g2)
			(no, g4) = gen_block(bounds, scope, below, g3)
			(When(sel, yes, no), g4)
		}
		5 => {
			(src, g2) = gen_expr(bounds, scope, g1)
			own = match bounds.own {
				Own => [Keyed(Rd(Layer(scope.len())))]
				Bare => []
			}
			(body, g3) = gen_block(bounds, scope.append(Bool.False), below, g2)
			(Each(src, own.concat(body)), g3)
		}
		_ => {
			(sel, g2) = gen_expr(bounds, scope, g1)
			(a, g3) = gen_block(bounds, scope, below, g2)
			(b, g4) = gen_block(bounds, scope, below, g3)
			(c, g5) = gen_block(bounds, scope, below, g4)
			(Switch(sel, a, b, c), g5)
		}
	}
}

gen_block : Programs.Bounds, List(Bool), U64, Gen -> (List(Node), Gen)
gen_block = |bounds, scope, depth, g| {
	(n, g1) = choose(g, bounds.length + 1)
	var $g = g1
	var $out = []
	var $k = 0
	while $k < n and $g.fuel > 0 {
		(node, g2) = gen_node(bounds, scope, depth, { ..$g, fuel: $g.fuel - 1 })
		$out = $out.append(node)
		$g = g2
		$k = $k + 1
	}
	($out, $g)
}

## The empty stream decodes to the empty program, and counting through the
## streams of a tiny world reaches every program in it.
expect {
	tiny = { depth: 1, length: 1, fuel: 1, cells: 1, menu: 1, kinds: 2, inits: 1, amounts: 1, own: Bare }
	Programs.every(tiny, 100).map(|p| p.body) == [[], [Show(Rd(Cell(0)))], [Bump([{ at: Cell(0), value: Add(Rd(Cell(0)), Lit(1)) }])]]
}

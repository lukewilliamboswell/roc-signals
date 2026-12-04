## Programs as data: a first-order description of a page, with its app code
## (expressions, handlers) first-order too, so that a program can be
## generated, compared and printed. Every model of this target is written
## over it: the reference (`Meaning`), the second specification of a turn's
## work (`Work`) and the incremental algorithm under test (`Incremental`).
## The structure target's generated trees reach it through its own
## translation. This module imports nothing of the platform or the engine.
##
## Trusted for: what a program is, what its expressions read and what they
## evaluate to.
Kernel := [].{

	## What a reader can read: a layer, named by its index on the path from
	## the root (a `State`, a `Derive` and a row each add one), or a store
	## cell.
	Ref : [Layer(U64), Cell(U64)]

	## An expression of app code. `Mod` and `Div` are Euclidean, so a
	## remainder is never negative.
	Expr := [Lit(I64), Rd(Ref), Add(Expr, Expr), Mul(Expr, Expr), Mod(Expr, Expr), Div(Expr, Expr), Eq(Expr, Expr)].{
		is_eq : _
		to_hash : _
	}

	## One write of a handler: the layer or cell it stores to, and the value.
	Write : { at : Ref, value : Expr }

	## A site. `Show` is a text hole; `Joined` one text hole showing several
	## values together; `Keyed` a text hole inside a row showing the row's
	## key beside a value; `Bump` a button whose click makes its writes, in
	## order, as one event; `State`, `Derive` and each row of `Each` add a
	## layer for their body; `When` and `Switch` select a branch.
	Node := [
		Show(Expr),
		Joined(List(Expr)),
		Keyed(Expr),
		Bump(List(Write)),
		State(I64, List(Node)),
		Derive(Expr, List(Node)),
		When(Expr, List(Node), List(Node)),
		Switch(Expr, List(Node), List(Node), List(Node)),
		Each(Expr, List(Node)),
	].{
		is_eq : _
		to_hash : _
	}

	## A program: the store's cells at the start, and the page's sites.
	Prog : { cells : List(I64), body : List(Node) }

	## A row an `Each` draws: its key, its identity, and the item its body
	## reads as its layer.
	Row : { key : I64, item : I64 }

	## The cells, and the layers on the path, outermost first.
	Env : { cells : List(I64), layers : List(I64) }

	## One step of a structural identity: a child position in a block, the
	## branch taken, or a row's key.
	Step : [C(U64), B(U64), R(I64)]

	## Structural identity: the path of steps from the root.
	Ident : List(Step)

	## What a write names once its button is drawn: a state site, by its
	## identity, or a cell.
	Target : [StateAt(Ident), CellAt(U64)]

	## A signature abstraction: layer `i` is bit `2 * (i % lm)` and cell `c`
	## bit `2 * (c % cm) + 1`, where 0 means no wrapping. It may alias two
	## reads and never drops one. The engine's is `{ lm: 64, cm: 64 }`.
	Alpha : { lm : U64, cm : U64 }

	## Evaluate an expression over any reader of refs.
	eval : Expr, (Ref -> I64) -> I64
	eval = |expr, read| match expr {
		Lit(n) => n
		Rd(r) => read(r)
		Add(a, b) => eval(a, read) + eval(b, read)
		Mul(a, b) => eval(a, read) * eval(b, read)
		Mod(a, b) => emod(eval(a, read), eval(b, read))
		Div(a, b) => ediv(eval(a, read), eval(b, read))
		Eq(a, b) => if (eval(a, read) == eval(b, read)) 1 else 0
	}

	## The exact read signature of an expression, in order.
	reads : Expr -> List(Ref)
	reads = |expr| match expr {
		Lit(_) => []
		Rd(r) => [r]
		Add(a, b) | Mul(a, b) | Mod(a, b) | Div(a, b) | Eq(a, b) => reads(a).concat(reads(b))
	}

	## The Euclidean remainder: never negative for a positive divisor, and
	## the dividend itself for a divisor of 0.
	emod : I64, I64 -> I64
	emod = |a, b| if b == 0 {
		a
	} else {
		r = a % b
		if (r < 0) r + b.abs() else r
	}

	## The Euclidean quotient, 0 for a divisor of 0.
	ediv : I64, I64 -> I64
	ediv = |a, b| if (b == 0) 0 else (a - emod(a, b)) // b

	## The rows an `Each` draws for a value, in order. Key `k` of 0 to 4 is
	## drawn unless `(x + k) % 4` is 0, and no row is drawn when `x % 6` is
	## 5; the keys are ordered by `(k * m) % 5` with `m = 1 + (x / 2) % 4`;
	## a row's item is `k + 10 * ((x / 3) % 3)`, so a kept key's item can
	## change. A negative value counts as 0. This is the structure
	## generator's `rows_of`.
	rows_of : I64 -> List(Row)
	rows_of = |v| {
		x = if (v < 0) 0 else v.to_u64_wrap()
		# The key at position p of the order is p times the inverse of m modulo 5.
		inverse = match 1 + (x // 2) % 4 {
			1 => 1
			2 => 3
			3 => 2
			_ => 4
		}
		[0, 1, 2, 3, 4].map(|p| (p * inverse) % 5).keep_if(|k| x % 6 != 5 and (x + k) % 4 != 0).map(|k| { key: k.to_i64_wrap(), item: (k + 10 * ((x // 3) % 3)).to_i64_wrap() })
	}

	## A list with the entry at `i` replaced; an index past the end changes
	## nothing.
	put : List(a), U64, a -> List(a)
	put = |list, i, x| list.set(i, x) ?? list

	## Read a ref in an environment; anything missing reads 0.
	get : Env, Ref -> I64
	get = |env, r| match r {
		Layer(i) => env.layers.get(i) ?? 0
		Cell(c) => env.cells.get(c) ?? 0
	}

	## The environment below a new layer holding `v`.
	push : Env, I64 -> Env
	push = |env, v| { ..env, layers: env.layers.append(v) }

	## The writes a handler makes where its button is drawn, in order, with
	## the value each stores. Writes compose: each right-hand side reads the
	## environment with the event's earlier writes applied to what they
	## wrote. Nothing else follows them within the event: a `Derive` or a
	## row read by a later right-hand side holds its value from before the
	## event. A write to a layer that is not `writable` (a `Derive` or a
	## row) or to a cell the store does not have is no write.
	writes : List(Write), Env, (U64 -> Bool) -> List({ at : Ref, value : I64 })
	writes = |handler, env, writable| {
		var $now = env
		var $out = []
		for w in handler {
			now = $now
			value = eval(w.value, |r| get(now, r))
			match w.at {
				Cell(c) =>
					if c < now.cells.len() {
						$now = { ..now, cells: put(now.cells, c, value) }
						$out = $out.append({ at: w.at, value })
					}
				Layer(i) =>
					if writable(i) {
						$now = { ..now, layers: put(now.layers, i, value) }
						$out = $out.append({ at: w.at, value })
					}
			}
		}
		$out
	}

	## The key of the innermost row on an identity, which a `Keyed` text
	## shows; 0 outside every row.
	row_key : Ident -> I64
	row_key = |id| id.fold(
		0,
		|key, step| match step {
			R(k) => k
			_ => key
		},
	)

	## The exact abstraction: every layer and every cell has a bit of its own.
	exact : Alpha
	exact = { lm: 0, cm: 0 }

	## The bit a read sets under an abstraction. Generated programs nest
	## far fewer than 32 layers and hold far fewer than 32 cells, so a bit
	## above 63 is a generator out of its bounds.
	bit : Alpha, Ref -> U64
	bit = |alpha, r| {
		b = match r {
			Layer(i) => 2 * (if (alpha.lm == 0) i else i % alpha.lm)
			Cell(c) => 2 * (if (alpha.cm == 0) c else c % alpha.cm) + 1
		}
		if b > 63 {
			crash "Kernel.bit: a read past 31 layers or cells has no bit"
		}
		b
	}

	## The mask of one read.
	mask : Alpha, Ref -> U64
	mask = |alpha, r| (1.U64).shl_wrap(bit(alpha, r).to_u8_wrap())

	## The signature of a list of reads.
	sig : Alpha, List(Ref) -> U64
	sig = |alpha, rs| rs.fold(0, |m, r| m.bitwise_or(mask(alpha, r)))

	## Whether two masks share a bit.
	hit : U64, U64 -> Bool
	hit = |a, b| a.bitwise_and(b) != 0

	## The static reads of a site, unmounted branches included.
	reads_node : Node -> List(Ref)
	reads_node = |n| match n {
		Show(e) | Keyed(e) => reads(e)
		Joined(es) => es.fold([], |acc, e| acc.concat(reads(e)))
		Bump(_) => []
		State(_, body) => reads_block(body)
		Derive(e, body) => reads(e).concat(reads_block(body))
		When(sel, yes, no) => reads(sel).concat(reads_block(yes)).concat(reads_block(no))
		Switch(sel, a, b, c) => reads(sel).concat(reads_block(a)).concat(reads_block(b)).concat(reads_block(c))
		Each(src, body) => reads(src).concat(reads_block(body))
	}

	## The static reads of a block.
	reads_block : List(Node) -> List(Ref)
	reads_block = |ns| ns.fold([], |acc, n| acc.concat(reads_node(n)))
}

## A key leaves and comes back as the value grows, the empty list is
## reached, keys move and a kept key's item changes; this is the structure
## generator's `rows_of`.
expect {
	keys = |x| Kernel.rows_of(x).map(|row| row.key)
	{ x0: keys(0), x1: keys(1), x2: keys(2), x5: keys(5), items: Kernel.rows_of(3) } == {
		x0: [1, 2, 3],
		x1: [0, 1, 2, 4],
		x2: [0, 3, 1, 4],
		x5: [],
		items: [{ key: 0, item: 10 }, { key: 3, item: 13 }, { key: 4, item: 14 }, { key: 2, item: 12 }],
	}
}

## Division and remainder are Euclidean.
expect [Kernel.emod(-7, 3), Kernel.ediv(-7, 3), Kernel.emod(7, 3), Kernel.ediv(7, 2), Kernel.ediv(1, 0)] == [2, -3, 1, 3, 0]

## A second write reads the first: two writes of one layer add twice.
expect {
	plus_one : Kernel.Write
	plus_one = { at: Layer(0), value: Add(Rd(Layer(0)), Lit(1)) }
	Kernel.writes([plus_one, plus_one], { cells: [], layers: [5] }, |_| Bool.True) == [{ at: Layer(0), value: 6 }, { at: Layer(0), value: 7 }]
}

## A write to a layer that is not writable, or to a missing cell, is no write.
expect Kernel.writes([{ at: Layer(0), value: Lit(1) }, { at: Cell(3), value: Lit(1) }], { cells: [0], layers: [0] }, |_| Bool.False) == []

## The innermost row key on an identity.
expect [Kernel.row_key([C(0), R(3), C(1), R(4), C(0)]), Kernel.row_key([C(0)])] == [4, 0]

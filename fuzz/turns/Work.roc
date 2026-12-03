import Kernel exposing [Alpha, Env, Ident, Node, Prog, Ref]
import Meaning exposing [World]

## What a turn may do, said from the reference alone: for every reader live
## after the turn, the environment an evaluation of it must see, whether
## the turn evaluates it at all, which texts it sets and which scopes it
## creates. It compares the world before a turn with the world after it; it
## is a specification, not an algorithm, and carries no state.
##
## This is a second specification beside `Meaning`: `Meaning` says what the
## page is, this module says how much work a turn may do and which reader
## may see what. Trusted for: the due set (the readers a turn must evaluate,
## under a signature abstraction), the environment each evaluation must
## see, the texts set and the scopes created. Its evaluation count is the
## kernel's: holes, `Joined` holes, selectors, list reads and `Derive`
## inputs. It is not the engine's counter of evaluations, which also counts
## what the kernel leaves out; the structure target's count model relates
## the two.
Work := [].{

	## A reader live after the turn: what it reads, the environment an
	## evaluation must see, whether the turn evaluates it, and whether it is
	## a hole of a surviving scope whose text changes.
	Reading : { id : Ident, reads : List(Ref), env : Env, due : Bool, text : Bool }

	## What a turn may do: its readers, and the branches and rows it creates.
	Expected : { readers : List(Reading), created : List(Ident) }

	## What the turn from `w0` to `w1`, which wrote `ws`, may do.
	expect_turn : Alpha, Prog, World, World, List(Meaning.Written) -> Expected
	expect_turn = |alpha, p, w0, w1, ws| {
		written = ws.keep_oks(
			|w| match w.target {
				StateAt(id) => Ok(id)
				CellAt(_) => Err(NotAState)
			},
		)
		cells = ws.keep_oks(
			|w| match w.target {
				CellAt(c) => Ok(Cell(c))
				StateAt(_) => Err(NotACell)
			},
		)
		delta = { alpha, w0, w1, written }
		facts = block(delta, Was({ cells: w0.cells, layers: [] }), { cells: w1.cells, layers: [] }, Kernel.sig(alpha, cells), [], p.body)
		{
			readers: facts.keep_oks(
				|f| match f {
					Reader(r) => Ok(r)
					Created(_) => Err(NotAReader)
				},
			),
			created: facts.keep_oks(
				|f| match f {
					Created(id) => Ok(id)
					Reader(_) => Err(NotCreated)
				},
			),
		}
	}

	## How many evaluations a turn must make, with exact signatures: the
	## kernel's count.
	due_count : Prog, World, World, List(Meaning.Written) -> U64
	due_count = |p, w0, w1, ws| expect_turn(Kernel.exact, p, w0, w1, ws).readers.keep_if(|r| r.due).len()
}

Fact : [Reader(Work.Reading), Created(Ident)]

## The turn: its abstraction, both worlds and the state sites it wrote.
Delta : { alpha : Alpha, w0 : World, w1 : World, written : List(Ident) }

## The environment before the turn, or `New` in a scope the turn creates.
Old : [Was(Env), New]

value_in : Env, Kernel.Expr -> I64
value_in = |env, e| Kernel.eval(e, |r| Kernel.get(env, r))

is_new : Old -> Bool
is_new = |old| match old {
	New => Bool.True
	Was(_) => Bool.False
}

old_value : Old, Kernel.Expr -> Try(I64, [New])
old_value = |old, e| match old {
	Was(o) => Ok(value_in(o, e))
	New => Err(New)
}

push_old : Old, I64 -> Old
push_old = |old, v| match old {
	Was(o) => Was(Kernel.push(o, v))
	New => New
}

held_or : List(Meaning.Held), Ident, I64 -> I64
held_or = |held, id, init| match held.find_first(|h| h.id == id) {
	Ok(h) => h.value
	Err(_) => init
}

## A branch or row's scope: kept when it was live and stays, created when
## its parent was live and it was not.
scope : Old, Bool, Ident -> (Old, List(Fact))
scope = |old, same, id|
	if !is_new(old) and !same {
		(New, [Created(id)])
	} else {
		(if (same) old else New, [])
	}

reader : Delta, Old, Env, U64, { id : Ident, reads : List(Ref), changed : Bool } -> Fact
reader = |x, old, new, m, { id, reads, changed }|
	Reader({ id, reads, env: new, due: is_new(old) or Kernel.hit(Kernel.sig(x.alpha, reads), m), text: changed })

## `m` is the abstracted signature of what changed above.
node : Delta, Old, Env, U64, Ident, Node -> List(Fact)
node = |x, old, new, m, id, n| match n {
	Show(e) | Keyed(e) => {
		changed = match old_value(old, e) {
			Ok(v0) => v0 != value_in(new, e)
			Err(New) => Bool.False
		}
		[reader(x, old, new, m, { id, reads: Kernel.reads(e), changed })]
	}
	Joined(es) => {
		changed = match old {
			Was(o) => es.map(|e| value_in(o, e)) != es.map(|e| value_in(new, e))
			New => Bool.False
		}
		[reader(x, old, new, m, { id, reads: es.fold([], |acc, e| acc.concat(Kernel.reads(e))), changed })]
	}
	Bump(_) => []
	State(init, body) => {
		v0 = held_or(x.w0.held, id, init)
		v1 = held_or(x.w1.held, id, init)
		inner = if (x.written.contains(id)) m.bitwise_or(Kernel.mask(x.alpha, Layer(new.layers.len()))) else m
		block(x, push_old(old, v0), Kernel.push(new, v1), inner, id, body)
	}
	Derive(e, body) => {
		v1 = value_in(new, e)
		due = is_new(old) or Kernel.hit(Kernel.sig(x.alpha, Kernel.reads(e)), m)
		changed = match old_value(old, e) {
			Ok(v0) => v0 != v1
			Err(New) => Bool.False
		}
		inner = if (due and changed) m.bitwise_or(Kernel.mask(x.alpha, Layer(new.layers.len()))) else m
		below = match old {
			Was(o) => Was(Kernel.push(o, value_in(o, e)))
			New => New
		}
		[Reader({ id, reads: Kernel.reads(e), env: new, due, text: Bool.False })].concat(block(x, below, Kernel.push(new, v1), inner, id, body))
	}
	When(sel, yes, no) => {
		k = value_in(new, sel) != 0
		same = match old_value(old, sel) {
			Ok(v0) => (v0 != 0) == k
			Err(New) => Bool.False
		}
		rd = reader(x, old, new, m, { id, reads: Kernel.reads(sel), changed: Bool.False })
		(branch, body) = if (k) (0, yes) else (1, no)
		(old2, made) = scope(old, same, id.append(B(branch)))
		[rd].concat(made).concat(block(x, old2, new, m, id.append(B(branch)), body))
	}
	Switch(sel, a, b, c) => {
		k = Kernel.emod(value_in(new, sel), 3).to_u64_wrap()
		same = match old_value(old, sel) {
			Ok(v0) => Kernel.emod(v0, 3).to_u64_wrap() == k
			Err(New) => Bool.False
		}
		rd = reader(x, old, new, m, { id, reads: Kernel.reads(sel), changed: Bool.False })
		(old2, made) = scope(old, same, id.append(B(k.min(2))))
		body = match k {
			0 => a
			1 => b
			_ => c
		}
		[rd].concat(made).concat(block(x, old2, new, m, id.append(B(k.min(2))), body))
	}
	Each(src, body) => {
		# A kept row is a layer: when its item changes, its bit is added for
		# its own body, as a changed `Derive`'s is.
		rows0 = match old_value(old, src) {
			Ok(v0) => Kernel.rows_of(v0)
			Err(New) => []
		}
		rd = reader(x, old, new, m, { id, reads: Kernel.reads(src), changed: Bool.False })
		Kernel.rows_of(value_in(new, src)).fold(
			[rd],
			|acc, row| {
				item0 = rows0.find_first(|r0| r0.key == row.key).map_ok(|r0| r0.item)
				(old2, made) = scope(old, item0.is_ok(), id.append(R(row.key)))
				inner = if (!is_new(old2) and item0 != Ok(row.item)) m.bitwise_or(Kernel.mask(x.alpha, Layer(new.layers.len()))) else m
				acc.concat(made).concat(block(x, push_old(old2, item0 ?? row.item), Kernel.push(new, row.item), inner, id.append(R(row.key)), body))
			},
		)
	}
}

block : Delta, Old, Env, U64, Ident, List(Node) -> List(Fact)
block = |x, old, new, m, id, ns| {
	var $out = []
	var $i = 0
	for n in ns {
		$out = $out.concat(node(x, old, new, m, id.append(C($i)), n))
		$i = $i + 1
	}
	$out
}

## A click that writes a state wakes its readers below it and no others,
## and a reader of a cell nobody wrote is not due.
expect {
	p : Prog
	p = { cells: [0], body: [State(0, [Show(Rd(Layer(0))), Show(Rd(Cell(0))), Bump([{ at: Layer(0), value: Add(Rd(Layer(0)), Lit(1)) }])])] }
	w0 = Meaning.start(p)
	ev = [C(0), C(2)]
	ws = Meaning.clicked_writes(p, w0, ev) ?? []
	w1 = Meaning.step(p, w0, ev) ?? w0
	got = Work.expect_turn(Kernel.exact, p, w0, w1, ws)
	(got.readers.map(|r| (r.id, r.due, r.text)), got.created) == ([([C(0), C(0)], Bool.True, Bool.True), ([C(0), C(1)], Bool.False, Bool.False)], [])
}

import Kernel exposing [Env, Ident, Node, Prog, Target]

## The reference: what a turn means. The page is drawn from scratch, and a
## turn is "apply the event's writes, then draw again". Nothing here is
## incremental, and it shares nothing with the algorithm it judges but the
## kernel.
##
## Trusted for: the page after a turn, the local state that survives it (a
## state lives exactly while its identity, its path with every branch and
## row key on it, is live) and how one event's writes compose. This is the
## statement design.md's "Propagation: Turns, Ordering, and Pruning" and
## "Identity" are held to: where the engine, the structure target's value
## model or the incremental algorithm disagrees with it, it decides, unless
## design.md says otherwise, and then design.md changes first.
Meaning := [].{

	## What a click on a button writes: where, and the value.
	Written : { target : Target, value : I64 }

	## What drawing yields at an identity: a hole's text, a `Joined` hole's
	## values, a `Keyed` hole's row key and value, a live button and what a
	## click writes, or a live local state (which is not on the page).
	Item : [Text(I64), Texts(List(I64)), KeyedText(I64, I64), Button(List(Written)), Live(I64)]

	## Everything live, in document order.
	Drawn : { id : Ident, item : Item }

	## Local state carried by structural identity.
	Held : { id : Ident, value : I64 }

	## An instance as the reference holds it: the store and the live local
	## states.
	World : { cells : List(I64), held : List(Held) }

	## What the page shows: a text, a `Joined` text, a row's `key:value`
	## text, or a button and how many writes its click makes.
	Leaf : [Text(I64), Texts(List(I64)), KeyedText(I64, I64), Button(U64)]

	## The page drawn from scratch for a world.
	view : Prog, World -> List(Drawn)
	view = |p, w| block(w.held, { cells: w.cells, layers: [] }, [], [], p.body)

	## The local states a drawing holds.
	held_of : List(Drawn) -> List(Held)
	held_of = |drawn| drawn.keep_oks(
		|d| match d.item {
			Live(value) => Ok({ id: d.id, value })
			_ => Err(NotHeld)
		},
	)

	## The world a program mounts to: every state at its start.
	start : Prog -> World
	start = |p| { cells: p.cells, held: held_of(view(p, { cells: p.cells, held: [] })) }

	## What a click at the button `ev` writes, or `Err(NoButton)` when no live
	## button is there.
	clicked_writes : Prog, World, Ident -> Try(List(Written), [NoButton])
	clicked_writes = |p, w, ev| match view(p, w).find_first(|d| d.id == ev) {
		Ok({ item: Button(ws), .. }) => Ok(ws)
		_ => Err(NoButton)
	}

	## One turn: every write in order, then the page from scratch. The last
	## line is the survival rule: a local state is carried exactly when its
	## identity is live before and after.
	step : Prog, World, Ident -> Try(World, [NoButton])
	step = |p, w, ev| {
		ws = clicked_writes(p, w, ev)?
		w1 = ws.fold(
			w,
			|acc, { target, value }| match target {
				CellAt(c) => { ..acc, cells: Kernel.put(acc.cells, c, value) }
				StateAt(id) => { ..acc, held: acc.held.map(|h| if (h.id == id) { id, value } else h) }
			},
		)
		Ok({ ..w1, held: held_of(view(p, w1)) })
	}

	## The page of a drawing, by identity.
	page_of : List(Drawn) -> List({ id : Ident, leaf : Leaf })
	page_of = |drawn| drawn.keep_oks(
		|d| match d.item {
			Text(x) => Ok({ id: d.id, leaf: Text(x) })
			Texts(xs) => Ok({ id: d.id, leaf: Texts(xs) })
			KeyedText(k, x) => Ok({ id: d.id, leaf: KeyedText(k, x) })
			Button(ws) => Ok({ id: d.id, leaf: Button(ws.len()) })
			Live(_) => Err(NotOnPage)
		},
	)

	## The leaves of the page, in document order.
	leaves : Prog, World -> List(Leaf)
	leaves = |p, w| page_of(view(p, w)).map(|entry| entry.leaf)

	## The live buttons, in document order.
	buttons_of : List(Drawn) -> List(Ident)
	buttons_of = |drawn| drawn.keep_oks(
		|d| match d.item {
			Button(_) => Ok(d.id)
			_ => Err(NotAButton)
		},
	)
}

## What a handler's writes name where its button is drawn. A layer index
## names the state site at that depth on the button's path; a write to a
## `Derive` or a row is no write.
resolve : Env, List([Writable(Ident), Fixed]), List(Kernel.Write) -> List(Meaning.Written)
resolve = |env, sites, handler| {
	writable = |i| match sites.get(i) {
		Ok(Writable(_)) => Bool.True
		_ => Bool.False
	}
	Kernel.writes(handler, env, writable).keep_oks(
		|{ at, value }| match at {
			Cell(c) => Ok({ target: CellAt(c), value })
			Layer(i) => match sites.get(i) {
				Ok(Writable(id)) => Ok({ target: StateAt(id), value })
				_ => Err(NotWritable)
			}
		},
	)
}

held_at : List(Meaning.Held), Ident -> Try(I64, [NotHeld])
held_at = |held, id| match held.find_first(|h| h.id == id) {
	Ok(h) => Ok(h.value)
	Err(_) => Err(NotHeld)
}

## Draw one site at its identity. A state reads what is held at its
## identity, or starts at its initial value.
node : List(Meaning.Held), Env, List([Writable(Ident), Fixed]), Ident, Node -> List(Meaning.Drawn)
node = |held, env, sites, id, n| {
	value_of = |e| Kernel.eval(e, |r| Kernel.get(env, r))
	match n {
		Show(e) => [{ id, item: Text(value_of(e)) }]
		Joined(es) => [{ id, item: Texts(es.map(value_of)) }]
		Keyed(e) => [{ id, item: KeyedText(Kernel.row_key(id), value_of(e)) }]
		Bump(h) => [{ id, item: Button(resolve(env, sites, h)) }]
		State(init, body) => {
			v = held_at(held, id) ?? init
			[{ id, item: Live(v) }].concat(block(held, Kernel.push(env, v), sites.append(Writable(id)), id, body))
		}
		Derive(e, body) => block(held, Kernel.push(env, value_of(e)), sites.append(Fixed), id, body)
		When(sel, yes, no) =>
			if value_of(sel) != 0 {
				block(held, env, sites, id.append(B(0)), yes)
			} else {
				block(held, env, sites, id.append(B(1)), no)
			}
		Switch(sel, a, b, c) => match Kernel.emod(value_of(sel), 3) {
			0 => block(held, env, sites, id.append(B(0)), a)
			1 => block(held, env, sites, id.append(B(1)), b)
			_ => block(held, env, sites, id.append(B(2)), c)
		}
		Each(src, body) => Kernel.rows_of(value_of(src)).fold([], |acc, row| acc.concat(block(held, Kernel.push(env, row.item), sites.append(Fixed), id.append(R(row.key)), body)))
	}
}

## Draw a block: each child at its position.
block : List(Meaning.Held), Env, List([Writable(Ident), Fixed]), Ident, List(Node) -> List(Meaning.Drawn)
block = |held, env, sites, id, ns| {
	var $out = []
	var $i = 0
	for n in ns {
		$out = $out.concat(node(held, env, sites, id.append(C($i)), n))
		$i = $i + 1
	}
	$out
}

## A state's click adds one; a state in a branch the click leaves is not
## carried, and starts again at its initial value when it is drawn again.
expect {
	inc = |i| Bump([{ at: Layer(i), value: Add(Rd(Layer(i)), Lit(1)) }])
	p : Prog
	p = { cells: [], body: [State(0, [inc(0), When(Eq(Mod(Rd(Layer(0)), Lit(2)), Lit(0)), [State(5, [Show(Rd(Layer(1))), inc(1)])], [])])] }
	w0 = Meaning.start(p)
	w1 = Meaning.step(p, w0, [C(0), C(1), B(0), C(0), C(1)]) ?? w0
	w2 = Meaning.step(p, w1, [C(0), C(0)]) ?? w1
	w3 = Meaning.step(p, w2, [C(0), C(0)]) ?? w2
	(Meaning.leaves(p, w1), Meaning.leaves(p, w2), Meaning.leaves(p, w3)) == ([Button(1), Text(6), Button(1)], [Button(1)], [Button(1), Text(5), Button(1)])
}

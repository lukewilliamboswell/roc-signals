import Kernel exposing [Alpha, Env, Ident, Node, Prog]
import Meaning

## The incremental algorithm of design.md's "Propagation: Turns, Ordering,
## and Pruning", as a model: a mounted tree of sites that own their
## storage, one `Changed` pass per turn from the outermost write under
## abstracted signatures, waiting and joining, a `Derive` before what is
## below it, equality pruning, the walk down the event's path, and the
## reconciliation of branches and rows. Its output is patch commands and a
## log of every evaluation.
##
## Trusted for nothing: this is the algorithm under test, not a reference.
## `AsDesigned` follows the design; every other `Bug` is a known-bad
## algorithm, a deliberate defect the rules (`Rules`) and the structure
## target's value and count models must each catch. It imports nothing of
## the engine, which is held to the same references by the structure target.
Incremental := [].{

	## Which algorithm: the design's, or one of ten known-bad ones.
	## - `TwoPassInner`, `TwoPassOuter`: a pass per written thing, innermost
	##   or outermost first;
	## - `NoJoinKeep`: a waiting layer the pass reaches does not join, and the
	##   walk refreshes it; `NoJoinClear`: it does not join and stops waiting;
	## - `PerWrite`: each write of an event is settled before the next is
	##   applied;
	## - `RowReset`: a list change rebuilds the rows it keeps;
	##   `RowResurrect`: a key that returns finds its old local state;
	## - `NoWalk`: no walk after the pass;
	## - `UnderSig`: a reader's signature keeps only its first read;
	## - `PruneWakes`: a `Derive` that recomputed an equal value still wakes
	##   its readers.
	Bug : [AsDesigned, TwoPassInner, TwoPassOuter, NoJoinKeep, NoJoinClear, PerWrite, RowReset, RowResurrect, NoWalk, UnderSig, PruneWakes]

	## The signature abstraction and the algorithm.
	Cfg : { alpha : Alpha, bug : Bug }

	## A mounted site and its storage, parallel to its `Node`.
	Inst := [
		Hole(I64),
		Holes(List(I64)),
		Button,
		StateSite(I64, [Waiting, Idle], List(Inst)),
		DeriveSite(I64, List(Inst)),
		Branch(U64, List(Inst)),
		Rows(List({ key : I64, item : I64, body : List(Inst) })),
	].{
		is_eq : _
		to_hash : _
	}

	## The page model the commands patch.
	Dom := [
		Text(I64),
		Texts(List(I64)),
		KeyedText(I64, I64),
		Button(U64),
		Box(List(Dom)),
		Branch([Drawn(U64), Empty], List(Dom)),
		Rows(List({ key : I64, kids : List(Dom) })),
	].{
		is_eq : _
		to_hash : _
	}

	## A patch command: set a text, remove or create a branch (`… B(k)`) or
	## a row (`… R(k)`), or order the rows of an `Each` site.
	Cmd : [SetText(Ident, I64), SetTexts(Ident, List(I64)), Remove(Ident), Create(Ident, List(Dom)), Order(Ident, List(I64))]

	## A turn's output: its commands, every evaluation with the environment
	## it saw, and (for `RowResurrect` alone) the local states of disposed
	## rows.
	Tx : { cmds : List(Cmd), log : List({ id : Ident, env : Env }), dead : List(Meaning.Held) }

	## A live instance: the store beside the site tree.
	Instance : { cells : List(I64), root : List(Inst), dead : List(Meaning.Held) }

	## Mount a program: the instance, the page and what mounting did.
	mount : Cfg, Prog -> { instance : Instance, dom : List(Dom), tx : Tx }
	mount = |g, p| {
		(is, ds, tx) = mount_block(g, { cells: p.cells, layers: [] }, [], p.body, no_tx)
		{ instance: { cells: p.cells, root: is, dead: [] }, dom: ds, tx }
	}

	## One turn at the button `ev`, or `Err(NoRoute)` when the event has no
	## route.
	turn : Cfg, Prog, Instance, Ident -> Try({ instance : Instance, tx : Tx }, [NoRoute])
	turn = |g, p, s, ev| {
		found = locate(p.body, s.root, { cells: s.cells, layers: [] }, [], ev)?
		ws = Kernel.writes(found.handler, found.env, |i| found.sites.get(i) ?? Bool.False)
		lw = ws.keep_oks(
			|w| match w.at {
				Layer(i) => Ok({ at: i, value: w.value })
				Cell(_) => Err(NotALayer)
			},
		)
		cw = ws.keep_oks(
			|w| match w.at {
				Cell(c) => Ok({ at: c, value: w.value })
				Layer(_) => Err(NotACell)
			},
		)
		tx0 = { ..no_tx, dead: s.dead }
		(s2, tx) = if g.bug == PerWrite {
			(after_layers, tx1) = lw.fold((s, tx0), |(acc, t), w| settle(g, p, ev, { layers: [w], cells: [] }, acc, t))
			cw.fold((after_layers, tx1), |(acc, t), w| settle(g, p, ev, { layers: [], cells: [w] }, acc, t))
		} else {
			settle(g, p, ev, { layers: lw, cells: cw }, s, tx0)
		}
		Ok({ instance: { ..s2, dead: tx.dead }, tx })
	}

	## The settle check: a pass that names everything, on a copy. Its
	## commands must be none.
	settle_cmds : Cfg, Prog, Instance -> List(Cmd)
	settle_cmds = |g, p, s| refresh_block(g, Bool.True, 0, { cells: s.cells, layers: [] }, [], p.body, s.root, no_tx).1.cmds

	## Apply commands to the page, or `Err` naming the first that does not
	## fit it.
	apply_cmds : List(Dom), List(Cmd) -> Try(List(Dom), [Misfit(Str)])
	apply_cmds = |dom, cmds| {
		var $dom = dom
		for cmd in cmds {
			$dom = patch_block(cmd, cmd_id(cmd), $dom)?
		}
		Ok($dom)
	}

	## The page's leaves, by identity, in document order.
	flat : List(Dom) -> List({ id : Ident, leaf : Meaning.Leaf })
	flat = |ds| flat_doms([], ds)

	## The local states the site tree holds, in document order.
	held : List(Inst) -> List(Meaning.Held)
	held = |is| inst_held([], is)

	## Every known-bad algorithm.
	bugs : List(Bug)
	bugs = [TwoPassInner, TwoPassOuter, NoJoinKeep, NoJoinClear, PerWrite, RowReset, RowResurrect, NoWalk, UnderSig, PruneWakes]

	## A known-bad algorithm's name, as a mutant is named.
	bug_name : Bug -> Str
	bug_name = |bug| match bug {
		AsDesigned => "as-designed"
		TwoPassInner => "two-pass-inner"
		TwoPassOuter => "two-pass-outer"
		NoJoinKeep => "no-join-keep"
		NoJoinClear => "no-join-clear"
		PerWrite => "per-write"
		RowReset => "row-reset"
		RowResurrect => "row-resurrect"
		NoWalk => "no-walk"
		UnderSig => "under-sig"
		PruneWakes => "prune-wakes"
	}
}

no_tx : Incremental.Tx
no_tx = { cmds: [], log: [], dead: [] }

emit : Incremental.Tx, Incremental.Cmd -> Incremental.Tx
emit = |tx, cmd| { ..tx, cmds: tx.cmds.append(cmd) }

## Every evaluation of app code goes through here and is logged with the
## environment it saw.
eval_at : Incremental.Tx, Ident, Env, Kernel.Expr -> (I64, Incremental.Tx)
eval_at = |tx, id, env, e| (Kernel.eval(e, |r| Kernel.get(env, r)), { ..tx, log: tx.log.append({ id, env }) })

## One evaluation of a `Joined` hole: one entry in the log, as one hole.
eval_all_at : Incremental.Tx, Ident, Env, List(Kernel.Expr) -> (List(I64), Incremental.Tx)
eval_all_at = |tx, id, env, es| (es.map(|e| Kernel.eval(e, |r| Kernel.get(env, r))), { ..tx, log: tx.log.append({ id, env }) })

## The signature of a reader of `rs` under the algorithm.
sig_of : Incremental.Cfg, List(Kernel.Ref) -> U64
sig_of = |g, rs| Kernel.sig(g.alpha, if (g.bug == UnderSig) rs.take_first(1) else rs)

## A selector's cases: the branch a value picks, and the branches.
cases_of : Node -> Try({ sel : Kernel.Expr, pick : I64 -> U64, cases : List(List(Node)) }, [NotABranch])
cases_of = |n| match n {
	When(sel, yes, no) => Ok({ sel, pick: |v| if (v != 0) 0 else 1, cases: [yes, no] })
	Switch(sel, a, b, c) => Ok({ sel, pick: |v| Kernel.emod(v, 3).to_u64_wrap().min(2), cases: [a, b, c] })
	_ => Err(NotABranch)
}

held_at : List(Meaning.Held), Ident -> Try(I64, [NotHeld])
held_at = |held, id| match held.find_first(|h| h.id == id) {
	Ok(h) => Ok(h.value)
	Err(_) => Err(NotHeld)
}

inst_held : Ident, List(Incremental.Inst) -> List(Meaning.Held)
inst_held = |id, is| {
	var $out = []
	var $i = 0
	for x in is {
		$out = $out.concat(inst_held1(id.append(C($i)), x))
		$i = $i + 1
	}
	$out
}

inst_held1 : Ident, Incremental.Inst -> List(Meaning.Held)
inst_held1 = |id, x| match x {
	StateSite(v, _, kids) => [{ id, value: v }].concat(inst_held(id, kids))
	DeriveSite(_, kids) => inst_held(id, kids)
	Branch(cur, kids) => inst_held(id.append(B(cur)), kids)
	Rows(rs) => rs.fold([], |acc, row| acc.concat(inst_held(id.append(R(row.key)), row.body)))
	_ => []
}

mount_node : Incremental.Cfg, Env, Ident, Node, Incremental.Tx -> (Incremental.Inst, Incremental.Dom, Incremental.Tx)
mount_node = |g, env, id, n, tx| match n {
	Show(e) => {
		(v, tx1) = eval_at(tx, id, env, e)
		(Hole(v), Text(v), tx1)
	}
	Joined(es) => {
		(vs, tx1) = eval_all_at(tx, id, env, es)
		(Holes(vs), Texts(vs), tx1)
	}
	Keyed(e) => {
		(v, tx1) = eval_at(tx, id, env, e)
		(Hole(v), KeyedText(Kernel.row_key(id), v), tx1)
	}
	Bump(h) => (Button, Button(h.len()), tx)
	State(init, body) => {
		v = if (g.bug == RowResurrect) held_at(tx.dead, id) ?? init else init
		(is, ds, tx1) = mount_block(g, Kernel.push(env, v), id, body, tx)
		(StateSite(v, Idle, is), Box(ds), tx1)
	}
	Derive(e, body) => {
		(v, tx1) = eval_at(tx, id, env, e)
		(is, ds, tx2) = mount_block(g, Kernel.push(env, v), id, body, tx1)
		(DeriveSite(v, is), Box(ds), tx2)
	}
	Each(src, body) => {
		(v, tx1) = eval_at(tx, id, env, src)
		(rows, doms, tx2) = Kernel.rows_of(v).fold(
			([], [], tx1),
			|(rs, dms, t), row| {
				(is, ds, t2) = mount_block(g, Kernel.push(env, row.item), id.append(R(row.key)), body, t)
				(rs.append({ key: row.key, item: row.item, body: is }), dms.append({ key: row.key, kids: ds }), t2)
			},
		)
		(Rows(rows), Rows(doms), tx2)
	}
	When(_, _, _) | Switch(_, _, _, _) => match cases_of(n) {
		Ok({ sel, pick, cases }) => {
			(v, tx1) = eval_at(tx, id, env, sel)
			k = pick(v)
			(is, ds, tx2) = mount_block(g, env, id.append(B(k)), cases.get(k) ?? [], tx1)
			(Branch(k, is), Branch(Drawn(k), ds), tx2)
		}
		Err(NotABranch) => crash "Incremental.mount_node: a When or Switch has no cases"
	}
}

mount_block : Incremental.Cfg, Env, Ident, List(Node), Incremental.Tx -> (List(Incremental.Inst), List(Incremental.Dom), Incremental.Tx)
mount_block = |g, env, id, ns, tx| {
	var $is = []
	var $ds = []
	var $tx = tx
	var $i = 0
	for n in ns {
		(x, d, t) = mount_node(g, env, id.append(C($i)), n, $tx)
		$is = $is.append(x)
		$ds = $ds.append(d)
		$tx = t
		$i = $i + 1
	}
	($is, $ds, $tx)
}

## `Changed(m)` at one site. `all` is the settle check's pass, which names
## everything. The caller has already tested the site's static reads.
refresh_node : Incremental.Cfg, Bool, U64, Env, Ident, Node, Incremental.Inst, Incremental.Tx -> (Incremental.Inst, Incremental.Tx)
refresh_node = |g, all, m, env, id, n, x, tx| {
	woke = |e| all or Kernel.hit(sig_of(g, Kernel.reads(e)), m)
	bit = Kernel.mask(g.alpha, Layer(env.layers.len()))
	match (n, x) {
		(Show(e), Hole(last)) | (Keyed(e), Hole(last)) =>
			if woke(e) {
				(v, tx1) = eval_at(tx, id, env, e)
				(Hole(v), if (v != last) emit(tx1, SetText(id, v)) else tx1)
			} else {
				(x, tx)
			}
		(Joined(es), Holes(last)) =>
			if all or Kernel.hit(sig_of(g, es.fold([], |acc, e| acc.concat(Kernel.reads(e)))), m) {
				(vs, tx1) = eval_all_at(tx, id, env, es)
				(Holes(vs), if (vs != last) emit(tx1, SetTexts(id, vs)) else tx1)
			} else {
				(x, tx)
			}
		(State(_, body), StateSite(v, waiting, kids)) => {
			# A waiting layer joins the pass here: its bit, for its own subtree.
			join = waiting == Waiting and g.bug != NoJoinKeep and g.bug != NoJoinClear
			(kids2, tx1) = refresh_block(g, all, if (join) m.bitwise_or(bit) else m, Kernel.push(env, v), id, body, kids, tx)
			(StateSite(v, if (waiting == Waiting and g.bug == NoJoinKeep) Waiting else Idle, kids2), tx1)
		}
		(Derive(e, body), DeriveSite(v, kids)) =>
			if woke(e) {
				# Recomputed before anything below reads it; equal stops its bit.
				(v2, tx1) = eval_at(tx, id, env, e)
				inner = if (v2 != v or g.bug == PruneWakes) m.bitwise_or(bit) else m
				(kids2, tx2) = refresh_block(g, all, inner, Kernel.push(env, v2), id, body, kids, tx1)
				(DeriveSite(v2, kids2), tx2)
			} else {
				(kids2, tx1) = refresh_block(g, all, m, Kernel.push(env, v), id, body, kids, tx)
				(DeriveSite(v, kids2), tx1)
			}
		(Each(src, body), Rows(rs)) => {
			# A kept row is a layer: an item that changed adds its bit for the
			# row's own body; an equal one does not.
			keep = |k, item0, item, is, t| {
				inner = if (item != item0) m.bitwise_or(bit) else m
				if all or Kernel.hit(Kernel.sig(g.alpha, Kernel.reads_block(body)), inner) {
					refresh_block(g, all, inner, Kernel.push(env, item), id.append(R(k)), body, is, t)
				} else {
					(is, t)
				}
			}
			(now, tx1) = if woke(src) {
				(v, t) = eval_at(tx, id, env, src)
				(Kernel.rows_of(v), t)
			} else {
				(rs.map(|r| { key: r.key, item: r.item }), tx)
			}
			keys = now.map(|r| r.key)
			if keys == rs.map(|r| r.key) {
				(rows, tx2) = List.map2(rs, now, |old, row| (old, row)).fold(
					([], tx1),
					|(acc, t), (old, row)| {
						(is, t2) = keep(old.key, old.item, row.item, old.body, t)
						(acc.append({ key: old.key, item: row.item, body: is }), t2)
					},
				)
				(Rows(rows), tx2)
			} else {
				# One change of the rows: a kept key keeps its row, a new key is
				# created once, a removed key is disposed.
				reset = g.bug == RowReset
				disposed = rs.fold(
					tx1,
					|t, old|
						if reset or !keys.contains(old.key) {
							t2 = emit(t, Remove(id.append(R(old.key))))
							if g.bug == RowResurrect {
								{ ..t2, dead: inst_held(id.append(R(old.key)), old.body).concat(t2.dead) }
							} else {
								t2
							}
						} else {
							t
						},
				)
				(rows, tx3) = now.fold(
					([], disposed),
					|(acc, t), row| {
						kept = if (reset) Err(Reset) else rs.find_first(|old| old.key == row.key)
						match kept {
							Ok(old) => {
								(is, t2) = keep(row.key, old.item, row.item, old.body, t)
								(acc.append({ key: row.key, item: row.item, body: is }), t2)
							}
							Err(_) => {
								(is, ds, t2) = mount_block(g, Kernel.push(env, row.item), id.append(R(row.key)), body, t)
								(acc.append({ key: row.key, item: row.item, body: is }), emit(t2, Create(id.append(R(row.key)), ds)))
							}
						}
					},
				)
				(Rows(rows), emit(tx3, Order(id, keys)))
			}
		}
		(_, Branch(cur, kids)) => match cases_of(n) {
			Err(NotABranch) => (x, tx)
			Ok({ sel, pick, cases }) => {
				(k, tx1) = if woke(sel) {
					(v, t) = eval_at(tx, id, env, sel)
					(pick(v), t)
				} else {
					(cur, tx)
				}
				if k == cur {
					(kids2, tx2) = refresh_block(g, all, m, env, id.append(B(cur)), cases.get(cur) ?? [], kids, tx1)
					(Branch(cur, kids2), tx2)
				} else {
					# The branch decision comes before the branch's holes.
					tx2 = emit(tx1, Remove(id.append(B(cur))))
					(is, ds, tx3) = mount_block(g, env, id.append(B(k)), cases.get(k) ?? [], tx2)
					(Branch(k, is), emit(tx3, Create(id.append(B(k)), ds)))
				}
			}
		}
		_ => (x, tx)
	}
}

## A block refreshes the children whose static reads meet the mask.
refresh_block : Incremental.Cfg, Bool, U64, Env, Ident, List(Node), List(Incremental.Inst), Incremental.Tx -> (List(Incremental.Inst), Incremental.Tx)
refresh_block = |g, all, m, env, id, ns, is, tx| {
	var $out = []
	var $tx = tx
	var $i = 0
	for (n, x) in List.map2(ns, is, |n, x| (n, x)) {
		if all or Kernel.hit(Kernel.sig(g.alpha, Kernel.reads_node(n)), m) {
			(x2, t) = refresh_node(g, all, m, env, id.append(C($i)), n, x, $tx)
			$out = $out.append(x2)
			$tx = t
		} else {
			$out = $out.append(x)
		}
		$i = $i + 1
	}
	($out, $tx)
}

## The button at a path, with the environment and which layers on its path
## are states (writable). `Err(NoRoute)`: the event has no route.
locate : List(Node), List(Incremental.Inst), Env, List(Bool), Ident -> Try({ handler : List(Kernel.Write), env : Env, sites : List(Bool) }, [NoRoute])
locate = |ns, is, env, sites, path| match path {
	[C(i), .. as rest] => match (ns.get(i), is.get(i), rest) {
		(Ok(Bump(h)), Ok(Button), []) => Ok({ handler: h, env, sites })
		(Ok(State(_, body)), Ok(StateSite(v, _, kids)), _) => locate(body, kids, Kernel.push(env, v), sites.append(Bool.True), rest)
		(Ok(Derive(_, body)), Ok(DeriveSite(v, kids)), _) => locate(body, kids, Kernel.push(env, v), sites.append(Bool.False), rest)
		(Ok(Each(_, body)), Ok(Rows(rs)), [R(k), .. as below]) => match rs.find_first(|row| row.key == k) {
			Ok(row) => locate(body, row.body, Kernel.push(env, row.item), sites.append(Bool.False), below)
			Err(_) => Err(NoRoute)
		}
		(Ok(n), Ok(Branch(cur, kids)), [B(k), .. as below]) => match cases_of(n) {
			Ok({ cases, .. }) => if (k == cur) locate(cases.get(cur) ?? [], kids, env, sites, below) else Err(NoRoute)
			Err(NotABranch) => Err(NoRoute)
		}
		_ => Err(NoRoute)
	}
	_ => Err(NoRoute)
}

## What a state site holds as a walk passes it: its value, whether it waits,
## and its children.
Site : { value : I64, waiting : [Waiting, Idle], kids : List(Incremental.Inst) }

## Something done at each state site on an event's path: given the site's
## layer index, identity, environment and body.
Act : U64, Ident, Env, List(Node), Site, Incremental.Tx -> (Site, Incremental.Tx)

## Down the event's path: `act` at every state site on it, outermost first,
## then on into what `act` left. A path the turn broke (a branch switched,
## a row removed) ends there.
along : Act, List(Node), List(Incremental.Inst), Env, Ident, Ident, Incremental.Tx -> (List(Incremental.Inst), Incremental.Tx)
along = |act, ns, is, env, id, path, tx| match path {
	[C(i), .. as rest] => {
		here = id.append(C(i))
		match (ns.get(i), is.get(i), rest) {
			(Ok(State(_, body)), Ok(StateSite(v, w, kids)), _) => {
				(site, tx1) = act(env.layers.len(), here, env, body, { value: v, waiting: w, kids }, tx)
				(kids2, tx2) = along(act, body, site.kids, Kernel.push(env, site.value), here, rest, tx1)
				(Kernel.put(is, i, StateSite(site.value, site.waiting, kids2)), tx2)
			}
			(Ok(Derive(_, body)), Ok(DeriveSite(v, kids)), _) => {
				(kids2, tx1) = along(act, body, kids, Kernel.push(env, v), here, rest, tx)
				(Kernel.put(is, i, DeriveSite(v, kids2)), tx1)
			}
			(Ok(Each(_, body)), Ok(Rows(rs)), [R(k), .. as below]) => {
				(rows, tx1) = rs.fold(
					([], tx),
					|(acc, t), row|
						if row.key == k {
							(kids2, t2) = along(act, body, row.body, Kernel.push(env, row.item), here.append(R(k)), below, t)
							(acc.append({ ..row, body: kids2 }), t2)
						} else {
							(acc.append(row), t)
						},
				)
				(Kernel.put(is, i, Rows(rows)), tx1)
			}
			(Ok(n), Ok(Branch(cur, kids)), [B(k), .. as below]) => match cases_of(n) {
				Ok({ cases, .. }) =>
					if k == cur {
						(kids2, tx1) = along(act, cases.get(cur) ?? [], kids, env, here.append(B(k)), below, tx)
						(Kernel.put(is, i, Branch(cur, kids2)), tx1)
					} else {
						(is, tx)
					}
				Err(NotABranch) => (is, tx)
			}
			_ => (is, tx)
		}
	}
	_ => (is, tx)
}

## Settle the writes of one event at `ev`: `layers` to the state layers at
## those depths of its path, `cells` to cells.
settle : Incremental.Cfg, Prog, Ident, { layers : List({ at : U64, value : I64 }), cells : List({ at : U64, value : I64 }) }, Incremental.Instance, Incremental.Tx -> (Incremental.Instance, Incremental.Tx)
settle = |g, p, ev, { layers: lw, cells: cw }, s, tx| {
	cells = cw.fold(s.cells, |cs, w| Kernel.put(cs, w.at, w.value))
	env0 = { cells, layers: [] }
	depths = lw.fold([], |acc, w| if (acc.contains(w.at)) acc else acc.append(w.at))
	wrote_cell = !cw.is_empty()
	outer = depths.fold(depths.first() ?? 0, |a, d| a.min(d))
	two = g.bug == TwoPassInner or g.bug == TwoPassOuter
	last_write = |d| lw.fold(Err(NotWritten), |found, w| if (w.at == d) Ok(w.value) else found)
	# Fire: every write is in place before anything is observed. A written
	# layer with something written above it (a layer, or a cell) waits.
	(root, tx1) = along(
		|d, _id, _env, _body, site, t| match last_write(d) {
			Ok(v) => ({ ..site, value: v, waiting: if (!two and (wrote_cell or d != outer)) Waiting else Idle }, t)
			Err(NotWritten) => (site, t)
		},
		p.body,
		s.root,
		env0,
		[],
		ev,
		tx,
	)
	root_pass = |r, t| refresh_block(g, Bool.False, Kernel.sig(g.alpha, cw.map(|w| Cell(w.at))), env0, [], p.body, r, t)
	# A pass at the state site at depth `start`, and the walk for the layers
	# that still wait.
	path_pass = |r, start, walk, t|
		along(
			|d, id, env, body, site, t2|
				if start == Ok(d) or (walk and site.waiting == Waiting) {
					(kids, t3) = refresh_block(g, Bool.False, Kernel.mask(g.alpha, Layer(d)), Kernel.push(env, site.value), id, body, site.kids, t2)
					({ ..site, waiting: Idle, kids }, t3)
				} else {
					(site, t2)
				},
			p.body,
			r,
			env0,
			[],
			ev,
			t,
		)
	no_start : Try(U64, [Walk])
	no_start = Err(Walk)
	(root2, tx2) =
		if two {
			sorted = depths.sort_with(|a, b| if (a < b) Before else if (a > b) After else Same)
			if g.bug == TwoPassOuter {
				(r1, t1) = if (wrote_cell) root_pass(root, tx1) else (root, tx1)
				sorted.fold((r1, t1), |(r, t), d| path_pass(r, Ok(d), Bool.False, t))
			} else {
				(r1, t1) = sorted.sort_with(|a, b| if (a > b) Before else if (a < b) After else Same).fold((root, tx1), |(r, t), d| path_pass(r, Ok(d), Bool.False, t))
				if (wrote_cell) root_pass(r1, t1) else (r1, t1)
			}
		} else if wrote_cell {
			# One pass from the root; then the walk.
			(r1, t1) = root_pass(root, tx1)
			if (g.bug == NoWalk) (r1, t1) else path_pass(r1, no_start, Bool.True, t1)
		} else if depths.is_empty() {
			(root, tx1)
		} else {
			# One pass from the outermost written layer's site; then the walk.
			path_pass(root, Ok(outer), g.bug != NoWalk, tx1)
		}
	({ ..s, cells, root: root2 }, tx2)
}

# ------------------------------------------------------------ the page model

cmd_id : Incremental.Cmd -> Ident
cmd_id = |cmd| match cmd {
	SetText(id, _) | SetTexts(id, _) | Remove(id) | Create(id, _) | Order(id, _) => id
}

patch_block : Incremental.Cmd, Ident, List(Incremental.Dom) -> Try(List(Incremental.Dom), [Misfit(Str)])
patch_block = |cmd, path, ds| match path {
	[C(i), .. as rest] => match ds.get(i) {
		Ok(d) => Ok(Kernel.put(ds, i, patch_dom(cmd, rest, d)?))
		Err(_) => Err(Misfit("no such child"))
	}
	_ => Err(Misfit("path does not name a child"))
}

patch_dom : Incremental.Cmd, Ident, Incremental.Dom -> Try(Incremental.Dom, [Misfit(Str)])
patch_dom = |cmd, path, d| match (path, d) {
	([], Text(_)) => match cmd {
		SetText(_, v) => Ok(Text(v))
		_ => Err(Misfit("not a text command"))
	}
	([], Texts(_)) => match cmd {
		SetTexts(_, vs) => Ok(Texts(vs))
		_ => Err(Misfit("not a text command"))
	}
	([], KeyedText(k, _)) => match cmd {
		SetText(_, v) => Ok(KeyedText(k, v))
		_ => Err(Misfit("not a text command"))
	}
	([], Rows(rs)) => match cmd {
		Order(_, keys) =>
			if keys.len() == rs.len() and keys.all(|k| rs.any(|r| r.key == k)) {
				Ok(Rows(keys.keep_oks(|k| rs.find_first(|r| r.key == k))))
			} else {
				Err(Misfit("order names other rows than are drawn"))
			}
		_ => Err(Misfit("not a rows command"))
	}
	([B(k)], Branch(cur, _)) => match cmd {
		Remove(_) => if (cur == Drawn(k)) Ok(Branch(Empty, [])) else Err(Misfit("remove of a branch not drawn"))
		Create(_, frag) => if (cur == Empty) Ok(Branch(Drawn(k), frag)) else Err(Misfit("create over a live branch"))
		_ => Err(Misfit("not a branch command"))
	}
	([R(k)], Rows(rs)) => match cmd {
		Remove(_) => if (rs.any(|r| r.key == k)) Ok(Rows(rs.drop_if(|r| r.key == k))) else Err(Misfit("remove of a row not drawn"))
		Create(_, frag) => if (rs.any(|r| r.key == k)) Err(Misfit("create over a live row")) else Ok(Rows(rs.append({ key: k, kids: frag })))
		_ => Err(Misfit("not a row command"))
	}
	([C(_), ..], Box(kids)) => Ok(Box(patch_block(cmd, path, kids)?))
	([B(k), .. as rest], Branch(cur, kids)) =>
		if cur == Drawn(k) {
			Ok(Branch(cur, patch_block(cmd, rest, kids)?))
		} else {
			Err(Misfit("path through a branch not drawn"))
		}
	([R(k), .. as rest], Rows(rs)) =>
		if rs.any(|r| r.key == k) {
			var $out = []
			for r in rs {
				$out = $out.append(if (r.key == k) { key: k, kids: patch_block(cmd, rest, r.kids)? } else r)
			}
			Ok(Rows($out))
		} else {
			Err(Misfit("path through a row not drawn"))
		}
	_ => Err(Misfit("path does not fit the page"))
}

flat_dom : Ident, Incremental.Dom -> List({ id : Ident, leaf : Meaning.Leaf })
flat_dom = |id, d| match d {
	Text(v) => [{ id, leaf: Text(v) }]
	Texts(vs) => [{ id, leaf: Texts(vs) }]
	KeyedText(k, v) => [{ id, leaf: KeyedText(k, v) }]
	Button(n) => [{ id, leaf: Button(n) }]
	Box(kids) => flat_doms(id, kids)
	Branch(Drawn(k), kids) => flat_doms(id.append(B(k)), kids)
	Branch(Empty, _) => []
	Rows(rs) => rs.fold([], |acc, r| acc.concat(flat_doms(id.append(R(r.key)), r.kids)))
}

flat_doms : Ident, List(Incremental.Dom) -> List({ id : Ident, leaf : Meaning.Leaf })
flat_doms = |id, ds| {
	var $out = []
	var $i = 0
	for d in ds {
		$out = $out.concat(flat_dom(id.append(C($i)), d))
		$i = $i + 1
	}
	$out
}

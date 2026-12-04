import Kernel exposing [Ident, Prog]
import Meaning exposing [World]
import Work
import Incremental exposing [Cfg, Dom, Instance]

## The rules one turn of an incremental algorithm must keep, stated over the
## reference (`Meaning`) and the second specification (`Work`).
##
## Trusted for: the rules. A rule is one bit of a step's verdict, so a
## known-bad algorithm is named by every rule it breaks:
## - `Page`: the page's leaves in document order are the reference's;
## - `Shape`: the texts set and the scopes created are those the turn must
##   set and create;
## - `Count`: the number of evaluations is the number due;
## - `P1`: every evaluation saw its reads' values after the turn, and was of
##   a reader live after it;
## - `P2`: no reader evaluated twice, no text set twice, no created scope
##   updated, no scope removed and created in one turn;
## - `P3`: the page by identity, the local states and the cells are the
##   reference's;
## - `P4`: the settle check (a pass naming everything) emits no command;
## - `P5`: every evaluation was due;
## - `Cmd`: every command fits the page it patches.
## The first three need nothing but the command stream and an evaluation
## counter; the rest need the evaluation log or the instance's storage.
Rules := [].{

	## A rule a step can break.
	Tag : [Page, Shape, Count, P1, P2, P3, P4, P5, Cmd]

	## The reference and the incremental instance, side by side.
	Sim : { world : World, instance : Instance, dom : List(Dom) }

	## What one step did and broke: the rules broken (as `bit`s), the
	## evaluations made, the writes of the click, and the scopes the
	## commands removed and created.
	Verdict : { broken : U64, evaluations : U64, writes : U64, removed : U64, created : U64 }

	## Every rule.
	tags : List(Tag)
	tags = [Page, Shape, Count, P1, P2, P3, P4, P5, Cmd]

	## A rule's bit in a verdict.
	bit : Tag -> U64
	bit = |tag| (1.U64).shl_wrap(
		match tag {
			Page => 0
			Shape => 1
			Count => 2
			P1 => 3
			P2 => 4
			P3 => 5
			P4 => 6
			P5 => 7
			Cmd => 8
		},
	)

	## A rule's name.
	name : Tag -> Str
	name = |tag| match tag {
		Page => "page"
		Shape => "shape"
		Count => "count"
		P1 => "P1"
		P2 => "P2"
		P3 => "P3"
		P4 => "P4"
		P5 => "P5"
		Cmd => "cmd"
	}

	## Mount a program both ways, and the rules the mount breaks.
	mount : Cfg, Prog -> { sim : Sim, verdict : Verdict }
	mount = |g, p| {
		mounted = Incremental.mount(g, p)
		sim = { world: Meaning.start(p), instance: mounted.instance, dom: mounted.dom }
		{ sim, verdict: { broken: check_state(g, p, sim), evaluations: mounted.tx.log.len(), writes: 0, removed: 0, created: 0 } }
	}

	## One event at `ev`, a live button of the reference: the next state and
	## the verdict.
	step : Cfg, Prog, Sim, Ident -> { sim : Sim, verdict : Verdict }
	step = |g, p, sim, ev| {
		ws = Meaning.clicked_writes(p, sim.world, ev) ?? []
		w1 = Meaning.step(p, sim.world, ev) ?? sim.world
		match Incremental.turn(g, p, sim.instance, ev) {
			Err(NoRoute) => {
				sim: { ..sim, world: w1 },
				verdict: { broken: bit(Page).bitwise_or(bit(P3)), evaluations: 0, writes: ws.len(), removed: 0, created: 0 },
			}
			Ok({ instance, tx }) => {
				exp = Work.expect_turn(g.alpha, p, sim.world, w1, ws)
				(dom1, misfit) = match Incremental.apply_cmds(sim.dom, tx.cmds) {
					Ok(d) => (d, Bool.False)
					Err(Misfit(_)) => (sim.dom, Bool.True)
				}
				sim1 = { world: w1, instance, dom: dom1 }
				texts = tx.cmds.keep_oks(
					|c| match c {
						SetText(id, _) | SetTexts(id, _) => Ok(id)
						_ => Err(NotAText)
					},
				)
				created = tx.cmds.keep_oks(
					|c| match c {
						Create(id, _) => Ok(id)
						_ => Err(NotCreated)
					},
				)
				removed = tx.cmds.keep_oks(
					|c| match c {
						Remove(id) => Ok(id)
						_ => Err(NotRemoved)
					},
				)
				due = exp.readers.keep_if(|r| r.due)
				saw_after = |entry| exp.readers.any(|r| r.id == entry.id and r.reads.all(|x| Kernel.get(entry.env, x) == Kernel.get(r.env, x)))
				broken = check_state(g, p, sim1)
					.bitwise_or(flag(Cmd, misfit))
					.bitwise_or(flag(P1, !tx.log.all(saw_after)))
					.bitwise_or(flag(P2, has_dup(tx.log.map(|entry| entry.id)) or has_dup(texts) or created.any(|c| texts.any(|t| t.take_first(c.len()) == c)) or created.any(|c| removed.contains(c))))
					.bitwise_or(flag(P5, !tx.log.all(|entry| due.any(|r| r.id == entry.id))))
					.bitwise_or(flag(Count, tx.log.len() != due.len()))
					.bitwise_or(flag(Shape, texts.len() != exp.readers.keep_if(|r| r.text).len() or !(created.all(|c| exp.created.contains(c)) and exp.created.all(|c| created.contains(c)))))
				{ sim: sim1, verdict: { broken, evaluations: tx.log.len(), writes: ws.len(), removed: removed.len(), created: created.len() } }
			}
		}
	}
}

flag : Rules.Tag, Bool -> U64
flag = |tag, bad| if (bad) Rules.bit(tag) else 0

has_dup : List(Ident) -> Bool
has_dup = |ids| {
	var $seen = []
	for id in ids {
		if $seen.contains(id) {
			return Bool.True
		}
		$seen = $seen.append(id)
	}
	Bool.False
}

## The page and the storage against the reference: `Page`, `P3` and `P4`.
check_state : Cfg, Prog, Rules.Sim -> U64
check_state = |g, p, sim| {
	want = Meaning.page_of(Meaning.view(p, sim.world))
	page = Incremental.flat(sim.dom)
	flag(Page, page.map(|e| e.leaf) != want.map(|e| e.leaf))
		.bitwise_or(flag(P3, page != want or Incremental.held(sim.instance.root) != sim.world.held or sim.instance.cells != sim.world.cells))
		.bitwise_or(flag(P4, !Incremental.settle_cmds(g, p, sim.instance).is_empty()))
}

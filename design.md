# Roc Signals Web Platform Design

This document defines the Web platform and its browser, worker, build and spec
contracts. The [Engine Design](engine/design.md) defines the shared reactive
engine. Both describe the architecture the implementation must preserve.
Live work tracking belongs in issues and pull requests.

## How to read and evolve this design

The main body defines semantic laws, ownership boundaries, complexity
obligations, and the reasons for them. The appendices hold detailed contracts
without making every representation choice a permanent principle:

- [Appendix A](#appendix-a-api-surface) records the engine API surface and the
  target vocabulary above it. Public module documentation and the
  [reference](www/content/docs/reference.md) describe what ships; a target
  signature is not a claim of availability.
- [Appendix B](#appendix-b-wire-protocol) records the Wasm exports, the command
  stream, event records and payload layouts. It is normative for one protocol
  version and evolves only through a coordinated producer/consumer change.

Paragraphs marked **Target** describe intended behaviour the engine does not
implement yet. They are design, not status: they say what the implementation
must converge on, and they never license a different interim meaning.

Internal representations may change when the replacement preserves these
contracts and improves measured cost or clarity. Scope-owned lifetime,
construction-site identity, one holder for each piece of state with what
changed taken from the write, and the command stream as the only output that decides anything are
architectural laws; a column layout, a hash-table probe sequence, the width
of a signature word or a node-id encoding is an engineering choice. Neither an optimization nor a compiler
workaround may change application meaning.

Current setup, gates and measurement practice belong in
[contributing](www/content/docs/contributing.md); numeric baselines,
implementation gaps and delivery plans belong in issues.

## Thesis

Roc Signals exists so that a Roc developer can build an interactive browser UI
in pure Roc and trust it the way they trust the rest of their Roc code: values
in, values out, and reactive semantics that can be checked without a browser.

The application describes its UI once, as a tree of typed sites. Every dynamic
part of that tree — a piece of local state, a conditional, a keyed list, a
table view, a derived signal, an effect — is a *site*: one Roc closure
that owns its own typed storage. State the whole application shares lives in
a *store* that the instance holds beside its sites. The reactive engine is ordinary Roc code
inside the platform. Each external input (a DOM event or an effect result) is
one pure turn over the engine's state that returns the next state and
a byte stream of rendering and effect commands. The engine re-evaluates only
the sites and holes that read what the turn wrote, prunes equal values
at every observation point, and emits only the DOM operations those changes
imply. There is no virtual DOM and no per-event re-render.

One rule shapes how state is held: **every write says what it touched.** The
engine never finds a change by comparing a large value with an earlier copy
of it. In Roc a value is updated in place only while it has exactly one
holder, and an earlier copy kept for comparison is a second holder: every
write would then copy what it changes, and the comparison would cost the size
of the value on top. So the engine keeps one holder for each piece of state
and learns what changed from the write itself, at two grains: which pieces of
state a turn wrote and, inside a table, which rows.

The host is deliberately small. A Zig Wasm host allocates memory, holds one
opaque engine state between calls, stages payload bytes, keeps the text of the last call’s `dbg`s and classifies faults.
A JavaScript runtime applies the command stream to the DOM and performs the
requested effects. Neither decides anything the engine has already decided.

The one-sentence wedge: **pure Roc, no VDOM, work local to what changed, and
fast native specs backed by the same specs replayed in a real browser.**

It is for Roc developers building interactive browser applications —
dashboards, forms, routed multi-page apps such as Conduit. It is not a general
replacement for the JavaScript ecosystem, not a UI toolkit for other languages,
not a native desktop GUI platform, and not a server-rendering platform.

## Product Goals

Each goal is a property the platform must hold for its whole life. Gaps between
this document and the implementation are tracked in issues.

1. **The idiomatic way is the correct way.** The simplest thing an author can
   write must be the thing the platform is designed for. An encoding trick, a
   positional convention, or boilerplate the platform could derive is a defect
   of the API, not of the author. A pointer zone's key is an application
   name handed back unchanged, not a workaround encoding: the platform
   never resolves the key or looks anything up by it.
2. **Composition is first-class.** UI is built from typed, reusable
   components: a type, its pure operations, and a view that is handed the
   shared state it uses and owns its local state and effects. A component
   names no application's store, so it can be published as an ordinary Roc
   package.
3. **The scaling promise holds for apps, not just the engine.** Work
   proportional to the changed set is a property authors get by writing
   idiomatic code. Where a natural idiom would defeat it, the platform provides
   the primitive (`derive`, keyed selection, row templates, tables and their
   views) that restores it, and the property is pinned by observable counters.
4. **Failure is controlled and legible.** An app that compiles and whose
   specs pass does not fail at runtime for a reason the platform could have
   told its author earlier, and what does fail is caught at the earliest
   layer that can catch it (see
   [How failure is controlled](#how-failure-is-controlled)). Every contract
   violation — a duplicate key, a value outside a switch's cases, an effect
   feedback loop, a malformed payload, an exhausted resource — is reported
   as a classified, readable diagnostic naming the rule and the construction
   site, identically natively and in the browser.
   A bare trap is never an acceptable way to fail. A silent no-op is
   acceptable only where this design names it, says why no earlier layer can
   catch it and says what the author has in its place: a test that sees it,
   or a rule that avoids it.
5. **There is exactly one door to the outside.** Events enter, and effects
   leave, through the declared effect channel and the command stream. Apps do
   not call JavaScript. A service the platform does not model is reached
   through a *port*: a declared request kind whose messages leave in the
   command stream and whose answers enter as turns, performed by JavaScript
   the page supplies at mount. The host never exposes its state to an app,
   and no JavaScript value enters Roc.
6. **Cost is visible and bounded.** Payload size, startup, per-event work, and
   memory are measured, and budgeted wherever the repository alone decides
   them: the size of the platform’s JavaScript is checked, and the size of a
   module, which also follows the compiler, is reported, and in-flight work has fixed caps with
   typed refusal.
7. **Testable at the right boundary.** Reactive semantics, ordering, work and
   cleanup are asserted in fast, deterministic native specs. The same specs
   replayed in Chrome establish actual input, focus and integration behaviour.
   A decoded DOM model is evidence within its model, not proof of browser
   behaviour.
8. **Approachable and honest.** A Roc developer can learn the model from the
   documentation alone, and what the documentation says is what the platform
   does.
9. **Interaction and accessibility are part of correctness.** Controlled inputs
   preserve caret, selection and composition; focus is an explicit command;
   moving a surviving row preserves its DOM node.
10. **Intent and coordinated state are expressible directly.** Repeated
    occurrences stay distinct even when their payloads are equal, and one
    event expresses one atomic domain transition, decided by one pure
    function however many pieces of state it spans.
11. **The first frame comes with the document.** A page can show its first
    frame before its module arrives: the build renders it from the app's own
    mount. **Target:** default site builds prerender every declared concrete
    entry route. Fixed initial inputs let the engine bind that complete frame
    by reserved annotations, preserving ordinary content and replacing explicit
    placeholders later through normal scoped turns. Legacy pictures retain
    their defined replacement startup.

### Success criteria

- **Engine invariants:** native specs with work and effect counters, the
  `Dom.roc` oracle, roc-star property targets, long seeded walks of every
  app in the native spec runner, and soak runs with flat live allocations
  and Wasm pages.
- **Author outcomes:** maintained apps contain no workaround encodings
  (pointer zone keys are names the platform only hands back unchanged); a
  write to one store cell wakes the readers of that cell, wherever they sit,
  and not the rest of the tree; a write to one row of a table costs the same
  engine work whatever the table's size; a one-row change in a keyed list
  does constant engine work outside the list's own reconciliation; every
  contract-error class has a spec asserting its diagnostic.
- **External evidence:** the keyed js-framework-benchmark run against declared
  comparison frameworks, Conduit passing its journey against a RealWorld
  backend in Chrome, and recorded compressed sizes of the platform’s JavaScript files, checked,
  and of each example’s module, reported.
- **First frame:** the built page paints before the module arrives, stays
  inert until ordinary mounting, and behaves like an unprerendered mount
  after replacement. Native and Chrome specs cover the same app behavior.
  **Target adoption:** deterministic entry frames bind whole in both runners,
  with fresh independent engine state and the same subsequent behavior as a
  plain mount. Focused browser startup contracts establish parsing, controls,
  selection and resource continuity across engines. No DOM digest or browser
  consensus establishes identity. The module's size still determines when it
  becomes interactive.

### When a capability is built

The platform builds a browser capability when real applications are expected
to need it. It does not wait for a maintained example to be blocked. What it
requires is that the capability lands whole:

- a stated use in real applications, and what an app must do today without
  it;
- an API in the platform's own vocabulary, with what it deliberately leaves
  out;
- bounds and the behaviour at each bound;
- a failure analysis: each thing that can go wrong, the layer that takes it
  and what happens (see
  [How failure is controlled](#how-failure-is-controlled));
- an Appendix B entry wherever it touches the wire;
- the same meaning in both spec runners, for every step that drives it. An
  input no runner can drive faithfully is named in
  [The `.scm` spec language](#the-scm-spec-language) and held by a contract
  test;
- a runtime contract test;
- a demonstration: an example upgraded to use it or, where no example fits,
  a test app with specs.

A capability is declined for a reason in this design, such as: it cannot
mean the same in both runners, it needs a synchronous answer the engine
cannot give, it crosses a Non-Goal, or a port serves it as well. It is never
declined for want of an example.

### How failure is controlled

Failure is inevitable: the outside world fails, resources run out, and the
platform, the compiler and the browser have bugs. Roc has no
failure-and-unwind channel, so a crash is never caught and resumed: it
poisons the instance. The platform therefore does not promise an app without
runtime errors. It promises that:

- an app that compiles and whose specs pass does not fail at runtime for a
  reason the platform could have told its author earlier;
- what does fail is caught at the earliest layer that can catch it, is
  legible, and does not corrupt what is left.

The layers, in order of preference:

1. **Impossible to write.** A type rules the mistake out and the compiler
   rejects it: opaque types, typed props records with defaults, closed tag
   unions, a payload type that fixes which handler an event takes, and
   internal operations absent from app-facing types. A later layer is right only when no type expresses the
   rule.
2. **A value the app must handle.** A failure of the outside world arrives
   as typed data the app matches (`Refused`, `Timeout`, `Network`,
   `PortFailed(...)`, `FileFailed(...)`, `WorkLost(...)`, a `Try`), never as
   an exception and never fabricated. A mistake in the program is the next
   layer's: no value may disguise it.
3. **A contract error at the narrowest boundary.** A programmer error no
   type expresses, such as a duplicate key, is rejected where it is first
   knowable (when the program or a catalogue is built, at mount, at the end
   of the turn) with a classified diagnostic naming the rule and the
   construction site. It poisons the instance, and recovery is a fresh one
   (see [Error Containment](#error-containment)). How much outside input
   arrives is a bound instead, the next layer's. Outside data that would
   break a rule the app keeps, such as two rows with one key in a server's
   answer, is the previous layer's where the constructor it enters through
   answers it as a value: `Table.from_list` answers `DuplicateKey(key)`, so
   the type keeps the rule and the app decides what the user sees. Where
   no constructor does yet (an `each` site's list), the app checks data
   where it enters.
4. **Bounded.** Every queue, table and buffer that grows with outside input
   has a declared bound and a declared behaviour at it (see
   [Boundedness](#boundedness)): a typed refusal where the work can be
   refused, as the in-flight cap answers `Refused`, and poison only where
   dropping would corrupt, as when a feedback loop fills the ingress queue.
5. **Contained.** What still goes wrong is confined (see
   [Error Containment](#error-containment)): a trap discards its batch and
   never publishes a prefix, a poisoned instance keeps the last applied DOM
   and refuses further calls, a worker fails alone, a port handler's throw
   becomes a value, and an executor fault is contained like a crash. This is
   the floor, never the plan for a failure an earlier layer can take, and it
   does not undo an effect already performed.
6. **Checked by tests the design requires.** An invariant no type expresses
   is held by a test (see [Testing Architecture](#testing-architecture)):
   roc-star targets with reference models, the settle check after every
   step, seeded walks, soaks with flat allocations, contract tests of the
   runtime and the host against the wire, the independent `Dom.roc` oracle,
   both spec runners meaning the same, and pure `expect`s over decisions. A
   rule of an app's own logic, which the platform cannot model, is the last
   layer's.
7. **Left to the app's author.** This is allowed only as a stated
   trade-off: what is left, why no earlier layer can reasonably catch it,
   and what the platform gives the author in its place. That is usually a
   pure test that sees it and, where no test can, a rule that avoids it.
   Among those this design leaves: a component handed the wrong cell of the
   right type, a transition that left out a reset, and a write to a key a
   table does not hold.

A failure is taken at the earliest layer that is **reasonably practicable**,
and backed by later ones where they apply. That weighs API ergonomics, code
size, the Roc compiler as it is and the cost of a check on a hot path. Two
rules are firm:

- **A rule the compiler can carry is never left to a check at mount.** A
  contract error poisons the whole instance, and a check that runs only when
  its site mounts ships a typo in a rarely opened branch.
- **A bound whose count follows the app's data (rows drawn, messages
  received) is never a poison where a typed refusal or a structural bound is
  possible.**

Fuzzing controls the engine's own invariants. Generated sequences, checked
against reference models, hold propagation completeness, identity reuse,
effect lifetime, table views equal to a rebuild, allocation balance and wire
decoders that are total. A capability that adds an engine sequence adds it
to a fuzz target.

A capability's failure analysis is written against these layers, and is part
of landing whole (see
[When a capability is built](#when-a-capability-is-built)).

## Non-Goals

Each item is a scope decision with the condition under which it would be
reconsidered.

- **Per-request server rendering, streaming and SEO claims.** The platform
  is a client-side runtime. A first frame rendered at build time is part of
  the target design: the command stream remains the only render output, the
  engine commands binding of the declared annotated frame or ordinary plain
  construction, and JavaScript never reconstructs meaning. A corrupted annotated
  frame faults and requires explicit fresh recovery; it does not select a
  different meaning through mismatch repair. Per-request rendering or streaming is reconsidered
  only if a build-time frame cannot serve the intended apps. Search engines
  may index a picture; the platform makes no promise about it.
- **A native desktop GUI host.** The shipped platform is web-only. A GUI platform
  can use the engine package and consumes its supported command vocabulary.
- **Multiple roots per Wasm instance.** One mount owns one instance.
  Reconsidered only if many-widget embedding measurements show per-instance
  cost is unacceptable.
- **Recovery from allocation failure inside an instance.** Running out of
  memory, a Roc crash or a failed `expect` poisons the instance; recovery is a
  fresh instance. Separate prepare and commit phases, and allocation-failure unwinding,
  are deliberately not part of the architecture: the engine state is
  Roc data updated in place, and a Roc call has no failure-and-unwind channel.
  Reconsidered only if Roc gains one.
- **Host-held Roc values.** The host never holds, clones, compares or drops a
  Roc value other than the one boxed engine state, a worker instance's one
  boxed prepared state (see [Prepared state](#prepared-state)), and
  the byte lists it exchanges with Roc. Each box is opaque, moves whole
  into one Roc call and back out of it, and is dropped only by Roc, so the
  host needs no rule for sharing a Roc value: it never has one to share. The
  converse is allowed: Roc may hold a handle to a browser object, whose
  allocation is a slot in a typed host heap (see [Files](#files)). The host
  mints it, Roc's reference count is its lifetime, and the host learns of
  its last release when Roc frees it; the host never holds the handle.
- **A general-purpose JavaScript FFI.** A use the effect channel cannot
  express is a reason to extend its typed vocabulary, not to bypass it.
  Ports are that extension for services the page supplies, not a bypass. A
  port is one of three shapes of the effect channel — a command, a call with
  one answer, or a subscription — under a name the program declares and the
  page's JavaScript implements. Roc never calls JavaScript synchronously,
  never holds a JavaScript value, and is never called by it; every message is
  data in a declared encoding with the channel's id, bound, scope and
  lifetime. A capability the platform models (HTTP, storage, timers, history,
  focus, workers, files, cryptography, layout observation, media queries, time, entropy,
  the user's languages and time zone, and writing the clipboard) is not a
  port's business. Reading the clipboard on demand remains a port. Formatting
  with the browser's CLDR data is not modelled and may use a port. A live
  connection (a WebSocket or event stream) is a port subscription. Its
  reconnect policy is the app's state, written in Roc; the handler ends a
  lost connection rather than reconnecting by itself. Nothing that needs a
  synchronous answer (a default to prevent, a layout measurement inside a
  turn) can be one. The hosted effects a worker task calls (see
  [Workers](#workers)) are not an FFI either: they are a closed, typed
  vocabulary of the platform (reading a file, building one), callable only
  inside a job in a worker, never an import table an app extends.

## Non-Negotiable Constraints

1. **No compiler changes.** Everything is ordinary Roc plus a thin Zig host.
   Reproducible compiler defects are filed upstream and worked around narrowly
   (see [Compiler limitations](#compiler-limitations)); they never become
   platform semantics.
2. **No guessing or recovery that changes meaning.** Neither the engine nor the
   host guesses what changed, scans to rediscover identity, or repairs invalid
   input. What a turn changed is what its writes say they wrote. Invalid
   input is a contract error.
3. **Work scales with what changed, and the data structures must honour it.**
   An event re-evaluates only the holes and sites that read what it wrote and
   emits only the DOM operations those changes imply. A path that is linear in
   the changed set on paper but reaches it by scanning all nodes, all sites, a
   whole table or the whole DOM, or by comparing a large value with an
   earlier copy of it, is a violation. See
   [Complexity budget](engine/design.md#complexity-budget).
4. **The engine is pure Roc; the host only allocates, stages, keeps a call’s
   `dbg` text and classifies,
   and in a worker instance performs the platform's synchronous hosted
   effects on handles through the worker script.**
   All reactive scheduling, structural reconciliation, identity, effect
   lifecycle and ownership policy live in the platform's Roc engine. The Zig
   host owns the allocator, the boxed engine state between calls (in a worker
   instance, at most one boxed prepared state instead), the command buffer,
   one staged payload, the typed heaps behind the handles an app holds, the bounded text of the
   last call’s `dbg`s, and fault classification. JavaScript applies commands and performs effects. Reactive or structural logic in either is a
   defect.
5. **Types are never erased across a boundary that can disagree.** A site's
   storage is typed by the site's own closure; dispatch between sites is by
   message, never by a host-interpreted value. The encoded bytes that cross
   the Roc boundary are the command stream, event payloads, boot bytes,
   worker payloads and port messages, each with a declared encoding that Roc
   decodes and validates (a port message is JSON text in the platform's
   `PortJson` encoding, with its bytes and files beside it, which Roc turns
   into a typed value or a typed decoding error). In a worker instance only,
   and only inside a call that runs a task or a preparation (`work`,
   `prepare`, `ask`), the hosted effects also move a file's raw bytes, which
   carry no encoding and no type: a read (`read!`) answers a fresh
   `List(U8)` that the host allocates, fills from the file and hands to Roc
   with a single reference, and an append (`append!`) gives the host a list
   that it lends to the worker script, which copies the bytes out, and then
   releases. The only other values
   the host builds for Roc are freshly minted handles, each with a single
   reference, and the status codes and sizes a hosted effect answers.
6. **The command stream is the only output of the page’s instance that decides anything.**
   Everything an app does to the outside world — DOM structure, attributes,
   listeners, effects, navigation, storage, title, focus — is a command in
   the stream returned by one host call. What else the runtime reads from
   the instance is not a second way for an app to act: the program’s
   declarations, read once before mount; a fault’s class and diagnostic;
   the work record and the host’s counters, which are observation (see
   [Observation](#observation)); the list of handles Roc released during a
   call, read after its batch and effects and naming only handles no Roc
   value can reach any more; and the text of a call’s `dbg`s, read after it
   returns or traps and printed on the console. The engine, the runtime’s
   scheduling and the app never read that text back. A worker task’s effects
   act only on handles its job was sent or made, and reach the page only as
   its answer, an ordinary result.

## First Principles, Not Imitation

We derive the model that fits Roc — a pure, value-oriented language with no
mutable globals and no runtime read tracking — rather than porting another
framework.

**Elm** rebuilds the view and diffs per event: O(view size). We keep Elm's
discipline (pure description, effects as data) and reject the mechanism.

**Solid** discovers dependencies by running code under a mutable "current
observer". Roc cannot observe its own reads, so we cannot copy the mechanism.

**Incremental / Adapton** are the lineage we can build on: an explicitly
constructed dependency structure, ordered propagation, and an equality cutoff.

**The reframing for Roc.** Dependencies are *declared*: a `Signal(ctx, a)` carries
a signature of what it reads, the local layers and the store cells, built by
`map`/`map2` and the state, cell and row accessors before anything runs. The
engine never runs a closure to find out what it reads. Nesting gives the
order: a state, derived value or row is a layer at a fixed place on its path,
and a reader can only be mounted below the layers it reads. A store cell is
above every layer, so it is read at any depth.

**What changed comes from the write.** Elm's diff, and a cache of the previous
value in any other design, find a change by holding the value from before.
Roc updates a value in place only while it has one holder, so holding the
value from before turns every write of a large value into a copy, and the
comparison costs the size of the value as well. The engine holds each piece
of state once and has the write name what it touched: a handler answers the
set of layers and cells it wrote, and a table's operations record the rows
they changed. Equality pruning stays where values are small: at holes, at
the rows of a list, at `derive`.

**The tradeoff, stated plainly.** Declared reads are conservative. A hole that
reads `{cond, A, B}` to express `if cond then A else B` is re-evaluated when
`B` changes even while `cond` selects `A`; equality pruning suppresses the
output, not the evaluation. Value-dependent structure uses `when`, `switch`,
`each` and `table_view`, which rebuild a subtree when its shape changes, so
dynamic reactivity and dynamic structure share one mechanism. The same
conservatism has an app-level consequence: one coarse piece of state with
many projections wakes every projection on every change. The partitioning
rule — independently changing concerns are separate cells or separate local
states, rows edited by key are a table, and state that belongs to one row is
that row's — is the documented pattern that keeps app work local.

## Architecture

```mermaid
flowchart LR
    App["app: App.roc<br/>Elem tree of typed sites,<br/>a store of cells and tables"] --> Engine["engine/Core.roc (internal) behind Engine.roc (authoring API)<br/>pure engine: sites, layers, the store, each columns<br/>and their plan (Reconcile.roc),<br/>tables and their table views (TableCore.roc, View.roc, Seq.roc),<br/>effects, command encoding"]
    Engine --> Main["platform/main.roc<br/>keys · init · event · files · drop ·<br/>work · prepare · ask · forget"]
    Main --> Host["platform/host/host.zig<br/>allocator · one opaque Handle holding the store beside boxed sites, or, in a worker, one Box(Kept) ·<br/>cmd buffer · staged payload · handle heaps · dbg text · fault class"]
    Host --> Wire["command bytes in linear memory"]
    Wire --> JS["platform/runtime.mjs (and worker.mjs in each worker)<br/>apply commands · perform effects ·<br/>delegate events · contain faults"]
    JS --> DOM["browser DOM and services"]
    DOM -->|"event (node, handler, payload)"| JS
    JS -->|"payload_reserve + event"| Host

    Engine --> Test["platform/SpecRunner.roc<br/>native spec runner (Linux, macOS, Windows)"]
    Test --> Oracle["platform/Dom.roc<br/>independent command-stream oracle"]
    Scm["examples/*/specs/*.scm"] --> Parser["platform/Scm.roc<br/>one parser"]
    Parser --> Native["SpecRunner.roc (native)"]
    Parser -->|"emitted steps"| Browser["replay in Chrome"]
```

The engine is `Core.roc`, `Sig.roc` (read signatures, exact write sets and
the three scheduling decisions read from a write set: what a written layer's
site does, what the root's pass carries, and how far a walk goes),
`FxCore.roc` (the effect channel's request lifecycle as a state machine:
request ids, the in-flight table, the follow-up queue and the effect
counters, and every lifecycle decision that needs no site),
`Reconcile.roc` (the plan of an `each` site's reconciliation: which rows it
keeps, creates, drops and moves, from positions alone) and three
modules of its own for tables: `TableCore.roc`
(rows by key and the changes from a turn), `View.roc` (a sorted, filtered, windowed view kept up to
date from those changes) and `Seq.roc` (a table view's ordered keys). `Engine.roc` is
the authoring API over them. Its opaque `Table` wraps the internal table;
bookkeeping is a function of the unexposed `TableCore` namespace, never a
member of a type an app can name.

The repository has one platform (`platform/main.roc`), web only, shipped as
one platform bundle. The same release also carries a pure Roc engine
package, built from the same source with its own root. Its `EngineHost`
module gives platform authors the turn and worker entry points without
exposing the engine internals. Each platform owns its host bindings, opaque
boxes and supported vocabulary. An app has one entry, `main.roc`, binding its `program`
as `main`, and the platform builds it for two targets with per-target link
inputs:

- **`--target=wasm32`** compiles the app and engine to Wasm with the thin
  host. It is the product.
- **`--target=x64musl`** (Linux), **`arm64mac`** and **`x64mac`** (macOS)
  and **`x64win`** (Windows) give the app's native `.scm` spec runner: the
  platform's `SpecRunner.roc` drives the same `main` against the `Dom.roc`
  oracle, linked with a small native host (`host/spec.zig`: entry point,
  allocator, file and output services, worker jobs in child processes). The
  Wasm link drops the runner from an `--opt=size` module, which keeps a
  few kilobytes of it; a development module keeps what its linker does not
  remove, about 0.9 MB. Every build still compiles the runner before
  linking, since a platform provides one list of entries for all its
  targets. Because
  the engine is pure, the runner drives it by calling its turn
  functions and decoding the command stream; there is no simulated host
  with its own semantics. The host is one file for every system: what
  differs between systems (how a file is opened, a process started or
  memory obtained) is a small set of functions in `host/os_posix.zig` and
  `host/os_windows.zig`, never a difference in what a step means, so a spec
  means the same on every system the runner builds for. The Windows host
  links no C runtime, only kernel32, so the platform carries no Microsoft
  library and nothing is fetched for that target.

The same runner walks an app (`--walk`): a seeded sequence of user events
on live controls and of what the browser does around the app, from a fresh
mount, with every worker job run for real in a child process and every
other request answered from the answers the app's own specs give. It is
the platform's test of the engine over long sessions of real apps, built
from each app's ordinary `main.roc`, so an app carries nothing for it.

Fuzz targets cannot share that entry: roc-star requires a `target : Target`
value and links its own libFuzzer host, and a platform has one `requires`.
The platform's own targets, under `fuzz/` and beside the test apps that
drive the engine, are ordinary roc-star apps: a roc-star release is their
platform. They use `engine/main-fuzz.roc` for engine internals such as
`Core`. Properties that drive the Web oracle use `platform/main-fuzz.roc`,
which wraps that same engine test package. The engine is pure: no module
reaches a hosted function. A job's effects arrive as values (see
[Workers](#workers)), and the modules that call hosts (`Files`, `Effects`,
`Hosted`, `Cli`) belong to the Web platform. The two fuzz roots are
repository-only. An example that fuzzes its own pure logic does so with
roc-star alone, with a target named for what it checks (`fuzz-<subject>.roc`).
roc-star's allocation counters serve the fuzz
targets; the native host counts allocations itself for the spec runner's
walks and soaks.

Both hosts run the one engine and add no semantics of their own. What a test
observes of the engine (its work, its effect table, its allocations) comes
from the engine's own counters, the `Dom.roc` oracle, and the allocator
counters of whichever host runs it.

## Engine model

The [Engine Design](engine/design.md) defines site ownership, typed storage,
construction-site identity, scopes, propagation, components and the platform
boundary. Those laws apply to the Web platform and to every other platform
that uses the engine.

## The Command Stream Is the Only Output

Only output means the only way an app acts on the page. A fault’s diagnostic
and the text of a `dbg` are read beside the stream and decide nothing
(Non-Negotiable Constraint 6).

Each host call returns one complete command batch. The engine accumulates
commands into a `List(U8)` in the turn accumulator and hands it to the
host as the call's result; the host keeps it readable through `cmd_ptr` and
`cmd_len` until the next call, which hands the buffer back to Roc for reuse.

Rules:

- **Atomic publication.** A batch becomes visible only after the call returns
  successfully. A trap discards it; JavaScript never observes a prefix of a
  failed call. A marked view-transition batch is published whole later than
  the call returns, never earlier.
- **Apply, then perform.** The runtime applies DOM commands in stream order and
  collects effect commands, then performs the effects after the whole batch is
  applied, so an effect never observes a half-applied DOM. A shown property
  hides in stream order but queues a show at its position among the commands
  performed after the batch, when its content exists. A later decision for
  the same property supersedes an earlier queued show, including a later
  hide. The runtime checks the captured element and per-property intent
  token before performing it; a removed or superseded target is skipped.
  Other surviving shows, effects and reference commands keep stream order.
  A marked batch that starts a view transition is the exception described below.
- **Decided, not interpreted.** The runtime does not diff, reorder, coalesce or
  skip commands, except for the protocol-defined partition of a marked batch
  that starts a view transition:
  effects that name no node precede its DOM, and node effects follow it, each
  class in stream order. Its only state is the id → DOM node tables, parsed templates
  and live effect handles the commands told it to keep, plus the ingress
  queue and its index of report sources, the guard flag the last `GUARD`
  command set, the keymaps rendered on nodes and
  the document-key registrations commands registered, and the elements
  commands told it to observe, released by `RELEASE`, teardown or poisoning. Manual mode also keeps
  the bounded passive scroll, transition and native-callback observation data
  described below. At most one transition batch waits for its update callback,
  with its parsed templates and effect metadata; its command bytes stay in
  the host-owned buffer, without a copy. `RELEASE`, teardown
  and poisoning remove those registrations. Input delivery applies a declared
  policy; it does not decide application meaning. The controlled-value guard
  and the shown-property live-state table below are explicit protocol guards,
  not application-state diffing. Shown intent tokens exist only to reject
  superseded work within a batch.
- **Fresh views.** Any call may grow Wasm memory. The runtime re-reads
  `memory.buffer` after every call that can allocate, including
  `payload_reserve`, and never holds a view across one.
- **Determinism.** The same mount and the same sequence of inputs produce the
  same command bytes.

The mount element's namespace URI, optional prefix and exact local name are
engine inputs, separate from the app-visible `Boot`. The runtime measures
these finite facts; Roc uses them to resolve the context of raw constructors
and check literal placement. Neither side scans the mount's ancestors. A
mount under SVG retains that context, including an HTML child context under
`foreignObject`. Native and browser specs supply the same root facts. A
proof that a mounted state is fixed must account for these inputs as well as
the program and any app-visible boot values; an entry that reads no `Boot`
does not by itself prove independence from its enclosing element.

An element's child container is explicit in the command
representation: ordinary DOM children and an HTML template's `content` are
distinct targets. Roc chooses the container before encoding; the runtime
applies that choice. `Engine.element` keeps its ordinary DOM-child behavior,
while parsed markup places an HTML template's contents in the explicit
content target, for both HTML and XML source. These operations can resolve
the same element name while choosing different containers. Row templates
and hole paths preserve that distinction too.
Template content remains owned by the engine's ordinary scopes and is
disposed with them, but does not contribute to the template element's
`textContent` or ordinary descendant locators. The independent oracle models
both containment and observation rather than treating inert content as drawn
children.

Element properties, such as a control's live value, are their own commands,
from a closed table in Appendix B. Attribute commands set attributes, and
the runtime preserves each attribute's decided name, presence and text.
Each property row fixes its value type, encoding, allowed elements
and the attribute name it claims, if any; the runtime applies the
engine-decided value rather than inferring control state from a name.

### A prerendered first page

A first page is rendered from the app's actual pure engine output through the
independent `Dom` oracle. The configured renderer has one node walk for markup,
physical/logical child facts and producer scaffolds. It is not a second app
view or a browser-side reactive interpreter. The module's arrival still decides
when Roc-dependent controls become interactive.

Legacy opt-in pictures retain replacement startup: a marked `data-roc-picture`
root is held inert, the ordinary init batch replaces its contents in one task,
and producer-added inertness is lifted before node effects. Authored inert text
is preserved. A non-HTML root requires the explicit immediate ordinary HTML
owner marked `data-roc-picture-inert-parent`; no wrapper or enclosing namespace
is invented. Host-template markup which its parser would repair is refused.
The producer's opaque-HTML and exact parse-back refusals still apply.

**Target — deterministic annotated startup.** The following contract replaces
the earlier target based on whole-DOM digests and matching fingerprints. It is
an intentional architectural change: the build and page reproduce fixed initial
inputs, bind the complete first frame by reserved engine annotations, then use
the ordinary engine to update content and replace explicit placeholders.

#### Deterministic bootstrap is an API guarantee

For the same compiled app, bootstrap configuration and declared mount context,
the initial engine state, construction order, addresses and logical mount plan
are fixed. Fresh construction and annotated binding use different executor
instructions for that same plan; they need not have identical wire bytes.
The native producer and Wasm page use the same pure app/engine source under
the supported toolchain, not literally the same executable. Their logical plans
must be checked for agreement. No answers, user events or environment-dependent
updates enter before the bootstrap commits.
Ordinary external input is delivered only after the initial frame is bound.

The deterministic startup entry is the default for new sites. Its view and
store initializer receive the declared initial route, but are not handed live
Boot data. They can prepare ordinary immutable descriptions and construct
fresh state from fixed inputs. There are no hosted page functions and no live
clock, randomness, URL, storage, locale or viewport reads available to those
initializers. A callback may return a top-level prepared description; it need
not rebuild that description every mount. Existing Boot-reading program entries
remain supported with their current ordinary startup behavior. Eligibility is
recorded privately by these constructors; authors cannot set a Boolean flag
on a Boot-reading program to opt it into annotated adoption.

A fixed store initializer creates each instance's own store, table identities
and state, using the existing generated handles and ordinary engine. This is
not serializing engine state into HTML and does not depend on #248's compiled
state optimization.

The actual root's expanded name and container context must match the declared
bootstrap root; the build refuses a template with another root and Roc checks
the measured root facts at mount. Deployment supplies the matched HTML/module
assets as one compatible build. This is a compatibility contract, not a claim
that any HTML page generated by some version of the same app is interchangeable.
The existing versioned protocol remains checked. The tool also stamps a single
build token into generated frames and their generated loader/manifest, which
names the immutable module/runtime assets. Check that token before binding;
a stale or mismatched pair is a compatibility fault, never fresh fallback.
This identifies the generated build, not a digest or canonicalization of DOM
content. Serving different bytes under a content-addressed asset name violates
the deployment contract.

The simplest entry has one route and no extra initial data. A multi-route site
uses the route value declared for that generated page as its initial input.
The producer records an entry identifier with the frame; the client resolves
that identifier through the same compiled route catalogue. Both executions
therefore use the same explicit route and fixed route configuration. The
browser's current URL is not substituted during adoption. Current URL, query,
fragment and session data enter in later normal result turns.

Do not serialize a user's live Boot or store to obtain determinism. Apps needing
current browser data request an environment snapshot after bootstrap through
an ordinary typed one-shot effect. That service samples the existing declared
storage/environment inputs when its next-task read runs, after the bootstrap
acknowledgement, and answers with Boot-shaped public data; it follows
normal admission, refusal, ownership and result-turn rules. Its constructor is
available with this startup entry; its result cannot change the bootstrap call.
Other later HTTP, storage, media, time and entropy results use their normal
channels. Native image/media loading from the rendered document is browser work,
not an engine effect held behind this barrier. Native specs control later
result delivery explicitly.

#### Bootstrap barrier and first live turn

Current Core.init drains mount-time Self/refusal follow-ups. The new entry must
not inherit that behavior before adoption: a Self can replace an initial node
and recycle its address, leaving no matching node for an earlier creation in
the raw trace. Deterministic final output does not solve that replay problem.

The important boundary is between binding the cold frame and delivering its
queued follow-ups. Initial effect planning and admission still happen normally.

```mermaid
sequenceDiagram
    participant Runtime as Browser runtime
    participant Roc as Page Roc engine
    participant DOM as Existing page DOM
    participant Services as Browser services

    Note over Runtime,Services: Runtime stays busy through both synchronous calls
    Runtime->>Roc: Initialize with the fixed route
    Note right of Roc: Construct state and plan requests<br/>Queue Self and refusal follow-ups
    Roc-->>Runtime: Cold batch and private acknowledgement request
    Runtime->>DOM: Bind the complete frame and restore declared scaffolds
    Runtime->>DOM: Restore selection and producer-added gates
    Runtime->>Runtime: Release cold binding facts
    Runtime->>Services: Perform cold effects and finish batch bookkeeping
    Note over Runtime,Services: Any synchronous results wait in the bounded input queue
    Runtime->>Roc: BootstrapCommitted acknowledgement
    Note right of Roc: Drain queued follow-ups as ordinary turns
    Roc-->>Runtime: Follow-up batch, possibly with no DOM changes
    Runtime->>DOM: Apply the complete follow-up batch
    Runtime->>Services: Perform that batch's effects
    Runtime->>Runtime: Finish startup and allow ordinary input delivery
```

No browser task yields between the two calls. Native document resources, such
as images or video, may already have loaded before this sequence begins.

The new constructor introduces one private acknowledgement, without a second
effect lifecycle:

1. Construct the fixed initial store, sites and DOM plan. Evaluate initial
   request plans and apply ordinary admission, ownership and refusal rules.
   Queue Self/refusal follow-ups normally, but stop before the root drains them.
   No result reaction, external input or placeholder opportunity runs yet.
2. Return and apply the entire cold create-or-bind batch, followed by its normal
   effects. All logical nodes and handlers are bound before those effects run.
   Requests can start here even if a queued Self will cancel them in step 3;
   cancellation, handles, counters and result ownership remain ordinary rules.
3. After the complete batch, effects and release bookkeeping return, answer
   Roc's private acknowledgement request through the normal ingress. Drain the
   queued follow-ups with ordinary complete-turn semantics. Apply that call's
   whole batch and effects. Both startup batches are unmarked. An acknowledgement with no follow-ups or
   DOM updates still has valid batch framing and completes startup; it cannot
   depend on at least one Self or refusal being queued.
4. Finish startup, release temporary indexes and allow normal input delivery.
   `mount` resolves here; explicit placeholders can still be Waiting. Later
   results and opportunities enter ordinary turns. No user event is replayed.

Fresh and adopted mounts use this same ordering. The producer captures the cold
frame after step 1, before acknowledging it. It separately validates the
acknowledgement in the oracle without performing hosted effects or supplying
external answers. Do not publish the post-follow-up DOM as the cold frame.
Existing program entries keep their current lifecycle. This is a deliberate
startup timing change: current init can cancel a request before the host ever
performs it, whereas the new entry may perform then cancel that request. An app
must not rely on cancelling an already issued request to prevent its external
side effects; a placeholder/readiness condition can defer the request itself.

The acknowledgement is one platform-only occurrence per instance, not an
app-callable request alias, in-flight slot or callback queue. A duplicate,
missing-state or out-of-order acknowledgement is a classified protocol fault.
Every ingress, including file/key payload routes and results, checks the same
startup state. Synchronous effect answers wait in the runtime's existing bounded
input queue; acknowledgement precedes their delivery. Normal queue refusal and
containment still apply. No Roc call reenters command decoding or invalidates a
buffer still in use. There is no task yield between cold apply and acknowledge.

Producer-added gates are restored after the complete cold DOM binds, before
node effects (including focus) run. The runtime remains busy until the
acknowledgement settles, so synchronous focus/change notifications cannot start
an app turn midway through startup. No browser input task can interleave these
synchronous calls. The resulting visible controls are usable when mount returns;
if either call faults, startup containment holds the declared HTML root (or
its explicit HTML owner for a foreign root) inert until fresh recovery. Native
interaction is not promised inside a faulted fallback. Restore gates
by their actual DOM object, never by an address that a Self may recycle.

No dormant-effect start pass, effect-site index, sampled-input copy, speculative
state or second boxed engine state is introduced. The only additional engine
state is the bounded startup phase and the ordinary queue it already owns.
All initial effect kinds keep their normal evaluation and lifetime semantics;
only delivery of initial follow-ups moves across the cold-batch barrier.

Default-mount and per-entry validation run through acknowledgement, preserving
fixed request/declaration/follow-up checks. Deferred placeholder bodies retain
separate activation specs. Do not claim validation of every unused branch.

#### Build every declared entry route by default

`roc signals.roc build` produces annotated prerendered HTML for every declared
concrete entry route. There is no repeated --picture list in the normal
workflow. The app supplies one finite typed route catalogue used for entry
selection, URL construction and build enumeration; the CLI does not crawl links, inspect arbitrary
Roc functions, or maintain a second route list. A single-page scaffold declares
only `/`. Direct loads and browser reloads of any catalogue entry receive that
entry's initial frame and adopt it with the matching app module.

One catalogue supplies both the pages to build and the fixed entry selected
when each page loads. The normal build stages every declared concrete entry.

```mermaid
flowchart TB
    Catalogue["One typed catalogue of concrete entry routes"] --> Build["signals.roc build"]
    subgraph Staging["Atomic staging"]
        Pages["Annotated entry pages<br/>for example: /, /about/, /tasks/"]
        Assets["Shared immutable module and runtime assets"]
    end
    Build --> Pages
    Build --> Assets
    Pages --> Validate["Validate every entry and check output collisions"]
    Assets --> Validate
    Validate --> Publish["Publish dist atomically"]
    Publish --> Load["Direct load or reload of one entry page"]
    Load --> Select["Its embedded entry id selects its fixed route"]
    Select --> Adopt["Construct page state and adopt that entry's frame"]
```

Dynamic route families need concrete enumeration or a declared shell and hosting
rule. Query and fragment values are later browser facts, not extra build pages.

Route-specific startup is part of the first design, not a deferred extension.
An entry binds a public URL path to a fixed initial route/configuration value.
The engine emits that selected entry's annotations through the same mount.
Only the bounded entry identifier and necessary public bootstrap facts go into
HTML; private browser storage and the full live Boot are never captured there.
No general snapshot of the application store is introduced.

Reuse the current producer and atomic dist staging. Emit a page at each route's
checked output path, with links to shared content-addressed module/runtime
assets linked for its depth. Rewrite only generated loader/template references
and the manifest, preserving the existing Dist boundary: never search/replace
app-emitted attributes, text, annotation values or startup data. A render/refusal, unsafe path, duplicate output
or asset collision fails the build without partially publishing dist. Query
and fragment variants cannot produce conflicting files for one path; they
normally affect the later live turn, not the fixed path's bootstrap.

Parameterized or data-dependent route families require a finite declared set of
concrete entries or an explicitly authored static shell. Do not claim that a
static build enumerates every possible database id or URL. The catalogue selects initial entries and supplies canonical path/link helpers;
it does not introduce a JavaScript router or automatically replace an app's
ordinary navigation decisions. App state/history operations choose later views.

For annotated loads, the embedded entry id is authoritative until bootstrap
commits, even if live query/fragment differs. For a development or --no-prerender
load, Roc resolves the pathname against declared concrete entries before it
hands the fixed route value to the app. Query/fragment are not initializer
inputs. Unknown paths select an explicitly declared fallback entry, or refuse
entry selection with a classified diagnostic if there is none. A static host
can serve an explicitly built shell for a dynamic path only through its
configured fallback/rewrite rule; that shell retains its own entry id. The tool
does not invent hosting rules or silently assume all unknown URLs mean `/`.

Provide an explicit `--no-prerender` build opt-out. New scaffolds use the eligible
entry by default. Existing Boot-dependent startup must migrate to a deterministic
entry plus later facts, or use that explicit opt-out. Default builds must not
silently omit a declared route or pretend an ineligible program has an adoptable
picture. Plain/development mounting and old build artifacts remain separately
defined compatibility paths.

#### Content and placeholders

Content present in the deterministic bootstrap is intended to survive startup.
This is the default Keep contract for the initial frame; an additional wrapper
function solely to restate that default is unnecessary.

An explicit placeholder owns temporary static content and a live body. The
same ordinary initial engine mount draws that static content in the producer
and browser. There is no special picture-mode application view and no eager
mount of the live body just to produce the picture. Its appearance is real
initial UI whose later replacement is intentional.

Both kinds of content participate in the same initial adoption. Only the
placeholder has a planned later replacement.

```mermaid
flowchart LR
    subgraph Before["Before the engine starts"]
        Keep0["Ordinary content<br/>for example, an existing video"]
        Static0["Explicit static placeholder<br/>for example, an image"]
    end
    subgraph Bound["After whole-frame binding"]
        Keep1["Same video node"]
        Static1["Same placeholder nodes"]
    end
    subgraph Later["Later ordinary turns"]
        Keep2["Retained video<br/>ordinary reactive ownership"]
        Body["Live body mounted in its owning scope"]
    end
    Keep0 -->|bind existing node| Keep1
    Keep1 -->|no declared replacement| Keep2
    Static0 -->|bind existing nodes| Static1
    Static1 -->|ready and given an opportunity| Body
```

Retention does not freeze content: later declared updates and scope disposal
still apply. A placeholder delays live-body instantiation; its immutable recipe
may be prepared earlier to establish declared reads.

The app-facing startup surface uses the existing Engine and Html namespaces:

- `Engine.program_startup` and `program_startup_store` receive one typed entry
  catalogue and initial-route callbacks, without live Boot. An immutable prepared
  ordinary description can be returned by those callbacks. The catalogue also
  supplies checked paths for links and the default build enumeration.
- `Html.Static` placeholder content with checked markup and escaped text, without
  live handlers, local state, refs or engine effects. Its implementation must
  lower through ordinary descriptions and the existing renderer; it is not a
  second generic constructor interpreter.
- `Html.placeholder` takes nominal props, static content and a deferred live body.
  Props contain `ready`, default True. Auto progression is the default. The
  body may return an ordinary prepared Elem, including the existing prepared
  store-root pattern. Static images/styles may load browser resources normally.
- A typed environment snapshot request for post-bootstrap facts. Existing
  ProgramProps declarations continue identifying which storage/media/zone
  inputs the app needs; they grant no initial access to their values.

Do not add generic activation policies or arbitrary priorities yet. The public
promise is that an eligible placeholder progresses automatically, not that
large pure Roc functions can be interrupted.

Authors put shared size/aspect-ratio constraints on ordinary layout containers.
Use native video poster when the player itself should already exist; use an
image placeholder when constructing the player should wait. No automatic frame
extraction, geometry inference or zero-layout-shift guarantee is introduced.

#### Engine annotations and whole-frame adoption

Reserve exact private attribute names for engine-generated node, frame and
logical-child annotations. Application constructors and literals must reject
those names; existing authored bootstrap opt-in markers remain separate.
This deliberately changes the current design rule that all claim roles live
outside owned DOM. No annotation is an application identity or a public id.

The producer annotates the ordinary initial command output with its engine node
addresses. Those addresses are valid here because the entire initial execution
is the same, including keys, branches and allocation order. Generic table keys
need no new serializer; bootstrap rows can be retained with the rest of the
frame. After bootstrap, keyed equality and scope identity are exactly the
existing engine rules. A node id is never inferred from text, DOM position or
an inspected key.

Element annotations give direct bindings. Parent annotations carry the logical
child facts already available from the renderer: adjacent/empty text runs,
comment addresses and control scaffolds. They let Roc command text splitting,
empty text creation and scaffold restoration without wrapper elements or a
separate whole-page envelope. Authored comments never acquire an engine role
from their spelling. The exact private encoding must be specified with the
wire implementation, using bounded counts and lengths.

Retain the renderer's refusal of opaque `Html.unsafe_html` in a cold frame.
Executable markup and custom-element behavior that can mutate managed structure
before binding are outside this entry profile: refuse unsupported declarations
at build/entry validation, rather than publish an adoptable claim. An explicit
placeholder can defer such live construction through the ordinary engine, or
the app can choose plain mounting. Native iframe documents remain separate
browser-owned content. No shadow-tree or custom-element hydration protocol is
introduced here.

Roc derives create-versus-bind/assert instructions from the same cold mount
plan. It does not execute another application view or compare application state.
Producer creation bytes and page binding bytes may differ; their declared UI,
addresses and effect stream must agree.

Initial declarations must have one writer per expanded attribute name on each
element. The deterministic entry rejects duplicate ordinary attribute declarations,
as properties/listeners already reject conflicting claims. Do not assert each
write against the final HTML of a last-write-wins sequence: even a deterministic
`src=a; src=b` cannot bind without repeating a resource setter. This is a narrow
new entry-profile contract, checked where descriptions/literals enter the engine,
with the construction site named. The same rule covers template holes and
static attributes after name expansion. Later ordinary updates remain writes.

Startup performs one bounded annotation traversal, including template content,
then binds the complete initial command batch to those nodes. It does not
canonicalize the whole tree, hash it, compare browser snapshots, infer local
compatibility, or discover replacement regions. Known logical-text/scaffold
instructions are part of producing the same frame, not mismatch recovery.
The executor preserves native selection endpoints across the text boundaries
Roc tells it to normalize, rather than assuming `splitText` preserves them in
every browser. Capture at most 64 current ranges plus primary direction before
mutation; map text offsets and container boundaries using only the declared
partitions, and restore before node effects. This bounded browser state is not
application state or identity and is released before another Roc call. An
excess range count is a named startup resource refusal before DOM changes.
A backward single range needs `setBaseAndExtent` or `collapse` plus `extend`;
an unsupported direction capability, or a backward/complex multi-range primary
that those APIs cannot restore without clearing other ranges, refuses before
normalization. Forward multi-range restoration keeps the primary range last;
controlled value writes still own their usual selection behavior. No browser
sniffing or inferred text matching is needed.

The operation is O(initial frame) once. No adoption data is carried on an
ordinary update path.

The annotated path retains the existing producer limits of 16 MiB for the entire
page, 262144 physical nodes and depth 1024. Add cold-only limits of 262144 logical
address bindings (including aliases and omitted text) and 8 MiB aggregate
annotation values. Count logical and physical resources separately; aggregate
page bytes still include annotation syntax. Builds refuse excess with the route
and resource named, leaving dist intact. These are annotated-frame limits, not
new limits on later ordinary reactive UI.

The executor validates annotation lengths and integer framing before decoding
lists or indexing. It uses a bounded temporary map, not an array allocated by
the largest supplied id. Every supplied address must occur in Roc's expected
binding set; every expected address must bind. Several declared aliases may
name one physical node where the ordinary plan allows it; one address cannot
name two nodes. Template content has its own container. Overflow, duplicates,
missing entries and unexpected format are executor diagnostics, not repair
requests. Boundary corruption remains out of contract without becoming unchecked
allocation or an unsafe memory access. Exact private spelling/byte encoding is
an implementation proof obligation; the limits are chosen here explicitly.

Roc commands adoption and its explicit bind/assert/write operations. The
runtime resolves annotated addresses and executes them; it does not decide
reactive identity or choose a fallback. Preconditions include unique ids,
expected node kinds/names, expected ownership/container relationships and
complete command bindings. Annotations are checked transport, not permission
for arbitrary ids to index tables unchecked.

Already represented attributes and text are not rewritten merely to prove
ownership. In particular, adoption does not detach/reinsert retained elements
or repeat correct resource source setters. Explicit property/scaffold/control
commands still run where markup is insufficient. All engine-owned initial
nodes are bound before initial effects or input delivery. Release the binding
index before acknowledgement; keep only explicitly bounded gate restoration
facts until restoration, then release them too. The engine thereafter uses its
normal id tables, routes and site tree.

#### Contract violations and native behavior

Roc exclusively owns the managed structure. Third-party DOM edits, stripped or
forged annotations and mismatched deployed assets violate the adoption contract.
They are not a new input class for a tolerant reconciler. Where executor
assertions detect a violation, report a classified startup diagnostic, poison
that instance and offer the existing explicit fresh-mount recovery. Do not
attempt local repair, retry preparation, expand replacement through active
siblings or silently reinterpret the page. This is not a security boundary
against scripts already running in the page.

The contract concerns engine structure and declared values; it does not outlaw
normal browser-owned media playback, selection or native UI state. Such state
is retained where no declared Roc write owns it. Roc-controlled values have
explicit ownership and gating before activation. An arbitrary extension's
added disabled/inert attribute is outside the supported ownership contract;
there is no promise to repair it or preserve its meaning.

Native links and declared native content can be useful before the module
arrives. Roc-dependent controls wait until BootstrapCommitted has settled; no
events are captured for replay and no attempted interaction activates a body.

The producer's one model walk carries ancestor event-ownership facts and marks
controlled interactive subtrees under the supported entry profile. Own and inherited handlers,
controlled properties and managed form behavior count. Gate managed forms and
editable surfaces that could change engine-owned structure conservatively.
The entry profile admits native links, media and readable content explicitly;
forms, controls, editable surfaces and native interaction whose result changes
managed structure remain gated even when they have no own Roc listener.
An associated label cannot remain interactive while its target is gated: derive
that gate from the declared form-control relation in the same bounded producer
pass/index, or refuse an unsupported relation. Do not infer it by rescanning DOM
ancestors for each control. Browser-owned playback and selection of declared
native content remain permitted.

Native associations must stay within the managed root: a label and its target,
a form and every associated control, and native radio groups cannot connect
managed content to elements outside that root. The producer and engine own no
outside elements to gate or restore. In browsers, an external label can toggle
an inert target, and an external submit button can submit an inert form. The
app author must keep these relationships inside the root, including when later
page scripts add elements; startup does not sweep the surrounding document.
Browser contract probes exercise these external associations to preserve this
ownership requirement. Within the root, native details controls are gated;
named details groups are refused because parsing can remove an authored `open`
attribute through the group's native exclusivity before startup can bind it.

Restore only producer-added inert facts, preserving authored inert/disabled
values. Do not add disabled as a second producer gate.
Independent native text/links outside these gated ranges remain available; an
app placing content under a controlled ancestor cannot claim that content is
independent of that owner. Producer-inserted gates are scaffolds with explicit
Roc restoration instructions, never browser-inferred policy.

An HTML root receives no automatic whole-root inert blanket. A non-HTML root
uses its existing explicitly declared immediate HTML inert owner until startup
completes; no promise of early native interaction is made within that owner.
Refuse unsupported control-gating constructions with a named build diagnostic
rather than silently gating all unrelated content. Test ancestor handlers,
label/target relationships, authored gates and accessibility exposure. Reject
unsupported declarations in the entry profile; do not advertise arbitrary mixed
HTML as supported before those tests pass. Forms retain the existing mounted
policy of preventing native submit defaults; the pre-engine gate makes that
transfer explicit, so preactivation native forms remain the author’s choice.

Plain mounting without a picture remains ordinary construction. Legacy
replacement-only pictures keep their defined path. The new annotated path has
no automatic mismatch fallback; a loader can explicitly choose a plain mount
before entering it, and fault recovery creates a fresh instance.

#### Later replacement and automatic progression

All initial retained content is adopted as one frame before any deferred live
body mounts. There are no half-adopted pending regions, retained picture claims
waiting for future activation, or cross-call staged bootstrap commits.

A placeholder is then an ordinary owning site: Waiting, Active or Disposed.
It owns only its live description, static body and readiness bookkeeping.
Waiting does not retain an earlier store/environment or allocate live-body
state, subscriptions, refs or requests. The body thunk may nevertheless run to
prepare its immutable description and declared-read signature, as ordinary
conditional bodies already can. Auto promises deferred live instantiation, not
that all CPU in an arbitrary description-building thunk is deferred. Never
sample a live reading while preparing that recipe. Measure recipe preparation
separately from mounting; top-level ordinary descriptions can reduce it. Ordinary Changed routing updates its
readiness through declared reads; a body receives the current environment when
it mounts. Recipe preparation may happen earlier, independently of mounting.

An eligible Waiting site appears at most once in a FIFO ready queue. True-to-
false readiness removes it; false-to-true appends it; delivery rechecks readiness
and owner generation before constructing anything. Active sites ignore later
readiness changes; ordinary branches dispose them. Removing a waiting site
unlinks it and releases its description/static scopes without starting work.
A nested placeholder becomes eligible only when its enclosing live body mounts.

The two boxes inside Waiting are queue membership, not additional lifetime
phases. The static body remains drawn until a valid opportunity mounts the live
body or the owning scope is disposed.

```mermaid
stateDiagram-v2
    [*] --> Waiting
    state Waiting {
        state "Not in the ready queue" as Unqueued
        state "Queued once in FIFO order" as Queued
        state InitialReadiness <<choice>>
        [*] --> InitialReadiness
        InitialReadiness --> Unqueued: ready is False
        InitialReadiness --> Queued: ready is True
        Unqueued --> Queued: ready becomes True
        Queued --> Unqueued: ready becomes False
    }
    Queued --> Active: Opportunity after startup with ready and live owner
    Waiting --> Disposed: Owning scope disposed
    Active --> Disposed: Owning scope disposed
    Disposed --> [*]
```

Once Active, readiness changes do not send a site back to Waiting. One
opportunity mounts at most one eligible body, using current state. Nested
placeholders become eligible when their enclosing live body mounts.

Activation consumes the waiting site's readiness and one-shot body factory.
The active site owns its live block and transport anchor; it must not retain
an unused factory that captures the body's original runtime input beside its
current state. An authored reset or remount recipe retains the values it
actually needs through its ordinary handler or scope ownership.

Roc requests one cancellable browser-task opportunity while ready work exists.
Its result enters the normal turn mechanism after BootstrapCommitted. The
runtime only supplies that opportunity; Roc selects the FIFO owner. One
opportunity mounts at most one eligible body, replacing its explicit static
range, then applies normal settling/follow-ups and effects in that complete
call. No speculative body awaits later DOM acceptance.

This closed platform service has at most one registration per instance,
including a callback already posted to the input queue. It is not an awaited
app request and does not consume `max_inflight`; that bound may be zero without
stalling placeholders. Give it explicit protocol records and counters, owner
phase/generation checks, cancellation and teardown. It carries no app payload or
captured environment. A callback arriving at the existing input-queue bound
causes classified containment, never silent loss or eager activation.

Use one specified browser-task adapter (`MessageChannel`, or `setTimeout(0)`
when unavailable), with cancellation invalidating its generation. This is
mechanical effect execution, not a host policy for choosing sites. Idle callback
availability has no role. Automatic progression means progress as the host
runs tasks; there is no wall-clock guarantee while a page is suspended or its
event loop is blocked. The native runner supplies the same occurrence explicitly
and never activates a body merely because time passed in the test process.

Queue storage follows waiting sites, one entry per eligible site. There is no
separate cap that activates overflow eagerly. Remove an entry on False or
disposal; cancel the registration when none remain. Recheck both current
readiness and the live generation before mounting. Completing BootstrapCommitted
arms the first registration when the queue is nonempty, even when that acknowledgement had no follow-ups or DOM writes.
Afterwards, queue transitions arm it when needed, and a delivered opportunity
arms its successor only after its complete turn settles. This bounds externally retained callbacks independently of placeholder count.

Each replacement costs its own static/live subtree, and unlink is O(1) with
indexed links. No root/pending-site sweep occurs per opportunity or ordinary
write. One synchronous body is not preemptible; expensive authors divide work
at placeholder/component boundaries. Preserve scope disposal, effects,
reparenting, handles and uniqueness exactly as ordinary branch mounting does.

The private ready-owner index is a compressed radix tree over U64 addresses.
For Q > 0 live entries it has Q leaves and Q-1 forks, in addition to each owner's
route path; an empty index retains none. Removing an entry immediately collapses
its now-unary parent. There are no historical owner records or retained
peak-capacity slots. Each traversal
visits at most 64 forks; insertion and removal each use at most two traversals.
Updates rebuild only that bounded path, preserving changed-set work even in
compiler shapes where builtin dictionary removal makes the next insertion copy
all entries (roc-lang/roc#13194). Structural validation and equality walk the
index only in diagnostics, never on an ordinary update path.

#### Descriptions, instance construction and DOM binding

Description preparation, runtime parameter binding, instance construction and
DOM binding are distinct phases. Preparing an immutable ordinary view description
may happen while compiling and may be reused by independent mounts. It samples
no live state, retains no earlier environment and creates no mounted scope.
Each instance owns fresh store/table identities and live site storage. An
optimization must preserve this ownership and in-place update law; serving an
immortal mounted value is not permission for first-write whole-table copies or
allocation-counter exemptions.

A placeholder's body may be prepared early to establish declared reads, while
its state, refs, handlers and effects belong only to its later mounted scope.
Current state reaches that scope through the normal turn, never a captured old
store. A static placeholder uses the checked markup lowering and existing
renderer, without another constructor interpreter.

Row instances may contain dynamic sites already mounted in the cold frame.
Their inserted siblings can shift the template skeleton's ordinary child
positions before adoption starts. The renderer therefore supplies explicit
row-hole targets as bounded frame-local logical ordinals. These transport
locations do not name app identity or serialize keys. Binding asserts the
compiled template skeleton and resolves the declared targets, skipping only
explicitly declared dynamic ranges; it does not rediscover a row by DOM position.

### Applied in a view transition

`ViewTransition(types)` is a command issued by an ordinary effect site over
what changed, so result turns animate by the same rule as DOM events. It
awaits no result and occupies no in-flight slot. The unit is the complete
batch of one host call: requests from its turns, including `Self` follow-ups,
merge through a hash set in first-issue order. The mount call, including its
follow-ups, is always unmarked. No CSS identifier validation or type-count
cap is imposed; the command buffer's structural bound is the bound.

Every nonempty page batch has a flags byte. A marked batch ends with one
`TRANSITION` holding the collected types (Appendix B). The engine decides
this mark; the runtime never infers it from DOM changes.

When `viewTransitions: "document"` (the default), the actual document is not
hidden and `document.startViewTransition` exists, application has two reads:

1. Read the whole buffer in place, retain `TEMPLATE` definitions and collect
   effects and types, without changing the live DOM. After framing validation,
   perform `SERVICE_FX`, `SERVICE_CMD`, `CANCEL` and `GUARD` in
   stream order. These effects name no node. Saves and port commands issued
   in a click's turn still run in its listener's stack.
2. Ask `document.startViewTransition({ update, types })`, falling back to
   its function form without types if the options form throws. In its guarded
   update callback, read the buffer again and apply DOM commands in stream
   order, without redefining templates or repeating early effects. Perform
   node effects (`REF` and queued shown-property work) in their stream order,
   drain released file handles, clear busy and drain queued inputs.

This partition deliberately changes cross-class effect order: a reference
command issued before an HTTP request runs after it. An early effect sees
the old DOM; a node effect sees the completed new DOM. Neither sees a
half-applied batch. Resolve files when their effect is performed and hold
the browser object until result or cancellation; releases still drain only
after DOM application and remaining effects.

While the callback waits, no page-instance Roc call or payload staging is
allowed. The host's command buffer stays valid and is never copied. Inputs
queue against the old page, and are delivered after the update; queued DOM
events whose element was removed or whose id was recycled are dropped.
The callback runs at most once. After 1000 ms without it, apply directly and
skip the transition; a later callback does nothing. A full raised budget of
the ingress queue while waiting also forces application and draining, rather
than poisoning.
This exception applies only to the waiting gap: overflow during early effects
or DOM application keeps the ordinary busy feedback-loop bound. Unmount,
poisoning and recovery invalidate old callbacks and release pending metadata.

With the API absent, the option `"off"`, or actual
`document.visibilityState === "hidden"`, read once and apply directly with
effects after the DOM. The app's `environment.visible()` is not this browser
safety check.
If starting a transition throws after early effects ran, apply directly
without repeating them. An early-effect fault leaves the old DOM and drops
the batch; effects already performed stand. A callback fault is contained as
`executor`, and skips the animation. Rejected `ready` or `finished` promises
are bounded passive monitor diagnostics, never application faults.

A transition belongs to the document: it can capture the page and each named
element, holds rendering until the update, and replaces any preceding
transition, including another mount's, at its final state. This browser cost
follows the page and named elements, rather than the changed set. An embedder
that does not own the page chooses `viewTransitions: "off"`. The engine's
propagation work is unchanged. Names come from app keys and CSS; duplicate
live names can lose the animation without losing the update.

A removed row survives only as a browser snapshot. `REMOVE` and `CLEAR`
detach nodes and release identity normally; keeping an outgoing node would
let a recycled id route input to its new owner and make the oracle disagree
with the browser. For a long exit that must retain real content, the app
keeps an explicit leaving row and removes it on a scoped timer's `Fired(_)` or
`Refused` result. Entrance CSS can use `@starting-style`; `MOVE` remains
`insertBefore` and may replay it. `Element.moveBefore` would change focus
semantics and is not adopted. No frame subscription is introduced: CSS
interpolates values, `Interval` supplies coarse progress, and a custom
canvas element owns any drawing frame loop.

The transition overlay's `pointer-events: none` permits input to uncaptured
UI, but captured subtrees remain unavailable to hit testing until their
snapshots finish. Reading List disables the root capture, names book rows
by their table keys, and keeps its form and shelf buttons outside captures;
controls inside books still incur that browser cost. Its shared app CSS
handles reduced motion and uses `@starting-style` only as the fallback where
view transitions are unsupported. The runtime does not alter the app's CSS.

Manual mode records applied marked batches, skips each animation once its
update ran, and exposes `idle()` until `finished` settles. Replay waits for
it before the next step, so native and Chrome specs see the same final DOM
without an overlay intercepting input. Both runners retain transition
observations under the same bounds: newest 4096 records and at most 1 MiB
of encoded type bytes (four length bytes plus UTF-8 bytes per type).
Ordinals and the total count are absolute U64 values, represented as decimal
strings at the JSON boundary. Eviction makes an old ordinal unavailable;
an oversized record clears older history and is itself unavailable. Neither
changes app progress or the total count. U64 exhaustion disables observation
with an explicit diagnostic, never app execution. This bounded observation
history does not cap types in an actual batch.

## The Effect Channel

Effects are data. An effect site watches a value and, at mount (`watch`,
`watch_latest`) or only on change (`watch_changes`, `on_post`), turns it into a list of
requests. A site's `Reaction` is given the value the request was issued for
and its result, and is a reducer over a local state (`State.on_result`) or a
decision over store cells (`Engine.react`, `react_by`). A `resource` site
turns the answers into a layer instead of a write.

**Requests the user's action asks for.** A handler writes state and never
issues a request: a request issued from a handler would have no site, so no
owner path, reaction, scope or disposal rule, and would be a second
mechanism. A request a click asks for (a save, an add, a write to browser
storage) is instead *posted* to an outbox. `outbox(sender, body)` is a site
that gives `body` an outbox, as `state` gives it a state, and an `outbox_cell` is
one of the store, whose sender the program's start names (`Store.sending`). An
outbox is never without what sends it: a store with an outbox that has no sender,
or two, is a `contract` error at the start. `on_post(plan, reaction)` is the
sender, with `watch_changes`'s lifecycle (nothing at mount, nothing cancelled for
a later post). The posts are no value that a site compares, so one equal to the
last is sent, and a turn may post any number of times.

A turn that posts notes each post, and works on nothing else for it: an outbox
that nobody wrote costs nothing. When the turn ends the posts are taken from
their outboxes in the order in which they were made, whichever outbox each went
to, and all requests of an outbox are held in one step. After the turn's own
passes they are issued in that order. So the place on the page and the order of
the senders have no meaning. A post of a reaction goes out at the end of the
reaction's turn. A pure `expect` on the reducer or the decision sees both what
changed and what is sent (`Store.posted`).

An outbox of the page is disposed with its scope. A post of that turn is still sent.
A kept request is still answered, and what its reaction posts to the outbox that has
gone is sent as well, by the root, with the sender's reading of the values as they
were when the scope went. What such a post asks for with the policy `Cancel` is
skipped and counted, since it would have stopped with the scope. A store's sender is
never disposed.

An effect plan returns `List(Ask(output, error))`. Each ask pairs one request
with the reader of its own raw result. The site retains that reader beside
the request's issued-for value, separately for every admitted request, and
its reaction receives `Try(output, error)`. `Ask.map_ok`, `map_err` and `map`
adapt heterogeneous requests to one application answer vocabulary before the
list is built. Only those transformations and sent-request inspection are
public members; constructing or invoking the reader is internal machinery.
A resource retains its reader too: receiving a result never recomputes its plan.

Disposal reparents a kept request's issued-for value and reader together.
Cancellation, supersession, terminal results and refusal drop that reader;
progress and an answer that others follow retain it. The in-flight
table's existing terminal/liveness decision is authoritative, carried on
internal delivery without another table search. Progress uses the original
issued-for value without invoking its result reader. This adds no host-held
Roc value, wire kind, queue or bound. `command` adapts an unawaited command
into a typed plan; `raw` deliberately exposes the whole raw Result union.

### Request kinds

- **Commands** are emitted and forgotten: history `Push`/`Replace`, `Title`, and
  local and session storage set/remove (`SERVICE_CMD`), plus
  `Focus`/`Blur`/`SelectText`/`ApplyValue`/`FocusInPlace`, `ScrollIntoView`
  and `ScrollTo` on a named reference (`REF`, resolved at the
  end of the turn). With a port's command and a download, below, they are the
  tags of `Command`, the type a cleanup's plan returns (see
  [Explicit Scopes and Disposal](engine/design.md#explicit-scopes-and-disposal)).
- **`ViewTransition(types)`** is also a command: it marks the call's batch,
  never the mount batch, and merges types in first-issue order as described
  in [Applied in a view transition](#applied-in-a-view-transition).
- **Awaited requests** get an id: `Http`, `StorageGet`, `SessionStorageGet`,
  `ClipboardWrite`, `Timer`, `Work` and
  the operations on a file the app holds (see [Files](#files)) deliver one
  result, preceded, when the site asks for it, by transfer progress reports
  that do not retire the id; `Interval` and `Popstate` are subscriptions that deliver any number
  of results until stopped.
- **HTTP options.** `http(HttpProps)` builds a typed ask carrying `Http` with a required URL and
  defaulted method (`GET`), headers and body (empty), timeout (`Unlimited`),
  cache (`Default`) and credentials (`SameOrigin`). Cache is `Default`,
  `NoStore`, `Reload`, `NoCache` or `ForceCache`; credentials is `SameOrigin`
  or `Include`. `File.fetch` offers both options; `File.upload` offers only
  credentials. Neither transport can honour `Omit`, and `OnlyIfCached`
  needs a mode the request does not carry, so neither is expressible.
- **Transfer progress.** A separate `ProgressReaction(ctx, a)` receives the
  issued-for value and `Transfer { direction, done, total }`. Direction is
  `Sending` or `Receiving`, counts are U64 and total is `Known(U64)` or
  `Unknown`. `State.on_progress` builds a local reducer; `react_progress`
  builds a pure decision over store cells. Attaching it with
  `reaction.with_progress(props, handler)` asks for progress on every `Http`,
  `Upload` and `Fetch` the site issues. `ProgressProps.every_ms` defaults to
  100, raised to at least 16. `Reaction.also` composes attached progress
  handlers atomically in operand order, using the smaller interval for the
  composed site; a subsequent `with_progress` replaces that attachment.
  There is no progress arm of `Result`, and
  `resource` and `gather` have no reaction on which to request it. Progress
  uses the ordinary report queue: one waiting value per id, replaced in
  place. The final result drains earlier progress before delivery;
  cancellation and timeout discard waiting progress. No report is delivered
  after the final result. A report for a live request that did not ask for
  one is a contract error at its issuing site.
- **`Work`** runs a job of a task from the program's worker catalogue (see
  [Workers](#workers)), in a Web Worker that instantiates the same compiled
  module. A catalogue entry is a namespaced, unversioned name and an
  effectful entry from input bytes and the handles of the job's files to
  the answer's bytes, registered with `with_workers`; the page's instance
  and every worker instance evaluate the same `main`, so both see the same
  catalogue, and the module is the compatibility unit. A worker instance
  never mounts: its engine calls are a job's (`work`, or `prepare` and `ask`
  for a preparation's task). The job's result is an ordinary result turn:
  `Work({ output, files })`, whose files are now the page's handles, or
  `WorkLost(fault)` when the worker's instance faulted or no worker could
  run it. The request carries the task's timeout, its disposal and cancel
  policies and, for a preparation's task, where the preparation's input
  lies in its own.

  Apps use the typed layer above it, `Worker`: a `Task(input, output,
  error)` is a name and a function over the app's own types, and the bytes
  on the wire are a `Wire` payload the compiler derives from those types, so
  an app writes no codec and a request can only name a task with matching
  types. Because the page and every worker are one module, the payload
  carries no type information or version. A type crosses if it has the
  derived codec hooks: numbers, `Bool`, `Str`, lists, records, tuples, tag
  unions, files (as handles) and nominal types that opt in; functions,
  `State` values and signals do not, which the compiler rejects.
  `Worker.resource` is a `resource` whose requests are jobs of one task: a
  layer holding the task's answer for an input, where a newer input stops
  the job of an older one.
- **`Self`** asks for a follow-up turn whose result is `Now`: how an effect
  site changes state in response to its value changing without writing during
  the turn that is evaluating.
- **Ports** reach a service the page's JavaScript supplies. `PortCommand` is
  a command (`SERVICE_CMD`); `PortCall` is awaited with one result and kept on
  disposal like `Http`; `PortSubscribe` is a scoped subscription. Each
  carries a port name and a message: JSON text in the `PortJson` encoding,
  the byte blocks its `{"$bytes":N}` markers name and the files its
  `{"$file":N}` markers name, which travel beside the text and are never
  encoded as text. A module keeps its ports in one annotated record and
  `Port.registrations` derives every field, including nested records. The
  program combines those catalogues with `with_ports` (at most 64, each name
  once, 1 to 128 bytes). Invalid catalogues fail where built, at compile time
  for top-level constants. Record fields derive in lexical order, but handlers
  and requests address ports by name. A complete module omitted from the
  composing catalogue can still be undeclared. A non-port field names its full
  field path in the diagnostic. The catalogue walk visits record fields and
  authored nesting, with no runtime registry or browser object retained.
  A request for an undeclared
  port, or for a port of another shape, is a `contract` error naming the port
  and the site, checked at the end of the turn like a worker task's name.
  The runtime refuses to mount a page whose `ports` option does not implement
  every declared port with a handler of its shape, or implements one that is
  not declared. Apps use the typed layer, `Port`, whose message types are
  derived like `Wire`'s.

### Workers

A **task** is a registered, named function whose jobs run in a worker
(`Worker.task`): `run! : input => Try(output, error)`. It is roc-gui's
`Action.task` adapted to a separate instance of the module: the body cannot
be a closure at the call site, because a closure cannot cross to a worker,
so it is a top-level value registered once, and the context it needs is its
input. Page code stays pure; a task is where a computation leaves the
page's thread, and the only place effects run.

**One kind of worker function.** A pure calculation, one that can fail, a
question over a prepared state and a job that reads and writes files differ
only in what a job's body does, and the platform does not need to know
that: a `run!` may be a plain
calculation (`run!: |text| Ok(count_words(text))`) or call the hosted
effects below, and the compiler accepts either, since a lambda literal may
fill an effectful field whatever its body. So there is one constructor, one
request kind (`Work`), one result (`Work({ output, files })`), one entry
for a job of a task in each host (`work`; a preparation adds `prepare`,
`ask` and `forget` for its state, below) and one job path in each spec
runner. (The result's `output` is the answer's raw bytes, the encoded `Ok`
value or `Err` error and a flag byte; it is not the task's `output` type
parameter, which `Task.result` decodes it into.) A job always answers a
`Try`: the task's own failures (input that does not parse, a file
the browser can no longer read, a builder over its bound) are values the
app chose, and the typed layer keeps them apart from the platform's:
`Worker.Error(error) : [Failed(error), Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkFault)]`.
A crash in a job is `Lost`, never `Failed`. `TooDeep`, `NanKeys` and
`TooManyFiles` are what the payload cannot carry, met by the app's data:
an input or an answer nested deeper than 128 levels of the app's own
containers, one holding a dictionary with more than one NaN key (NaN is
unequal to itself, so a `Dict` can hold several, but the payload writes
every NaN as one canonical NaN and so cannot tell them apart), or an
answer holding more than 16 files. Nothing is sent or answered, nothing is
admitted to the in-flight table for a refused input, and the worker and
its prepared state are kept. The 128 is measured, not derived: encoding and
decoding are recursive, and the bound is chosen with a measured margin over
the weakest configuration, a round trip through a Chrome dedicated worker
on a development build (the measurement is beside `max_nesting` in
`WireCodec.roc`). A browser contract test
(`tests/browser/deep-payload-browser.mjs`) holds the worst shapes' round
trip at exactly 128 in a dedicated worker on a development build, so a
compiler whose frames grow until the bound no longer fits fails it. The
encoder counts as it goes and does not descend past the bound, so encoding
itself cannot overflow. A complete lift waits on
the compiler: Roc cannot drop or compare a recursive value much deeper
than about 1,900 levels in a worker (roc-lang/roc#12917), and development
Wasm frames are about three times optimized ones (roc-lang/roc#12922).

A task that cannot fail names its error `Worker.Never`, a nominal type with
no values, and a `match` on its result needs no `Failed` arm. The empty
union `[]` would say the same, but the compiler derives no `Wire` codec for
it, so the platform supplies a type whose codec it writes by hand (encoding
is unreachable; decoding any bytes is refused). A task's error, like its
input and output, must be `Wire.Sendable`; a top-level task is annotated,
because an error left to inference does not resolve.

- **Same channel.** A `Work` request takes an id, counts against the
  in-flight cap, is answered once in a result turn, and is cancelled,
  superseded and counted as any awaited request is. `Worker.resource`,
  `watch_latest` and `resource` take a task, or a preparation's task, anywhere
  they take a request.
- **Handles cross by token.** A file in a job's input is not read before the
  job runs. The request names its handle and range (FX kind 8); the runtime
  resolves the handle to the browser's `File` when it applies the batch (when
  the call returns for a marked transition's early effect) and
  posts the whole file with the job, by reference; the worker's host mints
  a handle of its own for each (`handles_stage`), in the request's order, and
  the job's `File` values hold those local handles, with the names and
  ranges the payload gives them. On the way back the answer names the
  instance's tokens of the files it holds; the worker script posts their
  `Blob`s by reference, and the page's runtime mints fresh page handles for
  them through the result path port answers use (result tag 10, staged with
  `handles_stage` and delivered with `event_service`). Each instance holds its
  own reference to the browser object, so either side letting go cannot
  invalidate the other's.
- **Effects are synchronous and act on handles.** `File.read!` reads a range
  into the job's memory (`FileReaderSync`), one copy; `contents!` and
  `contents_utf8!` read the whole range. `Files.build!` opens a **builder**,
  `append!` copies bytes out of the job's memory into a part of it,
  `append_file!` adds a range of a file the job holds by reference, and
  `finish!` composes the parts into one immutable file (constant time) the
  answer may hold. A builder may start from a file (`start_from: From(f)`),
  which is how a job appends to an earlier job's output without copying
  it. Every effect is synchronous: a job may block inside one while the
  browser does the work (a read waits for the file), but it cannot await
  anything, since no timer, page event or asynchronous response can reach
  a running job without JSPI or cross-origin isolation, which the platform
  does not adopt. Nothing a job does can be observed until it answers. An
  effect that blocks for a response, such as the synchronous request in the
  Target below, fits this rule; there is none yet.
- **The engine reaches no hosted function; a job's files carry them.** The
  platform root hands the engine its job effects (`Core.JobEffects`, from
  `platform/Effects.roc`) when it starts a job, a preparation or a
  question, and every `File` and `Builder` made in that call carries them,
  so `file.read!` and `out.append!` are methods while the engine's modules
  import nothing hosted and build as a package of their own for the
  platform's fuzz targets (see [Testing Architecture](#testing-architecture)). A file on
  the page carries none: page code cannot call an effect, and one reached
  with a page's file is a contract error. Carried effects take no part in
  a file's equality, inspection or encoding. Opening a builder has no file
  to carry them, so it is the one effect an app reaches through a
  platform-only module, `Files.build!`; an app module that imports `Files`
  builds only on the platform.
- **A written file is an immutable value.** A builder exists only inside the
  call that opened it (a job, or a preparation's `prepare!`), holds its
  parts in the worker script, and cannot be sent anywhere (it is not
  `Wire.Sendable`, so naming one in an answer does not compile). When the
  call returns, the worker script closes every builder it opened, finished
  or not, and a later use is a `contract` error. A cancelled, timed-out,
  crashed or lost job therefore leaves nothing the page can see, "append
  across jobs" is atomic per job (the previous file is unchanged unless the
  new one is delivered), and a builder a prepared state kept cannot make
  one job's answer depend on what an earlier job wrote. A finished file is
  a value and may be kept anywhere, a prepared state included.
- **Disposal and cancellation are the task's choice.** Every task carries
  `on_dispose : [Stop, Keep] ?? Stop` and `on_cancel : [Stop, Finish] ??
  Stop`. `Stop` on disposal is a timer's rule: a computation nobody will read
  is only cost. `Keep` reparents the request as `Http` does, for a job whose
  external effect (a file the user asked for) must not be lost when a panel
  closes; its answer reaches the nearest surviving ancestor. On `CANCEL`
  (disposal with `Stop`, or a `watch_latest` or `resource` site moving on) the
  engine forgets the id as always; `Stop` ends the worker running the job,
  while `Finish` lets the job complete and the runtime drops its answer, so
  the worker, and any prepared state it holds, is kept. A timeout always
  ends the worker, a finishing job's included: a cancelled job that has not
  completed by its timeout, or ten minutes after it was performed when it
  has none, has its worker ended as a timed-out job's is, so no job holds a
  worker for good.
- **Where effects can run.** The hosted effects are imports of the one
  module, linked only when an app's tasks reach them, so a module without
  them imports nothing. The worker script supplies real ones; the page's
  instance and the inline instance get stubs that throw. The host never
  calls one outside a job: each hosted function first checks the flag the
  host sets for the length of `work()`, `prepare()` and `ask()`, and
  otherwise poisons the instance with `contract: <effect> is a worker effect
  and ran outside a job`; a job's entry on a mounted instance is a contract
  fault too. Page code cannot call an effect at all (the compiler rejects
  it). With `workers: "inline"` a job runs on the page's thread in a second
  instance and answers as in a worker when it reaches no hosted effect;
  one that reaches one (`FileReaderSync` exists only in a worker) unwinds
  that instance's call through the stub, is answered
  `WorkLost(Unavailable)`, and the inline instance is replaced for the next
  job, as a faulted worker is. The page's instance is never touched.
- **Bounds.** A job may append at most `maxOutputBytes` (a mount option,
  256 MiB by default) to its builders, counting bytes copied out of its
  memory, not files appended by reference: a builder's parts are in-memory
  `Blob`s, which the browser does not page to disk, and a larger in-memory
  `Blob` was measured unreadable. Beyond it `append!` answers `TooLarge` and
  the job decides. An answer holds at most 16 files, which the worker's
  engine checks: a larger answer is answered `TooManyFiles`, none of its
  files reach the page, and the worker is kept; when the page has no free
  slots for an answer's files nothing is minted and the job receives
  `WorkLost(ResourceLimit)`. A job holds at most 64 handles (files and
  builders) at once, else it is a `resource_limit` fault of its worker.
- **The native runner** runs a job in a child process and serves the same
  hosted functions from the spec's files: each file the job was sent holds
  its bytes, a builder collects copies, finishing moves them behind a fresh
  handle, the builders a call opened are closed when it returns, and the
  answer's files come back with their bytes, which the runner then holds
  under the page handles it mints. A spec therefore gives the same answers
  natively and in Chrome.

**Target:** synchronous HTTP in a task (a `Blob` response from a synchronous
`XMLHttpRequest`, measured to work in a worker), an origin-private file
kind with one writer at a time, builders backed by an origin-private file
for output beyond the in-memory bound, and progress reports. Each changes
this section when it lands.

### Prepared state

Some tasks share an expensive first step: three views of a document each
parse it, a search and a facet count each index the same records. A
**preparation** is a step `prepare! : init => Try(state, error)` and any
number of tasks over its state, `run! : state, input => Try(output,
error)`, registered together (`Worker.preparation`, `Preparation.task`,
`Preparation.registration` listing each task's `registration()`). A
preparation's tasks are tasks: the same request kind, policies and result;
to the engine a job of one is a `Work` request whose input begins with the
preparation's. The words: the *preparation* is the registered step and its
tasks; the *prepared state* is the value `prepare!` returns, which a worker
instance may keep between jobs (`Core.Kept` boxes it with the closure that
runs its tasks, and the host holds that box); the monitor names the
preparation whose state an instance keeps in its `held` field.

**Keeping the state is never observable in an answer.** A job's answer is
exactly what preparing afresh and running the task would give. A worker
instance that prepared a state may keep it and run later jobs over the same
input from it, so they cost the task rather than the preparation, but
whether it does is an optimisation the runtime may or may not achieve. It
shows in time and in the monitor, never in a result, and the native spec
runner simply prepares afresh for every job. That holds because a
preparation's answer must be a function of its input: `prepare!` may read
the files its input holds (an immutable handle reads the same bytes every
time) and build files private to it, and nothing else; the hosted effects
are all of that kind.

- **Failure is a value.** `prepare!` answers a `Try`, and its error is the
  error its tasks share, so a preparation that cannot be made (a file the
  browser can no longer read) answers each of its tasks' jobs
  `Failed(error)`, which the app matches like any task's failure, rather
  than a crash the app could only see as `Lost`. Sharing one error type is
  what lets one answer path carry it: the kept closure encodes the
  preparation's failure as the job's answer without knowing which task
  asked.
- **Identity.** A kept state answers a job only for the same preparation and
  the same input: the preparation's name, the exact bytes of its encoded
  input, and the handle token and range of each file the input names.
  Nothing is hashed; the runtime compares the bytes, so its cost is the
  input's size per job, and a large input belongs in a `File`, whose
  identity is its handle and range. Tokens are generation-tagged and never
  alias. A comparison that is conservative only costs a preparation.
- **Holding.** The registration erases the typed state into a closure
  (`Core.Kept`) that runs the preparation's tasks by name. A worker's host
  holds at most one `Box(Kept)`, exactly as a page's host holds `Box(App)`:
  `prepare` builds it, `ask` moves it into one call and back out with the
  answer, and `forget` hands it to Roc to drop. The state never crosses to
  the page, so it need not be `Wire.Sendable`. The files it holds are
  handles of the worker's instance, which stay live with it.
- **Placement** is the runtime's and decides nothing about answers. A job
  runs on the worker holding its key, waiting behind it while it is busy;
  otherwise it prepares on an idle worker holding nothing, a new worker
  while the pool has room, or the least recently used idle holder, whose
  state it replaces.
- **Read-only.** A task cannot change the state: a state-threading task
  would make an answer depend on which jobs ran before it on that worker,
  and a lost worker would need a replay log to recover it. A builder the
  state kept is closed with the call that opened it (see [Workers](#workers)).
- **Release.** No kept state outlives its file: when the page releases a
  handle, every state keyed on it is let go (at once on an idle worker,
  after its job on a busy one). A worker letting go of its state takes no
  job until that `forget` has answered, for at most 10 s (see
  [Bounds](#bounds)); a `forget` that faults or does not answer in time
  discards the worker with no job lost. A worker whose linear
  memory has grown past the `maxWorkerBytes` mount option is retired after
  its job, its state with it, since linear memory never shrinks.
- **Cancellation.** `on_cancel: Finish` is what keeps a state across a
  superseded job: the job completes, its answer is dropped, and the worker
  keeps the state for the next job. At most one such job per worker, so the
  pool bounds them, and each in time: a finishing job keeps its timeout,
  and one with none is ended ten minutes after it was performed (the
  longest timeout a request may carry). A timeout always stops the
  worker, and a job's timeout includes its preparation.
- **Faults.** A crash in a preparation or a task poisons that worker only:
  the job is `WorkLost` with the fault class, the state is gone, and the
  next job prepares again elsewhere. Jobs waiting for a lost holder are
  placed again, so none waits forever.

### Ids, results and staleness

- Awaited ids are instance-wide, issued in order from 1, and a refused
  request takes the next one too. A posted request that waits for a slot has a
  *ticket* and takes its id when it is sent, so ids go up in the order of
  sending. Its site knows it by the ticket until its answer. `Self` follow-up
  ids and tickets are a separate internal space. A follow-up's id never
  appears on the wire, and a ticket does as its number in that space, from 1.
  None is reused; what
  happens when they run out is in [Boundedness](#boundedness).
- A result enters by its request's id and becomes one turn, as a DOM event
  does, firing down the owning site's path, where the reaction runs with the issued-for value, followed by
  the Changed pass.
- A result whose id is not in flight — never issued, already delivered,
  cancelled, or purged — is dropped before any state is touched and counted
  `stale`. The owning site also checks that it holds the id, so a successor
  site at the same path never receives its predecessor's results.
- Results are typed: `Http({ status, headers, body })`, `Network(message)`,
  `Timeout`, `Value`, `Missing`, `Fired(I64)`, `Location`, `Online(Bool)`,
  `Visible(Bool)`, `Now`, `Refused`, `Work({ output, files })`,
  `WorkLost(fault)`, `Fetched({ status, headers, body })`,
  `FileBytes(bytes)`, `FileText(text)`, `Digest(bytes)`, `FileUrl(url)`,
  `FileFailed(reason)`, `Copied`, `ClipboardFailed(NotAllowed | Unavailable)`,
  `StorageFailed({ store, key, reason })`, `PortAnswer(message)` and `PortFailed(Threw(text) |
  TooLarge | Closed)`. A subscription ends at its first `Threw` or `Closed`,
  which retires its id: the id leaves the in-flight table as a cancelled
  one does and a later message for it is stale, but the engine emits no
  `CANCEL`, since the page's JavaScript already ended it, and the message
  is delivered to the reaction and counted `delivered`, not `cancelled`
  (see [Counters](#counters)). `TooLarge` reports one message and the
  subscription goes on. `WorkRefused(TooDeep | NanKeys)` and
  `PortRefused(TooDeep)` are engine-local and never on the wire: a request
  whose payload the engine will not write is refused without being admitted
  (it takes an id but no slot, and its result arrives as a follow-up, as
  the in-flight bound's `Refused` does).
  Application failures are values; contract violations are diagnostics,
  never fabricated results. A worker’s diagnostic text and a job’s `dbg` text go to the page’s
  console, never into its result.
- `http` and file upload deliver the full response at every status as
  `Try(Response, HttpFailure)`. `http_body` explicitly selects a 2xx text body
  and classifies other statuses as `HttpError.Status(code)`. File fetch
  likewise delivers status, headers and a file body at every status; selecting
  a 2xx body is an application's mapping, never an implicit transport policy.

### Bounds

What an app means is decided in Roc and carried on its requests: a job's
timeout, a call's timeout, how much a read of a file accepts. What a
deployment allows is a mount option, named `max…Bytes` or `maxWorkers`
(`maxWorkers`, `maxWorkerBytes`, `maxFileBytes`, `maxOutputBytes`,
`maxPortBytes`), which caps what any request asks for.

- **In-flight cap.** The in-flight table holds at most 32 subscriptions and 32
  other awaited requests by default (one setting per program, for both). The
  two are counted apart because a subscription can go on for good, and would
  keep its slot from every other request. A request that is answered in parts,
  such as one for the digests of many files, ends by itself. So it counts with the
  others until its last part. A request beyond its cap is not
  issued: it is refused, counted, and its owner receives a typed `Refused`
  result in a follow-up turn. Only a request that `on_post` or `on_post_by`
  sends waits instead (below). The first subscription that is refused at the
  cap also sends a sentence with its site to the host's log (`NOTICE`).
- **Posts that wait.** A post stands for something that the user did once, and
  nothing asks for it again, so it is never refused for a full table. The plan
  runs at the end of the turn of the post, and each of its requests without a slot joins
  one queue for the instance, in the order they were issued. At the end of each
  turn, after what the turn cancelled has left the table, the queue is served
  once: requests are sent from its front while a slot is free, and the host is
  then given each new one that still waits (`SERVICE_WAIT`). It holds them
  until they are sent (`SERVICE_SEND`) or dropped (`SERVICE_DROP`), so each
  request is encoded once. The engine keeps only the handles that it names, because
  a host lets go of a file when the instance does, and lets go of them in the
  turn that sends it. A slot is owed to those that wait: any other request is
  admitted only while there is a slot for it and for each of them. A request
  that waits holds its exclusive key, so a second one is answered `Busy`. A
  subscription never waits. The queue is a dictionary by ticket whose entries
  name the ones beside them, so joining it, being sent and being dropped are
  each an expected O(1), and a turn that frees one slot touches one entry. At
  most 65,536 may wait, far above what a person can cause: one more is a
  `resource_limit` error naming the site, because only a loop posts so many.
- **Follow-up depth.** What is bounded is a chain of follow-ups, not their
  number. A follow-up queued by an external turn (a DOM event, an effect
  result, the mount) has depth 1; one queued by a follow-up of depth d has
  depth d + 1. A chain deeper than 64 is a `contract` error (an effect
  feedback loop, such as a refusal retried while the table is still full)
  that poisons the instance, naming the depth and the site. One turn may
  fan out into any number of independent follow-ups, such as a refusal for
  each of a hundred rows that fetch at mount: they are all depth 1.
- **Follow-up breadth.** A loop in which each follow-up queues two or more
  would grow exponentially before it reached depth 64, so one host call runs
  at most 64 follow-up turns of depth 2 or more per in-flight slot, and at
  least 4096 (`max_inflight` slots, though subscriptions have as many again:
  only refusals and `Self` queue follow-ups); one more is a `resource_limit` error naming the site. The
  follow-ups of depth 1 are not counted. The external turn queued them
  itself, one for each request it issued past the in-flight bound and one
  for each `Self`, and nothing adds to them once that turn has returned, so
  their number is bounded by what the one turn issued. It follows the app's
  data: a turn that mounts five thousand rows that each fetch is refused
  about five thousand times. A count that follows the rows drawn is no
  loop, and a poison there is what
  [How failure is controlled](#how-failure-is-controlled) rules out. What
  reaches the bound is a loop that multiplies, or a follow-up whose own turn
  fans out past it.
- **HTTP timeout.** Each request carries `timeout_ms` (0 = none), capped at
  600 s. A timeout delivers `Timeout`; the runtime arms at most one timeout
  timer per admitted request, plus at most one sampling timer for a request
  that reports progress. Both are cleared on completion, failure, timeout
  or cancel. Sampling uses an internal monotonic clock, never another read
  of the app's wall-clock environment. Large U32 intervals are scheduled
  without the browser's signed-32-bit timer clamp shortening them.
- **Work timeout.** Each job carries `timeout_ms` (0 = none), capped at
  600 s like an HTTP timeout. Its expiry stops the job by terminating its
  worker and delivers `Timeout`. A cancelled job that finishes (`on_cancel:
  Finish`) keeps its timeout, and one with none is bounded by the cap, so
  a cancelled job holds its worker for at most 600 s after it was
  performed.
- **Worker pool.** The runtime runs at most `maxWorkers` workers (a mount
  option; by default the browser's core count, at most 8), one job each at a
  time, reusing idle workers. Jobs beyond the pool wait in a FIFO queue, which
  the in-flight cap bounds. Stopping a job — cancel (unless its task says
  `Finish`) or timeout — is terminating its worker, which is replaced when the
  next job needs one; there are no cooperative checkpoints. A worker whose
  linear memory has grown past `maxWorkerBytes` (a mount option, default 128
  MiB) is retired after its job. A worker letting go of its prepared state
  takes no job until its `forget` answers; a forget is the platform's work,
  not an app's, so its bound is the platform's: one not answered within 10
  s is discarded as a lost worker (`executor`), with no job lost, and the
  jobs waiting for it are placed again. Discarding it loses only a spawn,
  since the state was being dropped, and it keeps a worker that died
  without a word from holding the pool.
- **Prepared states.** At most one per worker, so at most `maxWorkers`;
  each is bounded with its worker by `maxWorkerBytes`.
- **Job output.** A job appends at most `maxOutputBytes` (a mount option,
  default 256 MiB) to its builders, answers with at most 16 files, and
  holds at most 64 handles at once (see [Workers](#workers)).
- **Catalogue.** At most 64 names (a preparation's and each of its tasks'
  count), each once. A duplicate or a 65th is a `contract` error when the
  catalogue is built, naming the task; issuing work for a name the
  catalogue does not hold is a `contract` error naming the task and the
  issuing site.
- **Port messages.** A port's answer or message is at most `maxPortBytes`
  (a mount option, default 4 MiB, at most 64 MiB) of JSON text and bytes
  together, else `PortFailed(TooLarge)`; one that carries more files than
  the page has free handles for is `PortFailed(TooLarge)` too, and none of
  its files is kept. Each subscription declares how its
  undelivered messages wait: `Latest` follows the
  [report rules](engine/design.md#reports-and-occurrences), keeping one replaceable entry;
  `Every(n)` keeps up to n ≤ 1024 in order and refuses `emit` beyond them (it
  returns false and takes nothing). The runtime keeps at most one `Every`
  message per subscription in its ingress queue, so that traffic adds at most the
  in-flight cap to it. A call's `timeout_ms` is capped at 600 s like HTTP's.

### Disposal and reparenting

An admitted effect belongs to the intent that started it, not to the scope that
rendered the control. One that waits for a slot does so just as one in flight:
where a request in flight is cancelled below, one that waits is dropped, and
where one in flight reparents, one that waits does, goes on waiting and is
answered there.

- **Subscriptions (port subscriptions included), intervals, timers,
  operations on files on the page (reading one into the page, a digest, an
  object URL) and jobs of tasks that say `on_dispose: Stop` (the default)
  are scoped.** Disposing
  their site emits `CANCEL`, counts them `cancelled` and forgets them; a
  result that arrives later is stale. A job is scoped by default because
  computing an answer nobody will read is only cost. A task decides for
  itself, because its job may have an effect worth keeping: one that says
  `on_dispose: Keep` is kept and reparents like `Http`.
- **Admitted requests (`Http`, `Upload`, `Fetch`, `StorageGet`,
  `SessionStorageGet`, `ClipboardWrite`, port calls,
  jobs of tasks that say `Keep`) reparent** to the nearest surviving
  ancestor site — the `when`, `switch` or `remount_on` that replaced its
  body, or the `each` or view site that removed the row. When the result
  arrives, the reaction runs in that ancestor's current environment. Its
  progress handler runs there too, under the same rules for writes.
  Disposed layers are snapshots there: a write to a retired state is skipped
  and counted (`skipped`), writes to surviving states commit, and the write
  set names only surviving layers. The scope that held the state is gone, so
  there is nothing to write. A spec asserts `effects_skipped`. A decision's
  writes to store cells always commit, since the store outlives every scope,
  except for the orphan of a table view's row whose key has left the table,
  whose reaction does not run (see [Tables and views](engine/design.md#tables-and-views)).
- A reparented orphan retains a snapshot of its retired layers until its
  result arrives; the in-flight cap bounds that retention.
- Only tearing down the instance invalidates delivery.
- A superseded call, or one whose timeout expired, aborts its handler's
  `AbortSignal`; disposal does not, since the call is kept.

Equal requests are distinct occurrences once issued. Abandoning an in-flight
request is application state expressed in what its reaction reads, unless the
site's explicit policy is supersession.

### Supersession and asynchronous layers

The engine never cancels a request because a newer one exists: `watch`,
`watch_changes` and `on_post` keep everything they issued, and which answer wins is the
reaction's decision. Superseding is a policy a site declares, not an
inference:

- **`watch_latest(v, plan, react)`** issues like `watch`, but owns only the requests
  of its current value. Before it issues for a new value it gives up
  everything it still owns from earlier values: every awaited request still in
  flight, of any kind (an admitted `Http` request included), gets `CANCEL`,
  leaves the in-flight table and counts `cancelled`; a follow-up or refusal
  still queued for it is dropped and counts `stale`. A late answer for a
  cancelled id is then stale like any other. A `plan` that returns `[]` makes a
  change a pure cancel. Disposal keeps the per-kind rules above: supersession
  is about a value being replaced, disposal about an owner going away. So
  the site owns only its current value's requests for one lifetime of the
  site. A kept request (`Http`, a port call, a job of a task that says
  `on_dispose: Keep`) of a disposed `watch_latest` is an orphan of the
  nearest surviving ancestor, and its answer runs the reaction there even
  after a `watch_latest` mounted again in its place has issued for a newer
  value: the new site is a new scope, which neither owns nor cancels it.
- **`keep_current(v, plan, react)`** issues at mount and each unequal value,
  keeping every request while delivering readers and reactions only for the
  latest issuing step. Every request of that step is eligible. An empty or
  commands-only plan also replaces the eligible step; an equal value does not.
  Older results and progress still count as delivered to their site, but run
  neither their retained typed reader nor their reaction. Subscriptions and
  requests that are answered in parts are a contract error before admission, even
  at an in-flight bound of zero; use `watch_latest` for them. A one-shot `Timer(0)` is legal.
  On disposal, eligibility freezes for each admitted request. An eligible
  orphan also requires its declared signal, read from the surviving ancestor's
  passed environment, to equal its issued-for value. The check captures no
  environment or store; retired local reads use the existing snapshot and
  writes to retired state remain skipped. A remount is a new scope, not a
  generation shared with the orphan. This is intended: after a dispose and
  a remount, an eligible orphan and the remounted site can both answer, the
  orphan's reaction at the ancestor while the ancestor's signal still equals
  the value it was issued for, and the new site's for the requests it
  issued at its own mount. Neither withholds the other's; a reaction that
  must apply one answer only decides that from what it reads. Existing
  cancellation, refusal, retirement and reparenting rules remain in force.
  The site's index contains only outstanding ids from its current step,
  including queued follow-ups and refusals. Final delivery removes an id;
  progress retains it. Lookup is expected O(1). The pinned Dict retains bucket
  capacity after removal, so physical storage follows the current step's
  high-water capacity until replacement or disposal. Existing owned-request
  lookup and removal remain linear in the site's owned requests. An eligible
  orphan performs one declared-question read and equality check per result or
  progress report; live delivery needs no guard read. Like reaction readings,
  this result-time read is outside the propagation sampling counter.
- **`resource(input, { init, pending, plan, resolve }, body)`** is a layer whose
  value follows the answers to requests issued for its input. At mount the
  layer is `pending(init, a)` and `plan(a)` is issued. When the input changes to
  an unequal value, the site supersedes exactly as `watch_latest` does, sets the
  layer to `pending(s, a)` and issues `plan(a)`, all in the Changed pass before
  anything below reads the layer, so the turn that changes the input already
  renders the start of the new request. A result for a request the site owns
  sets the layer to `resolve(s, a, res)` with the value `a` it was issued for.
  The layer prunes like `derive`, which means the site holds the previous
  value while `pending` and `resolve` run; they receive it shared, so a large layer
  should be rebuilt rather than updated in place. An answer that changes
  the layer refreshes the site's own subtree at once, at any depth, and
  reports no write upward: it writes nothing else, so no pass above has
  anything to settle first, and only the site's subtree can read the layer
  (see [One turn](#one-turn)). An answer that folds to an equal value
  refreshes nothing. The site is a scope: disposing it disposes its body and applies
  the per-kind rules to its requests, and an admitted answer reparented to a
  surviving ancestor writes the retired layer, a snapshot, so the write is
  skipped and counted. Each request a site owns records its position in the
  list `plan(a)` returned, and `resolve` is told it (`resource_at`, the
  engine's form; `resource` ignores it), so a layer built from several
  answers knows which request each answers without comparing results.
- **`gather(asker, inputs, body)`** is a `resource` over a list that asks one
  request per input and holds a `Gathered` layer: each input's job
  (`Working`, `Answered(output)`, `Failed(error)`), settled at its position
  as its result arrives in any order, and `all`, a `Remote` of the outputs in
  input order once no job works, or the first failure in input order. A new
  list marks every job working and `all` pending, keeping its answer, and
  supersedes the old question's requests as `resource` does. `working` counts
  the jobs that have yet to answer. An answer writes its own job in place, and
  only the last one looks at the others, so a question costs in proportion to
  its jobs. It adds no site
  kind and no rule: each job takes an in-flight slot, a refusal is that
  job's failure, and disposal is `resource`'s. `Worker.gather` is this for a
  task's jobs; it neither windows nor retries, so a question is split into
  no more parts than the in-flight bound, and the pool queues the jobs
  beyond `maxWorkers`.

`Remote(output, error)`, the layer `follow` and `gather` hold, is a
transparent nominal type, so its fields, record literals and inspection are
those of the record, and it has `answered()`, the latest answer as a `Try`
(kept while a newer request is pending, `NoAnswer` before the first answer
and after a failure).

A request kind added to the channel needs no rule of its own here: superseding
cancels whatever is in flight, and disposal treats the kind as scoped or kept
according to whether it has an external effect worth preserving.

### Counters

The engine counts `issued`, `delivered`, `stale`, `refused`, `cancelled`
(stopped by disposal or supersession), `reparented`, `skipped`, `waited`
(posted requests that found no slot) and `dropped` (those given up before they
were sent), and exposes the live ids and the number that waits now. They are
part of the work record (Appendix B, indices 32–39 and 59–61),
so both spec runners read them: specs assert the cumulative ones as the
`effects_*` metrics; the two gauges are not metrics, and specs assert what is
outstanding with `expect-pending-effects` and `expect-interval` instead. The
effect-channel fuzz model asserts all of them exactly after every step.
`effects_progress` separately counts delivered transfer reports (index 47),
including those a `keep_current` site withholds from an older step, and
excluding replaced reports; they do not increment `effects_delivered`.

The counters keep one law, true after every host call, when the follow-up
queue is empty:

- **Every request id is issued or refused.** A request either takes a slot
  in the in-flight table, with one `SERVICE_FX` or `SERVICE_SEND`, and counts `issued`, or is refused
  without being admitted and counts `refused`: at the in-flight cap, and
  the engine-local refusals (`WorkRefused`, `PortRefused`, a crypto request
  the engine rejects before any work). A refused request takes an id but no
  slot, sends nothing and has its result queued as a follow-up. So the id
  the next request takes is `issued + refused + 1`. A `Self` follow-up
  takes an id of the follow-up space and counts in neither, and so does a
  ticket.
- **Every request that waited still waits, was dropped or was sent.** `waited =
  waiting + dropped + sent after waiting`, where the last has no counter of its
  own. One that is dropped was never sent, so it has no `CANCEL` and isn't
  `cancelled`.
- **Every issued request is live, cancelled or retired.** `issued = live +
  cancelled + retired`, where `live` is the gauge and *retired* is the
  number of results that took an id out of the table: the final result of
  a one-shot request, and the `Closed` or `Threw` that ends a port
  subscription. A subscription its JavaScript ended leaves the table with
  no `CANCEL` and is not counted `cancelled`; only disposal and
  supersession cancel. Tearing down the instance counts nothing.
- **Everything that arrives at a site is counted once.** A result, a
  subscription message, a transfer report and a follow-up turn (a refusal
  or a `Self`) count `delivered` when they reach a site that holds their id
  (an orphan's adoptive ancestor included, and a result a `keep_current`
  site or a view row's orphan does not run), `effects_progress` for a
  delivered transfer report, and otherwise `stale`. `stale` is therefore
  late results (an id never issued, already retired, cancelled or purged),
  results and reports that reach a site that does not hold their id, and
  follow-ups dropped by supersession or disposal before their turn. It
  also counts each focus or scroll command whose reference names no live
  element when the turn ends, which has no id. Each refusal is thus counted
  once in `delivered` or `stale`, and so is each retirement.
- **`reparented` counts adoptions, not requests.** Each time a surviving
  site takes an orphan over it counts one; an orphan whose adoptive
  ancestor is disposed in turn is adopted again and counted again, and it
  stays in the table, and in `live`, until its result. `skipped` counts
  writes an orphan's reaction made to retired state, and the runs of a
  view row's orphan whose key has left the table.

Since a message a subscription goes on after is not retired and a `Self`
follow-up is never issued, `delivered + stale ≥ refused + (issued − live −
cancelled)` is the law in the counters alone; the effect-channel fuzz model,
which knows each arrival, holds every counter exactly. The law is checked
as a stated rule beside that equality, after every call, by the
effect-channel target's nested-scope model and by `fuzz/fx-core`.

Which of these a request's life decides without a site is one state
machine, `FxCore`: the id a request takes, whether the cap admits it, makes it
wait or refuses it, which of those that wait is sent next, which path a result is routed to and whether it retires its
id, what giving up an id found (a request in flight, now cancelled, or a
queued follow-up, now dropped), an adoption, and which follow-up the drain
runs next at what depth, or that a bound stops it. Each decision is
returned once, so no caller recomputes it. A property test in that module holds
the laws of `waited` and of the next id for every short order of posting,
answering, giving up and ending a turn. The typed parts stay with the
sites in `Core`: the issued-for values and readers, the orphans and their
lowering through retired layers, whether a kind is kept or scoped, the
`SERVICE_FX` and `CANCEL` bytes, and the crash text of a bound.

### Observation

How work performs is observed from outside the engine and never decided
there. The runtime's monitor (`runtime.monitor`) watches work jobs, worker
instances and turns. The pool and the runtime report each transition to it
after they have acted, so observing changes no scheduling, result or
ordering, and an observer that misbehaves is dropped rather than obeyed. It
offers a snapshot of plain data, synchronous lifecycle events with ordering
guarantees, and optional User Timing entries that the browser's own tools
display. Every time it reports is on the page's clock: a worker's stamps
are converted through that worker's time origin, and spans across threads
carry the browser's timer coarsening, reported as measured rather than
corrected. By default it holds sizes, names and times, never payload bytes.
Its cost is a few clock reads per job, and none for a turn nobody asked to
see. The engine's own account stays the work record: the monitor reads it
and adds nothing to it. The engine's probe ([The probe](#the-probe)) is
observation in the same sense, for harnesses only: the engine writes its
facts after it has acted and never reads one back, so a harness that
records a session sees the same commands, counters and results as one that
does not.

### `dbg`

Page code is pure and a task’s effects are a closed vocabulary, so `dbg` is
how either says something that is not a command or an answer. The host
keeps the inspected text of one call, bounded, and the runtime prints it
after the call. A job’s text travels with its answer or fault. A trap
retains it; ending a worker loses it. The compiler supplies the value alone,
without a source location. Nothing reads it back, and printing cannot fail
a turn. A deployment chooses `dbg: "off"`, which prevents text from reaching
the console or a fault but does not remove formatting cost. The first `dbg`
then explains in one value-free line that output is off. Production builds
should contain none; the compiler warns of each in an optimized build.

### The environment at boot

Boot bytes and program declarations use tagged, length-bounded sections in
one tag space (Appendix B). Each table row states its declaration body,
boot body, source and default. Every section applicable to that direction
is required once, in ascending tag order; tags do not provide compatibility
or permission to skip unknown data. Empty boot bytes mean all defaults,
including location `/`. Declarations must contain their sections even when
their lists are empty.

A value an app reads at boot is declared through the defaulted
`ProgramProps`; a catalogue of request kinds is a `with_…` method. `Boot`
is a defaulted nominal record, built and read as ordinary record data, so
a later field breaks neither a program nor a pure test that builds one.

The mount's `environment` option supplies read-only fact readers, each
optional: `online()`, `visible()`, `matchMedia(query)`, `now()`, `seed()`,
`languages()`, `timeZone(days)` and `primaryModifier()`; four are described under
[Time, entropy and locale](#time-entropy-and-locale), and the last, which
answers `"Control"` or `"Meta"` once at mount, under
[Keyboard input](#keyboard-input). `online()` and
`visible()` are called at boot and on their browser events for live
subscriptions. `matchMedia(query)` is called at boot for each
declared query and when its subscription is created; that subscription
retains the returned object and reads its `matches` when `change` arrives.
The object must supply Boolean `matches` and `addEventListener` and
`removeEventListener` methods. Defaults read the browser through the
runtime's existing window and document options.
Report scheduling also reads `visible()` to choose a frame or the hidden
page's microtask drain.
Services remain separate: `storage`, `fetch` and `ports` perform requests
and writes. The URL comes from the document's location, which navigation
commands write, and deployment limits remain `max…` options.

Unknown environment keys and non-functions refuse mount. A reader that
throws or returns the wrong type refuses mount when boot is being read;
after boot it is an `executor` fault. The runtime never keeps a stale
fact or skips the event to conceal that failure.

The spec parser resolves one `Environment` with stated defaults and owns
cross-form checks; both runners mount from it, and emitted spec JSON
includes it. A cross-document mount carries the current environment
through `next_document`, incrementing the document seed with an explicit
diagnostic at U128 exhaustion. Replay installs readers
over that value in each new document and seeds storage without an
app-visible marker. A step that sets an unchanged fact dispatches nothing.
Nondeterministic facts reach either runner only from the spec or their fixed
defaults, never a real clock or entropy source.

A value steps can change is set up with `initial-<name>` and changed by
`set-<name>`; a value fixed for the document uses `(<name> …)`.
Storage predates this naming rule: `local-storage` seeds it and the app's
writes change it. File fixtures and deployment limits are not environment
facts.

### Time, entropy and locale

The boot data includes `now_ms : I64` (milliseconds since the Unix epoch),
`seed : U128`, ordered `languages : List(Str)` and a `Zone` offset table.
Their defaults are 0, 0, `["en-US"]` and `utc`. They are inputs fixed for the
instance; the engine never reads a clock or makes entropy. A mount and the
same inputs therefore still produce the same command bytes.

The environment readers supply these facts: `now()` defaults to `Date.now()`,
`seed()` to sixteen bytes from `crypto.getRandomValues`, `languages()` to the
browser's preferred languages, and `timeZone(days)` to the probe below.
Signed times accept a safe-integer JavaScript Number or an I64 BigInt,
without rounding. The seed reader returns `Uint8Array(16)` in little-endian
order. There is no entropy fallback: an unavailable or failing source
refuses mount. The default language reader keeps the first sixteen tags
that fit the 64-byte limit and supplies `["en-US"]` when none remain;
injected readers must already meet the bounds.

`Fired(at_ms)` carries the same reader's time when a timer or interval
callback runs. Counting ticks would drift when the browser delays them.
`Self` still answers the unrelated, bare `Now`: it reads no clock. There is
no additional clock request and no timestamp on every turn.

A displayed clock is a cell initialized from `boot.now_ms`, then written by
an `Interval` reaction. It is as old as its last sample. A decision that
stamps an action instead posts to an outbox whose sender issues `Timer(0)`;
its reaction writes the supplied `Fired(t)` time. That sample is a task after
the action and can be delayed further by background throttling or suspension.
A post waits for an in-flight slot when none is free, and a timer that a
`watch` asks for is refused. Decisions remain pure functions of supplied data.
The wall clock may move backwards; apps handle that rather than assuming a
monotonic clock.

A zone is an opaque table `{ name, from_ms, until_ms, offsets }`. Each offset
gives `{ from_ms, minutes }`, minutes east of UTC. Its span is inclusive; one
to 128 entries are strictly ascending, the first starts at the span's
beginning, and every entry lies within it. Only boot, which checks the table
it reads, and `utc` make a zone, so no app can hand the engine a malformed
one. `zone.name()` reads its name and `zone.offset_at(time)` returns
`OutsideZone` outside the span, by binary search over at most 128 entries,
with no check per call. It never guesses from the nearest offset beyond the
stated span. `utc` has one zero offset over the whole I64 range. A zone name has at most 64 UTF-8 bytes; an unknown browser
name is the empty string.

The program declares `zone_days : U16` (366 by default, at most 7305) on each
side of mount. This is app meaning, carried in its declarations, not a
mount limit. The default probe uses the captured mount time, samples
`-new Date(t).getTimezoneOffset()` daily in both directions, and bisects each
detected change to a millisecond. It reads the browser service and encodes
facts; it decides no reactive meaning. If more offsets than fit are found,
both ends are shortened until the table fits, still containing mount time.
The returned bounds state exactly what was probed. A requested span outside
the browser's Date range refuses mount; injected I64 time and a valid
injected zone may still cover that time.

The probe's work is bounded: at most 14,611 daily samples and at most 27
bisection reads per detected change before the offset cap is reached.
The environment contract tests run the default and maximum declared spans
under UTC and Australia/Sydney and record reads and elapsed time; a dense
synthetic zone checks truncation and its bounds. Probe work belongs to the
mount's startup cost, never to an update path.

Languages and the zone stay as mounted until reload. There is no subscription
to a language or zone change. A worker never mounts or gets these services;
a job that needs time or randomness takes them as input so its answer remains
a function of that input.

Formatting is pure app Roc. The platform ships no calendar or PRNG; the time
sample shows civil dates and a SplitMix64 stream seeded from both halves of
the boot seed. Browser CLDR formatting can be requested through a port, never
synchronously from a hole. Field Notes uses a 30-second clock for relative
ages and `Timer(0)` for capture times, including refusal and backwards time.
Reading List sends its database a whole book with an id and time minted in Roc.

Both spec runners use the parser's manual clock, initially 0. `set-time` and
`advance-time` deliver nothing; `run-effect` and `tick-interval` stamp their
`Fired` with the current clock without moving it. Cross-document navigation
keeps that clock and mounts document k with seed N + k, checked for overflow.
The spec's zone is true for all time and its languages are fixed. JSON carries
I64/U128 values as decimal strings. Only the app's readers are controlled:
page JavaScript and port handlers still read their real clock, so an example
that needs deterministic stamps makes them in Roc.

### Bytes in text and cryptography

`Base64` is a pure utility for bytes an app keeps in a text service, such as
local storage or a text envelope. `encode` writes standard RFC 4648 base64
with padding. `decode` accepts only that canonical form: no whitespace,
URL alphabet, missing or extra padding, or nonzero unused bits. It answers
`NotBase64` instead of repairing input. Both operations are linear in input
and output. Storage remains text; a port's byte blocks remain byte blocks.

`WebCrypto` supplies cryptography as typed asks in the ordinary effect
channel. Encrypted project files and browser storage need fresh salt,
password-based key derivation, authenticated encryption and hashes. An app
would otherwise implement these through ports and maintain a key registry in
its own JavaScript. The platform owns primitives and lifetime; Roc owns the
password, KDF cost, associated data, envelope and lock/unlock decisions.

- `random_bytes(count)` asks for secure bytes independently of the boot seed.
  Production uses `crypto.getRandomValues`, in chunks of at most 65,536 bytes,
  with no fallback. A zero-byte request succeeds without an entropy read.
- `derive_key` derives an AES-256-GCM key with PBKDF2-HMAC-SHA-256 or
  SHA-512, using the exact UTF-8 password, the app's salt and required
  iteration count. Salt is at least 16 bytes and iterations at least one;
  invalid external envelope parameters answer `InvalidParameters`.
  No normalization, envelope interpretation or password-strength policy is
  inferred. A browser key is non-extractable and usable only for encrypt and
  decrypt. No import, export, key serialization or worker/port transfer is
  provided.
- A `WebCrypto.Key` is opaque and holds one `Box(U64)` in a separate typed
  key heap. Its Roc reference count is its lifetime, exactly as a file's
  is: storage may keep it while unlocked, and writing that storage without
  it releases it when its last reference goes. The host holds only its
  token, never key material; the runtime holds the browser `CryptoKey`.
  Equality means the same live handle. Inspection is redacted. A key is
  neither a project id nor a manually released token.
- `encrypt(key, { plaintext, associated })` creates a fresh secure 12-byte
  IV for each operation and returns `{ iv, ciphertext }`. Ciphertext includes
  the appended 128-bit GCM tag. An app cannot supply an encryption IV.
  `decrypt` takes that fragment and the same associated data; wrong keys,
  changed ciphertext and changed associated data answer `NotAuthentic`,
  without any plaintext. An IV other than 12 bytes or ciphertext shorter
  than its tag answers `InvalidParameters`.
- `digest` hashes bytes with SHA-256, SHA-384 or SHA-512. A file already
  behind a handle uses `File.sha256` to avoid bringing its bytes into Roc.

Every crypto operation is scoped, takes an in-flight slot and follows ordinary
routing, retained typed readers, supersession, cancellation and counters.
Disposal cancels it. The executor resolves a named key when performing the
batch's effect, before draining released handles; a request therefore keeps
its browser key even if Roc dropped its last reference in the issuing call.
Marked transitions resolve it with other early effects. A key result is staged
only when its ordinary result turn is delivered; a canceled or stale result
never mints a key. Poisoning, unmount and recovery release browser keys.

Deployment limits are `maxCryptoBytes` (8 MiB by default, at most 64 MiB)
and `maxCryptoIterations` (1,000,000 by default, from 1 to 10,000,000).
The byte ceiling may be zero; constant-sized digest output does not count.
The byte ceiling counts the combined password and salt for derivation,
plaintext and associated data plus the 16-byte output tag for encryption,
ciphertext and associated data for decryption, the input of a digest, or the
requested random-byte count. A request beyond a limit answers `TooLarge`
before cryptographic work or output allocation. Core refuses requests beyond
the structural maximum before encoding lengths. Each instance has 64 key
slots, separate from its 64 file slots; a derivation without a free key slot
answers `Refused`. An exhausted token generation also refuses another key,
never wrapping or aliasing an earlier lifetime. Retired slots remain reserved
until the post-effect drain.

Browser SubtleCrypto cannot abort an operation. Cancellation discards its
answer, but the executor keeps its operation count until the promise settles.
At most 32 crypto operations may be pending or running, including canceled running ones; another
answers `Refused`. Recovery does not reset that count while old work still
runs. There is no retry queue. This bounds the work that canceled requests
could otherwise keep starting beyond the engine's in-flight bound.

Failure follows the ordinary layers: closed hash types prevent unsupported
algorithms, external envelope mistakes answer `InvalidParameters`, byte and
iteration ceilings answer `TooLarge`, admission/keys/executor bounds answer
`Refused`, missing secure cryptography answers `Unavailable`, failed GCM
authentication answers `NotAuthentic`, and another cryptographic service
failure answers `Failed`. Malformed wire data and wrong result kinds are
contract errors, never authentication failures. Crashes remain contained.
JavaScript garbage collection and browser key implementations provide no
promise of immediate physical erasure; locking releases the platform's
references, not every copy a browser or a compromised page could hold.

Both spec runners use real PBKDF2, AES-GCM and SHA-2. Manual effects replace
only randomness with an explicitly test-only deterministic stream, reset at
each document: concatenate SHA-256 blocks of UTF-8 `roc-signals spec crypto`,
one zero byte and an eight-byte little-endian block index starting at zero.
Consume bytes in `run-effect` execution order, retaining the unused suffix of
a block. Its consumed-byte count is U64; an operation that would overflow it
answers `Failed` without consuming bytes. The native executor addresses that same stream by its U64 byte offset
and refuses exhaustion as `Failed`, without wrapping; browser replay follows
the same byte bound. This never uses the production boot seed and is not encryption for
real data. The native host keeps key material only behind typed handles,
wipes it on release, and gives a deferred operation a private, bounded key
hold before reclaiming an issuing batch's released handles. These holds
are native executor machinery, not additional app keys or Roc key bytes.
`run-effect` performs one pending crypto operation; `expect-keys` observes
live app key handles; `max-crypto-bytes` and `max-crypto-iterations` setup forms
supply deployment limits. Known-answer vectors, tampering, cancellation,
last-reference release and native/browser round trips hold these contracts.

### Connectivity, visibility and media

As sections of [the environment at boot](#the-environment-at-boot), whether
the browser is online and the page visible is part of the boot bytes
(`Boot.online`, `Boot.visible`), and the `OnlineChanges` and
`VisibilityChanges` subscriptions report the browser's state: changes
raised before the next frame reach the app as one turn with the newest
value, delivered as
`Online(Bool)` or `Visible(Bool)` from the browser's `online`/`offline` and
`visibilitychange` events. Like every subscription they are scoped: disposing
their site stops them.

Programs declare media queries in `ProgramProps.media`, at most 32 distinct
queries of 1–256 UTF-8 bytes each. Boot includes each declared query and its
Boolean match, available through `boot_media(boot, query)`; an undeclared
read returns `Err(Undeclared)`. This pure read has no construction site to
name, so the error is a value the app must handle. `MediaChanges(query)`
subscribes to a declared query and reports `Matches(Bool)` through the
ordinary effect channel. An undeclared subscription is a contract error
naming the query and site; an admitted subscription uses an awaited slot,
so the in-flight bound can answer `Refused`.

The environment's `matchMedia(query)` supplies the query object used for
boot and subscription; the default calls the runtime's window. A first
render therefore knows the preference rather than learning it a turn later.
Specs give undeclared-in-setup queries their fixed false default and supply
query objects the driver can change. `set-media` changes the app's fact,
not the page's CSS media rules. Cross-document mounts carry these facts as
they do connectivity and visibility.

`on_post_by(reading, plan, reaction)` is the same sender as
`on_post`, with a declared reading sampled only when a new post issues.
The reading is a declared read dependency, so it has settled before the plan
runs. Only the item is retained, as the value the request was issued for; the
reading is transient and is not stored for comparison. The plan's returned readers may explicitly
capture values from that reading; each capture lives with its own request
and cannot be changed by a later sample. A change to the reading alone
issues nothing, nor does mount. The plan receives `(reading, item)` and
the reaction still receives `item`. It issues in the turn of the post, so browser
activation still holds. An editor posts a small
revision or format marker and samples its document at issue, avoiding a
second long-lived reference that would make later edits copy the source.
An app that needs answer identity carries that identity in the item.

### Storage availability

Local and session storage are independent services. The program declares
`storage_keys` and `session_keys`; their boot sections carry pairs and
`Boot.storage_available` / `Boot.session_available`. `boot_storage` and
`boot_session` read a key or return `Missing`. The runtime's `storage` and
`sessionStorage` options default to the browser services. A service is
unavailable when absent, when reaching it throws, or when reading a declared
key throws or yields a value Roc text cannot hold (not a string, or one with
a lone surrogate). Its boot pairs are then empty rather than partial, so an
app tells an unreadable store from a key never written by
`storage_available`. Availability is fixed for the instance. Storage is
written by other tabs, other versions of the app and other scripts on the
origin, so what it holds is external input: an unreadable value is never
repaired into other text and never a fault. A later `StorageGet` or
`SessionStorageGet` answers `Missing` when the key holds nothing this
document can read: no value, a service that is absent or throws, or an
unreadable value. Session storage survives a reload in the same
tab; a new tab has its own session.

A set or remove is a command and consumes no awaited slot. A successful
write adds no result turn. A failed write persists nothing and warns in
the console. Each live `StorageWriteFailures` subscription receives
`StorageFailed({ store, key, reason })` one task after that write's batch:
`store` is `Local` or `Session`, `reason` is `Quota` or `Unavailable`.
These are occurrences, never replaceable reports. One scheduled task holds
the pending failure recipients. It freezes that task's group before delivering
its results; a failure caused by a result waits for a later task. Failures
already gathered for that group are delivered before a storage-read task
scheduled between the failed writes. Each recipient still enters through
its own ordinary turn; no result is coalesced. The native browser model
keeps this grouping separate from its read and clipboard tasks.
An app with no subscription learns nothing except the warning: a command carries no result, and making
each keystroke's draft write awaited would add a slot and a second turn.
The author can instead subscribe and check `(session-storage-full)` or
`(local-storage-full)` in a spec. The subscription itself can be `Refused`
at the in-flight bound, which the app must handle.

### Other documents' storage

`StorageChanges(key)` subscribes to a local-storage key, without requiring
a boot declaration. A real `storage` event for that service reports its
`newValue` as `Value(text)`, or `Missing` for a removal, a `clear()` or a
value Roc text cannot hold, as a read of it would answer. The
value is captured at arrival, never read again at delivery. It is a report
source: one replaceable queued entry per subscription, with the ordinary
frame ordering and cancellation rules. A `clear()` reaches every live
subscription. One window listener serves all live storage-change ids and
is removed at the last cancellation or teardown. Session storage has no
cross-tab subscription. The runtime classifies an event by the captured
storage service's identity. If it could not acquire that object, it cannot
identify a local event and does not guess from an unrelated storage area.
A failed read from an acquired object can still make boot availability
false while leaving that identity available for reports. The spec's
unavailable-store setup specifically makes the window getter throw;
`storage-elsewhere` still changes the other document's underlying store,
but that setup's receiver has no identifiable local report source.

A document's own write raises no event, including a write by another mount
in that document. Mounts that must communicate there can use an app's port
over `BroadcastChannel`. Another tab's write can race this tab's own later
write; a report still carries the other tab's value even if the store no
longer holds it. Local storage has no transaction that could order these
writes. The app decides whether to take theirs or keep its own, through
pure decisions with `Store.after` tests; an app that must converge keeps a
revision in its stored value.

### Clipboard and leaving

`ClipboardWrite({ text, html })` writes plain text or one item containing
both text and HTML, using `Clipboard.text` or `Clipboard.html`. It answers
`Copied`, `ClipboardFailed(NotAllowed)` or `ClipboardFailed(Unavailable)`;
The typed ask reads these as `Ok({})` or the corresponding failure,
including the in-flight `Refused` outcome. A denied
permission, absent activation or unfocused page is `NotAllowed`; an absent
clipboard service is `Unavailable`. The browser operation cannot be aborted,
so the request is kept through disposal and its reaction moves to the nearest
surviving ancestor, like HTTP. Reading the clipboard on demand remains a
port; paste text is the user's offered input.

The guard's `beforeunload` listener reads only the last applied flag,
calls `preventDefault()` and sets `returnValue = true`. It never enters
Roc. It is installed only while on, uses no message text and needs sticky
activation. Browsers may skip it, especially on mobile, so it is a courtesy;
a session draft is the safety net. The last applied guard survives poisoning,
when unsaved state can no longer be saved; unmount and recovery remove it.
In-app navigation remains the app's own `Push` decision.

### URL utility (public Url module)
Url                                  # opaque checked URL
Url.ParseErr, Url.SegmentErr          # typed parse and builder refusals
Url.parse : Str -> Try(Url, Url.ParseErr)
Url.from_quote : Str -> Try(Url, [BadQuotedBytes(Str)])
Url.to_str, Url.to_inspect : Url -> Str
Url.is_eq : Url, Url -> Bool
Url.to_hash : Url, Hasher -> Hasher
Url.origin : Url -> [Relative, Absolute({ scheme : [Http, Https], host : Str, port : [None, Some(U16)] })]
Url.request_target, Url.path : Url -> Str
Url.path_segments : Url -> List(Str)
Url.query, Url.fragment : Url -> [None, Some(Str)]
Url.query_pairs : Url -> List((Str, Str))
Url.without_fragment : Url -> Url
Url.resolve : Url, Str -> Try(Url, Url.ParseErr)
Url.append_path_segments : Url, List(Str) -> Try(Url, Url.SegmentErr)
Url.append_query_param : Url, Str, Str -> Url
Url.with_query, Url.with_fragment : Url, [None, Some(Str)] -> Try(Url, Url.ParseErr)
Url.parser_for, Url.encoder_for       # generic string codecs, checked on parse

# Files

A file the user gives the app — chosen in a file input, dropped or pasted —
reaches it as a **handle**, never as bytes on the page. The browser keeps
the file; the runtime holds its `File` under a token; the host mints a
`Box(U64)` holding the token in its blob heap; and the engine pairs each
handle with the name, size and type the event's file record carries into a
`File` value the handler's reducer receives (`State.set_value`). The page's
heap holds a few dozen bytes per file whatever its size.

A handle's lifetime is Roc's reference count. A `File` is an ordinary value:
it can be kept in a state, put in a list, compared, sliced
(`File.slice`, a range of the same file) and sent to a worker task. When
the last value holding a handle goes — its state is written without it, or
the scope holding that state is disposed — Roc frees the box, the host
retires the slot, and after the call the runtime lets the `File` go. No
handle dangles: nothing can name a file once nothing holds it. What keeps a
file alive is what keeps any value alive, including the less visible holders
— a `resource` site's previous value, a reparented request's snapshot, a table's
retained earlier row from its last writing turn, or a slice of a list that
held it, which keeps the whole list's elements alive — and `expect-files`
makes it assertable. Removing a File-valued table row therefore need not
release its handle: that earlier row can hold it until the table's next write
or disposal of its holder. Retained handles still count against the instance's
64-handle bound.

An instance holds at most 64 handles at once. An event that carries more
files than there are free slots delivers the ones that fit and counts the
rest in `Received.refused`; nothing is minted for them. A result that
carries files is all or nothing: a job's answer with no room for its
files is `WorkLost(resource_limit)`, a port's answer or message is
`PortFailed(TooLarge)` and a fetched body `FileFailed(TooLarge)`.

**Reading a file is delegation to a worker.** A task's input may hold
files: `File` is `Wire.Sendable`, and its encoding is its place in the
request's file list plus its name, type, size and range, while the handles
and ranges travel beside the payload in the `SERVICE_FX` (Appendix B). When the
runtime performs the request it resolves each handle to its `File` while
the batch's released handles still name their files, and posts the whole
files with the job: a `Blob` crosses to the worker by reference, so no byte
is copied on the page and nothing is read before the job runs. The job
receives handles and reads exactly the ranges it asks for through effects
(`File.read!`, `contents!`, `contents_utf8!`; see [Workers](#workers)), so
how much of a file enters the job's memory, and when, is the task's
decision, and a large file is read in chunks. Every read in a job is an
effect: there is no pure accessor that would crash on the page, so page
code that tries to read a file in a job's way is rejected by the compiler.
The page's heap never holds a file's bytes. On the page a file has no bytes
until the app asks for them with a request (below).

A file that can no longer be read (the user's file changed or went away) is
a read answering `Unreadable`, which the task passes on in its own error
(`Failed(Unreadable)`) or handles: a file the user changed is not a fault of
the task or its instance.

`FileError` is one closed type for every operation on a file, so an app
names a file's failure the same way whichever operation met it; each
operation states which of its arms it can produce.

**Reading a file on the page is an explicit, awaited request.** For a small
file, or a simple app, bringing the bytes into the page is acceptable, and
the author says so: `File.read_bytes` and `File.read_utf8` are requests
answered by `FileBytes(bytes)` or `FileText(text)`, never pure accessors,
because the bytes are not on the page until the browser has read them. The
runtime reads the file's range into a buffer of its own on the page's thread
and copies it once into the instance's memory as the result; the engine
checks text is UTF-8 and answers `FileFailed(InvalidUtf8)` when it is not,
since that is a fact about the file, not a broken protocol. A range over the
read's own `max_bytes` (`File.read_bytes({ max_bytes })`, 8 MiB unless the
app says otherwise), or over the page's `maxFileBytes` ceiling whatever the
app asks, is `FileFailed(TooLarge)`, unread. How much a read accepts is the
app's decision, made in Roc and carried on the request; what a deployment
allows is the mount's. The default is deliberately modest, because each
read in flight holds a whole copy on the page, and larger files belong in a
worker. A read
belongs to its site like a timer: disposal or supersession cancels it, and
the bytes the browser was reading are dropped.

**Operations act on a file where it lives.** Most of what an app does with
a user's file needs none of its bytes in Wasm, so the channel offers it as
requests that take the handle and are performed on the browser's own file:

- `File.upload` is an HTTP request whose body is the file or its range
  (`Upload`, FX kind 12). The browser streams it from the file; it is
  answered as `Http` is, and like `Http` it has an external effect worth
  preserving, so it is kept when its site is disposed and reparents. A file
  the browser can no longer read fails it as the browser reports that, a
  network failure.
- `File.sha256` digests the range with WebCrypto and answers the 32 bytes
  (`Digest`). WebCrypto has no incremental digest, so the runtime reads the
  range into a buffer of its own, outside the instance's memory, bounded by
  `maxFileBytes`; a browser without WebCrypto (a page outside a secure
  context) answers `FileFailed(Unavailable)`.
- `File.object_url` answers a URL that shows the range (`FileUrl`), for an
  `<img>` or `<video>`. It is a request, not a rendering primitive: the URL
  is a value the app renders through ordinary attributes, and making it is
  a service of the browser like any other. Its lifetime is the handle's:
  the runtime makes one URL per range of a handle, answers the same URL for
  the same range, and revokes a handle's URLs when it drains the handle's
  release, so the app keeps the file beside the URL for as long as it shows
  it. A handle gives at most 16 ranges URLs; a further range is
  `FileFailed(TooLarge)`.

Digests and URLs are pure in effect, like a read, so they are scoped.

**Files leave the app as downloads and arrive from the network.**

- `File.download` is a Web service command (kind 63) that hands the file's
  range to the download manager under its own name or another. The runtime
  resolves the handle when it applies the batch, then clicks a link with a
  `download` attribute over a temporary object URL. In a marked batch the
  handle resolution and download happen before the deferred DOM update.
  A command issued in the click's turn can use that click's transient
  activation. A later command may be held back by the browser. The
  platform learns only that it offered the download.
- `File.fetch` is an HTTP request whose response body becomes a file the
  page holds (`Fetch`, FX kind 15, answered `Fetched({ status, headers,
  body })`, result tag 21 with one staged handle). The body is the
  browser's `Blob` and never enters the instance's memory: a large one
  stays on disk, measured. With progress requested, uploads and default-cache
  file downloads use `XMLHttpRequest`, keeping the body out of JavaScript.
  A download with a non-default cache mode and progress instead reads a
  fetch stream, holding the body in JavaScript memory up to `maxFileBytes`.
  A mount's own `fetch` always performs all requests when supplied: receiving
  progress then counts that stream, and an upload reports sending complete
  once. Both transports answer the same status and headers, and a fetched
  file's type is the `Content-Type` header, or empty when absent. An upload
  with progress crosses origins with a CORS preflight, which its server must
  answer even if the upload without progress would be a simple request.
  HTTP text receiving counts its fetch response stream. A total is unknown
  when length is absent, encoded, or the runtime cannot establish that it
  names the decoded body. A body over `maxFileBytes` is
  `FileFailed(TooLarge)`; otherwise it fails and is kept on disposal as
  `Http` is. The file is a file like any other: it can be read, digested,
  shown, uploaded, saved, or sent to a task.

There is no pure `File.join` (a file that is several files in order, on the
page): every request kind, the wire format and the native runner would need
a composite handle, while a task's builder already joins files by reference
with `append_file!`.

**A request holds its browser file until it is answered.** The runtime
resolves every handle a request names when it applies the batch, or when
the call returns for a marked transition's early effect, before it drains
the handles the batch released, and the request keeps that `File`
(or its slice) until its answer is delivered or it is cancelled. A request
can therefore name a file whose last handle Roc drops in the same batch, and
the runtime's handle table holds only the files of live handles.

### Entry selection and replacement

A `File` is a snapshot. Its Blob handle names its content, and an optional
`SaveTarget` names the entry and the base it expects that entry to hold.
The target's handle belongs to a separate heap of 64 slots. A target
alone keeps no Blob. `File.read_only`, `File.slice` and the worker/port
wire codec keep only read access. A result carrying a refreshed snapshot
reuses the target of its replacement. Equality distinguishes a writable
snapshot from its read-only form. Target equality compares both entry and
base, and `same_entry` compares the entry only.

`File.open` requests a file picker with checked `FileType` hints, one or
more choices and read or read-write access. A write grant gives a target
for the snapshot. A declined or expired grant still gives the chosen
read-only snapshot. An open result is all or nothing at either heap
bound. A browser without the native picker APIs uses an input picker,
which gives read-only files. One pending picker can hold the dialog at a
time. Further open requests answer `Refused` and a Save As that needs the
occupied picker answers `Busy`.

The checked descriptor has a label of 1–128 UTF-8 bytes with no C0
controls, a concrete lowercase ASCII media type of at most 128 bytes and
1–32 distinct suffixes. Each suffix is a dot followed by 1–31 lowercase
ASCII letters, digits, underscores or hyphens. The native Web chooser
accepts alphanumeric suffixes up to 16 characters including the dot.
The Web adapter passes compatible suffixes and the MIME hint to native
pickers and all validated suffixes to the HTML fallback. Handoffs use the
complete descriptor.
[File System Access picker options](https://wicg.github.io/file-system-access/#api-file-picker-options).

`SaveTarget.replace` checks write permission before it compares a base.
An existing grant permits a later result turn to save. A permission prompt
needs transient activation. The browser uses `getFile()` to compare
modification time and size and uses the writable stream's staging file to
publish on close. The conflict check cannot be made atomic with that
commit. An outside edit can race the check or the subsequent snapshot
read. `Overwrite` allows a different base when the app chooses to write
it. Before publication, a failed copy or write aborts its staging stream.
After a possible commit, a failed close answers `Uncertain(CommitUnknown)`.
Failure to read or mint the resulting snapshot after a known commit answers
`Uncertain(SnapshotUnavailable)`.

`File.save_as` offers a suggested leaf name and optional type choices.
A browser that supports writable pickers may create an empty destination
during selection. The adapter checks the selected base before it writes.
The platform cannot atomically distinguish another process's creation
from the browser's provision of that entry. A browser without both native
picker methods hands off a download and answers `Downloaded`. A picker
interruption answers `Canceled`. The environment advertises this API
capability as `save_in_place`.

The platform deduplicates an entry with `isSameEntry` over the bounded live
targets, unresolved target results and current writes. Each replacement
reserves its nonzero entry id at engine admission and retains its typed
target until the result is delivered. A second request to write to the same
entry is refused with `Busy`. Save As checks the same entry lock after the
user chooses a destination. The engine applies site policy before any
admission. Picks and writes are kept and reparent to a surviving ancestor.
Superseding sites and `keep_current` reject them as a contract error.
The Web executor caps unresolved picker and write operations at 64, including
work from a retired instance that the browser has yet to settle.

Inline `Bytes` are checked against the `maxSaveBytes` deployment cap
before the command buffer grows. The limit is 8 MiB by default and can be
zero through 64 MiB. `Copy(file)` resolves the file range as a Blob and
streams it under the `maxFileBytes` cap. A copy that can no longer read its
source answers `Unreadable`. A fallback download hands off the Blob and
cannot later confirm that a browser could read it successfully.

| Failure | Control |
|---|---|
| Calling replace without authority or forging a target | Opaque type and the fallible `save_target` accessor |
| Invalid descriptor | `InvalidFileType` at construction |
| Invalid suggested leaf name, forbidden effect site or malformed transport | Contract fault at the request or decoder |
| Cap refusal before execution, or an entry already writing | Typed `Refused`, `TooLarge` or `Busy` |
| Missing user activation or denied authority | `Denied` carries its reason. Open can still deliver a read-only snapshot after write denial |
| External edit, read failure or unpublished write failure | `Changed`, `Unreadable` or `Unavailable` |
| Possible publication without confirmation, or confirmed publication without a new snapshot | `Uncertain` with the reason. The platform performs no retry |

## Handoffs

A handoff brings a file selection or a link from outside the live page. An
app with a store registers typed kinds with `Engine.open_files` and
`Engine.open_links`, creates a catalogue with `Engine.handoffs`, and attaches
one receiver with `Program.with_handoffs`. Its handler is a store decision.
A fixed-entry app declares the corresponding entry paths in its startup
catalogue. Several kinds may share an entry.

The catalogue has one to sixteen distinct kinds and names. Names use one to
thirty-two lowercase ASCII letters, digits or hyphens. A file kind declares
one to sixteen checked `FileType` values. An extension belongs to one handoff
kind. Link schemes use one to thirty-two lowercase ASCII letters and exclude
the reserved browser schemes and the prefixes `web` and `ms`.

The receiver gets one `AtStart` list once the first frame is committed.
A reload, history restore or fresh page with no activation gets an empty list.
Later handoffs each arrive in a `Later` turn. Ordinary clicks, modal dialog
events and deferred content opportunities continue while the initial file
snapshots are pending. A placeholder reading handoff state uses its readiness
signal. The browser or OS delivers each occurrence at most once to a live
instance. A fault or exit discards any occurrences that instance still holds.

A file handoff preserves its order. The platform counts files it cannot import
separately by exhausted handle capacity and by unreadable source. The
occurrence reaches the app even when all its files were refused. Each file’s
optional `SaveTarget` carries its own authority. A link preserves its URL
after removal of the registration’s `web+` prefix. Invalid URLs and URLs
over 8,192 UTF-8 bytes reach the receiver as typed failures.

The shipping build derives file and protocol handlers from declaration
section 16. The manifest carries a bundled PNG for browser installation.
File actions use `?roc-handoff=<name>` on their entry path, and
protocol actions use `?roc-link=<name>&u=%s`. Single-instance launch focuses
the existing app. Multiple-instance launch navigates a new one. The loader
registers the browser’s launch consumer before mounting. It captures a cold
protocol URL and removes its reserved parameters without discarding other
query and fragment fields. The runtime waits one browser task and for initial
file promises after bootstrap. Browsers without launch integration still
deliver the initial empty list. At most 4,096 waiting occurrences are retained,
and excess input faults with the bounded-queue diagnostic.

The native runner stages the same record as the browser. In paired specs,
`start-handoff` selects a declared file entry, `run-handoff-start` admits a
held initial occurrence after cold-frame checks, and `handoff` and
`handoff-link` deliver later input. A spec grants `designated` access only
to a file declared `:writable`.

## Browser Events and Policies

The runtime installs two delegated listeners per event type on the mount root,
one capturing and one bubbling, the first time a `LISTEN` command or a template
event hole names that type. The event's own `bubbles` flag decides which acts.
A bubbling event walks up from the target to the nearest element with a
handler for that type. A key handler is passed over unless its rendered
keymap hears the key; document declarations are considered only by the
document listener, never by this ancestor walk. An event that does not bubble reaches only a handler
on its target. The runtime then finds the nearest element carrying a routing
node id and dispatches `(node, handler, payload)`. A row reference's command
id does not change routing: its events still use the row's id.

The set of event types is open, so `Engine.on` takes an `EventType`.
Any nonempty computed type is available through `from_str`; the nonempty
rule is the platform's, since the DOM accepts an empty event type. A misspelt type,
or an event declared on an element that never raises it, reaches nothing.
Nothing reports that silent outcome: an earlier check would need a closed
list kept in step with every browser and custom element.
`from_str` and literals apply one rule: they also reject retired
policy/file suffixes and text handlers on `keydown` or `keyup`, with the
typed builder to use, so an event type an app holds never fails at mount.
No known-event catalogue restricts custom events.
Typed attach functions cover the events of `Html`'s controls and helpers;
a spec that expects a handler to run fails in both runners.

What an event carries is decided by its handler's declaration: a payload
kind from a closed, versioned set (Appendix B). The text kind carries UTF-8
text decided by event type, and the files kind carries the files the event
holds. The paste-text kind, attached by `Html.on_paste_text`, is allowed only
on `paste`. It reads `clipboardData.getData("text/plain")` during dispatch,
prevents the element's paste default and delivers `Text(Str)` or `TooLarge`.
Pasted text that is not well-formed Unicode is not delivered (see below).
`maxPasteBytes` is a deployment bound, 4 MiB by default; an over-bound string
is never staged into Wasm. The browser's
[`getData` API](https://html.spec.whatwg.org/multipage/dnd.html#dom-datatransfer-getdata)
first provides a whole string, with no preceding byte-length query. The
limit therefore bounds validation, UTF-8 copying and Wasm staging, after
that unavoidable browser read. The runtime first checks the string's
constant-time UTF-16 length, then checks candidates' UTF-8 size and Unicode
within the bound. This explicitly qualifies the issue's "unread" wording:
refusal precedes encoding and staging, rather than the browser's own read. An element has one handler per event type, so
it accepts pasted files or pasted text. An ordinary text-kind `paste`
continues to carry its ordinary empty string. Text the browser holds as
UTF-16, such as an input's value that a script set, can hold a lone
surrogate that Roc text cannot. Such an event is not delivered: its declared
policies have acted, no turn runs, and the monitor counts it in
`page.textRefused` with a passive `event-text-refused` event. It is never
repaired into replacement characters, which would hand the app text nobody
wrote, and never a fault, since any page script can raise it. A handler is generic over its payload, and a kind is attached only
to the event types its row allows. Decoding happens once, after routing,
and a malformed payload is a `contract` fault naming the site.

### Keyboard input

`on_key` attaches one `HandlerOf(ctx, Key)` with a required signal of
`Keymap`, an optional `on: Down|Up` (default `Down`) and `stop` (default
false). `Key` carries `key`, `code`, Ctrl, Alt, Shift, Meta, repeat and
composing flags, and `heard`, the original declared `Chord` that matched.
`Chord.plain` and its modifier methods build chords; `primary` requires
the system's shortcut modifier, Meta (Command) on macOS and iOS and Ctrl
elsewhere, and never the other one, as browsers' own shortcuts and
Playwright's `ControlOrMeta` do. The ordinary handler constructors and `also`
serve this payload too. `Html.on_keydown` is removed, and a text
handler cannot be attached to `keydown` or `keyup` at all: the event type
is refused where it is made, a literal when the app is checked
(`Web.EventType.from_quote`) and a computed one by
`Web.EventType.from_str`, which answers `NotAnEventType` naming `on_key`.
The engine's check when it mounts the element is a platform invariant
(`internal:`), and the runtime's when it attaches the listener an
`executor` fault; no app can reach either.

`Keymap.prevent` and `keep` list ordered chords with their default policy.
`concat` lists the left entries first; `outside_text` restricts entries to
targets outside text-entry inputs, textarea, select and contenteditable.
`every` catches all keys, including composing ones, and prevents nothing.
Concatenation keeps one `every`, heard anywhere if either operand's is.
An empty keymap hears nothing. A keymap is an ordinary rendered value,
with equality pruning, including a property hole in a row template.

Matching first filters entries by their target restriction. It then tries
all exact matches in listed order, all physical fallbacks in listed order,
and finally `every`. Ctrl, Alt and Meta must equal the chord's. One ASCII
letter compares without case; other keys compare exactly. Shift must equal
except when the chord is exactly one Unicode scalar with general category
Punctuation or Symbol (`P*` or `S*`). Space, digits, letters of other
alphabets and named keys still compare Shift. The native oracle uses
roc-lang/unicode 4.3.3 (Unicode 17) through its own one-scalar decoder; the
browser uses its Unicode category regular expression. A contract compares
every valid scalar and rejects any package/browser upgrade disagreement.
Neither implementation keeps a copied range table. This check establishes
agreement with the tested browser, not a universal JavaScript Unicode version.

A physical fallback is available only to a chord naming one ASCII letter
or digit, when the event's key is not an ASCII letter or digit and its code
is the corresponding `KeyK` or `Digit1`. Thus Cyrillic Ctrl+K can match a
Latin shortcut, whereas Dvorak's ASCII key keeps its labelled meaning.
Exact matches outrank fallbacks anywhere in the list. Composing events
(`isComposing` or keyCode 229) skip both and can reach only `every`.
`heard` is the declared chord, so a handler never repeats these rules;
under `every` it is the event's own chord. Missing or empty event keys do
not dispatch. A key or code that is not well-formed Unicode names no key a
chord can name, so no keymap hears it, `every` included: any page script can
dispatch such an event, and it is external input, never a fault.

The system is a browser fact, not app meaning. The runtime reads it once
at mount through the environment's `primaryModifier()` reader (default:
`navigator.userAgentData.platform`, else `navigator.platform`; an Apple
system is Meta, any other Ctrl), carries it in boot (`Boot.primary_modifier`,
section 18) for apps that show shortcut hints, and keeps it for the
instance. A primary chord crosses the wire as its own flag, not as Ctrl or
Meta: the engine never resolves it, so a keymap is the same value on every
system, a prerendered frame and its binding agree, and a keymap signal never
changes when the fact arrives. Matching resolves the flag against the
instance's fact as it indexes a rendered map, exactly as the native oracle
does against the spec's `(primary-modifier …)`. The resolved modifier then
follows the ordinary exact rule: `Chord.plain("b").primary()` on a Mac
hears Cmd+B and not Ctrl+B, which a macOS text field keeps for moving the
caret. `heard` is the declared primary chord, so a handler compares it with
`Chord.plain("b").primary()`; it is not equal to the Ctrl or Meta chord it
resolved to. A chord with `primary` and an explicit `with_ctrl` or
`with_meta` requires both modifiers on the system where they differ.

A matching entry decides prevention synchronously. A policy is matched
against the DOM the browser dispatched over; the turn that delivers the
event can follow a later batch. The captured payload is never rematched.
A key nobody hears costs no turn. A keymap has no separate size limit:
like another rendered value, it can follow data; duplicate chords use the
first entry whose restriction holds. An empty declared chord is valid but
unhearable; browser event keys remain nonempty.

`on_document_key` takes the same props and handler but asks for
`outside_rows`. Its declaring element owns its lifetime. Of this mount's
live document declarations, the most recently mounted matching one wins.
It hears only events reaching the document that no local handler of this
mount dispatched. Focus may be on the body or outside the root. Disposing
a modal restores the shell's older shortcuts. There is no limit on how many
are live: a mount or a release looks up its own node, and the runtime finds
the handlers of a key by its chord (`DocumentKeys`). A keymap that changes is
filed again in the same batch and keeps its handler's place in the order of
mounts. The model in `platform/Dom.roc` walks all of them instead, newest
first, so that it checks the index by other means.
`RELEASE node` removes its registrations before `REMOVE` or `CLEAR`.
The independent oracle rejects a node leaving without that release.
Poisoning, unmount and recovery remove document listeners too.

`stop` keeps its ordinary `stopPropagation` meaning. At the root it stops
an event before document listeners; at the document it stops propagation
to window. Other listeners on that same document still run. Each mount
installs its keydown and keyup document listeners at initialization, even
before a conditional declaration appears. These two instance-owned listeners
run in mount order; no mount can undo a
listener that already ran.

Reserved browser chords cannot be prevented: Chrome's Ctrl/Cmd+N, T and W,
and macOS Cmd+backquote and Cmd+Tab. macOS emits no keyup for a key released
while Cmd is held, and Windows AltGr reports Ctrl+Alt. An app must account
for these limits; layout fallback does not turn reserved keys into app keys.

### Pointer input

`on_pointer` chooses `[Down, Move, Up, Cancel]` and a
`HandlerOf(ctx, Pointer)`. The pointer record carries its id, kind, changed
button, held buttons, modifiers, whether it is primary, and
`at: Outside` or `In({ zone, x, y })`. The fractions `x` and `y` are in
1/10000 of a zone's box, from 0 to 10000. No pixels or element size reach
Roc. A drag's target is therefore pure arithmetic, reproducible by the
native oracle. A splitter or swipe can use fractions; a drag ghost that
follows the pointer in pixels is outside this API.

`Prop.pointer_zone`, set through `prop` or `prop_s`, marks any element with
a zone key. It claims and mirrors no attribute. An empty key marks no
zone and is passed over. At each pointer dispatch the runtime calls
`document.elementFromPoint`, unaffected by capture, and walks up to the
nearest nonempty zone inside the mount. It rounds and clamps fractions
of that zone's box. This is one hit test per raised event, including a
move later replaced before delivery; a report never reads layout again
at delivery. A nearest zone with non-positive width or height has no
representable point and reports `Outside`; the runtime does not choose
another ancestor zone. Event coordinates and box coordinates must be
finite, never converted from invalid numbers to invented fractions.
`pointercancel` always carries `Outside`.

The key is application text. The platform hands it back unchanged and
never resolves it, while an app parses it with one pure, tested function.
It has no role in site or table identity and needs no value registry.

`on_pointer_capture` attaches a `pointerdown` that calls
`setPointerCapture(pointerId)` on the declaring element before dispatch,
even when its turn must wait in ingress. Waiting for a Roc result would
miss the browser's synchronous window. The browser releases capture at
up or cancel; the runtime holds none. A refused capture still dispatches
and is reported by the monitor's `page.captureRefused` count and passive
`pointer-capture-refused` event. Reporting never changes dispatch.

`on_pointer_paced` attaches a `pointermove` as a report source: the newest
waiting move for each declaring element, handler and pointer replaces
the earlier one. Down, up and cancel are occurrences, so an up cannot
overtake its waiting move. An app drawing a stroke chooses ordinary
`on_pointer(Move, …)` when each sample matters.

The event tag and separate capture and pacing attach functions make a
misspelt event, capture on a move, pacing on a press or another payload's
handler impossible to attach. Public `Policy` remains the record of
`prevent` and `stop`; capture and pacing cross as the private bits of
those typed declarations. Capture here is pointer capture, distinct from
the DOM's listener phase.

Disposing a capturing element can lose its up. An app where that can
happen supplies up and cancel handlers on a stable ancestor, knowing it
will also hear ordinary pointer events there. The platform cannot infer
which state a lost event should reset. Kanban instead keeps its grip
stable during a drag and supplies all four handlers; the drop itself
writes the cards and clears the drag together, with the keyboard buttons
still available. Its target markers are read through a per-lane `derive`,
so a move does not wake every card's marker reader.

### Layout observations

`Layout` is plain data with `Scroll { top : U32, left : U32 }`,
`Size { width : U32, height : U32 }` and
`Seen { intersecting : Bool, ratio_permille : U16 }`. `Html.on_scroll`
attaches a paced scroll handler. It reads offsets when the event is raised,
rounds CSS pixels and clamps them to the U32 range. Left is distance from
the start edge: RTL negates the browser's negative `scrollLeft`; a still
negative left or top is clamped to zero. Column-reverse and overscroll thus
report zero for negative positions.

`Html.on_size` and `Html.on_seen(props, handler)` declare observations, not
DOM listeners or awaited requests. `size` and `seen` are not browser event
names; real `resize` retains its ordinary DOM meaning. Their typed attach
functions choose the codec and report policy; `SeenProps.ahead` defaults to
false and is unavailable on the other kinds.

The runtime has one shared ResizeObserver and one IntersectionObserver for
each ahead setting. Seen uses the browser's default threshold, reporting
entry and exit. Ahead uses both `rootMargin: "100%"` and
`scrollMargin: "100%"` so nested clipping scrollers admit an early sentinel.
A browser without scrollMargin reports that nested sentinel when it enters
view instead: later, never a false early fact. Size reports the content box;
all dimensions are rounded CSS pixels. Nonfinite browser measurements are
executor faults rather than wrapped integers or substituted values. Seen ratios round to per mille and
stay within 0–1000.

Each observed element/kind is registered under its engine owner: its own
node, or the row root for a template element. Reverse lists let `RELEASE`
unobserve only that owner's elements in O(released observations); removal
never triggers a sweep of every observation. Teardown and poisoning
disconnect the shared observers. The live-observation gauge counts the
registrations, not cumulative work; the oracle rejects removal of anything
still observed. Observations consume no in-flight slot, so data-sized rows
are bounded structurally by live nodes rather than a fixed observer cap.

These are facts the app writes into its cells through normal handlers.
A fixed-height table window follows scroll and size reports at
O(old window + new window). Its spacer height must come from row count,
independent of drawn rows, and the container must set `overflow-anchor:
none`. Otherwise drawing a window can move its scrollbar and generate
another report. An observed box must take its size from its container,
not from what its handler draws. Browser depth limits postpone resize
loops to later frames; neither kind of loop fills the queue, so only the
app's layout ends it. The guides state these author obligations; Chrome
contracts check a scroll that settles in one turn and a resize that changes
once then settles. No measurement request, variable-height virtualization,
page-scroll model or named intersection root is introduced.

### Other event policies

A declaration may carry policies from a closed table, as a record the
compiler checks (`{ prevent: True }`). They are static, because the
browser's synchronous response window closes before the engine could
decide, and they cross the wire as bits. `prevent` calls `preventDefault`
when the handler dispatches. `stop` calls `stopPropagation` for an event
that bubbles, so listeners above the mount root do not receive it.
Nearest-handler dispatch already isolates handlers within the mount.
For an event that does not bubble, `stop` does nothing: stopping it at the
capturing root would keep it from its own target.

Event types are bare text. A type ending in a retired suffix (`:prevent`,
`:files` or `:prevent:files`) is a `contract` error at mount naming
`on_with` or `on_files`. Another colon is part of the type, so a custom
event such as `x:y` remains valid.

`on_files` takes its event as `[Change, Drop, Paste]`, so a files handler
cannot attach to an event that carries no files. The runtime captures the
files during dispatch, before a drop's or paste's list is emptied. The
files kind's `Drop` prevents the default of both `drop` and `dragover` on
its element, without another turn, so a file is dropped there rather than
opened by the browser. An event carrying no files dispatches nothing. A
file input needs no policy: its chooser opens on the user's own click.

Keymaps provide dynamic prevention over an engine-rendered value. Form-data
payloads are declined: controlled inputs already write fields into state as
they are typed, including browser autofill, so a submit reads that state.

## Attributes

An attribute's text and its presence are separate facts. `attr(name, text)`
and `attr_s(name, signal)` set a present attribute, including when its text
is empty. Empty text has HTML meaning: `alt=""` marks a decorative image,
and an option's `value=""` is a real empty choice rather than its text.
This holds for Boolean attributes too: raw empty text and `"false"` remain
present. Typed HTML helpers encode their chosen presence before emission.

`attr_presence(name, signal)` takes a signal of `[Absent, Present(Str)]`.
`Absent` removes the attribute; `Present("")` keeps it with empty text.
This is one attribute mechanism: the string constructors wrap their value
as `Present`, and the same hole owns its reader and last observation.
The reader runs once, and equality pruning compares presence as well as
text, including in row templates. A change between absent and empty emits
one attribute command without changing the element's identity.

A conditional URL or chart attribute expresses its missing case as
`Absent`. The runtime never guesses absence from an empty string or a
name. `Html.flag_maybe` is `Present("true")` while its flag is true and
`Absent` otherwise. A static attribute that should not exist is normally
omitted from its element's attributes.

## Markup Literals

A *markup literal* is a string literal, with or without interpolated holes,
whose expected type is `Html.Markup(ctx)` or `Svg.Markup(ctx)`. It writes a
mostly fixed piece of a view as markup and is checked while the module
compiles. `markup.to_elem()` gives an ordinary `Elem(ctx)`, placed among
constructors like any other element. `Html.Markup` is an HTML fragment,
with SVG and MathML embedded where the HTML parser embeds them; `Svg.Markup`
is an SVG fragment whose root is an SVG element: a standalone `svg`, or a
part of a drawing such as `g` or `path`.

**Checked while compiling, by the pinned parser.** The type's `from_quote`
and `from_interpolation` hooks run when the compiler evaluates the literal,
and they hand its fixed segments to the pinned roc-parser release: its
`Html` parser in a body fragment context, or its `Svg` parser, each
requiring the exact authored structure and exact foreign spelling. The
platform writes no markup grammar or vocabulary of its own. The parser
checks syntax, element and attribute names against its vocabulary, each
fixed attribute value against its attribute's grammar (an input's `type`,
a Boolean attribute, `hidden`, an ARIA value, `viewBox`, path data), content
models and the exact case of SVG names. A rejection is a compile error at
the literal, with the line and column inside it, in words the platform
writes over the parser's typed problem. A literal in a function nothing
calls is not checked until something calls it (see
[Compiler Limitations](#compiler-limitations)).

**The repair rule at the literal.** Markup the HTML parser would rearrange
is refused, not built as a different tree: the parsed tree must be exactly
the written nesting, so a block in a `p`, table structure outside a table,
a nested `a` or a child of a void element is a compile error at the
literal, and every element that is not void is closed explicitly. A
foreign name in the wrong case, which HTML parsing would silently correct,
is refused with the spelling it would become. A literal whose root is a
table part (`tr`, `td`, `tbody`, …) is parsed again in a template's content
context, where such a root is legal, and accepted only when that parse is
exact. What the literal cannot see is its own root against the element a
constructor places it in; that is the construction check of
[A prerendered first page](#a-prerendered-first-page), with the same rule,
and an `Svg.Markup` whose root is not `svg` is refused there under a parent
that is not SVG.

**Holes are signal parts.** A hole is a part of the kind a signal literal
takes (`part.to_text_signal`), and one literal's parts share one type, so
a plain value beside a signal is lifted with `Engine.const`. A hole stands
in two places only: in text, and as the whole of a quoted attribute value.
The parser places it by an explicit token, never by a placeholder in the
text, and refuses a hole anywhere else: in a tag or attribute name, in part
of a value, in a comment or a declaration. A hole
lowers to an ordinary text or attribute hole: it keeps its declared reads,
a constant part is drawn once, and its values are text the engine sets,
never parsed as markup and not checked against the attribute's grammar. A
value that needs that check belongs on a constructor of a typed value.

**Refused by the platform.** On top of the parser's rules a literal
refuses an event-handler attribute (`onclick`), fixed or not; a hole as
the value of a Boolean attribute, since presence cannot follow text; an
attribute a property row claims on its element (`value` and `checked` on
an input), which `Engine.prop` sets; a document declaration or processing
instruction; and anything but exactly one element root, including a
comment or text beside it.

**Lowered to ordinary elements.** `to_elem` builds, when the view is
constructed, the elements `Engine.element` would build from the tree the
compiler checked: exact expanded names, fixed attributes with explicit
presence (a Boolean attribute written bare or with its own name is present
with empty text), `class` and `data-testid` through `class` and `test_id`
or their signal forms, authored comments as comment nodes, and a
`template`'s children in its content fragment. Whitespace-only text that
holds a line break is indentation and makes no node; other text is kept
exactly. Construction is linear in the literal; nothing is parsed then or
on an update, and the literal adds no site kind, hole kind or command. An
explicit call of a hook parses the segments it is given at that call.

**Handlers and dynamic structure stay constructors.** A literal holds no
handler and no child element: neither is a text signal, so no part could
say which position it fits. Listening, controls, `when`, `each`, table
views and components are constructors and typed `Html` functions placed
around a literal or inside the children of a constructor beside it. A
literal and the typed element functions build the same elements; the
literal is for structure that is mostly fixed (a card, a drawing, a static
table header) and checks what a name type cannot see, a value against its
attribute and an element against its parent, while a constructor checks a
name alone and sets the value it is given.

## Opaque HTML and checked destinations

`Html.unsafe_html(tag, attrs, html_signal)` is an explicit escape hatch for
computed HTML. It creates one stable wrapper with ordinary attributes and
handlers and no engine-managed children. A private `inner_html` property uses
ordinary property holes and equality pruning, including row templates. Equal
strings emit nothing; each changed command assigns `innerHTML` once and replaces
all imported descendants. Comparison costs string size; browser parsing and
replacement follow the content. Engine updates never traverse those descendants.

This is an explicit exception to exact authored-tree checking and complete native
DOM observation. The browser parses the string; the oracle retains it without
parsing. Imported descendants have no engine ids, references, handlers, state or
scoped requests. Metadata-like attribute spellings remain ordinary HTML data.
Both spec runners exclude imported descendants from locators; wrapper attributes
remain observable. Operations requiring imported text, descendant-derived names
or faithful interaction fail explicitly. Browser contracts inspect imported
content directly. Pictures containing an unsafe wrapper, even initially empty,
are refused. Ordinary builds and mounting remain supported.

Contents receive no escaping, validation or sanitization. Browser insertion
behavior applies: nested scripts are ordinarily inert, but inline handlers,
custom elements and embedded documents can execute code. Safety is the app
author's responsibility; no earlier platform layer can determine the intended
trust policy. Replacement and removal follow wrapper ownership, without inferred
Roc cleanup or cancellation of JavaScript the content started. A queued DOM event
retains its original target only in its existing bounded ingress entry and is
dropped if that target was detached, even if its routing wrapper survives.

`Web.Link` is opaque. `from_str` returns `Try(Link, [UnsupportedScheme(Str)])`;
`from_quote` rejects literals during compilation, `text` preserves accepted
authored text, and equality compares that text. Relative references and explicit
HTTP, HTTPS, mailto and tel schemes are accepted. Scheme detection trims leading
and trailing C0 controls and spaces, removes TAB/LF/CR throughout, and folds ASCII
case as the browser does. It checks scheme policy, not hostname validity,
reachability or destination trustworthiness.

`Html.link` requires a checked destination and refuses extra attributes that
replace it at construction. `Html.href` supplies one for custom link layouts;
`Html.href_s` takes explicit `Absent` or `Present(Web.Link)`. Apps handle refusal;
choosing `Absent` removes any earlier destination and repeated absence prunes.
Raw `Engine.attr`, computed markup APIs and unsafe HTML retain their semantics.
Image-source and exported-HTML restrictions remain explicit application rules.

`Engine.on_click` receives `HandlerOf(ctx, Click)`; `on_click_with` adds static
`Policy`. Button helpers use that same payload. A click captures modifiers and
optional nearest-link facts (authored href, target attribute text and download
presence) through one ancestor walk bounded by the mount. HTML and SVG anchors
are supported; SVG href precedes qualified XLink href. JavaScript passes raw
text, never resolved URLs or browser nodes; navigation is Roc's decision.
Prevention stays synchronous and declaration-driven. Generic `on("click", ...)`
retains its text payload. Native specs exercise managed links; browser contracts
exercise opaque descendants. Malformed payloads are routed-site contract faults.

## Dialogs, Popovers and Scrolling

`Html.dialog(label, props, attrs, children)` pairs a required `open` signal
and `on_close : HandlerOf(ctx, Bool)` with one controlled dialog property.
`modal` is fixed at construction, `Modal` by default or `NonModal`. The
dialog element stays mounted while closed; its content is one conditional
scope mounted only while open. Removing an open dialog would bypass native
focus restoration, so closing hides before disposing that content.

`Html.popover(label, props, attrs, children)` makes a named div with a fixed
`dismiss: Auto|Manual` (default Auto), an `open` signal and required Boolean
`on_toggle` handler. Auto popovers accept Escape and outside pointer
press-and-release dismissal. Showing another unrelated auto popover hides
older ones; showing a modal hides auto popovers that do not contain it.
Manual popovers are appropriate when unrelated controls must stay shown
together. Popover children remain mounted while the browser hides them.
Placement and anchor positioning are ordinary authored CSS, not engine
geometry or an application JavaScript callback.

The shown rows and open-state codec are private to these helpers. The
Engine record forms take the complete props, including the echo handler,
just as the Html helpers do. A controlled dialog reserves
`open`, `popover` and `closedby`; a controlled popover owns its one static
`popover` declaration. Extra or dynamic declarations are mount `contract`
errors, with HTML's ASCII-insensitive attribute names. `beforetoggle`
handlers on either controlled helper are also contract errors: canceling or
observing that intermediate lifecycle is outside this capability. Ordinary
attributes and event declarations on raw elements keep their meanings.

The open-state payload is read from the element when the native event is
dispatched, rather than from an older event's state strings. `close` echoes
whether the dialog is open; `toggle` echoes whether the popover is shown.
Before its handler, the engine updates the paired hole's last observation:
false is hidden; true retains a dialog's declared showing mode. It marks
that hole for the event's ordinary settlement. When state agrees, no additional shown property write is emitted; accepting
a close can still dispose dialog content or update other UI. An ignored
close re-evaluates the signal and reopens the control.
A delayed close dispatched after reopening carries true. This rule applies
to constant properties and template property holes too, without a second
propagation mechanism or a static handler write mask.

Hiding happens in stream order, ahead of content removal. Showing waits
until after the batch at its stream position among effects and reference
commands. A later decision for the same shown property invalidates an
older queued show, so show followed by hide in one batch cannot resurrect a
closed control. A later removal also invalidates the target. The runtime
applies each surviving decision against live browser state:

| Value | Closed | Open, non-modal | Open, modal |
|---|---|---|---|
| Hidden | Nothing | close | close |
| Open | show | Nothing | close, then show |
| Modal | showModal | close, then showModal | Nothing |

A popover is shown or hidden only if its current state differs. Failure to
reach the requested state, including an external listener canceling a show,
is an `executor` fault naming the node. The adapter never silently claims a
show succeeded. The browser's dialog focusing steps see mounted content:
autofocus, otherwise the first focusable descendant, otherwise the dialog.
A modal close restores its connected opener; a non-modal close restores it
only while focus is still inside. Removing an open control produces no
restoration on behalf of the engine; an app that needs another destination
posts focus in the same decision that removes it.

`FocusInPlace(name)` focuses with scrolling prevented. `ScrollIntoView`
takes block/inline alignment (`Start`, `Center`, `End`, `Nearest`) and
`ScrollBehavior` (`Auto`, `Instant`, `Smooth`). The narrow-tag constructor
`scroll_into_view(name, props)` defaults both alignments to Nearest and
behavior to Auto, so its result fits requests and cleanup commands alike.
`ScrollTo` takes top/left `Edge` values (`Keep`, `Start`, `End`, `Px(U32)`)
and a behavior. Left is distance from the logical start edge; RTL maps
`Px` and `End` to the corresponding negative CSSOM offset. End is resolved
by the browser when performed; geometry
never enters Roc. These commands use the reference map, count missing
addresses stale and consume no awaited id. A scroll command is an action,
not a persistent value to reconcile. A spec asserts the performed command,
not whether layout put something in view.

Two unrelated auto popovers cannot both remain shown if each ignores the
other's automatic hiding. An app must accept the toggle or make its desired
states compatible; pure decisions test that rule. The platform does not
arbitrate a winner or infer which state to rewrite. Each turn and retained
registry stays bounded, but incompatible app decisions can keep generating
browser tasks. This is an application liveness error, not a reason to
invent a consecutive-event threshold or poison valid large fanout.

Native close and toggle callbacks are browser tasks, not synchronous method
results. Toggle callbacks coalesce and read live state when dispatched.
Different HTML task sources have no promised relative arrival order;
`close` uses user interaction and dialog `toggle` uses DOM manipulation.
Applications must not depend on a total order between those sources. The
native oracle exercises a legal interleaving; decisions spanning them are
tested in both orders and specs assert order-independent settled results.
See the [HTML dialog algorithms](https://html.spec.whatwg.org/multipage/interactive-elements.html#close-the-dialog).

Manual replay passively observes pending native callbacks and waits up to
20 seconds for them, rather than assuming one zero-delay timer settles UI.
The tracker holds at most live controlled nodes, with a per-node close
count and coalesced-toggle mark; it checks identity after deferred marking
and forgets removed targets. A weak modal-order index supplies reachability
facts without DOM-wide searches. These observers never create an event,
choose a result or schedule production input. The native driver's effectful
clock bounds a pump of the same pure UI-task transitions; a timeout or
observer counter exhaustion fails observation, leaving app faults untouched.
Pure fuzz targets pump their own bounded generated sequences.

## Controlled Inputs

The `value` property is a guarded update, not a blind assignment:

- an equal value is a no-op, so caret and selection stay;
- a differing value is deferred while the control is focused or composing
  (IME), and applied on blur, unless a later input echo already matched it.

`ApplyValue(name)` explicitly applies the last rendered `Prop.value` at
that reference after the whole turn, even while focused and even when an
equal signal produced no new property command. The runtime retains that
rendered value independently of the deferred write. A composing control
waits until `compositionend`; an input that already equals it clears the
pending write. This command is the app's explicit choice to replace a draft,
not an exception for all key turns. A reference without a declared
`Prop.value` on input, textarea, select or option is an end-of-turn
`contract` error naming the reference and site. An absent reference is
stale, as for focus. A file input still cannot take `Prop.value`.

This applies to text-like controls (text inputs, number-input draft strings,
textarea). The `checked` property takes a `Bool`. A `<select>`'s value is re-applied
when an option is inserted below it or an option's value changes. Forms are
app-managed: the runtime listens for `submit` from mount, even without an
app handler, and prevents every submit that reaches the root. A form never
navigates or closes a dialog through its native submit default.

Focus is an explicit command on a named reference (`ref(name)` on an element;
`Focus`/`Blur`/`SelectText`/`ApplyValue` requests). A reference that is not mounted at the
end of the turn is counted stale: it may leave in the turn that asks for it,
so rejecting the request would punish a race the app cannot avoid.
`expect-focused` checks the resulting focus in both runners. Focusing an
element that cannot take focus leaves focus where it was, as `element.focus()`
does; the engine does not interpret focusability.

`ref_s(signal)` lets the name follow a signal, including a row's key in an
`each` or table view template. A rename emits no DOM command. The empty name
holds no reference and can be used for unselected rows. References live in a
map from name to live nodes and their construction sites: mounting adds one
node, disposal removes that node, and a rename does both. Each touched name
is checked at the end of the turn; more than one live node is a `contract`
error naming the name and both sites. Checking then lets a departing row
and an entering row share a name within a turn. Resolution is one lookup.

App `focus`/`blur` handlers listen to the
bubbling `focusin`/`focusout` and carry the control's value. A disposed target
never receives a delayed focus or value write.

Native specs model this contract through the oracle; they do not establish
real IME, keyboard or assistive-technology behaviour. Chrome tests (typing,
mid-text edits, a CDP IME composition) do.

Properties are a closed table, attached with `prop` or `prop_s`, and pruned
like attributes, including in row templates. A property on an element its
row does not allow, a property declared twice on an element, and an
attribute with a name a row claims on that element are `contract` errors
at mount. Outside that row's elements the name remains an ordinary
attribute: `value` on a custom element sets its attribute only.

A `value` property on a file input is a `contract` error when applied,
naming the node, in the runtime and the oracle alike. The input's `type`
can follow a signal, so a mount check cannot decide it. `Html.file_input`
offers no value property.

## The Thin Wasm Host

The Zig host (`platform/host/host.zig`) owns exactly:

- **one opaque `Handle`** — the engine state between calls, a box containing
  the plain store beside the boxed sites. `Core.split` and `Core.join` move
  the parts only at this boundary. Until roc-lang/roc#12953 is resolved,
  the sites cross inside a boxed one-item `Iter`; the outer handle is still
  one pointer and the host inspects neither part
  (see [Compiler Limitations](#compiler-limitations));
- **the command buffer** — the last call's `List(U8)`;
- **one staged payload** — a Roc `List(U8)` allocated by `payload_reserve`;
- **the allocator** — `roc_alloc`/`roc_dealloc`/`roc_realloc` over the Wasm page
  allocator with an inline header, and always-on counters (allocations,
  deallocations, requested bytes, reallocations, live count, live bytes). An
  allocation of a megabyte or more takes whole Wasm pages rather than the
  page allocator's power-of-two classes, so a large list costs its own size
  in linear memory, not up to twice that;
- **the fault state** — a class and a bounded diagnostic buffer reserved
  statically;
- **the last call’s `dbg` text** — 4096 bytes of entries reserved statically
  in `host/dbg.zig`, keeping at most 1024 bytes of each entry at a code-point
  boundary and its full byte length. Newest entries survive; oldest whole
  entries are dropped until half the buffer is free and counted. The U32
  dropped count saturates, reported as “at least” at its maximum. Calls and
  payload/handle staging clear it; a trap preserves it. The host never
  interprets its text.

- **in a worker instance, at most one opaque `Box(Kept)`** — a
  preparation's state between jobs (see [Prepared state](#prepared-state)),
  and the flag that says a job is running.

It never interprets the state or the commands. Each engine call clears the
host's slots *before* moving the state, buffer and payload into Roc, then
stores what Roc returns, so a trap mid-call cannot leave a dangling owner.

Payload staging lays out a Roc `List(U8)` exactly as Roc expects: one
refcount word (1) before the elements, capacity stored shifted left by one
(the low bit marks a seamless slice). At most one staged payload exists; staging
again frees the undelivered one. The host never holds a seamless slice.

There is no other host state. No registry of values, closures, listeners,
timers or tasks lives in Zig: timers, network requests and work are performed
by the runtime from `SERVICE_FX` commands and come back as events.

The host keeps **typed handle heaps**, one for files (see [Files](#files))
and one for cryptographic keys (see [Bytes in text and cryptography](#bytes-in-text-and-cryptography)):
fixed arrays of slots in static storage, each the allocation of one
`Box(U64)` Roc holds, whose payload is the token the runtime knows a browser
`Blob` or non-extractable `CryptoKey` by. Tokens carry their heap kind, so a
file token never resolves as a key. It is not a registry of Roc values: the
host never holds a handle, and Roc's own reference count decides when one
goes. `roc_dealloc` offers each address to the heap first (two compares, no
scan); the heap retires a slot whose last reference went instead of freeing
it, so its token stays valid until the runtime has performed the call's
effects, which may still name it, and then drains the released tokens with
`handles_released` for their kind. A drop inside a Roc call therefore never reaches
JavaScript. Handles for an event are staged like its payload: at most one
staged set, released by the host itself if no call takes it. The host lays
the set out as Roc lays out a list of refcounted values, with the list's
length and then its refcount before the elements; a list of plain bytes has
only the refcount. A freed or
resized address inside the heap that is not a handle's last release is an
incoherent instance and poisons it.

A worker instance is the same module with the same host, used through the
entries of a job. `work` moves the staged payload and the handles
`handles_stage` minted for the job's files into `roc_engine_work`, sets the
in-job flag for the length of the call, and keeps the answer (`n:u32
(token:u64)* output:rest`) in the command buffer's slot until the next call,
releasing the previous answer first. It never mounts, so it holds no engine
state, and a job's entry called on an instance that has one is a contract
fault. The engine hands the host a list of its own, never a slice of the
input.

A preparation's task runs through two more entries. `prepare` first hands
any kept state to `roc_engine_forget`, then moves the staged payload and
handles into `roc_engine_prepare`, with the in-job flag set, and keeps the
`Box(Kept)` it returns. `ask` clears the slot, moves the box, the staged
payload and handles into `roc_engine_ask`, with the flag set, and stores the
box and answer it returns. `forget` hands the box to Roc to drop. Ownership
is therefore always single: before a call the host owns the box; during it
Roc does; after it the host owns what Roc returned; on a trap the box is
abandoned with the heap, as the engine state is; and a terminated worker
abandons it with its memory.

A job's hosted effects are exported Zig functions (`roc_task_*`) that refuse
to act unless the in-job flag is set, and each calls one import of the
worker script (`env.js_*`): the host moves bytes in and out of linear
memory, allocates a read's list, mints handles in the blob heap, and
releases the lists it was given; it holds no builder, part or `Blob`, which
live in the worker script under the instance's tokens. When a call returns,
the worker script closes every builder the call opened, and the handles the
call let go have been released by Roc (retired, not freed), so the worker
script reads the answer's tokens, posts their objects, and then drains
`handles_released`, leaving the instance holding only what a kept state
holds.

## Error Containment

Every program must mount at the default environment. An app may check its
default first page while compiling with a top-level `Engine.mounts(main)`
constant of type U64. It calls the ordinary driver with empty boot bytes and
returns the mount batch's byte length. The check reports reached failures in
the app's own file: engine contracts at the constant, and an app's explicit
crash or inline `expect` at that expression when the compiler has its source.
It checks no unvisited route, branch or future result. Removing the constant
disables the check; the scaffold and maintained app entries include it.
Mount-time element contracts name the site's path and element position; where
available, a static test id, id, aria-label, name or first static descendant
text adds a hint bounded to 64 UTF-8 bytes. Dynamic labels are not sampled.

A Roc crash, a failed `expect`, or an allocation failure **poisons** the
instance:

1. The host records a class from a closed set and up to 512 bytes of
   diagnostic text in static storage (no allocation).
2. It discards the staged commands and payload and abandons the state (the Roc
   heap may be mid-mutation, so nothing is freed), leaving the call’s `dbg`
   text in place.
3. It traps.

The classes are `contract`, `resource_limit`, `out_of_memory`, `app_crash` and
`expect_failed`. The engine raises `contract:` and `resource_limit:` crashes
with a message naming the rule and, where there is one, the construction-site
path — for example `contract: duplicate key "r0" in each at site /3/0`. Any
other crash is `app_crash`.

A poisoned instance never re-enters Roc: every engine entry point traps
immediately, and only `fault`, `err_ptr`/`err_len`, `dbg_ptr`/`dbg_len`, `metric` and `cmd_len`
answer. `drop` is idempotent at the containment boundary.

The runtime catches every trap, reads the class, diagnostic and call’s `dbg` text through fresh
memory views, reports them, detaches its input listeners and cancels its effects,
drops queued events and staged effects, keeps the last applied DOM as fallback,
and refuses later calls without entering Wasm. The leave guard its last
applied batch left stays until unmount or recovery. An executor failure (a bug in
applying a command, including an external listener preventing a controlled
show from reaching its requested state) is contained the same way with
class `executor`.
A fault while a marked batch's early effects run drops its unapplied DOM
commands and keeps the page before the batch; performed effects stand.
A fault in the guarded transition update is an `executor` fault and skips
the animation. Transition promise rejections are passive monitor diagnostics.

`recover()` mounts a fresh instance from the same module; it never resumes a
poisoned one. External effects already performed are not undone. Poisoning
or unmounting the page's runtime terminates every worker it started and
lets go of every file the app was given: the heap is abandoned with the
instance.

A worker instance is contained the same way, alone: a fault while it runs a
job poisons that instance only. The runtime discards the worker, answers
its job with `WorkLost` carrying the instance's class (`executor` when the
worker script itself failed, `unavailable` when the browser has no workers
or an inline job reached a worker effect), and reports the diagnostic to the
console and the `onWorkerFault` mount option; the page's instance is
untouched. A fault observer the page supplies (`onFault`, `onWorkerFault`,
`onPortFault`) that throws changes nothing: it never keeps a result from
its request. A prepared state the worker kept
is gone with it, and the next job over that input prepares again. A job's
builders and their parts go with a discarded worker too: nothing a failed
job wrote is ever delivered. A fault while a worker lets go of its prepared
state, with no job on it, discards that worker the same way, and the next
job goes to another. In `workers: "inline"` mode the second instance is
contained alike, including when its `forget` traps while the page's own
apply lets go of the file its state was prepared from: that instance is
dropped and the next job gets a fresh one, and the page is never poisoned.

**Contract errors the engine raises:** duplicate key; switch value not in its
cases; row template not a single element; two live references with one name;
two handlers for one event on one element; two rows of a plan with its own `compare` that compare `Same`; a table view's row read after its key left the table in
the same event;
a typed timeout of `Ms(0)`, an interval of zero milliseconds, or a timer or
interval longer than 2,147,483,647 milliseconds;
an effect follow-up chain deeper than 64;
a result reader given a raw result of the wrong kind; a worker catalogue with a
duplicate name or more than 64 names; work issued for a task the
catalogue does not hold;
a port catalogue with a duplicate name, more than
64 ports, a name that is empty or longer than 128 bytes or an `Every` bound
outside 1–1024; a request for an undeclared port or for a port of another
shape; a media catalogue with duplicate queries, more than 32 queries or a
query outside 1–256 UTF-8 bytes, or a subscription to an undeclared query;
a hosted effect reached outside a job, or a job's entry called on
the page's instance; `Builder.append!`, `append_file!` or `finish!` on a
builder that was finished, or that the call which opened it has left
behind (a builder a prepared state kept); in the worker, a job for a name that is not a task of
its own (a preparation's name, or a preparation's task through `work`),
and a job of a task its preparation does not list; event payload not
valid for its handler's payload kind (for text, not UTF-8); a property on an element its
row does not allow, a property declared twice on an element, or an
attribute with a name a property row claims on that element; a controlled
helper with reserved attributes or a `beforetoggle` handler; `ApplyValue` without a
declared value property at its reference; an `update` returning another table on a
selectable table; `row_gestures` given a different table than its view; a gesture
naming an old order; a counted or ranged view without a direct parent element or
with a colliding event, `order` or `answer` writer (including a property-claimed
attribute); boot
bytes or an effect result that do not follow Appendix B (truncated, trailing
bytes, unknown tag, flags other than 0 or 1, text that is not UTF-8).
Boot faults include unknown, repeated, missing or out-of-order sections,
storage pairs while storage is unavailable, and a pair for a key the
program did not declare; language counts or lengths outside their bounds;
and a zone with an invalid span, count, order or offset range. The diagnostic
names the section. A program declaring more than 7305 zone days is a
contract error when it is built. A bare result tag 5 is truncated, never a
timer answer with an invented time.
A timeout constant evaluated while compiling fails at that constant; a
computed `Ms(0)` faults when constructed. Invalid timer and interval delays
fault before admission, with their issuing site's path, before a command batch
is published. These diagnostics name the value and rule; `Unlimited`
explicitly requests no timeout.

**Resource limits:** node ids (2³² − 2 live nodes); a store description with
2³² or more cells; any count the template
encoding carries in one byte —
static attributes, children, hole path depth — above 255, or in two bytes —
holes and row handlers — above 65,535;
more follow-up turns of depth 2 or more in one host call than the breadth
backstop allows.
Each is checked before it could wrap. The runtime adds `resource_limit` for
more than 4096 ingress entries raised since it left idle, or a drain
delivering more than 4096 turns for raised entries, and refuses a module of another protocol version
before running it, and a page whose port handlers do not match the
program's declarations before mounting it.
It also raises `contract` for a `value` property applied to a file input,
which `Dom.roc` raises too: the element's current type makes the program's
mistake knowable only where the property is applied.

A port handler is the page's own JavaScript and is contained like a
browser service: a handler that throws or rejects, answers with
something that is not JSON data (a `Map`, a function, a cycle, a NaN), or
answers with something whose reading throws (a getter or a `Proxy` trap,
which run the page's code while the runtime reads the answer) answers
its request `PortFailed(Threw(message))` and releases its entry, an answer that is too large answers
it `PortFailed(TooLarge)`, and a command handler's failure is
reported to the console and the `onPortFault` mount option. A thrown value
whose message cannot itself be read is described as such. None of them
poisons the instance, and none leaves a call unanswered. A value given to a
subscription's `emit` that cannot be read is the emitter's own error, thrown
back to it, as one that is not JSON data is. A command has no result to carry a failure. An app
that must know its message was handled declares a call, whose failure is a
value. A message the app's value nests more than 512 containers deep is
not sent: a call or a subscription is answered `TooDeep` without being
admitted, and a command is written as a refused port service command, which the
runtime reports to the console and `onPortFault` as a command handler's
failure, never poisoning.

**Target:** the diagnostic names the construction path for every contract
error (some messages lack it).

## Boundedness

Every queue, table and buffer that grows with external input has a declared
bound and a declared behaviour at the bound:

| Resource | Bound | At the bound |
|---|---|---|
| Awaited requests in flight | 32 subscriptions and 32 others (one per-program setting) | Typed `Refused` follow-up; a request of a post waits for a slot |
| Posted requests that wait for a slot | 65,536; the host holds the bytes of each and its handles, as for one in flight | `resource_limit` poison naming the site |
| An admitted request kept past its owner, with no timeout (an `Http` or port call with `Unlimited`, a kept job without one) | Its in-flight slot, until its result arrives or the instance is torn down | Nothing retires it: it holds the slot, and its orphan's snapshot, for as long as no result comes |
| Request ids, issued and refused together | U64, from 1 to 2⁵³ − 1, which a JavaScript number holds exactly, and never reused. `Self` follow-ups and the tickets of posts that wait count for themselves from 2⁶³. A host sees only the number of a ticket, from 1 | `resource_limit` poison |
| Follow-up chain depth per host call | 64 | `contract` poison |
| Follow-up turns of depth 1 per host call | One for each request the external turn issued past the in-flight cap, and one for each `Self` it asked for | All run |
| Follow-up turns of depth 2 or more per host call | 64 per in-flight slot, at least 4096 | `resource_limit` poison |
| HTTP timeout, work timeout | 600 s | Capped; typed `Ms(0)` is a contract error, `Unlimited` means none |
| Timer delay / interval period | At most 2,147,483,647 ms; interval at least 1 ms | `contract` before admission and publication; `Timer(0)` remains legal |
| Authored store description | Fewer than 2³² cells | `resource_limit` at construction, before assigning table identities |
| Transfer progress sampler | One latest sample and one timer per request that asks for progress | Reports no more often than the requested interval (floor 16 ms); final, failure, timeout or cancel clears the timer |
| A cancelled job that finishes (`on_cancel: Finish`) | Its timeout, else 600 s after it was performed | Its worker is terminated as at a timeout |
| Worker catalogue | 64 names (a preparation's and its tasks' each count) | `contract` poison |
| Port catalogue | 64 ports, names 1–128 bytes | `contract` poison |
| A port answer or message | `maxPortBytes` (default 4 MiB, at most 64 MiB) | Typed `PortFailed(TooLarge)` |
| Nesting of a port message | 512 containers (each list, set, tuple, record, dictionary and tag with a payload), both ways | The app's call or subscription: typed `TooDeep`, nothing sent or admitted; its command: not sent, reported to the console and `onPortFault`; an answer: typed `Undecodable` |
| Replaceable `Latest` report or `Every` backlog per subscription | 1 (`Latest`) or n ≤ 1024 (`Every(n)`) | `Latest` replaces; `Every` refuses `emit`; reports pinned by occurrences count within ingress |
| `Every` port messages in the ingress queue | 1 per subscription | The next waits for its turn |
| Replaceable reports per source | 1 | A newer report replaces its payload in place |
| Report entries per source | 1 plus entries pinned by queued occurrences | Counted within ingress |
| Report source index | At most the ingress queue | Removed when delivered or cancelled |
| Scheduled report drains | One frame request and one timer | Hidden pages use a microtask instead |
| Wait for a frame | 100 ms | Timer drains |
| Workers per runtime | `maxWorkers` (default: core count, at most 8) | Jobs queue |
| Prepared states | One per worker | The least recently used idle holder's is replaced |
| A worker's linear memory | `maxWorkerBytes` (default 128 MiB), checked after each job | The worker is retired, its state with it |
| A worker's pending `forget` | 10 s | The worker is discarded as lost; no job is lost |
| Queued and running jobs | The in-flight cap | Typed `Refused` follow-up |
| Worker output held by the host | 1 | Previous one freed |
| Staged payloads | 1 | Previous one freed |
| Diagnostic text | 512 bytes | Truncated |
| `dbg` text of one call |4096 bytes of entries;1024 bytes of one entry’s text | Oldest entries dropped and counted; text cut at a code point with full length retained |
| A job’s `dbg` text sent to the page | At most two call buffers, preparation and task | A stopped/lost worker sends none |
| Crypto keys live in one instance | 64, separate typed heap | Typed Refused for another derivation |
| Crypto bytes per operation | maxCryptoBytes, default 8 MiB, at most 64 MiB, combined operands/output tag as stated above | Typed TooLarge before cryptographic work |
| PBKDF2 iterations | maxCryptoIterations, default 1,000,000, at most 10,000,000 | Typed TooLarge |
| Pending or running browser crypto operations | 32, canceled operations included until settled | Typed Refused, no queue |
| File handles live in one instance | 64 | The event's further files are not delivered and are counted in `Received.refused` |
| Bytes one read of a file into the page takes | The read's `max_bytes` (default 8 MiB), at most `maxFileBytes`; reads in flight are bounded by the in-flight cap | Typed `FileFailed(TooLarge)`, unread |
| Bytes one digest reads | `maxFileBytes` (default 256 MiB) | Typed `FileFailed(TooLarge)`, unread |
| Object URLs of one file handle | 16 ranges, revoked with the handle | Typed `FileFailed(TooLarge)` |
| Bytes one job appends to its builders | `maxOutputBytes` (default 256 MiB) | `append!` answers `TooLarge`; the job decides |
| Files one job's answer holds | 16 | Typed `TooManyFiles`; nothing answered; the worker and its prepared state kept |
| Nesting of a worker input or answer | 128 levels (each list, set, dictionary, record, tuple, tag with a payload, and file) | Typed `TooDeep`; nothing sent or answered; the worker and its prepared state kept |
| Page slots for a result's files | The page's free handle slots | A job's result `WorkLost(ResourceLimit)`, a port's answer or message `PortFailed(TooLarge)`, a fetched body `FileFailed(TooLarge)`; nothing minted |
| Handles one job holds at once | 64 (the worker's heap) | `resource_limit` fault of that worker |
| Bytes of one fetched body | `maxFileBytes` (default 256 MiB) | Typed `FileFailed(TooLarge)` |
| Live node ids (rows included) | 2³² − 2 | `resource_limit` poison |
| A table's changes | One earlier row per distinct key its last writing turn wrote, or a whole-rewrite marker | Released before the next writing turn's first modifier or disposal of the holder; unrelated turns retain them, with no time bound |
| Runtime ingress queue | 4096 entries waiting, queued while idle, and 4096 raised since the runtime last left idle: at most 8192 | An idle input at a full waiting budget drains early; at a full raised budget a waiting transition applies and drains, and other overflow is `resource_limit` poison; a drain leaves at most 4096 at idle |
| Transition batches waiting for update | 1 | Inputs queue; a full raised budget forces apply and drain |
| Wait for transition update | 1000 ms | Apply directly and skip animation |
| Transition observation history | Newest 4096 records and 1 MiB encoded type bytes, absolute U64 ordinals | Evicted or oversized records fail observation only; oversized entries clear prior history; exhaustion disables observation, never app progress |
| Live document-key handlers | 32 per instance, structurally outside rows | `contract` at mount naming the site |
| Declared media queries | 32 distinct queries, 1–256 UTF-8 bytes each | `contract` at catalogue construction |
| Boot languages | 1–16 strings, at most 64 UTF-8 bytes each | Default reader retains the first that fit, or `en-US`; invalid injected readers refuse mount and invalid bytes are a named section contract fault |
| Zone table | `zone_days` each side of mount (366 by default, at most 7305); 1–128 offsets | Default probe shortens both ends to fit, retaining mount time; outside the stated span `offset_at` returns `OutsideZone` |
| Zone name | 64 UTF-8 bytes | Unknown or oversized browser name is empty; invalid injected data refuses mount |
| Live observations | One registration per observed element and kind; follows live nodes | Node resource bound; no fixed data-sized cap |
| Leave guards | Live sites contribute a count; one runtime flag and at most one listener | No in-flight slot or refusal; unmount/recovery clear the flag, poisoning retains it |
| Storage-change reports | One replaceable waiting entry per live subscription | New event value replaces the old entry in place |
| Deferred storage-write failures | One replaceable waiting entry per `(subscription, store, key)` per task epoch; one scheduled task | Newer failure replaces the waiting entry in place without poisoning past 4,096 refused writes; cancel drops its pending identities, poison/unmount clear the queue |
| Manual clipboard observation | Last successful text and HTML plus a U64 count per document | Remount resets observation; count exhaustion fails observation only, never the write |
| Paste text | `maxPasteBytes`, 4 MiB by default | `TooLarge`, without staging the string into Wasm |
| Manual scroll history | Newest 4096 performed records per document, weak target identities, cumulative U64 ordinal | Older assertions fail retained-history diagnostics; ordinal exhaustion disables observation, never scrolling |
| Manual native-UI readiness | Live controlled nodes; per-node U64 close count or coalesced toggle mark; 20 s observation deadline | Explicit observation failure, never app poison |
| Manual pointer log | 4096 dispatch records, taken after each input step | `resource_limit` on overflow; production retains no log |
| Spec driver pointers | One mouse/pen gesture or up to 16 touches, without overlap between modes | Step error before input; no such limit on production pointer dispatch |
| Turns one drain delivers for raised entries | 4096; reports that waited for their frame spend none | `resource_limit` poison |
| Payload kinds and element properties | Closed tables with one-byte indices | Unknown wire numbers are contained as `executor` |
| Event policies | Closed table of 32 bits | Unknown fields do not compile; unknown wire bits are contained as `executor` |
| Monitor job history | `history` option (default 128, at most 1024) | Oldest overwritten, counted |
| Monitor retired instances | 16 | Oldest overwritten, counted |
| Monitor per-task figures | 64 names (the catalogue) | Further names under `*` |
| Monitor subscribers | 16 | A further subscribe throws |
| Monitor User Timing entries | 1024 per thread | Its own entries cleared |

Wasm memory growth is an allocator mechanism, not a resource policy. Persistent
columns and free lists must plateau under repeated valid activity; soak runs
assert it.

The engine's probe ([The probe](#the-probe)) keeps no bound on the facts it
records, by design: an instance a host runs never records, and only a
harness starts recording and takes the facts, after every step it runs.

## Testing Architecture

### The `.scm` spec language

`.scm` specs are the platform's Playwright-style test language and the single
source of truth for application-visible behaviour. A spec names a test, an
optional setup (the environment resolved by the parser with stated
defaults, and the files and limits the spec gives the app), and a list
of steps written against the rendered UI:

- **Locators** — `role` (implicit or explicit role plus accessible name),
  `label` (`aria-label`), `text` (the element holding a text node),
  `test-id` (`data-testid`).
- **Actions** — click and real-click, a context menu, fill, change, select an option, check
  and uncheck, submit, focus and blur, navigation and history back/forward,
  and giving the app setup files: `choose-files` in a file input,
  `drop-files` and `paste-files` on an element. A setup file, `(file NAME
  TYPE TEXT [REPEAT])`, is its contents written in the spec, so both runners
  give the app the same bytes: the native runner mints the files' handles in
  its host's heap, and the browser runner chooses them through DevTools or
  carries them in the browser's own drag and clipboard events. A setup
  file's name, type and contents are the spec's input, so every one of
  these steps gives the app exactly the declared name, type and bytes, in
  both runners and on every system. The parser therefore refuses a declaration
  the browser could not carry exactly: a name that is not one file name
  on disk (empty, holding `/` or a NUL byte, `.` or `..`), and a type that
  is not lowercase printable ASCII, which the `File` constructor would
  lowercase or drop. Chrome's chooser would take a chosen
  file's type from the operating system's table of file name extensions,
  which differs between systems (`.log` is `text/x-log` on Linux and has no
  type on macOS; `.bin` is `application/octet-stream` on one and
  `application/macbinary` on the other), so `choose-files` chooses the
  files, written to disk, in an input no page code sees and sets the app's
  input to files made again from them with the declared types, still read
  from disk (`check` holds this: once a chosen file's disk file is removed,
  a read, a slice and a worker's read of it fail), with the `input` and
  `change` events a choice fires; it fails
  if the app's input then holds anything but the declared files. The
  browser's inference of a type from a name is therefore not exercised by
  a spec: no platform code depends on it, since the runtime passes on the
  type the browser gives a file and a built file's `Auto` type is the type
  of the file it starts from.
- **Assertions** — text, value, checked, disabled, attribute presence and
  value, visibility and absence, location, document title, local storage,
  pending effects.
- **Effects** — `stub-http` and `run-effect N` (answer the N-th awaited HTTP
  request or upload with the staged answer, fire a timer, run a worker job,
  or perform an operation on a file, in issue order), `expect-upload N FILE
  START LEN` (the N-th is a pending upload of that range of a setup file),
  `expect-request N` checks selected method, URL, cache, credentials, the
  whole ordered header list as the app gave it, and the body text as sent,
  of the N-th currently pending effect, in issue order. A body is text
  because an HTTP request's always is; `:body` fails on an upload (its body
  is a file range, which `expect-upload` checks), a fetch, and a `GET` or
  `HEAD`, which the runtime sends without one, rather than compare text no
  request sends; `progress-effect N`
  reports exact U64 sending or receiving counts for a current pending
  transfer that requested progress, without retiring it. These two steps
  number the current pending list, including timers, calls and jobs;
  completed or cancelled entries no longer count. `lose-work` and
  `time-out-work` (answer a pending worker job `WorkLost` with a fault class,
  or `Timeout`, without running it), `expect-pending-work`, interval ticks,
  `set-visibility`, `set-online`. A fetch takes the staged `stub-http`
  answer, its body becoming the file. `(max-output-bytes N)` in the setup is
  the runtime's
  `maxOutputBytes`; `(max-paste-bytes N)` likewise sets `maxPasteBytes`.
  `expect-download K NAME TEXT` and `expect-downloads N` read the
  download log. Picker questions use `answer-open` or `answer-save-as`.
  `run-effect` performs a replacement. Fixture edits and permission changes
  use `change-file`, `revoke-file` and `prompt-file`. `expect-file` observes
  an entry's content and `expect-saved K NAME TEXT` observes a committed
  write. `expect-targets N` counts writable handles. The fixture capability
  and inline limit use `save-in-place` and `max-save-bytes`. A file's setup
  form may include `:writable` after its optional repeat count.
- **Ports** — neither runner calls the page's port handlers; port traffic
  is stubbed as HTTP is. A port call shares `run-effect`'s occurrence
  numbering: `expect-port-call N port json` checks its message and
  `answer-port N reply|throw|too-large|timeout` answers it (an answer's JSON
  is delivered as written, so a spec can answer what the app's type does
  not accept). Optional `:bytes ("BASE64" ...)` on a reply or
  `emit-port` supplies byte blocks beside that unchanged JSON. The one Roc
  parser strictly decodes canonical Base64 once and emits the resulting bytes
  for browser replay. Numeric `$bytes` markers still name zero-based blocks;
  neither runner rewrites JSON or infers an attachment from a string. Invalid
  base64, duplicate/unknown fields and attachments on failure answers are hard
  parse errors. Subscriptions are addressed by port: `emit-port`,
  `close-port`, `fail-port` and `expect-port-subscriptions`.
  `expect-port-subscription-arg port K json` checks the one-based K-th
  currently active subscription on that port, retaining no history. Commands are
  logged per document: `expect-port-sent port K json` and
  `expect-port-sends port n`. Replacement is observable in both runners
  through `hold-reports`, `release-reports` and `expect-reports-replaced`;
  real frames and timers are covered by runtime contract tests.
- **Work** — `mark-metrics`, `expect-metric-delta`,
  `expect-metric-delta-at-most`, `expect-updates`, `expect-cleanup`,
  `expect-interval`.

The grammar has **one parser, written in Roc** (`platform/Scm.roc`), which
produces a typed list of steps. Both runners consume it:

- the **native runner** (`SpecRunner.roc`, which the platform bundles: each app's `main.roc` built for `x64musl`, `arm64mac`, `x64mac` or `x64win`) drives
  the engine directly and asserts against the `Dom.roc` model;
- the **browser runner** replays the same steps, emitted as data by the same
  parser, against the real runtime in headless Chrome.

`dbg` is not a step and no step observes it. Both runners print `[dbg] text`
for page code and `[dbg task "name"] text` for a job. Native settle-oracle
reader evaluations are muted. Native output keeps every entry; Chrome keeps
the newest 4096 entry bytes of each call. A preparation prints for every native
job and only when actually prepared in Chrome. A `dbg` reached while constructing
a top-level constant or checking the default mount may print during compilation
instead of a runner invocation; declaration evaluation counts are not guaranteed.

**Both runners implement every step, and the browser is the reference.** A
step means what it does in Chrome; the native runner models that against the
oracle and never defines a meaning of its own. In particular:

- a location an app or spec writes is reported as Chrome serializes it: URL
  input first drops leading/trailing C0 controls and spaces, then removes TAB,
  LF and CR throughout; path, special-query and fragment percent-encode sets
  apply to the remaining bytes. Existing percent escapes are preserved. Empty
  query and fragment delimiters are omitted from the reported location, while
  the runner's existing URL/history strings retain them for document identity.
  The path set is Chrome's as measured, which also encodes `^` and `|`. A
  reference with a scheme (`mailto:`, `tel:`, `https:`) or an authority (`//h`,
  or `\\h` and `/\h`, which Chrome reads so) leaves the app in both runners.
  This bounded same-origin model does not resolve dot segments, normalize
  backslashes or parse hosts, so it refuses what would need them rather than
  report a location Chrome would not: the parser refuses a spec location
  naming another host or holding a backslash or a `.` or `..` segment (plain
  or percent-encoded) in its path, and a link or an app's `Push` or
  `Replace` to such a path fails the step natively, naming what is not
  modelled. Its definition (`Scm.unmodelled_location`,
  `SpecRunner.serialize_reference`) shares no code with the engine's own
  `platform/Url.roc`;
- effects are always manual: HTTP requests, timers and worker jobs wait for
  `run-effect`, which fires a timer, answers an HTTP request with the one
  staged answer, and runs a worker job — in Chrome in a real worker, the step
  waiting for its result turn; natively in a child process the runner
  starts from its own executable on every system, a fresh instance as a
  worker is, which reads the job through a pipe and calls the same entries
  a worker instance calls (`work`, or
  `prepare` and `ask`) and serves the job's hosted effects from the setup
  files' bytes and builders of its own (see [Workers](#workers)), so a task
  that crashes loses only its job, with the crash's fault class, as it does
  in a worker. There is one job path in each runner, whatever the task's
  body does. A job that has not finished after 30 s fails the step in both
  runners. A spec's time is manual: a job's timeout never expires on its
  own — the runtime's manual mode arms no timeout timer — and
  `time-out-work` expires it. A preparation's task runs the same way: the
  native child prepares afresh and asks, which is what keeping a state must
  equal, so a spec observes answers, never whether a worker kept a state.
  Storage reads answer by themselves in the
  following turn, as the runtime answers them. An operation on a file is
  performed on the setup file's bytes: a read or a URL by the native runner
  itself (its URL names the handle and range, so a spec asserts what the
  app does with a URL rather than its text), a digest through its host,
  which computes SHA-256 as WebCrypto does, so both runners give the same
  digest. A job's answer's files come back with their bytes, which the
  runner holds under the handles it mints, so a later read, digest
  or save of them gives the same bytes in both runners. A save is logged by
  both runners in manual mode instead of downloading;
- a click is a real mouse click with the browser's default actions (a
  checkbox toggles and a radio checks, each with `input` and `change`; a
  submit button submits its form if the form's controls are valid; a link
  navigates) unless the dispatched handler's `prevent` policy prevented
  them. Before the default action it delivers `pointermove`, `mousemove`,
  `pointerdown`, `mousedown`, the focus change, `pointerup`, `mouseup` and
  `click`, in that order. A prevented `pointerdown` suppresses `mousedown`,
  `mouseup` and the focus change; `click` still fires. `real-click` differs
  only in failing on a disabled control;
- focus moves as in Chrome, and a text control the user changed gets
  `change` when it loses focus. Engine `REF` commands are applied after
  the batch and raise the same focus events as programmatic focus in
  Chrome, each as a turn. `expect-focused LOC` checks the active element,
  and `expect-no-focus` checks that focus is on the document body;
- `fill` distinguishes typing controls (`text`, `password`, `email`, `search`,
  `tel`, `url`, `number`, `<textarea>`) from assignment controls (`date`,
  `time`, `datetime-local`, `month`, `week`, `color`, `range`). Both runners
  refuse, with one message, a control that cannot hold the exact value:
  a disabled control (its own `disabled`, or a disabled field set's outside its
  first legend, which the oracle models as HTML does), a read-only control
  (typing controls and the five date/time assignment types), and any value the
  browser would reject, rewrite or clamp (not Playwright's browser
  sanitization). On typing controls this rejects text longer than `maxlength`
  in UTF-16 code units, a line break in a single-line control (Chrome types a
  space), CR in a textarea (Chrome types LF) and white space around an email
  address; edits commit `change` on blur. On assignment controls `fill` ignores
  `maxlength`, focuses, assigns, and dispatches `input` then `change` in
  separate turns reading live state (even for same-value or empty-to-empty
  fills), with no duplicate `change` on blur and no user activation; exact
  validators cover calendar/leap-year/ISO-week-53 rules, multi-digit years up
  to `275760-09-13`, `datetime-local` canonicalization, lowercase `#rrggbb`
  (default `#000000`), and `range` canonical integers on the `min`/`value`/`0`
  step base (default `50`). A scripted `change` fails when the control's value
  setter would rewrite the value, using the same exact validators including
  `week` and `datetime-local`. A form submits after the oracle's constraint validation,
  which models `required`, an email control's address and a number
  control's integer value within `min` and `max`, and bars disabled,
  read-only, hidden and button controls as HTML does; natively, a submit
  of a form whose controls carry a constraint the oracle does not model
  (`pattern`, `minlength`, `step`, a URL value, a required radio group,
  and the rest `SpecRunner.unmodelled_constraint` names) fails the step
  rather than guess whether Chrome submits;
- an element behaves as its exact namespace and local name say, as the
  browser's element interfaces do (#225, #246): HTML's `hidden`, `popover`
  and `contenteditable` act only on HTML elements, so an SVG `<g hidden>` is
  drawn and a link inside it takes focus; a link is an HTML `a` with `href`
  or an SVG `a` with `href` or the XLink `href`; `tabindex` makes an HTML,
  SVG or MathML element focusable and no other; controls, dialogs and forms
  are HTML elements of that exact local name; and the implicit roles a
  locator matches are those of HTML elements and of the SVG `a`;
- a navigation to a URL that differs from the current one only in its
  fragment stays in the document; any other mounts the app afresh in a new
  document. History traversal across documents is refused, because a
  browser may restore a cached page rather than mount afresh;
- the parser resolves the spec's environment once: location `/`, local
  storage available with no seeded pairs, online and visible unless a
  setup form says otherwise. Time defaults to 0, seed to 0, languages to
  `["en-US"]` and zone to UTC. `set-online`, `set-visibility` and the current
  clock carry into a later document; its seed is N + k, document k from 0.
  Setting an unchanged connectivity or visibility fact dispatches nothing.

### Drafts, storage events and leaving

Setup forms `session-storage` and `session-storage-unavailable` follow local
storage's seed and availability rules. A seed with an unavailable store is
a spec error. `session-storage-full` and `local-storage-full` make sets fail
with `Quota`, while reads and removals still work; seeding a full store is
allowed. `clipboard-denied` answers each clipboard write `NotAllowed`.
Session storage survives cross-document navigation in the same tab.

`storage-elsewhere`, `storage-elsewhere-removed` and
`storage-elsewhere-cleared` change the model as another document would,
raising a report only for a real change. A clear of nonempty local storage
reports `Missing` to every live key subscription; an empty clear raises
nothing. Chrome uses a second page of the origin, so these are real storage
events. They honour `hold-reports`. Each report retains its event's value,
independent of a later local write.

`paste-text` dispatches a `ClipboardEvent` with a `DataTransfer` and delivers
the text through its declared payload kind. Session assertions are
`expect-session-storage` and `expect-no-session-storage`. Clipboard
assertions are `expect-clipboard`, `expect-clipboard-html` and
`expect-clipboard-writes`. A clipboard write and a `StorageFailed` answer
by themselves in the following turn, as a storage read does, and take no
`run-effect` occurrence number. Clipboard assertions observe successful
writes in the current document rather than reading the OS clipboard; like
download observations they reset on remount. A denied copy changes neither
contents nor count. Exhausting the U64 count fails observation only.

`leave-page URL stay|leave|unasked` alone may leave a guarded, activated
document. `stay` must see a dialog and decline it; `leave` must see a dialog
and accept it; `unasked` must see none. Acceptance mounts the app afresh at
URL. Chrome calls `location.assign` and handles the real beforeunload
dialog; an unexpected or missing dialog fails. A dialog outside this step
fails the step that caused it. Natively any other action, including a
link's click or `navigate`, that would leave while guard and sticky
activation are on fails and names `leave-page`. The walk takes no such
step. Sticky activation follows the parser's activation table and carries
across the supported same-origin document navigations and reloads;
`paste-text`, the three storage-elsewhere steps and `leave-page` grant none.
A fresh tab starts false. The native model preserves this browser fact,
separately from a new document's reset CloseWatcher cancellation allowance.

Activation does not all reset on a new document. A plain-HTML Chrome
contract verifies
new document identity, expired transient activation, retained sticky
activation and the later real leave dialog. It agrees with the
[upstream same-origin activation test](https://github.com/web-platform-tests/wpt/blob/master/html/user-activation/navigate-to-sameorigin.html)
and the [proposed HTML carry-over rules](https://github.com/whatwg/html/pull/11454).
No browser state is patched to make a spec pass; cross-origin navigation,
redirects and cross-document history traversal remain outside the runners'
supported app navigation.

### Manual clock and document facts

`initial-time` and `set-time` accept I64 milliseconds or exactly
`YYYY-MM-DDTHH:MM:SS[.sss]Z` UTC text with a valid calendar date. `advance-time`
takes a nonnegative U64 duration and rejects an I64 overflow. These clock
steps deliver nothing and fire no timer. `run-effect` and `tick-interval`
use the clock as it stands; timer order is issue order, never time order.

`(seed N)` takes a U128; each new document uses the next checked value.
`(primary-modifier ctrl|meta)` names the system's shortcut modifier, `ctrl`
by default; both runners resolve primary chords with it and the Chrome
replay installs it as the `primaryModifier()` reader.
`(languages TAG ...)` supplies one to sixteen strings of at most 64 UTF-8
bytes. `(time-zone NAME MINUTES (AT MINUTES) ...)` gives a first offset
from the start of I64 time and ascending changes, true over all I64 time.
The parser owns these bounds, UTC parsing and cross-form checks. Replay
installs them through the ordinary readers, not CDP overrides or a global
Date patch. Walks advance the clock by a second to a day, sometimes backwards;
an interval tick advances it by that period before firing.

### Transition assertions

`(expect-transitions N)` checks the absolute number of applied marked batches
in the document; `(expect-transition K TYPE ...)` checks the exact ordered
types of the one-based K-th batch. Both runners decode independently and
retain the bounded history described above. An assertion of an overwritten
or oversized record fails with a retained-history diagnostic. Manual Chrome
replay skips animations after update and waits for `idle()` before another
step. The runtime contract tests exercise real snapshots and input during
animation; specs assert engine intent and final DOM.

### Native UI and scrolling steps

`(dismiss)` is Escape down and up at current focus, honoring key prevention,
CloseWatcher cancellation and native dialog/auto-popover dismissal.
`(expect-shown LOC hidden|open|modal|popover)` tests live shown state rather
than document presence, of an HTML `dialog` or an HTML element with `popover`.
On any other element it fails in both runners, as `expect-checked` does on an
element that is not an HTML `input`, `expect-disabled` on one that is not an
HTML form control, option, option group or field set, and `expect-value` on
one that is not an HTML `input`, `textarea`, `select`, `option` or `button`:
an element without that state has no default reading. Actions refuse hidden dialog/popover descendants,
elements outside the top modal, and elements the browser does not draw: an
HTML element inside SVG outside `foreignObject` or inside MathML outside a
token element, and the child of an SVG element that draws none (the rule
is `SpecRunner.drawn`, measured in Chrome; an open modal dialog or shown
popover is drawn anywhere); observations may read inert background.
Tab skips inert elements. The driver settles native callbacks after mount
and each step with the bounded passive observation described above.

`(expect-scroll K LOC into-view|to)` checks the K-th performed explicit
scroll command, with one-based U64 ordinals; `(expect-scrolls N)` checks the
absolute U64 count in this document. The manual history retains 4096 newest
commands and element identity, never reused node ids; an overwritten
ordinal fails. JSON carries these counts as decimal strings to retain U64
precision. No geometry, final offset or animation completion is asserted.

`Scm` supplies one explicit activation classification for every step, shared
by both runners. Actual clicks (including check/uncheck only when clicking),
nonempty fill on typing controls, press except Escape, mouse/pen down and touch
up grant activation. Disabled/no-op clicks, empty fill, assignment-control fill,
pointer move/cancel, mouse/pen up and scripted change/select/submit/focus do
not. Close cancellation follows HTML's close watcher manager: a new document
starts with `allowed_groups = 1`, `next_interaction_allows_new_group = False`
and `history_action_activation = False`; opening a modal dialog establishes a
close watcher and arms `next_interaction_allows_new_group`; an activating step
increments `allowed_groups` only while armed (disarming it) and grants
`history_action_activation`; Escape honors a prevented `cancel` only while
`groups.len() < allowed_groups` and `history_action_activation` holds,
decrementing `allowed_groups` (down to 1) and consuming
`history_action_activation`. Sticky activation
for a leave guard is separate: it starts false in a fresh tab and is retained
across the supported same-origin document navigations and reloads. Existing
same-document history traversal preserves it too; cross-document history
traversal remains unsupported by the runners. It is
not consumed by a prevented cancel. Native callbacks preserve each task source's order
and toggle coalescing without promising cross-source ordering.

### Layout and media steps

`initial-media "QUERY" BOOL` in setup provides a declared query's boot
value; absent values default false. `set-media "QUERY" BOOL` changes its
subscription reports, refusing an undeclared query. `report-size LOC WIDTH
HEIGHT` and `report-seen LOC yes|no [PERMILLE]` inject the same facts into
both runners and fail without a matching observation. Real observer timing
and geometry belong in Chrome contracts. `expect-observed N` checks the
live gauge; `expect-media-subscriptions "QUERY" N` checks its subscriptions.

`scroll LOC TOP LEFT` is a report step and a real scroll in Chrome. It
fails if the browser cannot reach the exact requested position, or if the
resulting turn leaves it elsewhere. A scroll to the current position raises
nothing. Typed scroll, size, seen and media honor report holds and grant no
activation. An ordinary text-kind scroll remains an occurrence: it drains
earlier reports even inside a hold, rather than acquiring paced delivery
from the spec form.

On an element with a scroll handler (typed or text), `ScrollTo` with
`Start`, `Px` or `Keep` updates the oracle's offsets and raises the report
at the end of the step if they changed. Chrome waits a frame for the real
event and checks the same position; use Instant for a deterministic command,
since Smooth or CSS-smooth Auto may still be intermediate then. `End` on a
handled scroller and `ScrollIntoView` inside one fail in both runners: their
landing position needs layout the oracle lacks. Chrome also fails any step
that changed a handled scroller without a scroll step or modelled command,
including focus, click or drawing that moved its scrollbar. It names the
element and directs the spec to scroll first. Natively that mistake can
pass, because there is no layout to reveal it; the Chrome run proves it.

### Pointer steps

`pointer-down LOC` accepts `:at X Y`, `:button main|middle|secondary`,
`:pointer mouse|pen|touch`, `:id N` and `:modifiers (shift ctrl alt meta)`.
`pointer-move LOC` and `pointer-up LOC` accept `:at X Y` and `:id N`;
`pointer-cancel` accepts `:id N` and only a touch pointer. Down defaults
to main, mouse and no modifiers, with id 1 for mouse or 2 for pen and
touch. Move and up default to id 1, and cancel to id 2; they never guess
the current pointer. Mouse always uses id 1 and nonmouse pointers cannot
use that id. A pointer already down, an up or cancel for one not down,
or a cancel for a nontouch pointer is a step error. A buttonless mouse
move is allowed.

The automation channel supports only one active non-touch press, mouse or
pen. Overlapping mouse/pen presses share a compatibility-mouse target in
Chrome, so both runners reject a second non-touch gesture before input.
Touch and non-touch gestures also share compatibility-mouse state, so
they cannot overlap in a spec. The driver supports either one mouse/pen
gesture or up to 16 touch pointers. A 17th touch fails before input, as
the browser driver refuses it and can otherwise leave its input state
incoherent. Replay maps full U32 local aliases to small reusable driver
contact slots; it never wraps the aliases. Browser-assigned pointer ids
are separate. These bounds apply to the spec driver, not production input.

Ids track active pointers, not persistent objects. Native nonmouse ids
are the spec's names; Chrome assigns its own and replay maps them back
only when checking the pointer log. App logic can compare active ids;
specs must not assert the browser's numeric choices.

`X Y` are integer percentages, 0–100, of the nearest nonempty zone at or
above LOC. Without `:at`, a zone's centre is 50 50 and an element in no
zone is outside. LOC inside another element's zone requires `:at` in
that zone, because the oracle cannot locate its centre. Chrome computes
the point from the zone's box and checks that its hit test finds LOC or
a descendant with the same nearest zone. A nested zone covering the
point, a box without positive area or another hit fails the step rather
than changing the target. Its logged fraction must equal `X × 100` and
`Y × 100` exactly.

A click's pointer sequence follows the same centre rule only when it
reaches a pointer-kind handler. A click that reaches none is unaffected
by its zones. A paced pointer move is a report step, released at the end
of the step unless held; an up first delivers its waiting moves.

The native model keeps each pointer's buttons, down target and capture
target. Capture retargets events but not the zone beneath the point.
Touch captures implicitly. Mouse and pen produce compatibility mouse
events and focus; a main-button up produces click, while a nonmain up
produces auxclick. A single-contact touch tap produces mousemove, mousedown, mouseup and
click after its up; preventing its down suppresses those compatibility
mouse events while click still occurs. A touch that moved produces none.
Once a touch set has contained multiple contacts, none of its releases
produces compatibility mouse events or click; this state ends only when
the last contact ends. Chrome checks `touch-action:none` before a touch
down. An unchanged logical touch move fails in
both runners, and Chrome also refuses physical movement within its tap
slop, which the oracle's layout-free model cannot measure.

An up's click targets the capturing element, or the nearest common
ancestor of the pressed and released elements without capture. If the
up's turn removes or moves the pressed element or any ancestor, mouseup
instead targets the old parent of the detached node and no click follows.
`MOVE` counts because insertion removes and reinserts the node. The
oracle records detach history and checks only the pressed ancestor path;
it retains no earlier DOM and scans no whole tree.

The browser's automation API cancels all active touches together. To
preserve the meaning of `pointer-cancel :id`, both runners refuse it when
more than one touch is active; they never cancel unnamed pointers or
fabricate a per-pointer event. Cross-document navigation with a pointer
down is also a step error, since a physical press can outlive the old
document while the native browser model starts afresh. Same-document
navigation keeps the gesture.

Manual pointer logs hold at most 4096 records and are taken and cleared
after each input step. Overflow is `resource_limit`, never silent loss;
each document starts with an empty log. Walks drive complete pointer
gestures over live zones, ending with up or a supported cancel.

### Grammar boundaries

There are no native-only or Chrome-only steps. Hover is outside the grammar:
neither runner delivers `pointerover`, `pointerout`, `pointerenter`,
`pointerleave` or their four mouse counterparts. The browser replay stops
them at `window` before the app loads. Which element is under the cursor
after layout shifts needs layout the oracle lacks, and Chrome can raise
these events without a step. Contract tests cover their dispatch, and an
author can test a hover handler as a pure function.

A pointer step never raises `contextmenu`. Chromium sends it on press on
Mac/Linux and release on Windows, so no place in a gesture has one portable
meaning; the placement follows
[Chromium's mouse-up implementation](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/third_party/blink/renderer/core/frame/web_frame_widget_impl.cc).
Replay stops the browser's own at the window and prevents its default menu.
The event is instead its own step, `(context-menu LOC)`: one bubbling
`contextmenu` at the element, carrying the text kind's empty payload, with
no pointer, mouse or focus event and never a browser menu, whatever the
handler's policy. Replay dispatches it; the native runner delivers it to the
nearest handler as any bubbling event. A spec that wants the press writes
it around the step, so the order is the spec's on every system. A disabled
control fails the step in both runners, since which mouse events reach one
is not stable across Chrome versions. It grants no activation, as a
dispatched event does not.

`gotpointercapture` and `lostpointercapture` are likewise outside the
spec grammar: its capture model drives the four pointer events above and
their stated mouse and focus followers, rather than capture lifecycle
callbacks. Replay filters them; production generic dispatch remains
available and contract-tested.

### Keyboard steps

`(press LOC "Shift+ArrowDown")` focuses the locator, then raises keydown
and keyup. If keydown navigates, the driver waits for the new document
to load and mount before releasing the key there; both phases require
physical browser evidence. `(press "Escape")` instead uses the current
focus or body. Prefixes
are `Control`, `Alt`, `Shift` and `Meta`, with exact modifiers. There is no
platform-dependent `ControlOrMeta`: a spec presses the exact keys, and
`(primary-modifier meta)` says which of them an app's primary chords hear. One US-key table in `Scm.roc` supplies
key, code and modifiers to both runners through the emitted JSON. It
contains printable ASCII, Enter, Escape, Tab, Space, Backspace, Delete,
arrows, Home, End, PageUp, PageDown and F1–F12. Write `Shift+?` and
`Shift+A`; `?`, `A` without Shift and `Shift+a` are parse errors.

Unprevented Tab follows positive tabindex then DOM order, skipping disabled,
hidden and inert elements. Enter activates a button or link and supports implicit
form submission. Enter on a file or color input clicks that control instead
of submitting; the chooser UI is outside the DOM model, as for a mouse click.
Ctrl or Meta suppresses button, file/color and implicit-form activation;
Alt and Shift retain it. Space activates buttons, checkboxes and radios on
keyup, including with modifiers, only while the original pressed control
still holds focus and its pressed ancestry has not been detached.
Escape performs native dialog and auto-popover dismissal unless prevented;
function keys and caret-only movement have no modelled change.
Modified Enter on a link has platform-dependent navigation, download or
new-context defaults. Both runners refuse it unless the app prevented the
default, for any Ctrl, Alt, Shift or Meta modifier. Plain Enter remains
supported. The model does not type text or keep a caret, with one
exception that needs neither: plain Enter in a textarea, unprevented, is its
line break. The step first puts the caret at the end of the value (replay
moves it there, as a user would with Ctrl+End, wherever a click left it),
so the value gains `"\n"` at the end with one `input`, as `fill` delivers
it, and `change` on blur as for any typed text. A read-only textarea, a
line the `maxlength` cannot hold and a keydown turn that moves focus away
fail the step, as `fill` refuses, instead of guessing what the browser does
with them; Chrome checks the value it actually took. Modelling the line is
chosen over an opt-in such as `:allow-default`, which would let the browser
act where the oracle cannot follow, so a later `expect-value` would mean
something in Chrome only. Both runners
refuse an unprevented default they cannot model: printable keys or Space without
Ctrl/Meta, Backspace/Delete and Ctrl/Meta+A/C/V/X/Y/Z in text entry; Enter
with any modifier in a textarea, whose effect varies by system; Enter in
contenteditable; arrows, Home, End and PageUp/PageDown in
selects, radios and number, range, date, time, month, week or datetime-local
inputs. These key/control rules and their input-type selectors are data in
`Scm.roc`, emitted once for Chrome rather than restated there. A prevented
key is allowed. Use `fill` to enter text. Composition remains a runtime contract
test, not a spec step. Escape grants no user activation.

Inputs no runner implements — composition and custom events — are not
part of the grammar: IME composition is covered by the runtime's
contract tests. An unknown step
is a hard parse error in both runners, and neither runner may weaken a step;
it fails.

An `expect-absent` names a locator that another step of the same spec requires
to match, or says `:never-drawn`; the parser rejects any other, so a misspelt or
renamed locator fails at parse instead of passing. A marker on an anchored
locator is also a parse error. Locators are compared exactly as written. Suite validation also requires a
positive observation of every family-marked subject somewhere in that app's
complete spec suite. It runs before filtering or emission, so selecting one
story cannot hide missing spelling evidence. A subject never positively drawn,
written, run or started anywhere needs no vacuous negative assertion. The
runner's explicit suite-check mode checks syntax and this evidence without
mounting an engine; parser failures retain their parse classification.

Names in negative and zero-count assertions need evidence before a runner
can trust their spelling. The program's declarations are the first authority
for ports (including their kind), worker tasks and media queries. Negative
storage assertions may instead use that spec's seeded or positively observed
key in the same store; setting local storage from another document establishes
that key too, while removal and clear do not.

Names with no declaration must be shown elsewhere in the same spec, before
or after the negative: `expect-attr` or `expect-has-attr` shows an attribute
name on any locator; a positive cleanup count shows a cleanup name; a
positive interval count or `tick-interval` shows a period. Otherwise the
negative carries its family marker: `:never-written`, `:never-runs` or
`:never-started`. A marker on an anchored subject is an error. These markers
establish the per-spec negative form, with suite-wide positive spelling evidence
as for `:never-drawn`; they never change an operation's runner meaning. One exhaustive `Scm.evidence` classifies every operation,
and the locator query and declaration preflight consume its projections.
Setup has its own exhaustive classification and retains its source position.

`expect-has-attr`, `expect-attr` and `expect-no-attr` share the same present
reading in both runners, including present-empty text. Live property readings
are always present: `disabled`, and `checked` or `value` on their applicable
controls. Presence assertions on those readings are vacuous; use the dedicated
value/state assertions. The parser refuses their spellings in `expect-no-attr`
and directs the author to those assertions. Ordinary attribute values retain
the exact text the app wrote, and an ordinary attribute is named by its exact
local name in no namespace: `TITLE` is not `title`, and `xlink:href` is the
attribute with that local name, never the XLink-namespaced `href`. Chrome
reads it with `getAttributeNS(null, name)`, since `getAttribute` would fold
case on an HTML element and match a qualified name.

Coverage is checked: the native runner's step dispatch is an
exhaustive `match`, and `check` compares the browser runner's handler table
with the parser's form tables (`replay.mjs --check-grammar`).

### The `Dom.roc` oracle

`Dom.roc` decodes the command stream into a small DOM model, independently of
the engine: it shares no code with `Core.roc`. Every native assertion reads
that model, never engine state. It mirrors the runtime's delegated dispatch
(nearest handler, then nearest engine id) and decodes effect commands in
stream order, partitioning marked batches into early no-node effects and
node effects after the DOM, as the runtime does. Thus specs can model a
browser — location and history, title, storage, pending requests, live subscriptions — driven only by what the engine
emitted. Because the oracle sees only the wire, a spec that passes natively
exercises the same protocol the browser runtime consumes.

The oracle's configured document renderer also writes the prerendered first
page, independently of `Core.roc`. **Target:** the same walk emits bounded
reserved node/child annotations and explicit row-hole/scaffold facts for
whole-frame binding. Independent parser/browser contracts and authored-tree
controls check renderer and binding mistakes. They do not add a runtime digest,
a JavaScript reactive model or browser-dependent identity.

### Work assertions

Work assertions read the engine's own counters. The engine keeps them as plain
fields of one record in its turn accumulator — commands emitted by opcode, and
the named counters below — and the effect counters in its effect table, so
counting never allocates, and returns them with every host call as the work
record (Appendix B). Both runners read that record: natively through the
program's call results, in Chrome through the `metric` export and
`workRecord()`. The native runner also checks, at every work step, that the
per-opcode counters agree with the commands the `Dom.roc` oracle decoded (and
the issued and cancelled effect counters with its `SERVICE_FX` and `CANCEL` commands),
and the walks and the effect-channel fuzz target check it after every batch. A
metric name not in this table is a parse error. What an instance retains has no
metric: soak plateaus assert it.

| Step or metric | Definition |
|---|---|
| `mark-metrics` | Snapshot every counter |
| `expect-reports-replaced n` | Waiting reports replaced in this document, read from the runner's ingress model or the runtime's manual count; separate from engine work counters |
| `rows_created` | `INST` commands that create a row: rows created by mount, by an `each` reconciliation or by a table view's window |
| `rows_removed` | Rows a reconciliation removed and rows that left a table view's window (a row disposed with its whole site is a disposed scope, not a removed row) |
| `rows_reused` | Old rows an `each` reconciliation kept. A reconciliation whose list is equal to the old one (nothing created, removed, moved or changed) counts nothing, and a view, which compares no list, counts none |
| `rows_updated` | Rows kept whose content was written: a row of an `each` site whose item changed, and a row a view draws before and after the turn whose row in the table was written. With `rows_created`, `rows_removed` and `rows_moved` it says exactly what a turn did to the rows a view draws |
| `rows_moved` | `MOVE` commands |
| `branches_filled` | `INST` commands that fill in a branch of a row from its template ([A branch in a row](engine/design.md#a-branch-in-a-row)). With `rows_created` they are all the `INST` commands |
| `view_transitions` | Host-call batches marked for transition, regardless of browser support or deployment choice; never mount |
| `create_element`, `bind_event` | `ELEM` and `LISTEN` commands |
| `set_metadata` | Title writes observed in the Web adapter |
| `set_text` | `SETTEXT` and `TEXT` commands |
| `set_value`, `set_checked` | Control state the engine set: `PROP` and `HPROP` for the `value` / `checked` rows, and `INST` property holes of those rows |
| `patches_emitted` | DOM commands (opcodes 1–12 and `PROP`/`HPROP`, 21–22) |
| `derived_calls_into_roc` | Signal reads the engine makes to propagate, one for each call of a signal's reader however many signals it combines (a `map2`, a record of signals or an interpolated text is one). At mount: each hole, a text, attribute, property or reference given as a signal, even one that reads nothing (a key handler's keymap is a property hole, read once as its element is built, though a constant keymap reads no layer); a literal is not a hole, and the authoring API makes a constant text, attribute or property one, the condition of a `when`, the value of a `switch`, the key of a `remount_on`, a placeholder's readiness, the input of a `derive` or a `resource`, the list of an `each`, the watched value of every effect site (`watch_changes` and `on_post` included, though they issue nothing then) and the value of a `guard_leave`. In a pass, each of those again where its signature meets what the pass carries, and each hole a browser echo marked; a placeholder's readiness again on its activation. A row created by a mount, a reconciliation or a view's window: each varying hole of its template once (a constant property, a handler and a nested site's anchor count none; the nested site counts its own). A kept row marked by the turn: each of its live holes that reads what marked it (the row, an outer layer or its selection), and a hole a browser echo marked. A cleanup's value when its scope is disposed. A table view: each read of its query or its window (both at mount; in a pass, each whose signature meets what the pass carries) and each row it places with the query's `keep` and `sort`, one for the pair: every row of the table at mount and for a rebuild (missed writes, a whole rewrite, changes large next to the table), one for each side of a written key it absorbs on which the row exists (two for an update, one for an insert or a removal), and every row of the table again when the query changed to an unequal value. Not counted: an `each` site's key function, key and item comparisons, the per-row value of a keyed selection, handlers, decisions and their readings (`handle_by`, `react_by`), plans, reactions, reducers, `pending` and `resolve`, a `keep_current` orphan's question, a table view's comparisons, and the settle check, whose pass runs on a copy whose counters are dropped |
| `readers_tested` | Readers a pass went over to find those a write reaches. In a block, and in the holes of a row's template, those are all of its readers when it has 32 or fewer or a scan costs less, and otherwise the readers its index names ([The index of a block's readers](engine/design.md#the-index-of-a-blocks-readers)). When a write concerns several bits, the positions merged count as well, once each time they are gone over, so a costly merge shows. A settled row adds its nested sites when it enters them, and a site whose keyed selection changed adds the template holes it goes over to find the selections. It counts what the engine looked at, and `derived_calls_into_roc` what it then evaluated. A mount, and a site with no row to settle, add none |
| `scopes_created` / `scopes_disposed` | Scopes mounted / disposed: `when` and `switch` branches, `remount_on` bodies, and the rows of `each` and table view sites |
| `dirty_source_roots` | What a turn wrote: one for each cell, and one for each layer when its readers are refreshed, whether its site started the pass, joined it or was reached by the walk after it (a layer disposed before then counts none; a `resource` answer that folds to an equal value writes none, and a decision that returns no write counts nothing) |
| `each_key_hashes` / `each_key_compares` | Keys hashed and full-key comparisons made by keyed reconciliation (lookups and inserts; a key hashed for a lookup is not hashed again to insert it, and a removal uses the stored hash) |
| `effects_progress` | Delivered transfer reports, including those withheld by `keep_current`, excluding replacements; the request remains in flight and the final-delivery counter is unchanged |
| `effects_issued`, `effects_delivered`, `effects_stale`, `effects_refused`, `effects_cancelled`, `effects_reparented`, `effects_skipped`, `effects_waited`, `effects_dropped` | The engine's effect counters (The Effect Channel, "Counters", which states the law they keep): awaited requests issued (one `SERVICE_FX` or `SERVICE_SEND` each); results, subscription messages and follow-ups delivered to a site that holds their id (including withheld keep_current results); stale results, dropped follow-ups and unresolved reference commands; requests refused without being admitted (at the in-flight cap, and the engine-local refusals); requests cancelled (one `CANCEL` each); adoptions of an orphan by a surviving ancestor; reparented writes skipped because their state was retired; and posted requests that waited for a slot, and those given up while they waited |
| `expect-updates loc n` | The located element's creation plus every later `ATTR`, `HATTR`, `SETTEXT` or `TEXT` that wrote it or a text node directly inside it, and `PROP`/`HPROP` whose row claims an attribute; natively from the oracle, in Chrome from a MutationObserver of the mirrored attributes |
| `expect-interval ms n` | Live `INTERVAL` subscriptions with period `ms` |
| `tick-interval ms` | Deliver `Fired(current_clock)` to every live interval with period `ms`; a step with none live fails. `tick-interval-if-active` is a no-op when none is live |
| `expect-cleanup name n` | Runs of `on_cleanup` sites named `name` |
| `expect-files n` | File handles live in the app's instance after the last call: natively from the native host's heap, in Chrome from `metric(6)` |

The browser runner holds intervals for `tick-interval` (they never fire on
their own during a replay) and drives `set-online` and `set-visibility`
through the runtime's `environment` readers. It dispatches the browser's
own events only when the value changes, exercising the real listeners.
`local-storage-unavailable` makes `window.localStorage` throw before the app
loads; seeding storage in the same setup is a spec error in both runners.

### Decisions as functions

A decision is a pure function, so a transition is tested by a top-level
`expect` with no engine and no browser: `store.after(writes)` applies a list
to the store's starting storage in order, as a turn does, and
`read(cell)` reads a cell of the result. Each `after` is one
pure turn. Generated modifiers start a written table's record before its
first modifier, and retain its first earlier row per key across the list.
The turn rearms exactly its written table cells; unrelated tables keep their
last writing turn's record. `read(table).inverse()` describes that retained
turn. A table read from one `Store` value and handed to a cell in a turn of
another is a whole rewrite, even when the two values come from one store and
the table carries the count the turn starts from: two values taken up from
one store are two histories, and only the table a modifier received is the
cell's own. The existing exact write-set words select only written cell IDs through
an immutable index of generated table callbacks, built once with the store.
A turn never scans all table descriptors, unrelated rows or change records.
Reclaiming a written table's preceding record remains
O(J_previous), as in a live turn. A component's
operations on its own type are tested the same way. This is the check that
sees a transition that left out a reset or wrote the wrong cell of the right
type, which no propagation check can.

### The reference semantics

What a turn means is stated twice: in prose here, and as an executable
reference in Roc, the turn kernel under `fuzz/turns`. It holds programs as
data, the reference (the page from scratch, and a turn as "apply the
event's writes, then render again": a local state lives exactly while its
identity is live, and one event's writes compose in order) and, separately,
a second specification of the work a turn may do (which readers it must
evaluate, what each must see, which texts it sets and which scopes it
creates). Beside them is the incremental algorithm this document describes,
with one known-bad variant for each ordering and identity gap a turn can
open; the algorithms are what is checked, never a reference. The kernel
imports nothing of the engine or the platform, so it shares no code with
what it checks.

The `turns` target is a `Model.Machine` that mounts a program and clicks
its buttons; after every step the algorithm must keep every rule against
the reference and the second specification. Its top-level `expect`s search
every click sequence of hand-written programs and of the first programs of
a tiny generated world, at an exact and an aliasing signature abstraction,
and kill every known-bad variant as a mutant of the machine; under a
fuzzer, programs decode from bytes by the kernel's generator.

The engine and the value and count models inside the `structure` target
are held to the same kernel. Its `Translation` makes a kernel program of a
generated tree, and the trees of `fuzz/structure/trees.txt` become traces
the kernel writes when the target is tested: the page after each click with
the evaluations the turn must make, and for each known-bad variant the
traces it gets wrong. The target's `expect`s hold its value model and count
model to those traces, every known-bad trace rejected at the step the
kernel rejects it (by the value model, or, for a trace whose page is right
and whose work is not, by the count model), and its fixed examples run the
same trees through the engine. A table's changes and its table views have
no separate reference: `fuzz/table-changes` and `fuzz/view-follow` each
hold `TableCore`, the generated modifier and `View` to a model of their
own, and search every session of a small world under `roc test` beside
their fuzzed sessions. When the engine and a reference disagree, the
reference decides, unless this document says otherwise; a disagreement
between a reference and this document is a design change, made here first
and then in the reference, in one change. Every check runs in CI with the
fuzz targets' `expect`s and fixed examples.

### The probe

The command stream says what a turn emitted; the probe says what the engine
holds and what a turn did, so a harness can check rules the commands cannot
show. It is two functions of `Core` beside `Core.settled`, for test
platforms and harnesses only; nothing an app can name reaches it.

- `Core.probe_tree` describes the site tree as it is stored, in document
  order: each site's kind, its layer, whether it waits for a pass, the
  signal it reads itself and the cap it was mounted under; each block's
  reported reads, each hole's mask and last value, and each child with the
  reads its parent tests a pass against; each drawn row with the marks a
  pass may give it and the reads its nested sites are tested against; the
  node ids every site and row holds, the request ids each effect site owns
  and the orphans each site adopted; and the node id allocator, the
  follow-ups waiting and the requests in flight. A table view's keys,
  window and version are not facts: the settle check already compares its
  drawn rows with its window and its view with one built from scratch.
  Like the settle check, it asks a copy of the tree that is then dropped
  (`Describe`).
- `Core.probe_start` and `Core.probe_take` record what turns do: the start
  of each turn; the pass that settles it, from the root for cells or from
  the site of its outermost written layer (or of an asynchronous layer an
  answer changed); each waiting layer that joins it or that the walk after
  it reaches; each call into a child or a drawn row; each hole and row hole
  evaluated, with the mask that woke it and whether it kept its value; each
  `derive` input read and each branch decided; and each site mounted in a
  turn, with what it reads as mounted and what its static reads give.

The rule for a fact: a stored fact is read from the storage a pass tests,
never kept or recomputed beside it, and an event fact is noted at the call
it names, beside the counter that call bumps. So a fact cannot be right
while the engine is wrong about the thing the fact describes.

The probe is observation ([Observation](#observation)): the engine writes
facts and never reads one back, so recording changes no command, no counter
and no scheduling. An instance a host runs never starts recording: a note
then costs a test of one tag and allocates nothing, and a fact that costs
work to build (a static read mask) is built only while recording. Only a
harness starts recording and only a harness takes the facts, which is why
what the engine keeps between two takes needs no bound of its own: it grows
with the turns the harness runs between takes, and the harness takes them
after every step. The structure target and the effect-channel target read
it after every step; what each requires of it is below.

### Fuzzing, walks, soak and contract tests

Each kind of test lives where its subject does. An app's behaviour is its
`.scm` specs, beside it. The engine's behaviour over long sessions of real
apps is the spec runner's walk, run by the repository's scripts over every
app's ordinary `main.roc`. The engine's rules over generated programs are
the platform's roc-star targets, under `fuzz/` and beside the test apps.
An example's own pure logic may have roc-star targets of its own, which
know nothing of the platform.

- **The platform's roc-star targets** (`fuzz/`, and `fuzz-<subject>.roc`
  beside the effect-channel and controls test apps; roc-star apps on the
  engine package) decode arbitrary bytes into valid programs and check the
  engine against a reference model: keyed reconciliation, tables and their
  views (`fuzz/table-view`: generated keyed writes, whole rewrites, many
  writes in one event, changes of query and window, and events that write
  several of them at once, against a model that filters and sorts the
  table from scratch and takes each view from the window before an event
  to the window after it in one change), the effect channel (below),
  generated site trees (below), guard sites checked against whether any
  live guard reads true, and the spec, wire and port formats. Every target
  that drives the engine runs the settle check after every step. Their
  oracles, not their inputs, carry the value.
- **Generated block readers** (`fuzz/block-readers`) read any of five cells,
  which lie in two cell words of a read signature (words 0 and 1, separated by
  64 unread cells; `engine/Readers.roc` tests cover the remaining words), and
  the scope they are
  drawn in, in a block and in the rows of a table view, where some also read
  whether their row is the one picked. Each page is mounted twice, once with forty more readers of a cell
  that nothing writes, so one block tests its readers and the other finds
  them in its index. Every turn must draw the same bytes and evaluate as
  many closures on both, after another row is picked and after a popover's
  report is refused as well.
- **Generated edits** (`fuzz/edited-fields`) type into fields paired with their
  edit event: two on one cell, one on a state that comes and goes, and two in
  each row of a table whose places are used again. The app stores, trims,
  replaces or refuses each text. After every turn each field must show what
  the app holds, also when a second edit was sent before the first was
  answered.
- **Generated structure** (`fuzz/structure`) decodes bytes into a site tree
  over every site kind, bounded in depth and size, and a session of clicks
  and timer and worker-job answers over it, so the settle check meets
  nestings no fixed app contains. When every write goes to the root state,
  the page is a function of that state, and after every step it must equal a
  fresh mount started at it. The settle check sees where a turn ends, not
  what it emitted on the way, so the target also holds each turn to what a
  reader may see. One click may write two layers, and a generated reader
  shows a layer, a `derive` of it and a second layer together, in a text
  and in a `watch`'s title: a turn may write a node once, never a node it
  created, and a title must name a derived value that follows its layer. A
  reader evaluated between two of an event's writes breaks one of these.
  The generator stays monomorphic by nesting layers a fixed number deep: a
  generator recursing through `state` would need polymorphic recursion.

  The target's valued modes check the page against a **value model**
  (`fuzz/structure/Reference.roc`), which imports nothing of the platform:
  the page drawn from scratch for the tree and the local states alive, and
  a click as "apply every write of the handler, in order, then draw again",
  where a local state is carried exactly when its structural identity (its
  path of child positions, branches taken and row keys) is drawn before and
  after. Every state is written there, resources issue nothing and the
  session only clicks. After every click the engine's page must hold the
  model's elements in the same order, each with the same attributes,
  properties, texts and events with their policies, and offer as
  many click candidates as the model has buttons. That comparison sees a
  kept scope whose state started again, a state carried across a removal,
  a structural reader that settled on one new value beside one old one, and
  a value that a template put into the wrong element or left old in a kept
  row.
  Structural readers may follow two values at once, rows keep their key
  while their item changes and keys leave and come back, derived values
  include one that maps two inputs to one, and the decoder is biased toward
  one shape bytes rarely build: a button writing an outer and an inner
  state with a reader of both below, one of them through a derived value,
  holding state. A pure tally of the seeded series (clicks writing two
  states one structural reader follows, of those some through a derived
  value, clicks disposing a state not at its start, rows drawn again after
  a removal, kept rows whose item changed) is held by `expect`s to minimum
  shares of its clicks, set at about half the shares at which the series
  finds an event's writes settled by two passes and a kept row's state
  reset, so a generator change that stops reaching these shapes fails
  rather than passes vacuously. One mode runs the trees and clicks of
  `trees.txt`, whose traces the turn kernel writes, through the engine, so
  the engine meets every tree the value model is held to. Another puts
  the tree into a `when` and a `switch` in every row of a list, because bytes
  seldom do, so branches filled in from a template are held to both models.
  An exploration grows its sessions from a seed, and the target's goals say
  how many must fill in branches and change the branch of a kept row.

  In the valued modes every click is also held to a **count and shape
  model** (`fuzz/structure/Counts.roc`, which imports nothing of the
  platform): the signal reads `derived_calls_into_roc` counts, the scopes
  created and disposed, and the written layers refreshed, which
  `dirty_source_roots` counts and the probe must show in the model's order.
  The model compares the page before the turn with the page after it. A
  reader is due when its scope is new, or when it reads, on its own path, a
  layer the turn wrote or a `derive`, `resource` or row item whose value the
  turn changed; a written state is refreshed whatever value it was given,
  and a `derive` that recomputes an equal value carries nothing below it.
  The same model counted the kernel's way (which leaves out guards, form
  controls and watches, and counts a `Pair`'s text and watch as one reader)
  must give every step's count in the kernel's traces. A write that gives
  a state the value it had is checked on its own: its turn emits no
  command, and `dirty_source_roots` and its reader's evaluation still count
  it.

  After every step the target also checks the probe, whatever the mode
  (`fuzz/structure/ProbeRules.roc`). No site waits and the root holds no
  write set. Each child's reads, a drawn row's marks and its nested sites'
  reads cover every mask held below them except the child site's own
  layer: the hypothesis under which a pass that skips a child skips no
  reader. The node ids the sites hold are exactly the live ones, none
  twice. Within a turn no hole or row hole is evaluated twice and no
  `derive` input or branch is read twice at one place; a `derive` is read
  before anything below it is evaluated; a turn runs at most one pass and
  refreshes each written layer once, below where that pass started; and a
  site mounted in a turn reads nothing beyond its static reads and the cap
  it was mounted under. A site mounted by the first mount is not checked by
  that last rule, since recording starts once the instance exists; it is
  when a turn mounts it again.
- **The effect channel** (`tests/apps/effects/fuzz-channel.roc`) drives
  issue, supersede, dispose, reparent, deliver, refuse, cancel and stale
  results over timers, HTTP requests, worker jobs, port calls and
  subscriptions, a gather's jobs and an outbox's posts, from a host that
  answers any id. After every step the effect commands, the counters and
  the ids in flight must equal its model's. A second model runs the same
  bytes over effect sites in nested scopes, the shape the lifecycle's rules
  are hardest on: a `when` holding a state, an effect site and a nested
  `when` with a state and an effect site of its own, beside a sibling
  scope. The bytes choose each site's policy (`watch`, `watch_latest`,
  `keep_current`) and which state its reaction writes (its own scope's, an
  enclosing one's or the root's). That model knows nothing of the engine's
  paths, owned lists or table: it numbers ids itself and records each
  request's scope, mount, issuing step, kind and holder, and the engine's
  commands, counters, ids in flight and states shown must equal its own.
  It requires that
  an orphan is a kept request, that a scoped request of a disposed site is
  cancelled and its late result stale, that an orphan's write to a state
  its scope's disposal retired is skipped and counted and never reaches a
  state mounted again in its place, that what a `watch_latest` site gave
  up is cancelled, and the counter law ([Counters](#counters)) after every
  call. Through the probe, the request ids each effect site owns and the
  orphans each `when` adopted must be exactly those the model gives each
  site, and together they must cover the requests in flight once each (the
  table agrees with the sites, so a site's own check that it holds an id
  never has to refuse a result the table routed to it); a live
  `watch_latest` site owns only requests of its current value and its own
  mount, and no follow-up waits after a call.
- **Pure cores** have targets of their own with no engine in the loop,
  built in the `fuzz/suites/FuzzSyntax.roc` suite. Each core is a module that shares
  nothing with the sites, so its target calls it directly with inputs no
  app would reach:
  - `fuzz/masks` holds `Sig`'s read signatures and write sets to exact
    sets, at indices spanning five words, so every operation meets indices
    of 64 and more and indices 64 apart: a mask never drops a read at any
    index, a site never strips a bit an ancestor shares, and `fold_cells`
    visits exactly the cells written.
  - `fuzz/table-changes` holds a table's changes to a model of what they
    must say, over pure turns (`Store.after`) of branching histories, in
    which two values of one store share their cells' identities and can
    reach one count with different rows: after every turn the changes
    name exactly the keys the turn wrote, each with its row when the turn
    began, or say that the turn rewrote the table whole; `inverse`
    restores the turn's start; and a view of the earlier value followed to
    the new one equals a view built from scratch.
  - `fuzz/view-follow` holds a table view kept from those changes to a
    filter, a sort and a slice of a plain list, with its ordered keys in
    chunks small enough that a session splits and merges them: after
    every turn the ordered keys, the window and the rows drawn are the
    model's, reached in one change, the rows entered and left are exactly
    those the window gained and lost, the moves are the rows off one
    longest run that kept its order, and absorbing places at most two rows
    for each written key.
  - Both table targets also run their turns as a `Model.Machine` under
    `roc test` and visit every session of a few turns of a small world:
    keyed writes, undos, whole rewrites, copies from another history or
    another cell, new tables, query and window changes and a turn a site
    sits out. Each defect a table's design rules out (a change keeping the
    latest row, changes not cleared when a writing turn begins, `kept`
    judging a table without its phase, a `follow` that never says a change
    reached the window, a site that draws twice) breaks a rule within two
    turns there.
  - `fuzz/fx-core` holds `FxCore`'s request lifecycle to a model that
    numbers ids itself and tags each follow-up with its chain depth, from
    an adversarial host: the cap and refusal exactly at it, each id's fate,
    routing (an old answer never reaches a new request), the counter law,
    and the follow-up depth and breadth bounds.
  - `fuzz/reconcile` makes a new list of keys from an old one, up to
    thousands of rows, by edits that reach every path of `Reconcile`'s
    plan, and applies the plan's steps to the old rows with a model that
    knows nothing of how they were planned: the steps must leave the new
    list with each row where its step put it, keep exactly the keys in
    both, create and drop the rest once each, drop in old order before
    placing, move no more rows than the plan's shape needs, and refuse a
    repeated key or create it where the site's key index refuses it.
  - `fuzz/table-write-matrix` runs every single-key keyed write (`insert`,
    `put`, `replace`, `update`, `remove`) from every state one key of a
    table can be in (its row, what the turn's changes say of it, the
    recording phase) against a pure reference, on `TableCore.Table` and
    on `Engine.Table`: the row, the changes, the count of writes, the
    start, the identity and the phase after it are the reference's, and
    a write that changes nothing counts none.
- **Scaling gates** (`fuzz/suites/FuzzScaling*.roc`) measure allocator
  traffic at n and 4n: `fuzz/row-mount-scaling` mounts rows in a table
  view (with a hole and static), an `each`, an `each` whose rows have one,
  two and four branches, and plain children with and without a handler, and
  runs a turn that redraws every row of a table view, one that removes half
  its rows and one that changes a branch in every row, `fuzz/table-write-scaling` folds each keyed
  operation of `Engine.Table` from outside the engine, and `fuzz/table-walk-scaling` folds a
  table and an ordered table from themselves, removing, writing and adding rows.
  `fuzz/table-versions` keeps a table in each way that an app does, writes to it, and
  requires the kept rows as they were. `fuzz/update-values` gives each kind of value
  that an app keeps or receives to a function that uses it twice, and requires the right result, so
  that the engine never takes away the holder that such a function needs ("a call that
  gets one value twice" in the compiler limitations). In the gates that compare two
  sizes, the 4n case must request less than six times the bytes, release everything it
  allocated, and give the expected commands or rows. `fuzz/table-write-scaling`
  compares each fold with a plain dictionary that gets the same keys instead, which
  holds at any count. The fold may also allocate only for the steps in which its
  dictionaries grow, since a write allocates nothing of its own. Its rows of numbers
  hold this in every build. Its rows of text show the copies of a known defect in two
  builds (`Scaling.known_defects`). An ownership loss
  that makes one quadratic has shown under one lowering and not another,
  so `fuzz-smoke` replays them on development, size and speed builds
  (`Targets.lowered_suites`). `fuzz/mount-cost` holds the cost
  itself rather than its growth: the allocations and requested bytes of one
  more element, attribute, fixed text, text that reads a value, handler, state
  and outbox, and
  of one more turn that writes a plain cell, stay within
  `Scaling.mount_limits` in each build. `fuzz/row-cost` holds one more row of a
  list, with a branch and without, and `fuzz/turn-cost` holds what the page
  around the changed text adds to a turn, and what one more post does, in the same way. `fuzz/keyed-turn-scaling` holds a
  turn of an app-like program (a store, a table of T rows drawn through a
  table view's fixed window, a decision that writes one key) to the
  complexity budget of a keyed write: at T and 4T, the same commands, no
  more retained and at most a fixed few more bytes. Its turn is driven as
  the host drives one (`fuzz/scaling-harness`), with the instance uniquely
  held. `fuzz/ordered-write-scaling` holds 32 writes of each kind to an
  ordered table, one at a time and as a list for `apply`, and `fuzz/ordered-turn-scaling` turns through an
  `ordered_view` (one key inserted, moved, removed or written; a mount; a
  scroll) and an `ordered_view_where` (one key placed; a change of query,
  linear in T), to the budget of each: the same commands at T and 4T, the
  same work counters and probe facts (`EngineTurn.counts!`, so a pass that
  evaluates rows fails even when it allocates nothing; the query's
  evaluations grow by exactly one `keep` a row), and at most a fixed few
  more bytes. `fuzz/cell-turn-scaling` holds the budgets of writing a store
  cell and a local state (beside unrelated static siblings, table view
  rows and readers of other cells, and a cell holding a large list written
  at one element), of routing (down n nested sites and past n sibling
  sites), of two cells whose readers overlap in a block of n others, of a
  written layer whose block holds n child sites, of one
  written row whose template has n holes and of a cell each of n rows reads, of a
  decision of k writes and of two writes of one event (two cells; a local
  state and a cell through `also`) read together by `derive`s and texts.
  Beside the byte rules it counts the closures the turn evaluates, which
  must be exactly the readers of what it wrote at both sizes, and the
  readers its pass goes over to find them (`readers_tested`).
  `fuzz/view-window-scaling`, `fuzz/view-query-scaling`,
  `fuzz/view-selection-scaling` and `fuzz/table-reclaim-scaling` hold
  table-view window changes, reads of keys by position, query changes and pruning, keyed selection
  changes over every row drawn, and delayed table-change reclamation to
  their budgets and exact work counts. `fuzz/effects-scaling` holds
  in-flight effect turns (admit, deliver, cancel, stale, tick, refuse,
  answers that share a turn, reparenting disposal) and unrelated-site effect turns (including focus
  and document keys) to their budgets and exact effect counters;
  `fuzz/boot-scaling` holds boot row decoding, declaration encoding and
  saved storage decoding linear; `fuzz/port-json-scaling` and
  `fuzz/wire-encode-scaling` hold port JSON and wire codecs linear at n
  and 8n items across every lowering, and the second holds the allocations
  of a plain row of one, five and ten fields to a limit; and `fuzz/each-turn-scaling`,
  `fuzz/dispose-scaling` and `fuzz/row-width-scaling` hold `each` list
  changes (append, change one value, swap, remove, reverse, draw another
  part of a page, with a row from outside it and without), scope and
  row disposal (including exact zero-leak mount/dispose cycles), and wide
  static row templates to their budgets and exact work counts.
  `tests/runtime/runtime-scaling.mjs` holds the browser runtime and Wasm
  host to constant DOM operations, runtime table operations, engine work
  counters, command bytes and host allocator traffic per batch across
  2,500–10,000 page rows (and 100–400 rows in `check`), and
  `tests/browser/jfb-check.mjs --counts` verifies keyed DOM mutations and
  engine work counts in Chrome at two table sizes.
- **Scaling workloads** (`fuzz/suites/EngineBench.roc`, the local
  `scaling` task, never CI) are the other half of each scaling gate:
  roc-star `bench` workloads that sweep the same turn over sizes at least
  a factor of 4 apart and fit its retired instructions against the class the
  complexity budget states (`max_growth`), in every lowering. Bytes catch
  a copy and miss a scan that allocates nothing; instructions catch the
  scan and miss a copy, which `memcpy` makes cheaply; so a gate has both.
  A budget of O(chunk + T/chunk) with a fixed chunk is linear in T with a
  slope that no class tells apart from a pass over the rows; its
  workloads declare `Linear`, and the scaling task also holds their
  growth per row, from the smallest case to the largest, to a quarter of
  a pass over an order's keys a write (a sixteenth for a gesture that only
  finds rows by their place), measured in the same build (a
  closure costs many times more under Boxy), and to a requested byte a
  row (`Scaling.per_row_bounds`), which a pass over the rows or a copy of
  the table exceeds. A linear budget that forbids a sort (a filtered
  view's change of query) is held straight: its growth per row over the
  upper half of the sweep within 5% of the lower half's
  (`Scaling.straight`), which a sort beside it is not.
  A compiler defect that makes a gate copy in some build is declared for
  that exact compiler and lowering beside its row in the compiler
  limitations below (`Scaling.known_defects`); the gate is then expected
  to fail its allocation rule there, and fails once it passes.
- **Walks.** The native spec runner walks an app (`RUNNER --walk STEPS
  --seed N FILE.scm...`) from a fresh mount, mounted as the first spec's
  setup: each step is a user event on a live control (chosen from the live
  DOM, disabled controls skipped, typing one of a fixed pool or a value the
  specs type into that control) or, while there is one, a service of the
  browser around the app: answering a pending request, ticking a live
  interval, changing visibility or connectivity for a live subscription,
  or delivering a message the specs emit on a port. A worker job runs for
  real in a child process, as a spec runs it, unless the walk loses it with
  a fault class, times it out or leaves it pending for disposal to cancel.
  Every other request is answered from the app's own specs: an HTTP request
  with an HTTP response they give its URL (else its path), a 503 or a timeout; a
  port call with an answer they give that port, a throw or its timeout.
  A walk takes no step that leaves a guarded, activated document.
  After every step the settle check must pass and the counters must agree
  with the commands; at the end the walk must leave no allocation, byte or
  file handle live. A walk needs nothing written for it, so it covers every
  app with specs. Unlike a fuzz target's, its sequences are not
  coverage-guided: generated programs (`fuzz/structure`) and the
  effect-channel model are where coverage guidance meets the engine.
- **The settle check** is the oracle every walk shares, and the native spec
  runner applies it after every step (`Core.settled`). After a turn, a root
  `Changed(Check)` pass, run on a copy of the instance that is then dropped,
  must emit no command and change nothing in the effect channel. `Check` is a
  pass of its own, not a mask: a turn's mask, even one with every layer and
  every cell bit set, is never taken for it. Its scratch transition collection starts empty, and
  any newly issued request fails the check even if its types duplicate those
  already issued in the real call. That pass re-evaluates every hole and
  descends into every child whatever the read signatures say, and the sites that settle
  their own layers pass it inward whole. Since every observation point
  prunes against what it last emitted or holds, a complete turn leaves it
  nothing to do, and a reader the turn missed (a signature or a write set
  that left out a layer or a cell, a site that was not descended into) shows
  up as the command the turn should have emitted. It needs no model of the
  app, so every walk checks propagation completeness for free.

  A table view site keeps its storage from its table's changes, not by comparing
  values, so pruning alone would not catch a table view a turn left behind. In the
  same pass each table view site therefore also builds its view from scratch, for
  the query and the window as they read then, and requires the one it holds
  to equal it: the ordered keys of the whole view, the window, the rows
  drawn, the count of writes it is up to date with, and the table rearmed
  for its next writing turn, its changes retained. A difference fails the
  check with the site's path, and the pass
  stops at that site, whose rows may name keys the table no longer has. This
  second check costs a rebuild of every table view at every step.

  The check sees only propagation: a wrong reducer or decision, a
  mis-encoded command or a wrong `last` agree with themselves and pass.
  While the copy lives it shares the instance's storage, so the pass copies
  what it touches; it stays out of measured regions.
- **Soak.** Every app runs a long random walk in Chrome, with Wasm pages
  and live allocations asserted flat across repeated round trips. Natively,
  each app's round trip is an ordinary spec that the spec runner also
  soaks (`--soak`): it runs the spec once, records the calls its steps make
  into the engine after the last `mark-metrics`, replays them, and requires
  the native host's live allocation and byte counters flat after a
  warm-up. A call is replayed to what it reached, not to the ids it was
  recorded under: an event goes to the listener for its event type on the
  node at the same place in the drawn tree (its path of child indexes from
  the mount root, which is the empty path), as the oracle's model of the
  page, kept from the commands, shows it in that cycle; a recorded answer
  goes to the request at the same place among those in flight. So a row
  or a branch the round trip re-creates is reached under whatever id the
  engine's free ids give it, and the soak needs no knowledge of the app. A
  place with no node or no such listener fails the soak. Each replayed
  call must also repeat its recorded call's work (rows created and
  removed, scopes created and disposed, turns, requests issued and results
  delivered), or the cycle is not the recorded round trip and the soak
  says so rather than measuring another sequence. The counters are read
  around each engine call and summed per cycle, so the measure is the
  engine's alone: the oracle's model keeps every node lifetime it has
  seen, so it grows with each cycle by design and stays outside it.
- **Contract tests** (`tests/`) cover the host (`host.zig` tests: staging,
  containment, refusal after poison) and the runtime (`runtime.mjs` against the
  wire protocol: every opcode, payload encoding, effect performance and
  cancellation, controlled inputs, containment and recovery). The ingress
  queue's rules are checked over seeded sessions of the real runtime with
  only the Wasm call and the browser's callbacks faked
  (`tests/runtime/ingress-unit.mjs`): its two budgets, order by joining,
  an occurrence after every earlier report and before every later one,
  nothing non-lossy dropped short of a poison, and a poison only from a
  real feedback loop.

### What the checks cannot see

Each check above is bounded by what it is about, and these bounds are
part of the arrangement, not gaps a passing run closes:

- The reference is about the programs its kernel can express, and the
  structure traces about the trees of `trees.txt`, which the Roc
  generator can build. The
  generator's typed levels reach scopes four deep below the root's, with
  one layer inside a row and no scope inside a row of a row; a property
  that needs a deeper shape, a timer, a job or an effect is not covered by
  the reference or the traces. Depth beyond the generator's levels is
  tested only on the pure cores, which take indices and lengths no app
  reaches.
- The value model compares texts in document order and the number of
  buttons. Attributes, properties and the order of nodes without text are
  outside it, and it counts no evaluations; the count model counts them,
  only for valued programs.
- That a hole's mask covers what its closure reads is checked directly
  only for generated programs, whose reads the count model knows. In an
  app, the settle check sees a missing read only once a walk changes what
  was missed.
- `Seq`'s chunks are checked by `fuzz/view-follow` against a plain list.
- Every reference is checked over bounded worlds and fuzzed inputs; none
  is proved for every program or every history. The small-world searches
  are exhaustive only up to their depth and their menus of steps.
- The settle check sees propagation only, and the value model what a
  generated handler wrote; neither sees a wrong reducer or decision, which
  agrees with itself. That is what [Decisions as
  functions](#decisions-as-functions) checks.

## Tooling

Tooling follows the roc-automation model. Only the parts that shape the
architecture are recorded here:

- **Pinned tooling and compiler.** `Blueprint.roc` and its lock pin the
  numbered Roc release, Zig, Node and Chrome. The scripts run on that release as
  `roc-stable`, and the platform, the examples and the tests are built with it as
  `roc`. Each pull request runs the checks with it. No platform or example file
  names a compiler or carries an absolute path.
- **Roc scripts.** Automation is Roc scripts under `scripts/`; one `check`
  task runs formatting, `roc test`, every example's specs natively and in
  Chrome, every fuzz target's fixed examples, the size of the platform’s JavaScript files, and the host
  and runtime contract tests. CI calls Blueprint tasks, never script paths;
  on macOS and Windows, where Blueprint does not run, CI builds apps' spec
  runners with `roc` and runs their specs, as an app author there does.
- **Fuzzing.** Every registered target's fixed examples (its declared
  examples and saved regressions) are replayed in pull-request CI, which
  shows each compiles, links and runs; CI never explores. Campaigns run on
  a contributor's machine, on demand, and what they find comes back as a
  saved example every replay keeps.
- **Releases.** A release publishes the standalone pure engine package from
  `engine/main.roc` and the Web platform bundle. The Web root pins the engine
  archive from that release by URL and wraps its authoring API for Web apps.
  The Web archive contains the Wasm host and runtime and the native spec
  runner with its link inputs for Linux x86-64, macOS and Windows. The release
  also publishes `runtime.mjs`, an examples archive naming that bundle, and the
  generated API docs; `check` builds the same assets as a dry run. Before a
  release is published, its examples are built and mounted against its own
  bundles with `roc-stable`, so it works with both the nightly that built it
  and the numbered Roc release. The shared roc-automation nightly runner
  builds the latest release's examples with the latest Roc nightly. Changing
  `roc-stable` is a maintainer's pull request.
- **Docs samples compile.** Every Roc sample in the documentation is a file
  that `check` type-checks, and a sample app's specs run in both runners.
- **Documentation stays on the site.** Contributor and user documentation live
  under `www/content/docs/`, not `docs/*.adoc` — a deliberate departure from
  the model, because the site is the product's documentation surface.

## Compiler Limitations

These are upstream compiler defects, missing features and observed dependency
compatibility failures; a reported failure alone does not establish compiler
cause. Each workaround is narrow, carries a link to its issue beside the
code, and is removed once the compiler or dependency contains the fix. None
of them is platform semantics.

| Issue | Defect | Effect on the engine |
|---|---|---|
| [roc-lang/roc#13572](https://github.com/roc-lang/roc/issues/13572) | On `nightly-2026-12-09-43f9ac8` (and `nightly-2026-12-08-e7b92d0`, `nightly-2026-12-05-6dcdf8d`, `nightly-2026-12-04-d94aa74`, `nightly-2026-11-30-67e986d` and `nightly-2026-11-27-f79ae91` before it), the cached compiler path segfaults on some app builds and tests, including the Files app with an empty cache | Repository app builds and tests and the tool’s app builds use `--no-cache` on that exact nightly, through `cli/compiler-profiles.tsv`. All requested targets, optimizer modes, specs and expectations still run. |
| [roc-lang/roc#13619](https://github.com/roc-lang/roc/issues/13619) | On `nightly-2026-12-09-43f9ac8` (and `nightly-2026-12-08-e7b92d0`, `nightly-2026-12-05-6dcdf8d`, `nightly-2026-12-04-d94aa74`, `nightly-2026-11-30-67e986d` and `nightly-2026-11-27-f79ae91` before it), Boxy crashes lowering apps that pass an unqualified open tag into `Engine.store` — and on `nightly-2026-12-09-43f9ac8` intermittently crashes `boxy_lowering` on CSV Converter too: the runtime-scaling fixture, the description-preparation fixture, CSV Converter, and Log Explorer’s native spec runner (Log Explorer’s Wasm builds lower cleanly under Boxy in both `dev` and `size`, while `--opt=size --target=wasm32 --specialize=yes` segfaults in `lambda_solve`; qualifying `WriteScaling.Rows` lets `write-scaling` lower under Boxy) | The repository build profiles select `--specialize=yes` for `runtime-scaling`, `description-preparation` and `csv-converter` (`app-lowering`) and for Log Explorer’s native build only (`native-lowering`, leaving its `dev` and `size` Wasm builds on Boxy) on that nightly. Roc 0.1.0 builds them with Boxy. The write-scaling allocation guard uses `WriteScaling.Rows` and runs in Boxy development and shipping modes on `nightly-2026-12-09-43f9ac8` (where `keyed`, `small` and `cell` are flat). |
| [roc-lang/roc#13725](https://github.com/roc-lang/roc/issues/13725) | Regression on `nightly-2026-12-09-43f9ac8` (since `nightly-2026-12-04-d94aa74`) in optimized builds (`--opt=speed`, `--opt=size`; passes under `--opt=dev` and on Roc 0.1.0 and `nightly-2026-11-30-67e986d`): pre-ARC `ScopedGvn` extends refcounted projections/borrows across calls so in-place list and table updates copy on every turn (`Dom.apply` `TemplateRows`/`ContentRows` quadratic at 8.24 GiB, `write-scaling` `keyed` copy in `--opt=size --specialize=yes`, 12 specialized `--opt=speed` engine scaling gates, and `oracle-scaling Picture` / `MarkupHtml.parse_source` quadratic at 19.8 GiB in `--opt=size` and `--opt=speed --specialize=no`) | `Dom.decode_commands` (`op == 1`) and `Dom.forget_subtree` re-read `tpl` / `ids` after the recursive call so `Dom.apply` avoids the copy (restore the single bindings once `#13725` is fixed). `cli/compiler-profiles.tsv` adds `native-fuzz speed -> size` for `nightly-2026-12-09-43f9ac8` (which `fuzz-smoke` and `Targets.lowered_replays!` honour with an explicit `SKIP`, while running all three Boxy lowerings `size`, `dev` and `speed-specialize-no`). Remove both once a Roc release that the repository moves to has the fix of `#13725`. |
| [Related Boxy stack overflow report, roc-lang/roc#12778](https://github.com/roc-lang/roc/issues/12778) | On `nightly-2026-12-09-43f9ac8` (and `nightly-2026-12-08-e7b92d0`, `nightly-2026-12-05-6dcdf8d`, `nightly-2026-12-04-d94aa74`, `nightly-2026-11-30-67e986d` and `nightly-2026-11-27-f79ae91` before it), Boxy development Wasm can exhaust V8’s call stack while encoding recursive worker answers before the payload depth bound: in Chrome on macOS arm64 the `workers` deep spec and three `deep-payload` specs see the job lost, while Linux CI's Chrome passes them | The repository selects `--specialize=yes` for development Wasm builds of the `workers` and `deep-payload` fixtures. Both suites retain their full depth and result assertions. |
| [roc-lang/roc#13195](https://github.com/roc-lang/roc/issues/13195), still in Roc 0.1.0: development Wasm imports an unreached entry's effects | A Roc 0.1.0 `--opt=dev` Wasm build under Boxy (its default lowering) keeps every function the platform provides, so the spec runner's entry (`roc_spec_main`), which the Wasm host never calls, stays in the module with the native runner's hosted functions as imports (`env.roc_test_read_file` and the other `roc_test_*`). Removing that entry from `provides`, building with `--specialize=yes` or with `--opt=size`, or using `nightly-2026-11-30-67e986d` leaves only the `env.js_*` imports. A worker instantiates a module only with the imports the platform defines (`worker.mjs`), so every job of such a build is lost (`lost Executor` in the `files` and `workers` Chrome specs); the page's own instance stubs every import, so mounting works | Repository builds and the tool's builds substitute `--opt=size` for development Wasm on 0.1.0, through the `wasm32` row of `cli/compiler-profiles.tsv`, and print the `SKIP`; every story and contract still runs. The release's `roc-stable` check is unaffected: it mounts each archived app's development build on the page alone. Fixed upstream after 0.1.0 (`nightly-2026-11-30-67e986d` imports nothing); the row goes when `roc-stable` moves past 0.1.0. |
| [roc-lang/roc#13620](https://github.com/roc-lang/roc/issues/13620) | On `nightly-2026-11-27-f79ae91`, checking the table fixture can crash with visibility tags inferred from initialization and later cell writes | The table fixture declares the full union when it creates its visibility cells. The fixture runs the same expectations and specs. |
| [roc-lang/roc#13618](https://github.com/roc-lang/roc/issues/13618) | On `nightly-2026-11-27-f79ae91`, an aggregate constant can substitute another same-length list of records for a referenced list literal | `Protocol` initializes the credential and namespace constants through calls so the aggregate retains both vocabularies. Their contents and the encoded metadata stay identical; remove the calls when the existing canonical round trip passes with literal initializers. |
| [roc-lang/roc#13056](https://github.com/roc-lang/roc/issues/13056) | Native compilation of an empty preparation catalogue whose error type is `Worker.Never` crashes in monotype lowering | The declaration-refusal fixture gives its always-succeeding empty preparation a named inhabited error type. Restore `Worker.Never` once fixed; no engine or declaration semantics change |
| [roc-lang/roc#13005](https://github.com/roc-lang/roc/issues/13005) | A top-level annotated constant using a missing method can crash `roc check` in `boxy_lowering` instead of reporting the missing item | The table-bookkeeping rejection fixture uses the unannotated spelling and links the issue. It still requires the compiler's missing-method diagnostic; an annotated spelling may crash until the compiler is fixed |
| [roc-lang/roc#13011](https://github.com/roc-lang/roc/issues/13011) | `nightly-2026-11-12-ce942d6` assigns callable evidence scope to a non-function stored value in an open-tag initializer test, leaving a child call without evidence during Mono and Boxy lowering | Log Explorer initializes its theme through the full union constructor and its viewer geometry through a typed producer, and the time sample closes its action initializer through its typed producer; their pure tests remain enabled |
| [roc-lang/roc#13018](https://github.com/roc-lang/roc/issues/13018) | `roc docs` on `nightly-2026-11-12-ce942d6` omits associated methods reachable through a public alias of an internal type | `ApiDocs` derives the inherited members and their comments from the source syntax tree and renders them in the API front page and PDF; coverage checks both direct module entries and this generated companion. Remove the companion when the compiler renders the inherited members |
| [roc-lang/roc#13017](https://github.com/roc-lang/roc/issues/13017) | Development Wasm allocates backing for an empty `Str.to_utf8()` result with zero capacity; consuming it through `List.concat` leaks its four-byte reference count (reproduced on `nightly-2026-11-12-ce942d6` and `nightly-2026-11-15-f25da45`) | `PortJson` writes an empty string directly as two quotes before conversion. Core writes PBKDF2 passwords through its UTF-8 string writer and skips concatenation for empty crypto byte blocks, letting those lists drop normally. The real-port Reading List journey and the real-Wasm `crypto-empty-browser.mjs` contract (empty password, empty plaintext, both empty) assert zero live allocations and bytes after unmount. These guards preserve the wire bytes and go when the compiler is fixed |
| [roc-lang/roc#12978](https://github.com/roc-lang/roc/issues/12978) | Since `nightly-2026-11-11-7679cc5`, a method's nominal defaulted props reject `{}` inside a callback stored in a record passed to a generic function | The File Effects test app gives its empty read props the explicit `Engine.ReadProps` type before constructing the callback, preserving the default read bound and every spec |
| [roc-lang/roc#12949](https://github.com/roc-lang/roc/pull/12949) | Native links now require PIC libraries and PIE startup; roc-fuzz 0.6.0's immutable Linux inputs predate that requirement | The platform builds matching PIC musl inputs with its pinned Zig. Fuzz examples and campaigns always attempt their requested targets; compiler, linker and runtime failures fail the task. Linux needs matching PIC roc-star inputs |
| [roc-lang/roc#12846](https://github.com/roc-lang/roc/issues/12846) | A record captured by one closure is copied on every update under `--opt=speed/size` in some call shapes | Sites return rebuilt closures from each branch; row sites rebuilt before running a handler |
| [roc-lang/roc#13624](https://github.com/roc-lang/roc/issues/13624) | On `nightly-2026-11-27-f79ae91`, under Boxy (`--specialize=no`: `--opt=size`, `--opt=speed --specialize=no`), a function in another module that returns its record parameter whole on one path and takes a refcounted field of it on another keeps a borrowed signature: a whole-program build keeps per-module emission units but commits the owned field-take convention only for workers it marks exported, so the caller retains the field and every write copies it. The same source in the caller's module, or a body that takes the record apart with `match` before deciding, is linear. Every `Table.insert`, `put`, `replace`, `update` and `remove` an app folded over n keys copied every row: 99 ms at 10,000 keys and 391 ms at 20,000 under `--opt=size`; specialized builds were linear | `TableCore.keyed_write` takes the table apart with `match`, looks the key up in its parts and writes them; each keyed operation is one call of it. Same rows, changes, versions and phases. `View.window_changes` numbers the new window's rows with a loop over the dictionary rather than a fold whose state was a record holding it, which copied it for every row of a turn that redrew every row. `View.absorb` places a turn's written keys in the ordered keys with a loop for the same reason: a fold whose state was a record holding them copied, under Boxy on `nightly-2026-11-30-67e986d`, the chunk each placement changed and the list of chunks, so a keyed `remove` or `insert` requested bytes in the table's size; the keyed-turn scaling gate holds it. The table-write scaling gate measures every operation at N and 4N keys in development, shipping and both speed lowerings. `Core`'s `add_node` and `mount_elem` take a site's block apart with `match` for a specialized relative seen under `--opt=speed` on `nightly-2026-11-30-67e986d` and Roc 0.1.0, within one module: some programs got `mount_elem`'s block borrowed, so every static node copied the block's node list and mounting n children through `Core.mount` was quadratic; the row-mount scaling gate's `CoreChildren` site holds it in every lowering. The `Dom.roc` oracle's `render_element` takes the render state it was handed apart with `match` the same way: reading the state's startup, selection and props directly made every element of a render copy the state's lists under `--opt=speed` on Roc 0.1.0, 705 MiB requested for 1,000 children; the oracle-scaling gate's `Diagnostic` and `Picture` sites hold it in every lowering. `OrderedTableCore.update` and `replace` test that the order holds the key before writing the row, as `insert_at` does, although the table's own write keeps a missing key: written straight through inside the `match` that takes the ordered table apart, an `update` of one drawn row in an engine turn requested 16 bytes per row of the table under Boxy on `nightly-2026-11-30-67e986d` (`--opt=size`, `--opt=speed --specialize=no`), filed with a standalone three-module reproducer as [roc-lang/roc#13695](https://github.com/roc-lang/roc/issues/13695); the ordered-turn scaling gate's `update-drawn` and `replace-drawn` hold it. Restore the reads once the pinned compiler keeps a parameter owned across a field read |
| [roc-lang/roc#13087](https://github.com/roc-lang/roc/issues/13087) | Under Boxy (`--specialize=no`, the default for size builds), `Dict.remove` copies its bucket data on every removal, making a sequence of removals quadratic. Removing 20,000 and 80,000 keys from a native `--opt=size` build takes 0.3 s and 6 s with `Dict.remove`, against 0.05 s and 0.2 s with the equivalent `Dict.update`, on both Roc 0.1.0 and `nightly-2026-11-30-67e986d`. The upstream fix (roc-lang/roc#13573, merged 2026-12-01) is in neither | A table's keyed removal (`TableCore.drop_key`) and a table view site forgetting a row's slot (`Core.drop_slot`) are the equivalent `Dict.update` callback returning `Err(Missing)`, in a function of its own: on `nightly-2026-11-27-f79ae91` the same call written inline in the table's keyed write copied the rows on every removal under `--opt=speed`. The independent DOM oracle removes row membership through the same callback. Removed keys leave the dictionary, with no tombstones, retained history or shared engine index. The original allocation-scaling guard and all inputs remain unchanged. An ordered table's order removes a key from its chunk index the same way (`PosSeq.drop_key`), and a move writes the key's new chunk id over the old one with `Dict.insert`, never removing it; 1,000 moves cost the same at 5,000, 20,000 and 80,000 rows in both `--opt=speed` and `--opt=size`; the ordered-write scaling gate holds every kind of ordered write (`insert_at` at the front, the middle and the end, `move` near and far, `remove`) to that in every lowering, from 1,536 to 98,304 rows. In an engine turn the workaround follows the whole program's ownership graph: `TableCore.drop_key` (`Dict.update`) can still copy the rows in a smaller `--opt=speed --specialize=yes` program (as in standalone `fuzz/dispose-scaling/main.roc`), whereas the full `fuzz/suites/EngineBench.roc` suite removes in place on both Roc 0.1.0 and `nightly-2026-11-30-67e986d` (`FxCore.drop_live`, `FxCore.drop_waiting` and `Core.drop_shown_node` use the same `Dict.update` workaround under Boxy). So did the one suite of all gates that `Scaling.gates` replaced; the specialized build of `fuzz/suites/FuzzScalingViews.roc`, which has `dispose-scaling` now, is not measured on Roc 0.1.0. Restore direct removal after the upstream fix passes those controls |
| [roc-lang/roc#13374](https://github.com/roc-lang/roc/issues/13374) | An erased closure that rebuilds itself reads its captures borrowed, so an update of a captured list copies it, when the erased call is in tail position (a deferred call never transfers the closure) or when the closure's result holds exactly one function (the callee keeps its own closure as the destination for it). The host boxes the engine state, so every site's function is erased: a turn copied the child list of every block on the event's path, linear in the block's fan-out | `Core.call` binds the site's answer before returning it, and `Inst` has a variant, `Spare(List(Inst(ctx)))`, which only keeps the place of a child that is being called, with an empty list (`call` crashes on it as internal), so a site's answer holds more than one function. Neither half alone keeps the captures owned. Commands, turns and counters are unchanged; `Inst` grows by its tag. Remove the call's binding and the list once the pinned compiler owns an erased callee's captures |
| Not filed upstream: [destructure-sharing and dict-update-sharing](https://github.com/lukewilliamboswell/roc-native-macos/blob/59f1746/patches/roc-compiler/README.adoc) | In optimized builds, a record taken apart by a destructuring statement or a parameter pattern keeps its refcounted fields shared until the function returns when it has two or more of them, and `Dict.update` copies a dictionary it shares when it grows. A table's keyed write (`TableCore.write`'s `{ rows, record, .. } = table`), `Engine.inner`'s `|{ t }| t` inlined into a cell's modifier, and a modifier handed a table its lens still held each copied the table's rows, so a turn that wrote a few rows cost the table and a loop of `Table.insert` was quadratic | The keyed writes of `TableCore` and `Engine.inner` take the table apart with `match`; the change record takes a key with `contains` and `insert`; the table cell's lens (`Core.table_of`) keeps the table it began unwrapped and wraps it only to call the modifier. Same changes recorded, commands and turns. Restore the statements once the pinned compiler moves the parts of a destructured value |
| Not filed upstream: [destructure-sharing](https://github.com/lukewilliamboswell/roc-native-macos/blob/59f1746/patches/roc-compiler/README.adoc) | The same behaviour at a turn: `turn` took the root's answer apart with a statement, so the root instance stayed shared through the root's pass, its block's child list was copied when the pass replaced a site in it, and a table view below it copied its columns, the size of its table, on every turn that reached it | `turn` takes the root's answer apart with a `match` and hands the parts to `fired_turn`, the rest of the turn unchanged. The two later statements that take a call's answer apart in a turn remain: their instance is called again only for a walk of local-state layers. Restore the statement once the pinned compiler moves the parts of a destructured value |
| [roc-lang/roc#13196](https://github.com/roc-lang/roc/issues/13196) | An optimized native JSON reader carrying text, a position and a set copies the set on each insertion after reading a string, so decoding a dictionary is quadratic in its keys. It first appeared between `nightly-2026-11-15-f25da45` and `nightly-2026-11-18-a520eed`, and the issue's function-free, file-free reproduction still takes 0.35 s at 5,000 keys and 5.5 s at 20,000 in a native `--opt=size` build on Roc 0.1.0 and on `nightly-2026-11-30-67e986d`; this is separate from #13081 | `PortJson.State` is an opaque cursor over one private boxed body. Advancing it allocates a constant-sized box, preserving linear total work at a constant-factor cost on the older compiler. Its dictionary frames retain only open dictionaries' decoded names. The port-json fuzz target bounds cumulative requested bytes as well as peak memory, with large distinct-key fixed inputs; an unboxed cursor returns only after the upstream fix and those guards establish linear work |
| [roc-lang/roc#13194](https://github.com/roc-lang/roc/issues/13194) | On `nightly-2026-11-15-f25da45`, a Wasm dictionary moved through one opaque boxed holder allocates in proportion to all entries when reinserting after removal, in both development and size builds. Native direct-loop and some optimized engine shapes do not reproduce it; the cause is not established | The placeholder ready-owner index uses `IdIndex`, a private compressed U64 radix tree: at most 64 forks per traversal, at most two traversals per edit, and only live entries retained. A site keeps the requests it waits for in the same index, because the compiler copies a whole list that a generic function's closure holds when one is taken out of its middle, and because a list from which the first is taken keeps what that one held. Restore the builtin dictionary for the owners only after the upstream fix and development/shipping Wasm scaling controls prove that removal/reinsertion no longer copies the whole pending set |
| [roc-lang/roc#12841](https://github.com/roc-lang/roc/issues/12841) | A list captured by two closures is copied on every update | One closure per site's storage |
| [roc-lang/roc#12847](https://github.com/roc-lang/roc/issues/12847) | Calling a closure from a borrowed position emits a second copy of its body | Owned child-call loops; code size |
| [roc-lang/roc#12848](https://github.com/roc-lang/roc/issues/12848) | Every proc gets `inlinehint`; `--opt=size` emits no `minsize` | Code size of larger apps |
| [roc-lang/roc#12836](https://github.com/roc-lang/roc/issues/12836) | `Box.box` of a capture-free callable allocates on every call | Extra allocations per call |
| [roc-lang/roc#13674](https://github.com/roc-lang/roc/issues/13674): a bound record field keeps its parent alive (Roc 0.1.0, `nightly-2026-11-30-67e986d`) | Binding a field of a record whose value holds a refcounted part (`props = state.props`, where the props hold a `Str`), then passing the record on and reading the binding afterwards, keeps the record alive across the call under `--opt=dev` and Boxy (`--opt=size`, `--opt=speed --specialize=no`): the callee's first write to any list of the record copies it. Binding only a scalar of the field, or last reading the binding before the record moves, is in place, as is a specialized build | `Dom.render_element` keeps only scalars of the render props (its mode, startup and scripting), taken out of the state with `match` at entry (see roc-lang/roc#13624 above); binding the props whole made every element of a render copy the state's lists under `--opt=dev`. The oracle-scaling gate's `Diagnostic` and `Picture` sites hold it in every lowering. Restore the whole-props binding once a compiler the repository uses contains the fix. |
| Not filed: a call that gets one value twice (Roc 0.1.0) | With `--specialize=no`, and in the interpreter, a function that gets one value as two arguments, reads the first after it wrote the second, and takes the second to be its own, can write the memory that it still reads: the call counts one holder too few. `list.fold(list, …)`, `list.fold_rev(list, …)` and `dict.fold(dict, …)` give wrong values when the value has no other holder and was made at run time. `table.fold(table, …)` was such a call, and lost rows in a job and in a table that a function had just made. A value in a store has a second holder, which hides the defect, so a build that isn't specialized must not take that holder away. A loop over the value, and a record around it, count their hold | `Table.fold` and `OrderedTable.fold` put what they walk in a record of their own first, and `OrderedTableCore.replace_all` holds `next_seq` in a record around `rewound(steps, seq)`. `fuzz/table-walk-scaling` holds the rows that a walk leaves, in every lowering. The records can go once it passes without them. An app's own function, and a fold over a plain list or dictionary, have no such protection. `fuzz/table-versions` has one such call, a function that gets a record and its table, and `Scaling.known_defects` names the wrong value it gives with `--opt=dev`. An answer, and a value that arrives with an event, such as a list of dropped files, had no second holder, so an app that used one twice got a wrong value: the engine holds it now while the app's function runs, for one allocation (`kept_until`). It doesn't hold what an app's own function made, as in `signal.map(g).map(f)`, where `f` gets the new list of `g`: there the app writes a loop, as Tables and Views in the manual says. `fuzz/update-values` holds what such functions make of the values that they get |
| Not filed: a caller keeps its hold on what it gives to a call (Roc 0.1.0) | With `--opt=size` and `--opt=speed --specialize=no`, a function can borrow an argument that its caller has no more use for, and the caller keeps its own hold until the call returns. It does when it also holds a counted value, such as the text of a row: `items.fold(table, \|t, { key, row }\| t.put(key, row))` copied the table for each row, 1.0 MB for 100 rows and 13.5 MB for 400. With rows of numbers it copied nothing, and neither did `--opt=dev`. It is a form of [roc-lang/roc#13624](https://github.com/roc-lang/roc/issues/13624) | None. A write that owns its table is in place, but it takes away the hold that hides the defect of a call that gets one value twice, so it waits for that. An app gives many writes to `Table.apply`, which copies nothing. `Scaling.known_defects` lists the cases of `fuzz/table-write-scaling` that show it. A function between a caller and an engine entry can hold the page in the same way, and an answer then copies the tables of the requests in flight and of those that wait. The gates of `fuzz/effects-scaling` had such a closure, and `EngineTurn` now calls the driver's entry itself. Whether a function holds the page depends on more than its shape in the source, so a platform's own entry has to be measured: `tests/runtime/write-scaling.mjs` answers timers through the Web platform's |
| Not filed: Boxy allocates a function given to a generic function (Roc 0.1.0) | With `--specialize=no`, a closure that captures a value, or a tag that holds a function, is allocated at every call of a generic function that takes it, even when the callee only calls it and drops it. The shared write of a table took a closure that decided what the key holds next, so `insert`, `put`, `replace` and `update` each allocated once for every key an app wrote; the same source with `--specialize=yes` allocated nothing for them | `TableCore.keyed_write` takes the write as a tag of plain data, with `update`'s function beside it. Same rows, changes, versions and phases. `fuzz/table-write-scaling` holds this with its rows of numbers: a fold of each write may make at most eight allocations more than two plain dictionaries that get the same keys. A function that an app passes to `update` and that captures two numbers did not allocate for each write with `--opt=size`. Which functions with captured values do is not known. The five writes can give `keyed_write` a closure again once the pinned compiler passes `fuzz/table-write-scaling` in every lowering with that shape. `emit_element`, `emit_attribute`, `emit_text` and `emit_listener` write their commands out for the same reason. They can go through `emit_op`, as the other commands do, once `fuzz/mount-cost` passes in every lowering with that shape |
| Not filed: Boxy copies a table for a closure that looks a key up in it (Roc 0.1.0; related open issue [roc-lang/roc#14072](https://github.com/roc-lang/roc/issues/14072)) | With `--specialize=no`, a fold whose function captured a table and looked a key up in it copied every row of the table once for the fold: 21 MB to settle a selection after one removal from 200,000 rows. A fold over the table itself, and the same lookup in a loop, copied nothing. A loop or a fold that also carried the set it wrote copied a chunk of the set and the list of chunks for each row under `--opt=size` and `--opt=speed --specialize=no`: 348 MB to select every tenth of 1,000,000 rows by key. `--opt=dev` did not. Closures holding a `List(a)` also still copy on `nightly-2026-12-21-7b8f42a` (related open issue [roc-lang/roc#14072](https://github.com/roc-lang/roc/issues/14072)) | `SelectionCore` looks keys up in loops that fill a list of serials, and one call then writes the set. Same members. `fuzz/settle-scaling` holds it in every lowering. The loops can be folds again once the pinned compiler passes that gate with them. `Gestures` needs the same: a function given to `fold` or `map_ok` that reached the table, itself or through a local function that it called, made every gesture copy the table's rows, 5 MB at 50,000 rows, also a gesture that never got there. So it has loops, matches and functions of the module in those places (including `Gestures.extended`, which avoids `List.any`) |
| [roc-lang/roc#13549](https://github.com/roc-lang/roc/pull/13549) (merged 2026-11-26) and [roc-lang/roc#14023](https://github.com/roc-lang/roc/issues/14023) (open; Roc 0.1.0) | `cells = store.cells()` without an annotation runs its whole expression again at each reference, also inside a type module and also when the type of every cell is settled. For a store that is every cell it has, at every use of `cells`. Specialized builds do not. On Roc 0.1.0 (and `nightly-2026-12-17-47f9cd2`), leaving a store cell's type open also crashes unspecialized builds in `post-check boxy_lowering` ([roc-lang/roc#14023](https://github.com/roc-lang/roc/issues/14023)) | Give `cells` its type, as the examples and the `mount-cost` gate do. Without it one read costs about 20 more allocations in a store of two cells, and 87 in one of six cells. Keep the annotations until a pinned compiler contains `#13549` and fixes `#14023` |
| [roc-lang/roc#13607](https://github.com/roc-lang/roc/issues/13607) | `List.with_capacity(n).concat(xs)` loses the spare capacity on Roc 0.1.0, so chunks allocated twice and grew on first insert | `engine/Seq.roc` and `engine/PosSeq.roc` call `.reserve(...)` on chunk slices (`TODO compiler(https://github.com/roc-lang/roc/issues/13607)`). Restore `List.with_capacity(n).concat(part)` once the pinned compiler keeps capacity across `concat` |
| [roc-lang/roc#12886](https://github.com/roc-lang/roc/issues/12886) (ranges); text/list iterators not filed (Roc 0.1.0) | With `--specialize=no`, a loop over a range allocates once for each number ([roc-lang/roc#12886](https://github.com/roc-lang/roc/issues/12886), closed 2026-12-10, after 0.1.0), and a `for` over a list or over `Str.iter_utf8` allocates its iterator once. A `while` that counts allocates nothing, and neither does the same source with `--specialize=yes`. `nightly-2026-12-21-7b8f42a` no longer allocates for each number of a range | `check_element_attrs` and `mount_element` walk an element's attributes and children with a `while` and an index, and `place_row`, `fill_branch`, `remove_row` and `dispose_branch` do so with the holes, the nested sites and the ids of a row. `engine/Text.roc` (`Text.append`) exists solely for the inline-string half of this workaround: it uses `Json.append_json_string_bytes` for inline strings so short texts allocate no iterator or buffer ([Cost of a mounted view](engine/design.md#cost-of-a-mounted-view)). Remove `engine/Text.roc` (and its `scripts/src/Release.roc` entry), inline `bytes.concat(text.to_utf8())`, and restore `for` loops once `fuzz/mount-cost` and `fuzz/turn-cost` pass in every lowering without them |
| Not filed: a view that holds a function which gives a view costs every view (Roc 0.1.0) | In a specialized build, a function in `Elem` whose result is an `Elem` makes the type of every reading refer to itself. Each reading is then in a block of its own, also in a program that never uses the function: one allocation and 80 bytes more for a text that reads a value, and 24 bytes more for an element | The functions of a `when` or `switch` (`Branches`) mount a branch, make its template or say what it reads, and none answers with the branch itself. No gate builds specialized, so nothing holds this any more |
| Not filed: Boxy keeps the fields of a record with an open type shared (Roc 0.1.0 only) | With `--specialize=no`, a record or a tuple with a field whose type is a type variable keeps its other fields shared after it is taken apart, so the first write to a list or a dictionary in one of them copies it. `AppBody` held the store (`st`) beside the turn, so each answer copied the table of the requests still in flight: 64,360 bytes with 1,000 requests and 257,512 with 4,000. Taking the turn out in a function of its own, or putting an empty one in its place first, copies as much. `--specialize=yes` copies nothing. The open/closed pair reproducer requests 0 bytes on `nightly-2026-12-21-7b8f42a`. A program that shows it follows this table | `AppBody` keeps the store in the box that the sites read it from, so no field of it is a bare value of the open type. A turn made that box before too, so it allocates no more. A `resource` site holds its input and its layer in boxes for the same reason, and a `gather` layer the whole answer beside its list of jobs: without them an answer to one of 4,096 jobs requested 71,856 bytes. A view site holds its query and its view in boxes: without them each turn in one drawn row copied a list of all drawn rows. It also keeps the turn out of the tuple with the view that was drawn: beside it, the first node that a turn added or released copied the table of all routes. A `remount_on` site holds its key in a box: without it each turn inside copied the list of the sites in its body. Hold the plain store, input, layer, answer, query, view and key again when the compiler has the fix |
| Not filed, cause not known: in a specialized build a state site's list of sites was copied while its layer could hold a function (Roc 0.1.0) | A state site's closure held the list of its block's sites and, in the variant for an outbox, a function. In a specialized build (`--specialize=yes`) every event that came through a state then copied the list, 32 bytes a site. It did so in a page without an outbox too. A small program with closures of that shape did not copy | The function is in a box (`OutboxEnd` in engine/Core.roc), and the event copies nothing there. No gate builds specialized code, so none holds this. A build without specialization copies the list only when the state itself is written, which is the next row |
| Not filed: Boxy copies a sparse write of a large value (Roc 0.1.0 only) | Under Boxy, the default lowering of `--opt=dev` and `--opt=size`, Roc 0.1.0 copies the value written by a keyed write of a table (its rows), by a write of one element of a list in a store cell and by one in a local state, on every write; the same source built with `--specialize=yes` makes all three in place, in development and size builds alike, as do `nightly-2026-11-30-67e986d`'s specialized builds. The nightlies since 2026-11-27 cannot lower the fixture with Boxy at all (roc-lang/roc#13619). The reductions of roc-lang/roc#12957 and roc-lang/roc#13012, which first showed the keyed-write and local-state copies, are fixed upstream | No workaround in code. The allocation guard (`tests/runtime/write-scaling.mjs`) is told each build's lowering: a specialized build asserts all four writes in place, and a Boxy build asserts the small write and measures and prints the three copies beside this defect (see [In-place ownership](engine/design.md#in-place-ownership)). The keyed-turn scaling gate shows the same copy in a native engine turn: every keyed write retains and requests 16 bytes per row of the table under Roc 0.1.0's `--opt=size`, `--opt=dev` and `--opt=speed --specialize=no`, and is declared known there (`Scaling.known_defects`); `nightly-2026-11-30-67e986d`'s Boxy builds make all five in place. The ordered-turn scaling gate shows the same in the same builds and declares it the same way: every keyed write of an ordered table drawn by an `ordered_view` or `ordered_view_where` copies its rows (16 to 108 bytes a row of the table), and a move inside one chunk copies the order's chunk list (24 bytes a chunk); the nightly's Boxy builds make them in place. The cell-turn scaling gate shows it for a write of one element of a list in a cell (`list-cell`), and for a write of a state whose block has many sites (`fan-out`), which copies the list of them, under the same three builds of Roc 0.1.0, and these are declared known there too; `nightly-2026-11-30-67e986d`'s Boxy builds make each in place. The table-view scaling gates (`view-window-scaling`, `view-query-scaling`, `table-reclaim-scaling`) show the same in the same three builds of Roc 0.1.0 (copying and retaining the table rows or ordered keys) and are declared known there too; `nightly-2026-11-30-67e986d`'s Boxy builds make each in place. The list and disposal scaling gates (`each-turn-scaling` `append`, `dispose-scaling` `view-row-windowed`, and the `dispose view-row-windowed` workload) show the same in the same three builds of Roc 0.1.0 (copying and retaining the cell list, row columns, free-id list or table rows) and are declared known there too; `nightly-2026-11-30-67e986d`'s Boxy builds make each in place. The turns that copied the list of a block, of a site or of the requests in flight pass since the store left the turn's record (the row above). Not filed: a standalone reduction of the engine's cell and keyed-write shapes copies on Roc 0.1.0 and writes in place on `nightly-2026-11-30-67e986d`'s Boxy builds, so it is fixed upstream after 0.1.0. Assert the three writes in place in Boxy builds once `roc-stable` moves past 0.1.0 and roc-lang/roc#13619 lets the nightly lower the fixture. What a decision asks of a selection waits in a chain (`Chain` in `SelectionCore`), because a list in the cell was copied by each of the decision's writes. Make it a list again when the gate `replaced-turn-scaling` passes with one. The posts of an outbox wait in trees (`PostStack`) for the same reason: a list was copied for each `OutboxCell.post` of a decision. Its case is `posts-waiting` of `effects-scaling`. |
| [roc-lang/roc#13081](https://github.com/roc-lang/roc/issues/13081) | On nightlies `2026-11-13-03dce41` and `2026-11-14-a87808d`, an opaque nominal record (`::`) with a function anywhere in its fields loses its unique hold on the list beside that field under `--opt=speed` and `--opt=size`, so every write of it copies the whole list. The issue's fix (roc-lang/roc#13129) is in Roc 0.1.0 and `nightly-2026-11-30-67e986d`, but the same shape still copies in Roc 0.1.0: with every body put back into its opaque type, the write-scaling fixture's `--opt=size --specialize=yes` build on 0.1.0 copies a local state's list on every write (12,782 B at 1,000 elements and 84,782 B at 10,000, against a flat 2,806 B with the bodies), while 0.1.0's development build and the nightly's specialized development and size builds stay flat. With only `WireCodec`'s and `PortJson`'s bodies put back, that build stays flat at 2,806 B, and the wire, port-json and wire-encode-scaling fuzz targets and the worker and port specs pass on both compilers, so the copy comes from `Core.App` and `Core.Sites`. Roc 0.1.0 only: the nightly's specialized builds stay flat, and a standalone reduction does not reproduce it, so it is not filed | One place holds such a record: `Core.App` and `Core.Sites` hold the root site beside the store. Each stays opaque, so an application cannot build or open it, and wraps a transparent body (`AppBody`, `SitesBody`) that only `Core` names, so a write of a store cell's list is in place in a shipping build. `WireCodec`'s `Enc`, `Items` and `State` and `PortJson`'s `Out` and `Entries`, which hold each `Engine.File`'s job effects, are opaque records themselves again. Each body goes back into its opaque type once the compiler is fixed |
| [roc-lang/roc#13667](https://github.com/roc-lang/roc/issues/13667) (closed 2026-12-13; [roc-signals#325](https://github.com/lukewilliamboswell/roc-signals/issues/325)) | Under Boxy (`--specialize=no`: `--opt=size`, `--opt=speed --specialize=no`; and `--opt=dev`), a lambda that a generic function calls with a record and a refcounted value, and that hands the record to a function of another module, hands it on shared, so an append to a list inside it copies the list. Every derived encoder has this shape: `List.encoder_for` folds over its items and the codec glue calls each item's encoder with the format's state. Encoding a payload of refcounted items (texts, lists, records holding them) copies the whole output at every item: 15,000 records of five short texts (1 MB) take 12 s to encode natively under `--opt=size` on Roc 0.1.0 and on `nightly-2026-11-30-67e986d`, against 65 ms with `--opt=size --specialize=yes` and 39 ms with `--opt=speed`; decoding is linear in every build. Plain roc-cbor 0.6.3 was affected the same way before the pin moved to 0.6.4-rc.1. Even on `nightly-2026-12-21-7b8f42a` (after `#13667` closed), a derived list of records still copies quadratically (290.2 MiB at 2,048 records, 282 MiB in `roc-cbor`'s `put_head`), while direct `Cbor.encode` is linear | A state that is a record arrives shared at the format's `encode_str`, and one that is a list does not. The state of `WireCodec` is therefore a list of one item, which holds the output and what is counted beside it. One function (`wrote`) takes the output out of it, appends in place and puts it back, so nothing is copied, and a worker input or answer costs in proportion to its items in every build. What a row still allocates is the encoder's own: a function for each field, one for the row and one for its place in the list. Keep the one-item list until a numbered release fixes both `#13667` and the remaining list-of-records copy. The JSON of a port message is still appended to one list, so a message of refcounted items is quadratic to encode in a shipping build. The `wire-encode-scaling` and `port-json-scaling` gates measure the encode and decode of each container shape at n and 8n items in `FuzzScalingData`'s lowered builds: decoding, every `wire-encode-scaling` encode and specialized `--opt=speed` encoding pass, while the affected Boxy encodes (`port-json-scaling` `Records` and `Texts` in `size` and `speed-specialize-no` on Roc 0.1.0) are declared known (`Scaling.known_defects`) until the compiler is fixed |
| [roc-lang/roc#13022](https://github.com/roc-lang/roc/issues/13022) | Format derivation cannot resolve inherited hooks through a public format alias | Port.Registering declares its safe format hooks directly; catalogue accumulation remains in the unexposed PortRegistry module. Web's `Wire.Sendable` names the canonical `WireCodec.Format` in its constraint. `Wire` gives handwritten codecs names for that format and its opaque cursor and attachment types |
| [roc-lang/roc#13057](https://github.com/roc-lang/roc/issues/13057) | A derived `Dict` parser inserts each decoded entry without a format hook that sees the key under its type's equality, so two encoded keys that the type equates silently become one entry | `WireCodec` admits only keys with the builtin equality (numbers, `Bool`, `Str`, tags without payloads) and notes, for each open dictionary, the zero signs of its `F32` and `F64` keys, refusing a dictionary holding both: under the strict reader that is the only collision such a key can have |
| [roc-lang/roc#12919](https://github.com/roc-lang/roc/issues/12919) | A format with `encode_key_start` crashes monotype lowering when a derived encoder writes a `Dict` key that is a tuple, a record or a nominal type (even one over `U64` with derived codecs); `roc check` passes. Reproduced on `nightly-2026-11-13-03dce41` and `nightly-2026-11-14-a87808d` | `WireCodec` declares no `encode_key_start` or `parse_key_start`, so such a key in a payload is a `roc check` error naming the missing method (fixtures `wire-record-key`, `wire-nominal-key`). Restoring the hooks once #12919 and #13057 are fixed lets these keys cross |
| [roc-lang/roc#13002](https://github.com/roc-lang/roc/issues/13002) | Compile-time Dict and Set work can be quadratic in the default page's rows | Engine.mounts has inherent default-mount work; the compiler's extra superlinear cost remains upstream. Removing the app constant disables the check |
| [roc-lang/roc#13092](https://github.com/roc-lang/roc/issues/13092) | The compiler expands a mutually recursive group of two or more functions that are generic in a type variable again at every other function that calls into it, so its work is the number of calling functions times the size of the group. The native spec runner is generic in the app's state, and its event loop is such a group; reached directly from fifty other functions, it made a development build of the smallest app take about 25 seconds, against 1.1 on 0.5.0 | `SpecRunner`'s event-loop functions are named `*_in_loop` and call each other by those names; every other function reaches them through a one-line wrapper of the plain name, which the compiler expands once. `change_shown_with` calls itself rather than `change_shown`, so that pair is no group. The same build takes about 9 seconds. The wrappers and the suffix go once the compiler reuses a finished group |
| [roc-lang/roc#13080](https://github.com/roc-lang/roc/issues/13080) | `roc bump` cannot extract a package's API when an exposed method's signature names an opaque type from a module the package does not expose, though `roc check` accepts the package | This required exposing `WorkerCodec` in a digest-verified copy of the 0.7.0 baseline. The gate reads 0.8.0 as published. |
| [roc-lang/roc#12953](https://github.com/roc-lang/roc/issues/12953) | Since roc-lang/roc#12887, the host boundary rejects an opaque `Box` of a value that contains functions, though it accepts the same value as `Box(Iter(...))` | The sites cross as `Box(Iter(Core.Sites(st)))` inside the one outer `Handle`, beside the plain store; `platform/main.roc` alone wraps and unwraps them. `Core.Kept` holds its task runner as a `Box` of its own |
| [roc-lang/roc#12945](https://github.com/roc-lang/roc/issues/12945) | Under `--specialize=no`, a derived record decode leaks on every call | Worker instances grow per job in that build, so the scaling task's memory checks fail for it |
| [roc-lang/roc#12951](https://github.com/roc-lang/roc/issues/12951) | A lambda passed to a generic function is rejected when its body uses `?` on a method of its own parameter and then `?` again | A task whose `run!` reads a file and then uses `?` again is written as a named function, not a lambda in the props record; the Workers guide says so |
| [roc-lang/roc#12963](https://github.com/roc-lang/roc/issues/12963) | Roc has no field accessor or updater as a value | A store's storage cannot be a record the author wrote, addressed field by field. The record builder generates it as nested pairs, with a lens for each position (see [The store](engine/design.md#the-store)) |
| [roc-lang/roc#12971](https://github.com/roc-lang/roc/issues/12971) | Under `--opt=size` and `--opt=speed`, a `while` loop over a `var` holding a record of two `Dict`s, which a table is, copies both on every iteration when the function holding the loop has two or more callers | Many writes to a table in one event are a fold over the keys (`List.fold`), never a loop over a `var` that holds the table |
| [roc-lang/roc#13003](https://github.com/roc-lang/roc/issues/13003) | A `from_interpolation` rejection in a function nothing calls is not reported | `roc check` reports no rejection of a markup literal, with or without holes, in a view nothing calls or bound and never used, until something calls it. No workaround in code; the markup guide says so, and a fixture that checks a rejection calls its view |
| Probably [roc-lang/roc#13391](https://github.com/roc-lang/roc/issues/13391) (closed 2026-12-04 via [roc-lang/roc#13663](https://github.com/roc-lang/roc/pull/13663), link not proven; Roc 0.1.0) | In a specialized `--opt=speed` or `--opt=size` build on Roc 0.1.0, writing four cells in one list can update the wrong cell silently (fixed from `nightly-2026-12-04-d94aa74` onward). Related compile-time limits and crashes on Roc 0.1.0 include [roc-lang/roc#13412](https://github.com/roc-lang/roc/issues/13412), [roc-lang/roc#13413](https://github.com/roc-lang/roc/issues/13413), [roc-lang/roc#13835](https://github.com/roc-lang/roc/issues/13835) and [roc-lang/roc#13898](https://github.com/roc-lang/roc/issues/13898); the largest fuzz suites also exceeded 11 GB to build specialized in CI | Fuzz suites and scaling gates build with `--specialize=no`, and `www/content/docs/contributing.md` instructs shipping with `--specialize=no` until a fixed Roc release ships |
| Not filed: derived encoder with an open type variable in its state (Roc 0.1.0) | Leaving the attachment scope type open in `WireCodec.encode_with_handles` / `decode_with_handles` can compile to a program that ends with a memory fault on Roc 0.1.0 | Both functions take a phantom `scope` value as their last argument (`engine/WireCodec.roc`) so callers fix the type |
| Not filed: tuple match unboxing two boxed parameters (Roc 0.1.0; related open issues [roc-lang/roc#14025](https://github.com/roc-lang/roc/issues/14025), [roc-lang/roc#14092](https://github.com/roc-lang/roc/issues/14092), [roc-lang/roc#14337](https://github.com/roc-lang/roc/issues/14337)) | Under `--specialize=no` (including `--opt=dev`, `--opt=size` and `--opt=speed --specialize=no`), a generic function that matches a tuple of two boxed parameters, unboxes both, and passes one box's record beside the other parameter in a recursive call releases a box once too often and corrupts or crashes | `IdIndex.meet` matches `second` and then `first` instead of `(first, second)`. Restore the tuple match once the pinned compiler fixes early box release on tuple matches and passes `IdIndex`'s `expect` |

This program shows that Boxy keeps the fields of a record with an open type
shared. The two functions write one item of a list, and only the type of the
field beside the list differs. It crashes on purpose, to print the bytes that
each requests. Built with `roc build --opt=dev --specialize=no` and run with
`check` on Roc 0.1.0, `open` requests 8,008 bytes at 1,000 items and 32,008 at
4,000, and `boxed` none. With `--specialize=yes` neither requests any.

```roc
app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import star.Fuzz
import star.Star

Open(st) := { store : st, sent : List(U64) }

open : Open(st) -> Open(st)
open = |Open.({ store, sent })| Open.{ store, sent: sent.set(0, 2) ?? sent }

Boxed(st) := { store : Box(st), sent : List(U64) }

boxed : Boxed(st) -> Boxed(st)
boxed = |Boxed.({ store, sent })| Boxed.{ store, sent: sent.set(0, 2) ?? sent }

bytes! : a, (a -> a) => Str
bytes! = |start, step| {
	warm = step(start)
	m = Star.start_measure!("write")
	after = step(warm)
	stats = m.finish!()
	_ = step(after)
	stats.requested_bytes.to_str()
}

row! : U64 => Str
row! = |n| "\n${n.to_str()} items: open ${bytes!(Open.{ store: "store", sent: List.repeat(1, n) }, open)}, boxed ${bytes!(Boxed.{ store: Box.box("store"), sent: List.repeat(1, n) }, boxed)}"

target = Fuzz.target_with!({
	name: "open",
	examples: [Fuzz.example({ name: "one", revision: "1", make: || 1.U64 })],
	generator: Fuzz.u64_in(1, 2),
	test!: |_| crash "${row!(1000)}${row!(4000)}",
	show: |n| n.to_str(),
})
```

[The native mount reproducer](https://github.com/lukewilliamboswell/roc-native-macos/blob/df14a6742dfa572484614ef99bf9eac7b1e0dc74/patches/roc-compiler/README.adoc#mount-sharing)
shows two ownership losses under optimized builds, also reproduced with
`nightly-2026-11-22-3350b1c`. An inlined listener branch makes attribute
mounting copy its growing command buffer. Inlined ordinary node branches
make the child-site block copy its growing lists at each append. Core
keeps those branches in their own functions so each append can take
ownership. Remove the split once the reproducer scales without it.

Code size is the main open cost of the architecture and is tracked against
#12847 and #12848, with each example’s reported size beside them.
In-place writes of large values in Boxy builds, which shipping builds are
by default, are tracked in the Boxy sparse-write row above.

## Measures of Effectiveness

1. **One engine, thin host.** All reactive and structural logic is in the
   engine's Roc modules (`Core.roc`, with `Sig.roc`, `FxCore.roc`,
   `Reconcile.roc`, `TableCore.roc`, `View.roc` and `Seq.roc`). `host.zig` and `runtime.mjs` contain no reactive decision.
   *Holds when:* the same engine runs in the browser module and the native spec runner with
   the same command stream.
2. **App semantics agree natively and in the browser.** Every maintained app's
   specs pass under both runners from one parser.
3. **Work scales with change.** Work counters and command counts in specs
   bound per-event work; sparse operations compare requested bytes as well as
   allocation counts across 10× data, and a keyed write to a table costs the same evaluations
   and commands whatever the table's size.
4. **No leaks; reclamation is deterministic.** Live allocations, live effect
   ids and Wasm pages plateau across long sessions, natively and in Chrome.
5. **Determinism.** The same spec produces the same command bytes every run.
6. **Legible failure.** Each contract-error class has a spec or contract test
   asserting its class and diagnostic text.

## Architectural Evidence

What a row and an event cost is decided by the representation: typed per-site
storage, rows as columns with a once-per-site template, and no host-held
values. That the engine is Roc code is not what keeps the cost low: an engine
that kept each value type-erased behind the edges of a dependency graph
would pay for that on every row, in any language.

The evidence for the representation is run, not recorded here:

- **Speed and memory:** the official keyed js-framework-benchmark in headless
  Chrome, run against declared comparison frameworks.
- **Real apps:** every maintained example's specs pass natively and replay in
  Chrome, with flat soak runs.

The cost the evidence exposes is code size: compressed Wasm per app, driven
by the compiler issues above and by per-type specialization.

## Open Questions

These are unresolved mechanism choices within the contracts above.

- **A restart a group declares.** Whether a group of cells should declare
  the value it restarts on, so that a reset cannot be left out of a
  transition. It needs a rule for an event that changes that value and also
  writes the group: either the event's own writes win over the restart, or a
  group's starting values become functions of the value.
- **A moved row without the window comparison.** Whether one moved row can be
  placed without comparing two windows, which would lift the need for a table view
  to be windowed.
- **Row state beyond the window.** Whether a row's own state should outlive
  the row's leaving the window, and where it would be held.
- **Reading a table view from a handler.** How a handler reaches what only a table view
  knows (the neighbours of a row, for an order the user chooses by dragging),
  and how an inverse taken from a table's changes reaches the cell that keeps
  a history, without a reading of the table that would copy it.
- **Row writes that name their row.** Whether a write to a table should say
  which row it writes, so that the engine can see a row replaced twice in
  one decision's list. A table cell written only by row writes the
  engine applies (put, remove, load) cannot be handed a table from anywhere
  else, so the table's identity and the cell's guard, which tell the cell's
  own table from another, would go with that change. So would the table
  cell's place among ordinary cells: `set`, `update`, a reset and
  `with_initial` would no longer be its writes.
- **Tables outside the store.** Whether a table may live in local state, with
  changes that some site other than the root clears.
- **Code-size levers.** How much of the per-state-type, per-context and
  per-`each`-site code cost `derive` and compiler fixes recover, and whether
  a coarser site representation is needed for the largest apps.
- **Many-widget embedding.** Whether one instance per mount is acceptable for
  pages with many small widgets.

## Appendix A: API Surface

`Base64.encode : List(U8) -> Str` and
`Base64.decode : Str -> Try(List(U8), [NotBase64])` provide canonical padded
RFC 4648 bytes in text. `WebCrypto` provides opaque `Key`, `Hash` (Sha256,
Sha384, Sha512), `Error` and `Sealed` (`{ iv, ciphertext }`), and typed asks:
`random_bytes(count)`, `derive_key({ password, salt, iterations, hash })`
(hash defaults to Sha256), `encrypt(key, { plaintext, associated })`,
`decrypt(key, { iv, ciphertext, associated })` (associated defaults to empty),
and `digest(hash, bytes)`. Each answers the operation's output or `Error`:
Unavailable, TooLarge, InvalidParameters, NotAuthentic, Refused, Failed.
Key methods are equality and redacted inspection only; no key token is public.


`Url` is a pure app utility; the engine does not use it. A checked value is
root-relative or has an explicit HTTP(S) origin. Builders take decoded text;
`append_path_segments` refuses empty and dot names, while `append_query_param`
form-encodes a pair. Readers decode exactly, and parsing refuses malformed
escapes and escaped invalid UTF-8. Resolving retains the base origin; an
authority reference needs an absolute base to supply its scheme. Parsed dot
segments normalize and other empty segments remain distinct. A normalized
root-relative path beginning `//` is refused as `MissingScheme`, because its
standalone text would mean an authority reference. This strict subset does
not accept every possible browser pathname. `request_target` is HTTP origin-form
text, not a universal fetch reference: an absolute URL retains its origin
through `to_str`, including when its path begins `//`. Request URL fields remain text.


`Web` owns the opaque `Tag`, `AttrName`, `EventType`, `Method` and
`UploadMethod` primitives;
`Engine` aliases them beside its builders. Their literals are checked while
compiling. `from_str` returns a typed refusal for computed text, and `text`
retains the original spelling. Tag and attribute grammar is context-free;
namespace-specific validity is checked where the namespace is known. Raw
well-formed names remain available independently of vocabulary checks at
literals. A tag literal accepts a listed HTML name (ASCII-insensitive), an
exact-case SVG name, or a grammar-valid hyphenated name. An exact `aria-`
prefix requires a listed ARIA spelling at a literal. The lists come from the
public parser vocabulary; there is no platform copy. Unknown names explain
the explicit raw constructor, with spelling suggestions up to two edits
including an adjacent transposition. The hyphen rule precedes a MathML
name diagnostic and does not supply a namespace. Attribute literals `class`
and `data-testid` direct an author to
their dedicated builders; computed names apply grammar only.

A `Method` is a nonempty HTTP token excluding `CONNECT`, `TRACE` and `TRACK`
in every ASCII case. A literal containing lowercase is refused unless Fetch
would normalize it: DELETE, GET, HEAD, OPTIONS, POST and PUT. Computed methods
retain Fetch's grammar and forbidden-method check, including an explicitly
computed lowercase custom method. Requests, File factories and defaulted props
hold this one concrete Method type, except an upload's, which is an
`UploadMethod`: a `Method` other than every ASCII spelling of GET or HEAD,
which carry no body. A literal one is checked while compiling and a computed
one answers `NoBody`; the rule never rewrites the retained method.

The authoring API as it stands (`Engine.roc`). Types are abbreviated; `ctx` is
the context a value or handler is used in.

**The authoring API is the whole public surface.** It is everything reachable
through the modules `platform/main.roc` exposes, including members inherited
through aliases. Nothing in it mentions, requires or returns a type an app
cannot name. The reactive and storage
types `Signal`, `State`, `HandlerOf`, `Prop`, `RowRef`, `Selection`, `Cell`, `Cells`, `Store` and `Table` are
opaque wrappers whose methods are documented here, and the contexts, `Elem`,
`Attr`, `KeyReach`, `Write`, `Reach`, `Stored`, `Reaction`, `Program(st)`,
`Registration` and `Outbox` are aliases of opaque types in the internal
`Core` module, which holds the implementation. `Core` is not exposed, so an
app can neither name a representation nor call the interfaces only hosts and
harnesses use (`Core.driver`, `mount`, `event`, `result`, `take_cmds`,
`settled`, the effect and work counters); the generated API docs list the
authoring API and nothing else. `Request`, `Command`, `Result`, `WorkFault`,
`FileError`, `HttpError`, `Pointer`, `Key`, `QueryPlan` and `Window` are plain data and
stay structural; `Boot` and `ProgramProps` are nominal records with defaulted
fields, built and read as records. `Remote` is a transparent nominal type over a record, so an app
reads and builds it as the record and calls its methods. Every member of an
aliased type is public. Operations only the engine may perform are functions
of internal namespaces such as `Core` and `TableCore`, never members of types
an app can name. Apps import `Table` from `Engine`; its representation and
bookkeeping remain internal.

`Handler(ctx)` and `FilesHandler(ctx)` are aliases of `HandlerOf` at
`Str` and `Received`, so both use one family of reducers, decisions and
composition methods. `Policy` is a nominal props record with defaulted
fields. A payload kind and its decoder are Core-only: an app chooses one
through an attach function rather than supplying an unchecked codec.

```roc
HandlerOf.from_payload_by : HandlerOf(ctx, q), Signal(ctx, b), (b, p -> q) -> HandlerOf(ctx, p)
HandlerOf.filter_map : HandlerOf(ctx, q), (p -> Try(q, _)) -> HandlerOf(ctx, p)
HandlerOf.filter_map_by : HandlerOf(ctx, q), Signal(ctx, b), (b, p -> Try(q, _)) -> HandlerOf(ctx, p)
HandlerOf.when : HandlerOf(ctx, p), Signal(ctx, Bool) -> HandlerOf(ctx, p)
on_checked : HandlerOf(ctx, Bool) -> Attr(ctx)
Html.Choices(a) := { key : a -> Str, label : a -> Str }
Html.checkbox : Signal(ctx, Str), Signal(ctx, Bool), List(Attr(ctx)), HandlerOf(ctx, Bool) -> Elem(ctx)
Html.select : Signal(ctx, Str), Signal(ctx, a), Signal(ctx, List(a)), Html.Choices(a), List(Attr(ctx)), HandlerOf(ctx, [Chose(a), NotOffered]) -> Elem(ctx) where [a.is_eq : a, a -> Bool]

# Program entry
program : (() -> Elem(Root)) -> Program({})
ProgramProps := { storage_keys : List(Str) ?? [], session_keys : List(Str) ?? [], max_inflight : U64 ?? 32,
                  media : List(Str) ?? [], zone_days : U16 ?? 366 }
program_boot : ProgramProps, (Boot -> Elem(Root)) -> Program({})
program_store : ProgramProps, (Boot -> Store(st, h)),
                (Boot -> Elem(StoreRoot(st))) -> Program(st)         # store held beside the sites
program_startup : ProgramProps, Entries(route), (route -> Elem(Root)) -> Program({})
program_startup_store : ProgramProps, Entries(route), (route -> Store(st, h)),
                        (route -> Elem(StoreRoot(st))) -> Program(st)
environment : {} -> Ask(Boot, [Refused])         # live facts arrive through an ordinary result
Root                                          # the top context of a program without a store
StoreRoot(st)                                 # the top context of a program whose store's storage is st
Boot := { url : Str ?? "/", storage : List((Str, Str)) ?? [], online : Bool ?? True,
          visible : Bool ?? True, storage_available : Bool ?? True, media : List((Str, Bool)) ?? [],
          now_ms : I64 ?? 0, seed : U128 ?? 0, languages : List(Str) ?? ["en-US"], zone : Zone ?? utc,
          session : List((Str, Str)) ?? [], session_available : Bool ?? True,
          primary_modifier : [Ctrl, Meta] ?? Ctrl }
Zone                                          # opaque: made only by boot and utc
Zone.name : Zone -> Str                       # the browser's IANA name, or ""
Zone.offset_at : Zone, I64 -> Try(I32, [OutsideZone])   # minutes east of UTC within the span
utc : Zone
boot_media : Boot, Str -> Try(Bool, [Undeclared])
boot_session : Boot, Str -> Try(Str, [Missing])
guard_leave : Signal(ctx, Bool) -> Elem(ctx)
Paste : [Text(Str), TooLarge]
Program(st)                                   # opaque; the app binds it as `main`, and st is inferred as the platform's Store
Program.with_workers : Program(st), List(Registration) -> Program(st)   # the worker catalogue
Registration                                  # opaque: a task or preparation; Worker makes one
mounts : Program(st) -> U64                 # check the default first page at compile time
Program.with_ports : Program(st), List(PortRegistration) -> Program(st) # the ports the page supplies
PortRegistration                              # opaque: a port's name and shape; Port makes one

# Deterministic initial entries
EntryPath                                      # checked canonical root-relative path
EntryPath.from_str : Str -> Try(EntryPath, [InvalidEntryPath(Str)])
EntryPath.from_quote : Str -> Try(EntryPath, [BadQuotedBytes(Str)])
EntryPath.text : EntryPath -> Str
EntryPath.link : EntryPath -> Web.Link
EntryProps := { namespace : Web.Namespace ?? Html, prefix : Web.Prefix ?? Unprefixed,
                local : Str ?? "div", fallback : [None, Some(EntryPath)] ?? None }
Entries(route)                                 # immutable routes, fixed inputs, no live instance storage
entries : EntryProps, List({ path : EntryPath, route : route }) -> Entries(route)
    where [route.is_eq : route, route -> Bool, route.to_hash : route, Hasher -> Hasher]
Entries.path : Entries(route), route -> Try(EntryPath, [NotAnEntry])
    where [route.is_eq : route, route -> Bool, route.to_hash : route, Hasher -> Hasher]

# Explicit deferred content
Html.Static                                   # checked fixed markup or escaped text; no live readers
Html.Static.from_quote : Str -> Try(Html.Static, [BadQuotedBytes(Str)])
Html.Static.text : Str -> Html.Static
Html.PlaceholderProps(ctx) := { ready : Signal(ctx, Bool) ?? const(True) }
Html.placeholder : Html.PlaceholderProps(ctx), Html.Static, (() -> Elem(ctx)) -> Elem(ctx)

# Signals
const : a -> Signal(ctx, a)
Signal.map : Signal(ctx, a), (a -> b) -> Signal(ctx, b)
Signal.map2 : Signal(ctx, a), Signal(ctx, b), (a, b -> c) -> Signal(ctx, c)   # what the record builder calls:
                                              # { a: va, b: vb }.Engine.Signal is a Signal of the record
Signal.lift : Signal(ctx, a) -> Signal(In(ctx, s), a)
Signal.lift_row : Signal(ctx, a) -> Signal(row, a)                  # row is a Row or a ViewRow:
    where [row.row_key : () -> KeyReach(row, ctx, k)]                 # an each row or a table view row
Signal.from_quote : Str -> Try(Signal(ctx, Str), [BadQuotedBytes(Str)])
Signal.from_interpolation : List(Str) -> Try((Iter(part) -> Signal(ctx, Str)), [InvalidInterpolation(Str)])
    where [part.to_text_signal : part -> Signal(ctx, Str)]
Signal.to_text_signal : Signal(ctx, a) -> Signal(ctx, Str) where [a.to_str : a -> Str]


# The store: cells, their description and the store built from it
cell : a -> Cells(whole, a, Cell(whole, a))                       # one cell starting at a value; a store of
                                              # one cell: Engine.cell(x).map(|c| { c: c })
table : Table(k, v)                                               # one cell holding rows by key, from its start;
        -> Cells(whole, Table(k, v), Cell(whole, Table(k, v)))    # k has is_eq and to_hash
ordered_table : OrderedTable(k, v)                                # one cell holding rows by key in a placed order
        -> Cells(whole, OrderedTable(k, v), Cell(whole, OrderedTable(k, v)))
selectable_table : { rows : Table(k, v), selectable : (k, v -> Bool) }          # a table and the cell of its selected rows
        -> Cells(whole, (Table(k, v), RowPicks(k)), SelectableTable(whole, k, v))
selectable_ordered_table                      # the same for an OrderedTable, with SelectableOrderedTable
Selectable(st, tb, k, v) : { rows : Cell(st, tb), selection : RowSelection(st, k), rules : RowRules(tb, k, v) }
RowSelection.select, .add, .remove : RowSelection(st, k), List(k) -> Write(st)
RowSelection.clear : RowSelection(st, k) -> Write(st)
RowSelection.show : RowSelection(st, k), k -> Write(st)
RowSelection.len_with_hidden : RowSelection(st, k) -> Signal(ctx, U64)
RowSelection.rows : RowSelection(st, k) -> Selection(ctx, k, Bool)
selected_in : SelectableTable(st, k, v), { query : Signal(ctx, q), plan : (q -> QueryPlan(k, v, s)) },
        (ShownSelected(In(ctx, Tallied(q, k)), k) -> Elem(In(ctx, Tallied(q, k)))) -> Elem(ctx)   # how many of them a view shows, and which if one
ShownSelected(ctx, k) : { count : Signal(ctx, U64), only : Signal(ctx, [One(k), NotOne]) }
handle_shown : SelectableTable(st, k, v), { query, plan as above }, (Iter(k), p -> List(Write(st))) -> HandlerOf(ctx, p)
selected_in_ordered, handle_shown_ordered     # the same for an ordered table, with the `keep` of its view
Cells(whole, st, h)                           # opaque: a description; { a: .., b: .. }.Engine.Cells
Cells.map2 : Cells(whole, a, ha), Cells(whole, b, hb), (ha, hb -> hc)
             -> Cells(whole, (a, b), hc)      # what the record builder calls
Cells.map : Cells(whole, st, h), (h -> k) -> Cells(whole, st, k)
Cells.with_reset : Cells(whole, st, h), (h, Write(whole) -> k) -> Cells(whole, st, k)
store : tag, Cells(Stored(tag, st), st, h) -> Store(Stored(tag, st), h)
Stored(tag, st)                               # opaque: the type of the store `tag` names
Store.cells : Store(st, h) -> h
Store.with_initial : Store(st, h), Cell(st, a), a -> Store(st, h)   # a start: a table's changes stay empty
Store.after : Store(st, h), List(Write(st)) -> Store(st, h)      # one pure turn; written tables record this list,
                                              # unrelated tables retain their last writing turn
Store.read : Store(st, h), Cell(st, a) -> a
Reach(ctx, st)                                # opaque: how the context ctx reaches the store
# Everything below that reads or writes a cell in a context asks of that context:
#     where [ctx.store : () -> Engine.Reach(ctx, st)]
Cell.signal : Cell(st, a) -> Signal(ctx, a)
Cell.state : Cell(st, a) -> State(ctx, a)     # the cell as a State of the calling context
Cell.set : Cell(st, a), a -> Write(st)
Cell.update : Cell(st, a), (a -> a) -> Write(st)
Write(st)                                     # opaque: one write to the store

# Decisions: one pure function from a reading to a list of writes
handle : (p -> List(Write(st))) -> HandlerOf(ctx, p)                # given the event's payload
handle_by : Signal(ctx, b), (b, p -> List(Write(st))) -> HandlerOf(ctx, p)   # b read before the decision's own writes
does : List(Write(st)) -> HandlerOf(ctx, p)                          # a list that needs neither payload nor reading
react : (r, result -> List(Write(st))) -> Reaction(ctx, r, result)          # given what the request was issued for
react_by : Signal(ctx, b), (b, r, result -> List(Write(st))) -> Reaction(ctx, r, result)

# Local state and handlers
state : s, (State(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
State.signal : State(ctx, s) -> Signal(ctx, s)
HandlerOf(ctx, p)                             # opaque: a handler of payload p
Handler(ctx) : HandlerOf(ctx, Str)              # text events
FilesHandler(ctx) : HandlerOf(ctx, Received)    # file events; same constructors and methods
State.update : State(ctx, s), (s -> s) -> HandlerOf(ctx, p)
State.update_by : State(ctx, s), Signal(ctx, b), (s, b -> s) -> HandlerOf(ctx, p)
State.set_value : State(ctx, s), (s, p -> s) -> HandlerOf(ctx, p)
State.set_value_by : State(ctx, s), Signal(ctx, b), (s, b, p -> s) -> HandlerOf(ctx, p)
State.on_result : State(ctx, s), (s, a, result -> s) -> Reaction(ctx, a, result)
State.lift, State.lift_row, HandlerOf.lift, HandlerOf.lift_row
HandlerOf.also : HandlerOf(ctx, p), HandlerOf(ctx, p) -> HandlerOf(ctx, p)  # both for one event, in order
Reaction.also : Reaction(ctx, a, result), Reaction(ctx, a, result) -> Reaction(ctx, a, result)

# Browser names (public Web module, with Engine aliases)
Tag, AttrName, EventType, Method, UploadMethod   # opaque; retain authored spelling
Web.Tag.from_str : Str -> Try(Tag, [NotATag(Str)])
Web.AttrName.from_str : Str -> Try(AttrName, [NotAnAttribute(Str)])
Web.EventType.from_str : Str -> Try(EventType, [NotAnEventType(Str)])
Web.Method.from_str : Str -> Try(Method, [NotAMethod(Str)])
Web.UploadMethod.from_str : Str -> Try(UploadMethod, [NotAMethod(Str), NoBody(Str)])
# Each has from_quote : Str -> Try(Self, [BadQuotedBytes(Str)]),
# text : Self -> Str and is_eq : Self, Self -> Bool.

# Structure
element : Tag, List(Attr(ctx)), List(Elem(ctx)) -> Elem(ctx)
text : Str -> Elem(ctx)
text_s : Signal(ctx, Str) -> Elem(ctx)
when : Signal(ctx, Bool), (() -> Elem(ctx)), (() -> Elem(ctx)) -> Elem(ctx)
switch : Signal(ctx, k), List(k), (k -> Elem(ctx)) -> Elem(ctx)
remount_on : Signal(ctx, k), (() -> Elem(ctx)) -> Elem(ctx)         # built again when the key changes; k has is_eq
derive : Signal(ctx, a), (Signal(In(ctx, a), a) -> Elem(In(ctx, a))) -> Elem(ctx)
resource : Signal(ctx, a), { init : s, pending : (s, a -> s), plan : (a -> List(Ask(o, e))), resolve : (s, a, Try(o, e) -> s) },
           (Signal(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
Remote(output, error) := { request : [Idle, Pending],                 # what Worker.resource and
                           answer : [Unanswered, Answered(output), Failed(error)] }  # Port.resource hold
Remote.answered : Remote(output, error) -> Try(output, [NoAnswer])      # kept while Pending
gather : asker, Signal(ctx, List(input)),                                  # one request per input
         (Signal(In(ctx, Gathered(output, error)), Gathered(output, error)) -> Elem(...)) -> Elem(ctx)
Gathered(output, error) : { all : Remote(List(output), error), jobs : List(JobState(output, error)), working : U64 }
JobState(output, error) : [Working, Answered(output), Failed(error)]
Rows(item)                                    # opaque: items in order, each with a text key of its own
Rows.from_list : List(item), (item -> Str) -> Try(Rows(item), [DuplicateKey(Str)])     # the first key two items share
Rows.distinct : List(item), (item -> Str) -> Rows(item)                 # the first item of each key
Rows.by_position : List(item) -> Rows(item)                             # keys "0", "1", ...
Rows.slice : Rows(item), { start : U64, count : U64 } -> Rows(item)     # the rows there are, with their keys; copies none
Rows.union : Rows(item), Rows(item) -> Rows(item)                       # the first's rows, then those of the second whose keys it lacks
Rows.to_list : Rows(item) -> List(item)
Rows.keys : Rows(item) -> List(Str)                                     # in order
Rows.len : Rows(item) -> U64
each : Signal(ctx, Rows(item)), (RowRef(ctx, item) -> Elem(Row(ctx, item))) -> Elem(ctx)
RowRef.key : RowRef(o, item) -> Signal(Row(o, item), Str)
RowRef.field : RowRef(o, item), (item -> a) -> Signal(Row(o, item), a)
RowRef.item : RowRef(o, item) -> Signal(Row(o, item), item)         # the whole item
RowRef.select : RowRef(o, item), Selection(o, Str, v) -> Signal(Row(o, item), v)   # = selection.select()
Row(outer, item), ViewRow(outer, k)           # an each row (text key, item); a table view row (table key)
KeyReach(row, outer, k)                       # opaque: answered by Row.row_key and ViewRow.row_key only
Selection(outer, k, v)                        # what a drawn row sees as a function of its key
keyed : Signal(ctx, k), v, v -> Selection(ctx, k, v) where [k.is_eq]
keyed_maybe : Signal(ctx, [Selected(k), Unselected]), v, v -> Selection(ctx, k, v) where [k.is_eq]
keyed_table : Cell(st, Table(k, a)), (Try(a, [Missing]) -> v) -> Selection(ctx, k, v)
    where [ctx.store : () -> Reach(ctx, st), k.is_eq, k.to_hash]
Selection.select : Selection(outer, k, v) -> Signal(row, v)
    where [row.row_key : () -> KeyReach(row, outer, k)]               # directly in a row whose key is k
Selection.lift : Selection(ctx, k, v) -> Selection(In(ctx, s), k, v)
Selection.lift_row : Selection(ctx, k, v) -> Selection(row, k, v) where [row.row_key : () -> KeyReach(row, ctx, j)]
TableViewProps(ctx, q, k, v, s) := { query : Signal(ctx, q), plan : (q -> QueryPlan(k, v, s)), window : Signal(ctx, Window),
            count : RowCount ?? Uncounted, ranges : RowRanges(ctx, k, v) ?? Unranged }
RowCount : [Uncounted, Counted(AttrName)]                              # rows kept, in an attribute of the parent
RowRanges(ctx, k, v) : [Unranged, Ranged(ViewRanges(ctx, k)), Selecting(RowGestures(ctx, k, v))]
view_ranges : { event : EventType, order : AttrName, read : (Str -> AskedRanges(t)),
            on_keys : HandlerOf(ctx, Try(List(RangeKeys(t, k)), [OrderChanged])) } -> ViewRanges(ctx, k)
AskedRanges(t) : { order : U64, windows : List({ tag : t, window : Window }) }
RangeKeys(t, k) : { tag : t, keys : List(k) }
row_gestures : Selectable(st, tb, k, v), RowGesturesProps(ctx, k) -> RowGestures(ctx, k, v)   # select the rows of a view by clicks and keys
RowGesturesProps(ctx, k) := { event : EventType, order : AttrName, answer : AttrName, read : (Str -> AskedGesture),
            on_change : [NoHandler, Runs(HandlerOf(ctx, Chosen(k)))] ?? NoHandler, on_activate : [NoHandler, Runs(HandlerOf(ctx, k))] ?? NoHandler,
            on_menu : [NoHandler, Runs(HandlerOf(ctx, List(k)))] ?? NoHandler, on_move : [NoHandler, Runs(HandlerOf(ctx, Moved(k)))] ?? NoHandler }
table_number : Selectable(st, tb, k, v) -> U64                        # the same for two lists of one table
AskedGesture : { number : U64, order : U64, gesture : Gesture }
Gesture : [Only(U64), Toggle(U64), ToggleAlone(U64), ToggleFocus, Extend(U64), Drag({ from : U64, to : U64 }), Everything, Nothing, Step({ by : I64, extend : Bool }), Activate([Focus, At(U64)]), Show, Menu(U64), Lift(U64), Drop([At(U64), End])]
Moved(k) : { keys : List(k), place : Place(k) }                       # dragged rows, before a row or last
Chosen.len_with_hidden : Chosen(k) -> U64
Chosen.keys_with_hidden : Chosen(k) -> List(k)
table_view : Cell(st, Table(k, v)), TableViewProps(ctx, q, k, v, s),
            (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)   # q has is_eq, s has order_relative_to
OrderedViewProps(ctx, k, v) := { window : Signal(ctx, Window), count, ranges as above }
ordered_view : Cell(st, OrderedTable(k, v)), OrderedViewProps(ctx, k, v),
            (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)   # the table's order
OrderedViewWhereProps(ctx, q, k, v) := { query : Signal(ctx, q), keep : (q -> (k, v -> Bool)), window : Signal(ctx, Window), count, ranges as above }
ordered_view_where : Cell(st, OrderedTable(k, v)), OrderedViewWhereProps(ctx, q, k, v),
            (template as above) -> Elem(ctx)                                                        # q has is_eq
QueryPlan(k, v, s) : { keep : k, v -> Bool, sort : k, v -> s }        # ties broken by table entry serial
Order.Pair(a, b), Order.Direction(a), Order.Utf8
Order.pair : a, b -> Pair(a, b)
Order.asc, Order.desc : a -> Direction(a)
Order.directed : a, Bool -> Direction(a)
Order.utf8 : Str -> Utf8
Order.compare : a, a -> [Before, Same, After] where [a.order_relative_to : a, a -> [Before, Same, After]]

Window : { start : U64, count : U64 }
every_row : Window                            # the window that draws every row a view keeps

# Attributes and events
attr : AttrName, Str -> Attr(ctx)
attr_s : AttrName, Signal(ctx, Str) -> Attr(ctx)
class, class_s, test_id, test_id_s
attr_presence : AttrName, Signal(ctx, [Absent, Present(Str)]) -> Attr(ctx)
                                              # explicit presence; empty text remains present
on : EventType, Handler(ctx) -> Attr(ctx)          # bare event type; text kind, no policy
Policy := { prevent : Bool ?? False, stop : Bool ?? False }
on_with : EventType, Policy, Handler(ctx) -> Attr(ctx)
on_click : HandlerOf(ctx, Click) -> Attr(ctx)
on_click_with : Policy, HandlerOf(ctx, Click) -> Attr(ctx)
Click : { ctrl : Bool, alt : Bool, shift : Bool, meta : Bool, link : [NoLink, Link({ href : Str, target : Str, download : Bool })] }
Pointer : { id : U32, kind : [Mouse, Pen, Touch, Other],
            button : [None, Main, Middle, Secondary, Back, Forward, Other(U8)],
            buttons : U16, modifiers : { shift : Bool, ctrl : Bool, alt : Bool, meta : Bool },
            primary : Bool, at : [Outside, In({ zone : Str, x : U16, y : U16 })] }
Key : { key : Str, code : Str, ctrl : Bool, alt : Bool, shift : Bool,
        meta : Bool, repeat : Bool, composing : Bool, heard : Chord }
Chord                                        # opaque; compares with ==
Chord.plain : Str -> Chord
Chord.with_ctrl, Chord.with_alt, Chord.with_shift, Chord.with_meta : Chord -> Chord
Chord.primary : Chord -> Chord               # the system's modifier: Meta on Apple systems, else Ctrl
Keymap                                       # opaque ordered chords with policies
Keymap.prevent, Keymap.keep : List(Chord) -> Keymap
Keymap.every : Keymap
Keymap.concat : Keymap, Keymap -> Keymap
Keymap.outside_text : Keymap -> Keymap
KeyProps(ctx) := { keymap : Signal(ctx, Keymap), on : [Down, Up] ?? Down, stop : Bool ?? False }
DocumentKeyProps(ctx) := { keymap : Signal(ctx, Keymap), on : [Down, Up] ?? Down, stop : Bool ?? False }
OutsideRows(ctx)                             # opaque state-free evidence; Root and In outside rows
on_key : KeyProps(ctx), HandlerOf(ctx, Key) -> Attr(ctx)
on_document_key : DocumentKeyProps(ctx), HandlerOf(ctx, Key) -> Attr(ctx)
                                              where [ctx.outside_rows : () -> OutsideRows(ctx)]
on_pointer : [Down, Move, Up, Cancel], HandlerOf(ctx, Pointer) -> Attr(ctx)
on_pointer_capture : HandlerOf(ctx, Pointer) -> Attr(ctx)  # pointerdown; capture before dispatch
on_pointer_paced : HandlerOf(ctx, Pointer) -> Attr(ctx)    # pointermove; newest report per pointer
Prop(a)                                      # opaque: a closed property row and its value encoding
Prop.value : Prop(Str)                        # input, textarea, select, option; guarded live value
Prop.checked : Prop(Bool)                     # input's checked state
Prop.pointer_zone : Prop(Str)                 # any element; empty key marks no zone; no attribute mirror
prop : Prop(a), a -> Attr(ctx)
prop_s : Prop(a), Signal(ctx, a) -> Attr(ctx)
ref : Str -> Attr(ctx)                        # named focus reference
ref_s : Signal(ctx, Str) -> Attr(ctx)          # reactive name; allowed in a row; empty names nothing

# Reference commands
Align : [Start, Center, End, Nearest]
Edge : [Keep, Start, End, Px(U32)]
ScrollBehavior : [Auto, Instant, Smooth]
ScrollProps := { block : Align ?? Nearest, inline : Align ?? Nearest, behavior : ScrollBehavior ?? Auto }
scroll_into_view : Str, ScrollProps -> [ScrollIntoView(Str, { block : Align, inline : Align, behavior : ScrollBehavior })]

# Files
File                                          # opaque handle: a file, or a range of one
File.name, File.mime : File -> Str
File.size : File -> U64                       # bytes in this file or range
File.slice : File, { start : U64, len : U64 } -> Try(File, [OutsideFile])   # a range of it
File.spans : File, U64 -> Try(List({ start : U64, len : U64 }), [ZeroChunk])   # ranges of n bytes covering it, for read!
File.read_bytes : File, ReadProps -> Ask(List(U8), FileError)
File.read_utf8 : File, ReadProps -> Ask(Str, FileError)
ReadProps := { max_bytes : U64 ?? 8388608 }    # under the page's maxFileBytes
File.upload : File, UploadProps -> Ask(Response, HttpFailure)        # the file as an HTTP body
UploadProps := { url : Str, method : UploadMethod ?? "POST", headers : List((Str, Str)) ?? [],
                 timeout : [Unlimited, Ms(Milliseconds)] ?? Unlimited, credentials : Credentials ?? SameOrigin,
                 max_bytes : U64 ?? 8388608 }
File.sha256 : File -> Ask(List(U8), FileError)      # 32 digest bytes
File.object_url : File -> Ask(Str, FileError)       # URL valid while the handle lives
File.download : File, { name : [Same, Named(Str)] ?? Same } -> Command
FileType.make : { label : Str, mime : Str, extensions : List(Str) } -> Try(FileType, [InvalidFileType(Str)])
File.save_target : File -> Try(SaveTarget, [ReadOnly])
File.read_only : File -> File
SaveTarget.name : SaveTarget -> Str
SaveTarget.same_entry, SaveTarget.is_eq : SaveTarget, SaveTarget -> Bool
File.open : File.OpenProps -> Ask(File.OpenResult, File.OpenError)
File.save_as : File.Contents, File.SaveAsProps -> Ask(File.SaveAsResult, File.SaveAsError)
SaveTarget.replace : SaveTarget, File.Contents, SaveTarget.ReplaceProps -> Ask(File, SaveTarget.ReplaceError)
File.Contents : [Bytes(List(U8)), Copy(File)]
File.fetch : File.FetchProps -> Ask(Fetched, FetchFailure)
File.FetchProps := { url : Str, method : Method ?? "GET", headers : List((Str, Str)) ?? [],
                timeout : [Unlimited, Ms(U32)] ?? Unlimited, cache : Cache ?? Default,
                credentials : Credentials ?? SameOrigin }
Fetched : { status : U16, headers : List((Str, Str)), body : File }
FetchFailure : [Network(Str), Timeout, TooLarge, Refused]
FetchError : [Network(Str), Timeout, Status(U16), TooLarge, Refused]
# In a worker job only (a task's run!, a preparation's prepare!; effects):
File.read! : File, { start : U64, len : U64 } => Try(List(U8), [Unreadable, OutsideFile])
File.contents! : File => Try(List(U8), [Unreadable])
File.contents_utf8! : File => Try(Str, [Unreadable, InvalidUtf8])
Files.build! : { name : Str, mime : [Auto, Mime(Str)] ?? Auto,
                start_from : [Empty, From(File)] ?? Empty } => Builder
Builder.append! : Builder, List(U8) => Try({}, [TooLarge])   # past maxOutputBytes
                                              # a builder used after the call that opened it: contract error
Builder.append_file! : Builder, File => {}                    # by reference
Builder.finish! : Builder => File
Received : { files : List(File), refused : U64 }
on_files : [Change, Drop, Paste], FilesHandler(ctx) -> Attr(ctx)

# Effects
Cache : [Default, NoStore, Reload, NoCache, ForceCache]
Credentials : [SameOrigin, Include]
HttpProps := { url : Str, method : Method ?? "GET", headers : List((Str, Str)) ?? [], body : Str ?? "",
               timeout : [Unlimited, Ms(Milliseconds)] ?? Unlimited, cache : Cache ?? Default,
               credentials : Credentials ?? SameOrigin, max_bytes : U64 ?? 8388608 }
Ask(output, error)                             # opaque: request and retained reader
Ask.map_ok : Ask(a, e), (a -> b) -> Ask(b, e)
Ask.map_err : Ask(o, a), (a -> b) -> Ask(o, b)
Ask.map : Ask(a, e), (Try(a, e) -> Try(b, f)) -> Ask(b, f)
Ask.sent : Ask(o, e) -> Request
ask_of : asker, input -> Ask(output, error)     # request/result protocol, adapted once
raw : Request -> Ask(Result, [])
command : Command -> Ask(output, error)
Response : { status : U16, headers : List((Str, Str)), body : Str }
HttpFailure : [Network(Str), Timeout, TooLarge, Refused]
http : HttpProps -> Ask(Response, HttpFailure)
http_body : HttpProps -> Ask(Str, HttpError)
timer, interval : U32 -> Ask(I64, [Refused])
again : {} -> Ask({}, error)
popstate : {} -> Ask(Str, [Refused])
online_changes, visibility_changes : {} -> Ask(Bool, [Refused])
media_changes : Str -> Ask(Bool, [Refused])
storage_get, session_get : Str -> Ask(Str, [Missing, Refused])
storage_changes : Str -> Ask([Set(Str), Removed], [Refused])
storage_write_failures : {} -> Ask({ store : [Local, Session], key : Str, reason : [Quota, Unavailable] }, [Refused])
Transfer : { direction : [Sending, Receiving], done : U64, total : [Known(U64), Unknown] }
ProgressReaction(ctx, a)                       # opaque: separate from a final-result reaction
ProgressProps := { every_ms : U32 ?? 100 }     # floor 16 ms
react_progress : (a, Transfer -> List(Write(st))) -> ProgressReaction(ctx, a)
                  where [ctx.store : () -> Reach(ctx, st)]
State.on_progress : State(ctx, s), (s, a, Transfer -> s) -> ProgressReaction(ctx, a)
Reaction.with_progress : Reaction(ctx, a, result), ProgressProps, ProgressReaction(ctx, a) -> Reaction(ctx, a, result)
watch : Signal(ctx, a), (a -> List(Ask(o, e))), Reaction(ctx, a, Try(o, e)) -> Elem(ctx)
watch_changes : Signal(ctx, a), (a -> List(Ask(o, e))), Reaction(ctx, a, Try(o, e)) -> Elem(ctx)
keep_current : Signal(ctx, a), (a -> List(Ask(o, e))), Reaction(ctx, a, Try(o, e)) -> Elem(ctx)   # keeps work; latest step answers
watch_latest : Signal(ctx, a), (a -> List(Ask(o, e))), Reaction(ctx, a, Try(o, e)) -> Elem(ctx)   # supersedes
outbox : Sender(ctx, item), (Outbox(In(ctx, Posts(item)), item) -> Elem(In(ctx, Posts(item)))) -> Elem(ctx)
Outbox.post : Outbox(ctx, item), item -> HandlerOf(ctx, p)
Outbox.post_by : Outbox(ctx, item), Signal(ctx, a), (a, p -> List(item)) -> HandlerOf(ctx, p)
Outbox.on_result : Outbox(ctx, item), (a, result -> List(item)) -> Reaction(ctx, a, result)
Outbox.lift : Outbox(ctx, item) -> Outbox(In(ctx, t), item)
Outbox.lift_row : Outbox(ctx, item) -> Outbox(row, item)
                  where [row.row_key : () -> KeyReach(row, ctx, k)]
on_post : (item -> List(Ask(o, e))), Reaction(ctx, item, Try(o, e)) -> Sender(ctx, item)
on_post_by : Signal(ctx, reading), (reading, item -> List(Ask(o, e))), Reaction(ctx, item, Try(o, e)) -> Sender(ctx, item)
Sender.restarted_by : Sender(ctx, item), Signal(ctx, k) -> Sender(ctx, item)
outbox_cell : {} -> Cells(whole, Posts(item), OutboxCell(whole, item))
OutboxCell.post : OutboxCell(st, item), item -> Write(st)
OutboxCell.sent_by : OutboxCell(st, item), Sender(StoreRoot(st), item) -> StoreSender(st)
OutboxCell.outbox : OutboxCell(st, item) -> Outbox(ctx, item)
                    where [ctx.store : () -> Reach(ctx, st)]
Store.sending : Store(st, h), List(StoreSender(st)) -> Store(st, h)   # one for each outbox
Store.posted : Store(st, h), OutboxCell(st, item) -> List(item)      # what the last `after` posted
ignore : {} -> Reaction(ctx, a, result)
on_cleanup : Str, Signal(ctx, a), (a -> List(Command)) -> Elem(ctx)   # an awaited request does not compile
cleanup : Str -> Elem(ctx)
# Generic request data used by Ask.sent. The Web asks above provide typed answers.
ServiceRequest, ServiceCommand, ServiceResult       # opaque platform data
Request : [ServiceRequest(ServiceRequest), ServiceCommand(ServiceCommand), Self,
       ViewTransition(List(Str)), Focus(Str), Blur(Str), SelectText(Str), ApplyValue(Str), FocusInPlace(Str),
       ScrollIntoView(Str, { block : Align, inline : Align, behavior : ScrollBehavior }),
       ScrollTo(Str, { top : Edge, left : Edge, behavior : ScrollBehavior })]
Command : [ServiceCommand(ServiceCommand), ViewTransition(List(Str)),
       Focus(Str), Blur(Str), SelectText(Str), ApplyValue(Str), FocusInPlace(Str),
       ScrollIntoView(Str, { block : Align, inline : Align, behavior : ScrollBehavior }),
       ScrollTo(Str, { top : Edge, left : Edge, behavior : ScrollBehavior })]
Result : [ServiceResult(ServiceResult), Now, Refused]
FileError : [Unreadable, TooLarge, InvalidUtf8, Unavailable, Refused, OutsideFile]
PortMessage : { json : Str, blobs : List(List(U8)), files : List(File) }
PortFailure : [Threw(Str), TooLarge, Closed]
PortDelivery : [Latest, Every(U32)]
WorkFault : [Contract, ResourceLimit, OutOfMemory, AppCrash, ExpectFailed, Unavailable, Executor, Internal]
HttpError : [Network(Str), Timeout, Status(U16), TooLarge, Refused]
```

`Clipboard` builds one clipboard item with its plain-text representation:

```roc
Clipboard.text : Str -> Ask({}, [NotAllowed, Unavailable, Refused])
Clipboard.html : { html : Str, text : Str } -> Ask({}, [NotAllowed, Unavailable, Refused])
Html.on_paste_text : HandlerOf(ctx, Paste) -> Attr(ctx)
```

`Engine.Table` (`engine/Engine.roc`) is the value a table cell holds. Its key type
has `is_eq` and `to_hash`:

```roc
Table(k, v)                                   # opaque: rows by key and this turn's changes
Table.from_list : List({ key : k, row : v })
                  -> Try(Table(k, v), [DuplicateKey(k)])                # the first key two rows share
Table.empty : {} -> Table(k, v)                                         # no rows
Table.insert : Table(k, v), k, v -> Table(k, v)                         # a key the table holds: unchanged
Table.put : Table(k, v), k, v -> Table(k, v)                            # insert or replace
Table.replace : Table(k, v), k, v -> Table(k, v)                        # a missing key: unchanged
Table.update : Table(k, v), k, (v -> v) -> Table(k, v)                  # a missing key: unchanged
Table.remove : Table(k, v), k -> Table(k, v)                            # a missing key: unchanged
Table.update_all : Table(k, v), (k, v -> v) -> Table(k, v)              # change every row: a whole rewrite
Table.get : Table(k, v), k -> Try(v, [Missing])
Table.contains : Table(k, v), k -> Bool
Table.len : Table(k, v) -> U64
Table.fold : Table(k, v), state, (state, k, v -> state) -> state       # in no particular order
Table.to_list : Table(k, v) -> List({ key : k, row : v })               # in no particular order
Table.changes : Table(k, v) -> [Keyed(Dict(k, [Absent, Was(v)])), Rewritten]   # the last writing turn's changes
Table.inverse : Table(k, v) -> Try(List([Put(k, v), Remove(k)]), [Rewritten])   # undoes the retained writing turn
Table.apply : Table(k, v), List([Put(k, v), Remove(k)]) -> Table(k, v)

Place(k) : [First, Last, Before(k), After(k)]
OrderedWrite(k, v) : [Put(k, v, Place(k)), Move(k, Place(k)), Remove(k)]
OrderedTable(k, v)                            # opaque: rows by key in a placed order, and this turn's changes
OrderedTable.from_list : List({ key : k, row : v }) -> Try(OrderedTable(k, v), [DuplicateKey(k)])   # in list order
OrderedTable.empty : {} -> OrderedTable(k, v)
OrderedTable.len, get, contains                                         # as Table's
OrderedTable.at : OrderedTable(k, v), U64 -> Try({ key : k, row : v }, [OutOfBounds])
OrderedTable.index_of : OrderedTable(k, v), k -> Try(U64, [Missing])
OrderedTable.first, last : OrderedTable(k, v) -> Try({ key : k, row : v }, [Empty])
OrderedTable.neighbours : OrderedTable(k, v), k -> Try({ before : Try(k, [First]), after : Try(k, [Last]) }, [Missing])
OrderedTable.slice : OrderedTable(k, v), Window -> List({ key : k, row : v })
OrderedTable.fold, to_list                                              # in order
OrderedTable.insert_at : OrderedTable(k, v), k, v, Place(k) -> OrderedTable(k, v)   # a held key or missing anchor: unchanged
OrderedTable.put_at : OrderedTable(k, v), k, v, Place(k) -> OrderedTable(k, v)      # replace in place, or insert at the place
OrderedTable.replace, update, remove                                    # as Table's, keeping the order
OrderedTable.move : OrderedTable(k, v), k, Place(k) -> OrderedTable(k, v)          # missing key or anchor, self-anchor, no move: unchanged
OrderedTable.update_all : OrderedTable(k, v), (k, v -> v) -> OrderedTable(k, v)    # a whole rewrite, keeping the order
OrderedTable.changes : OrderedTable(k, v) -> [Keyed(Dict(k, [Absent, Was(v)])), Rewritten]   # rows only; a move is no row's change
OrderedTable.inverse : OrderedTable(k, v) -> Try(List(OrderedWrite(k, v)), [Rewritten])     # undoes rows and order
OrderedTable.apply : OrderedTable(k, v), List(OrderedWrite(k, v)) -> OrderedTable(k, v)
```

These operations are for apps. `changes`,
`inverse` and `apply` read and replay the retained writing turn, of a table
and of an ordered table alike; an ordered table's inverse also puts its
keys back in the order the turn began with. A later event
may read its inverse before writing; a history keeps an inverse that must
survive the next write. A pure test reads which rows its transition recorded.

`Worker` (`platform/Worker.roc`) is the typed layer over `Work` requests, and
`Wire` (`platform/Wire.roc`) the payload format it derives:

```roc
Worker.task : TaskProps(input, output, error) -> Task(input, output, error)
    where [input.Wire.Sendable, output.Wire.Sendable, error.Wire.Sendable]
Worker.TaskProps(input, output, error) := { name : Str, run! : input => Try(output, error),
    timeout : [Unlimited, Ms(U32)] ?? Unlimited, on_dispose : [Stop, Keep] ?? Stop,
    on_cancel : [Stop, Finish] ?? Stop }
Task.registration : Task(input, output, error) -> Registration
Task.name : Task(input, output, error) -> Str                            # what requests and the monitor name its jobs by
Task.ask : Task(input, output, error), input -> Ask(output, Worker.Error(error))
Task.request : Task(input, output, error), input -> Request                 # a Work request
Task.result : Task(input, output, error), Result -> Try(output, Worker.Error(error))
Worker.Error(error) : [Failed(error), Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkFault)]
Worker.Never := []                             # the error of a task that cannot fail; Wire.Sendable
Worker.preparation : PreparationProps(init, state, error) -> Preparation(init, state, error)
    where [init.Wire.Sendable, error.Wire.Sendable]
Worker.PreparationProps(init, state, error) := { name : Str, prepare! : init => Try(state, error) }
Preparation.task : Preparation(init, state, error), PreparedTaskProps(state, input, output, error)
    -> PreparedTask(init, state, input, output, error)
    where [input.Wire.Sendable, output.Wire.Sendable, error.Wire.Sendable]
Worker.PreparedTaskProps(state, input, output, error) := { name : Str,
    run! : (state, input => Try(output, error)), timeout ?? Unlimited,
    on_dispose ?? Stop, on_cancel ?? Stop }    # as TaskProps
Preparation.registration : Preparation(init, state, error), List(PreparedTaskEntry(state)) -> Registration
PreparedTask.registration : PreparedTask(init, state, input, output, error) -> PreparedTaskEntry(state)
PreparedTask.name : PreparedTask(init, state, input, output, error) -> Str
PreparedTask.ask : PreparedTask(init, state, input, output, error), Question(init, input) -> Ask(output, Worker.Error(error))
PreparedTask.request : PreparedTask(init, state, input, output, error), Question(init, input) -> Request
PreparedTask.result : PreparedTask(init, state, input, output, error), Result -> Try(output, Worker.Error(error))
Worker.PreparedTaskEntry(state)               # opaque: a preparation's task, for its registration
Worker.Question(init, input) : { init : init, input : input }
Worker.resource : work, Signal(ctx, input),         # a Task or a PreparedTask
    (Signal(In(ctx, Remote(output, Worker.Error(error))), Remote(output, Worker.Error(error))) -> Elem(...)) -> Elem(ctx)
Worker.resource_when : work, Signal(ctx, [Run(input), Skip]), ... -> Elem(ctx)
Worker.gather : work, Signal(ctx, List(input)),   # one job per input
    (Signal(In(ctx, Gathered(output, Worker.Error(error))), ...) -> Elem(...)) -> Elem(ctx)
Worker.status : Remote(output, Worker.Error(error)) -> Worker.Status(output, error)
Worker.Status(output, error) : [Unasked, Working, Answered(output), Failed(error), Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkFault)]
a.Wire.Sendable                                # a type with derived or handwritten codecs over the payload format
                                               # (a handwritten codec is generic over its format; no format type is public)
Wire.Bytes                                     # a byte payload that crosses as one block
Wire.Bytes.from_list : List(U8) -> Wire.Bytes
Wire.Bytes.to_list : Wire.Bytes -> List(U8)
```

`Port` (`platform/Port.roc`) is the typed layer over the port requests, and
`PortJson` (`platform/PortJson.roc`) the message format it derives:

```roc
Port.command : CommandProps -> Command(output)          where [output.PortJson.Sendable]
Port.CommandProps := { name : Str }
Port.call : CallProps -> Call(input, output)            where [input.PortJson.Sendable, output.PortJson.Sendable]
Port.CallProps := { name : Str, timeout : [Unlimited, Ms(U32)] ?? Unlimited }
Port.subscription : SubscriptionProps -> Subscription(arg, msg)   where [arg.PortJson.Sendable, msg.PortJson.Sendable]
Port.SubscriptionProps := { name : Str, delivery : Delivery }
registrations : ports -> List(PortRegistration) # derive an annotated record, including nested records
Command.name, Call.name, Subscription.name : ... -> Str
Command.send : Command(output), output -> [PortCommand({ port : Str, message : PortMessage, refusal : [None, TooDeep] })]
                                              # usable in a typed plan through command(...)
Call.ask : Call(input, output), input -> Ask(output, Port.Error)
Call.request : Call(input, output), input -> Request       # a PortCall
Call.result : Call(input, output), Result -> Try(output, Port.Error)
Subscription.ask : Subscription(arg, msg), arg -> Ask(msg, Port.Error)
Subscription.subscribe : Subscription(arg, msg), arg -> Request   # a PortSubscribe
Subscription.message : Subscription(arg, msg), Result -> Try(msg, Port.Error)
Port.Error : [Refused, Timeout, Threw(Str), TooLarge, Closed, Undecodable(Str), TooDeep]
Port.Delivery : [Latest, Every(U32)]
Port.resource : Call(input, output), Signal(ctx, input),
    (Signal(In(ctx, Remote(output, Port.Error)), Remote(output, Port.Error)) -> Elem(...)) -> Elem(ctx)
Port.resource_when : Call(input, output), Signal(ctx, [Run(input), Skip]), ... -> Elem(ctx)
```

`Html` (`platform/Html.roc`) is the typed element vocabulary above `Engine`:
structure (`div`, `section`, `p`, `h1`–`h3`, `ul`/`li`, `pre_s`, `link`),
controls (`button`, `action_button`, `text_input`, `number_input`, `textarea`,
`checkbox`, `radio`, `select`/`option`, `form`, `submit_button`, `file_input`,
whose props are `FileInputProps := { selection : [Single, Multiple] ?? Single,
accept : [Any, Types(Str)] ?? Any }`), accessibility attributes (`aria_label`,
`aria_invalid`, `aria_describedby`) and event helpers (`on_input`, `on_change`,
`on_focus`, `on_blur`, `on_submit`, `on_cancel`, `on_drop_files`,
`on_paste_files`, `on_pointer_down`, `on_pointer_down_capture`,
`on_pointer_move`, `on_pointer_move_paced`, `on_pointer_up`,
`on_pointer_cancel`) and zone properties (`zone`, `zone_s`). Accessible names go in `aria-label`, which the spec locators
match.

The controlled helpers are:

```roc
Html.DialogProps(ctx) := { open : Signal(ctx, Bool), on_close : HandlerOf(ctx, Bool), modal : [Modal, NonModal] ?? Modal }
Html.dialog : Str, Html.DialogProps(ctx), List(Attr(ctx)), List(Elem(ctx)) -> Elem(ctx)
Html.PopoverProps(ctx) := { open : Signal(ctx, Bool), on_toggle : HandlerOf(ctx, Bool), dismiss : [Auto, Manual] ?? Auto }

# Layout reports (Layout is plain data, with no engine dependency)
Layout.Scroll : { top : U32, left : U32 }
Layout.Size : { width : U32, height : U32 }
Layout.Seen : { intersecting : Bool, ratio_permille : U16 }
on_scroll : HandlerOf(ctx, Layout.Scroll) -> Attr(ctx)
on_size : HandlerOf(ctx, Layout.Size) -> Attr(ctx)
SeenProps := { ahead : Bool ?? False }
on_seen : SeenProps, HandlerOf(ctx, Layout.Seen) -> Attr(ctx)
Html.on_scroll : HandlerOf(ctx, Layout.Scroll) -> Attr(ctx)
Html.on_size : HandlerOf(ctx, Layout.Size) -> Attr(ctx)
Html.SeenProps := { ahead : Bool ?? False }
Html.on_seen : Html.SeenProps, HandlerOf(ctx, Layout.Seen) -> Attr(ctx)
Html.popover : Str, Html.PopoverProps(ctx), List(Attr(ctx)), List(Elem(ctx)) -> Elem(ctx)
Html.on_cancel : Handler(ctx) -> Attr(ctx)
```

Markup literals (see [Markup Literals](#markup-literals)) are `Html.Markup`
and, in `Svg` (`platform/Svg.roc`), `Svg.Markup`, the same three members on
each; `Svg` exposes nothing else, and other SVG is built with
`Engine.element`:

```roc
Html.Markup(ctx)                              # opaque: a checked HTML fragment and its bound parts
Html.Markup.from_quote : Str -> Try(Html.Markup(ctx), [BadQuotedBytes(Str)])
Html.Markup.from_interpolation : List(Str) -> Try((Iter(part) -> Html.Markup(ctx)), [InvalidInterpolation(Str)])
    where [part.to_text_signal : part -> Signal(ctx, Str)]
Html.Markup.to_elem : Html.Markup(ctx) -> Elem(ctx)
Svg.Markup(ctx)                               # opaque: a checked SVG fragment with an SVG element root
Svg.Markup.from_quote : Str -> Try(Svg.Markup(ctx), [BadQuotedBytes(Str)])
Svg.Markup.from_interpolation : List(Str) -> Try((Iter(part) -> Svg.Markup(ctx)), [InvalidInterpolation(Str)])
    where [part.to_text_signal : part -> Signal(ctx, Str)]
Svg.Markup.to_elem : Svg.Markup(ctx) -> Elem(ctx)
```

**Target vocabulary.** A typed style API, and handler-level request
occurrences. Each lands with an engine change,
a native spec, a runtime contract test, a demonstration and, where it
touches the wire, an Appendix B entry.

## Appendix B: Wire Protocol

All integers are little-endian. Node, site and handler ids are `u32`; request
ids and waiting tickets are `u64` (bounded by `2^53 - 1` so JavaScript holds
them as exact numbers). `str` is `u32` byte length followed
by UTF-8 bytes. `rest` is the remaining bytes of a payload as UTF-8.
These are data bytes, not files with an encoding signature: decoding preserves
a leading U+FEFF in names and values, including a worker's hosted arguments.
Unknown closed-vocabulary names cannot become known names by dropping that
character. Invalid UTF-8 is rejected at each strict protocol boundary.

This appendix is protocol version **29**. The engine declares it
(`Core.protocol_version`), the host exports it (`protocol_version()`), the
runtime refuses to mount a module of another version before running it, and
the native spec runner refuses a program whose version differs from the one
`Dom.roc` decodes. A change to the wire bytes below bumps the version and updates the
engine's encoder and decoders, `Dom.roc`, both hosts (`host.zig`,
`spec.zig`), `runtime.mjs`, `worker.mjs`, the contract tests and this
appendix together. Renaming a label without changing its bytes does not
change the protocol version.

`Protocol.roc` owns consumer names and closed vocabularies. The engine keeps
independent numeric dispatch and semantics and imports neither Protocol nor
ProtocolFacts. Consumers share names, event restrictions and allowed element
lists; their decoding, policy combination guards and command behavior remain
independent. The platform root appends mandatory declaration section 12 at the
compiled-module boundary. This is declaration metadata, never boot input.

### Roc ↔ host

The platform provides (`platform/main.roc`). The engine state crosses as
one opaque `Handle`, a `Box({ store : Store, sites : Box(Iter(Core.Sites(Store))) })`.
The instance's plain store and site tree move whole into Roc and back; the
host sees one pointer. The sites' nested boxed one-item `Iter` is the narrow
roc-lang/roc#12953 workaround (see [Compiler Limitations](#compiler-limitations)).

| Symbol | Signature | Meaning |
|---|---|---|
| `roc_engine_version` | `() -> u32` | The protocol version (29) |
| `roc_engine_keys` | `() -> List(U8)` | The program's declaration sections, described under Boot below. An invalid port catalogue is a `contract` crash |
| `roc_engine_init` | `List(U8) -> { cmds, state, work }` | Mount with the boot bytes |
| `roc_engine_event` | `Handle, List(U8), List(U8), u32, u32, List(U8) -> { cmds, state, work }` | One turn: state, recycled command buffer, recycled work buffer, node, handler, payload |
| `roc_engine_handles` | `Handle, List(U8), List(U8), u32, u32, List(U8), List(Box(U64)) -> { cmds, state, work }` | A typed platform listener. Staged bytes and boxes move whole into Roc |
| `roc_engine_answer` | `Handle, List(U8), List(U8), u64, List(U8), List(Box(U64)) -> { cmds, state, work }` | A service result for a request id. A derived key result is exactly the byte 27 with exactly one staged key handle from the key heap; anything else is a contract error |
| `roc_engine_ingress` | `Handle, List(U8), List(U8), u8, List(U8), List(Box(U64)) -> { cmds, state, work }` | One untargeted occurrence for the root decision after bootstrap |
| `roc_engine_drop` | `Handle, List(U8), List(U8) -> {}` | Teardown |
| `roc_engine_work` | `List(U8), List(Box(U64)) => List(U8)` | A worker instance's job (effectful): payload `name:str input:rest` and the handles the instance's host minted for the files the request named, in its order; returns the answer, `n:u32 (token:u64)*n output:rest`: the instance's tokens of the files the answer holds (in the order its payload refers to them), then the answer's bytes, a list of its own. `name` is a `str` (a `u32` length), while `input` is one CBOR item (RFC 8949), so a harness meets both encodings in one buffer. `output` is one such item, the job's `Ok` value or `Err` error, followed by one byte, `0` or `1`, which the typed layer writes and reads; an answer nested past the payload bound is the one byte `2`, one holding more than 16 files the one byte `3` and one holding a dictionary with two NaN keys the one byte `4`, each with no files, which the typed layer reads as `TooDeep`, `TooManyFiles` and `NanKeys`. The item is what the task's type derives over the platform's payload format, written and read by the pinned roc-cbor release in its derived forms: integers in their shortest head (a bignum past 64 bits), floats in the shortest width that keeps the value (the zero sign kept, every NaN one NaN), `Dec` an integer when it is whole and fits 64 bits and otherwise a normalized decimal fraction, text, a non-empty `List(U8)` and every `Wire.Bytes` a byte string, other lists, sets and tuples arrays, a record a map with a text key per field present (an absent optional field, `name ?: a` or a `Try(a, [Missing])` field holding `Err(Missing)`, has no entry, its one encoding; the reader reads a missing entry as absent and refuses the field spelled as a tag), a `Dict` a map, and a tag its name, or a one-entry map from its name to its payload (an array when it has several). Ordinary job inputs and answers keep fields and dictionary entries in written order (`AsGiven`); a preparation's input sorts every map's keys in RFC 8949 section 4.2.1 bytewise encoded-key order (`ForLookup`) so equal inputs produce equal lookup bytes. A file is the six-item array `[place, name, type, size, start, len]`, `place` its index in the list of handles passed beside the bytes, which the reader checks against that list and the file's range. The reader is strict, with no leniency: shortest heads, no repeated map keys (and canonical order for preparation inputs), no record field the type lacks, each `F32`, `F64` and `Dec` only in its writer's form, an empty byte string only as a `Wire.Bytes` and an empty array only as a list (so the two empty forms never read as each other; both ends always have the same type), a CBOR depth of at most 259, and nothing after the item. The writer bounds the value's own nesting at 128 levels, one for each list, set, dictionary, record, tuple, tag with a payload and file, and does not descend past it; 259 is the deepest CBOR structure such a value writes (a tag with several payloads is a map and an array, and the deepest leaf, a decimal fraction whose mantissa is past 64 bits, its tag, its array and a bignum's tag; `WireCodec.max_cbor_depth` gives the derivation), a backstop the reader applies before any typed callback, so the reader accepts everything the writer writes. A dictionary's key is a number, `Bool`, text or a tag without payloads; a key of any other type is refused when the app is checked. A dictionary whose keys are `F32` or `F64` and that holds both `0.0` and `-0.0`, which float equality makes one key, is refused at the second key (roc-lang/roc#13057). One NaN key crosses and is read back as a NaN key; a dictionary holding two, which every NaN being written as one NaN would make two equal keys, is not written: its input is not sent (`NanKeys`) and its answer is the flag byte `4`. Anything else is `InvalidCbor(position)` or `MissingRequiredField(name)`, which the receiving instance makes a `contract` crash naming the task; both instances are one compiled module, so that is a platform bug. A name the catalogue does not hold, a preparation's name or a preparation's task's name, a payload without a name, is a `contract` crash (it poisons that worker instance only) |
| `roc_engine_prepare` | `List(U8), List(Box(U64)) => Box(Core.Kept)` | Prepare a state to keep (effectful): payload `prep:str init:rest` (the preparation's name and its own input) and the handles of the preparation's files; returns the state. A name that is not a preparation is a `contract` crash |
| `roc_engine_ask` | `Box(Core.Kept), List(U8), List(Box(U64)) => { held, out }` | A job of a preparation's task on the kept state (effectful): payload `task:str input:rest` (the task's own input) and the handles of the task's own files; returns the state (`held`) and the answer (`out`, as `roc_engine_work`'s). A task the state's preparation does not list is a `contract` crash |
| `roc_engine_forget` | `Box(Core.Kept) -> {}` | Drop the kept state |

The host provides `roc_alloc`, `roc_dealloc`, `roc_realloc`, `roc_dbg`
(which keeps bounded debug text for passive reading after return or trap),
`roc_expect_failed` and `roc_crashed`, and the hosted functions a job
calls, each `roc_task_*` in both hosts (`platform/Hosted.roc`, reached only
through `platform/Effects.roc`): `read`
`(token, start, len) -> List(U8)` (exactly `len` bytes, or none when the
file cannot be read), `size (token) -> u64`, `mint () -> Box(U64)`, `open
(token, name:List(U8), mime:List(U8), from, start, len) -> u8` (`from` 0:
empty), `append (token, bytes:List(U8)) -> u8` (`0` appended, `1` over the
output bound, `2` not an open builder, `3` a builder the call that opened it
has left behind), `append_file (token, file, start, len) -> u8` and `finish
(token, file) -> u8` (`0`, `2` or `3` as for `append`). Each takes tokens as
`u64`, owns and releases its list arguments, and refuses to act outside a
job (`work()`, `prepare()`, `ask()`). In the Wasm host each calls one import
of the worker script: `env.js_file_read(token, start, len, dst) -> u32` (`1`
read, `0` unreadable), `env.js_file_size(token) -> u64`,
`env.js_builder_open(token, name, name_len, mime, mime_len, from, start,
len) -> u32`, `env.js_builder_append(token, src, len) -> u32`,
`env.js_builder_append_file(token, file, start, len) -> u32` and
`env.js_builder_finish(token, file) -> u32`; the worker script closes every
builder a call opened when the call returns, so a later use answers `3`.
Every module imports all of them, since the platform hands each job the
whole set; the page's instance and the inline instance supply stubs that
throw. The result record's three fields are
pointer-aligned, so Roc lays them out alphabetically: `cmds`, `state`,
`work`. The host owns both lists between calls and lends them back, so after
warm-up neither allocates. The first call after the mount lets the mount's
command buffer go, and every later one is kept (engine/design.md, "Platform
boundary").

### Host exports to JavaScript

| Export | Meaning |
|---|---|
| `boot_keys()` | Before mount: make the program's declaration sections readable through `cmd_ptr`/`cmd_len` |
| `payload_reserve(len) -> ptr` | Allocate the next call's payload (`0` for `len = 0`); JS writes `len` bytes at `ptr` after refreshing its memory view |
| `init() -> u32` | Mount with the staged boot bytes; mount commands become readable. Returns 1 when the call ran a `dbg`, otherwise 0 |
| `event(node, handler) -> u32` | One turn with the staged payload; its commands become readable. Returns 1 when the call ran a `dbg`, otherwise 0 |
| `handles_begin(n)` | Discard previous staging and reserve one list of at most `n` typed boxes for the next call |
| `handles_stage(kind, n) -> u32` | Append up to `n` boxes from one typed heap and publish their tokens |
| `handles_tokens() -> ptr` | The full-width tokens from the last stage or release |
| `handles_released(kind) -> u32` | Reclaim retired slots of this kind after effects resolve, and publish their tokens. Zero when poisoned |
| `event_handles(node, handler) -> u32` | Move staged bytes and boxes to the platform's listener |
| `event_service(id: u64) -> u32` | Move a staged service result and boxes to the request with this id |
| `ingress(phase) -> u32` | Move staged bytes and boxes to the root receiver. Phase 0 is Initial and phase 1 is Later |
| `work()` | A worker instance's job: the staged payload and the handles staged with `handles_stage` move into `roc_engine_work`, the hosted effects may act for the length of the call, and the answer stays readable through `cmd_ptr`/`cmd_len` until the next call, the previous one released first. Traps when the instance is poisoned; a `contract` fault when an engine state is mounted in this instance (the page's) |
| `prepare()` | In a worker instance: release the kept state, if any, and the previous answer, then prepare a new state from the staged payload and handles (`roc_engine_prepare`, effects allowed) and keep it. Refuses like `work()` |
| `ask()` | In a worker instance: run the staged payload and handles, a job of a preparation's task, on the kept state (`roc_engine_ask`, effects allowed); the answer is readable as for `work()`. Traps when no state is kept, and refuses like `work()` |
| `forget()` | In a worker instance: release the kept state, if any, and the previous answer. No-op when poisoned |
| `protocol_version() -> u32` | The engine's protocol version; answers before mount and when poisoned |
| `cmd_ptr()`, `cmd_len()` | The current command batch (in a worker instance, the last job's answer), valid until the next call of `boot_keys`, `init`, `event`, `event_handles`, `event_service`, `ingress`, `work`, `prepare`, `ask`, `forget` or `drop` |
| `work_ptr()`, `work_len()` | The work record returned with the last call, valid until the next `event`, `event_handles`, `event_service`, `ingress` or `drop` |
| `drop()` | Teardown; no-op when poisoned or already dropped |
| `fault() -> u32` | `0` healthy, `1` contract, `2` resource_limit, `3` out_of_memory, `4` app_crash, `5` expect_failed, `8` internal |
| `err_ptr()`, `err_len()` | Diagnostic text (≤ 512 bytes), independent of debug output |
| `dbg_ptr()`, `dbg_len()` | The last call’s debug buffer: `dropped:u32 (len:u32 kept:u32 text:kept)*`; 0 bytes when no entry. Entries occupy at most 4096 bytes, each text at most 1024; `len` retains its full byte length. Valid until the next call or payload/handle staging, including after a trap; answers when poisoned |
| `metric(i) -> u64` | Allocator counters: `0` allocations, `1` deallocations, `2` requested bytes, `3` reallocations, `4` live allocations, `5` live bytes; `6` live file handles and `7` live key handles (retired ones included until drained); `8` whether a prepared state is kept (`1` or `0`), and `9` live save targets. `16 + k`: counter `k` of the work record (0 past its end) |
| `reset_metrics()` | Reset counters 0–3 |
| `memory` | Linear memory |

The host also answers `metric(100..131)` with the sizes of the first 32
allocations since reset; that is a measurement probe, not protocol.

### Boot

1. `boot_keys()`; read and validate the declaration sections below, including
   the port table, before calling `init()`.
2. Read the declared storage keys and environment facts; stage the boot
   sections with `payload_reserve`.
3. `init()`; apply the mount batch. For deterministic startup, apply the
   complete cold DOM, restore producer gates and perform its effects, then send
   the private acknowledgement before delivering queued ordinary input.

Both buffers are sequences of `tag:u8 len:u32 body:len`. They share one tag
space. A dash means that section does not occur in that direction.

| Tag | Section | Declaration body | Boot body | Source and default |
|---|---|---|---|---|
| 1 | location | — | `url:str` | Document `pathname + search + hash`; `/` |
| 2 | local-storage | `n:u32 (key:str)*n` | `available:u8 n:u32 (key:str value:str)*n` | `storage` service; available, no pairs |
| 3 | connectivity | — | `online:u8` | `environment.online()`, otherwise the browser; true |
| 4 | visibility | — | `visible:u8` | `environment.visible()`, otherwise the browser; true |
| 5 | ports | `n:u32 (name:str kind:u8 delivery:u8 bound:u32)*n` | — | `Program.with_ports`; empty catalogue |
| 6 | media | `n:u32 (query:str)*n` | `matches:u8` for each declared query, in declaration order | `environment.matchMedia(query)`; no queries, and false for an unspecified spec query |
| 7 | time | — | `now_ms:i64` | `environment.now()`, default `Date.now()`; 0 in a spec |
| 8 | seed | — | Sixteen little-endian bytes | `environment.seed()`, default `crypto.getRandomValues`; 0 in a spec |
| 9 | languages | — | `n:u32 (language:str)*n` | `environment.languages()`, default preferred browser languages; `["en-US"]` in a spec |
| 10 | time zone | `days:u16` | `name:str from_ms:i64 until_ms:i64 n:u32 (from_ms:i64 minutes:i32)*n` | `environment.timeZone(days)`; default probe, UTC in a spec |
| 11 | session-storage | `n:u32 (key:str)*n` | `available:u8 n:u32 (key:str value:str)*n` | `sessionStorage` service; available, no pairs |
| 12 | protocol | The bounded metadata item below | — | ProtocolFacts appended by the platform root; mandatory |
| 13 | mount-root | — | `expanded-name` | The actual mount element's namespace URI, optional prefix and exact local name; an HTML `div` for empty driver boot |
| 14 | startup | `profile:u8`; profile `1` then `root:expanded-name n:u32 (path:str)*n fallback:u32` | `profile:u8`; profile `1` then `mode:u8 entry:u32 [pathname:str]` | Required for every program; profile `0` is the legacy entry, `1` a deterministic catalogue |
| 15 | file-capabilities | — | `save_in_place:u8 max_save_bytes:u32` | Defaults to unavailable and 8 MiB |
| 16 | handoffs | `instances:u8 n:u32 (form:u8 name:str entry:str body)*n` | — | Mandatory for Web modules, with zero kinds when no receiver is registered |
| 17 | worker catalogue | `n:u32 (name:str)*n` | — | At most 64 distinct task and preparation names. Omitted for an empty catalogue |
| 18 | primary-modifier | — | `modifier:u8`: `1` Ctrl, `2` Meta | `environment.primaryModifier()`, default from `navigator`; Ctrl in a spec and in fixed-profile neutral boot |

A fresh profile uses `entry = 0xffffffff` followed by a pathname when the
host requests path selection. Binding supplies the concrete entry index.

In section 16, instance mode 0 is Single and 1 is Multiple. File form 1
carries `n:u32 (label:str mime:str nextensions:u32 (extension:str)*nextensions)*n`.
Link form 2 carries `scheme:str`. Each entry is an absolute URL path.
The section is at most 65,536 bytes.

Section 12 is one deterministic CBOR item, encoded with the content-addressed
roc-cbor 0.6.4-rc.1 release named in both platform roots. Its root map has exactly
the eleven fields `ops`, `kinds`, `policies`, `properties`, `http_cache`,
`http_credentials`, `namespaces`, `text_entry_excluded`, `fault_classes`,
`template_nodes` and `child_containers`. These field names and their types
come from `Protocol.Facts`; a field is required even when its list is empty.

Only definite-length maps and arrays, text and unsigned integers are accepted.
Every head uses its shortest form and every map uses RFC 8949 section 4.2.1
bytewise encoded-key order, including row maps. Duplicate, unknown or missing
map keys, other CBOR types, indefinite lengths and trailing bytes are refused.
CBOR argument bytes are **big-endian**, an exception to this appendix's
little-endian framing rule; the outer declaration section still has its
little-endian u32 length. There is no legacy transport or compatibility fallback.

Every root value is an array. Opcode, cache, credentials, namespace,
template-node and child-container rows are maps with `code` (u8 range) and
`name` (text). Kind rows add `events` (array of text); property rows instead
have `index` (u8 range), `name` and `elements` (array of text). Policy rows
have `bit` (u32 range) and `name`. Input exclusions and fault classes are
arrays of text. Empty element lists mean unrestricted elements subject to
independent guards. Empty event lists mean the generic bare-event vocabulary,
with key events independently forbidden for text payloads.

The item is at most 65,536 bytes; tables have at most 64 rows, nested event or
element lists at most 32 names, and nonempty names at most 128 UTF-8 bytes,
without NUL. Readers reject invalid UTF-8, duplicate names or codes, non-dense
numbered tables, zero or non-single policy bits, empty required numbered tables
or fault labels, incorrect map-key order, truncation and trailing bytes. The
runtime binds each validated role to its actual implementation and rejects
unknown or missing roles before init. A role's lists are bound with it, as
sets: each kind's `events` must be exactly the event types its payload
reader implements, each property's `elements` exactly the elements its
applier implements, and `text_entry_excluded` exactly the runtime's own
closed list of HTML input types outside text entry, which decides where an
`outside_text` keymap entry is heard. Any other list refuses the mount, so
a module cannot silently change what a role does. A contract test also
compares a built module's facts with the test-owned fixture. The input exclusion list has no Core constructor counterpart: the runtime's
keyboard contract exercises every listed excluded type and every text-entry
control, with omission mutants. Fault codes are fixed by the host, so
the runtime keeps its own table of their classes, classifies a trap with it
before any declaration is read (a `boot_keys` trap is contained like any
other), and refuses `fault_classes` that are not exactly that table in that
order. HTTP cache and credentials names are passed to `fetch` as they are, so
each must be one `fetch` accepts there (`only-if-cached` is not, outside the
same-origin mode the runtime never sets). Bindings are immutable per instance;
one module cannot change another's tables. Namespace and child-container
codes are dense from zero; the other numbered tables are dense from one.
Template node kinds and hole kinds are separate number spaces. Before the derived
Roc parse, the whole body is bounded to 65,536 bytes and the released codec
validates at most four nested containers and 7,383 data items. Field limits
and vocabulary checks apply before acceptance; the JavaScript schema reader
also bounds each array and text length before constructing its value.

Each applicable section is required exactly once, in ascending tag order:
boot has 1–4, 6–11, 13, 14, 15 and 18; compiled-module declarations have 2, 5, 6, 10, 11, 12 and 14. The pure engine driver
retains its internal sections 2, 5, 6, 10, 11 and 14; the native runner reads
consumer facts directly. Unknown, repeated, out-of-order
or missing sections are errors; tags are not a compatibility mechanism.
The length bounds the body exactly, with no trailing bytes. Flags are
strictly `0` or `1`; strings must be UTF-8. A body that overruns its section,
an unavailable storage section with pairs, or a pair for a key the program
did not declare is a `contract` fault naming the section. Unreadable
declarations refuse mount before `init()`.

The mount-root body is at most 65,536 encoded bytes and is bounded before
decoding its strings. It is engine-only input, separate from app-visible
`Boot`. JavaScript measures the actual root without scanning its ancestors;
native and browser specs supply the same facts. Invalid or oversized measured
root facts refuse mount before `init`; malformed staged bytes are a
`contract` fault naming section 13. Existing roots are validated as DOM
identities, without requiring that a creation factory reconstruct them.

Empty boot bytes alone mean all defaults, including URL `/` and the HTML
`div` root. Empty
declarations are invalid: sections 2, 5, 6, 10 and 11 occur even for empty lists.
The zone declaration is two bytes and at most 7305 days. Languages carry
1–16 strings of at most 64 UTF-8 bytes. A zone name has at most 64 bytes, its
span has `from_ms <= until_ms`, and its 1–128 offsets are strictly ascending,
inside the inclusive span, with the first exactly at `from_ms`. Each section
is consumed exactly. Empty boot defaults include time 0, seed 0, `en-US`,
UTC across the entire I64 range and the Ctrl primary modifier. Section 18
is boot's last section, after 15; its body is exactly one byte, `1` or `2`,
and anything else is a `contract` fault naming it. Fixed-profile neutral
boot carries Ctrl there, but the runtime still matches primary chords with
the modifier it read at mount: the keymap's wire bytes do not depend on
the system, so the cold frame and its binding cannot disagree about it.
Storage declarations have no additional bound or duplicate check; declaring
a key twice reads it twice. Only existing keys are included in boot pairs.
`Core.read_boot_media(bytes, queries)` is the total structural decoder; its
catalogue supplies media names and expected flag count, since boot carries
only ordered flags. `read_boot(bytes)` uses an empty catalogue. Mount also
checks storage-key membership against the program's declarations. Empty
boot bytes default every declared media query to false. Media declarations
reject duplicates, more than 32 queries and query lengths outside 1–256 bytes.

Startup profile `0` has no operands, exactly one byte. Profile `1` declares
1–4096 concrete canonical root-relative paths, each 1–2048 UTF-8 bytes,
without query or fragment; their aggregate encoded strings occupy at most
65,536 bytes. The expanded root is at most 65,536 encoded bytes and the whole
section at most 262,144 bytes. `fallback` is a catalogue index or `0xffffffff`
for none. The catalogue rejects duplicate paths and duplicate typed routes.
Fixed-profile initial environment sections carry neutral defaults; only the
fresh pathname is used for entry selection. They do not sample live storage,
clock, entropy, locale, media or zone readers. Those facts are sampled by FX22.
A fixed boot body is exactly six bytes: profile `1`, mode `0` fresh or `1`
bind, then its entry index. Entry `0xffffffff` is legal only for fresh mode;
Roc selects its pathname or the explicit fallback. A bind always names a
concrete catalogue entry. The profile must match the compiled program and the
actual root must match its namespace URI, prefix and exact local name. Empty
driver boot selects the first declared entry and declared root for a fixed
program. Query and fragment are later environment facts, never entry identity.

The platform's metadata append keeps section 12 before section 14. No field
is inferred from a URL's asset-directory spelling. A generated module URL's
explicit `roc-build` query receipt or the loader's `startupBuildToken` identifies
the build; if both are present they must agree. Frame marker
`data-roc-frame="1:<entry>:<token>"` must match that receipt and catalogue.

In the port table, `kind` is `1` command, `2` call, `3` subscription;
`delivery` is `0` for a command or call, `1` every or `2` latest;
`bound` is n for every, `1` for latest, `0` otherwise. The catalogue's
existing bounds and validation apply within its section.

### Annotated startup frames

The reserved no-namespace attributes are `data-roc-frame`, `data-roc-node` and
`data-roc-children`. Their exact local names in another namespace are ordinary
application attributes. Attribute-name literals refuse reserved spellings;
computed names can still be explicitly qualified before use, while ordinary
attribute builders, markup lowering and element construction reject reserved
no-namespace use. This keeps transport ownership separate from foreign names.

`data-roc-frame` is `1:<entry>:<build-token>`, with a canonical decimal u32 entry
(no leading zeros) and a nonempty token containing only ASCII letters, digits,
underscore and hyphen. It occurs only on the declared root. The expected token
comes from an explicit module URL receipt or mount option, never from a DOM
hash. The remaining annotation values are canonical padded Base64 of the
following little-endian records, including zero unused padding bits. A malformed
encoding, unknown version/flag, duplicate address, missing target, wrong owner,
trailing bytes or exhausted bound refuses before normalization mutates DOM.

A node record is `version:u8=1 ordinal:u32 aliases:u32+ids holes:u32+ordinals`,
where each counted list is its u32 length followed by u32 values. Root ordinal
is zero; other ordinals are frame-local logical positions supplied by the
producer. They are transport addresses, never application identity. `aliases`
names engine command addresses for that node and `holes` supplies row-template
hole targets explicitly, including nested sites whose drawn siblings can shift
physical child positions. No engine address may occur twice or equal
`0xffffffff`; address zero is allowed only on the element with root ordinal zero.

A child record has `kind:u8`: `1 ordinal:u32` references an element node record;
`2` text and `3` comment carry the node fields without the version byte, then
`text:str`. A child list is `n:u32` followed by exactly n records. The children
annotation is:

```
version:u8=1 flags:u8
ordinary:child-list
content-present:u8 [template-content:child-list]
[physical-control-text:str]                 # flags bit 1
noverrides:u32 (namespace:str prefix:str local:str logical:presence physical:presence)*
nremove:u32 (ordinary-physical-child-index:u32)*
```

Flag bit 0 means the producer added an HTML inert gate; bit 1 means a native
text-control scaffold. No other bits are accepted. Presence is exactly `0`
absent or `1 value:str` present. Template content exists only for an HTML
`template`. Overrides assert the producer's physical attributes before restoring
their declared logical values. Removed children are only the exact producer
option-selection scaffolds, with their fixed empty value, hidden and selected
attributes; they are checked before removal.

The producer bounds a page to 16 MiB, physical and logical bindings/aliases to
262,144, depth to 1024 and aggregate annotation values to 8 MiB. Readers check
counts against both these bounds and remaining encoded bytes before allocating.
Text metadata carries exact logical text, including empty and adjacent nodes;
binding asserts each physical run and normalizes only that declared partition.
At most 64 native selection ranges are captured before normalization, with
endpoints and primary direction restored when the standard API can express
them, without user-agent sniffing. Backward single ranges use
`setBaseAndExtent` or `collapse` plus `extend`; missing required capabilities
and backward/complex multi-range primaries refuse before normalization rather
than losing ranges or flipping direction.
Indexes and range maps are released when binding completes. The runtime keeps
only its ordinary live node/template references afterward. Template definitions
remain pure checked shapes while adopting; their detached DOM clone skeleton is
materialized only if a later fresh `INST` needs it, avoiding duplicate resource
loads during adoption.

Annotated frames refuse executable/custom-element content, inline handlers,
opaque HTML, declarative shadow-root templates and HTML `selectedcontent` whose
browser-owned cloning changes authored children before startup. Named HTML
`details` groups are refused because native exclusivity can remove authored
`open` attributes while parsing. These rules cover dynamic attribute writers
even when their initial value is absent. A placeholder
can defer such construction until the ordinary live phase, or the site can use
plain mounting. Initial binding never attempts to adopt a guessed replacement
for those children. The Core adopted-mode check and independent renderer each
enforce their part of this policy. The native producer first finishes its
ordinary cold mount and acknowledgement, retaining only the plain oracle
model and decoded cold effects after that engine instance is dropped. It then
constructs a fresh binding instance, checks its commands against that model
through `Dom.bind_cold`, and
compares the ordered effect traces, preserving every operand and request
address while allowing only the fresh/bind startup mode to differ. It
acknowledges that instance before publishing. This catches an unsupported
dynamic writer
whose absent initial value leaves no physical attribute in the model, without
keeping or serializing mounted engine state. A diagnostic rendering in Plain
mode retains its ordinary meaning.

### Work record

Returned with every call (`work_ptr`/`work_len`):
`count:u32 (counter:u64)*count n:u32 (name:str runs:u64)*n`. The counters are
cumulative over the instance; the trailing table lists each `on_cleanup` name
that has run, in first-run order, with its run count.

| Index | Counter |
|---|---|
| 1–18 | Commands emitted by opcode, except slot 13 counts requests sent (`SERVICE_FX`, opcode 32, and `SERVICE_SEND`, opcode 35) and retired slots 15–17 are reserved |
| 19 | `set_value`: control values set (`PROP`/`HPROP` for property 1, and `INST` value property holes) |
| 20 | `set_checked`: the same for `checked` |
| 21 | Signal reads made to propagate (`derived_calls_into_roc`, defined in [Work assertions](#work-assertions)) |
| 22 | Rows removed by reconciliation, and rows that left a table view's window (`rows_removed`) |
| 23 | Rows reused by a reconciliation that changed something (`rows_reused`) |
| 24 | Kept rows whose item changed, and rows a view kept whose row in the table was written (`rows_updated`) |
| 25, 26 | Scopes created, disposed |
| 27 | Layers and cells a turn wrote (`dirty_source_roots`) |
| 28, 29 | Key hashes, full-key comparisons in reconciliation |
| 30 | Turns |
| 31 | Cleanup runs, all names |
| 32–38 | Effect counters (The Effect Channel, "Counters"): requests issued, results delivered, stale results, requests refused at the in-flight cap, requests cancelled, requests reparented, writes skipped |
| 39 | Live awaited ids now (a gauge, not cumulative) |
| 40 | `SERVICE_CMD` commands emitted (opcode 33) |
| 41, 42 | `PROP`, `HPROP` commands (opcodes 21, 22; counted here rather than by opcode) |
| 43 | `RELEASE` commands (`registrations_released`; opcode 23, counted here rather than as rows reused; excluded from `patches_emitted`) |
| 44 | Live observations (`observations_live`), a gauge |
| 45 | Marked batches (`view_transitions`; `TRANSITION`, opcode 24), excluded from `patches_emitted` |
| 46 | Guard commands (`GUARD`, opcode 25), excluded from `patches_emitted` |
| 47 | Transfer progress reports delivered (`effects_progress`), including those withheld by `keep_current`; excludes replaced reports and does not increment final results (`effects_delivered`) |
| 48 | `COMMENT` commands emitted (opcode 26), counted separately from text-node commands |
| 49, 50, 51 | `startup`, `startup_ack`, `startup_complete`: commands 28, 29 and 30 |
| 52 | `opportunity_commands`: request/cancel commands 31 |
| 53, 54 | `opportunity_requested`, `opportunity_cancelled`: one task registration armed/cancelled |
| 55, 56 | `opportunity_delivered`, `opportunity_stale`: valid occurrences and cancelled/old generations |
| 57 | Readers a pass went over (`readers_tested`, defined in [Work assertions](#work-assertions)) |
| 58 | `branches_filled`: branches of rows filled in from their template |
| 59, 60 | `effects_waited`, `effects_dropped`: posted requests that waited for a slot, and those given up while they waited |
| 61 | Requests that wait for a slot now, a gauge |

Index 0 is unused; the record has 62 entries, indices 0 through 61. The metric
names the spec language accepts map onto these indices (`platform/Scm.roc`, `metric_names`).

### Event records

An event is `event(node, handler)` with the payload staged first:

- **Text-kind DOM events:** `node` is the nearest engine node id at or above the handler
  element, `handler` the handler number from `LISTEN` or the template's event
  hole. The host sends it back as it came: an element's handlers count up
  from 0, and 2³¹ and above are a view's own (`view_ranges`). Payload (UTF-8): `click`/`submit` → empty (and the runtime prevents
  the default of every `submit` that reaches the mount root); `input` → the
  target's value; `change` → `"true"`/`"false"` for a checkbox or radio, else the value;
  `focus`/`blur` (listened as
  `focusin`/`focusout`) → the target's value. A target's value is its
  `value` when that is a string, and empty for an element with no text
  value (`<li>`, `<meter>` and `<progress>` give a number, most elements
  none), as the native runner gives it. A string that is not well-formed
  stages nothing: the event is not delivered, as with pasted text, and as
  a key or code that is not well-formed is heard by no keymap.
- **Files-kind DOM events:** a handler declared with the files kind on
  `change`, `drop` or `paste` receives the target's `files`, the drop's
  `dataTransfer.files` or the paste's `clipboardData.files`, captured while
  the event is dispatched; an event that carries none dispatches nothing.
  The runtime stages handles with `handles_stage`, then the file record
  `minted:u32 refused:u32 (size:u64 name:str type:str)*minted` (the files
  in event order, `refused` those the heap had no slot for), and calls
  `event_handles`.
- **Effect results:** delivered by request id through `event_service`. A service
  answer uses the generic record below. This table gives the Web adapter's
  answer tag and body inside that record. Progress and private startup
  occurrences retain their own ingress records.

| Tag | Layout | Web result |
|---|---|---|
| 1 | `status:u16 n:u32 (name:str value:str)* body:rest` | `Http` |
| 2 | `message:rest` | `Network` |
| 3 | `value:rest` | `Value` (storage hit) |
| 4 | — | `Missing` (storage miss) |
| 5 | `at_ms:i64` | `Fired(I64)` (timer or interval), sampled when its callback runs |
| 6 | `url:rest` | `Location` (popstate) |
| 7 | — | `Timeout` (an HTTP timeout, or a work timeout that stopped its worker) |
| 8 | `online:u8` | `Online(Bool)` (connectivity change) |
| 9 | `visible:u8` | `Visible(Bool)` (visibility change) |
| 10 | `n:u32 (size:u64 name:str type:str)*n output:rest` | A worker answer. One Blob box per attachment follows record order. The task's Wire body ends in byte `0` for success or `1` for the task's error. A lone byte `2`, `3` or `4` reports TooDeep, TooManyFiles or NanKeys |
| 11 | `class:u8` | `WorkLost(fault)`: `1` contract, `2` resource_limit (the worker instance's, a job's answer bytes past `maxOutputBytes`, or the page had no slots for an answer's files), `3` out_of_memory, `4` app_crash, `5` expect_failed (the worker instance's fault class), `6` unavailable (no `Worker`, or an inline job reached a worker effect), `7` executor (the worker script failed), `8` internal (a platform or engine invariant crash in the worker instance) |
| 12 | — | Reserved |
| 13 | `reason:u8` | `FileFailed(reason)`, for an operation on a file on the page (never a job) or an oversized HTTP/upload/fetch response body: `1` unreadable (a file the request named could not be read), `2` too_large (more bytes than the operation's `max_bytes` or `maxFileBytes`, or a 17th range given a URL), `3` unavailable (the browser cannot perform the operation) |
| 14 | `json:str nblobs:u32 (len:u32 bytes)* nfiles:u32 (size:u64 name:str type:str)*` | A port answer or message. Its Blob boxes follow record order |
| 15 | `class:u8 [detail:rest]` | `PortFailed(failure)`: `1` threw (`detail` is the message), `2` too_large, `3` closed |
| 16 | `bytes` (the rest, raw) | `FileBytes(List(U8))`: a file's range read into the page |
| 17 | `bytes` (the rest, raw) | `FileText(Str)`, or `FileFailed(InvalidUtf8)` when the bytes are not UTF-8 |
| 18 | `digest:32 bytes` | `Digest(List(U8))`: a SHA-256 digest |
| 19 | `url:rest` | `FileUrl(Str)` |
| 20 | — | Free |
| 21 | `status:u16 n:u32 (name:str value:str)*n size:u64 name:str type:str` | `Fetched({ status, headers, body })`, delivered through `event_service` with exactly one staged handle, the body |
| 22 | `matches:u8` | `Matches(Bool)` for media query changes |
| 23 | — | `Copied`; no trailing bytes |
| 24 | `reason:u8` | `ClipboardFailed`: `1` NotAllowed, `2` Unavailable |
| 25 | `store:u8 reason:u8 key:rest` | `StorageFailed`: store `1` Local, `2` Session; reason `1` Quota, `2` Unavailable |
| 26 | `direction:u8 done:u64 known:u8 total:u64` | Transfer progress, not a `Result`: direction `1` Sending, `2` Receiving; known `0` Unknown (total must be zero), `1` Known. Exactly 19 bytes including the tag. Keeps the id live; a live request without a progress handler is a contract error |
| 27 | Exactly the tag, no body | `CryptoKey`, through `event_service` with exactly one staged key handle |
| 28 | `bytes:rest` (raw) | `CryptoBytes` (random, digest or authenticated plaintext) |
| 29 | `iv:12 raw bytes ciphertext:rest` (at least 16 bytes) | `CryptoSealed`; ciphertext includes the 128-bit GCM tag |
| 30 | `reason:u8` | `CryptoFailed`: 1 Unavailable, 2 TooLarge, 3 InvalidParameters, 4 NotAuthentic, 5 Refused, 6 Failed; exactly two bytes including tag |
| 31 | Environment sections 1–4 and 6–11, in ordinary boot framing | `Environment(Boot)` from FX kind 22; no mount-root or startup section |

A result payload that does not follow this table (unknown tag, bytes after a
bare tag, a flag other than `0`/`1`, a fault class outside `1`–`8`, a file
failure other than `1`–`3`, a digest that is not 32 bytes, a port failure other
than `1`–`3`, a port answer, job answer or fetched body whose file count is not
the handles staged with it, a truncated HTTP record, text that is not UTF-8) is
a `contract` fault.

Private adapter events use the reserved node `0xffffffff`, handler `0`: exactly `[254]`
acknowledges a pending cold batch; `[255] generation:u64` supplies a placeholder
task occurrence. A repeated/nonpending acknowledgement, an opportunity before
acknowledgement, or malformed private framing is a contract error. An old
cancelled generation is counted stale and reaches no owner. These are ordinary
page calls, never app-facing requests or worker results.

Progress names the same request id as its final result. Unknown
directions, unknown total flags, nonzero Unknown totals, truncation or trailing
bytes are contract faults. A cancelled or completed id is stale under the
ordinary id rule.

### Platform service and handoff records

A service answer begins with `32 terminal:u8 tag:u16 nhandles:u32 len:u32 body:len`.
A terminal byte of 1 closes the route. A byte of 0 keeps a subscription live.
A byte and handle count mismatch faults. Transfer progress retains the
ordinary progress record. The platform owns the answer tag and body.

A Web handoff is `n:u32 (kind:u32 form:u8 body)*n` with kind indices in
catalogue order. Later ingress carries exactly one item. File form 1 has
`minted:u32 handle_limit:u32 unreadable:u32`, followed by the minted
snapshots. Each snapshot has `size:u64 name:str mime:str target:u8`. Target
0 means read-only. Target 1 adds `entry_id:u64 modified:i64` and consumes a
SaveTarget box after the Blob box. Link form 2 has `status:u8`, followed by
`url:str` for 0, `bytes:u64 limit:u64` for 1, and no bytes for 2. Each
record consumes every staged handle.


### Node ids

- `0` is the mount root.
- Every other node the engine creates — elements, text nodes, comments, anchors,
  nested-site placeholders and row roots alike — takes a `u32` id from one
  dense pool, `1 … 2³² − 2`. A removed node's id returns to a free list and is
  reused. Running out is a `resource_limit` poison.
- The engine keeps a **routes table** indexed by node id: a static node's
  entry is its block path and handler, a row root's entry is its `each`
  site and slot. Delivering an event is one O(1) lookup plus the site's
  path. A freed id has no route, so an event for it is dropped.
- `each` sites have their own dense, recycled ids (the template id of
  `TEMPLATE`, `INST` and `CLEAR`), independent of node ids.
- The runtime indexes nodes by id alone. It records each row root's site, so
  `CLEAR parent site` forgets exactly that site's rows through a per-site row
  set; `Dom.roc` does the same.
- Because ids are reused, the runtime drops a queued DOM event whose original
  target or routing element has left the document or whose id now names a different element, before it
  reaches the engine.
- `0xffffffff` is reserved for private adapter events and never names a DOM
  node.
- An HTML template's intrinsic content fragment has no engine id. Commands
  address its owning element and explicitly select that child container.

### Commands

Every nonempty page command batch starts with `flags:u8`, strictly `0`
(unmarked) or `1` (view transition). A marked batch has exactly one terminal
`TRANSITION`; an unmarked batch has none. Unknown flags, a missing terminal
mark, a repeated or nonterminal `TRANSITION`, or trailing operands are an
`executor` fault in the runtime and a protocol error in the independent
`Dom.roc` decoder. Empty batches have no header; worker answers are not page
command batches and have no header.

| Op | Name | Operands |
|---|---|---|
| 1 | `INST` | `node parent before tpl`, then per template hole in order: text/property → `str`; attribute → `presence:u8 [value:str]`; event → nothing; nested site → `u32` node id for its placeholder; reference → `u32` command node id for its element |
| 2 | `TEXT` | `node hole:u16 str` — row text hole |
| 3 | `HATTR` | `node hole:u16 presence:u8 [value:str]` — row attribute hole |
| 4 | `MOVE` | `node before` (`0` = append to the parent's end) |
| 5 | `REMOVE` | `node` |
| 6 | `CLEAR` | `parent site` — remove all children; forget the site's rows |
| 7 | `TEMPLATE` | `tpl len bytes` — define a row template |
| 8 | `ELEM` | `node parent before expanded-name child-container:u8` |
| 9 | `ATTR` | `node expanded-name presence:u8 [value:str]` |
| 10 | `TEXTNODE` | `node parent before text:str` |
| 11 | `LISTEN` | `node handler:u32 type:str kind:u8 policies:u32` |
| 12 | `SETTEXT` | `node text:str` |
| 13 | `RESERVED_13` | Rejected |
| 14 | `CANCEL` | `id:u64` |
| 15 | `RESERVED_15` | Rejected |
| 16 | `RESERVED_16` | Rejected |
| 17 | `RESERVED_17` | Rejected |
| 18 | `REF` | `op:u8 node` then operands: `1` focus, `2` blur, `3` focus and select text, `4` apply rendered value, `5` focus without scrolling; `6` scroll into view with `block:u8 inline:u8 behavior:u8`; `7` scroll to with `top:edge left:edge behavior:u8` |
| 19 | `RESERVED_19` | Rejected |
| 20 | `RESERVED_20` | Rejected |
| 21 | `PROP` | `node prop:u8 value:str` — set an element property from the closed table below |
| 22 | `HPROP` | `node hole:u16 value:str` — set a row property hole |
| 23 | `RELEASE` | `node` — release document-key and size/seen registrations owned by this node before removal; a row root owns observations on its template elements |
| 24 | `TRANSITION` | `n:u32 (type:str)*n` — last command of a marked batch; types deduplicated in first-issue order |
| 25 | `GUARD` | `on:u8`, strictly `0` or `1`; performed with effects, at most once per turn |
| 26 | `COMMENT` | `node parent before data:str` — an authored static comment |
| 27 | `RESERVED_27` | Rejected |
| 28 | `STARTUP` | `mode:u8 entry:u32` — first command of an unmarked cold batch, fresh `0` or bind `1` |
| 29 | `STARTUP_ACK` | No operands; last command of that cold batch |
| 30 | `STARTUP_COMPLETE` | No operands; last command of the unmarked acknowledgement batch, including a quiet acknowledgement |
| 31 | `OPPORTUNITY` | `action:u8 generation:u64`, action `0` cancel or `1` request; nonzero monotonic generation, one registration per instance |
| 32 | `SERVICE_FX` | `id:u64 kind:u16 progress_ms:u32 nhandles:u32 (token:u64)*nhandles len:u32 body:len` |
| 33 | `SERVICE_CMD` | `kind:u16 nhandles:u32 (token:u64)*nhandles len:u32 body:len` |
| 34 | `SERVICE_WAIT` | `ticket:u64`, then the operands of `SERVICE_FX` after its id — a posted request without a slot. The host decodes it, holds it with its handles and doesn't start it |
| 35 | `SERVICE_SEND` | `ticket:u64 id:u64` — perform the request held under `ticket` as `SERVICE_FX` with `id`. The ticket is done |
| 36 | `SERVICE_DROP` | `ticket:u64` — forget the request held under `ticket`. It has no answer |
| 37 | `NOTICE` | `text:str` — a sentence for the app's developer, for the host's log |

The startup cold plan contains the same ordinary construction commands in
fresh and bind modes. Binding asserts and attaches the whole annotated frame;
it performs no application-state diff or regional repair. All cold effects run
after its complete DOM plan and before acknowledgement. Synchronous answers
wait in the existing bounded input queue until `STARTUP_COMPLETE`. The private
acknowledgement drains initial follow-ups, so a request issued in the cold plan
is physically issued before a follow-up can cancel it. Opportunity delivery
rechecks readiness and lifetime in Roc, selects one FIFO owner and runs that
replacement as one ordinary turn. It does not consume `max_inflight` and does
not run a body early when waiting work grows. The adapter supplies a cancellable
MessageChannel task (setTimeout(0) fallback); manual runners hold it until an
explicit `(run-opportunity)`.

`before = 0` appends to the parent's selected child container. A nonzero
`before` names a sibling. Service requests, waiting requests, `SERVICE_SEND`,
`SERVICE_DROP`, service commands, cancel, guard, notice and opportunity are
collected during application and performed after
it. A marked batch performs these effects when the call returns, before its
deferred DOM update. Reference commands and shown-property work follow the
DOM. Each class retains stream order. See
[Applied in a view transition](#applied-in-a-view-transition).

For REF, alignment is `0` Start, `1` Center, `2` End, `3` Nearest;
behavior is `0` Auto, `1` Instant, `2` Smooth. An edge is tag `0` Keep,
`1` Start, `2` End or `3` followed by `pixels:u32`. Unknown ops or enum
values are executor faults. All REF modes are counted at work index 18.
Collected commands capture element identity, so a recycled id never retargets
an earlier command. Scroll end is resolved at perform time.

**Web service request kinds**

The payload follows the service envelope. Handles occupy the envelope in
operand order. A range is `start:u64 len:u64` and follows its Blob's position
in the operation. HTTP uses `method:str url:str n:u32 (name:str value:str)*n`
followed by the operation's body and `timeout_ms:u32 cache:u8 credentials:u8`.
The service envelope carries progress frequency, with zero or at least 16 ms.

| Kind | Payload | Request |
|---|---|---|
| 1 | HTTP with `body:str` followed by `max_bytes:u64`; a nonempty body on a `GET` or `HEAD` (any ASCII case) is a contract fault | HTTP text response |
| 2 | `key:str` | Local storage read |
| 3 | `ms:u32` | Timer, 0 to 2,147,483,647 ms |
| 4 | `ms:u32` | Interval subscription, 1 to 2,147,483,647 ms |
| 5–7 | Empty | History traversal, connectivity and visibility subscriptions |
| 8 | `task:str input:bytes n:u32 (start:u64 len:u64)*n timeout_ms:u32 cancel:u8 prepared:u8 [prep:str init_len:u32 init_files:u32]` | Worker job. The prepared operand names the preparation and its prefix lengths in the input bytes and files. Cancel mode 1 stops and 2 finishes. The engine owns disposal policy |
| 9 | `port:str message timeout_ms:u32` | Port call |
| 10 | `port:str message` | Port subscription |
| 11 | `mode:u8 start:u64 len:u64 max_bytes:u64` | Read a file range into the page as bytes (1) or text (2) |
| 12 | HTTP with a Blob range for its body followed by `max_bytes:u64` | File upload |
| 13 | `algorithm:u8 start:u64 len:u64` | File digest. Algorithm 1 is SHA-256 |
| 14 | `start:u64 len:u64` | Object URL for a file range |
| 15 | HTTP with no request body | HTTP response body as a file |
| 16 | `query:str` | Declared media subscription |
| 17 | `key:str` | Session storage read |
| 18 | `key:str` | Another tab's local storage changes |
| 19 | `text:str html:u8 [html:str]` | Clipboard write. Flag 1 includes HTML |
| 20 | Empty | Storage write failures |
| 21 | `operation:u8 operands` | Cryptography |
| 22 | Empty | Declared environment snapshot |
| 60–62 | Picker, replacement and Save As records below | File open, replace and save as |

Port messages are `json:str nblobs:u32 (len:u32 bytes)*nblobs nfiles:u32
(start:u64 len:u64)*nfiles`. Timeout 0 means unlimited in the request and
positive timeouts are capped at ten minutes. Cancellation and retained
subscriptions use the common engine route.

**Web service command kinds**

| Kind | Payload | Command |
|---|---|---|
| 63 | `start:u64 len:u64 name:str` | Download a Blob range |
| 100 | `url:str` | Push history |
| 101 | `url:str` | Replace history |
| 102 | `title:str` | Set document title |
| 103, 105 | `key:str value:str` | Set local or session storage respectively |
| 104, 106 | `key:str` | Remove from local or session storage respectively |
| 107 | `port:str message` | Port command |
| 108 | `port:str` | Report a port command refused by its message encoder |

Crypto operands use `bytes` as a u32 length followed by raw bytes. Operation
1 is random bytes, `count:u64`; 2 is derive key, `hash:u8 iterations:u32
password:bytes salt:bytes`; 3 is encrypt, `plaintext:bytes
associated:bytes`; 4 is decrypt, `iv:bytes ciphertext:bytes
associated:bytes`; 5 is digest, `hash:u8 input:bytes`. Hash codes are 1
SHA-256, 2 SHA-384, 3 SHA-512; derivation accepts only 1 and 3. Password bytes
are exact UTF-8. Encrypt and decrypt each carry one box token from the key heap.
Unknown operations/hashes, malformed framing and unknown tokens are protocol
faults. Valid framing with invalid envelope parameters is a typed result.
Result 27 owns the host-minted key reference; 28 owns its bytes; 29 owns its
IV and ciphertext. Staging moves these into one Roc turn. A trap abandons
its staged handles with the poisoned heap, and the runtime releases its keys.


FX kinds 1, 12 and 15 encode cache as `1` Default, `2` NoStore,
`3` Reload, `4` NoCache, `5` ForceCache, and credentials as `1` SameOrigin,
`2` Include. Kind 12 requires cache `1`. Any other policy byte is a
contract fault. `progress_ms` is `0` off or at least `16`, set from the
issuing reaction, not a request field. The runtime passes cache and
credentials through to a mount's fetch.

**Template encoding** (`TEMPLATE` bytes): a node tree, then a hole table.

```text
node  := 1 expanded-name child-container:u8 nattr:u8 (expanded-name value:str)* nchild:u8 node*
       | 2 text:str
       | 3 comment:str
holes := nholes:u16 hole*
hole  := kind:u8 depth:u8 (container:u8 child-index:u8){depth} extra
extra := (kind 1, text)   —
       | (kind 2, attr)   expanded-name
       | (kind 3, event)  handler:u16 type:str kind:u8 policies:u32
       | (kind 4, site)   —
       | (kind 5, reference) —
       | (kind 6, property) prop:u8
```

Text and nested-site holes have an empty text node in the tree as their
placeholder. Each path step selects ordinary children or template content,
then a child index, starting at the template root. Both the depth and child
index retain their 255 bounds. Hole targets are
resolved once per row at `INST`, so later insertions by nested sites do not
shift them.

A reference hole carries no name on the wire: the engine alone holds the
name. Its `INST` operand assigns its element an id for commands such as
`REF`, freed with the row. The runtime keeps that command address separate
from event routing, which still uses the row's id.

**Web file services.** Kinds 60, 61 and 62 are open, replace and Save As
questions. A descriptor list is
`count:u32 (label:str mime:str n:u32 extension:str*n)*count`.
Their payloads follow. Flags are strictly zero or one.

| Service kind | Payload | Handles in issue order |
|---|---|---|
| 60 Open | `multiple:u8 write:u8 types` | None |
| 61 Replace | `overwrite:u8 entry:u64 size:u64 modified:i64 contents` | Target (kind 4), followed by a Blob (kind 1) only for a copy |
| 62 Save As | `name:str types contents` | One Blob only for a copy |
| 63 Download | `start:u64 len:u64 name:str` | One Blob |

`contents` is `0:u8 bytes:rest` for inline contents or
`1:u8 start:u64 len:u64` for a copy. Save As and replace cap inline
contents before admission. Web boot section 15 carries
`save_in_place:u8 max_save_bytes:u32`. An absent section has a false
capability and an 8 MiB cap.

A file-service answer's tag 0 carries `count:u32` and then that many
snapshot records in order. Each record is `size:u64 name:str mime:str
mode:u8`, followed by `entry_id:u64 modified:i64` for modes 1 and 2.
Every record stages a Blob handle. Mode 0 is read-only. Mode 1 stages a
target handle after its Blob. Mode 2 appears only on replace, where the
typed reader verifies the entry and carries the original target forward
with the new conflict base. Malformed framing and a wrong handle kind
are contract faults. The same snapshot records are used by Web handoffs.

The other tags are 1 canceled, 2 handed to downloads, 3 changed, 4 busy,
5 permission denied, 6 no activation, 7 too large, 8 unavailable,
9 commit unknown, 10 snapshot unavailable, 11 unreadable and 12
refused. Only 7 and 8 carry bytes, respectively `actual:u64 limit:u64`
and `reason:str`. All of these tags have no handles. The engine's local
inline limit refusal carries the same two measures without emitting a
service command.

**Attribute presence and values.** In `ATTR`, `HATTR` and an attribute
hole's `INST` operand, `presence` is `0` (remove, with no value operand)
or `1` (set, followed by `value:str`). Any other flag is an `executor`
fault. The static attributes in a template's node tree are always present
and carry their expanded names and literal values.

Every present value is written exactly, including `""`, `"false"` and
`"true"`. Only explicit absence removes an attribute. Typed Boolean helpers
and bare Boolean markup literals encode absence or present-empty before
this boundary. Enumerated values such as `hidden="until-found"` and raw
text values are not normalized by consumers.

**Payload kinds.** A handler's declaration chooses its payload, decoded once
at its routed site. A malformed payload is a `contract` fault naming that
site; an unknown kind number in commands is an `executor` fault.

| Kind | Payload layout | Delivering export | Allowed event types |
|---|---|---|---|
| 1 Text | UTF-8, with the per-type meanings in Event records | `event` | Any bare type except `keydown` and `keyup`; a value that is not a string is empty, and a string that is not well-formed is not delivered |
| 2 Files | `minted:u32 refused:u32 (size:u64 name:str type:str)*minted`, with staged handles in order | `event_handles` | `change`, `drop`, `paste`; no files means no dispatch. `drop` prevents both its default and `dragover`'s default |
| 3 Pointer | `id:u32 kind:u8 button:u8 buttons:u16 mods:u8 primary:u8 at:u8 [x:u16 y:u16 zone:str]` | `event` | `pointerdown`, `pointermove`, `pointerup`, `pointercancel` |
| 4 Key | `flags:u8 key:str code:str heard:u8 heard_key:str` | `event` | `keydown`, `keyup`; pass over a local handler whose keymap hears nothing; a key or code that is not well-formed is heard by none |
| 5 OpenState | One byte, strictly `0` or `1` | `event` | Helper-paired dialog `close`, popover `toggle`, or HTML checkbox/radio `change` |
| 6 Scroll | `top:u32 left:u32` | `event` | `scroll`, paced |
| 7 Size | `width:u32 height:u32` | `event` | `size`, observation report |
| 8 Seen | `intersecting:u8 ratio:u16` | `event` | `seen`, observation report |
| 9 Paste | `status:u8 [text:rest]` | `event` | `paste`; `0` Text with UTF-8 body, `1` TooLarge with no body; prevents default; text that is not well-formed is not delivered |
| 10 Click | `mods:u8 link:u8 [href:str target:str download:u8]` | `event` | `click`; Ctrl 1, Alt 2, Shift 4, Meta 8; link 0 NoLink or 1 Link; only 1 carries strings and download (strictly 0/1) |

Kind **10** rejects unknown modifier bits, link or download flags, invalid UTF-8,
truncation and trailing bytes. Link strings retain authored text. Text the browser
holds that is not well-formed suppresses delivery after declared policies act.

Kind **9** rejects any status except 0 or 1, trailing bytes after TooLarge
and invalid UTF-8 text as routed-site contract faults. Unknown clipboard or
storage failure reasons, or storage selectors outside 1 and 2, are also
contract faults; invalid GUARD operands are executor faults.

Kinds **6** and **7** require exactly eight bytes. Kind **8** requires
exactly three: an intersecting flag strictly 0 or 1, then a ratio no greater
than 1000. Truncated or trailing payloads and invalid fields are routed-site
contract faults. Their declarations allow only paced bit 8; Seen may also
carry ahead bit 32. Prevent, stop, capture, document and all other bits are
invalid on these layout declarations.

Kind **5 OpenState** is one byte, strictly `0` or `1`, delivered by
`event`. Its private helper declaration pairs `close` with shown property 6
and `toggle` with popover property 7. The same Boolean layout also serves
`change` on an HTML input whose ASCII-folded type is checkbox or radio, reading
its checked property. On another element or namespace that change dispatch is
suppressed. The native oracle records namespace at creation, including template
insertion and foreignObject context; moving a node never reclassifies it.
For the helper-paired shown events, the runtime reads `dialog.open` or
`:popover-open` at dispatch. The engine records that value in the paired
hole before the Boolean handler and settles it once as described above.
`cancel` remains text-kind with an empty payload. Malformed Boolean bytes
are a routed-site contract fault. A shown-state echo still comes only from
its controlled helper.

Key kind **4** is allowed only on `keydown` and `keyup`, delivered by
`event`. Its payload is `flags:u8 key:str code:str heard:u8 heard_key:str`.
`flags` contains Ctrl `1`, Alt `2`, Shift `4`, Meta `8`, repeat `16` and
composing `32`. `heard` has the first four modifier bits and primary `16`,
and names the original chord, or the event's chord (never primary) for `every`. `key` and `heard_key` must be nonempty;
code may be empty. Unknown bits, invalid UTF-8, truncation and trailing
bytes are a routed-site `contract` fault. Dispatch passes over a local
handler whose rendered keymap does not hear the event, as specified above;
a document declaration participates only in the document registry.

In a pointer record, `kind` is `0` mouse, `1` pen, `2` touch or `3` other.
`button` is the DOM button plus one: `0` none, `1` main, `2` middle,
`3` secondary, `4` back, `5` forward; larger bytes denote other buttons.
`buttons` is the DOM held-button mask. `mods` contains only `1` shift,
`2` ctrl, `4` alt and `8` meta; `primary` is strictly `0` or `1`.
`at` is `0` outside or `1` in a zone; only `1` carries the trailing fields.
Fractions `x` and `y` are 0–10000 and the zone key is nonempty UTF-8.
`pointercancel` must be outside. Unknown tags or bits, invalid flags,
out-of-range fractions, empty zone keys, truncated or trailing bytes and
invalid UTF-8 are a `contract` fault naming the routed site. Roc never
clamps malformed wire fractions; rounding and clamping belong to the
browser's conversion of a valid point and zone box.

**Policies.** `policies:u32` is a bit set. Unknown bits are an `executor`
fault. Policies are applied when the handler dispatches, never inferred
from the event type or decided by an engine result.

| Bit | Policy | Dispatch behavior |
|---|---|---|
| 0 (`1`) | `prevent` | Call `preventDefault` |
| 1 (`2`) | `stop` | Call `stopPropagation` only when `event.bubbles` is true; a non-bubbling event must still reach its target |
| 2 (`4`) | `capture` | The typed capturing `pointerdown` calls `setPointerCapture(pointerId)` on its declaring element before dispatch; refusal still dispatches and is observed |
| 3 (`8`) | `paced` | Typed pointermove, scroll, size or seen is a report source with the identity defined above |
| 4 (`16`) | `document` | Register a key-kind handler for document dispatch, owned by its declaring node |
| 5 (`32`) | `ahead` | Seen observation uses both 100% margins |
| 6 (`64`) | `edited` | Not of the Web platform, whose runtime refuses it: `Engine.attr_edited` on another host's own controls ([Edited attributes](engine/design.md#edited-attributes)) |

`capture` is valid only for pointer-kind `pointerdown` and `paced` only
for pointer-kind `pointermove` or the three layout kinds; `ahead` only for
seen-kind declarations; `document` only for key-kind declarations. The
three layout kinds require paced delivery.
Key-kind prevention comes from the keymap, never a static prevent bit. A known bit on another declaration is an
`executor` fault, just as an unknown policy bit is.

**Event declarations.** Types are bare text, keyed independently of their
kind and policies. Two handlers for one type on one element are a
`contract` error at mount. Types ending in `:prevent`, `:files` or
`:prevent:files` are retired syntax and a `contract` error naming the typed
replacement. Any other colon is part of the type. `focus` and `blur` are
listened as `focusin` and `focusout`.

**Element properties.** `PROP`, `HPROP` and property holes use this closed
table. Each encoded value is a `str`; the row decides its type and meaning.
Rows 1–5 and 8 apply in stream order; rows 6–7 have the timing below. `value` and `checked` mirror their
attribute; `pointer_zone` has no attribute mirror. An empty
`value` sets the live value to empty text and keeps `value=""`, so an
option remains the empty choice. A false `checked` removes its mirrored
attribute; true keeps it present.

| Index | Property | Elements | Type and encoding | Claims attribute | When applied |
|---|---|---|---|---|---|
| 1 | `value` | `input`, `textarea`, `select`, `option` | `Str`, UTF-8; the controlled-input guard and select settle apply | `value` | Stream |
| 2 | `checked` | `input` | `Bool`, exactly `"true"` or `"false"` | `checked` | Stream |
| 3 | `pointer_zone` | Any element | `Str`, UTF-8; empty key marks no zone | None | Stream |
| 4 | `keymap_down` | Any element | Encoded keymap for its paired keydown handler | None | Stream |
| 5 | `keymap_up` | Any element | Encoded keymap for its paired keyup handler | None | Stream |
| 6 | `shown` | Controlled dialog | `hidden`, `open`, `modal`; guarded by live-state table above | `open` (reserved, not a string mirror) | Hidden in stream; showing after batch, guarded by latest intent |
| 7 | `popover_shown` | Controlled element with one static auto/manual popover declaration | Exactly `true` or `false`, guarded by live state | None; helper owns its static `popover` declaration | False in stream; true after batch, guarded by latest intent |
| 8 | `inner_html` | Unsafe HTML wrapper only, with no engine children | `Str`, exact HTML source; browser parses through innerHTML | None | Stream, exactly when commanded |

Row 8 is private to `Html.unsafe_html`, never a public Prop constructor.
Pictures refuse its presence even for empty content; the oracle keeps its text
without parsing it. It adds no site, queue or standalone counter.

Rows 6 and 7 and their echo attachment are helper-only, with the attribute
and event restrictions stated above. A prerendered picture renders rows 1
and 2 through their mirrored attributes and rows 3 to 7 not at all (see
[A prerendered first page](#a-prerendered-first-page)). Showing work keeps its collected stream
position and is invalidated by a later property decision or target removal.

Rows 4 and 5 are private to `on_key` and `on_document_key`, never exposed
as `Prop` constructors. Each entry concatenates policy `p` (prevent) or
`k` (keep), place `a` (anywhere) or `o` (outside text), five modifier
characters `C/- A/- S/- M/- P/-` without spaces (`P` is primary, resolved
by the runtime and the oracle against the instance's section 18), canonical decimal UTF-8 byte length (zero, or no leading zero),
`:`, then the key's bytes. `every` is a final `a*` or `o*`, at most once.
Zero length is a valid, unhearable declared chord. The empty string hears
nothing. For example prevent Ctrl+backquote is
`paC----1:` followed by the backquote byte, and prevent primary+B is
`pa----P1:b`. A malformed encoding is an
`executor` fault. Parsing counts UTF-8 bytes, never UTF-16 code units.

A property on another element, one declared twice, and an ordinary
no-namespace attribute using a name claimed by a row on that HTML element
are `contract` errors at mount. The check uses the resolved attribute
identity: raw HTML names fold before checking, while explicitly qualified
case-preserved or namespaced attributes retain their distinct identities.
Markup literals reject the same claims at their source position.
A `value` property on an input whose current `type` is `file` is a
`contract` error when applied, naming the node, in the runtime and oracle.
The type can follow a signal, so this check cannot be made at mount.
An unknown index or a value outside its row's encoding is contained as
`executor`.

**Expanded names and child containers.** Element and attribute names share
this framing:

```text
expanded-name := namespace:u8 [uri:str] prefix:str local:str
```

The namespace is `0` HTML, `1` SVG, `2` MathML, `3` no namespace or `4` an
explicit nonempty URI, with `uri` present only for `4`. HTML, SVG and MathML
mean their standard namespace URIs; explicit aliases compare by URI identity.
An empty prefix means no prefix. A colon in an unprefixed local name remains
local data; receivers never split it to invent a prefix or namespace.

Roc resolves raw HTML case and the raw constructor's inherited namespace
before encoding, and never splits a raw name's colon into a prefix either; a
raw SVG name the colon factory below cannot keep is a construction contract
error naming its site. The raw rule opens SVG at `svg`, inherits SVG below an
SVG parent except `foreignObject`, and otherwise creates HTML. It does not infer
MathML or implement every integration point of HTML parsing. Parsed literal
names carry their full resolved identities. No literal/raw provenance flag
crosses the wire.

Receivers preserve the namespace URI, optional prefix and exact local name,
using a DOM operation that preserves that tuple. Invalid framing, grammar,
namespace pairing or a creation operation that changes identity is an
`executor` fault. Vocabulary membership is a literal check, not a consumer
restriction on well-formed raw names. XML source retains the parser's XML
grammar; computed DOM names follow the DOM boundary's grammar.

The executor normally uses the direct DOM creation operation. Two narrowly
selected empty-node factories bridge identities that operation cannot express:
an HTML template wrapper produces an unprefixed colon-bearing SVG or MathML
local name, and an XML document with one namespace declaration produces a
bare `xmlns` element in another namespace. The first requires an ASCII letter
at the start and no ASCII capitals, because HTML parsing would otherwise
change the name. The second requires XML 1.0 characters in that URI and
excludes the reserved XML namespace URI. These are construction limits on
those tuples, not a general restriction on namespace URI text.

This is an explicit exception for creating an empty node, not a markup
renderer. The runtime verifies the exact URI, prefix, local name and expected
DOM interface, removes only the factory's known namespace declaration, and
checks that no attributes or children remain before importing and returning
the node. A changed or nonempty result is an executor fault. App attributes,
text, comments and children come only from the ordinary command operands;
no app markup is sent to these factories. Temporary wrapper/document data is
bounded by the new name and URI operands and released after that creation;
no parsed source or node cache is retained for later turns.

Attributes are looked up and removed by namespace URI and local name. A
replacement retains the existing attribute's prefix and order, as the DOM
does. Raw no-namespace `xlink:href` and qualified XLink `href` are distinct and
can coexist. Namespace declarations are ordinary explicit attributes; they
do not instruct the executor to infer another node's identity.

Child-container `0` means ordinary children and `1` means an HTML template's
intrinsic `content` fragment. The latter is valid only for an exact HTML
namespace/local `template`, with or without a prefix. Both choices are legal
on such an element. Parsed HTML and XML template contents use the explicit
content target; raw ordinary construction keeps ordinary children. Unknown
roles or content on another element are executor faults. Neither the fragment
nor selecting it adds an engine node id or command.

A row template is decoded once under its already-decided names and container
roles. Cloning preserves both ordinary children and content. The executor
restores explicitly declared content-owner targets on the clone and resolves
hole paths once; it does not reparse retained bytes under a later parent.
Removal and release include owned content, while text content, page locators,
focus and event reachability follow actual DOM parentage and do not cross an
inert content fragment's absent parent link. No scope or reactive mechanism
is added for that fragment.

+++
title = "Effects and the Browser"
description = "HTTP, storage, timers, navigation, title, focus, scrolling and cleanup, through one typed effect channel."
weight = 10
template = "page.html"
+++

# Effects and the Browser

Apps never call JavaScript. Everything that reaches outside the page — a
request, a timer, the URL, local storage, focus — goes through an effect site.
An awaited request is an `Engine.Ask(output, error)`: it carries the request
and the reader of its result together. Its reaction receives
`Try(output, error)` in a turn of its own. A result includes a timeout,
refusal or timer firing; an answer is one the other side produced, such as
an HTTP response, a job's output or failure, or a port call's return.
Most snippets come from `www/samples/effects.roc`, a search page with local state.

## Effect sites

An effect site watches a signal and turns it into a list of typed asks:

- `Engine.watch(v, plan, reaction)` issues `plan(value)` at mount and again
  every time `v` changes;
- `Engine.watch_changes(v, plan, reaction)` issues only on changes after mount.

The watched signal is any `Signal`: a local state's, a cell's, or a `map` of
several. The *reaction* says what a result writes. For local state it is a
reducer, built with `st.on_result(f)`, which receives the state, the value
the request was issued for, and the result:

{{ sample(file="effects.roc", region="model") }}

{{ sample(file="effects.roc", region="http") }}

Passing the issued-for value is what makes out-of-order answers safe. If the
user typed again before the first answer arrived, the reaction sees an old
query and ignores the answer. Which answer wins is your decision, made in
ordinary Roc.

Each ask keeps the reader chosen when it is issued. A result uses that
reader even if the signal has changed; a resource never runs its plan again
to interpret an answer. If a plan mixes different successes or errors, map
each ask into one application vocabulary with `map_ok`, `map_err` or `map`
before building the list. The File Tools sample does this for upload,
digest, preview and text reads.

A kept request moves its issued-for value and reader together to the nearest
surviving owner on disposal. Cancellation, supersession, a terminal result
or refusal releases its reader; subscription messages and progress retain it.

Because sites issue on *change*, two equal values in a row issue once. A
request the user's action asks for, which must be sent again for an equal
value, is posted to an outbox instead.

### Sending when the user acts

A save, an add or an order is asked for by a click, not by a value
changing. It goes to an *outbox*. `Engine.outbox(sender, |box| body)` makes one
together with what sends its posts, as `Engine.state` makes a state. A handler
in `body` posts with `box.post(item)`, and the sender,
`Engine.on_post(plan, reaction)`, issues `plan(item)` when the turn ends:

{{ sample(file="effects.roc", region="post") }}

- Each post is sent, an item equal to the last one included. A turn may post
  several times.
- The reaction is given the item it was posted with, so several posts can be
  in flight and each answer knows its own.
- Nothing is sent at mount, and nothing is ever cancelled for a later post,
  as with `watch_changes`.
- When too many requests are in flight ([Bounds](#bounds)), a posted one waits
  and is sent when another is answered, in the order of the posts. It is never
  answered `Refused` for that. Its reaction just runs later.
- `box.post_by(signal, |value, payload| [item])` reads `signal` when the event
  fires and posts each item of the list, so an empty list posts nothing. Join
  it with `also` to a handler that writes a state. After that handler it reads
  what the handler wrote, and before it what was there.
- `box.on_result(|item, result| [next])` is a reaction that posts.
- Inside `body` the states around the outbox need one more `lift`.

**Order.** All posts of a turn are sent in the order in which they were made,
whichever outbox they went to. Where an outbox stands on the page means
nothing. What the watching sites ask for in the same turn goes first.

**When its part of the page goes away.** An outbox goes with the part of the page
that holds it, but no post is lost:

- A post of that turn is still sent.
- What a post asked for before follows [the rule of its kind](#when-a-site-goes-away):
  an HTTP request is answered all the same, and a timer or a worker job stops.
- The reaction to a late answer may post to the outbox once more, and that post is
  sent too. The sender then reads the last value of each state that has gone. Only
  what such a post asks for that would have stopped with its part isn't asked for.

`sender.restarted_by(signal)` starts the sender afresh when a value changes, with
the same rule for what it has asked for.

#### An outbox of the store

A field `sending: Engine.outbox_cell({})` in the record of the store's cells is an
outbox that lives as long as the app. A decision posts to it with
`cells.sending.post(item)`, a write in its list, next to those that change the
cells. The start of the program names what sends each one:

{{ sample(file="shop/Shop.roc", region="senders") }}

An app doesn't start when an outbox of its store has no sender, or has two, and
the message names the outbox. The order of the list means nothing.

`cells.sending.outbox()` is the same outbox as the `box` that `Engine.outbox`
gives, for a component that takes one and posts from its own handlers.

`store.after(writes).posted(cells.sending)` is the list of what the writes posted,
so an `expect` sees both what changed and what is sent. Starting a group of
cells again with its `reset` takes no post back.

### Results that write the store

When a result changes shared state, the reaction is a decision: one pure
function from the result to a list of writes
([Shared State](@/docs/shared-state.md#decisions)). `Engine.react(decide)`
gives `decide` the value the request was issued for and the result.
`Engine.react_by(v, decide)` also gives it the value `v` holds when the
result arrives, read once and before anything is written. This is the
shop's order, from `www/samples/shop/Shop.roc`:

{{ sample(file="shop/Shop.roc", region="answer") }}

`ordered` is tested as a function, with no request made
([Shared State](@/docs/shared-state.md#starting-again) shows its `expect`),
and a spec stages the server's answer:

{{ sample(file="shop/specs/check-out.scm", syntax="scheme") }}

`first.also(second)` makes one reaction of two, both run for one result: a
component's own reducer, and the reaction its owner handed it.

## Superseding sites

`watch` and `watch_changes` never cancel what they issued. When only the newest
value's answer matters — a search box, the selected item — say so with a
superseding site instead of filtering answers in the reaction:

- `Engine.keep_current(v, plan, reaction)` lets old work finish while accepting
  only the latest issuing step's results. All requests from that step may
  answer, including progress. A changed value with an empty plan invalidates
  the earlier step too. Withheld answers count as delivered to the site, but
  run neither their reader nor reaction. After disposal, an eligible kept
  request must also match the signal read in its surviving ancestor. Use
  `watch_latest` for subscriptions. Keep `watch` or `on_post` when every outcome
  matters, such as a mutation whose failures must all be shown.
- `Engine.watch_latest(v, plan, reaction)` issues like `watch`, but before it issues
  for a new value it cancels everything it still has in flight for earlier
  ones: the fetch is aborted, a subscription stops, a timer is cleared, and a
  late answer never reaches the reaction. A `plan` that returns `[]` makes a
  change a pure cancel.
- `Engine.resource(input, { init, pending, plan, resolve }, body)` keeps the
  results in a signal that `body` reads like a derived signal. `pending(s, a)`
  sets the signal when the input changes, in the same turn (a loading state
  that still holds the previous answer, say); `resolve(s, a, res)` sets it
  from each result for the current input. Readers below do no work when
  either returns an equal value. `Worker.resource` and `Port.resource` (taught
  in [Workers](@/docs/workers.md#showing-its-answer) and
  [Ports](@/docs/ports.md)) are resources that follow one answer, held as
  an `Engine.Remote`.

- `Engine.gather(asker, inputs, body)` asks one request per input, all at
  once, and keeps the answers in an `Engine.Gathered` signal: `jobs`, each
  input's job as `Working`, `Answered(output)` or `Failed(error)`, and
  `all`, an `Engine.Remote` of the whole list in input order once no job is
  working (or the first failure). `working` counts the jobs still to answer.
  `Worker.gather` is this for a task's jobs;
  see [Workers](@/docs/workers.md#one-question-several-jobs).

Both cancel only on a new value. Disposing them follows the same rules as any
effect site: subscriptions and timers stop, and an admitted request still
completes in the nearest surviving owner, where its write to the disposed
resource is skipped.

A reaction that compares a serial, or the value it was issued for, with the
state to drop an old answer is asking for `watch_latest`: let the site cancel the
old request instead. Keep `watch` and such a check only where cancelling an
in-flight request would be wrong, such as a write the server must finish.

An `Engine.Remote` signal is read with `remote.answered()`, the latest answer
as a `Try`: `?? default` shows a fallback, `.map_ok(f)` picks from it, and a
handler matches `Ok(output)`. It keeps the answer while a newer request is
pending, and is `Err(NoAnswer)` before the first answer and after a
failure. To combine the answer with state outside the resource (the page a
list is on, say), lift that state in and map both:
`v.lift().map2(r, |s, remote| ...)`.

## Requests

Plans return typed asks. The reaction receives the listed value inside `Ok`,
or the ask's typed failure inside `Err`.

| Ask | Success and failure |
|---|---|
| `Engine.http({ url, … })`, `file.upload({ url, … })` | A response with `status`, `headers` and text `body`, at every status; `Network(message)`, `Timeout` or `Refused` |
| `Engine.http_body({ url, … })` | A 2xx text body; also classifies other statuses as `Status(code)` |
| `Engine.storage_get(key)`, `Engine.session_get(key)` | Text, including an empty string; `Missing` or `Refused` |
| `Engine.storage_changes(key)` | Another document's `Set(text)` or `Removed`, newest per frame; `Refused` |
| `Engine.storage_write_failures({})` | `{ store, key, reason }`, where store is `Local` or `Session` and reason `Quota` or `Unavailable`; `Refused` |
| `Clipboard.text(text)`, `Clipboard.html({ text, html })` | `{}`; `NotAllowed`, `Unavailable` or `Refused` |
| `Engine.timer(ms)`, `Engine.interval(ms)` | I64 wall-clock milliseconds, once or repeatedly; `Refused` |
| `Engine.popstate({})` | The URL on back or forward; `Refused` |
| `Engine.online_changes({})`, `Engine.visibility_changes({})`, `Engine.media_changes(query)` | The corresponding boolean, newest per frame; `Refused`. A media query must be declared in `ProgramProps.media` |
| `task.ask(input)` | The task's output or `Worker.Error(error)`; see [Workers](@/docs/workers.md) |
| `file.read_bytes(props)`, `file.read_utf8(props)` | Bytes or text; `FileError`, including refusal |
| `file.sha256()`, `file.object_url()` | Digest bytes or a URL; `FileError` |
| `File.fetch({ url, … })` | A response with `status`, `headers` and a file `body`, at every status; `Network(message)`, `Timeout`, `TooLarge` or `Refused` |
| `call.ask(input)`, `subscription.ask(input)` | The declared port output or message; `Port.Error` |
| `Engine.again({})` | `{}` in a follow-up turn |

Commands such as `Engine.title`, `Engine.push`, `Engine.replace`, storage writes,
focus, scrolling, downloads and port sends await no result. Put one in a typed plan with
`Engine.command(command)`. Cleanup plans still return `List(Command)`.

`Engine.ask_of(protocol, input)` adapts a request/result protocol once, when
issuing it. Task and port request/result methods remain useful for pure
protocol tests and resource adapters. `ask.sent()` exposes the request for
such tests. `Engine.raw(request)` deliberately receives the whole
`Engine.Result` union; ordinary app reactions use the typed constructors.

`Engine.http` leaves HTTP status policy to the app. Use `http_body` when a
non-2xx response is a failure, or map the full response yourself when headers
or another policy matter. Public timeout props are `Unlimited` or `Ms(ms)`;
the runtime caps an armed timeout at ten minutes.

To see where a worker job's time goes and how busy the pool is, read the
runtime's monitor; see [Monitoring Workers](@/docs/worker-monitoring.md).

### Building URLs

Build request URLs from decoded text with `Url`, as the search sample does.
A checked root-relative literal needs no invented origin. `append_query_param`
keeps a search value in one query pair, and `request_target` emits the path
and query HTTP sends, without a fragment or origin. Use `to_str()` when
passing an absolute URL to a browser request: its origin must be retained,
and a valid absolute path beginning `//` would otherwise be read as another host.

For a path name, handle the result of `append_path_segments`: an empty name,
`.` or `..` has no safe target. To read a location, parse it once and use
`path_segments` and `query_pairs`; malformed escapes and escaped invalid UTF-8
are typed errors. Parsing normalizes dot segments and retains other empty
segments. The strict HTTP(S) subset rejects browser repairs and a root-relative
path whose normalized text begins `//`, which would mean an authority reference.

### HTTP options

Build a request with `Engine.http({ url })`. Its `HttpProps` default to
`method: "GET"`, empty `headers` and `body`, `timeout: Unlimited`,
`cache: Default` and `credentials: SameOrigin`. `timeout: Ms(ms)` is capped
at ten minutes. A finite timeout must be at least one millisecond: `Ms(0)`
is a contract error when `Engine.http` constructs the ask; use `Unlimited`
for no timeout. A `GET` or `HEAD` request carries no body, so one given a
nonempty `body` is a contract error there too: the browser would send it
without the body. Send a body with `POST`, `PUT` or another method. Cache modes are `Default`, `NoStore`, `Reload`, `NoCache`
and `ForceCache`, passed directly to the browser's fetch policy. A polled
status endpoint can use `NoStore`; `NoCache` permits a stored response after
revalidation. `Include` credentials permit cross-origin cookies subject to
the browser's cookie and CORS rules. There is no `Omit`, `OnlyIfCached` or
`mode` option.

`File.fetch` has the same cache and credentials options. `file.upload`
has credentials but no cache option. A mount's own `fetch` receives these
options on every request, even when progress is requested.

### Transfer progress

Attach a progress handler to the final-result reaction:

{{ sample(file="effects.roc", region="progress") }}

`Transfer` carries `direction` (`Sending` or `Receiving`), `done: U64` and
`total: Known(U64)` or `Unknown`. The handler receives the value the request
was issued for, as the final reaction does. `State.on_progress` writes local
state; `Engine.react_progress` builds a pure decision over store cells.
Attaching it with `reaction.with_progress(props, handler)` asks for progress
on every HTTP, upload or fetch request that site issues. `every_ms` defaults
to 100 and has a floor of 16 milliseconds. `Reaction.also` composes progress
handlers in the same atomic order as final reactions, with the smaller
interval for the composed site. A later `with_progress` replaces its progress
attachment. `resource` and `gather` have no
reaction to attach it to; use a `watch_latest` site when progress matters.

A report does not answer or retire the request. One undelivered report per
request waits for a frame and newer counts replace it in place. The final
result drains earlier reports first; cancellation and timeout discard them.
`Result` gains no progress arm, so existing answer helpers keep their meaning.
A reparented request's progress handler runs in the surviving ancestor's
environment; writes to retired local state are skipped and counted.

Receiving an HTTP body is counted from its response stream. Its total is
unknown when the length is absent, encoded, or the runtime cannot establish
that the visible length describes the decoded body. Uploads and default-cache
file downloads that ask for progress use `XMLHttpRequest`, keeping the file
body in the browser. A cross-origin upload with progress sends a CORS
preflight: the server must answer `OPTIONS`, even when the same upload without
progress is a simple request.

A file download with both a non-default cache mode and progress uses a fetch
stream, holding the body in JavaScript memory up to `maxFileBytes`. A mount's
own `fetch` is always honoured; it likewise counts received bytes from the
stream and reports sending complete once for an upload. Both transports
answer the same status and headers; a fetched file's type is the response's
`Content-Type`, or empty when absent. Progress is a courtesy, and may be coarse
when the transport cannot expose intermediate counts.

Cancelling or superseding a transfer aborts its fetch or XHR. Disposing its
site keeps an admitted request running under the ordinary reparenting rule.

### User activation

Requests and port commands posted by a click's `on_post` or `on_post_by` site
are performed inside that click's listener. A gesture-sensitive browser
operation must start in the handler before yielding. Starting it from a later
answer or timer turn has no guarantee of activation. See the
[permission and share recipes](@/docs/port-recipes.md#a-gesture-reaches-the-handler).

## Commands

Commands are emitted and forgotten, so their reaction is `Engine.ignore({})`:

{{ sample(file="effects.roc", region="commands") }}

## Animation

Ask for `ViewTransition(types)` from an effect site watching the value whose
change should animate. A result turn then animates just as a click does:

{{ sample(file="transitions.roc", region="transition") }}

It marks the complete batch of one host call, including its follow-up turns.
Several requests merge their types in first-issue order, removing duplicates.
The command awaits no result, occupies no in-flight slot, and never marks the
mount batch, even if a `watch` asks for it there. `watch_changes` expresses
that intention directly. Types are passed to the browser as supplied; use CSS
identifiers matched by `:active-view-transition-type()`.

Style the browser's snapshots with CSS. Give each independently moving row a
unique `view-transition-name` derived from its stable app key, with an identifier
prefix such as `book-`. A shared `view-transition-class` lets many uniquely
named rows share animation rules. Reading List demonstrates moves, entries
and removals, with different active types for shelf and book changes. Its CSS
lives with its Roc view, so every mount uses the same rules.

A transition captures at document scope and there is only one running per
document. A later one replaces the previous animation at its final state,
including animations from another mount. The browser's capture cost follows
the page and its named elements, rather than how many rows changed. Name only
what should move independently. If your app is embedded in a page it does not
own, mount with `viewTransitions: "off"`; the default is `"document"`.

The browser calls the update asynchronously. Until then the old page remains
and inputs queue; once the update runs, its DOM commands and node commands
such as focus run together, then queued inputs drain. An event for a removed
element is dropped. Effects that name no node, including saves, port commands,
HTTP and storage, run immediately when the call returns, preserving a click's
user gesture. This deliberately puts them before focus and other node commands
in a marked batch, even if issued later. The API being absent, an actually
hidden document or the mount option `"off"` applies directly with the usual
DOM-before-effects order. A missing callback falls back after 1000 ms, and a
full queue while waiting forces the update sooner.

### Input and reduced motion

`::view-transition { pointer-events: none; }` lets input reach **uncaptured**
parts of the page. Elements inside a captured subtree remain unavailable to
hit testing until their snapshots finish. Reading List sets the root's
`view-transition-name` to `none` and captures book rows only: its form and
shelf buttons stay interactive, while controls inside a transitioning book
wait for its snapshots to finish. This is a browser cost the app's capture
boundaries and animation duration must account for. See the browser's
[guide to groups of named elements](https://developer.chrome.com/docs/modern-web-guidance/guides/ui-behaviors/group-element-transitions).

Honor `prefers-reduced-motion` in the app's CSS. For example, turn off the
snapshot animations:

```css
@media (prefers-reduced-motion: reduce) {
  ::view-transition-group(*),
  ::view-transition-old(*),
  ::view-transition-new(*) { animation: none !important; }
}
```

An app that wants not to ask can also declare a
[media preference](#media-preferences) and gate its request plan. The runtime
never guesses a motion preference. Duplicate live transition names can reject
the animation; the update still applies and the monitor reports the rejection.

### Entries and long exits

`@starting-style` supplies a newly inserted element's initial CSS, including
on mount. A moved row uses `insertBefore` and can replay that entrance. Inside
a view transition, style entering snapshots through
`::view-transition-new(...):only-child` instead. Reading List limits its
`@starting-style` fallback to `@supports not (view-transition-name: none)`.

Removing a row still removes its real DOM, routes, state and scoped requests
in the ordinary turn. Its old snapshot can fade after removal; the runtime
keeps no outgoing node. For a long exit that must keep real content on the
page, model leaving in the app:

{{ sample(file="transitions.roc", region="leaving") }}

Here the keyed row stays mounted with a `leaving` class while its row-scoped
1500 ms timer waits. CSS gives that class the matching exit animation. Both
`Fired(_)` and `Refused` remove it, so an exhausted in-flight allowance cannot
leave it stuck. Specs can assert this intermediate state in either runner.

No animation-frame subscription is needed. CSS transitions interpolate
progress between values written by an `Interval`; a countdown uses an
`Interval` directly. A custom canvas element can own its drawing frame loop
and read the latest state from an attribute, without making Roc compute a
turn for every frame.

## Startup data

For a deterministic prerendered entry, request live facts after construction
with `Engine.environment`; see [Startup and Deferred Content](@/docs/startup.md).
Its typed answer has the same fields described below. The existing boot-based
constructors remain available for pages whose first render intentionally reads
live facts.

Values a boot-based app needs before its first render come in the boot data.
`Engine.program_boot` declares the storage keys to read, and receives the URL,
those values, and whether the browser is online, the page visible and local
storage usable:

{{ sample(file="effects.roc", region="boot") }}

When local storage is unavailable (disabled site data, a throwing
`localStorage`, or a declared key holding text Roc cannot hold, such as a
lone surrogate another script wrote), `boot.storage_available` is false and
`boot.storage` is empty. After boot, a read of a key whose value cannot be
read answers `Missing`, as a read of an absent key does.
Session storage has the same rule: declare `session_keys`, read them with
`Engine.boot_session(boot, key)`, and check `boot.session_available`.
`boot.session` is empty when that service is unavailable. Each service is
independent, so one can work while the other cannot.

`Engine.program_store` takes the same configuration for an app with a store,
and hands the boot data both to the function that starts the store and to
the view (see [Shared State](@/docs/shared-state.md#starting-values-from-the-boot-data)).

Both functions accept defaulted `ProgramProps`: omit `storage_keys` and
`session_keys` for none, `max_inflight` for 32, `media` for no queries and `zone_days` for
366 days each side of mount, or pass `{}` for all defaults.

A page embedding an app can supply `environment.online()` and `visible()`
readers, called at boot and when the corresponding browser event answers a
live subscription. Both return booleans. `environment.matchMedia(query)`
is called for each declared query at boot and when a media subscription
starts. It returns an object with Boolean `matches` and `addEventListener`
and `removeEventListener` methods. The subscription retains that object
and reads `matches` when its `change` event arrives.

Omitted readers use the browser through the runtime's window and document.
Report scheduling also reads `visible()` to choose a frame or the hidden
page's microtask drain. Tests can supply fixed facts while exercising the
real subscription listeners.

Keep services in their own options: `storage` and `sessionStorage` provide
local and session reads and writes,
`fetch` performs HTTP requests and `ports` supplies port handlers. The URL
comes from the document's location, and `max…` options cap deployment work.
Unknown environment keys, non-functions and failed boot reads refuse
mount; a reader that throws or returns the wrong type later stops the
instance with an `executor` fault.

## Drafts and other tabs

Session storage survives a reload in the same tab. Use it for a draft,
with local storage for the saved document. On boot, choose the draft before
the saved document. The Markdown Editor demonstrates that choice. It keeps
the draft even after Save, so a failed local write cannot discard the safety
net. After a reload it treats a restored draft as unsaved until Save, without
comparing two potentially large documents.

{{ sample(file="effects.roc", region="session") }}

Build a command with `Engine.storage_set` or `Engine.storage_remove` and
choose `Session` or `Local`. A successful write adds no result turn. A
write that cannot persist warns in the console. Subscribe with
`Engine.storage_write_failures` to receive each failure’s `store`, `key`
and `reason` in a separate turn, one task after its batch. A full
store reports `Quota`; an unavailable one reports `Unavailable`. Handle
`Refused` too: that means the subscription could not take an in-flight slot,
so it will report no failed writes.

`Engine.storage_changes(key)` subscribes to another document's writes to a local
key. A `storage` event captures its `newValue` immediately, or `Missing`
for removal, `clear()` or a value Roc text cannot hold. The subscription reads these as `Removed` or `Set(value)`. These are reports, so several waiting writes to
one subscription replace its queued value in place. A `clear()` reports
`Missing` to every subscription. This document's own writes never echo,
and session storage has no cross-tab subscription.

The app decides what another tab's value means. A clean editor can load it;
a dirty editor can ask whether to load theirs or keep its own. A report
can describe a value this tab has already replaced with a later write.
Local storage cannot order concurrent writes; use an app-level revision
when convergence matters. Another mount in the same document also raises
no `storage` event; use an app's port over `BroadcastChannel` if those
mounts must communicate.

## Warning before leaving

`Engine.guard_leave(dirty)` renders no DOM. While any mounted guard reads
true, the runtime asks the browser to confirm leaving the document:

{{ sample(file="effects.roc", region="guard") }}

The engine settles all guards once at the end of the turn. Replacing one
true guard with another keeps the warning on, with no off/on gap. The site
uses no in-flight slot and cannot be refused. False signals and disposal
remove their contribution. Unmount and recovery remove the listener; a
poisoned app keeps its last applied warning while its page remains visible.

This is a courtesy, with no custom message. Browsers require prior user
interaction and may skip the dialog, particularly on mobile. A same-origin
reload can preserve that interaction, so a restored dirty draft can still
ask before the reader leaves again. Keep a session draft as the safety net. In-app navigation is already the app's own `Push`
decision, so this guard adds no in-app router callback.

## Copying and pasting text

`Clipboard.text(text)` writes plain text. `Clipboard.html({ html, text })`
writes both representations in one item, so an app never relies on a
browser accepting two writes in one gesture. Post the request from the
button's turn to keep that gesture's activation:

{{ sample(file="effects.roc", region="clipboard") }}

`on_post_by(box, reading, plan, reaction)` keeps the posted marker as its
equality input.
It samples `reading` when the post issues and gives `plan` that reading and
the item. Changes to the reading alone issue nothing. This keeps a large
document in its source cell, rather than retaining it in an old outbox post.
The reaction still receives the posted item; put any identity the answer
needs in that item explicitly. A reader returned by the plan may capture
parts of the sampled reading; those captures remain live until its request
ends. A later sample cannot change an already-issued reader.

The clipboard ask delivers `Ok({})` or `Err(NotAllowed)`,
`Err(Unavailable)` or `Err(Refused)`. `NotAllowed` covers denied permission, missing activation or
an unfocused page; `Unavailable` covers an absent clipboard service.
Outside a click's turn Chrome usually permits a focused page, while
Firefox and Safari require activation. The write cannot be aborted, so its
request is kept when its site is disposed, like an HTTP request.

`Html.on_paste_text(handler)` receives `Text(text)` or `TooLarge`, and
prevents the paste's default on that element:

{{ sample(file="effects.roc", region="paste") }}

The runtime reads plain text during dispatch. `maxPasteBytes` caps its UTF-8
size, 4 MiB by default; over the bound the app receives `TooLarge`. The
browser first provides the whole string; the limit then bounds validation,
UTF-8 copying and Wasm staging. Pasted text that is not well-formed
Unicode (a lone surrogate, which Roc text cannot hold) is not delivered at
all, nor is an input's value that holds one; the runtime monitor counts
each in `page.textRefused`. A key event whose key or code holds one is heard
by no keymap. An element takes pasted text or pasted files, since it has one handler per
event type. An ordinary `on("paste", ...)` still receives its ordinary
empty text payload. Reading the clipboard on demand remains a port's
business; the paste event covers text the user chooses to paste.

## Time, randomness and locale

A boot-based first render receives `boot.now_ms` (I64 milliseconds since the
Unix epoch), `boot.seed` (U128), `boot.languages` in preference order and
`boot.zone`. A deterministic entry receives those fields from a later
`Engine.environment` request. Each returned value is an immutable sample;
request another when the app needs fresh facts. `Engine.timer` and `Engine.interval`
answer with an I64 wall-clock sample, in milliseconds since the Unix epoch,
when their callback ran.

`Engine.timer` accepts delays from 0 to 2,147,483,647 milliseconds;
`Engine.interval` accepts periods from 1 to that same browser limit.
A zero interval or a larger delay is a contract error when the site issues
it, before admission. A zero one-shot delay remains legal: it samples time
on the callback rather than imposing a timeout.

### A clock for what is shown

Initialize a clock cell from boot and write each interval sample into it:

{{ sample(file="time/TimeApp.roc", region="clock") }}

Counting ticks drifts when the browser delays them. This cell is as old as
its last sample; use it for relative ages such as "3 min ago". Field Notes
samples every thirty seconds, with a separate clock cell so only time-reading
holes refresh. It also requests a fresh sample on returning visible.

### A sample for an action

An action posts to an outbox; its site issues `Engine.timer(0)` and the reaction
uses that timer's sample:

{{ sample(file="time/TimeApp.roc", region="stamp") }}

The sample arrives a task after the action, rather than inside its turn.
Background throttling can delay it by seconds or minutes, and suspension can
delay it further. The timer holds an in-flight slot until it answers; handle
`Refused`, here by using the last clock sample. The wall clock may jump
backwards. Field Notes then shows "just now" rather than a negative age.
Pure decisions take these values as data, so their tests need no real clock.
`Self` still answers bare `Now`, which carries no time.

### Local dates and language

`boot.zone` is the user's offsets in minutes east of UTC over an inclusive
span the browser measured, one to 128 of them. It is opaque: only checked boot/environment facts and
`Engine.utc` make one, so it is never malformed. `zone.name()` is its IANA
name (`""` when the browser did not know one), and `zone.offset_at(time)`
the offset at a time, or `OutsideZone` beyond the span; handle it without
guessing an offset:

{{ sample(file="time/TimeApp.roc", region="zone") }}

Ask for the span in the program's `zone_days` (366 by default, at most 7305
on each side of mount). The browser probes offsets daily and bisects changes
to the millisecond. If more changes than fit are found, the span is shortened
from both ends, still including mount time. Its returned bounds remain true.
The zone and languages stay as mounted until reload, even if the user's
settings change while the page stays open.

Formatting belongs to the app. This sample's pure civil-date conversion is:

{{ sample(file="time/Time.roc", region="calendar") }}

The app chooses its own pattern: Field Notes uses twelve hours for its first
language `en-US`, twenty-four otherwise. This is an app rule, not CLDR.
[Browser CLDR formatting](@/docs/port-recipes.md#browser-locale-formatting) can use a batched port call; a hole never calls
`Intl` synchronously. The platform ships no calendar or formatting package.

### Ids from the seed

Keep a generator's state in a cell, or with the value whose parts must agree
with it. The sample chooses a pure, non-cryptographic SplitMix64 stream and
folds both halves of the boot seed into it:

{{ sample(file="time/Time.roc", region="seed") }}

The platform provides entropy, not an id generator or a collision guarantee.
Field Notes chooses `n-` plus sixteen hex digits; Reading List chooses `b-`
and sends its database a whole book, including id and sampled time, minted
in Roc. The database port stores those values unchanged.

### Readers and deterministic specs

`environment.now()` defaults to `Date.now()` and is read at mount and when
each timer or interval fires. It accepts a safe-integer Number or an I64
BigInt. `seed()` returns sixteen little-endian bytes as `Uint8Array(16)`, defaulting to
`crypto.getRandomValues`; absence or failure refuses mount. `languages()`
defaults to the browser's first sixteen language strings that fit 64 UTF-8
bytes each, or `["en-US"]` when none remain. `timeZone(days)` returns the zone
table; timestamp fields accept safe integers or I64 BigInts.
`primaryModifier()` answers `"Control"` or `"Meta"`, the modifier an app's
`Chord.primary` chords hear; it defaults to Meta on macOS and iOS
(`navigator.userAgentData.platform`, else `navigator.platform`) and Control
elsewhere, and is read once at mount. Injected readers
must already meet the bounds. An unavailable or overlong default browser
zone name becomes `""`, while malformed reader data refuses mount. A failing
`now()` after boot is an `executor` fault, never a fabricated timestamp.

Specs control these readers through their manual clock, seed, languages and
zone ([Testing](@/docs/testing.md#time-and-document-facts)). Advancing that
clock fires nothing. Page JavaScript still has its real clock; a port must
not mint these app timestamps. Workers get no boot or clock service: send
any time or randomness a job needs in its ordinary input.

## Cryptography and bytes in text

`WebCrypto` provides secure random bytes, PBKDF2 key derivation, AES-256-GCM
encryption and decryption, and SHA-256/384/512 digests. They are typed asks:
use them in ordinary effect sites, with the same in-flight bound, result
turns, cancellation and counters as other requests. They are scoped;
disposing their site or superseding its input discards the answer.

An encrypted project needs a fresh salt, an application-chosen KDF cost and
an envelope containing that salt, the KDF parameters, IV and ciphertext.
Those choices stay in Roc. The platform derives a non-extractable AES key
from the exact UTF-8 password, without normalization, and generates a fresh
12-byte IV for every encryption. Applications cannot supply an encryption
IV. Ciphertext includes its 16-byte authentication tag. Associated data,
such as a project id, is authenticated without being encrypted or returned.

{{ sample(file="webcrypto.roc", region="requests") }}

`WebCrypto.random_bytes(16)` generates a salt. It uses secure browser entropy
independently of `boot.seed`; there is no fallback to a pseudorandom stream.
`WebCrypto.digest` takes `Sha256`, `Sha384` or `Sha512` and bytes. For a file
already behind a handle, use `File.sha256` to avoid reading it into Roc.

Keep `WebCrypto.Key` in the cell or local state that represents an unlocked
session. A key has no bytes accessor, export, port encoding or worker
encoding. Its lifetime follows Roc references, including any values that
still hold it after a cell is written; a key is neither a project name nor
a token the application must release. Dispose or supersede pending unlock
work when locking, so an earlier answer cannot unlock the session again.

{{ sample(file="webcrypto.roc", region="ownership") }}

The closed `WebCrypto.Error` distinguishes `NotAuthentic` (a wrong key,
modified ciphertext or wrong associated data; no plaintext is delivered),
`InvalidParameters` (salt shorter than 16 bytes, zero iterations, a non-12-byte
IV or ciphertext shorter than the tag), `TooLarge` (a deployment ceiling),
`Refused` (admission or key slots), `Unavailable` (secure browser cryptography
is absent) and `Failed` (another cryptographic service failure).

Mount options `maxCryptoBytes` (8 MiB by default, at most 64 MiB) and
`maxCryptoIterations` (1,000,000 by default, from 1 to 10,000,000) cap requests;
the byte ceiling may be zero, and the fixed digest output does not count.
The app still chooses its own salt, iteration count and envelope. The byte
ceiling counts password and salt together, plaintext and associated data
plus the 16-byte tag, ciphertext and associated data, a digest's input, or
the number of random bytes requested. Each instance holds at most 64 keys.
The cryptographic executor admits at most 32 operations, counting those
awaiting execution and those already running. A canceled running operation
still counts until its browser promise settles. Another operation answers
`Refused` instead of waiting for capacity.

For binary data in a text-only place, such as local storage, use the pure
`Base64` module. Its standard RFC 4648 encoding includes padding and no line
breaks. Decoding accepts only canonical base64 and answers `NotBase64` for
whitespace, URL alphabet symbols, malformed padding or nonzero unused bits.
Base64 is an encoding; authenticate the decoded encrypted envelope before
using its plaintext.

{{ sample(file="base64.roc", region="codec") }}

Both spec runners perform real PBKDF2, AES-GCM and SHA-2 on `run-effect`.
Their random bytes are the same deterministic test stream, independent of
the boot seed. Tests can therefore exercise lock/unlock and tampering without
replacing encryption with a fake. `expect-keys` checks live handles;
`max-crypto-bytes` and `max-crypto-iterations` in setup test deployment refusals.

## Navigation

{{ sample(file="effects.roc", region="routing") }}

Keep the app's navigation *intent* separate from the current location, so
that following the back button updates the location without pushing a new
entry: post each place the app asks to go to an outbox, and push what is
posted. Links inside the app should use a click handler with the `prevent`
policy (`Engine.on_with("click", { prevent: True }, ...)`) so the browser does not navigate on
its own.

In an app with several pages the location and the outbox are cells of the
store, so a link anywhere asks to go somewhere with one write, and the move
itself is one decision. [Conduit](@/examples/conduit.md) is built this way.

## Subscriptions and lifetime

Connectivity, visibility, media, other documents' storage writes, a
port's `Latest` messages and transfer progress report current state. They
wait for the next animation frame; a newer waiting report
from the same source replaces the earlier one in place. A visible
page given no frames drains within 100 ms, and a hidden page drains at the
end of the reporting task.

Clicks, key presses, interval ticks, final request results and a port's
`Every` messages are occurrences. Each is delivered separately. An
occurrence first delivers reports queued ahead of it, so a click sees the
latest state reported before that click. Reports raised after it wait
behind it. An `Every` port message joins this order when its subscription's
turn comes; reports raised while it waited in the port's own queue come
first.

The runtime captures a report's value when it arrives. Cancelling its
request or subscription drops waiting reports without delivering them. Use
[`hold-reports` and `release-reports`](@/docs/testing.md#reports) in a spec
to state what a frame of reports should do.

### When a site goes away

Subscriptions (`Interval`, `Popstate`, `OnlineChanges`, `VisibilityChanges`,
`MediaChanges`, `StorageChanges`, `StorageWriteFailures`,
a port subscription), timers, operations on files on the page (`ReadBytes`,
`ReadUtf8`, `Sha256`, `ObjectUrl`) and worker jobs belong to their site.
Disposing the site — because its branch switched or its row left a list —
cancels them:

{{ sample(file="effects.roc", region="subscriptions") }}

Requests whose answer may matter after the site has gone are not cancelled
when it goes: `Http`, `Upload`, `Fetch`, `StorageGet`, `SessionStorageGet`,
`ClipboardWrite`, port calls, choosing and saving files, and the
jobs of a task that says `on_dispose: Keep` (see
[Workers](@/docs/workers.md#lifetimes)). They are handed to the nearest
surviving ancestor, and the reaction runs there when the answer arrives.
Writes to local states that were disposed with the site are skipped. Writes
to cells of the store are made as they would have been: the store is not
disposed with anything. Only unmounting the whole app abandons such a
request.

## Focus

Focus is a command on a named reference. Mark the element with
`Engine.ref(name)` and ask for `Focus(name)`, `Blur(name)` or
`SelectText(name)`. The request is resolved at the end of the turn, so it can
target an element the same turn created:

{{ sample(file="effects.roc", region="focus") }}

`Engine.ref_s(name_signal)` lets the name follow a signal, including a row's
key in an `each` or table view. A rename changes only the engine's reference
map and writes nothing to the DOM. The empty name names nothing, so only a
selected row need hold a reference. A name is an address you build for a
command; the row's identity remains its key.

Two live references may not hold the same nonempty name. The engine checks
the names mounted or renamed at the end of the turn, before resolving
focus, and reports a contract error naming the name and both construction
sites. A departing row and an entering row can share a name during a turn
as long as only one holds it when the turn ends.

A name that is no longer mounted is counted stale. It can leave in the
same turn that asks for it, so this is not a contract error. Focusing an
element that cannot take focus leaves focus where it was. Both spec runners
apply focus commands and let you assert the outcome with `expect-focused`
and `expect-no-focus`.

### Scrolling and focus in place

`FocusInPlace(name)` moves focus with the browser's scrolling prevented.
Pair it with an explicit scroll when revealing a validation problem:

{{ sample(file="effects.roc", region="scroll") }}

`Engine.scroll_into_view(name, props)` defaults `block` and `inline` to
`Nearest` and `behavior` to `Auto`. Alignments are `Start`, `Center`, `End`
and `Nearest`; behavior is `Auto`, `Instant` or `Smooth`. Its narrow return
tag fits both a request plan and a cleanup's command plan.

`ScrollTo(name, { top, left, behavior })` scrolls the named element. Each
edge is `Keep`, `Start`, `End` or `Px(U32)`. Left is distance from the
logical start edge, including RTL; the browser resolves `End` when
it performs the command. Both scroll commands run after the whole batch,
in order with focus and other node commands. A marked view-transition
batch starting a transition performs effects that name no node earlier,
before its DOM update. Both scroll commands use the same reference map and
stale-name count as focus, and await no result. Layout stays in the
browser. Specs assert the command performed with
[`expect-scroll`](@/docs/testing.md#dialogs-popovers-and-scrolling).

## Scrolling and layout

Layout arrives as reports that handlers write into ordinary state or cells.
`import pf.Layout` supplies three plain records:

| Attach function | Payload | Source |
|---|---|---|
| `Html.on_scroll(handler)` | `Layout.Scroll { top, left }` | The element's offsets when its scroll event is raised |
| `Html.on_size(handler)` | `Layout.Size { width, height }` | The element's content box, observed with ResizeObserver |
| `Html.on_seen(props, handler)` | `Layout.Seen { intersecting, ratio_permille }` | IntersectionObserver entry and exit, with a ratio from 0 to 1000 |

{{ sample(file="layout.roc", region="observations") }}

Offsets and dimensions are U32 rounded CSS pixels. Left is distance from
the container's start edge, including RTL. Negative offsets, including
column-reverse and overscroll, clamp to zero. Seen defaults to observing
on-screen entry and exit. `ahead: True` also admits an element one screen
before it enters view, using both root and scroll margins; on browsers
without scroll-margin support a nested sentinel reports later, when seen.

Each is a report source: the newest value per element and handler (scroll)
or element and kind (size/seen) waits for a frame. Size reports drain when
the observer's callback ends, before paint. Disposing a scope releases its
observations; a row releases the observations on its template elements
together. Observations take no awaited request slot and have no fixed
row-count cap.

A scrolling table view writes its window from these reports. Its spacer
height must come from row count, independent of which rows are drawn, and
its scroller must set `overflow-anchor: none`. Drawing another window must
not move the scrollbar. Likewise, an observed box must take its size from
its container rather than from what its size handler draws. Otherwise the
app can keep creating a report each frame; the platform cannot infer which
CSS should change. [Table windows](@/docs/tables-and-views.md#following-a-scrollbar)
show the fixed-height pattern. Sizes and visibility are observations;
there is no on-demand measurement request or variable-height row model.

### Media preferences

Declare each query in `ProgramProps.media` before boot reads it. There are
at most 32 distinct queries, each 1–256 UTF-8 bytes. `Engine.boot_media`
returns `Ok(matches)` or `Err(Undeclared)`, so the first figure can already
use the preferred colors. `MediaChanges(query)` then reports changes:

{{ sample(file="layout.roc", region="media") }}

An undeclared subscription is a contract error naming its query and site.
Subscriptions use the ordinary in-flight bound and can answer `Refused`.
A page's `environment.matchMedia` reader defaults to the browser's
`window.matchMedia`. Specs set this reader's facts with `initial-media` and
`set-media`; they do not change the page's own CSS media rules.
[Log Explorer](@/examples/log-explorer.md) fits its viewer to the reported
height and colors its Roc-built timeline from a declared color-scheme query.

## Cleanup

`Engine.on_cleanup(name, v, plan)` runs when its scope is disposed, in the
disposing turn, with the last value of `v`. Its plan returns a list of
`Engine.Command`: the requests that are emitted and forgotten, the last row
of the table under [Requests](#requests). A request that awaits a result
would outlive its owner, and `Command` has no such tag, so a cleanup that
asks for one does not compile.

{{ sample(file="effects.roc", region="cleanup") }}

A command built by `Engine.title`, `File.download` or a port command’s
`send` fits a cleanup plan. Use `Engine.command` to add it to a typed effect
plan. A function of your own that builds a command for a
cleanup returns `Engine.Command`, and a plan written as a named function
returns `List(Engine.Command)`.

Specs can count cleanup runs by name with `expect-cleanup`;
`Engine.cleanup(name)` is a cleanup that only counts.

## Third-party widgets

A JavaScript widget, such as a chart, is integrated as a standard custom
element. The app renders the element with an ordinary attribute holding the
widget's input — `Engine.element("plume-chart", [Engine.attr_s("data-figure",
json)], [])` — and a script on the page defines the element with
`customElements.define`, redrawing when the attribute changes and cleaning up
when it is removed. The engine and runtime see an ordinary element and an
ordinary attribute write, so nothing app-specific enters the platform. The
[Status Page](@/examples/status-page.md) example draws its charts this way with
[Plume](https://github.com/lukewilliamboswell/plume), each setting the layout's
`ui_revision: Preserve(name)` so a viewer's zoom survives the redraws. Each
change of the attribute is a whole redraw: build the figure from page state the
app keeps bounded, and from a `derive` that changes only when the figure should.

A widget answers the way a form control does, because an event reaches the
app only as text: the element sets its own `value` and dispatches a bubbling
`change` event, and the app hears it with an ordinary handler such as
`Html.on_change(st.set_value_by(answer, reducer))`, which also reads a value
of the page (the answer the chart was drawn from) when the event fires. The
shared `plume-chart` element does this for a click on a point when it has
`data-click="x"`: its value is the point's x as Plotly gives it, on a date
axis a time such as `2026-11-11 12:05` (or the date alone at midnight). A
spec stands in for the widget with `(change LOC "text")`, which sets the
element's value and fires `change` in both runners. The
[Log Explorer](@/examples/log-explorer.md) opens its viewer at the minute a
click on its timeline names this way.

## Bounds

- At most 32 subscriptions and 32 other awaited requests are in flight per app
  (set `max_inflight` in `program_boot` or `program_store` to change both). A
  request beyond the bound is not sent: its reaction receives `Refused` in a
  follow-up turn. A request that `on_post` sends waits for its turn instead. The
  first subscription refused is also named in the browser's console.
- At most 65,536 posted requests may wait. More is a resource limit, because
  only a loop that posts for each answer gets there.
- Follow-up turns (`Self` and refusals) may chain at most 64 deep per event:
  a follow-up whose reaction leads to another follow-up, and so on. A deeper
  chain is a feedback loop, such as retrying a refused request while the
  table is still full, and stops the app with a contract error. How many
  follow-ups one turn queues does not count: thousands of rows that each
  fetch at mount, nearly all of them refused, are fine.
- As a backstop against a loop that multiplies, where each follow-up leads
  to two or more, one event runs at most 64 follow-up turns per in-flight
  slot (at least 4096) beyond those its own turn queued. More is a resource
  limit. The follow-ups the event's own turn queued are never counted, so
  the bound is reached only by follow-ups that lead to follow-ups: a loop,
  or a reaction to a follow-up that itself mounts thousands of rows that
  fetch.
- An HTTP timeout is capped at 600 seconds.
- The runtime queues at most 4096 events while applying a batch. A drain
  also delivers at most 4096 turns before returning to idle. Beyond either
  bound the app stops with `resource_limit`; the second catches a focus
  loop that raises only one further event at a time. The native runner
  applies the same turn bound to each step.

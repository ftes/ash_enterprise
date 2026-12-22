# Zero jank: perceived latency on A2UI surfaces

The Zero Jank Manifesto (adapted from the generic "Phoenix LiveView Zero
Jank" ruleset — where it conflicts with convenience, the rules win):

- Every interaction must have **<100ms perceived latency**.
- The UI must **always acknowledge input immediately**, even under high RTT.
- The LiveView process is a **coordinator**, not a **worker**.

The generic ruleset was written for host-rendered HEEx. AshA2ui surfaces are
different: their components render **inside shadow DOM** (`@a2ui/lit`), where
`phx-click-loading` classes, `Phoenix.LiveView.JS` commands, and host CSS
cannot reach. Inside a surface, the translation of "optimistic UI" is
**client-side state on the A2UI data model** — never a wait for the server.

## Inside surfaces: instant feedback is client-side

Every interaction with a surface must acknowledge immediately through one of
these mechanisms, in this order of preference:

1. **Optimistic data-model writes** — write the reserved path locally, at
   0 RTT, and let the server's follow-up overwrite it. The shipped hook does
   this for every `ashAction` call that reports an outcome: the moment the
   call is sent it writes `/ui/feedback = {kind: "pending", functionCallId,
   ...}`, the server's feedback write and `agentFunctionResponse` settle it,
   and a watchdog turns a call unanswered after `actionTimeoutMs` into a
   "still working" notice (still pending, `code: "TIMEOUT"`, so busy
   buttons stay busy until the real outcome). The words come from the
   surface's `/ui/feedback_text`, in its language. "Working…" is therefore
   on screen before the request leaves the browser. The quiet actions
   (reads, searches, picker and panel steps) write no pending state.
2. **Typed feedback (`/ui/feedback`)** — the handler answers every action
   outcome with the full feedback map (`kind`, `message`, `code`, ...);
   components bound to it (the basic `status
   text`, the admin `statusBanner`) render the outcome the moment the
   follow-up lands. The handler writes it on every success, rejection and
   error path, and clears it when a task opens or closes or a context
   selection settles, so an outcome-bearing action never ends silently.
   The quiet actions (`query`, `option_search`, `context_search`,
   `option_select`, `nested_add`, `nested_remove`, `bulk_select`, `prompt`,
   `wizard_next`, `wizard_back`, `open_surface`) leave it untouched unless
   they fail.
3. **In-flight states on action buttons** — catalog components acknowledge
   clicks themselves: the admin `actionBar` shows `busy` (disabled + spinner)
   while its submit is in flight, and the admin `dataGrid` row-action buttons
   disable + spin from click until the next `/ui/feedback` write settles the
   round trip — any path write, including one that leaves the feedback as
   it was (View and Cancel write the already-clear feedback), but not a
   PubSub refresh, which leaves `/ui` alone (ADR 0053). No styling round
   trip, no `phx-*-loading` — the components own their shadow DOM. The
   AshA2ui catalogs' prompt Modal settles the same way: a successful
   Confirm closes it, a failed one keeps it open over the field errors and
   the feedback message.
3b. **Rows that arrive after the surface (`/ui/loading`)** — a host that
   fetches a table's or report's rows after the first batch leaves the table
   empty meanwhile, which reads as "no rows". Bracket the fetch with
   `AshA2ui.Loading.messages(ui, true)` and `messages(ui, false)`; a renderer
   draws its loading state while `/ui/loading` is `true` (a report's loading
   row is templated over `/ui/loading_visible`). The shipped hook sets both
   itself from a `query` or `report` click until the server answers. The
   flag is absent from the initial data model: read a missing value as `false`.
4. **The bootstrap skeleton** — between LiveView mount and the first
   component tree there is no server HTML to show, so the shipped hook
   renders an immediate skeleton (heading bar + row bars, themed entirely
   with `--a2ui-*` custom properties) inside each surface element at mount,
   and removes it when the first tree renders. No roundtrip is involved: the
   skeleton appears in the same tick the hook attaches.

Related guarantees shipped with the framework:

- **Panel reveal** — when a record-task panel opens (`start_create`,
  `view_record`, `start_edit`), the encoder emits the panel as the **first**
  root component (before tables), and the hook scrolls it into view and
  focuses its first field client-side the moment `/ui/panel/visible` flips —
  instant, no roundtrip. (The admin `recordPanel` additionally manages its
  own focus; the hook stays out of the way when focus already moved.)
- **Debounced PubSub refreshes** (150 ms, coalescing) — data changes fan out
  as incremental `updateDataModel` writes, not full re-renders.

**Reconnect behavior:** the skeleton is a property of the hook mount, not of
the connection. On a LiveView reconnect the hook remounts, the skeleton
reappears, and the fresh bootstrap removes it — a torn-down surface never
shows stale content dressed up as live data.

## What hosts must still do

The classic ruleset applies in full to everything a host renders *outside*
the surfaces — its own LiveViews, layouts, and chrome:

- `phx-*-loading` classes (or JS-command feedback) on every `phx-click` /
  `phx-submit` / `phx-change` control the host renders itself.
- `Phoenix.LiveView.JS` for toggles, modals, and show/hide instead of
  roundtrips.
- `stream/3` (never list assigns) for native lists, and `assign_async` /
  `start_async` for any IO in `mount` / `handle_params` / `handle_event`.
- Keep `actor_fn` / `tenant_fn` light — they run on mount; a slow actor
  lookup blocks the surface bootstrap (it runs inside the async bootstrap
  task, but the skeleton is showing while it does).

The shipped `AshA2ui.ActorPickerLive` follows these rules itself (async
actor read, streamed links, skeleton pills while loading) and is the
reference for host-rendered a2ui chrome.

## Known deviations from the generic ruleset (deliberate)

- **`cancel_record_task` is a roundtrip, not a `JS.hide`.** The panel state
  is a server-enforced state machine (`/ui/panel`), and an optimistic close
  would desync the UI whenever the server rejects or reshapes the
  transition. The transition itself is pure computation, so the round
  trip is RTT-bounded and the hook's pending write covers the wait.
- **The LiveView hands its work to tasks and keeps the order** (ADR 0058).
  Writes on one surface apply in send order on one serial lane; reads run
  beside them (four at a time) and are re-run when a write lands first; a
  superseded search's writes are dropped. Tasks touch plain values only —
  the socket never crosses — and delivery rides a `handle_async` hook, so
  a host's own override keeps working.
- **Optimism is an overlay keyed by the call** (ADR 0056). `optimistic`
  writes the overlay into the call's pending entry at dispatch; the answer
  replaces it; a failure restores the row and shows why beside it. Never
  inferred: an action that does not declare `optimistic` shows nothing
  until the answer lands.
- **A retained inspector keeps its pane** (ADR 0057). A `preset
  :retained_inspector` column holds its children mounted and its box
  reserved through `empty`, `loading` and `ready`, so opening a record
  never remounts it.
- **Lists inside surfaces are data-model paths, not LiveView streams.**
  Streams are a host-rendering tool; inside a surface the renderer owns the
  DOM and updates arrive as incremental `updateDataModel` writes — the same
  discipline (small, keyed, incremental) at a different layer.
- **No `Phoenix.LiveView.JS` inside surfaces** — the equivalent seams are
  data-model writes and catalog component behavior (see 1–4 above).

## Future work (not invented yet, on purpose)

- **A loading counterpart to `emptyState` in the catalog schema.** The
  experience layer can
  express "no records" but not "records loading" as a component; adding one
  means a vendored-schema + upstream-renderer change, so slow per-table
  reads (query actions) currently rely on the button in-flight states and
  the typed feedback write — not on a per-position skeleton.
- **Optimistic in-flight styling on the upstream basic-catalog Button** (the
  plain basic-catalog composition) — the basic catalog is
  upstream; AshA2ui surfaces on it rely on the hook's pending write and
  the typed status text binding.

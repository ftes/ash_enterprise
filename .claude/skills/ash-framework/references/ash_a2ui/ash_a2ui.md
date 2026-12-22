# Rules for working with AshA2ui

AshA2ui is an Ash extension that generates A2UI (Agent to UI) protocol
payloads (A2UI 1.0) from Ash resources. You declare a surface (table +
form + actions) in an `a2ui` DSL block; the extension emits the wire
messages, routes renderer messages (`callAgentFunction`, `action`) back into Ash actions, and
enforces authorization. Read the docs before assuming prior knowledge — the
DSL is small and these rules cover most decisions.

Sub-rules (addressable as `ash_a2ui:<name>`):

- `ash_a2ui:actions` — routing renderer messages through
  `AshA2ui.ActionHandler`, the `row_actions` and `bulk_actions`
  allowlists, and the reserved data-model paths.
- `ash_a2ui:liveview` — the `AshA2ui.LiveRenderer` transport and the JS
  hook wiring contract.
- `ash_a2ui:queries` — the `query` entity's server-enforced allowlists for
  search/sort/filter/pagination.
- `ash_a2ui:relationships` — `belongs_to` form selects (inference,
  `option_*` defaults, `/options/<field>`) and `source` table columns.
- `ash_a2ui:layout` — `layout` work surfaces (two or three columns of existing components side by side), `page_flow` (a page that scrolls, or one that fits its window), `pinned_acts` (the acts of a page that stay in view), `group` form sections (labeled N-column grids),
  `step` wizard pages on forms (Back/Next with server-side per-step
  validation, optional review step), `flow_progress` (a page's place in
  a flow of several pages), `row_layout` card-style table rows
  (title + badge header, metadata grid), `mark` (whether a value is a fact, a
  suggestion or not known, `AshA2ui.Mark`) or `evidence` (what decides that,
  `AshA2ui.Evidence`), `assurance` and `disagreement` (how far it was tested
  and how far its sources disagree, `AshA2ui.Gauge`), `meter` (a number
  against its limit, `AshA2ui.Meter`), `claims` (what each source says of a
  value they disagree about, `AshA2ui.Claims`), `display :board` boards (lanes
  over an attribute's values, optionally split into swimlanes), and
  `display :calendar` calendars (a month/week/day window over a queried
  table), `display :timeline` timelines (a table in time order, each row
  led by its moment) and `display :matrix` matrices (a server-built grid
  of one attribute by another).
- `ash_a2ui:contexts` — surface `context` entities (server-validated
  selections, dependent options, `context_filter`/`require_context`/
  `select_context`), `:detail` components, the `:receipt` component
  (where a value came from, `AshA2ui.Receipt.Source`), the `:log_tail`
  component (the newest lines of a log, `AshA2ui.LogTail.Source`), the
  `:tree` component (entries with entries below them, `AshA2ui.Tree.Source`),
  the `:diff` component (two sides line by line, `AshA2ui.Diff.Source`)
  and the `:graph` component (things and what connects them, `AshA2ui.Graph.Source`).
- `ash_a2ui:dynamic` — agent-composed surfaces (`AshA2ui.Dynamic`): the
  runtime JSON surface spec, the resource allowlist, the server-held
  surface contract, LLM tool integration, and the spec lifecycle
  (serialize/deserialize, diff, promote to a DSL module).
- `ash_a2ui:reports` — `:report` components (aggregate/report queries over, `:chart` components (a generic action's rows drawn as a line or a stacked bar, with an optional band)
  generic actions) and `export` blocks (CSV file export via the
  `downloadFile` renderer function).
- `ash_a2ui:diagrams` — `diagram` entities: a host source returning a
  mermaid diagram and markers, server-resolved marker links, lazy-loaded
  mermaid in the admin catalog, and PubSub-driven marker moves.
- `ash_a2ui:documents` — `document_pane` entities: a record's source
  document beside the surface's sections, its regions from the `:detail`
  fields' review citations, the switch kept in the address, and pdf.js
  loaded lazily by the host (`loadPdf`, `wasmUrl`); and `editable_document`
  entities: a template's values edited in place (filled, missing,
  reviewed, typed, empty), with unsaved rows and a total, parsed and submitted on the server;
  a value can be a record the reader may read (`record_choice`).
- `ash_a2ui:shell` — the command palette (ctrl+p), the surface launcher
  (ctrl+k) and `/open <surface> [id | n]`: `AshA2ui.Shell`'s key table and
  slash grammar, the `AshA2ui.Shell.Host` lists in ACP wire shapes, and
  mounting `AshA2ui.Shell.Component` in a layout.
- `ash_a2ui:localization` — translating the library's own strings and the
  app's display labels: the shipped gettext catalog
  (`mix ash_a2ui.gen.gettext`), the metadata catalog
  (`mix ash_a2ui.gettext.extract_metadata`), the two domains, the
  `gettext_backend:`/`gettext_fn:` translators and the explicit `locale:`,
  and what is and is not translated.
- `ash_a2ui:time-travel` — surfaces read as of an instant (`:as_of`,
  `?as_of=`, `AshA2ui.AsOf`) over Ash temporal resources, why a pinned
  surface is view-only, the `:tape` component (a timeline on the surface,
  `AshA2ui.Tape.Source`) and the `AshA2ui.TimeScrubber` control.
- `ash_a2ui:worlds` — the same surface over records that are not the live
  ones (`?world=`, `AshA2ui.World`): the host's `AshA2ui.World.Provider`,
  what a refused reference shows, what an action carries, the sources and
  `via` functions that must say they know worlds (`AshA2ui.World.Source`),
  and `world :live` for a live baseline.
- `ash_a2ui:zero-jank` — the Zero Jank Manifesto translated to A2UI
  surfaces: instant feedback is client-side (optimistic data-model writes,
  typed feedback, in-flight action buttons, the bootstrap skeleton), what
  the framework guarantees, and what hosts must still do for their own
  chrome.

## The A2UI 1.0 wire

- AshA2ui speaks A2UI 1.0 only; there is no version option. The full
  contract is the `a2ui-1-0` doc topic.
- Bootstrap is a **single inline `createSurface`** carrying `components` and
  `dataModel`. Later writes are `updateDataModel` messages, and every one
  carries `value` (a `null` value deletes the path).
- Bindings are `{"@path": ...}`, function calls `{"@call": ..., "args": ...}`.
  Headings are Markdown Text (`## Title`), not `variant` values.
- Server-handled controls send a **`callAgentFunction` calling `ashAction`**
  (`{name, sourceComponentId, context}`). The server writes the outcome to
  `/ui/feedback` and answers last with an `agentFunctionResponse` carrying
  the same `functionCallId`. A plain `action` message is refused
  (`UNKNOWN_FUNCTION`); nothing emits one.
- `/ui/feedback` is the one outcome path:
  `{kind, message, code, functionCallId, result, resultText}`. `kind` is
  `""`, `pending`, `success`, `warning` or `error`; `result`/`resultText`
  carry a generic action's map result.
- Exports reach the browser as a `callRendererFunction` calling
  `downloadFile`; the renderer answers with a `rendererFunctionResponse`.
- Every encoder message and every accepted renderer message validates
  against the vendored spec schemas in `priv/a2ui/v1_0/` (pinned to an
  upstream commit; see its NOTES.md).

## When to reach for AshA2ui (preferred ladder)

Work down this ladder and stop at the first rung that fits:

1. **The UI description must cross a wire** (agent canvas, chat surface,
   embedded panel, non-Phoenix client, multiple render targets) and the page
   is a projection of a resource (table/form/actions) → **use AshA2ui**.
2. You need a full internal admin over many resources in a Phoenix app →
   **use AshAdmin**, not AshA2ui. It's less work and renders in-process.
3. The page needs bespoke interactions, custom widgets, or pixel-level
   control → **write plain LiveView** (or use Backpex for Ecto-first admin
   panels). Don't fight the fixed component catalog. A *linear* multi-step
   form over one Ash action is not a reason to leave: declare form `step`s,
   and a form field over an `Ash.Type.File` argument takes files (admin
   catalog, through `AshA2ui.LiveRenderer`). Branching flows and steps that
   wait on background jobs are.
4. Only one Phoenix web client exists and nothing needs to consume a UI
   protocol → plain LiveView; the protocol indirection buys nothing yet.

## Authoring surfaces

- Three authoring modes; pick deliberately:
  - **On the resource** (`use Ash.Resource, extensions: [AshA2ui]` + `a2ui`
    block) — fine for resources that exist to be rendered.
  - **Standalone UI module** (`use AshA2ui.Standalone` + `for_resource` in
    the `a2ui` block) — prefer this for shared domain resources you don't
    want to couple to UI concerns, resources you can't edit, or multiple
    surfaces per resource. Standalone modules are accepted anywhere a
    resource is (`Info`, `ActionHandler`, `LiveRenderer`).
  - **Agent-composed at runtime** (`AshA2ui.Dynamic`) — only for surfaces an
    *agent* designs on the fly from a JSON spec against a host-configured
    resource allowlist. Humans should write the DSL and get compile-time
    diagnostics. Rules in `ash_a2ui:dynamic`.

```elixir
defmodule MyApp.UI.TicketUI do
  use AshA2ui.Standalone

  a2ui do
    for_resource MyApp.Support.Ticket

    component :table do
      fields [:subject, :status]
      read_action :read
      row_actions [:update]
    end

    component :form do
      fields [:subject, :status]
      create_action :create
      update_action :update
    end
  end
end
```

- Section options: `surface_id` (defaults to the underscored short name of
  the resource), `for_resource` (standalone modules only), `title` (the
  surface's h1 heading; defaults to the humanized resource name — set it
  when the module's name is not the reader's word for the page), and
  `record_label` (the singular noun the derived task labels use: "Create
  <label>", "Edit <label>", the empty-state text; defaults to the humanized
  resource short name), and `add_render_action?` (defaults to `true`;
  on-resource surfaces get a generic `render_a2ui` action returning the
  surface's messages — set it to `false` if you don't want that action on
  the resource; it is ignored in standalone modules).
- Component names are exactly `:table`, `:form`, `:detail`, and `:report`.
  Multiple `:table` components are allowed when each extra one carries a
  distinguishing name (`component :table, :new_items do ... end`); that
  turns the surface multi-table with a scoped data model
  (`/records/<name>`, `/query/<name>`) — see the multi-section-surfaces
  topic before designing one. At most one `:form` per surface. `:detail`
  components render a `context`'s selected record — see
  `ash_a2ui:contexts`. `:report` components render the computed rows of a
  generic action — see `ash_a2ui:reports`.
- When the *set of table sections* is data (one table per runtime bucket/
  category), declare one `:table` template with a `sections` block
  (`source`, `scope_by`, `label`) instead of hardcoding tables — it expands
  at render time into one scoped table per source record, under runtime
  names following the multi-table conventions. `refreshes` naming the
  template key fans out to the whole set (multi-section-surfaces topic).
- When the sections are the *values of an attribute* (a status, a stage),
  omit `source`: the lanes are `scope_by`'s `Ash.Type.Enum` values or
  `one_of` constraint, narrowed/ordered by `values`, headed per `labels`, with
  no read to enumerate them. Add `display :board` (plus a `row_layout`) to
  render them as side-by-side lanes (equal-weight lanes that scroll inside
  the board in the merged catalog). Cards move only through transition row
  actions gated by `visible_when` that refresh the template key — no
  drag-and-drop; `select_context` on a board puts a select control on every
  card; `swimlanes_by` splits a board into tone-coloured rows by a second
  enumerated attribute (rules in `ash_a2ui:layout`).
- Per-cell editing (spreadsheet-style columns) is an `editable` block on
  the table (`fields` allowlist + `update_action`), not a form: cells
  commit through the `"edit_cell"` action, validation errors mirror into
  the failing row's `_error_<field>` key, and the outcome is the surface's
  `/ui/feedback` like any other write. The editable
  `fields` list is a client-reachable allowlist — keep it minimal.
- Selection-driven screens (pick a record → scope everything else) use
  `context` entities: server-validated pickers, dependent option lists
  (`depends_on`), context-scoped tables (`context_filter` /
  `require_context`), and master/detail (`select_context` + `:detail`).
  Rules in `ash_a2ui:contexts`.
- Table fields may name public **calculations and aggregates** — they load
  (`Ash.Query.load`) and serialize like attributes. They are display-only:
  form fields reject them at compile time (not writable), and only
  aggregates/expression calculations may appear in a query's `sortable`.
- On multi-section surfaces, scope success refreshes with `action` entities
  (`action :approve do refreshes [:new_items] end`) so a row action rewrites
  only its own section; the default refreshes every table.
- **Always declare `row_actions` explicitly and minimally.** It is the
  server-side allowlist for the `invoke` action — anything listed becomes
  invokable by any client that can reach the surface; anything not listed is
  rejected before Ash is called. Never add an action "because it exists".
  Update actions in `row_actions` run **argument-less** on the record
  (touch-style state transitions) — actions needing values belong in the
  form or a generic action with `:record_id` (`ash_a2ui:actions`).
- **Bulk actions are a second allowlist.** `bulk_actions [:approve]` on a
  `:table` adds a row CheckBox (row key `_selected`) and a toolbar; the
  `"bulk_invoke"` action re-reads the selected ids through the table's
  read under its active query preset and scope as the actor, then runs the
  action once per record through the same dispatch as `invoke`
  (`visible_when`, `via`, `refreshes` apply per record; no shared
  transaction). Update, destroy or generic actions only (a generic one
  must declare `argument :record_id`); no `prompt_fields`; not on related
  tables (compile-time verified). One page per run. Keep the list as small as `row_actions` —
  see the bulk-actions topic and `ash_a2ui:actions`.
- A row action whose click must run through a **host-provided function**
  instead of the mapped Ash action (e.g. an engine facade that completes an
  external task and invokes the action itself) declares `via` on its
  `action` entity:

  ```elixir
  action :check_in do
    via {MyApp.Tasks, :check_in, ["board"]}
  end
  ```

  At click time the handler calls
  `apply(module, function, [context | extra_args])` where `context` carries
  `record` (loaded as the surface loads it), `actor`, `tenant`, `action`
  (the row-action name), `surface_id`, and `selected` (the surface's context
  selections). The MFA returns the direct path's shapes — `:ok`,
  `{:ok, term}`, or `{:error, Ash.Error.t()}` — and the result renders
  through the standard channels unchanged (refreshes honoring `refreshes`,
  `/ui/feedback`, `/errors/<field>` mapping; refuse with a string or an
  Invalid-class error — a raw exception reads only "The action failed.").
  The client is unaware `via`
  exists. `via` applies to row and bulk actions only (a bulk run calls the
  MFA once per record) and is mutually exclusive with `prompt_fields`
  (compile-time verified); the named Ash action must still
  exist — it remains the allowlist entry and the button's label.
- Omit `fields` only when the inferred set (public attributes for tables,
  action `accept`s for forms) is genuinely what you want shown. Otherwise
  list fields explicitly.
- Use `field` blocks for presentation (`label`, `widget`, `order`, `hidden`,
  `format`) instead of renaming attributes or adding calculated duplicates.
- Name an action argument with an `argument` block (`label`, `help`,
  `placeholder`), and the keys of a list-of-maps argument's items with
  `column` inside it. A `field` names a resource field; a name is declared
  by one or the other, never both.
- A predicate (`:complete?`) is a name like any other. In a component's id it is
  written `complete_x3F_`; in a data path it stays `complete?`. Find a component
  through `AshA2ui.Manifest` or its data path, not by an id put together by hand.
- `belongs_to` form fields (name matching the relationship's
  `source_attribute`) render as selects automatically; `source` field paths
  render table columns through loaded relationships — see
  `ash_a2ui:relationships` before adding calculations or extra attributes
  for either.
- Give tables that need search/sort/filter/pagination a `query` entity and
  keep its allowlists (`search_fields`, `sortable`, `filters`) minimal —
  every entry is client-reachable (`ash_a2ui:queries`).
- Trust the type→widget mapping first (`AshA2ui.TypeMapper`); override with
  `widget` only when the default is wrong for the specific field.
- **Verifier errors are your friend.** Referenced fields and actions are
  checked at compile time; if compilation fails, fix the declaration — do
  not work around it with runtime indirection. A verifier failure means the
  surface would have emitted a broken wire contract.

## The experience layer and the catalog

- Every surface composes through the experience layer
  (`AshA2ui.Experience`); there is no version to pin. Surfaces get an h1
  title, a record **task panel** (browse / create / view / edit) driven by
  the `start_create` / `view_record` / `start_edit` / `cancel_record_task`
  client actions, **View** / **Edit** row controls (View only on surfaces
  with a form, Edit only with a declared `update_action`, neither on a
  related table), a **Create <Resource>** button (only with a create action,
  never under a related table), to-one reference links as borderless
  link Buttons in the basic catalog when built with `link_buttons: true`
  (anchors in the admin catalog),
  pagination that hides on a single page,
  data-driven empty states, and typed feedback at `/ui/feedback`
  (`kind` + `message`) for every action outcome.
- The panel is a state machine, not a form with toggles: view is
  **read-only** (`view_record` renders `/ui/panel/record`, never `/form`),
  and edit is the explicit `start_edit` transition onto the form buffer —
  rejected without a declared `update_action`. The feedback line sits right
  under the panel, above the tables.
- `config :ash_a2ui, :experience_version, ...` no longer exists; drop it
  from host config (it is ignored). The `select_row` action and the
  `/ui/status` path are gone: bind outcomes to `/ui/feedback`.
- `config :ash_a2ui, :catalog, :admin_v1` selects the semantic admin
  catalog (the default is `:basic`). A surface the admin composition cannot
  carry (sections, inline editing, bulk actions, nested forms, wizard
  steps, boards) falls back to the basic composition for that subtree. A
  table's `export` keeps its `dataGrid`; the basic export controls (Export
  CSV Button, column CheckBoxes) follow the grid. The admin catalog builds static props with the host's `zod`
  and binding props with `@a2ui/web_core`'s exported schemas; the host must
  resolve the same zod major as `@a2ui/web_core` (a mismatch throws at
  catalog creation). Hosts pin matching `@a2ui/lit` /
  `@a2ui/web_core` versions (both catalogs are verified against the zod 4 build of a2ui main 6f588cb, `lukegalea/a2ui`
  commit 6823f1c). A host whose CSP has no `'unsafe-eval'` calls `z.config({jitless: true})` (from `zod`) in a module
  that loads before any `@a2ui/*` import; zod 4 otherwise tests `new Function` once, which the browser reports as a CSP
  violation.
  The Lit renderer registration ships in `priv/js/ash_admin_catalog.js`
  (`createAshAdminCatalog(deps)`, built with `basicCatalog.derive`).
- A transport whose client sends A2UI client capabilities negotiates the
  catalog per client: `AshA2ui.Experience.catalog_for(capabilities)` gives
  `{:ok, catalog}` to pass as `catalog:` to `build_surface/2` and to
  `ActionHandler.handle/3` for that surface, or
  `{:error, :no_common_catalog}` when the client lacks the basic or the
  ash_a2ui catalog (capabilities are `%{"1.0" => %{"supportedCatalogIds" =>
  [...]}}`); then send no surface (text or a link instead), never the
  basic one regardless. `nil` capabilities mean the configured catalog.

## Actors (hosts without authentication)

- Every surface call takes an `actor:` — reads and writes run under it with
  `authorize?: true`. For hosts without a real authentication layer,
  `AshA2ui.Actor` provides session-backed actor selection:
  `config :ash_a2ui, :actor, [resource: MyApp.User, filter: [active: true]]`
  (the resource's records are the choosable actors; `:label` names the
  display attribute when it isn't one of the usual candidates).
- Wire the switcher with `plug AshA2ui.ActorPlug` in the browser pipeline
  (it serves `GET /a2ui/actor?id=<uuid>`, validates the id, stores it in
  the session, and redirects back), render `AshA2ui.ActorPickerLive` (or
  your own links to `/a2ui/actor`) wherever actors pick themselves, and
  read the chosen actor with `AshA2ui.Actor.on_mount/4` (assigns
  `:a2ui_actor`) — e.g. `actor_fn: & &1.assigns.a2ui_actor` on
  `AshA2ui.LiveRenderer`. A stale session id degrades to "no actor", never
  an error.
- **Mount the picker in the SAME live_session as the surfaces** (the
  `on_mount AshA2ui.Actor` session already carries everything it needs —
  the picker reads only the session and renders switch links): navigating
  to it in-app renders without a document reload. A standalone
  live_session just for the picker also works and stays supported for
  hosts with different layout needs — the trade-off is that reaching it
  from a surface page is a full document reload. The actor SWITCH itself
  is always a redirect by design (`ActorPlug` writes the session over
  HTTP), so no client-side navigation trick removes that round trip.
- The picker's actor reads are infrastructural and run unauthorized by
  design; everything the actor then does through surfaces is authorized
  normally. Transport-level authentication still gates who can reach the
  picker at all. `on_mount/4` resolves the session id with a single
  primary-key read (the configured `:filter` and `:read_action` apply — a
  filtered-out actor cannot be loaded back); only the picker itself reads
  the whole roster (`AshA2ui.Actor.list/0`).

## Building and serving payloads

- **Never hand-write A2UI JSON.** Always produce messages via
  `AshA2ui.Info.build_surface/2` (full bootstrap: the ordered
  `createSurface` → `updateComponents` → `updateDataModel` list) or
  `AshA2ui.Info.build_data_model/2` (data-only refresh: a single
  `updateDataModel` message). Hand-rolled maps bypass schema validation and
  the versioned encoder.
- Always pass `actor:` (and `tenant:` where relevant). Reads run with
  `authorize?: true`; a nil actor is evaluated by policies as nil, not
  skipped.
- Remember: on a resource with **no policies**, `authorize?: true` is a
  no-op. Transport-level authentication is your only gate there — say so in
  code review rather than assuming enforcement.
- Prefer `AshA2ui.LiveRenderer` for Phoenix hosts (it also gives PubSub live
  refresh) — see `ash_a2ui:liveview`. Use plain JSON endpoints when the
  consumer isn't a LiveView page. Both are supported; don't invent a third
  transport before checking the roadmap.
- Styling is a CSS-variables seam: import `priv/js/ash_a2ui_theme.css` and
  override the `--a2ui-*` custom properties with the app's design tokens.
  The components render in shadow DOM — Tailwind classes and stylesheets
  cannot reach inside (`ash_a2ui:liveview`).

## Handling client actions

- **Don't bypass `AshA2ui.ActionHandler`.** Every inbound renderer message
  goes through `AshA2ui.ActionHandler.handle/3` — it validates the message,
  enforces the DSL allowlist, invokes the Ash action with the actor, and
  maps validation errors onto the reserved data-model paths. Calling Ash
  actions directly from transport code skips the allowlist and the error
  mapping. Full contract in `ash_a2ui:actions`.
- **An action the server runs itself** (a URL's table query replayed, a
  report run on arrival) goes through the same handler: build the call with
  `AshA2ui.ActionHandler.ash_action_call(ui, name, context)`, hand it to
  `handle/3`, and drop the `agentFunctionResponse`
  (`AshA2ui.ActionHandler.agent_function_response?/1`) when no renderer
  call is waiting on it. See `ash_a2ui:actions`.
- Action names are exactly `"submit_form"`, `"invoke"`,
  `"prompt"`, `"query"`, `"option_search"`, `"option_select"`,
  `"nested_add"`, `"nested_remove"` (those four only on surfaces with
  searchable selects / nested forms — see `ash_a2ui:relationships`),
  `"context_search"`, `"context_select"`, `"context_clear"` (only on
  surfaces with `context` entities — see `ash_a2ui:contexts`), the
  task-panel actions `"start_create"`, `"view_record"`, `"start_edit"`,
  `"cancel_record_task"`, plus the feature names `"edit_cell"` (`editable` tables), `"report"` and
  `"export"` (`ash_a2ui:reports`), `"bulk_invoke"` / `"bulk_select"`
  (tables with `bulk_actions`), `"wizard_next"`, `"wizard_back"` (only
  on forms declaring `step`s — see `ash_a2ui:layout`), and
  `"document_check"` / `"document_submit"` (`editable_document`, and
  `"option_search"` with `"document"` for its record choices, see
  `ash_a2ui:documents`), `"open_surface"` (the basic catalog's opt-in reference-link Buttons: the
  field/surface pair is validated against the surface's to-one link
  fields, the record id is not; no follow-up messages, the transport
  navigates — see `ash_a2ui:relationships`).
  Don't invent new `action.name` values; add a proper Ash action and expose
  it via `row_actions` instead.
- Row actions that need user input declare `prompt_fields` on their
  `action` entity (Modal prompt — an admin dialog under `:admin_v1`;
  `invoke` then carries a `"values"` map filtered + cast to those fields).
  A `header_action` or `act` that `run`s that action asks for the same
  fields, from the chosen record (admin catalog 3.91).
  Prompt inputs get the widgets form fields get (relationship and enum
  pickers, searchable selects with `option_search`). A relationship prompt
  lists every option the actor reads; to offer only the row's options
  (a task's candidates), scope it with a `prompt_options` entity — a
  destination read action run as the actor with the row's primary key,
  never a client filter. Per-row availability
  is `visible_when` on the entity — rendered best-effort, but **enforced by
  the handler on every invoke**. Button text comes from the entity's
  `label` (default: the humanized action name) — don't add a wrapper
  action just to rename a button. Details in `ash_a2ui:actions`.
- **Search/sort/filter/pagination go through a declared `query` entity**
  (see `ash_a2ui:queries`): a named allowlist the server enforces. Never
  accept client sort/filter params not declared in a query, and never feed
  client query input into `Ash.Query` yourself.
- Surface feedback through the reserved data-model paths — `/records`,
  `/form` (nested-form arguments: arrays of row maps), `/errors/<field>`
  for validation errors (nested rows:
  `/errors/<argument>/<index>/<field>`), `/options/<name>` for
  relationship select and picker options, `/select/<name>` for
  searchable-select/picker state, `/ui/feedback` for every action outcome
  (`kind`, `message`, `code`, `functionCallId`, and `result` +
  `resultText` for map-returning generic actions, cleared on every
  subsequent action), `/ui/intent` + `/ui/panel/*` for the task panel,
  `/query` for query state (multi-table surfaces scope records and query
  state per table: `/records/<component_name>`, `/query/<component_name>`),
  `/prompt/values/<action>` for prompt Modal state (plus
  `/prompt/options/<action>/<field>` and `/prompt/record/<action>` for a
  `prompt_options`-scoped field),
  `/context/<name>` + `/detail/<context>` for surface-context selections
  and their detail records, `/bulk/<table>/result` for the last bulk run's
  outcome (rows of bulk tables carry the `_selected` key)
  — never through ad-hoc paths or custom message types. Renderers depend on
  these paths.

## Avoid list

- ❌ Hand-writing or string-templating A2UI message JSON.
- ❌ Calling Ash actions directly from transport code in response to renderer
  messages (bypasses the allowlist — use `ActionHandler`).
- ❌ Wide-open `row_actions` or `bulk_actions` (e.g. mirroring every action
  on the resource).
- ❌ Running a bulk write yourself from carried row ids — `bulk_invoke`
  re-reads them through the table's authorized, scoped read first.
- ❌ Treating `authorize?: true` as access control on a policy-less
  resource.
- ❌ Suppressing or working around compile-time verifier errors.
- ❌ Expecting actor-dependent field visibility — v0 has none (documented
  limitation); use separate standalone surfaces per audience instead.
- ❌ Relying on Table components — the basic catalog has none; tables
  are `List` + `Row`/`Column` composition and AshA2ui handles that for you.
- ❌ Depending on undocumented message batching/ordering details of the
  encoder; only the documented paths and message sequence are contract.

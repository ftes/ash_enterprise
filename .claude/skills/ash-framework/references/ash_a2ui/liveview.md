# LiveView transport (AshA2ui.LiveRenderer)

`AshA2ui.LiveRenderer` is the batteries-included Phoenix transport. It is
only compiled when `phoenix_live_view` is present — the protocol core
(DSL -> encoder -> `ActionHandler`) works without Phoenix.

## Defining the LiveView

```elixir
defmodule MyAppWeb.TicketA2uiLive do
  use AshA2ui.LiveRenderer,
    ui: MyApp.UI.TicketUI,
    actor_fn: & &1.assigns.current_user
end
```

That is the entire LiveView. `use` options:

- `:ui` (required unless `:surface_fn` is given) — the resource or
  `AshA2ui.Standalone` UI module whose `a2ui` section defines the surface.
  See "A page with no DSL" below for the static alternative.
- `:actor_fn` (optional) — 1-arity `socket -> actor`, evaluated on mount;
  the actor is passed to every surface, data-model, and action call.
  Without it every Ash call runs with a nil actor.
- `:tenant_fn` (optional) — 1-arity `socket -> tenant`, same semantics.
- `:surfaces` (optional) — more surfaces on the same page, built, pushed,
  answered and refreshed with the main one:
  `surfaces: [order_summary: [ui: MyApp.UI.OrderSummaryUI, context: &summary_context/2]]`
  (see "JS hook wiring" below for the containers).
- `:read_errors` (optional, default `:raise`) — `:show` lets one table whose
  read fails say so while the rest of the page stays. A refusal and an
  invalid request still fail the page. A transport of your own passes it to
  `build_surface/2`, `build_data_model/2` and `handle/3` alike, and must not
  read `/records == []` as "there are none" without `/_read_failed`
  (`AshA2ui.ReadErrors`).
- `:pubsub` (optional) — enables live refresh:
  `pubsub: [module: MyApp.PubSub, topics: ["tickets:created", ...]]`.
  Topics are explicit configuration — list the topics your resource's
  `Ash.Notifier.PubSub` notifier publishes; the extension does not
  introspect them. `cell_topics: [board: ["tasks", :status, :severity]]`
  subscribes to one topic per cell of a board (each atom is the cell's value,
  joined with `":"`) and re-reads only the cell a message names. Publish with
  `previous_values?: true`, so the cell a record left hears of it too. Other
  tables showing the same records need a topic in `topics`. The topic of a
  `:log_tail` is its source's, and is subscribed to without an entry here.

## A page with no DSL

A text-and-image page (a guide, a help article) has no resource to bind.
Give the LiveView a `:surface_fn` and no `:ui`; `:ui` may also be any value
that is not a Spark module (it is passed to the callbacks as given):

```elixir
use AshA2ui.LiveRenderer,
  surface_fn: fn _ui, opts -> MyApp.Guide.messages(opts[:locale]) end
```

`:surface_fn` is `(ui, opts -> [A2UI 1.0 message])` and `opts` carries the
actor, tenant and locale as for any surface. Such a page has no document
panes and answers no actions. Build its messages with the basic catalog's
`Text` and `Image`, and assert on the rendered content in a browser test,
never on the surface element being present: a message the browser cannot
apply (a wrong `version`, say) shows a `role="alert"` element with
`data-a2ui-error` in the hook container and is sent to the server, where
`AshA2ui.ActionHandler` logs it as an `A2UI renderer error`.

## Test seams in the page

- `data-a2ui-pending="true"` is on the hook container while any `ashAction`
  call is unanswered, and is removed when the last one is answered, failed or
  timed out. Wait for `:not([data-a2ui-pending])` before a screenshot or an
  assertion; do not read the surface's data model.
- `data-a2ui-column="<field>"` is on each cell of the admin grid's table
  rows and card fields: the field of `AshA2ui.Manifest`'s `columns` that the
  cell shows.
- A table in `AshA2ui.Manifest.for_surface/2` has a `row_frame`: the
  `selector` of the element that frames a row and whether only the visible
  one counts (`visible_only: true`: the admin grid draws a table row and a
  narrow-layout card for each row, and one is hidden).
- Find form inputs, wizard steps, a table's search box and primary action,
  the page header and sections by the manifest's `selector`s, not by text:
  `data-a2ui-field="<bound path>"` on inputs, `data-a2ui-step` on steps and
  their `<step>.next` / `<step>.back` buttons, `data-a2ui-action` on the
  create, Edit, View and submit controls, `data-a2ui-primary-action`,
  `data-a2ui-page-header` and `data-a2ui-section`. `locators` lists the
  attributes the catalog draws and whether they sit in a shadow root.
- Typing in a table's search box applies nothing. Click its `search.apply_selector`
  (the query's Apply button, `data-a2ui-apply="<query path>"`), or, when it is
  `nil` (an `apply_on_change` query), wait for the search to apply itself, then
  for the read it runs to answer.
- A component you draw in place of the catalog's (your own grid, page or
  input) carries the same attributes, or those selectors find nothing.

### Reading manifest format 3 (from format 2)

`AshA2ui.Manifest.version/0` is 3. Nothing format 2 had changed or went
away, so a format 2 reader changes only this:

- accept `version: 3` where it checked for 2;
- ignore, or read, the new keys: `forms`, `page_header`, `sections` and
  `locators` at the top, `search` and `primary_action` on each table, and
  `selector` on each prompt field. `page_header` is `nil` and `sections`
  `[]` on the basic catalog and on surfaces without them.

All injected callbacks (`mount/3`, `render/1`, `handle_event/3`,
`handle_info/2`) are `defoverridable`. If your LiveView receives unrelated
messages while `:pubsub` is configured, override `handle_info/2` —
otherwise any message is treated as a data-change signal and coalesced into
a debounced (150 ms) `AshA2ui.Info.build_data_model/2` refresh.

A refresh leaves alone what a person holds: an open form and what is typed in
it, its errors and choices, the dialog of a row action, a search not yet
applied (`AshA2ui.Refresh`, ADR 0053). It sends one `updateDataModel` per
path, never one at `/`. The record that is open is read again: when it is
gone the form closes and says why, and when it changed the fields the person
did not touch take the new values. A host that pushes refreshes from a
transport of its own does the same with `AshA2ui.Refresh.messages/4`; a
whole data model pushed at `/` starts the surface again, every form closed.

## Wire events (contract with the JS hook)

- Server -> client: messages are pushed as the `"a2ui:messages"` event with
  payload `%{messages: [...]}`.
- Client -> server: the hook pushes every renderer-to-agent message
  (`action`, `callAgentFunction`, `rendererFunctionResponse`, `error`)
  verbatim as the `"a2ui:message"` event. The LiveView routes it through
  `AshA2ui.ActionHandler.handle/3` and pushes the follow-up messages for
  both ok and error results; an `ashAction` call's follow-ups end with its
  `agentFunctionResponse`.
- A `rendererFunctionResponse` is matched to the `callRendererFunction` the
  LiveView pushed (by `functionCallId`, once) and handed to the
  `:on_function_response` option (`(response, function_name, socket) ->
  socket`); a duplicate, late or unknown id is dropped with a warning.

- Client -> server: `"a2ui:open_surface"` with `%{"surface", "recordId",
  "query"}` when a reference link is activated. The default handling
  `push_navigate`s to the `:open_surface_url` option (or `config :ash_a2ui,
  :open_surface_url`, `{surface}`/`{recordId}` placeholders); pass
  `open_surface: &MyLive.open/2` (`(args, socket) -> {:noreply, socket}`)
  to stack surfaces or anything else. The target is always built
  server-side — never trust a client href.
- Basic-catalog reference links arrive as an `ashAction` call named
  `"open_surface"` (context `%{"field", "surface", "recordId"}`). The
  handler validates the field/surface pair (not the record id) and
  returns no messages; on `{:ok, _}` the LiveRenderer navigates through
  the same `:open_surface` / `:open_surface_url` path. The LiveRenderer
  builds with `link_buttons: true` only when it has one of those two, so
  a LiveView that cannot navigate shows plain link text.

- Live links send nothing: a link the surface declared live (a `crumb`'s
  `live`, catalog 3.7) carries `data-a2ui-live="navigate"|"patch"`, and
  the hook follows a plain click on it with `this.js().navigate/patch`
  from inside any shadow root (`data-phx-link` cannot reach there).

Don't rename these events or bypass the handler in a custom
`handle_event/3`.

## Deep links

- The connected mount reads `?ctx[<context>]=<id>` (validated through
  authorized reads, labels derived server-side) and `?q[...]` (the
  `/query` state, allowlist-validated) into the bootstrap.
- `?report[<report>][<param>]=<value>` fills in a `:report` component's
  declared params once the surface is built and runs the report, as a Run
  click with those values: same allowlist, same cast, as the actor.
  Unknown reports and params are dropped; a blank value is no value. Link
  to a report's answer this way instead of reading the URL in a host
  `handle_params/3`. A report's action is a read: it runs whenever the URL
  names it.
- `deep_link: true` injects `handle_params/3` (router-mounted LiveViews
  only): context changes `push_patch` the `ctx` params (other params
  kept) and back/forward re-applies them. Hosts that wrap
  `AshA2ui.LiveRenderer.mount/4` themselves must pass the real `params`.
- `query_in_url: true` (router-mounted LiveViews only) keeps the `q`
  params in step with the `/query` state: after a query changes the
  preset, filters, ranges, search, sort or page, it `push_patch`es them,
  replacing the history entry (other params kept, blanks and derived keys
  left out). Going back to the page then mounts it as it was left.

## JS hook wiring (host bundle responsibilities)

The shipped hook (`priv/js/ash_a2ui_hook.js`) has **no npm dependencies of
its own** — the host app bundle must supply the `@a2ui` renderer classes
before the LiveSocket mounts the hook:

```javascript
import "@a2ui/lit";  // registers <a2ui-surface>
import {Catalog, MessageProcessor} from "@a2ui/web_core";
import {basicCatalog} from "@a2ui/web_core/catalogs/basic/v1";
import {AshA2ui, configureAshA2ui} from "ash_a2ui/priv/js/ash_a2ui_hook.js";

configureAshA2ui({MessageProcessor, Catalog, catalogs: [basicCatalog]});
const liveSocket = new LiveSocket("/live", Socket, {hooks: {AshA2ui}});
```

The hook registers the ash_a2ui catalog (`ashAction`, `downloadFile`)
beside the host's catalogs itself. Optional `configureAshA2ui` keys:
`markdown`, `openSurface`, `pendingMessage`, `slowMessage` (defaults for a
surface without `/ui/feedback_text`) and `actionTimeoutMs`. A host
that needs more renderer functions declares them in a catalog of its own.

Forgetting `configureAshA2ui({MessageProcessor, Catalog, catalogs})` is the most
common wiring mistake — the hook throws on mount with an explanatory error.
(`globalThis.__ASH_A2UI_DEPS__` is an equivalent fallback for separately
bundled hooks.)

`priv/js/hooks.js` lists every shipped LiveView hook under its registered
name as `{events, load}`: `events` is every event the hook passes to
`handleEvent`, `load` fetches the hook's code and resolves to the hook
object. No top-level imports; `AshA2ui` and `AshA2uiShell` are not listed
(hosts import them directly, after `configureAshA2ui`). An eager host
resolves all of them at startup:
`Object.fromEntries(await Promise.all(Object.entries(hooks).map(async ([n, h]) => [n, await h.load()])))`.
A lazy host subscribes to `hook.events` before calling `hook.load()`, so no
`push_event` is dropped while the code loads. Direct imports keep working.

For production-quality surfaces, prefer the full wiring (see the Theming
topic and the docs in the shipped JS files):

- pass `markdown: {ContextProvider, context: Context.markdown, render:
  renderMarkdown}` (from `@lit/context`,
  `@a2ui/web_core/catalogs/basic/v1` and `@a2ui/markdown-it`) to `configureAshA2ui` — otherwise Text headings
  render as literal `## ...` markdown;
- pass the merged catalog from `priv/js/ash_a2ui_catalog.js`
  (`createAshA2uiCatalog(deps)`) instead of `basicCatalog`, so
  single-choice ChoicePickers render as native `<select>`s (never pass
  both — they share the same catalog id and the first match wins);
- import `priv/js/ash_a2ui_theme.css` into the app CSS and override the
  `--a2ui-*` variables with the app's design tokens (the components render
  in shadow DOM — CSS variables are the only styling seam; Tailwind
  classes cannot reach them).

The rendered container is
`<div id="ash-a2ui-surface" phx-hook="AshA2ui" phx-update="ignore">` —
`phx-update="ignore"` is required; the renderer owns that DOM.

A hook container renders one surface. To show a second surface on the same
page, render a second container with its own `id` and `surface` (the
surface's `surface_id`). The hook then takes only that surface's messages,
and the first container keeps the rest:

```heex
<AshA2ui.LiveRenderer.surface_container id="order-summary" surface="order_summary" />
<AshA2ui.LiveRenderer.surface_container />
```

How the hook routes each `"a2ui:messages"` push (LiveView delivers every
push to every hook on the page, nested LiveViews too):

- a message addressed to a surface (`createSurface`, `updateComponents`,
  `updateDataModel`, `deleteSurface`, and a `callRendererFunction` that
  names a `surfaceId`) goes to the container whose `surface` matches, else
  to the unscoped containers;
- an `agentFunctionResponse` goes to the container that sent the
  `callAgentFunction` with its `functionCallId`;
- a message that names no surface (a `callRendererFunction` without a
  `surfaceId`) goes to the primary container: the one with `primary`, else
  the unscoped one, else the first mounted. Mark one `primary` when every
  container is scoped.

With no `surface` and no `primary` on the page, every container takes every
message, as before.

The LiveRenderer builds, pushes, answers and refreshes the other surfaces
too: list them under `:surfaces`. An order page with a small summary
surface above it (`OrderSummaryUI` declares `surface_id "order_summary"`,
`OrderUI` declares `surface_id "order"`):

```elixir
defmodule MyAppWeb.OrderLive do
  use AshA2ui.LiveRenderer,
    ui: MyApp.UI.OrderUI,
    actor_fn: & &1.assigns.current_user,
    surfaces: [
      order_summary: [ui: MyApp.UI.OrderSummaryUI, context: &__MODULE__.summary_context/2]
    ]

  # The summary's context selection, validated like a deep link's ids.
  def summary_context(params, _socket), do: %{"order" => params["id"]}

  def render(assigns) do
    ~H"""
    <AshA2ui.LiveRenderer.surface_container id="order-summary" surface="order_summary" />
    <AshA2ui.LiveRenderer.surface_container id="order" surface="order" primary />
    """
  end
end
```

That is all the host writes: the option, the context function and the
containers. For each surface under `:surfaces`:

- the connected mount builds it in its own async task, as the same actor,
  tenant, `as_of` and locale/translator as the main surface, with
  `header: false`, and pushes it as `"a2ui:messages"`;
- `context` (optional) is `(params, socket) -> %{"<context>" => id}` (or
  `nil`). The ids go through `AshA2ui.Info.context_state_for/3`, the same
  authorized reads as a deep link; without it the surface is built with no
  selection. When `handle_params` runs again (live navigation,
  back/forward) and the selection changed, the surface is rebuilt;
- each `"a2ui:message"` call is routed by
  `message["callAgentFunction"]["surfaceId"]`: that surface's UI answers
  through `AshA2ui.ActionHandler.handle/3` with the same options (the
  data-model writes, then the call's `agentFunctionResponse`), and its
  query and context state are kept apart from the main surface's (and never
  written to the URL). Anything else goes to the main UI as before;
- a PubSub refresh rebuilds every surface's data model, each with its own
  state and what a person holds on it, in one push.

Don't write a `handle_event("a2ui:message", ...)` of your own to route a
second surface: list it under `:surfaces`. A host that overrides
`handle_async/3` must delegate the `{:ash_a2ui_surface, name}` keys, as it
does `:ash_a2ui_surface`. A host that wraps `mount/4` passes the real
params, since the context functions read them.

Two surfaces in two LiveViews also work: the hook pushes a container's
`"a2ui:message"` events to the LiveView that owns that container, so each
LiveRenderer answers its own.

## Inputs the host supplies

- `inputs_fn: &inputs/1` (`socket -> %{action => %{input => value}}`, atom
  keys) hands a form's action (and an editable document's) inputs the
  person cannot edit: `%{attach_copy: %{user_agent: socket.assigns.ua}}`.
  Called on every action call, merged on the server over the client's
  values (a client sending the same key never wins), never sent to the
  browser (ADR 0021). Keep what it reads in assigns.
- Never put such a value in a hidden form field: the client can change it.
- Another transport passes `ActionHandler.handle/3` an `:inputs` map.
## A form's submit result

- `on_form_submit: &submitted/3` (`(record, action, socket) -> socket`) gets
  the record a form's action returned, `__metadata__` included, after a
  successful `submit_form` and after its outcome is pushed. Use it for the
  host's own outcome or a navigation. It is never called for a refused
  submit. The record never crosses the wire (ADR 0020).
- When only the words change, declare them on the form instead:
  `success_from :outcome` (a `__metadata__` key the action sets) and
  `success_messages applied: "Done.", kept: "Kept."`, translated as
  metadata. A value with no entry keeps the stock words.
- Another transport passes `ActionHandler.handle/3` an `:on_form_submit`
  function `(record, action) -> any`.

## Optional host-side pieces

These ship with the package but are opt-in; none of them changes the wire.

- **Presence** (`AshA2ui.Presence` + `AshA2ui.PresenceBar`): who else is on
  a surface, as an avatar stack. `use AshA2ui.Presence, pubsub_server:
  MyApp.PubSub` in a host module, add it to the supervision tree, call
  `AshA2ui.Presence.mount_surface/4` in mount (`key:` a stable identity,
  `label:` the display name), route `handle_info` through
  `AshA2ui.Presence.handle_broadcast/3`, and render
  `<AshA2ui.PresenceBar.bar presences={@a2ui_presences} />`. Tracking is per
  surface id; it rides the surface's own topic.
- **Combobox wiring** (`AshA2ui.Combobox.ids/1`): the merged catalog upgrades
  context pickers and searchable selects into a typeahead combobox by
  matching the emitted id contract. A host hook that needs to find those
  composites gets the ids from `ids(context: name)` /
  `ids(field: name, searchable: true)` instead of hand-writing them.
- **NB components** (`priv/js/nb_components.js`, `defineNbComponents()`):
  dependency-free custom elements (`nb-menu`, `nb-sheet`, `nb-tabs`,
  `nb-table`, `nb-calendar`, `nb-pagination`, …) for host-rendered chrome
  around surfaces, themed by the same `--a2ui-*` variables. They are host
  primitives, not catalog components — never emit them in surface payloads.
- **Canvas** (`AshA2ui.Canvas`): a structural graph of the host's registered
  domains (`build_graph/1`) and opaque object refs resolved with the actor
  (`resolve/2`, server-derived capabilities). The host implements
  `AshA2ui.Canvas.Registry`; what it does not list does not exist. Never
  turn a client-supplied string into a module or atom to reach it. The
  optional `consequence/3` callback states what running an action does
  (`:read`, `:mutation`, `:destructive`) when its type says less; `nil` or
  any other answer keeps the derived consequence.

## When not to use it

A plain JSON endpoint returning `AshA2ui.Info.build_surface/2`'s message
list is a complete alternative transport for non-LiveView consumers. Both
are supported; don't invent a third transport before checking the roadmap.

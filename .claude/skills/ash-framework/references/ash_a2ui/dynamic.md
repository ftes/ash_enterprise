# Rules for agent-composed surfaces

`AshA2ui.Dynamic` builds surfaces from a runtime, JSON-serializable **spec**
(typically LLM tool output) with the same rigor as the compile-time DSL: the
spec mirrors the DSL vocabulary, references everything by name, and the
server resolves/validates/encodes. The spec is **never raw A2UI JSON**.

## Resolving

```elixir
allowlist = AshA2ui.Dynamic.allowlist([MyApp.Feedback, MyApp.Accounts.User])
# or: AshA2ui.Dynamic.extension_resources(:my_app) |> AshA2ui.Dynamic.allowlist()

case AshA2ui.Dynamic.resolve(spec, allowlist: allowlist) do
  {:ok, surface} -> surface                            # %AshA2ui.Dynamic.Surface{}
  {:error, errors} -> AshA2ui.Dynamic.Error.messages(errors)  # feed back to the LLM
end
```

- **The allowlist is host configuration, not client input.** It gates the
  surface's resource, every context resource, every related table's
  `resource` and every `sections` source. Keep it to resources an operator
  may reasonably see end-to-end.
- Other `resolve/2` options: `:surface_id`, `:sources` (below) and `:via_allowlist` — the modules a spec's `via`-delegated row
  actions may dispatch to. It defaults to none, so a spec carrying `via` is
  rejected unless the host passes it; like `:allowlist`, it is host
  configuration.
- The spec vocabulary covers components, fields, queries (presets, range
  filters), `row_layout` (with `badge_text`, `badge_tones` and `badge_help`),
  `primary_action`, form
  `groups` and `nested_forms`, sectioned tables (`sections`), `action`
  metadata (`label`, `refreshes`, `prompt_fields`, `visible_when`, `via`), contexts
  (`contexts`, plus `select_context` / `context_filter` /
  `require_context` on tables and `detail` components), related tables
  (`"resource": "<allowlisted name>"` on a table) and reference links on
  fields (`"link": "<relationship>"` or `{"surface": "<key>", "path":
  ["<attr>"]}`, `"links"`, `"link_label"`), and calendar tables
  (`"display": "calendar"` with `"date_field"`, optional
  `"end_date_field"` and `"granularity"` `day|week|month`, plus the
  required `"query"`), and boards (`"display": "board"` with a
  `row_layout` and source-less `"sections"`: `scope_by`, `values`,
  `labels`, `swimlanes_by`, `swimlane_values`, `swimlane_labels`,
  `swimlane_tones`). Timelines (`"display": "timeline"` with
  `"date_field"`) and matrices (`"matrix"` with `"row_field"`,
  `"column_field"`, `"cell_field"`, and `"cell_mark"` with
  `{"calc": "<cell_field>_mark"}` and `"cell_sign": "yes_no"` for a boolean),
  a top-level `"layout"` (`"name"` and
  `"columns"`, the rules of the DSL's), a `"document_pane"` and a
  `"page_header"` (below). It has no
  vocabulary for inline editing, file export, wizard steps,
  bulk actions, diagrams, section navigation, save bars, a
  board's `counts_source` or `refreshes` of single lanes.
- **Every key is drawn or refused**, with its path: a misspelt one at any
  depth, and one that another kind of component draws (`"query"` on a form).
- **A spec cannot say `confirm`, `tone`, `effects` or `prompt_options` of an
  action.** The host says them with `actions_from:` (below). Without it a
  composed surface draws every action in its ordinary variant, and none asks
  first.
- A composed board follows the DSL board rules plus four of its own:
  - no `source`;
  - attribute names and label/tone keys are existing-atom lookups;
  - labels are plain text of at most 60 characters;
  - at most 12 cells (lanes × swimlanes; `max_composed_cells/0`).

  Narrow `values` / `swimlane_values` to stay under the cap. Totals count
  only the listed swimlanes; for a nullable swimlane attribute, swimlane
  by a calculation that maps `nil` to its own value.
- A calendar's date fields must be date or datetime attributes of the
  resource. The parser looks them up as existing atoms only, and the
  rejection lists the resource's date and datetime attributes, so feed it
  back to the composer. Size the query's `page_size` to a window's usual
  record count.
- Link surface keys stay strings (never atoms); names in specs become
  atoms only after the identifier-format and size checks, and resources
  only ever come from the allowlist.
- A field or an action whose name ends in `?` is named as it is (`"blind?"`),
  in `fields`, `filters`, `sortable`, conditions and the rest. The name is
  looked up, never made; a component, a query, a preset or a context cannot
  be called so.
- Validation runs the **same verifier modules** the DSL compiles with, over
  a synthetic DSL state — same checks, same messages. Every verifier runs,
  so the error list covers multiple mistakes at once.
- Errors are structured (`path` + `message`, Jason-encodable). Return
  `AshA2ui.Dynamic.Error.messages(errors)` as the tool error result so the
  agent can self-correct.

## The host's word on an action

```elixir
AshA2ui.Dynamic.resolve(spec, allowlist: allowlist, actions_from: MyApp.CustomerUI)
```

- Always pass it when a spec may offer an action that removes, refuses, stops or
  costs something. Each action then has what the `action` entity of the named
  surface says, and is drawn as there.
- The named surface is also the list of what may be offered: an action that it
  does not offer is refused. Pass a list for actions of several surfaces or
  resources. The first that has an `action` entity for it has the word.
- The spec's `actions` entries then say `refreshes` only. Another `label`,
  `icon`, `prompt_fields`, `visible_when` or `via`, another label on a header's
  button, or other words for a prompt's inputs are refused.
- An action with `confirm` or `via` belongs in `row_actions`. A page header's
  button does not ask for a confirmation, so it is refused there. It asks for
  the host's `prompt_fields`, as a declared header's does (admin catalog 3.91),
  on a context of the spec's own resource; on another it is refused. It says
  when it is shown with its own `visible`, and with the `visible_when` that the
  host's `action` entity declares.
- A `page_header` with `actions` is refused without `actions_from:`: its
  buttons run actions, and only a named surface says how they may be drawn.
- Pass the same to `deserialize/2`. It is in no serialized spec.
- It is not access control: that stays in the policies of the action.

## A page over one record

```json
"page_header": {
  "context": "account", "title": "name", "eyebrow": "Account",
  "tags": [{"field": "state", "tone": "state_tone"}],
  "meta": [{"field": "steward", "icon": "user"}],
  "actions": [{"name": "greet", "run": "greet", "visible": "active?", "variant": "primary"}]
}
```

The keys are the DSL's. `actions` run an update action without input. Breadcrumbs
and buttons that are links are the host's, so a spec has no key for them. The host
gives the breadcrumb at resolve time: `resolve(spec, crumbs: [%{label: "Customers",
href: ~p"/customers", live: :navigate}], ...)`. It is not part of the spec.

## Sources

Charts, reports, trees, graphs, diffs, log tails, tapes and receipts read
something of the host. The host offers each under a name; a spec gives the
name (`"source": "lineage"`).

```elixir
sources = %{
  "lineage" => MyApp.Jobs.GraphSource,
  "cash" => {MyApp.Account, :balance_by_week, fields: [:week, :balance]},
  "forecast" => {MyApp.Account, :projected_balance, fields: [:week, :balance], simulated: true}
}

AshA2ui.Dynamic.resolve(spec, allowlist: allowlist, sources: sources)
```

- Offer nothing and a spec has none of these components. Pass the same map
  to `spec_schema/2`, `deserialize/2`, `to_dsl_source/2` and
  `Importer.import/2`.
- `fields` lists the keys of the action's rows that a spec may show. Leave out
  what a reader should not be shown: an action's rows have no field policies.
- A spec may ask for the action's **public** arguments only. Mark one that is
  the host's to fill `public?: false`.
- Say `simulated: true` or `synthetic: true` in the offer when the rows are: the
  chart then carries the label. A spec cannot say or unsay it, nor choose an
  `action` or a `world`.
- A module source gets the actor, the tenant and the world and decides what
  they may see.

## Marks

A field's `mark` in a spec is `{"calc": "<field>_mark"}` and nothing else (a
`row_layout`'s is `{"calc": "<title>_mark"}`): the mark its record gives. A spec
cannot choose one, and an import leaves out a mark that a spec cannot say and
reports it. Name the calculation of a field's mark `<field>_mark`. `evidence`,
`assurance` and `disagreement` are the same, from `<field>_evidence` and so on.

## Recipes

A spec may name an arrangement instead of writing the surface:
`{"recipe": "review", "bindings": {...}}`, and nothing else beside the two.

- The host offers recipes: `config :ash_a2ui, :recipes, [AshA2ui.Dynamic.Recipes.Review]`.
  `Review`, `Directory` and `Compare` are shipped; none is offered by default.
- Write one with `@behaviour AshA2ui.Dynamic.Recipe`. `expand` gets untrusted bindings: match
  on what it needs and return `{:error, message}` for the rest. Never read data in it.
- Its spec is validated like any other, and it cannot name a recipe.
- `surface.spec` is what the recipe made; `surface.recipe` says which recipe.
- To evaluate composed surfaces: the schema, `resolve/2`, then `AshA2ui.Dynamic.Judge`, which
  the host configures. `{:not_judged, reason}` is not a pass.

## LLM integration

- Hand `AshA2ui.Dynamic.spec_schema(allowlist, sources: sources)` to the LLM as the tool
  parameter schema — it constrains resource names to the allowlist and
  documents every knob.
- Embed `AshA2ui.Dynamic.describe_resources(allowlist)` (fields, enum
  values, actions, relationships) in the tool description or system prompt;
  an LLM cannot compose against fields it cannot see.
- Prefer curated/declared surfaces when one fits; compose dynamically only
  when none does.

## Serving (the tamper-proofing contract)

- **Resolve once, server-side; keep the `%Surface{}` in server state**
  (LiveView assign, ETS, cache) keyed by `surface.surface_id`.
- Route renderer messages through
  `AshA2ui.Dynamic.handle_action(server_held_surface, message, actor: actor)`.
  Never rebuild a surface from anything the client echoes back.
- Drop the stored struct when the surface is dismissed.
- `build_surface/2` / `build_data_model/2` / `handle_action/3` take the
  standard `:actor` / `:tenant` / `:authorize?` options; authorization is
  actor-based with `authorize?: true` by default, exactly as on declared
  surfaces. On a page that shows worlds give all three its `:world`
  (`AshA2ui.World`): without it they show and change the live records.

## The spec lifecycle (persist / diff / promote)

- Persist specs with `AshA2ui.Dynamic.serialize(spec_or_surface)` — the
  canonical versioned envelope (sorted keys, `spec_format` field). Never
  store ad-hoc JSON encodings; canonical form is what makes fingerprints
  and diffs stable. `AshA2ui.Dynamic.fingerprint/1` is the content identity.
- Load stored specs with `AshA2ui.Dynamic.deserialize(serialized, allowlist: ...)`
  — it re-validates against the **current** resource state through
  `resolve/2`. Treat errors as reviewable drift (show them to the admin),
  not as exceptions. Re-validate on every open, not only on save.
- Before a human approves a new or updated spec, show
  `AshA2ui.Dynamic.diff(stored, proposed) |> AshA2ui.Dynamic.Diff.summary()`
  — entity-level change lines, not a raw JSON diff.
- Promote long-lived specs to checked-in code with
  `AshA2ui.Dynamic.to_dsl_source(spec, module: MyApp.UI.FooUI, allowlist: ...)`;
  commit the generated module and drop (or archive) the stored spec so
  there is one source of truth.

## Importing declared surfaces and the composer

- `AshA2ui.Dynamic.Importer.import/1` turns a declared surface (a resource or
  `AshA2ui.Standalone` module) into the equivalent spec. It returns
  `{:ok, spec, rejections}`: every declared feature the spec cannot carry
  (inline editing, export, wizard steps, bulk actions, a breadcrumb, a
  diagram, `surface_id`, a source that is not among `sources:`) is a visible
  rejection with a reason, never a silent drop. Contexts, related tables and links import
  as spec vocabulary. Show the rejections to whoever edits the spec.
- `AshA2ui.Web.ComposerLive` (`use AshA2ui.Web.ComposerLive, surfaces: [...]`)
  is the self-hosted editor over that pipeline: import, edit, resolve on
  every change, export as a standalone module. Mount it behind the same
  authentication as any admin tool; its `:allowlist` follows the rules
  above. Its derived allowlist holds only the listed surfaces' own
  resources: pass context destinations and related-table resources as
  `:allowlist` extras, or their imports do not resolve.

## Avoid list

- ❌ Constructing `%AshA2ui.Dynamic.Surface{}` by hand — only
  `AshA2ui.Dynamic.resolve/2` may build one.
- ❌ Resolving specs received from the browser/client — specs come from the
  server-side agent loop only.
- ❌ Letting the LLM emit A2UI messages, component trees, or data-model
  paths directly.
- ❌ Widening the allowlist to "all resources" without considering policies —
  a dynamic surface on a policy-less resource is not access control.
- ❌ Using dynamic specs for surfaces a human authors — write the DSL and
  get compile-time diagnostics instead.
- ❌ Offering an action as a source when its rows are simulated or made up
  without saying so.
- ❌ `via` in specs without the host's `:via_allowlist` — delegates run host
  code, so the callable modules are resolve-time host configuration (the
  parser still rejects modules/functions that do not exist).

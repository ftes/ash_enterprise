# Reports and CSV export

Covers `:report` components (aggregate/report queries over generic Ash
actions) and `export` blocks (server-generated CSV via a
`callRendererFunction` calling `downloadFile`). Full topic: `reports-and-exports`.

## `:report` components

- Use a `:report` component when the section renders **computed rows**
  (group-bys, aggregates, cross-resource stats), not resource records —
  tables are for records.
- Declare a generic (`:action`-type) action returning `{:array, :map}` on
  the resource; the component references it:

  ```elixir
  component :report, :usage do
    action :usage_report              # required, must be a generic action
    params [:from, :to]               # defaults to all action arguments
    fields [:user, :visits, :minutes] # required — columns can't be inferred
  end
  ```

- `fields` is the **column allowlist**: each entry is a key of the returned
  row maps (atom or string keys both work), rendered in this order. Rows
  are trimmed to these fields on the wire.
- Params render as TextFields bound to `/report/<name>/params/<param>`;
  the Run button dispatches the `"report"` client action. Blank params are
  unset; non-blank values are cast against the action's arguments;
  non-allowlisted keys are dropped before the cast.
- `param_placeholders search: "Search suppliers"` gives a param's input a
  placeholder (admin catalog; the label stays as its accessible name). Keys
  must be among `params`.
- A `field` override may name a report param or row key
  (`field :from do label "From date" end`): its `label` reaches the param
  input, the cell caption, the export column and the CSV header. Only
  `label` applies to a report name, and the override is shared with the
  surface's tables and form, so one name carries one label.
- The action runs actor-scoped with the surface's `authorize?` — scope
  inside the action's `run` via `context.actor` where needed.
- Results land wholesale at `/report/<name>/rows`. The `/ui/feedback`
  written for the run (and the `agentFunctionResponse` answering an
  `ashAction` call) carries `"result": {"count": n}`.
- Reports cannot carry table/form options (`query`, `row_actions`,
  `read_action`, `sections`, `editable`, …) — compile-time verified.
- A link can open a report already answered:
  `?report[<report>][<param>]=<value>` on a LiveRenderer page fills in
  those params and runs it once the surface is built (see the liveview
  rules, "Deep links"). Keep report actions free of writes: a URL runs
  them.
- Multiple reports per surface are fine (name them:
  `component :report, :usage do ... end`); the Run buttons carry
  `"component"` so the handler targets the right one.

## `export` blocks (CSV)

- `export` goes on a `:table` or `:report` component. Delivery is a
  `callRendererFunction` calling the ash_a2ui catalog's `downloadFile`
  (`allowedCallers: agentOnly`), args
  `{"filename", "mimeType", "dataUrl"}` (or `"url"` for hosts that upload
  and sign). The shipped hook implements `downloadFile` as a built-in; the
  shipped extension catalog (`priv/a2ui/v1_0/catalogs/ash_a2ui/`) declares
  it for validating renderers.
- Table exports honor the current search/filters/preset and context scope
  but ignore pagination — they export the filtered set up to `limit`
  (default 10_000). Report exports re-run the action with the carried
  params.
- `column_select true` renders per-column checkboxes bound to
  `/export/<name>/columns/<column>` (all `true` initially); only checked
  columns are exported, in declared order. Use it when the legacy screen
  had column-selectable CSV.
- `columns` defaults to the component's fields; `filename` defaults to
  `<component name>.csv`. On dynamic table sets each expanded section
  exports its own scoped rows and the filename gains the sanitized section
  label.
- A report's `columns` must be among its `fields`. A table's `columns` may
  also name any public attribute, calculation or aggregate of the table's
  resource (a related table's own resource) that the table does not show:
  it is loaded for the export read only (the table's query and the rows
  sent to the browser are unchanged), under the same search, filters,
  preset, sort, actor and tenant. Do not add a visible column or a
  `hidden: true` field just to export a value. An unknown name, a
  relationship or a private field fails at compile time.

  ```elixir
  component :table do
    fields [:name, :current_state, :vendor_name]

    export do
      columns [:name, :value, :current_state, :vendor_name, :currency]
    end
  end

  # optional: the CSV header of an export-only column
  field :value do
    label "Contract value"
  end
  ```
- A cell the actor's field policies forbid exports empty (as it renders
  empty in the table), never the value.
- CSV is RFC-4180 (`AshA2ui.Csv`), headers are the humanized (or declared)
  field labels, translated in the metadata domain like every other label.

## `:chart` components

- Draw a generic action's rows with `component :chart, <name>`: `action`,
  `params` (like a report), `type :line | :stacked_bar | :dots |
  :calibration`, `x`, `y` and the optional `band` (two numbers, or two row
  keys for a range per x). All shape rules compile-verify; `band` is
  `:line` only, `rules` `:calibration` only, `events` `:line` and `:dots`
  only.
- The action runs actor-scoped like a report run; rows land at
  `/chart/<name>/points` trimmed to the row keys the chart names. Keep the
  action cheap: the whole response rewrites the points.
- Declare `simulated true` on a chart whose rows come from a simulation, and
  `synthetic true` when they were made up. Nothing hides the labels; do not
  write them into a `field` label yourself.
- A `:calibration` does not compile without `synthetic true` or `synthetic
  false`. `false` claims that its predictions and outcomes really happened:
  write it only when you know that they did, and ask when you do not.
- A `:calibration` row is a bucket: `x`, the one `y`, and `count`; with
  `rules` also `band_source` and `band_age`. Send a bucket with nothing in
  it with `count: 0`, never with a guessed `observed`: the chart says it has
  no data.
- `events` names a row key with a list of `%{at:, label:, tone:}`.
- A `field` override labels the chart, a row key it names or a param, shared with
  the surface's other components; `param_placeholders` applies as for a
  report.
- Charts need the admin catalog and the host's chart engine entry
  (`@observablehq/plot`, ISC — the host owns the dependency). The basic
  catalog and `AshA2ui.Dynamic` plans leave them out.

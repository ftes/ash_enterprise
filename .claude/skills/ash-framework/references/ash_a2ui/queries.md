# Rules for queries and pagination

The `query` DSL entity is a **named, server-enforced allowlist** for search,
sorting, equality filters, and pagination. The core principle: **never accept
client sort/filter params not declared in a query.** The client references
the query by name (through the table component); the server validates every
requested sort/filter/search/page value against the declaration and rejects
anything else before Ash is called.

## Declaring

```elixir
a2ui do
  query :default do
    search_fields [:subject, [:requester, :email]]  # string attrs or rel paths, ci-contains, OR'd
    sortable [:subject, :inserted_at]
    filters [:status]                   # equality filters
    range_filters [:inserted_at]        # client-driven inclusive from/to bounds
    default_sort inserted_at: :desc
    page_size 25
    max_page_size 100
    default_preset :active

    preset :active do
      filter deleted_at: nil            # nil = is_nil; list = in; else equality
    end

    preset :deleted do
      read_action :deleted              # escape hatch for richer predicates
    end
  end

  component :table do
    fields [:subject, :status, :inserted_at]
    query :default
  end
end
```

- **`sortable` drives the admin grid's headers.** Under the admin catalog
  (1.7) every column whose field is in `sortable` gets a sort control in
  its header; a click sends the `query` action with the new sort and page 1,
  validated against the same allowlist.
- **`default_sort` need not be `sortable`.** Leave a field out of `sortable`
  when readers should get its order but not choose it (`position`). The page
  may send the default back as it got it; another direction, or another field
  that is not in `sortable`, is rejected.
- **Declare allowlists minimally.** Only add fields to `sortable`/`filters`/
  `search_fields` that the surface actually needs — every entry is
  client-reachable. Never mirror all public attributes "because they exist".
- All query fields must be public attributes; `search_fields` must be
  string-typed — a `search_fields` entry may also be a **relationship path**
  to a public string attribute (`[:requester, :email]`; to-many paths match
  when *any* related record matches). `sortable`/`default_sort` may
  additionally name public aggregates and expression-based calculations, and
  `filters` may name expression-based calculations (module-based
  calculations have no data-layer expression and are rejected everywhere;
  aggregates are sort-only). All verified at compile
  time — fix the declaration, do not work around the verifier.
- **`hidden_filters` drops a filter's picker, not the filter.** List there
  the `filters` entries the page sets itself (links to
  `?q[filters][<name>]=...`): they still apply, the controls just draw no
  picker for them. Each must also be in `filters`.
- **`range_filters` is the only client-driven bound mechanism.** Each
  declared field (public attributes only) gets `/query/ranges/<field>/from`
  and `/to` string bindings, cast to the attribute's type and ANDed as
  inclusive `>=`/`<=`; `""` means inactive. Plain `YYYY-MM-DD` bounds on
  datetime fields expand to the day's start/end, so a same-day from/to
  covers the whole day. Non-allowlisted fields and uncastable bounds are
  rejected before any read. (A `display :calendar` table's window is not a
  range filter: the client sends a date, never bounds, and the server
  derives the range. See `ash_a2ui:layout`.)
- **Presets are the composite-filter mechanism.** The client selects a
  preset **by name** (`"preset"` in the query state; a `ChoicePicker` is
  emitted) — predicates never travel over the wire. Use a keyword `filter`
  for AND-of-equality/is_nil/membership; use `read_action` for anything
  richer (`not is_nil`, ranges, ORs). `default_preset` applies when the
  client selects none *and* closes the set (no `""`/"All" escape to the
  unscoped base read); without it, `""` means "no preset". Presets are UX
  scoping — authorization stays in Ash policies. `preset_picker false`
  leaves the picker out when the page selects presets itself (tabs linking
  to `?q[preset]=...`); the presets still apply.
- **Presets as tabs, with counts.** `preset_display :tabs` draws the
  presets as a row of tabs over the table (admin catalog 3.90,
  `presetTabs`) instead of the "View" picker: a chosen tab sends the same
  `query` action with `preset`, at page 1 (on an `apply_on_change` query
  with a controls card, the hidden Apply button sends it, once). The
  manifest lists the tabs as `:tab` anchors (`data-a2ui-preset`).
  `preset_counts true` counts the
  records behind each preset at `/query/presetCounts/<preset>`, each under
  its own `filter` or `read_action` instead of the selected one, with
  search, ranges, the context scope, a calendar's window (for an unselected
  preset with a `calendar_anchor`, the window it would move to) and every
  filter, under the actor's policies; the tabs (or the picker) show the
  count after each label. One count query per preset other than the
  selected one (its count is the read's total), on every read. A preset that
  cannot be counted has no key, and "All" (no `default_preset`) has no
  count. Both need presets, and tabs need the picker (not
  `preset_picker false`) — the verifier says so. Under the basic catalog
  tabs stay a picker whose labels bind `/query/presetLabels/<preset>`
  ("Open (12)", or "Open" without a count); a table the admin catalog
  draws with basic components keeps the admin picker, with the counts.
  Prefer these to tabs of your own that link to
  `?q[preset]=...`.
- `apply_on_change true` applies the query as its controls change (search
  after a 300 ms pause) instead of on Apply. The Apply button stays in the
  tree; renderers that honour the `/query` state's `autoApply` hide it.
  A query with nothing to pick (sort and page size only) gets no controls
  card either way.
- `sort_reset true` makes a sortable header cycle in three clicks: its
  first direction (`sort_first` on the column, ascending by default), the
  other, then back to the query's `default_sort` (the header sends a `nil`
  sort). The grid's `sort` carries `"reset": true` (admin catalog 1.11);
  without it headers toggle between the two directions.
- **Filter bar options (admin catalog 1.10).** All opt-in; a query
  without them emits exactly what it did.
  - `multi_select_filters [:status]` — a picker of several values
    (`multipleSelection`, no "All"); `/query/filters/<name>` is a list
    (`[]` = inactive) applied with `in`.
  - `filter_groups status: [due: [:due_today, :due_this_week]]`
    (+ `group_labels status: [due: "Due soon"]`) — nested
    options. A group is UI only: the filter only ever receives leaf values,
    so a link selecting a group lists its leaves
    (`?q[filters][status][]=due_today&...`). Leaves must be declared
    choices, each in one group, and a group value is never also a leaf.
  - `facet_counts true` (or a list) — per-option counts at
    `/query/facets/<name>/<value>`, counted with search, ranges, the
    preset, the context scope and every *other* filter, under the actor's
    policies. One query per faceted filter: an aggregate, or for a path
    through a relationship a read of every matching record's related values;
    keep those to tables of a moderate size.
  - `filter_hints status: "..."` and `filter_labels supplier: "Supplier"` —
    the picker's footer hint and label (the label defaults to the field's
    declared `label`, then the humanized name).
  - `path_filters warehouse: [:items, :warehouse, :name], supplier: :supplier_name`
    — filters over a related value: a relationship path (any related value
    matches) or one attribute/aggregate/expression calculation. Use a
    filtered aggregate when the path alone would match the wrong related
    records (the supplier party, not the customer). Options are the distinct values
    of the read the actor can see, at `/query/options/<name>`. Values cast
    to the terminal field's type. Admin catalog only.
  - `search_placeholder "..."`, `controls_card false` (the bare Row under
    the same `query<sfx>_controls` id) and `page_size_options [10, 20, 50]`
    (each `<= max_page_size`; a size change starts at page 1).
  - `empty_state`, `no_results_state` (with `clear_action`) and a preset's
    `empty_state` — the admin grid's empty states; the runner writes the
    one that applies to `/query/emptyState`. The variants need the query's
    own `empty_state`.
  - `search_fields` may name a string aggregate (`:supplier_name`) — searched
    in the data layer like an attribute.
  Under the basic catalog groups flatten to their leaves, and hints,
  counts, placeholders and path-filter pickers are left out (the basic
  schemas are strict).
- On multi-table surfaces each named table may attach its own query; state
  lives at `/query/<component_name>` and the `query` action context requires
  `"component"` (the emitted controls send it automatically).
- Set `max_page_size` deliberately: it is the hard clamp on client-requested
  page sizes.

## Handling

- The `"query"` client action (context `{"query" => <the /query map>}` plus
  optional `"page"`/`"pageDelta"`) is handled by `AshA2ui.ActionHandler` like
  every other action — don't bypass it, and don't build your own filter/sort
  plumbing from client input next to it.
- Non-allowlisted requests come back as `{:error, [message]}` with the
  explanation as an `/ui/feedback` error and **no read executed**. Don't "fix" this by
  widening the allowlist reflexively; ask whether the field should really be
  client-sortable/filterable.
- Success refreshes of `submit_form`/`invoke` respect the carried `/query`
  state automatically (the encoder adds the binding). Don't strip the
  `"query"` key from contexts in custom transports if you want users to keep
  their page/filters after a write.
- PubSub refreshes through `AshA2ui.LiveRenderer` also preserve the user's
  current query: the renderer tracks the last `/query` state it pushed and
  passes it to `AshA2ui.Info.build_data_model/2` as `:query_state`. Custom
  transports driving `build_data_model/2` directly should pass their own
  `:query_state` if they want the same behavior.
- Pagination is limit/offset with a `page_size + 1` look-ahead for `hasMore`;
  resources do **not** need Ash `pagination` enabled on their read actions.
  `totalCount` may be `null` on data layers that cannot count — handle that
  in renderers.

- **A hidden field is empty to every query.** A field the reader's field
  policies forbid is `nil` wherever a query names it: `filters`, ranges,
  `path_filters` and their options, facets, search, `sortable`, the default
  sort, a preset's `filter`, a calendar window, a context's scope and an
  option search. A condition on it finds no row and a sort on it gives no
  order, so neither says what it holds. A related record the reader may not
  read is not there to be found by. This is decided record by record, as the
  policy is. A preset that must find rows by a field its readers may not see
  names a `read_action` that filters: its rows then say what they were
  chosen by, which is for you to decide.

## Avoid list

- ❌ Passing raw client sort/filter/search parameters into `Ash.Query`
  yourself — that is exactly what the query allowlist exists to prevent.
- ❌ Widening `sortable`/`filters` to every public attribute.
- ❌ Inventing a second query mechanism (custom action names, ad-hoc context
  keys) instead of declaring a `query` entity.
- ❌ Expecting fuzzy/custom *client-driven* predicates — filters are
  equality-only and client-driven bounds go through `range_filters`.
  Composite/rich predicates belong in a named `preset` (or a preset
  `read_action`), selected by name.
- ❌ Accepting client-sent predicates for presets — the wire carries only
  the preset **name**.

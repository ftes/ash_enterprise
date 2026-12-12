# Rules for surface contexts and detail components

`context` entities model **selection-driven screens**: a named,
server-validated record selection (pick a user → pick one of *their*
practices → see that pair's visits → open one visit's detail) that scopes
tables, filters dependent option lists, and feeds `:detail` components.
Reach for contexts when a whole surface pivots on "which record is
selected"; keep using plain query `filters` when the user is merely
narrowing a list.

## Declaring

```elixir
a2ui do
  context :user do
    resource MyApp.Accounts.User      # any Ash resource, not just the surface's
    option_label :email
    option_search [:email, :name]     # string attrs, ci-contains — the picker's search
  end

  context :practice do
    resource MyApp.Practices.Practice
    option_label :name
    depends_on :user                              # must be declared earlier
    depends_on_path [:memberships, :user_id]      # rels… + terminal attribute
    auto_select_single true                       # sole option selects itself
  end

  context :visit do
    resource MyApp.Visits.Visit
    picker false                      # selected only via select_context
  end

  component :table do
    fields [:patient_name, :status]
    context_filter user_id: :user, practice_id: :practice
    require_context [:user]           # no selection → no read, empty table
    select_context :visit             # per-row "select" button → master/detail
  end

  component :detail, :visit_detail do
    context :visit                    # fields resolve against Visit, not the surface
    fields [:patient_name, :status, :note_text]
  end
end
```

- **Declaration order is dependency order**: `depends_on` may only name a
  context declared earlier (rules out cycles). `depends_on` and
  `depends_on_path` always come as a pair.
- `depends_on_path` steps are public relationships of the context's own
  resource, ending in a public attribute compared against the parent's
  selected value (to-many paths match when any related record matches).
- `require_context` and `context_record` entries must appear in the same
  table's `context_filter`; `select_context` must name a context over the
  table's own resource;
  `context_filter`/`require_context`/`context_record`/`select_context` are
  table-only and `context` is for `:detail` and `:form`; on sectioned tables
  `select_context` is boards-only (`display :board`: one select control per
  card). All compile-time verified
  (`AshA2ui.Verifiers.VerifyContexts`) — fix declarations, don't work
  around the verifier.
- `:detail` fields default to the **context resource's** public attributes
  and may include its public calculations/aggregates.

## Semantics to rely on (and not subvert)

- **Selection is server-authoritative.** The client only ever sends a
  record id; the changed context's id round-trips through an **authorized
  read** (actor/tenant/authorize? plus the dependency filter), so an id the
  actor can't read — or outside the selected parent's scope — is rejected.
  Never trust or persist the carried `label`.
- **Carried context values are UX scoping, not a security boundary** —
  exactly like query filters. Table reads scoped by `context_filter` run
  with the surface's actor as usual; authorization stays in Ash policies.
- **Cascades are automatic.** Changing or clearing a context clears every
  dependent context transitively, re-derives their option lists, and
  re-selects singletons under `auto_select_single`. Don't re-implement
  cascade logic in transports.
- `require_context` means *no read executes* while unmet — use it for
  tables that are meaningless (or expensive) unscoped.
- `context_record <context>: [loads]` hands a table's read the selected
  record (fetched once per surface build, with those loads beside the
  details') in its query context, so a row calculation reuses what is
  already loaded instead of reading it again. Read it in the calculation
  with `AshA2ui.ContextRunner.context_record(context, :name)`, compare
  its primary key with the row's, and keep a path that reads for itself:
  only `build_surface/2`/`build_data_model/2` hand it, not a page, sort or
  search the action handler runs alone. A `review_summary` counting that
  table's rows reads them with the record handed too. It is a read
  optimization, never authorization: the record was read as the surface's
  actor.
- Wire contract (frozen): actions `"context_search"` / `"context_select"`
  / `"context_clear"`; paths `/context/<name>` (`{"search","value","label"}`,
  the whole `/context` map rewritten per change), `/options/<context>`
  (shared `/options` namespace — names must not collide with searchable
  select fields or nested-form arguments), `/detail/<context>`. Action
  contexts on context-enabled surfaces additively carry
  `"contexts": {"@path": "/context"}`.
- PubSub refreshes through `AshA2ui.LiveRenderer` preserve selections (the
  renderer tracks the last `/context` it pushed and passes it to
  `AshA2ui.Info.build_data_model/2` as `:context_state`). Custom
  transports driving `build_surface/2`/`build_data_model/2` should pass
  `:context_state` themselves.

## Related tables (`resource` on a `:table`)

A detail usually wants the selected record's related rows — a person's
messages, a thread's messages, an event's attendees. A `:table` may read
**another resource**, scoped by a context:

```elixir
context :person do
  resource MyApp.People.Person
  picker false
end

component :table do                    # the surface's own resource
  fields [:name]
  select_context :person
end

component :table, :messages_sent do    # a related table
  resource MyApp.Mail.Message
  fields [:subject, :sent_at, :thread_title]
  query :messages                      # checked against Message
  context_filter sender_id: :person    # a public attribute of Message
  require_context [:person]
end
```

- Fields, `read_action`, the `query`, `context_filter` keys, `source`
  paths and `link`/`links` are resolved (and compile-time verified)
  against the table's own resource; reads run as the surface's actor in
  that resource's domain, so its policies apply.
- Related tables are **read-only**: no `row_actions`, `editable` or
  `sections` (verifier errors). Link out of them (`link :thread`) instead
  of acting in place.
- A `select_context` on a related table must name a context over its
  own resource.

## Deep links

- `AshA2ui.Info.context_state_for(ui, %{"<context>" => id}, actor: …)`
  turns externally carried ids (a URL's `?ctx[person]=<id>`) into a
  `:context_state` — every id through the same authorized read +
  cascade as `"context_select"`; unreadable/unknown ids are dropped.
- `AshA2ui.LiveRenderer` reads `?ctx[...]` and `?q[...]` on mount; with
  `deep_link: true` it `push_patch`es `ctx` params on context changes and
  re-applies them on back/forward.

## Record pages

A page about one record is a pickerless context (`picker false`, opened
with `?ctx[<context>]=<id>`), its `:detail` cards and its related tables:

- Head each section with `label` (`component :detail, :overview do label
  "Overview" ... end`); the default is the humanized component name, which
  cannot say "Items & prices". Labels translate as metadata.
- Group cards under a page section with `section "Overview"`: consecutive
  components naming the same section share one h2 heading inside a wrapper
  `Column` (`section_<first component's key>`, an anchor a section nav can
  target). A card in a section without a `label` draws no heading of its
  own, so a one-card section ("Shipping") is not headed twice.
- A section's summary line ("12 items · 3 warehouses") is a
  `section_note :field` on one of its components: a field of the context's
  record (a calculation on the order), drawn muted under the section's
  heading and read with that record, so it changes when the context does.
  It needs the component's `section` and one context: a `:detail`'s
  `context`, or a related table's single `context_filter` context.
- `component_order :declared` (a surface option) lays the admin catalog's
  sections out in declaration order — Overview, the items, then
  Shipping — instead of every table before the cards. The basic catalog always
  uses declaration order.
- A detail value that is a state reads as a badge: declare `badge_text`,
  `badge_tones` and `badge_help` on its `field`, the row layout's
  vocabulary. The detail data carries `_badge_<field>`,
  `_badge_tone_<field>` and `_badge_help_<field>`; the admin `fieldDisplay`
  binds them as `badge`, `badgeTone` and `badgeHelp` (catalog 1.12).
- A detail value that is a sequence of stages draws as a numbered stepper:
  declare `steps true` on its `field` (see the layout rules, "Step
  fields"; admin catalog 1.17).
- A field's `note` ("Calculated") sits beside its label on detail cards
  (admin catalog), saying how the value came to be.
- A value the record does not state shows the field's `empty_text`
  ("Not stated") instead of a blank; a row that only makes sense when set
  ("Cancelled by") is listed in the card's `hide_empty` and left out while
  empty. Both are admin catalog only.
- **Hidden fields.** A field the actor's field policies forbid arrives as
  the masked text ("Hidden", translated) and the record's reason at the
  reserved `_masked/<field>` key (`AshA2ui.Masked`) — never as `null`,
  which would read as known-and-empty, and never with the hidden value
  anywhere in the payload. Tables, `:detail` cards and the view panel all
  draw it; a `source` field is masked when any step of its walk is
  forbidden. The `/form` edit buffer keeps `null` for a forbidden field
  (submitting the form unchanged must not write the masked word into the
  column) and CSV exports keep an empty cell. The admin catalog's
  `fieldDisplay` and dataGrid columns carry a `masked` binding to the
  reason when — and only when — a field policy covers the field.
- **A form over the record.** `component :form do context :order;
  update_action :attach_copy; fields [...] end` edits the context's
  record: open in edit mode whenever the context has one, filled from it,
  with no Cancel and no table row Edit (ADR 0019). Its submit re-reads the
  record through the context's read, as the actor, and ignores the
  client's `recordId`; after a success the form refills and the context's
  `:detail` cards re-read. The context is over the surface's resource; the
  form declares `update_action`, no `create_action`, no steps. `label` is
  its heading, `submit_label` its button. Upload fields work as on any
  form.
- Values from related records are calculations on the context's resource:
  a detail field cannot take a `source` path.

## Where a value came from: `component :receipt`

```elixir
context :receipt do
  resource AshA2ui.Receipt.Address
  picker false
end

field :score do
  receipt true                   # the address is in :score_receipt
end

component :receipt, :why do
  label "Where this came from"
  context :receipt
  source MyApp.ReceiptSource     # AshA2ui.Receipt.Source
end
```

- A value with a `receipt` has a button beside it, on tables and `:detail`
  cards. It selects the value's address in the receipt's context, so with
  `deep_link: true` an open receipt has a URL (`?ctx[receipt]=<address>`).
- `receipt true` on `field :score` reads the address from `score_receipt`, a
  public attribute or calculation of the same record. `receipt {:calc, :name}`
  reads another one. `row_layout do title :name; receipt ... end` is the same
  for the row's title. A record whose address is empty has no button.
- The source answers `explain(address, opts)` with `{:ok, receipt}`, or
  `{:error, receipt}` when it could not be read to the end (`t:AshA2ui.Receipt.t/0`).
  `opts` is `[actor:, tenant:, as_of:, locale:]`. The address came from a
  browser: it says which value is asked about and gives no right to read it.
- Say what is not known. A step that cannot be read, was erased or was never
  recorded is a step with a `gap: %{kind:, detail:}`, not a step left out. A
  step with a gap is drawn as unknown whatever its `mark` says. A value the
  reader may not see is `:masked`, never `nil`. An answer cut short has
  `cut?: true` and its `bounds`.
- `mark` is `:admitted` (settled), `:proposed` (waiting for a decision) or
  `:unknown`. A step without one is malformed and is drawn as a failure.
- Put the component in a `layout` column and it is a pane there; leave it out
  and the admin catalog opens it as a drawer on the right. The basic catalog
  writes the steps as nested lists.
- A surface with a `receipt` button has receipts over exactly one context.

## Avoid list

- ❌ A receipt source that leaves out the steps it could not read, or answers
  `{:ok, receipt}` with no steps for "not found". Say it with a `gap`, or
  with `{:error, receipt}`.

- ❌ Modeling a simple enum/status narrowing as a context — that's a query
  `filter`. Contexts are for record *selection* that scopes sections.
- ❌ Treating `context_filter` scoping as access control — policies gate
  reads, contexts only narrow them.
- ❌ Selecting contexts by anything but id (labels, search strings) or
  writing `/context` values client-side without a `context_select`
  round-trip — the server rewrites `/context` authoritatively.
- ❌ Rendering a record's related rows as a Markdown calculation —
  declare a related table (`resource` + `context_filter`).
- ❌ Reusing a context name for a searchable select field or nested-form
  argument (the `/options/<name>` namespace is shared; the verifier
  rejects it).
- ❌ Building "pick a record then act on it" flows out of `/select` +
  ad-hoc handlers when a `context` (+ `select_context`) expresses it
  declaratively.

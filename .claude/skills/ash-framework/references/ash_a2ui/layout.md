# AshA2ui layout rules

Rules for the `group`, `step`, `row_layout` and `column` layout entities, for boards
(`display :board`), for calendars (`display :calendar`) and for timelines
and matrices (`display :timeline`, `display :matrix`). See the Layout,
Wizard Steps, Multi-Section Surfaces, Calendars and Timelines and Matrices
topics for the full contracts.

## Form groups

- Group form fields into labeled sections with `group` entities inside
  `component :form`:

  ```elixir
  group :scheduling do
    label "Scheduling"     # defaults to the humanized group name
    columns 2              # defaults to 1
    fields [:trial_days, :expires_at]
  end
  ```

- Every grouped field must be one of the form's fields and may belong to at
  most one group (compile-verified). Groups re-arrange containers only —
  inputs, `/form` bindings, `/errors/<field>`, and submit semantics are
  identical to ungrouped forms.
- Ordering contract: ungrouped fields render in place; a group renders whole
  at the position of its first member in the form's field order. Order the
  form's `fields` list (or `field ... order`) accordingly — don't expect
  groups to render in group-declaration order.
- Don't reach for `columns 3+` casually: a Row of the basic catalog cannot
  say that it wraps. The catalogs shipped here go on in another line only
  where a Row does not fit; another renderer may stay wide.

## Wizard steps

- Split a long form into pages with ordered `step` entities inside
  `component :form` (the vocabulary is borrowed from PyroManiac):

  ```elixir
  step :who do
    label "Who"              # defaults to the humanized step name
    fields [:name, :email]
  end

  step :what do
    fields [:role, :team]
  end

  step :confirm do
    review? true             # read-only summary of /form; last step only
  end
  ```

- Every form field belongs to exactly one step; at least two steps; unique
  names; `review?` only on the last step and without `fields`; no `group`
  or `nested_form` on a stepped form (all compile-verified).
- It is still one form over one Ash action. `wizard_next` builds the full
  changeset over the carried `/form` without submitting it and reports only
  errors on fields of the current and earlier steps; nothing is persisted
  until the last step's normal `submit_form`. A failed submit jumps back to
  the earliest step owning an erroring field.
- The server re-checks carried state: `/form` keys outside the form's fields
  are dropped (on `wizard_next` and on the final `submit_form` — one shared
  changeset path), the index is clamped, a non-integer index is refused.
  Don't rely on the client to keep the user on a step.
- The review step binds raw `/form` values (a searchable select shows its
  `/select/<field>/label`); choice fields show their stored value, not the
  option label.
- State lives at `/ui/wizard` (`index`, `steps`, `<step>_visible`, `nav`) —
  see the Data Model Conventions topic. Forms without steps are unchanged.
- The panel's primary label reads "Next" until the last step, then the
  usual "Create X" / "Save changes"; the submit button appears only on the
  last step.
- Use steps for linear, server-validated flows. A step may hold a field
  that takes files (see "Form fields that take files"): Next never checks
  the files, which go with the submit. Branching flows and steps that wait
  on background jobs belong in a LiveView. Agent-composed
  (`AshA2ui.Dynamic`) specs have no step vocabulary; the importer rejects
  them visibly.

## Form fields that take files

- A `:form` field whose name is an `Ash.Type.File` argument of the form's
  action takes files: `:file` for one, `{:array, :file}` for several. Its
  `argument` entity declares the limits:

  ```elixir
  component :form do
    create_action :submit
    fields [:title, :attachments]
  end

  argument :attachments do
    label "Supporting documents"
    help "PDF, DOC or DOCX, up to 100 MB each"   # the line under the drop zone
    placeholder "Click to upload files"          # the call to choose
    accept [".pdf", ".doc", ".docx"]             # extensions or MIME types
    max_file_size 100_000_000                    # bytes, default 8_000_000
    max_files 10                                 # a list only, default 10
  end
  ```

- The action receives each file as a `Plug.Upload` (`Ash.Type.File` casts
  it): read it with `Ash.Type.File.path/1`, `filename/1` and
  `content_type/1` inside the action. The file is removed after the action
  runs, so copy what you keep.
- Admin catalog only, through `AshA2ui.LiveRenderer` (it calls
  `allow_upload/3` and draws the hidden inputs). A page with its own
  `render/1` adds
  `<AshA2ui.LiveRenderer.upload_inputs uploads={@uploads} names={@ash_a2ui_upload_names} />`.
  The basic catalog draws no upload field, and the `:surfaces` take none.
- Each file is checked when it is chosen, on its own; a refused one shows
  its own error and the others stay. LiveView checks them again when they
  arrive, and a refused one refuses the submit at the field.
- The browser keeps the chosen files until the submit, by surface and
  field. A flow whose pages are separate LiveViews keeps them across a
  live navigation (`push_navigate`, a live link, within one
  `live_session`) away and back, not across a full page load. A
  successful submit forgets them.
- A flow's later page whose `carried_document` runs the action takes
  files the same way, without a form: `fields [:attachments]` on the
  `carried_document` (admin catalog 3.43, see the documents rules).
- Don't read `/form/<field>` as files: it holds descriptions
  (`[%{"id", "name", "type", "size"}]`) for drawing, and the server never
  passes it to the action.

## A line under the page's title (`description`)

- `description` puts one short line under the surface's title (admin
  catalog 3.34), and under the "Step N of M" eyebrow when there is one. The
  plain heading and a declared `page_header` draw it alike:

  ```elixir
  description "Only records in %{group}'s library.", bind: [group: {:page, :group_name}]
  description "Records of %{owner}.", bind: [owner: {:context, :account, :name}]
  ```

- The text is translated in the metadata domain with its placeholders kept.
  Each `%{name}` needs a source in `bind`, and each source a placeholder:
  `{:page, key}` (a host page value at `/page/<key>`) or `{:context,
  context, field}` (a public field of the record selected into a declared
  context, read with it into `/detail/<context>`). All compile-verified;
  one `description` per surface.
- On the wire it is the entityPage's `description`: the text, or a
  `formatString` call (`"Records of ${/detail/account/name}."`) that
  follows the values as they change. An empty value reads as nothing. A
  host swap reads it as `props.description`, or `headerModel().description`
  under a declared header. The basic catalog draws none.
- A host page value can pick the text (3.45), as `secondary_action`'s
  `label_page`/`labels` pick its words. `text` stays the one for a missing
  value or one without an entry; every text is translated and may use
  `bind`'s placeholders:

  ```elixir
  description "Check the details, then continue.",
    text_page: :start,
    texts: [blank: "Fill in the details yourself, then continue."]
  ```

  On the wire: `descriptionPagePath` (`/page/start`) and `descriptions`
  (`[{value, text}]`). The stock element follows the page value; a swap
  reads the text in force from `pageDescription(props)` (or
  `headerModel().description`).
- Not a table's `description`: that is the table card's caption.

## A page's place in a flow of pages (`flow_progress`)

- A flow whose steps are whole pages (each its own surface, with its own
  tables, documents and actions) shows where a page sits with
  `flow_progress` (admin catalog 3.23). Every page declares the same steps
  and names itself as `current`:

  ```elixir
  flow_progress do
    current :details
    label "Steps"                  # the list's accessible name; default "Progress"

    flow_step :template, label: "Choose a template"
    flow_step :source, label: "Choose a source", skip_when_page: :from_source
    flow_step :details, label: "Check details"
  end
  ```

- Steps before `current` are done, steps after it are todo. A step with
  `skip_when_page` is skipped while that host page value is set (present,
  and neither empty nor `false`): pass it with `build_surface(..., page:
  %{from_source: id})` or `page_fn` on `AshA2ui.LiveRenderer`. A change of
  the page values re-sends `/flow` with `/page`.
- The surface carries a `flowProgress` component (`flow_progress`), first
  in the entityPage body, its `steps` bound to `/flow/steps`: each
  `{name, label, state, stateLabel, number?}`, `state` one of `done`,
  `current`, `todo`, `skipped`. `number` counts the steps not skipped; a
  skipped step has none. `stateLabel` is the state in the reader's words.
  A host catalog redraws `flowProgress` as its own stepper (an ADR 0001
  swap); the stock element draws a nav over an ordered list, the current
  step marked `aria-current="step"`.
- Labels are translated in the metadata domain; the state words are the
  library's. The basic catalog draws none.
- `current` must name a step, step names are unique, and the current step
  takes no `skip_when_page` (all compile-verified).
- A flow can frame the page instead (admin catalog 3.29): `placement
  :top_bar` draws the flow progress in a bar above the header, after an
  optional `back_link`; `step_eyebrow true` draws "Step N of M" over the
  title, counting only the steps not skipped on this visit:

  ```elixir
  flow_progress do
    current :details
    placement :top_bar
    step_eyebrow true
    back_link "Back to records", href: "/records", page: :back

    flow_step :template, label: "Choose a template"
    flow_step :source, label: "Choose a source", skip_when_page: :from_source
    flow_step :details, label: "Check details"
  end
  ```

  The entityPage then carries `topBar` (`{progress: "flow_progress",
  back: {label, href?, pagePath?, live?}}`, the progress no longer among
  its children) and `eyebrow` bound to `/flow/eyebrow`. `back_link` takes
  `href`, `page` (a host page value that replaces `href` when set) and
  `live`, like a breadcrumb `crumb`; it needs `placement :top_bar` and an
  address. A host whose layout owns the top bar swaps the entityPage and
  draws `topBarModel()` there (the account controls stay the host's).
- Not a wizard: `step` entities on a `:form` split one form over one action
  on one surface. Use `flow_progress` when a step is a page of its own.
  Moving between pages is the host's (links, buttons, `push_navigate`); the
  flow progress only shows the place.

## A step's bar (`step_bar`, `select_row`)

- A page that is one step of a flow can pin its way back and its ways on
  to the bottom of the page (admin catalog 3.37): `previous` at the start,
  the `step_action`s at the end, the secondary ones first, then
  `separator` (when both kinds are there), then the primary ones:

  ```elixir
  component :table do
    fields [:name, :owner]
    row_actions [:archive]
    select_row true          # one row at a time, at /ui/selected/table
  end

  step_bar do
    separator "or"
    previous "Previous: Choose a template", href: "/records/new", live: :navigate
    step_action :blank, label: "Start blank", href: "/records/new/details"

    step_action :proceed do
      label "Proceed with selected"
      variant :primary
      selection :table        # disabled until a row is selected there
      href_field :continue_href
    end
  end
  ```

- A step action is a navigation (`href`, `page` and `live`, like a
  breadcrumb `crumb`, or `href_field`, a field of the selected row) or an
  action (`run`, one of the selection table's `row_actions`, sent as that
  row's own `"invoke"`: the server re-reads the record as the actor). Both
  `href_field` and `run` need `selection`, a `:table` declared `select_row
  true`. All compile-verified.
- An action's emphasis can follow the selection (3.44): `when_selected
  variant: :secondary, selection: :table` is the variant while that table
  has a selected row (`selection:` defaults to the action's own), and
  `until_selected :hidden` leaves a waiting action out of the bar instead
  of drawing it disabled. Only primary actions while nothing is picked
  means no separator until a row is:

  ```elixir
  step_action :blank do
    label "Start blank"
    href "/records/new/details"
    variant :primary
    when_selected variant: :secondary, selection: :table
  end

  step_action :proceed do
    label "Proceed with selected"
    variant :primary
    selection :table
    href_field :continue_href
    until_selected :hidden
  end
  ```
- `select_row` draws a "Select" button per row ("Selected" on the chosen
  one) and lets the row itself select; choosing it again clears it. The
  client keeps the whole row at `/ui/selected/<table>`. Not with
  `select_context` or `primary_action`, not on a board. A row carries
  `_step_<action>` for each `href_field` that reads it.
- On the wire: the entityPage's last child `step_bar`, a `stepBar`
  (`{label, previous?, separator?, actions}`), and the dataGrid's
  `selectRow` (`{path, label, selectedLabel}`). A host swap draws its own
  bar from `barModel()` and calls `onAction(action)`. The basic catalog
  draws neither.

## Card-style table rows

- Give a table the record-card shape (title + status badge header, labeled
  metadata grid) with the singleton `row_layout` entity:

  ```elixir
  row_layout do
    title :name
    badge :is_active
    badge_text true: "Active", false: "Inactive"
    meta [:slug, :trial_days]   # defaults to fields minus title/badge
    columns 2
  end
  ```

- `title`/`badge`/`meta` must reference the table's fields, each at most
  once (compile-verified). Row actions, prompts, `visible_when`, and the
  View/Edit controls are unchanged — they move into the card header.
- The badge binds the computed `_badge_<field>` row key (display text), not
  the raw value: declare `badge_text` for boolean/enum values you want to
  read well; unmatched values humanize. The field's own row key reads as the
  table cell does (enum values as their labels, on the initial render and
  every refresh alike).
- Give the badge a semantic tone with `badge_tones` (matched like
  `badge_text`, e.g. `badge_tones true: :success, false: :neutral`). Tones
  are `:neutral`, `:info`, `:success`, `:warning`, `:danger`, `:accent`,
  `:pending` (gold: waiting on someone) and `:gray` (inactive, distinct from
  `:neutral`);
  unmatched values are `:neutral`. Rows carry the tone at
  `_badge_tone_<field>` and the admin dataGrid's badge column binds it as
  `tonePath`. Use tones for meaning (state), not decoration.
- Explain each badge value in one line with `badge_help` (matched like
  `badge_text`, e.g. `badge_help active: "Account is currently active"`):
  the admin grid draws it as the pill's tooltip. Translated as display
  metadata; rows carry it at `_badge_help_<field>` (`""` unmatched) and the
  badge column binds it as `helpPath` (catalog 1.11).
- Without a `row_layout`, rows stay flat cell Rows — both layouts are
  byte-identical to the pre-layout encoder when undeclared, so adding one
  never breaks existing renderers.

- Admin catalog 3.87: a field that most records leave empty is left out of
  the row where it is empty, with its caption, when the table lists it in
  `hide_empty`: `hide_empty [:cancelled_by]`. A card or a list row then has
  no "Cancelled by: —"; a table's cell stays blank. A reason the row gives
  (`empty_text {:calc, name}`) is still drawn, and so is a field with a
  mark. Not the layout's `title`, and not with `display :board`,
  `:calendar`, `:timeline` or `:matrix`.

## List rows (`display :rows`)

- A record page's related lines (an order's items and prices, its
  shipments) read as a stack of rows, not a grid: `display :rows` plus a
  `row_layout`. The layout's `trailing` fields sit at the row's end,
  right-aligned (an amount, a due date); its `expand` fields show only when
  the row is opened, and declaring any makes every row a disclosure:

  ```elixir
  component :table, :items do
    label "Items"
    resource MyApp.OrderItem
    display :rows
    fields [:product_name, :delivery_window, :price, :notes]
    context_filter order_id: :order

    row_layout do
      title :product_name
      trailing [:price]
      expand [:notes]
    end
  end
  ```

- `trailing`/`expand` must reference the table's fields (compile-verified)
  and drop out of the default `meta`. `display :rows` without a
  `row_layout` does not compile.
- Admin catalog 1.12: the dataGrid carries `"layout": "rows"` and those
  columns `"placement": "trailing" | "expand"`. The stock renderer draws the
  rows, the columns that sort as buttons above them, since there is no header;
  a host's own that ignores the layout draws the grid with every column.
  The basic card has no trailing slot or disclosure: both join its
  metadata grid.
- Lines that belong to something (an order's items per warehouse) group
  with `group_by`: each run of consecutive rows sharing its value is headed
  once, with `group_subtitle` under the header and `group_icon` beside it.
  Rows are grouped as they arrive, so sort the table's read (or its query)
  by the group first:

  ```elixir
  row_layout do
    group_by :warehouse_name
    group_subtitle :warehouse_address
    group_icon "home"
    title :product_name
    trailing [:price]
  end
  ```

- A row about a file reads as a document row: its type as a `leading` code
  before the title (`"PDF"`), and a trailing link that downloads it
  (`link_url :uri` plus `download true` on the field). Admin catalog 1.15:
  the column carries `"placement": "leading"`; the basic card keeps it in its
  metadata grid.
- A line under a table's rows, in the same card ("2 versions on file"), is a
  `footer_note :field` on the table (a field of its context record, read
  like a `section_note`), with an optional `footer_link href: "#history",
  label: "All versions"`. Admin catalog only: the dataGrid's `footerNote`
  and `footerLink`, or a Row of Texts under a table that is no dataGrid (one
  with `bulk_actions`).
- `group_subtitle` and `group_icon` need a `group_by`; both fields must be
  the table's and drop out of the default `meta`. Admin catalog 1.14: their
  columns carry `"placement": "group" | "groupSubtitle"` and the dataGrid
  `groupIcon`; the basic card shows them in its metadata grid. The stock
  renderer knows `"home"` and the column icons (`AshA2ui.Column.icons/0`);
  another name draws no icon there.

## Cards (`display :cards`)

- Records that each read as a small document (an order's notes, a policy's
  terms) draw one card per row: `display :cards` plus a `row_layout`. The
  layout's `title` and `badge` head the card, its `meta` fields are
  labeled rows, and its `expand` fields fold under a disclosure named by
  `expand_label`:

  ```elixir
  component :table, :terms do
    resource MyApp.OrderTerm
    display :cards
    fields [:name, :status_text, :details, :original_text]
    context_filter order_id: :order

    row_layout do
      title :name
      badge :status_text          # a string already in words shows as written
      meta [:details]
      expand [:original_text]
      expand_label "Show original text"
    end
  end

  field :details, do: pairs(true)
  ```

- A field's `pairs true` says its value is a list of
  `%{"term" => _, "value" => _}` maps (an `{:array, :map}` calculation):
  labeled values whose labels differ per record. The renderer draws one
  labeled row per pair.
- `display :cards` without a `row_layout`, and `expand_label` without
  `expand` fields, do not compile. `expand_label` translates as metadata.
- Admin catalog 1.16: the dataGrid carries `"layout": "cards"` and
  `expandLabel`, and the pairs column `"pairs": true`. A renderer that
  ignores them draws the grid. The basic catalog draws its usual card,
  with the expand fields in its metadata grid.
- Pair reviews (admin catalog 3.10): each pair may carry its own `review`
  (a review field's shape: `state`, `page`, `href`, `quote`, `boxes`), a
  `key` (its stable address in the record) and `action` (whether it
  offers the field's action, `true` when absent). The row carries the
  normalized items at `_pairs_<field>`, bound by the column's `items`, and
  each item's review draws after its value. A `field_action` on a pairs
  field is a button per item, not per row (the column's `pairAction`): it
  runs the update for the item chosen, its key as the action's `:item`
  argument, while the record offers it (`field_action_visible`) and the
  item does (it has a key and does not say `action: false`). A review
  summary counts each item whose review waits.

  ```elixir
  component :table, :clauses do
    resource MyApp.Clause
    display :cards
    context_filter agreement_id: :agreement
    fields [:kind, :terms]
    row_layout do
      title :kind
      meta [:terms]
    end
  end

  # terms: [%{term: "Notice", value: "60 days", key: "0",
  #           review: %{state: :pending, page: 3}}, ...]
  field :terms do
    pairs true
    field_action :review_term        # an update of MyApp.Clause with an :item argument
    field_action_visible :terms_open
  end
  ```

- A pairs field's action without an `:item` argument, or one shown on a
  `:detail` card (which draws no button per item), does not compile.

## Step fields (`steps true`)

- A detail value that is a sequence of stages (an order's fulfilment:
  Placed → Packed → Shipped → Delivered) draws as a numbered stepper: a
  field whose value is a list of step maps, declared `steps true`.

  ```elixir
  # on MyApp.Order: one map per step
  calculate :fulfilment, {:array, :map}, MyApp.Order.Fulfilment do
    public? true
  end

  # [%{label: "Placed",    text: "3 Nov 2026", state: :complete},
  #  %{label: "Packed",    text: "4 Nov 2026", state: :complete},
  #  %{label: "Shipped",   text: "Not yet",    state: :current,
  #    note: "Waiting for the carrier"},
  #  %{label: "Delivered", text: "Not yet",    state: :upcoming}]

  component :detail, :fulfilment do
    context :order
    fields [:fulfilment]
  end

  field :fulfilment do
    steps true
    empty_text "Not placed yet"
  end
  ```

- Each step: `label` (required), `text` (the line under the label: a date,
  "Not yet"), `note` (a smaller line) and `state`, one of `complete`,
  `current`, `upcoming` or `overdue`. Keys and the state may be atoms or
  strings. The step's place in the list is its number.
- Bad values never fail the page: a step without a label is left out (the
  rest are numbered 1..n), a missing or unknown state reads as `upcoming`,
  a blank `text` or `note` is left out, and a value that is not a list has
  no steps (the field's `empty_text` and the card's `hide_empty` apply).
  Return the label you want shown; do not rely on the fallbacks.
- The detail data carries the normalized steps at `_steps_<field>`: each
  `{number, label, text?, note?, state, stateLabel, line}`, where
  `stateLabel` is the state in words (a library string, translated) and
  `line` the whole step as one line ("3. Shipped · Current · Not yet ·
  Waiting for the carrier").
- Admin catalog 1.17: the `fieldDisplay` binds them as `steps`; the stock
  renderer draws an ordered list with each step's number, label, state (as
  words, not only colour), text and note, and marks the current step
  `aria-current="step"`. The basic catalog draws one Text row per step
  (its `line`), so a basic-only client still shows every step.
- Steps are drawn on `:detail` cards; a table or panel shows the raw value.
  `steps` with `pairs`, a badge (`badge_text`, `badge_tones`,
  `badge_help`), `link`, `links`, `link_url` or `source` does not compile.

## Review fields (`review`)

- A detail value filled in automatically (read from a document by a person
  or a model, imported, inferred) can say so: `review` names a public
  attribute or calculation of the same resource holding the field's review.

  ```elixir
  # on MyApp.Agreement: how the fee was filled in
  calculate :fee_review, :map, {MyApp.Agreement.FieldReview, field: :fee} do
    public? true
  end

  # %{state: :pending, page: 3, href: "/files/9#page=3",
  #   quote: "Annual fee: $14,400"}

  field :fee do
    review :fee_review
  end
  ```

- A review: `state`, one of `pending` (filled in automatically, nobody has
  checked it yet), `reviewed` (a person checked it) or `missing` (looked for
  and not found), and an optional citation: `page` (a positive integer),
  `href` (an address that opens the source there) and `quote` (the words
  the value was read from). Keys and the state may be atoms or strings.
- Bad values never fail the page: `nil`, a value that is not a map, or a
  map without a known state is no review (the field draws as it would
  without one); a page that is not a positive integer, and a blank or
  non-text `href` or `quote`, are left out.
- The detail data carries the normalized review at `_review_<field>`:
  `{state, stateLabel, page?, pageLabel?, href?, quote?}`, where
  `stateLabel` is the state in words ("Not reviewed", "Reviewed", "Not found
  in the document") and `pageLabel` the page tag ("p. 3"), both library
  strings, translated. `nil` when the field has none.
- Admin catalog 3.1: the `fieldDisplay` binds it as `review`; the stock
  renderer highlights a pending value and writes the state out as a badge
  beside the page tag, a link when there is an `href`, with the quote as
  its tooltip. The basic catalog draws the value alone.
- Admin catalog 3.3: a table drawing a review field carries each row's
  review at the same `_review_<field>` key (`nil` for a row with none), and
  the `dataGrid` column binds it as `review` (`{path: "_review_<field>"}`,
  row-relative). A field folded into another column as its `subtitle`
  rides on that column's subtitle as `reviewPath`. Row layout fields
  (`title`, `trailing`, `expand`, ...) are columns, so they carry it too.
  The stock renderer draws it in the cell as on a detail card. The review
  is computed per row, so its `href` can point at that row's source:

  ```elixir
  # on MyApp.AgreementLine: how this line's price was filled in
  calculate :price_review, :map, {MyApp.AgreementLine.FieldReview, field: :price} do
    public? true
  end

  component :table, :lines do
    resource MyApp.AgreementLine
    fields [:service, :period, :price]
    column :service, do: subtitle(:period)   # the period's review: reviewPath
  end

  field :price, do: review(:price_review)
  field :period, do: review(:period_review)
  ```

- `review` naming anything but a public attribute, calculation or aggregate
  of the resource does not compile, and neither does a review field drawn
  in a table whose resource lacks the named field. Whether a person may
  mark a value reviewed is the host's action and policy, not this option.

## Whether a value is a fact: `mark`

```elixir
field :score do
  mark {:calc, :score_mark}      # each record's own, a public field of it
end

field :suggested_owner do
  mark :proposed                 # the same for every record
end

component :table do
  fields [:name, :score]
  row_layout do
    title :name
    mark {:calc, :name_mark}     # the title's
  end
end
```

- The marks are `:proposed` (a suggestion), `:observed` (a source recorded it,
  nobody has accepted it), `:admitted` (accepted), `:authorized` (a grant, or
  an effect that may run), `:unknown`, `:conflicting` (its sources disagree,
  and nobody has settled it) and `:stale` (was accepted, and something it
  rests on has changed). A calculation returns one as an atom or
  as text. See `AshA2ui.Mark`.
- It **fails towards `:unknown`**, and nothing needs to be written for that: a
  record with no mark or another word, a mark or a value the reader may not
  see, a mark computed from a field they may not see, an empty value under a
  mark declared for every record, a change that is not saved.
- A module calculation that returns a mark names the fields it reads in
  `load/3`. Without that the library cannot tell that it reads a hidden one.
- It is drawn in tables, on `:detail` cards and in the record panel (admin
  catalog 3.62: an outline or a pattern and a word; basic: the word beside
  the value), and in a `:matrix` through `cell_mark` and the others. Not in an
  alert, a cell edited in its row, a value
  folded by a `column`, or a group's header: that does not compile.
- `mark :authorized` compiles only on a resource that declares `effects`.
- A calculation returns `:none` (3.77) for a value that needs no mark, such as
  the rows of a list that are not stale. It is drawn without one. `nil` is not
  `:none`.

Do not:

- ❌ Return `:none` because nothing is known, or for an error. That is `nil`.
- ❌ Return `:admitted` from a calculation as its default, or for an error.
  Return `nil`.
- ❌ Use `:observed` for "probably right", or count observed values with the
  admitted ones. A source recorded them, and that is all.
- ❌ Compute a mark from a related record's hidden field. Give the mark a field
  policy of its own if its readers may know it.
- ❌ Return `:unknown` for a value whose sources disagree, or `:conflicting` for
  one nobody checked. The first needs a decision, the second a look.
- ❌ Say a mark in a badge or a tone instead. Those carry the domain's words.

### What the evidence for it comes to: `evidence`

```elixir
field :income do
  evidence {:calc, :income_evidence}
end
```

- In place of `mark`, on a `field` or a `row_layout`, where the value rests on
  evidence. Both on one value do not compile. Admin catalog 3.63.
- The state decides the mark: `:observed` is observed, `:inferred` and
  `:submitted` proposed, `:accepted` and `:established` admitted, `:unverified`
  unknown, `:conflicting` conflicting, `:stale` stale. See `AshA2ui.Evidence`.
- It fails towards `:unknown` exactly as a mark does. `:unverified` is a
  finding ("we looked, and it does not establish the claim"), so return `nil`,
  not `:unverified`, when nothing is known.
- `:none` draws the record's value without a mark, as the calculation of a `mark` does,
  for the rows of a list that need none. It has to be said: `nil` is unknown.
- ❌ Return `:none` because there is no evidence. That is `nil`.
- ❌ Return `:accepted` because an item exists. An item nobody reviewed is
  `:submitted`.

### A yes or a no, and a word of your own: `sign` and `mark_words`

```elixir
field :dated do
  sign :yes_no                        # a boolean: a tick or a cross, with its word
end

field :decided_by do
  sign {:calc, :confirmed}            # a value that tells of a yes or a no
  mark {:calc, :decided_by_mark}
  mark_words admitted: [yes: "Confirmed", no: "Rejected"], proposed: "Rule"
end
```

- `name` in `{:calc, name}` is a public boolean of the same record. `nil`, and one
  the reader may not see, is "Not known" and never a no. Admin catalog 3.76. See
  `AshA2ui.Sign`.
- `mark_words` are by mark, or by state where the field has `evidence`. A pair
  needs a `sign`. Literal text, translated in the metadata domain.
- A word stands alone over an admitted or authorized value only. Elsewhere it
  follows the mark's: "Proposed: Rule". So write what is left to say ("Rule"), and
  not "Proposed by rule".
- A title of a `row_layout` that needs either declares its `mark` on the `field`.
- `mark_place :beside` in a `row_layout` (admin catalog 3.81) draws the title's mark
  beside it, as its sign, with the word as its name and its tooltip. Use it where a
  mark is the exception in a list. Where most rows have one, keep the words.
- A field with a `sign` is not edited in its place.
- ❌ Turn a yes or a no into text to show it in words. Keep the boolean, and give
  it a `sign`.
- ❌ Give a mark the word of another one. What the library recognises does not
  compile, and the rest misleads your readers.

### A value that does not apply: `empty_text {:calc, name}`

```elixir
field :visited_at do
  empty_text {:calc, :why_no_visit}   # "Does not apply", or nil where it is missing
end
```

- `empty_text "Not stated"` says the same of every record. With `{:calc, name}` each
  record says it, through a public text of its own. Admin catalog 3.82: on cards, in
  rows and in table cells; basic: a blank.
- Return `nil` where you do not know why there is no value. It is then drawn as
  missing: a dash in a table, a blank on a card.
- The words are not translated by the library. Return them in the reader's language.
- ❌ Write "Does not apply" into the field itself. A filter, a sort and an export
  would take it for a value.

### How much: `assurance` and `disagreement`

```elixir
field :income do
  mark {:calc, :income_mark}
  assurance {:calc, :income_assurance}          # 0 to 5, the steps it passed
  disagreement {:calc, :income_disagreement}    # 0.0 to 1.0
end
```

- Each reads a public field of the record, and goes where `mark` goes, with one
  or without. Admin catalog 3.64: five ticks and a split bar, each with its
  words; basic: the words. See `AshA2ui.Gauge`.
- Return `nil` for "not measured". That, a number out of its range and one the
  reader may not see are drawn as not known. `0` says "none of the five" and
  `0.0` "the sources agree".
- They do not change the mark.
- `gauges :foot` in a `row_layout` (3.77) draws those of the title at the foot of
  the row or card, as wide as it is, so that rows can be compared.
- `assurance_steps ["Read", "Parsed", "Property", "Proved", "Signed"]` on the field
  names the five steps, in order: "3 of 5: Property". Exactly five, or none. The
  `assurance` is then the field's, also where it is the title of a `row_layout`.
- `disagreement_empty_text {:calc, :why_no_split}` and `assurance_empty_text` say why a
  record has no number, through a public text of its own: "Disagreement: not known. No
  candidates yet". "Not known" stays, so write only the reason, in the reader's language.
  `nil` for no reason. On the `field` that declares the number, also where it is the title
  of a `row_layout`. It is not given for a number that is there, or may not be seen.
- ❌ Scale a percentage or a count of your own into `assurance`. It is five
  steps that the value passes in order.

### What each source says: `claims`

```elixir
field :rent do
  evidence {:calc, :rent_evidence}    # or mark {:calc, :name}
  claims {:calc, :rent_claims}        # [%{value:, source:, at:} | :withheld]
end
```

- Drawn in the place of the value while its evidence, or its mark, is `:conflicting`,
  and not at all in any other state. The record's own value is not sent then, in
  either catalog. Admin catalog 3.71: the count inside the mark, and each claim under
  it; a table has the count; basic: the words. See `AshA2ui.Claims`.
- Return `:withheld` for each claim that the reader may not read. A policy that filters
  it away leaves nothing to count, so the calculation compares with how many there are
  (`authorize?: false`, ids only). The moduledoc has one that does.
- The list is in the order to show. No claim is drawn as the likely one.
- Not on a field that is edited in its place, has a badge, a link, `steps`, `pairs` or a
  `meter`, nor as the title or the badge of a `row_layout` or the cell of a `:matrix`:
  it does not compile. Settle a conflict with an action.
- A form edits the stored value, and a CSV export has it, as without `claims`.
- ❌ Leave a claim out because the reader may not read it. They would take the rest for
  all there is.
- ❌ Put the claim you trust first, or write "likely" in its source. Settle the value
  with an action, and return another state.

### A number against its limit: `meter`

```elixir
field :spent do
  meter maximum: {:calc, :budget},       # a public field of the record
        unlimited: {:calc, :uncapped},   # optional: true where there is no limit
        tone: {:calc, :budget_tone}      # optional: a badge tone, or the field that names one
end
```

- For a budget, a quota or an allowance: how much of a limit a value is. Admin
  catalog 3.67: a bar under the value, with words; basic: the words.
- Both are numbers: integers, floats or decimals. Give an amount with a currency a
  calculation that returns its number.
- A `nil` limit is "not known". Only `unlimited` says that there is none, and a record
  that says so and has a limit is not known either.
- Over the limit is said in words and by the bar, whatever the `tone`.
- Not in a `:matrix`, an alert, a `column` that folds the field or a cell that is edited.
- ❌ Compute the share yourself and declare it as the value. Declare what was spent.
- ❌ `tone: :danger` to say that it is over. The meter says it.

## Field actions (`field_action`)

- A button beside one detail value, running an update action on the
  card's record for that field (mark this value reviewed, flag it, ask
  about it). `field_action` names the update action; a `:field` argument,
  when it declares one, receives the field's name as a string (an action
  that marks the whole record declares none).
  `field_action_visible` names a boolean attribute or calculation saying
  per record whether the button is offered (omit it to always offer it).

  ```elixir
  # on MyApp.Agreement
  update :review_field do
    argument :field, :atom, allow_nil?: false, constraints: [one_of: [:fee, :term]]
    change MyApp.Agreement.RecordFieldReview
  end

  calculate :fee_reviewable, :boolean, MyApp.Agreement.FieldReviewable do
    public? true
  end

  # on the surface
  field :fee do
    review :fee_review
    field_action :review_field
    field_action_visible :fee_reviewable
  end

  action :review_field do
    label "Mark as reviewed"
    icon "check"
    refreshes []
  end
  ```

- The `action` entity of the same name gives the button its `label`, an
  optional `icon` (a renderer may draw the button as that icon, the label
  becoming its accessible name and tooltip) and the tables it `refreshes`
  (every table when omitted; `[]` for none). Its `visible_when` gates row
  actions only: a field action's gate is `field_action_visible`.
- Admin catalog 3.2: the `fieldDisplay` carries `action` (`{label, action:
  "field_action", context, icon?}`, the rowActions entry shape) and
  `actionVisible` (`/detail/<context>/_action_<field>`). The detail data
  carries `_action_<field>` (true or false) for every field action. The
  basic catalog draws no button.
- The `field_action` ashAction sends the card and the field, never the
  action: the server finds the action in the field's declaration, re-reads
  the record through the card's context as the actor, refuses it unless
  `field_action_visible` holds, runs the update as the actor and re-sends
  the card's record (`/detail/<context>`). Authorization is the action's
  own policies.
- In a table (catalog 3.9) the same declaration puts the button in each
  row, beside the value, for an action on the row's record: one check per
  line, say, that marks every value on it reviewed. The column carries
  `action` and a row-relative `actionVisible` (`_action_<field>`), each row
  its `_action_<field>`. The server re-reads the row through the table's
  own read and context filters, so a row the table would not show is
  refused, and after the update refreshes the action's `refreshes` tables
  and re-sends the records of the contexts the table is filtered by (their
  review summaries count its rows).

  ```elixir
  component :table, :lines do
    resource MyApp.OrderLine
    context_filter order_id: :order
    fields [:service, :price]
  end

  field :price do
    review :price_review
    field_action :review_line      # an update of MyApp.OrderLine, no :field argument
    field_action_visible :review_open
  end

  action :review_line do
    label "Mark as reviewed"
    icon "check"
    refreshes [:lines]
  end
  ```

- A `field_action` that is not an update action of the record of every
  card or table drawing the field, or a `field_action_visible` that is not
  a public field of that record, does not compile.


## Editing a record in place (`editable` on a `:detail`, `save_bar`)

- A detail card's values a person corrects where they read them (admin
  catalog 3.11). `editable` on the `:detail` lists the fields, the update
  action the save runs (default: the context resource's primary update)
  and `visible`, a boolean field of the record gating it. A field shown as
  a display calculation names the attribute it edits with `edit`. A
  `save_bar` saves every change on the surface at once; a surface with an
  editable card must declare one.

  ```elixir
  component :detail, :terms do
    context :agreement
    fields [:name, :fee_text, :payment_term]

    editable do
      fields [:name, :fee_text, :payment_term]
      update_action :correct
      visible :correctable
    end
  end

  field :fee_text do
    label "Fee"
    edit :fee            # the attribute behind the formatted value
    review :fee_review
  end

  save_bar do
    context :agreement
    message "You have unsaved changes"
    message_waiting "Reviewing extracted details"
    status "%{count} pending review"
    status_one "1 pending review"
    saved_message "Changes saved."
    edit_reviews true     # :correct records a review of what it changes

    confirm do
      title "Save with %{count} fields not reviewed?"
      title_one "Save with 1 field not reviewed?"
      save_label "Save progress"
      then_label "Save and mark reviewed"
      then_action :review
      then_visible :review_open
      then_saved_message "Changes saved and marked as reviewed."
    end
  end
  ```

- Choosing or focusing an editable value opens its input (text, a number,
  a date, or a choice of an atom's `one_of`/enum values, from the edited
  attribute's type). Enter or leaving it keeps a change; Escape drops it.
  Nothing is written: the change waits at `/ui/edits/<card>/values/<field>`
  until Save. A refresh of the whole data model keeps the changes.
- The bar shows while a change waits. It counts the fields under review
  (`review` fields of the bar's context) still pending or missing, leaving
  out edited ones with `edit_reviews`. Discard drops every change. Save
  sends `save_changes`; with a `confirm` and fields still waiting it asks
  first (Cancel / `save_label` / `then_label`). `then_when_clear` runs the
  `then_action` without asking once nothing waits.
- `show_while_waiting` (admin catalog 3.14) keeps the bar up for the whole
  review: it also shows while fields under review wait, before anything
  changed, with `message_waiting`, the `status` tag and Save (Discard only
  once a change waits). `true` shows it on every record; a field of the
  bar's record (`show_while_waiting :correctable`) shows it where that is
  `true`, so a reader who cannot save never sees it. Save with no change
  opens the `confirm`; its `save_label` then sends nothing (there is
  nothing to write) and its `then_label` runs the `then_action` alone. The
  bar goes once nothing waits and nothing changed.
- The rows of the context's tables count with its fields (admin catalog
  3.16), the ones a `review_summary` counts: a table filtered by the
  context alone, each row waiting once. The server carries them on the
  bar's record at `_review_rows` (`%{"waiting" => n}`), refreshed with the
  record, so a row's ✓ counts down and the bar stays until the last line
  is checked.
- `status_reviewed` / `status_reviewed_one` (admin catalog 3.17) add a
  second tag after `status`, counting the fields reviewed so far: review
  state `reviewed` (a checked value, a saved correction) and, with
  `edit_reviews`, a waiting field with an unsaved change, and the table
  rows reviewed (`_review_rows`' `"reviewed"`). It shows while the review
  is open (a field on the record is still pending or missing, or a row
  waits) and at least one is reviewed: hidden at zero, and hidden once
  every review is saved, so a later correction shows no tag. The stock bar
  draws it in the success tone; a swap reads `saveBarState(props)
  .statusReviewed` (and `.reviewed`, the count).
- The server re-reads each card's record through its context as the actor,
  refuses it unless `visible` holds, and runs each card's `update_action`
  with only the changed fields, cast to their attributes, in one
  transaction (on a data layer with transactions), then the `then_action`
  on the bar's record. A refusal saves nothing, keeps the changes, puts
  each field's error at its input (`/ui/edit_errors/<card>/<field>`) and
  says the rest as the outcome. Authorization is the actions' own policies.
- `update_action_when` (detail cards only) saves some records through
  another update action: `update_action_when imported_editable: :edit`
  pairs a boolean field of the record with an update action. On a record
  where a pair's field is `true` (the first that is wins) the card offers
  editing whatever `visible` says, and the save runs that pair's action
  instead of `update_action`, with the values cast against it and its own
  validations, changes and policies. Only the editable fields that action
  accepts open as inputs there: each other field gets its own flag
  (`_editable_<card>_<field>`), and a save naming it is refused. A record
  on which no pair holds and `visible` does not is read-only. Use it when
  one card shows records two different writes own, such as records
  imported from another system that are edited through the action that
  writes back to it, beside records corrected in place.

  ```elixir
  editable do
    fields [:name, :value, :summary]
    update_action :correct
    visible :correctable
    update_action_when imported_editable: :edit   # :edit takes :name and :value
  end
  ```

- A value kept on a related record is edited through its relationship:
  `edit [:term, :ends_on]` names an attribute of the record a `belongs_to`
  or `has_one` leads to. The input starts from, and is typed by, that
  attribute (empty while there is no related record). A save sends it as
  the relationship's argument, the map `manage_relationship` takes, with
  the related record's primary key; the card's update action passes it on
  to an action of the related record, which keeps its own validations,
  changes and policies:

  ```elixir
  # the card's resource
  update :correct do
    argument :term, :map
    change manage_relationship(:term, on_match: {:update, :correct},
             on_no_match: :error, on_missing: :ignore, on_lookup: :ignore)
  end

  # the surface
  field :term_ends_text do
    label "Ends"
    edit [:term, :ends_on]   # sent as %{"term" => %{"id" => ..., "ends_on" => ...}}
  end
  ```

  The related record's errors land at the field's input too.
- A value worked out from editable ones follows the unsaved changes with
  `recalculate true` on its field (admin catalog 3.15): a notice date from
  an end date and a notice period, a yearly amount from a monthly one.
  Whenever the changes change, the bar sends `preview_changes`; the server
  runs each card's `update_action` with them as a save would (its changes,
  validations and the related records' actions), reads the recalculated
  fields with the record, and rolls the transaction back. The cards draw
  the result from `/ui/preview/<context>/<field>`; Discard and a save clear
  it. Nothing is written and nothing is notified, and the browser never
  computes a value. An update the action refuses shows the stored values
  (Save reports why).

  ```elixir
  field :notice_by_text do
    label "Notice by"
    note "Calculated"
    recalculate true   # on any :detail card of a context with an editable card
  end
  ```

  The context's resource needs a data layer with transactions (Postgres,
  Mnesia; not ETS), and a recalculated field may not be an editable one.
- The `editable` fields (through their `edit` attribute) must be accepted
  by the update action (for `[relationship, attribute]`: a to-one
  relationship, an attribute of its destination, and an argument named
  after the relationship), `visible` and `then_visible` must be fields of
  the record and `then_action` an update action of it, or the surface does
  not compile. The basic catalog draws the card read-only and no bar.

## Record pages (`page_header`, `section_nav`, `lead`, `alert`)

- A surface that is a whole record page declares the page around its
  sections too, so the host writes no header, banner or nav of its own
  (admin catalog 3.5). Everything reads the record selected into a
  context, by field name:

  ```elixir
  page_header do
    context :order
    title :name
    eyebrow "Order"              # the kind of record, small, over the title
    crumb "Orders", href: "/orders", page: :back, live: :navigate   # /page/back replaces href

    tag :status_text do
      tone :status_tone          # info success warning danger neutral pending accent gray
      help_field :status_help
    end

    meta :summary

    header_action :approve do
      run :approve               # an update action of the record, run with no input
      visible :awaiting_approval?
      variant :primary
    end

    header_action :invoice do
      label "Open invoice"
      href :invoice_url          # no address, no button
    end
  end

  section_nav do
    nav_item :details, label: "Overview", anchor: "overview"
    nav_item :lines, label: "Items", anchor: "items"
  end

  component :detail, :on_hold do
    context :order
    lead true                    # full width under the header, beside no nav
    visible :on_hold?

    alert do
      variant :warning
      title "This order is on hold"
      message :hold_note
      link_href :hold_href       # "#items" goes to a section
      link_label :hold_link
    end
  end
  ```

- Header items and buttons are words the host computes (a calculation per
  value, translated by the host); the tag's `tone` is a field holding one
  of the tone names. An empty value hides its item.
- A `header_action` with `run` is offered while its `visible` field is
  `true`, the `visible_when` of the `action` it runs holds on the record,
  and `Ash.can?/3` lets the person run it (`maybe_is: false`); the
  record carries the result at `_header_action_<name>`. `visible_when` is
  the way to say it in a composed surface, whose spec names no field of
  the host's: the host's `action` entity says it once for the row, the
  header and the pinned acts. Choosing it sends
  the `page_action` ashAction, which re-reads the record through the
  context, re-checks both and runs the action as the person, then re-sends
  `/detail/<context>`. A host that reloads its page afterwards catches that
  message in its own `handle_event("a2ui:message", ...)`. A pinned (`as_of`)
  surface offers none.
- A `header_action` whose `run` action needs input asks for it first
  (admin catalog 3.91): declare `prompt_fields` on that action's `action`
  entity, as for a row action. The button opens the grid's prompt dialog,
  pre-filled from the header's record (`prompt` with `"place" =>
  "page_header"`), and Confirm sends the button's `prompt.confirm`: its
  `page_action` with the values, which are filtered to the prompt fields and
  cast as an `invoke`'s. The same checks run first, and a value the action
  refuses stays in the dialog under its field. The button's own `action`
  carries no values. See "Prompts" in [actions](actions.md).

  ```elixir
  header_action :dismiss do
    run :dismiss                 # takes a `reason` argument
    visible :planned?
  end

  action :dismiss do
    prompt_fields [:reason]
  end
  ```
- `inputs digest: :shown_digest` sends arguments of the `run` action, each
  from a public field of the record as the page shows it, when the button is
  pressed. Use it where an action must refuse a record that changed since the
  person saw it: an approval that binds what it approves, a signature, a
  version check. The page reads the field with the record and redraws it with
  everything else, so the value sent is the one beside the words the person
  read. The action compares it with the record as it is, and its refusal is
  shown in its own words. A value the client does not send is not sent, and
  the client cannot send an argument the button does not declare.

  ```elixir
  act :approve do
    run :approve
    inputs digest: :shown_digest   # an argument of :approve, a public field of the record
    variant :primary
  end
  ```

  - ❌ Compute the value in the action instead. It would bind what the record
    is when the action runs, not what was shown.
  - ❌ Treat the value as proof. The client sends it: the action checks it
    against the record, and its policies decide who may run it.
- A button with both `inputs` and a prompt reads its `inputs` when it is
  pressed, as one without does, and keeps them while its dialog is open:
  Confirm sends what the person saw when they opened it. A value of the prompt
  never replaces one of its `inputs`.
- A button that refuses, removes or stops is drawn red with `tone :danger`,
  declared on the `action` it runs. A link, which runs none, declares it on the
  `header_action` or `step_action` itself. See "Tone" in
  [actions](actions.md).
- `live: :navigate` (or `:patch`) on a `crumb` makes it a live link
  (catalog 3.7): the `AshA2ui` hook follows a plain click inside the
  LiveView (`push_navigate` / `push_patch` semantics), which a link drawn
  in the surface's shadow DOM cannot get from `data-phx-link`. A modified
  click and a page without the hook follow `href` normally. A host
  `renderHeader` override puts `data-a2ui-live={crumb.live}` on the
  element whose `href` holds the address.
- `/page` holds the host page's values: `build_surface(..., page: %{back:
  url})`, or `page_fn: fn socket -> %{back: ...} end` on
  `AshA2ui.LiveRenderer`, which pushes a change once the surface is built.
- `nav_item` names the first component of a `section`; its section wrapper
  (`section_<component>`) is the target. The nav scrolls a section to the
  nav's line, outlines it for three seconds, marks the section in view, and
  goes to `#<anchor>` from any link on the page or the address on arrival,
  waiting for the section however long the surface takes.
- `lead` is for `:detail` components outside any `section`; `visible` gates
  lead components only. `alert` draws a `:detail` as an `alertBanner`; the
  basic catalog draws it as a card with its title and message.
- `variant` is `:info` (default), `:success`, `:warning`, `:danger`,
  `:neutral` or `:ai` (catalog 3.32): content filled in for the person,
  values they should check. The stock admin catalog draws `:ai` as `:info`
  (`data-variant="ai"` on the alert, for a host stylesheet); a host that
  swaps `alertBanner` draws its own icon and colour.
- A review banner sums up a record's `review` fields with `review_summary`
  on an alert (catalog 3.6): the count still waiting (`pending` or
  `missing`) and a link to the first in declaration order, to its card's
  section (the nav's anchor, else `#section_<component>`), or to
  `fallback_href` once none waits. The alert's `message` stays the host's
  words; the alert declares no link of its own. A table filtered by the
  same context alone (every `context_filter` entry names it) counts too
  (3.9): each row with a review field waiting, once, read through the
  table's read action as the reader, in its `default_sort`.

  ```elixir
  component :detail, :to_review do
    context :order
    lead true
    visible :to_review?

    alert do
      variant :warning
      title "Check what was read"
      message :review_note
    end

    review_summary do
      link_label "Go to the first field to check"
      fallback_href "#notes"
      fallback_label "Go to notes"
    end
  end
  ```

- A link inside the alert's sentence (catalog 3.42): declare `message` as
  the text, with a `%{link}` placeholder, and a `message_link` whose `label`
  and `href` are fields of the record. The text translates as one pattern,
  the placeholder kept. The stock alert draws the link inline (`new_tab`
  opens a new tab); a record with no address leaves the words plain, and a
  `javascript:`/`vbscript:`/`data:` address is never followed. A host that
  swaps `alertBanner` gets `messageLink` `{before, label, href, newTab?,
  after}`. The alert's own `link_href`/`link_label` button is separate.

  ```elixir
  alert do
    variant :ai
    title "These values were filled in for you"
    message "Filled in from the %{link} request."

    message_link do
      label :request_title
      href :request_url
      new_tab true
    end
  end
  ```

- A header field, a nav entry that does not start a section, a `run` that is
  not an update action, a button with both or neither of `run` and `href`,
  a lead component with a `section`, or a `message_link` without a message
  text naming `%{link}` exactly once (or such a text without one) does not
  compile.

## Table card headers (`heading`, `description`)

- A table that sits in a card of its own on a record page takes a card
  header and a one-line caption above its rows. Several tables can share
  one page `section` heading and each still name its own card:

  ```elixir
  component :table, :lines do
    section "Order"
    heading "Order lines"
    description "Each line on this order, newest first."
    resource MyApp.OrderLine
    fields [:product_name, :quantity, :price]
    context_filter order_id: :order
  end

  component :table, :shipments do
    section "Order"
    heading "Shipments"
    resource MyApp.Shipment
    fields [:carrier, :shipped_on]
    context_filter order_id: :order
  end
  ```

- `heading` is not `label`. `label` names the table's section (the
  heading over a table on multi-table surfaces) and the collection's
  accessible name; `heading` is drawn only where declared, inside the
  table's card. Use `heading` for the card's own header.
- Both are static text, translated in the metadata domain. For a line that
  reads from the record (a count, a date), use a `section_note` or a
  `footer_note` instead.
- Admin catalog 1.18: the dataGrid carries `heading` and `description`
  only when declared. The stock renderer draws the grid as one card, the
  header on top and the caption muted under it, in every layout (table,
  rows, cards) and above the empty state when there are no rows. The basic
  catalog draws a level-3 Markdown heading Text and a caption Text just
  before the table.
- Tables only, and not on a board (a lane has no card): elsewhere they do
  not compile.

## Optional tables (`hide_when_empty`)

- A table that is one optional part of a page (a record's attachments, its
  notes) can leave the page while it has no rows, instead of showing its
  empty state:

  ```elixir
  component :table, :attachments do
    heading "Attachments"
    hide_when_empty true
    resource MyApp.Attachment
    fields [:file_name, :size]
    context_filter record_id: :record
  end
  ```

- Everything the table puts on the page leaves with it: its `heading` and
  `description`, the basic catalog's heading from `label`, its empty state,
  pagination and create button. It comes back when a re-read (a context
  selection, a refresh after an action) returns rows. A `section` heading
  the table shares with other components stays.
- On the wire the table's root children sit in a zero-or-one `List`
  (`table_gate<suffix>`) over the `_rows_visible<suffix>` sentinel
  (`[{"id": "on"}]` while there are rows, `[]` while there are none),
  written with every records rewrite beside `_empty_visible`. Only basic
  components, so every catalog and swap draws it; no catalog change.
- Tables only, and not with `display :board` or `:calendar`, a `sections`
  block, or a `query` with search, filters or presets: a search with no
  results would hide its own box. Those do not compile.

## Table columns

- A `column` entity on a `:table` says how the admin data grid draws one
  field's cell beyond its value: `subtitle` (a second line), `icon` (a
  leading icon picked per row through `icon_names`, with `icon_tones` and
  `icon_labels`), `tag` (a status tag after the value, 3.38, below), `more`
  (a count field; 2 or more adds "+N more") and
  `detail` (a line under the value, its text per value in `detail_text`,
  `{date}` filled from `detail_date`, after an optional icon per value in
  `detail_icon_names` / `detail_icon_tones`):

  ```elixir
  column :title do
    subtitle :assignee_name
    icon :priority
    icon_names high: :alert, low: :check
    icon_tones high: :danger, low: :success
  end

  column :status do
    detail :status_detail
    detail_date :due_on
    detail_text overdue: "Overdue since {date}"
    detail_icon_names overdue: :alert
    detail_icon_tones overdue: :danger
  end
  ```

- Every field a column reads from must be a table field: rows carry it, and
  the grid draws it inside the column instead of as a column of its own. A
  field a column reads from cannot be a column itself.
- Icons come from a small generic vocabulary (`AshA2ui.Column.icons/0`:
  `:check`, `:x`, `:user_check`, `:user_x`, `:alert`, `:clock`, `:info`,
  `:refresh`, `:extend`, the file icons `:file`, `:file_pdf`,
  `:file_doc`, `:file_image`, `:chevron_right`, and `:eye`);
  each renderer maps the names onto its own icons. Give every meaningful
  icon an `icon_labels` entry — it is the icon's accessible name.
- The icon is chosen per row from the `icon` field's value, so a list of
  files marks each one by its kind: map every kind the field can hold
  (a value without an entry gets no icon, so give the catch-all kind
  `:file`). Values are matched by name, atoms or strings alike:

  ```elixir
  column :file_name do
    icon :file_kind
    icon_names pdf: :file_pdf, doc: :file_doc, docx: :file_doc,
               png: :file_image, jpg: :file_image, other: :file
    icon_labels pdf: "PDF", doc: "Word document", docx: "Word document",
                png: "Image", jpg: "Image", other: "File"
  end
  ```
- Rows carry the computed parts at reserved keys: `_icon_<column>`,
  `_icon_tone_<column>`, `_icon_label_<column>`, `_detail_<column>`, and
  with detail icons `_detail_icon_<column>` and `_detail_icon_tone_<column>`
  (`""` when the row's value has none). A detail icon is decorative: the
  line's text carries the meaning.
- Only the admin data grid draws these hints (catalog 1.8); a renderer that
  ignores them draws the plain value, and the basic composition keeps
  showing the folded fields as cells.
- Catalog 1.10 adds, all optional and admin-only:
  - `help_title` + `help` — header help behind an info mark; paragraphs
    split on blank lines, a line `**Term** — text` is a definition. The
    column carries `"help": {"title", "body"}`.
  - `detail_help :field` — a field explaining the detail line, drawn as an
    info mark with a tooltip; rows carry it at `_detail_help_<column>` and
    the column's `detail` at `helpPath`. Needs `detail`.
  - `sort_by :field` — the header sorts by another field (a module
    calculation shown, a stored copy sorted). It must be in the query's
    `sortable`; the column carries `"sortField"`.
  - `width 320` — a fixed width in px (`"width"`); `primary_action` takes
    `width` too (`rowClick.width`).
  - `more_values :field` (a `list` aggregate) and `more_noun "warehouses"`
    — every value behind "+N more", as strings at `_more_values_<column>`
    (`more.valuesPath`), and the noun for their caption (`"moreNoun"`).
    Needs `more`.
- Catalog 1.11 adds, all optional and admin-only:
  - `caption :field` + `caption_text "Created {date}"` — a third line under
    the value and its subtitle (an order's placed date under its customer).
    `{date}` is the field's value formatted as a date in the reader's locale,
    `{value}` the value as is; without `caption_text` the line is the value.
    The field is folded like `subtitle`; the column carries
    `"caption": {"path", "text"}`. `caption_text` needs `caption`.
  - `sort_first :desc` — the header's first click sorts descending (a date
    read newest first). The column carries `"sortFirst": "desc"`.
  - On the badge column, `badge_help` (on the `row_layout`, see above).
- Catalog 3.38 adds `tag :field` — another field's value drawn as a status
  tag after the column's text, so a title column carries its record's
  status ("Snow clearing · Awarded") instead of a column of its own:

  ```elixir
  column :title do
    tag :status
    tag_labels awarded: "Awarded", open: "Open"
    tag_tones awarded: :success, open: :info
  end
  ```

  `tag_labels` gives the words per value (translated in the metadata
  domain; default the humanized value), `tag_tones` the colour per value
  from the badge tones (default `:neutral`). A `nil` or `""` value draws no
  tag. The field is folded into the column like `subtitle`; rows carry
  `_tag_<column>` and `_tag_tone_<column>`, and the column
  `"tag": {"path", "tonePath"}` (`tonePath` only with `tag_tones`).
  `tag_labels`/`tag_tones` need `tag`. Admin-only, like the other column
  hints.
- `column_order :fields` on a table with a `row_layout` orders the admin
  grid's columns as the component's `fields` (default `:layout`: title,
  badge, meta). The badge column keeps its `badge_text`/`badge_tones`
  wherever it lands.

## Primary action (admin dataGrid)

- `primary_action` on a `:table` draws the row click (the
  `select_context` selection, else View) as one button per row, in a final
  column. Use it when the list's last column reads differently per row but
  always opens the record ("Review", "Approve", "View"):

  ```elixir
  primary_action do
    label_from :next_step
    labels review: "Review", approve: "Approve"
    variants review: :primary, approve: :default
    variant :borderless
  end
  ```

- `label_from` is any public attribute, calculation or aggregate; it is
  loaded for the table without becoming a column. Values with no
  `labels`/`variants` entry get `label` (default: the row click's own
  label) and `variant` (default `:default`). Variants are the A2UI
  Button's: `:default`, `:primary`, `:borderless`.
- Rows carry `_primary_label` and `_primary_variant`; the grid's
  `rowClick` gains `labelPath`, `variantPath` and `inline: true`, and the
  row action the row click mirrors (View, or the `select_context` entry)
  leaves `rowActions`, so the row shows that action once. The
  button dispatches exactly what the row click does: never use it for an
  action that does something else (declare a row action with
  `visible_when` instead).
- The table needs a row click: a `select_context`, or a `:form` on the
  surface with the table over the surface's own resource (verified).
- `icon` (catalog 3.35) draws an icon from the column icon vocabulary in
  the button beside its label, `icon_position :leading` (default) or
  `:trailing`: a trailing `:chevron_right` on a "Select" that moves on to
  the next step. It is decorative; the label stays the button's name.
  `rowClick` gains `icon` and `iconPosition`.

  ```elixir
  primary_action do
    label "Select"
    icon :chevron_right
    icon_position :trailing
  end
  ```

- `icons` (catalog 3.46) picks the icon per `label_from` value, matched
  like `labels` and `variants`: a name, or `nil` for no icon on those rows.
  `icon` stays the one for values without an entry; `icon_position`
  places it on every row. Rows carry `_primary_icon` (`""` for none) and
  `rowClick` gains `iconPath`.

  ```elixir
  primary_action do
    label_from :choice
    labels current: "Selected"
    variants current: :primary
    icon :chevron_right
    icons current: :check
    icon_position :trailing
  end
  ```

- A list where every row says "Open" reads as a column of buttons. Catalog 3.77
  has two quieter forms, and a press on the row does the same in each:

  ```elixir
  primary_action do
    label "Show its history"    # the button's name in every form
    icon :chevron_right
    icon_position :only         # the icon alone
    shown :on_focus             # or: seen only while it has the focus
  end
  ```

- ❌ Give an icon alone to an act that is not "open this row". Nobody can tell
  from an arrow that something is approved.

## Row link (admin dataGrid)

- `row_link` on a `:table` draws a quiet secondary link in each row, before
  the primary action ("Preview" beside "Select"). Its address comes from the
  row, so each row links to its own page:

  ```elixir
  row_link do
    label "Preview"
    icon :eye
    href :preview_url    # a public attribute, calculation or aggregate
    new_tab true
  end
  ```

- `href` names a field whose value is the address (a path or an absolute
  address); it is loaded for the table without becoming a column. A row
  whose value is `nil` or `""` has no link. `icon` is from the cell icon
  vocabulary (`AshA2ui.Column.icons/0`), drawn after the words and
  decorative. `new_tab` opens it in a new tab (`rel="noopener
  noreferrer"`). The label translates in the metadata domain.
- Rows carry `_row_link_href`; the grid carries `"rowLink": {"label",
  "hrefPath", "icon", "newTab"}` (admin catalog 3.39). It is a plain link,
  not an action: no envelope reaches the server, and clicking it never
  clicks the row. The stock grid draws no address with a `javascript:`,
  `vbscript:` or `data:` scheme. The basic catalog leaves it out, as it
  does the primary action.

## Boards

- A board is a sectioned `:table` whose sections are the values of an
  attribute, laid out as lanes side by side. Declare it with `display :board`,
  a `row_layout` (lanes render cards) and a `sections` block **without** a
  `source`:

  ```elixir
  component :table, :board do
    display :board
    row_actions [:claim, :complete]

    row_layout do
      title :name
      badge :priority
    end

    sections do
      scope_by :status                      # Ash.Type.Enum or one_of
      values [:open, :claimed, :completed]  # optional subset + order
      labels open: "To do"                  # optional heading overrides
    end
  end

  action :claim do
    visible_when status: :open
    refreshes [:board]                      # template key = every lane
  end
  ```

- `scope_by` must have enumerable values (an `Ash.Type.Enum` type or a
  `one_of` constraint); `values` entries and `labels` keys must be among
  them; `label`/`value`/`sort`/`read_action` need a `source` and
  `values`/`labels` its absence; no value twice in `values`, no two values
  that sanitize to the same lane name (`:"in-progress"` / `:in_progress`)
  (all compile-verified).
- On a board, `limit` caps the number of **lanes**, not cards per lane, and
  may not be below the lane count. Set a lane's page size with the lane
  query's `page_size`.
- Moving a card = running a transition: a row action on the resource,
  gated by `visible_when` on the lane attribute, that refreshes the
  template key. There is no drag-and-drop; don't generate a generic
  "set status" action to fake one — the resource's own actions keep the
  state-machine rules.
- Each lane is an expanded table (`/records/<lane>`, `/query/<lane>`,
  `scope_by == value` ANDed onto every read, so a client filter cannot pull
  in another lane's records). Its heading total is the reserved
  `/_lane_total_<lane>` string, rewritten by action refreshes and `query`
  actions but not by a `scope: :records` push. Empty lanes stay on the
  board.
- Attach a `query` for per-lane pagination; lanes show query controls only
  when the query declares search, presets, filters or ranges.
- Lanes are a `Row` of lane Columns at `weight` 1: they share the board's
  width instead of sizing to their cards. The merged catalog scrolls them
  inside the board below `--a2ui-board-lane-min-width` (default 18rem) —
  theme that token rather than styling lane widths per host.
- `select_context :<context>` on a board puts the "Select <context>"
  control on every card (master/detail: the card fills the context's
  `:detail` components). Prefer it to deep-linking away from the board.
  List-mode sectioned tables still reject `select_context`.
- `display :list` (the default) keeps the stacked rendering, so source-less
  sections work without a board too.
- Split a board into **swimlanes** with `swimlanes_by` in the same
  `sections` block: a second enumerated attribute (not `scope_by`) whose
  values become rows across every lane, each on a tone-coloured band:

  ```elixir
  sections do
    scope_by :stage                         # the stage columns
    swimlanes_by :severity                  # the rows (Ash.Type.Enum or one_of)
    swimlane_values [:emergency, :urgent, :routine]   # optional subset + order
    swimlane_labels emergency: "Emergency"  # optional heading overrides
    swimlane_tones emergency: :danger, urgent: :warning, routine: :success
  end
  ```

  Every (swimlane, lane) cell is its own expanded table,
  `<key>_<lane>__<swimlane>` (`board_open__urgent`), with both filters
  ANDed onto every read; a client filter on either attribute cannot widen
  a cell. `refreshes [:board]` still covers every cell. Tones are the
  `badge_tones` vocabulary (`:neutral` when unlisted), served as data at
  `/_swimlane_tone_<key>__<swimlane>` and painted by the merged catalog
  from the `--a2ui-swimlane-<tone>-background` / `-color` tokens — theme
  those, don't style swimlanes per host. Totals: per cell
  `/_lane_total_<cell>`, per swimlane `/_swimlane_total_<key>__<swimlane>`,
  per stage `/_lane_total_<key>_<lane>`.
- Records whose swimlane value is nil (or not in `swimlane_values`) show in
  no swimlane, and are missing from the stage totals too. When a nil means
  something (not yet triaged), give the board a calculation that maps it to
  a value and swimlane by that.
- Each cell is two reads (page + count) on every render and every refresh
  of the board: 3 stages x 5 swimlanes is 30 reads per transition. `limit`
  caps the cells (default 50); narrow `values` / `swimlane_values` before
  raising it.
- On a large board, count every cell in one call with `counts_source
  MyApp.TaskCounts` in `sections` (`AshA2ui.Board.Counts`; the table needs a
  `query`). The module must count as the `:actor` and `:tenant` it is given,
  through `:read_action`: a count reveals rows. Leave a cell out, or raise,
  when its count is not known: it reads "Not known", never 0. Do not return 0
  for it.
- Name the lanes an action touches: `refreshes board: [:open, :claimed]` reads
  those lanes only and keeps the row and column totals true. For changes made
  elsewhere, `pubsub: [cell_topics: ...]` (liveview rules) re-reads one cell.
- `swimlanes_by` needs `display :board` and no `source`; its values, labels
  and tones keys must be enumerated values, tones must be from the
  vocabulary, `swimlane_values` may not be empty, no two swimlanes (or
  cells) may share a runtime name, no runtime name may extend another at
  an underscore (`:high` with `:high_total`), and no cell may take another
  table's key (compile-verified).

## Grouped lists

- Group a list by a value with no enumeration of its own with a source-less
  `sections` block and `from_rows? true`: the groups are the distinct
  values of `scope_by` (a public attribute) the table's read returns as the
  actor, ascending, each headed by its value and its total
  (`/_lane_total_<group>`).

  ```elixir
  sections do
    scope_by :name
    from_rows? true
  end
  ```

- It takes `select_context` and `bulk_actions` (per group), but no
  `context_filter`/`require_context`, `display :board`, `values`, `labels`
  or swimlanes (compile-verified). Prefer it to a `source` resource built
  only to list the groups.

## Calendars

- A calendar is a queried `:table` shown as a month, week or day grid.
  Declare `display :calendar`, a `date_field` and a `query`; add an
  `end_date_field` for multi-day records and a `granularity` (`:month`
  default, `:week`, `:day`):

  ```elixir
  component :table, :schedule do
    fields [:title, :status, :starts_on, :ends_on]
    display :calendar
    date_field :starts_on
    end_date_field :ends_on
    granularity :month
    query :schedule
    row_actions [:confirm]
  end
  ```

- `date_field`/`end_date_field` must be public `:date` or datetime
  attributes of the table's resource; a calendar takes no `sections` and no
  `bulk_actions` (compile-verified).
- The window rides on the query: the read is the table's read (preset,
  context scope, filters, search, actor) ANDed with the window, and the
  state lives at `/query/<table>/window` (`anchor`, `from`, `to`,
  `selected`, `label`, `scopeLabel`, `marks`). Don't add a `range_filters`
  entry for the date field to fake a window.
- Moving the window and picking a day are `"query"` actions with `anchor`
  (an ISO date or `"today"`), `windowDelta` (an integer) or `date` (an ISO
  date, `""` clears). The server derives the range; the client never sends
  one. A picked day narrows the read; `marks` still cover the window.
- Size the query's `page_size` to a window's usual record count: one page
  is shown per window, with pagination when it holds more.
- Days are cut in `config :ash_a2ui, :calendar_time_zone` (an IANA name
  or an `{m, f, a}` returning one; `"Etc/UTC"` by default): which day is
  today, where a datetime field's day starts and ends, the marks and the
  `_calendar_when` times. A zone other than UTC needs
  `config :elixir, :time_zone_database`. Set it to the zone your people
  read their day in; don't shift datetimes in a calculation to fake it.
- For quick ranges ("today", "tomorrow", "the next two weeks") declare
  presets on the calendar's query with `calendar_anchor <days from today>`:
  switching to one moves the window there and clears the picked day;
  staying on it leaves the window where the user takes it. The preset's
  read still ANDs with the window.
- To let the user switch between a month and a week (or a day), declare
  `granularities [:month, :week]`; `granularity` is the one it opens on
  (default: the first). Don't declare two calendar tables over the same
  read to get two views.
- Rows carry `_calendar_start`, `_calendar_end` and `_calendar_when`.
- The basic composition is an agenda (window controls above the table's
  list); the admin catalog (1.3) emits a `calendarView` wrapping the
  table's `dataGrid`, so row actions, prompts and pagination work
  unchanged.

## Timelines and matrices

- A timeline is a `:table` read in time order: `display :timeline` and a
  `date_field` (a public date or datetime attribute). Without a declared or
  requested sort it reads oldest first. Rows carry `_timeline_at` and
  `_timeline_when` (both `""` with no value) and each basic row leads with a
  caption bound to `_timeline_when`. On an admin surface the caption is
  bound to `_timeline_at` and, like the row's datetime fields, says
  `format: "datetime"` in its `ash_a2ui` metadata, so the renderer writes
  it in the reader's language and time zone. No `sections`.
- A matrix is a `:table` laid out as a grid: `display :matrix` with
  distinct `row_field`, `column_field` and `cell_field` attributes. The
  server serves the grid at `/_matrix_<table>`; a cell with no value is
  `"recorded": false` ("Not recorded"), never an empty value. An enumerated
  `column_field` keeps every declared value as a column. No `sections`,
  `row_layout`, `row_actions`, `bulk_actions` or `editable`. Give it a page
  size that holds the grid: it is built from the page read.
- Both render basic-catalog compositions under every catalog, so a client
  that only advertises the basic catalog shows them in full.

### Marks and receipts in a matrix's cells

```elixir
display :matrix
row_field :case_name
column_field :candidate
cell_field :outcome
cell_mark {:calc, :outcome_mark}          # or cell_evidence, not both
cell_assurance {:calc, :outcome_assurance}
cell_disagreement {:calc, :outcome_disagreement}
cell_receipt {:calc, :outcome_receipt}    # needs a :receipt component
```

- Each means for a cell what it means for a field, and reads a public field of
  the cell's record. Admin catalog 3.65: a `matrixGrid`; basic: the words under
  the cell.
- Declare one wherever a missing cell could be read as "nothing happened". The
  cells then fail towards `:unknown`: no record ("Not known", also for one the
  reader may not see or on another page), two records ("More than one record"),
  a hidden value ("Hidden").
- Read all the records in one page: give the query a `page_size` that holds them
  and a `max_page_size` that allows it. While there are more, a second record for
  any cell may be among them, and every mark is `:unknown`.
- A matrix without them still says "Not recorded" for every missing cell and
  shows the first of two records.
- A boolean cell: `cell_sign :yes_no` draws a tick or a cross, with "Yes" or "No"
  as its name and tooltip (admin catalog 3.68; basic: the word). It is what the
  value is, and goes with a `cell_mark`, a `cell_evidence` or neither. A missing
  value is `:unknown`, never a no. `cell_sign_words yes: "Holds", no: "Does not hold"`
  gives both words of your own, with the same meaning in every cell.
- `hide_label true` on the `field` that is the `row_field` leaves the heading in the
  corner undrawn, where it is plain what the rows are. A screen reader still reads it.
  Admin catalog 3.83; basic, and a matrix with nothing beside its cells: drawn.
- ❌ Return evidence `:accepted` for a "yes" to get a tick, or any mark for a
  "no". They say how the value is known. Declare `cell_sign`.
- ❌ Put two things in one cell and expect the matrix to choose. Filter the
  query, or name a third field in the row's value.
- ❌ Return `:unknown` marks for cells you have no record of. There is nothing
  to return them from, and the library does it.

## Avoid

- ❌ Expecting a real grid/wrap — "columns" is server-side chunking into
  Rows of equal-weight Columns.
- ❌ Writing CSS that wraps `ash-a2ui-row`, for the buttons of a card that run
  off a phone. A Row that does not fit on its line with its words and the
  labels of its buttons whole goes on in another by itself, also in a column of
  a split view, and one that fits keeps its line. `flex-wrap: wrap` on every Row
  also breaks the ones that fit because a text in them takes two lines.
- ❌ Styling through the DSL — spacing, colors, and card chrome belong to
  the renderer/theme, not the payload.
- ❌ Duplicating a field across `title`/`badge`/`meta` or across groups.
- ❌ Hardcoding one `:table` per status value — use a source-less `sections`
  block, so the lanes follow the attribute's declared values.
- ❌ One board per severity (or per team) stacked on a page — use
  `swimlanes_by`, so the stages line up and one refresh covers every cell.
- ❌ Treating steps as a security boundary. They decide what is shown and
  when it is checked; the final submit validates every field, and
  authorization runs on that write.

## Work surfaces (`layout`)

- Place the surface's sections side by side with a `layout` (admin catalog
  3.13) instead of a hand-written page:

  ```elixir
  layout :review do
    column :queue, weight: 1, min: 280, components: [:table], contexts: [:candidate]
    column :record, weight: 2, expanded: true, components: [:pair]
    column :evidence, weight: 1, min: 280, collapse: true, components: [:evidence]
  end
  ```

- Columns hold existing `:table` / `:detail` / `:report` / `:chart` /
  `:tape` / `:receipt` / `:log_tail` / `:tree` / `:diff` / `:graph` components by name and contexts by name; nothing new renders inside them. Exactly one
  column is `expanded`; columns are never equal (`weight` / `min` are the
  track). Two or three columns; a component in two columns, an unknown
  component or context, an expanded collapsing column, or a layout beside
  a `document_pane` does not compile.
- More than three columns go in a second row: `column :history, row: 2,
  components: [:events]` (catalog 3.50). At most two rows of at most three
  columns; a row of one column is allowed only beside another row. There is
  still one `expanded` column in the whole layout. Put what the person works
  on in the first row: below 64rem of container the rows become one tab
  strip, in declared order, so declare the columns in reading order.
- A context a column places (its picker moves into the column) leaves the
  top-of-page context row; a context with `picker false` contributes no
  picker but still feeds the split view's `activateOn` (the first named
  context).
- Selection stays in the address; do not persist layout state. The
  manifest's `l.tab.<column>` anchors name the columns for journeys and
  tours; the row's "More actions" button is `t.reveal.actions`.
- Row actions beyond the first two sit in the row's More actions menu;
  keep `row_actions` minimal; an action the actor cannot run is not drawn,
  and a row with none says why.
- A list that sits in a work-surface column declares `display :compact`:
  it stays a grid at every container width (cards only under 48rem of
  window) and, narrower than 48rem of container, keeps one-line rows, the
  leading columns that fit and the first row action alone beside More
  actions. A full-width list gains nothing from it.
- A `select_context` table marks the row whose record is open
  (`aria-current="true"` and the row-active background) — never mark it
  yourself.
- An `AshA2ui.Dynamic` spec takes `"layout": {"name", "columns": [...]}`
  under the same rules.

## The shape of a page (`page_flow`, `purpose`)

- Decide which of two pages it is. One that is **read and decided on** scrolls; one that is **watched** fits its
  window (admin catalog 3.72):

  ```elixir
  a2ui do
    page_flow :page   # or :fit

    layout :review do
      column :record, weight: 2, expanded: true, purpose: :evidence, components: [:pair]
      column :decision, weight: 1, purpose: :act, components: [:verdict]
    end
  end
  ```

- `:page`: nothing in the page has a scrollbar of its own from top to bottom, so do not give a component a height
  in it. `:fit`: the columns scroll. In a window too small to be divided it scrolls as `:page` does, so do not
  declare a second surface for a phone.
- Without `page_flow` the page scrolls and each component keeps its own height. Not with a `document_pane`; no
  `section_nav` with `:fit`. It is not `flow_progress`, which is the place of the surface in a flow of pages.
- `purpose` on a column says what it is for: `:act` (where the reader decides), `:evidence` (what they decide it
  by) or `:watch` (what they keep an eye on). It changes nothing until a theme sets
  `--ash-admin-pane-<purpose>-ground`, `-padding`, `-edge` or `-edge-color`. Never say by it what the words do
  not.
- The acts of a long page stay in view with `pinned_acts` (admin catalog 3.73):

  ```elixir
  pinned_acts do
    context :invoice
    label :number                 # names the record for the reader: never an id
    none "No invoice is chosen."

    act :send_back do
      run :send_back
    end

    act :approve do
      run :approve
      visible :awaiting_approval?
      variant :primary
    end
  end
  ```

  An `act` takes what a `header_action` takes: `run` (an update action) or `href` (a field), with `visible`, `label`,
  `variant`, `title` and `inputs`. Put an act in the header or in the bar, not in both. Do not build a bar of your own over the
  page: this one covers neither the last row nor the control that has the focus.

  An act whose action declares `prompt_fields` (on its `action` entity) asks for them first, in the dialog a row's
  prompt opens, filled from the record of its context (admin catalog 3.91). Confirm runs it on that record with the
  values; a record chosen while the dialog is open does not change which one. The prompt is the act's confirmation, so
  its action has no `effects`. Only an act on a context of the surface's resource asks. The basic catalog draws no bar.

  ```elixir
  pinned_acts do
    context :visit
    label :name

    act :dismiss do
      run :dismiss                 # asks for its reason first
      visible :planned?
    end
  end

  action :dismiss do
    prompt_fields [:reason]
  end
  ```
- One job for each control. Two buttons that do the same are one too many, and a button that does two things is
  two.
- Say a fact once. A title does not repeat the navigation, and a line under it does not repeat the title.
- A label is the reader's word for the thing. No line of small words over a title, no numbers for panels, no
  names of components, and nothing about how the page was built.
- A banner is for an exception. What is always true of a page belongs in its `description`.
- A figure shows what the text does not. Leave out one that repeats a number beside it.

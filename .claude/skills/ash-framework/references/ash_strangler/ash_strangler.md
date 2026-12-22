# Rules for working with AshStrangler

AshStrangler maps an Ash resource onto a legacy Postgres relation for a
strangler-fig migration. From one declaration it derives a compatibility view,
`INSTEAD OF` triggers where a write genuinely needs them, an expression index, a
backfill, a reconciler, a notification bridge, column-level lineage, and the
compile-time checks that refuse a mapping it cannot prove.

**There is no slot for a hand-written inverse anywhere in this DSL.** If you find
yourself wanting to write one, you are looking for a combinator. That is the
single most important thing on this page.

## The two modules

A mapping is always two modules, and only one of them is written by hand.

```elixir
# 1. The TWIN — generated, never typed:
#      mix ash_strangler.gen.twin --relation legacy.users --module MyApp.Legacy.Users
defmodule MyApp.Legacy.Users do
  use Ash.Resource,
    domain: MyApp.Legacy,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshStrangler.Twin]

  postgres do
    table "users"
    schema "legacy"
    repo MyApp.Repo
    migrate? false            # Ash does not own this table and never will
  end

  attributes do
    attribute :id, :integer, primary_key?: true, allow_nil?: false
    attribute :login, :string
    attribute :email, :string
    attribute :first_name, :string
    attribute :last_name, :string
    attribute :deleted_at, :naive_datetime

    attribute :state, :atom do
      constraints one_of: [:passive, :pending, :active, :suspended, :deleted]
    end
  end

  identities do
    identity :index_users_on_login, [:login]
  end
end

# 2. The RESOURCE, mapped onto it:
defmodule MyApp.Accounts.User do
  use Ash.Resource,
    domain: MyApp.Accounts,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshStrangler.Resource]

  postgres do
    table "users"             # the VIEW this creates
    schema "strangler"
    repo MyApp.Repo
    migrate? false            # Ash owns the view, not the legacy table
  end

  attributes do
    attribute :id, :uuid, primary_key?: true, allow_nil?: false, writable?: false
    attribute :email, :ci_string, public?: true
    attribute :archived_at, :utc_datetime_usec, public?: true
    attribute :full_name, :string, public?: true
  end

  strangler do
    phase :read_from_legacy

    source MyApp.Legacy.Users do
      key :id, from: :id, strategy: {:uuid_v5, namespace: "6b1e8b2c-6f6d-4a4a-9f1a-5b0e0d3c4a71"}

      map :email, from: :email
      map :archived_at, from: :deleted_at, zone: "UTC"

      map :full_name,
        from: expr((first_name || "") <> " " <> (last_name || "")),
        read_only?: true,
        because: "Not decomposable: 'de la Cruz' splits wrong, and no rule fixes it."
    end
  end
end
```

## The phase model

`phase` is the single control knob. An agent that does not know which phase a
resource is in cannot judge whether a change is safe.

| Phase | Reads from | Writes to | Safe to change |
|---|---|---|---|
| `:read_from_legacy` | legacy, via the view | nothing | freely |
| `:dual_write` | legacy | both | after backfill starts |
| `:read_from_new` | new tables | both | **only when backfill is complete** |
| `:decommissioned` | new tables | new tables | only when nothing writes legacy |

Phase changes are **one-way in practice**. Moving to `:read_from_new` with an
incomplete backfill produces missing rows, not an error.

---

## Rules

### The twin

1. **Generate the twin; never type one by hand.** `mix ash_strangler.gen.twin`
   reads `pg_attribute`, `pg_index` and `pg_constraint`, so the columns, types,
   primary key, unique indexes and foreign keys come from the database rather than
   from somebody's memory of it. Typing it restates a schema the database already
   knows, which is the defect the whole typed layer exists to remove.

2. **A twin is a snapshot, so run `mix ash_strangler.check`.** A column the legacy
   application's next migration adds is invisible to every mapping until the twin
   is regenerated. `check` diffs each twin against `information_schema.columns`, its unique sets
   against `pg_index`, and each declared column against what `gen.twin` would write
   today (a widened `one_of` or a changed coarse type fails), and exits non-zero on a mismatch so it can
   gate CI. Without that, the typed layer inherits exactly the staleness problem it
   was built to remove.

3. **A `CHECK (col IN (...))` becomes `:atom` with `one_of`, and that is
   load-bearing.** It is what gives the compiler a domain to enumerate, which is
   what makes `GetTotal` decidable at compile time instead of measurable only
   against data. If the generator emitted `:string` with a comment about a
   constraint it could not parse, do not hand-edit a `one_of` in — a *wrong*
   `one_of` makes the compiler refuse correct mappings. Fix the constraint or let
   `check` measure it.

4. **Pin twins to a snapshot, and keep secrets out of them.** For a schema
   someone else migrates, capture it once (`mix ash_strangler.snapshot capture`)
   and generate twins with `--from-snapshot`. The twin then carries
   `twin do snapshot "…/catalog.json" end`, and V-SNAPSHOT fails compilation,
   naming the column, when the twin and the catalog disagree. Do not hand-edit
   the twin to silence it: regenerate it, or capture a new snapshot if the legacy
   schema really moved. Gate CI on `snapshot verify` (the files match their lock)
   and on `snapshot drift` (the live database matches the catalog). A column that
   must never leave the legacy database is declared `secrets [:col]` (or
   `--secret schema.table.col`): the twin has no attribute for it, a mapping that
   names it does not compile, and ledger images are built from the twin's
   columns, so it is never written. A twin that matters without being mapped,
   for example a membership table, can be `watch "channel"`ed for key-only
   notifications. See the "Snapshots" guide.

5. **Restrict twins to the system actor.** `twin do system_actor Check end`
   with `authorizers: [Ash.Policy.Authorizer]` (or `gen.twin --system-actor
   Check`) makes legacy rows readable by that actor only. Do not add a
   `bypass` to a twin; it is refused. Write seed and test rows with
   `AshStrangler.Twin.Fixture`, not through the canonical resource.

5. **`source` takes the twin module.** `source "legacy.users"` is refused with
   `expected module in :twin option`. The relation name, the schema, and the
   column names all come off the twin; there is nowhere to write them twice.

### Writing a mapping

5. **`from:` is a bare column atom or an `expr(...)`. A SQL string is refused**,
   and the error names the three replacements:

   ```
   expected an expression, got the string "coalesce(first_name,'') || ' ' || coalesce(last_name,'')".

   For a plain column:            from: :some_column
   For a projection:              from: expr(first_name <> " " <> last_name)
   For SQL with no combinator:    from: expr(fragment("coalesce(first_name,'') || ...")).

   The last form classifies the mapping opaque, which means no derived write
   path, so it also needs `read_only?: true` and a `because:`.
   ```

   Do not reach for `fragment` first. It is the escape hatch, and it costs the
   mapping its write path, its mechanism tiering and its provability.

6. **Ash has no `coalesce/2`, and the two symbols you want are inverted relative
   to SQL.** This trips up everyone who has written SQL:

   | Intent | Ash | Renders as |
   |---|---|---|
   | null-default | `a \|\| b` | `coalesce(a, b)` |
   | concatenate | `a <> b` | `a \|\| b` |

   `expr(coalesce(a, b))` does not fail where you write it — it parses as a call to
   a function that does not exist and fails later — so the printer refuses it by
   name. Write `expr(first_name || "")`.

   Null-default every operand of a concatenation. SQL's `||` propagates NULL, so
   one absent `last_name` blanks the whole value and the attribute reads as nothing
   for that row.

7. **Never write an inverse. Pick a combinator.** Both directions come from one
   declaration, which is the only way they cannot disagree:

   | You want | Use | Reverse |
   |---|---|---|
   | a rename | `map :attr, from: :col` | the same column, and **no mechanism at all** |
   | a naive timestamp read as an instant | `map :attr, from: :col, zone: "UTC"` | `AT TIME ZONE` the other way |
   | a coded value | `decode :attr, from: :col, values: %{...}` | the inverted table |
   | a boolean read inverted | `negate :attr, from: :col` | itself |
   | a scaled number | `affine :attr, from: :col, multiply: 100` | `(y - add) / multiply` |
   | a NULL read as a default | `coalesce :attr, from: :col, default: 0` | `NULLIF` — *semi*-invertible |
   | several columns joined | `concat :attr, from: [:a, :b], separator: " "` | `split_part` — *semi*-invertible |
   | several columns collapsed into one lifecycle | `collapse :attr do state ... end` | the per-clause `set:` |
   | an attribute with no legacy source | `constant :attr, expr(...)` | none — read-only by construction |
   | an attribute deliberately unmapped | `unmapped [:a], as: :null, because: "..."` | none |

   A `collapse` clause's `set:` must name **every** legacy column the table
   touches, in every clause. That is what makes the reverse total and canonical,
   and it is why there is no "which of the four do I write" question left.

8. **Writability is derived. `read_only?: true` requires `because:`, and
   `because:` without `read_only?` is refused.** The `because:` text is quoted
   verbatim in the runtime error the trigger raises, so "not writable" is not an
   acceptable reason — say what to do instead. Prose asserting a limitation the
   mapping does not have is exactly the drift the check exists to remove.

9. **Every attribute must be accounted for.** Mapped, `constant`, `unmapped ...
   because:`, or the key. An unmentioned attribute would read NULL for every legacy
   row — silent data loss, not a failure. Adding an attribute to a
   strangler-backed resource is therefore a schema change: regenerate.

10. **Do not put a `zone:` on an already-aware column**, and **do state `zone:`
    whenever a naive legacy `timestamp` feeds an aware attribute.** Both are
    refused. `AT TIME ZONE` on a `timestamptz` converts it *back* to naive, which
    is the opposite of the intent. A bare `map :archived_at, from: :deleted_at`
    between a `:naive_datetime` twin column and a `:utc_datetime_usec` attribute
    would derive `(deleted_at)::timestamptz`, which reads the value as wall-clock
    time in the **session's** `TimeZone`, so `VerifyTimestampZones` refuses it
    (and the mirror case, an aware column feeding a naive attribute). Measured
    at 10.5 hours of drift between two connections reading the same row, with
    no error anywhere. Which zone a naive column is recorded in is a fact about
    the *old application*; there is nothing in the database to read it from, so
    state it.

11. **Never restate what the twin already says.** `cast:` is gone — the cast is
    derived by comparing the twin's column type to the attribute's type. An
    `index` entity is gone — uniqueness is an `identity` on the twin. A `join`
    entity is gone — a join is a relationship on the twin, read as
    `expr(address.city)`. And a redundant transform is refused by name: an identity
    `decode`, `affine multiply: 1, add: 0`, a single-column `concat`.

12. **Every Ash identity must be backed by an `identity` on the twin.** Otherwise
    Ash plans upserts and reports "has already been taken" against a constraint
    PostgreSQL does not enforce, and duplicates are accepted with no error. If the
    constraint really exists on the legacy table, the twin is stale — regenerate
    it rather than typing the identity in by hand, because the generator reads
    `pg_index`, which is the only thing that actually knows.

### Joins

13. **A join is a relationship on the twin, and gathered columns are read-only.**
    Only `belongs_to` and `has_one` resolve; a `has_many` is refused by name
    because it would multiply view rows. The join is always `LEFT` and there is no
    option — a relationship says which rows *relate*, not which rows survive. A
    cross join is not expressible, because there is no `on:` predicate to leave
    out.

    Writes key off `__legacy_id`, which identifies a row in the *primary* relation
    only, so a mapping reading through a relationship must be `read_only?: true`
    with a reason. If you need to write those columns, give the joined relation its
    own resource and its own view — that is usually what the model wanted anyway.

    Run `mix ash_strangler.check` after adding one. A `has_one` the database does
    not actually enforce as unique makes the view return duplicates for a single
    primary key, and only real data can reveal that.

### Generating and migrating

14. **The DDL comes from `mix ash_strangler.gen.migration`, NOT `mix
    ash.codegen`.** A strangler resource must declare `migrate? false` in
    `:read_from_legacy` and `:dual_write`, and the compiler enforces it: left at
    the default, codegen emits a `create table` for the view's own name and the
    view DDL then fails against it. But `migrate? false` also stops the resource
    producing a snapshot, and `custom_statements` are only read from snapshots — so
    there is no configuration in which codegen can carry this. Never hand-edit a
    generated migration; edit the mapping and regenerate. Regenerating is
    additive: a column declared later is added to each owned table with `ADD
    COLUMN IF NOT EXISTS` (a `null?: false` column with no default is refused
    while the table holds rows), and a view whose column list changed shape is
    dropped without `CASCADE` and re-created with its triggers. Use `--only
    Mod.A,Mod.B` to render one mapping's migration.

15. **Never compute a modern id by querying for it.** Use
    `AshStrangler.KeyDerivation.derive/3` (or `uuid_v5/2` + `name/2`), which is a
    pure function asserted to agree byte-for-byte with the SQL the view uses. Do
    not reimplement the hashing or re-spell the `"<relation>:<id>"` name format
    anywhere — both sides go through `name_prefix/1` precisely so they cannot
    drift, and a drift produces `Ash.get/2` returning nothing for rows that exist.

15a. **Key integer tables with a packed key, and map foreign keys as
    `reference`s.** Declare a key-kind registry (`use AshStrangler.KeyKinds`)
    pinned to the snapshot, then `key :id, from: :id, strategy: {:uuid_v8,
    Registry, :kind}` and `reference :x_id, kind: {Registry, :x}, from: :x_id`.
    A reference equals the id of the row it names, so no lookup table is
    needed, and `KeyKinds.encode/3` and `decode/2` are the Elixir side. Never
    edit a kind's tag or widths: that re-keys every row. If V-REF asks for
    `soft:`, give the real reason the snapshot cannot prove the row exists; do
    not add a foreign key to the stand-in schema that production lacks. See the
    "Keys and references" guide.

16. **The mapped primary key must not be declared with a default, and does not
    need `generated? true` written by hand** — the extension sets it, because the
    view computes the id and Ash would otherwise reject every create with
    `attribute id is required`. Declare it plainly:
    `attribute :id, :uuid, primary_key?: true, allow_nil?: false, writable?: false`.

17. **`upsert?: true` needs `writes: :auto`.** Against a view with an `INSTEAD OF`
    trigger, `ON CONFLICT DO UPDATE` errors and `ON CONFLICT DO NOTHING` is
    accepted and silently does nothing. If the compiler rejects an upsert, look at
    **which** mapping forced the triggers — `mix ash_strangler.check` prints the
    classification per attribute — and see whether it can be a combinator that
    needs a weaker mechanism, or read-only. Do not work around the verifier.

    PostgreSQL's `CREATE VIEW` updatability rule is per *column*: a view may hold a
    mix, and a computed column errors only if something assigns to it. So a
    **read-only** computed column costs nothing — a view of plain references plus
    read-only computed ones stays `writes: :auto` and keeps upserts. A **writable**
    row-local computed column (a derived cast, a `zone:`, a `decode`) classifies as
    `:base_trigger` but is *emitted* as `:instead_of`, because the cheaper mechanism
    needs `ALTER TABLE` against the legacy table. `AshStrangler.Mechanism.report/1`
    prints both columns, so the gap is visible rather than assumed.

    What an `INSTEAD OF UPDATE` trigger writes back is the `source` option
    `on_update`, and it is a choice because PostgreSQL makes the difference
    undetectable: `NEW` arrives fully populated, so "not in the `SET` clause"
    and "set to its current value" look the same. `:full_row` (the default)
    assigns every writable column every time, which bumps a legacy `updated_at`
    and fires legacy column triggers nobody asked for. `:changed_columns`
    assigns only columns whose value differs, and so misses the one write that
    sets a column back to the value it already held. Pick it per resource
    knowing which legacy triggers care.

18. **`oauth2` and `oidc` cannot be strangled with triggers.** Their
    `ash_authentication` transformer requires `upsert? true`; it is not
    configurable. The `password` strategy is fine.

### Phases

19. **Run `mix ash_strangler.check` before every phase change. No exceptions.** It
    reports what compile-time verification cannot know: NULLs where you declared
    `allow_nil? false`, duplicates under a new identity, values that will not cast,
    twin staleness, join fan-out, and every proof obligation the compiler could not
    decide — re-emitted as SQL and run against the real rows. Proven, or measured;
    never asserted.

20. **`:read_from_new` is a one-way door and the compiler treats it as one.** Every
    mapping must be fully reversible, because the legacy name becomes a view over
    the new table and the old application still reads those columns.
    `invertible: :semi` is refused there as well as `invertible: :no` — a
    `coalesce`, a `concat` or a `collapse` carrying `touch()` reverses only
    *modulo* something, which is fine while the legacy row still exists to compare
    against and not fine once it stops existing. Do not work around
    `VerifyReverseMappable`; carry the legacy columns across instead.

21. **The resource needs a stored `legacy_id` before cutover.** The uuid derivation
    runs one way, so the reverse view cannot recover the legacy key — it has to
    have been carried across by the backfill and stored.

### Backfill and reconciliation

22. **Derive both from the resource.** `AshStrangler.Backfill.plan/2` and
    `AshStrangler.Reconciler.plan/2` are pure, so print them and read them before
    running anything. Retyping the arguments has one quiet failure mode each: a
    hand-typed key expression that differs from the view's by a byte, and a
    `columns:` list that omits a column — **a comparison that skips a column
    reports agreement.** The hand-passed forms exist for the table no resource
    describes yet, not for the one that has a mapping.

23. **Backfill with the flag column, never `WHERE new_col IS NULL`.** An `IS NULL`
    predicate cannot terminate once a target column's correct value may legitimately
    be null, which `unmapped ..., as: :null` guarantees. The failure is a hung job,
    not an error: every pass does real work and reports real progress, and the job
    simply never finishes.

    With `backfill_interlock? true` on the `source`, the `INSTEAD OF` triggers
    clear `AshStrangler.Backfill.flag_column/0` on every row they write, so the
    backfill does not re-derive a row a trigger already handled. It assigns to
    the flag column, so add the column before turning it on and turn it off
    before dropping the column.

24. **There is no `{:sql, template}` normalizer.** The reconciler derives its
    normalizers from the attribute's own Ash type (`:ci_string`, `:downcase`,
    `:trim`), and a time zone is part of the forward expression rather than a
    normalizer of its own — stated once in `zone:`, printed into both sides of the
    comparison. A hand-passed `normalize:` still takes the three shorthands plus a
    one-arity function, and an unrecognised value raises rather than being ignored.

25. **Expect Ash's own casting to differ from what the legacy app writes.**
    `Ash.Type.CiString` trims by default, so during `:dual_write` a value written
    through Ash may not be byte-identical to the same value written directly by the
    old application. Both are correct. That is what the derived normalizer is for;
    it is not a bug to fix in the mapping.

26. **`:ci_string` folds differently depending on the database collation.** citext
    folds by calling SQL `lower()`, which follows `LC_CTYPE`. Under `C` only ASCII
    folds; under a UTF-8 locale non-ASCII case folds too. The same mapping
    therefore gives a *different uniqueness answer* on two servers — and a
    strangler migration has two servers in it by definition. Check the collation on
    both before relying on a citext identity. It never folds whitespace, and never
    normalizes NFC against NFD, under any collation.

### Documentation and observability

27. **Never hand-draw a diagram of a mapping.** `mix ash_strangler.gen.diagram`
    renders it from the declaration — per resource, or `--type overview` for the
    whole application. For OpenLineage, call
    `AshStrangler.Lineage.OpenLineage.datasets/2` or `encode!/2`; the task's
    formats are `plain`, `md`, `svg`, `pdf` and `png`. A drawing made by hand is a
    second description of the mapping with nothing keeping it honest, which is the
    exact failure the `strangler` block exists to prevent. If a diagram in a README
    or a document is wrong, regenerate it; do not edit the picture.

28. **Notifications are opt-in (`notify? true`) and at-most-once.** Never build a
    `pg_notify` payload from row data: the ceiling is 7999 bytes and exceeding it
    aborts the *legacy application's* transaction. Never use them to count writes —
    PostgreSQL collapses duplicates within a transaction. `LISTEN` does not work
    under pgbouncer transaction pooling.

    `notify_channel` names the `pg_notify` channel (default `"ash_strangler"`,
    one channel for every resource, the resource named in the payload). It is a
    compile-time literal on purpose; never derive it from runtime input. A
    non-default channel must also be passed to `AshStrangler.Listener` as
    `channel:`, or the listener hears nothing. **One relation, one channel:**
    two resources sharing a twin must share a `notify_channel`. With `ledger?`
    on, the ledger trigger and function names come from the relation, so with
    two channels both migrations are emitted, the names collide, and the later
    migration silently wins. No verifier catches this.

29. **Give `AshStrangler.Listener` read options if the resource has policies.**
    The listener re-reads the affected row through `Ash.get/3`, and it is not
    acting for a person — a legacy write has no Ash actor behind it. With no
    `:actor` and no `:authorize?` the read is forbidden, `notify/2` returns `:ok`
    having dispatched nothing, and the only symptom is a page that stops
    updating. `authorize?: false` is usually right: the notification announces
    that a row changed, and consumers re-read under their own actor.

30. **A `:read_from_legacy` resource's notifications carry a synthesized
    `:legacy_write` action.** There is no real one to name — nothing writes at
    that phase — so `publish_all :create, [...]`, which matches on the action's
    *type*, fires; `publish :some_action, [...]`, which matches on its *name*,
    does not. Write publications for a strangled read model with `publish_all`.

31. **`ledger?: true` is the durable half, and it needs the ingester or observer to be real.** It turns every legacy write into a row in `legacy_change_events`, committed *with* the legacy transaction, plus a `wake:<event id>` notify that replaces the JSON envelope. Requires `notify? true` (the wake is what makes capture prompt instead of merely eventual). Generate the materialisation drain with `mix ash_strangler.gen.ingester`, or the observation worker with `mix ash_strangler.gen.observer`; keep the cron sweep either way. The backlog is reported by `mix ash_strangler.check`. The table, its index and the trigger function are created unqualified in the migrating session's `current_schema()`, and the function pins that `search_path`; run the migration with the schema you want first on it. Before turning it on, say the trade out loud: every legacy write now also writes the ledger. The trigger runs its row image, insert and wake in a savepoint, so a ledger that cannot be written (or a column the twin names that a legacy migration renamed) skips the event with a `WARNING` rather than failing the legacy write; the sweep and reconciliation, not the ledger, are the completeness guarantee while that lasts.

    **In `:read_from_new`, `ledger?` remains valid (v0.4.0 correction).** The ledger trigger targets the **owned table**, not the reverse view: legacy writers through that reverse view fire no Ash notifier, so the ledger still has to capture them while any compatibility writer exists. The claim "Ash events cover writes after cutover" is true only if every writer goes through Ash. `notify?`'s compatibility trigger is still refused in this phase, because Postgres rejects row-level triggers on a view.

32. **A fragment is the same mapping, elsewhere — one source total.** `use AshStrangler.Mapping, resource: MyApp.Resource` declares the resource a fragment is written for; attach it with `fragments: [...]`. Spark merges its `strangler` section before verifiers run, so `VerifySingleSource` refuses two sources whether inline, fragmented, or both. `mix ash_strangler.check` verifies the fragment's target; do not leave a wrong-target declaration for runtime.

33. **`extension [...]` is owned storage, not a mapping.** It creates one `<view>_extension` table keyed by the canonical id; the view LEFT JOINs it and INSTEAD OF triggers write it in the same transaction as the legacy row. A static literal default reads through COALESCE for pre-existing rows. A function default, an already-accounted attribute, a missing attribute, and use past `:dual_write` are refused. Any extension forces triggers (and loses upserts); see `extension-stores.md`.

34. **A tenant is derived from the legacy row, never accepted from the host.** Declare `tenant :organization_id, derive: expr(client_party.organization_id)` on the source. The structural lens is read-only and joins are discovered from the expression. It configures no Ash multitenancy; the host declares its own. A cross-tenant relationship whose destination tenant is not proven must be named in `allow_unproven: [...]`, and `mix ash_strangler.check` prints every exemption.

35. **Every collapse state declares the answer for its legacy encoding.** Ordinary states have `when:` + `set:`. Unrepresentable states choose `{:extension, column}`, `{:refuse, reason: ...}`, `{:lossy, to: ..., loss: ...}`, or `derived: true`; the verifier rejects mixed shapes. Loss text is printed under "Declared losses". Omitted legacy columns in a partial `set:` are held -- preserved on update, fallback on insert -- never silently set to NULL. Declare the `{:extension, column}` states before every `when:` guard, and each value once, or as an extension state followed by its legacy-encoded clause: the read tries the clauses in declared order and a write takes the first clause of a value, so the verifier refuses anything else.

36. **Observers are outbox consumers, not action replay.** `observers: [Mod]` implements `AshStrangler.Observer`; effects in the same database go through `ctx.repo` and commit with the receipt. Delivery is at-least-once, never exactly-once, and ledger id order is not commit order. Idempotence is by `source_event_id`. `:error` retries to the configured max; `:quarantine` stops immediately; only replaying receipts re-opens delivery.

37. **Baseline before stream consumption, with the ledger already installed.** `mix ash_strangler.baseline Resource --repo Repo` takes a REPEATABLE READ snapshot and keyset-scans the forward mapping. The ledger trigger captures commits outside the snapshot. A baseline means "seen as executed", never "happened now"; no MAX(id) fence, because id order is not commit order. Reconciliation is the consumer's job via source event and transaction ids.

38. **Account for the whole legacy schema in one estate.** `use AshStrangler.Estate` with `estate do snapshot "…/catalog.json"; resources [...] end`, and enable the `:ash_strangler_estate` compiler (`compilers: Mix.compilers() ++ [:ash_strangler_estate]`, `config :my_app, ash_strangler_estates: [MyApp.Legacy.Estate]`). Every catalog column then has exactly one disposition: `mapped` and `secret` are computed from the resources' mappings and their twins, plug-in kinds come from a plug-in's `claims/2`, and everything else is declared `carried`, `deferred` (`wave:`, `target:`), `legacy_only` or `dead`, each with `because:`. Never declare a column a mapping reads; never declare a whole relation that anything reads. A mapped foreign key must be validated and reference mapped or claimed columns, or be an `open_reference`. Relations a live database has and the catalog does not are `residue`; `AshStrangler.Estate.drift_allow/1` feeds them to drift. Host rules (vocabulary, hazard columns, surface reach) belong in a plug-in's `check/1`, which must not touch a database. Export the manifest with `mix ash_strangler.estate Estate --manifest FILE`. See the "Estates" guide.

39. **An optimistic lock needs a stored version.** Ash's `optimistic_lock/1` on an attribute the mapping answers with a `constant` is refused (`VerifyOptimisticLock`) on updates and soft destroys before `:read_from_new`: the view returns the same value for every row, so the lock refuses nothing and its increment has nowhere to go. If a host base resource locks every update, give the strangled resource the base's opt-out; do not map a fake version.

40. **Ask whether a change is visible; never sleep for it.** `use AshStrangler.Visibility, repo: Repo, kinds: [contract: [resource: MyApp.Contract], account: [resource: MyApp.Account, observer: MyApp.AccountObserver]]` defines `visible(app, kind, record, context)`, `kinds/0` and `explain/4`, in the shape of `AshJourneys.Probe`. A kind with no `observer:` in `:read_from_legacy`, `:dual_write` or `:read_from_new` reads shared rows and is `:visible` at once. A kind with an `observer:` waits for that observer's `ok` receipt for one change (the newest ledger event for the record, or the event a `change:` function names); until then it is `{:pending, :no_change | :projecting | :awaiting_receipt}`. An unknown kind or phase, no record, no ledger, a quarantined receipt or a failed query is `{:error, _}`. Missing or failed data is never `:visible`; do not wrap the probe to turn an error into a pass, and give `change:` when the exact event is known.

41. **Trace context rides the ledger only when it is well formed.** Pass `traceparent:` to `AshStrangler.Context.set/3` and the trigger stores it on the event when it is a W3C `00-` traceparent with a non-zero trace id and parent id, and NULL otherwise. It is not attribution and does not make `actor_confidence` `asserted`. The column comes from the `strangler_ledger_events_traceparent` statement: regenerate the strangler migration (`mix ash.codegen <name>` with `AshStrangler.Codegen` attached, or `mix ash_strangler.gen.migration`) after upgrading. Read it as `to_jsonb(e) ->> 'traceparent'` where a ledger may predate it; observations carry it in `source.traceparent`.

---

## Union sources

One canonical relation over several legacy tables plus rows the new system owns
is an `AshStrangler.Union`, not a resource with a `strangler` block: `use
AshStrangler.Union`, a `union do ... end` with `column`s, one `legacy` branch
per twin (`twin`, `phase`, `refused_because`, one `key`, and a `map`,
`constant` or `unmapped` for every column) and one `owned` branch. List it in
`config :ash_strangler, unions: [...]` and the usual `gen.migration` generates
the owned table, key indexes, view and `INSTEAD OF` triggers.

- Inserts land in the owned branch by default. An insert naming a legacy branch
  reaches the legacy table only when that branch is at `:dual_write` and
  declares `insert_through because: ...` — optionally `insert_through [:cols],
  because: ...` to narrow the written columns and `set: [legacy_col: value]`
  for constants on legacy columns. Use it when the legacy side must see the
  rows the new application creates during `:dual_write`; it is the host's
  per-row choice, made by naming the branch in the insert. The legacy table
  allocates its own key and `RETURNING` carries the view row of it, `__branch`
  naming the branch. Supplied non-NULL values a route cannot write are refused
  (`BranchWriteRefused`, naming the column): a column with no legacy column
  behind it (expression, constant, unmapped), a `not_written_back` column, a
  column a `set:` constant claims, a column read from a key-forming legacy
  column, and the key itself.
- A legacy row's update or delete is refused in `:read_from_legacy` (as
  `AshStrangler.Error.BranchWriteRefused`, with the declared reason) and carried
  to the legacy table in `:dual_write`. Give every branch its own key namespace,
  unless two branches carry the same legacy entity under disjoint filters: then
  declare `shares_key_with` on both (a one-sided declaration is refused), and the
  estate obligation `key-disjoint:<view>:<a>+<b>` must measure 0.
- Each branch answers every column; `unmapped` reads NULL.
- Write-through on a `:dual_write` branch: `not_written_back [:col], because: ...` drops a column
  from the update (it keeps the legacy value, and is not a writer of a shared legacy column);
  `extension [:col]` stores it in `<view>_extension` instead of the legacy table;
  an update assigns only the columns whose value differs from the scanned row (a concurrent legacy
  commit to the others survives; the same holds for extension columns);
  `refuse_delete because: ...` makes a delete raise `BranchWriteRefused`. On the union,
  `security_definer true` renders the trigger functions `SECURITY DEFINER SET search_path =
  pg_catalog` (twins need a schema). `AshStrangler.Migration.render_move/2` moves an installed union
  (extension tables, replaced view and functions, no owned table, no trigger) and refuses a changed
  view column list.
- A column read from legacy flags that a host's state machine moves is a `collapse :col do state ...
  end` on the branch, the same decision table as a `strangler.source`, never a `map` expression
  that cannot be written. `{:extension, column}` states (beside the branch's `extension` block) hold
  what the legacy table cannot encode, come before every `when:` guard (the compiler refuses one
  below) and so are read first; at `:dual_write` a write of the column stores an extension state
  there, holding the legacy columns, and a legacy-encoded state writes its `set:` (over any
  `insert_through` constant) and clears it. Refused, derived and unanswered values, and an update
  to NULL, raise `BranchWriteRefused`.
- A branch shows every row of its twin unless it has a `filter expr(...)` over the twin's columns;
  rows the filter excludes belong to no branch.
- Host checks read `AshStrangler.Union.Info` (`lens_kinds/2`, `phase/2`), not the
  generated SQL.
- Put a union in an estate's `resources` and check E8 holds its phases to the
  carry rule: nothing at `:read_from_new` with a `deferred` or `legacy_only`
  column, or a column only another module maps. Two union columns never map from
  one legacy column on a `:dual_write` branch; a legacy column a `collapse` writes has no other
  writer. See `documentation/topics/unions.md`.

## Derived rows, tenants and obligations

- A row derived from another row of one legacy relation (a slot, a jsonb array
  element, a synthesized event) is an `AshStrangler.Derived`, a read-only view:
  `use AshStrangler.Derived`, a `derived do ... end` with a `twin`, a `registry`
  and `logical` `kind`, the `from` columns that identify the legacy row, `column`s,
  and `slot`, `synthesized` and `element` sources that each answer every column.
  Writes go to the parent. List it in `config :ash_strangler, deriveds: [...]`.
- Never cast a jsonb element yourself. `element type: :integer` accepts only a
  JSON number with an integer value in the 32-bit range and drops the rest;
  `type: :text` only strings. The refused count is an estate obligation.
- A row with no legacy home is keyed by `logical :name, 0x...` in the registry
  and `KeyKinds.logical/3` (UUID v5, estate tag and kind tag in the namespace). It
  can't be decoded. Never reuse a tag.
- A union or derived view with a `tenant` column derives it on every branch with
  `tenant_of :col, kind: {Registry, :kind}, from: ...` over a kind declared
  `tenant?: true`, `from` is the kind's own columns or has a validated foreign key
  onto them, and the column is `null?: false`. Estate check E5 refuses anything
  else.
- Filter a union by tenant with `AshStrangler.Inversion.filter/3` (or `where_sql/2`),
  not `tenant == ^id`: it decodes the key once and compares the legacy integers
  (the view's `__tenant_p<i>` columns), so the legacy table's own index serves it.
  The resource needs `__branch` and `__tenant_p<i>` attributes.
- Measure what a schema can't prove with `mix ash_strangler.check --estate Estate
  --report FILE`. Bring your own obligations from a plug-in's `obligations/1`
  (an `AshStrangler.Estate.Obligation`: a query, its denominator and a severity).
  An obligation that cannot run is not green. See the estates guide for the JSON.

## Facades

- A **facade** is an Ash resource with no storage of its own
  (`AshStrangler.Facade`) that gives a different vocabulary to the rows of one
  source resource: `facade do source MyApp.Task ... end` with the strangler's
  mapping entities (`map`, `decode`, `collapse`, `coalesce`, `concat`,
  `negate`, `affine`, `constant`, `unmapped`), plus `hide ..., because:`,
  `defer` and `write`. It reads by calling the source's read action as the
  caller, and each write runs one named source action as the caller. It
  declares no rule about who may see or change anything: adding a `policy`, a
  `field_policy`, `secured_fields`, `extra_grants` or a create/update/destroy
  action does not compile, because the source's own are the only ones there
  are. The one rule it states is a floor: the facade's domain may not
  authorize less strictly than the source's domain, because the authorization
  the facade's domain resolves is what reaches the source. See the "Facades"
  guide.
- `sensitive?` is inherited on a facade, never set: a facade attribute is
  sensitive exactly when something its lens reads is sensitive on the source,
  and a difference in either direction fails the compile. Declaring
  sensitivity the source does not claim hides data the caller may filter on;
  missing it publishes a secret the source had decided to protect.
- A facade attribute is no more public than what its lens reads: a
  `public? true` attribute over a private source field fails the compile. Make
  the facade attribute private (`public? false`, Ash's default) instead.
- To let a caller write a value rather than name an action (a status, say),
  declare a `write` per value and a `route` over them with `because:`. A value
  no write sets is then refused with that reason, naming the attribute and
  value, before any source action runs. Do not add a write for a value the
  source should not take through the vocabulary just to avoid the refusal.
- A facade's estate check is the same rule as rule 9, one level up: every
  attribute of the source is exposed, `hide ... because:`d, or `defer`red —
  one the facade does not name goes silently unanswered, which is the failure
  the check exists to refuse.
- On a facade, offset pagination only and no count (Ash reports none for a
  manual read), `as_of` is read-only and refused on every write, and one
  write is one source action — `sets:` is checked at compile time against
  what the source action actually sets (a change with a `where:` does not
  count), so the source's guards see the row as it is. A write runs in one
  transaction over the source's data layer: an error after the source update
  rolls it back. `query.filter` travels whole to the source, policy filter
  included. A filter or a sort on an attribute the caller cannot read is
  refused as forbidden (`Ash.Error.Forbidden.ForbiddenField`, naming the
  facade attribute), never answered empty, and so are `Ash.read_one/2` and
  `Ash.first/3` over such a filter; a calculation loaded over one is refused
  too.
- A hop chain over a facade source is read hop by hop
  (`AshStrangler.Facade.Info.hops/1`): one `%Facade.Hop{}` per hop, with the
  hop's own mapping version, dataset, relation and edges. No hop trusts the
  description of the one above it.
- `AshStrangler.Facade.Hop.chain/1` also starts at a strangled or an owned
  (Postgres-backed) resource, and returns `{:error, reason}` for anything it
  cannot describe (`:not_a_resource`, `:no_hop_source`, `:incomplete_relation`)
  rather than a guessed hop. A hop's `relation`
  (`%{repo, schema, table}`) is read from declarations only, with no host, port
  or database, so it can be written to a generated file and compared across
  machines; `dataset` reads the repo's configuration and cannot.
- `AshStrangler.Facade.Explain.value/3` (with the optional `:ash_provenance`
  dependency) says where a facade value came from: one `:was_derived_from`
  step for each source attribute its lens reads, with the facade's mapping
  version as the plan; a `:was_generated_by` step for a constant, a key or an
  unmapped attribute; an `:unreadable` gap, and no step, for a value the
  caller was refused. It reads nothing: pass it a record the caller read, and
  walk its `antecedents` with the source's own explainer. A read-only lens is
  not a gap: its `because:` is in the summary. The address type tokens are the
  host's (`source_type:`).

## `mix ash.codegen` coverage

Attach `AshStrangler.Codegen` to a domain (`use Ash.Domain, extensions: [AshStrangler.Codegen]`)
to make `mix ash.codegen --check` notice a stale compatibility layer. It is opt-in: a host whose
domains do not attach it sees nothing. Seed with `mix ash.codegen --snapshots-only` and commit
`priv/strangler_snapshots/`. `mix ash.codegen <name>` then writes `<version>_<name>_strangler.exs`
and refreshes the snapshots; `--dev` refuses while anything is pending. Never hand-edit the
snapshots, and never write a strangler migration by hand: regenerate. `mix
ash_strangler.gen.migration` refreshes the snapshots too when the domain attaches the extension.

## What the verifiers cannot check

They see one version of the code and have no memory of the previous one, so they
validate the *current state*, never the *transition*. Whether `:read_from_new` is
safe depends on the state of the data. That is `mix ash_strangler.check`.

When a check refuses something, read the message rather than working around it.
Each one names the mapping responsible, what the failure would have cost, and the
replacement — and where the answer is a counterexample rather than a verdict, it
prints the counterexample. See
[what it refuses to generate](documentation/topics/what-it-refuses.md) for every
check and the failure it prevents.

---

## The iron laws and the judge

Agent work here is also governed by the **26 Iron Laws** — adapted from the
phxagents project (phxagents.dev/iron-laws, MIT), codified in the
`ash_agent_tools` package with a deterministic judge (`mix ash_agent.laws`).
This package adds **no dependency** for that: run the judge from any checkout
that has it, or judge a snippet in-VM with `AshAgentTools.judge_laws/1`.

    mix ash_agent.laws                            # the law registry as JSON
    mix ash_agent.laws FILE [FILE...]             # judge files
    mix ash_agent.laws --code 'SNIPPET'           # judge a snippet
    git diff main | mix ash_agent.laws - --diff   # judge only added lines

The laws with the most teeth *for this codebase*:

- **#5 — pin external values with `^`.** Everything this package generates
  (view DDL, trigger bodies, backfill plan, reconciler comparison)
  interpolates schema content into SQL. In an Ash or Ecto query, pin the
  value; in generated DDL, quote identifiers and parameterize data — never
  string-build a value the legacy table holds.
- **#10 — no `String.to_atom` on data at runtime.** Column, index and
  constraint names come out of `pg_attribute`, `pg_index` and
  `pg_constraint`, which is database input by any definition that matters.
  The twin generator's `to_atom/1` calls run once, at codegen, over a bounded
  catalog read; the runtime paths use `String.to_existing_atom/1` and a fixed
  allow-list (`AshStrangler.Listener`). A new runtime conversion of a
  catalog-derived name is a bug, not a shortcut.
- **#20 — wrap the third-party surface once.** The Postgres features this
  package leans on — `LISTEN`/`NOTIFY`, the 7999-byte `pg_notify` ceiling,
  catalog reads — each have one home (`AshStrangler.Listener`,
  `AshStrangler.Sql.Notify`, the twin generator). Keep it that way; a second
  call site is where the pgbouncer caveat gets forgotten.
- **#23 — mix tasks start only what they need.** `ash_strangler.check` runs
  through `Ecto.Migrator.with_repo/2` rather than `app.start` on purpose.
  `gen.twin` reads catalogs, and so opens its repo the same way; the other
  `gen.*` tasks print artifacts from compiled code and open none. None should
  boot a listener or a job queue on the way.
- **#22 — verify before claiming done.** Compile, run the suite, and run
  `mix ash_strangler.check` against a real database. Show the output.

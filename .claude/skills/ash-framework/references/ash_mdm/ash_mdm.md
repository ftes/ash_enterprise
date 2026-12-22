# ash_mdm usage rules

`ash_mdm` ships resource macros, not concrete resources. The host instantiates
them on its own platform base — host policies, tenancy and audit govern
natively; the package never assumes an actor model.

- Six macros, each used inside the host's own `use Ash.Resource` module:
  `use AshMdm.Resources, {:mapping, repo: ..., table: ..., tenant?: false}`,
  `{:match_rule_set, repo: ..., table: ...}`, `{:match_candidate, opts}` and
  `{:match_rule_proposal, repo: ..., table: ..., rule_set: ..., source: ...}`.
  `:mapping` and `:match_rule_set` own their `postgres` block (`:repo` and
  `:table` are required); `:match_candidate` ignores its options and emits no
  `postgres` block, so the host supplies the data layer config. Pass
  `tenant?: true` on `:mapping` and `:match_rule_set` when the host base
  supplies `organization_id`; it joins the one-active unique index and scopes
  activation's supersedence to the tenant.
- To ask which macro built a resource, call `AshMdm.Info.kind/1`: it returns
  the kind atom (`:mapping`, `:attribute_assertion`, ...) or `nil` for a
  resource not built by a macro, a module that is not a resource, or one that
  is not compiled. It never raises. Do not keep a separate list of modules.
- Mapping targets resolve only against the host's allowlist,
  `config :ash_mdm, :allowed_targets, %{"MyApp.Person" => MyApp.Person}`
  (string name → module). It fails closed: with no allowlist configured, or a
  `target_resource` outside it, the validator reports `:unknown_target` and
  the mapping cannot be validated.
- Mappings are versioned data with a closed operator vocabulary. Never add an
  eval-based operator; unknown operators are validation errors by design. A
  `decode` rule may declare an explicit `default`: a value its table lacks,
  and a value the record does not state (nil, or an absent nested path),
  decodes to it instead of refusing the row; without one the decode refuses,
  and a shape the path cannot honour (an ambiguous list, a **non-nil** non-list) refuses
  either way — a nil list is the value the record does not state, so it takes the default. A
  JSON `null` default is no fallback: the rule refuses like one with no default.
- The `digest` operator writes a keyed digest (lowercase hex HMAC-SHA256) of a
  payload value, never the value: `"args" => %{"normalize" => "email" |
  "phone" | "none"}` (`AshMdm.Digest`). The contract is implemented once, by
  `AshDiscreteBusinessEvents.Mappings.Digest`; `AshMdm.Digest` delegates to
  it, so a digest from a mapping compares equal with one the landing package
  wrote, under the same secret. Email is trimmed and lowercased; none is
  unchanged; phone is E.164 (`+<digits>`): an extension is dropped, a number
  written without `+` is completed with `config :ash_discrete_business_events,
  :default_country_code` and refused when none is set, an unreadable number
  is refused with a message that never repeats it, and a value with no digits
  writes nothing. An integer is read as a national number. The secret is the
  host's `{module, function, args}`, passed to `Evaluator.run/3` as
  `digest_secret:` or configured once for both packages as `config
  :ash_discrete_business_events, :digest_secret`. `config :ash_mdm,
  :digest_secret` is still read when the shared key is unset; setting both
  to different values fails the rule (`:conflicting_digest_secrets`), because
  the two packages' digests would never compare equal. The secret is called
  on every digest and must return at least 32 bytes. A missing or short
  secret fails the rule, never an unkeyed hash, and is checked even for a nil
  value, so a misconfiguration fails the first run. A nil or blank value
  writes nothing. The secret never goes in the mapping: mappings are data,
  and data must not name a function to call. Rotating the secret changes
  every digest, so it is a planned re-digest, not a config change. Compute
  digests outside a mapping (a blocking key, say) with `AshMdm.Digest.hex/3`,
  or `hex/2` under the configured secret, so the two compare equal.
- Total accounting covers every public attribute of the target, unless the
  target names the attributes its mappings govern:
  `def mdm_mapped_attributes, do: [:name, :email]` on the golden resource.
  Then the validator accounts for those attributes alone, so a create-only
  partition column or a digest a change derives needs no `unmapped ...
  because` in every mapping. A listed name that is not an attribute of the
  target is an `:unknown_mapped_attribute` error. Completeness profiles and
  resolvers still read every public attribute.
- A match rule set has a `scope` (default `""`, the unscoped set) so one golden
  resource can have several active sets, such as one per ingress mapping.
  Activation retires only the active set with the same golden resource (and
  tenant) and scope, and the one-active index is over (tenant,) golden resource
  and scope. A host that never sets a scope sees no change. The host picks the
  set it wants by golden resource and scope; the package never chooses among
  scopes. A host that already owns the table needs a migration: add `scope`
  (text, not null, default `''`) and rebuild the one-active index with it.
- Survivorship is data on the match rule set, with a closed strategy set:
  `most_recent`, `source_rank`, `most_complete`, `non_null` (the default) and
  `steward_override` (`AshMdm.Survivorship.strategies/0`). `:activate` refuses
  a rule set whose survivorship names any other strategy. `source_rank` needs
  a real source per candidate: a host folding golden records with no per-field
  source lineage cannot supply one and should refuse the merge, not pass
  placeholder source names (they tie, and the first record wins silently).
- Survivorship also has `origin_rank`, which ranks by where a statement came
  from. It has no default order: `:activate` refuses it without an
  `origin_rank` list of kinds from `AshMdm.Assertions.rankable_origin_kinds/0`.
- `{:attribute_assertion, repo: ..., table: ..., tenant?: false,
  sensitive_value?: false}` is one append-only row per statement that an
  attribute of a golden has a value, with its origin. Write with `:assert`;
  there is no update. Correct by asserting again, and withdraw with
  `origin_kind: :retraction` and `retracts_id`. Identical content is one row,
  so a retried job is safe. `:erase` exists only for a host's erasure path.
- `:erase` must be a real delete. On a base with AshArchival it becomes a soft
  delete and the plaintext stays, so such a resource must opt out of archival.
- `tenant?: true` on `:attribute_assertion` requires real Ash multitenancy,
  because the digest identity is otherwise global: two tenants' identical
  statements would be one row.
- `sensitive_value?: true` requires `digest_secret: {Module, :function, args}`,
  returning a binary; the macro raises `ArgumentError` at compile time without
  it. `content_digest` is then an HMAC-SHA256 under that secret, because an
  unsalted hash of a low-entropy value such as a government identifier can be
  brute-forced. Rotating the secret changes every digest, so a statement
  already stored would not dedupe against its re-import.
- A retraction must be written on the same golden as its target, or an unmerge
  will undo it. Only a retraction banded nil or `:admit` takes effect.
  Retracting a retraction restores its target; a retraction of a retraction
  must carry a later `observed_at` than the one it withdraws.
- A source cannot say a value is gone by asserting nil: `:assert` refuses a
  statement with no value. To say so, withdraw every statement it made, by
  retraction.
- `AshMdm.Assertions.fold/3` is the fold over those rows. Band `:review` or
  `:omit`, retracted and blank statements do not compete; expired ones do.
  Only a source's newest statement on an attribute competes, so re-asserting
  corrects a value. Date a re-import by when the source said it, not when it
  was read, or an identical value becomes a new row. Within one merge-chain
  depth a `:human` statement sorts first, so a steward's value beats an older
  import under the default `non_null`; a survivor's value still beats an
  absorbed golden's, even a person's.
  Give all stewards one `source` and record who said it in `origin_ref`: among
  people the oldest order still holds, so a user id as the `source` makes the
  first steward's value outrank every later correction.
  Late history is the catch: an import dated before the value a golden holds
  would replace it. Pass `incumbent: fn assertion -> ... end` to fold/3,
  standing/3 and `Completeness.assess/3` and the held value ranks after
  `:human` and before the oldest-first order: a person still beats it, depth
  still comes first. Mark only the materialized held value (say by
  `origin_ref`), never a whole source. A host reading values off a legacy row
  can use the same option. `most_recent` and `most_complete` still decide on
  `observed_at` and completeness; the incumbent only breaks their ties. A
  non-function raises `ArgumentError`; absent, nothing changes.
  Pass `depths:` from `chain_depths/2` so a survivor outranks what it absorbed.
  Don't rewrite an absorbed golden's assertions on merge: leave them and fold
  through the chain, so an unmerge is correct by construction.
- The attribute assertion macro ships no read policy and has no foreign key
  to the golden. A host must gate its reads on the golden, or the table
  discloses what the golden's own policies hide. Do it in the read, as a
  preparation or action filter: Ash does not authorize an `exists` written
  inside a policy, so that form lets every reader through.
- `{:completeness_profile, repo: ..., table: ..., tenant?: false}` declares,
  per golden resource and purpose, what each attribute needs and why. It has
  the same draft, validate, activate lifecycle as a mapping, and the same
  total accounting: every public attribute appears once, `required`,
  `optional` or `out_of_scope`, each with a `because`.
- `accepted_origins` is a list per requirement, not a global strength order.
  Don't add a ranking of origins to answer "is this good enough".
- `AshMdm.Completeness.assess/3` is the pure answer, one entry per required
  attribute. It judges a requirement against every competing statement holding
  the standing value, so an import later confirmed by an accepted origin or
  fresher evidence closes the gap; a different value does not. A tie names the
  statement that keeps the outcome longest, since a projected row re-judges
  only that one. `{:attribute_gap, ...}` is its rebuildable projection so a board
  can filter and count. Project with `:project`. It stores inputs, never a
  value; `gap_kind` is computed at read, so nothing has to run for a value to
  go stale. Don't add a stored status.
- The attribute gap macro ships no read policy either. Gate it on the golden.
- `{:resolver, repo: ..., table: ..., tenant?: false}` declares one way to
  produce attributes of a golden, as versioned data with the same draft,
  validate, activate lifecycle and one-active index (per golden and name). Its
  `kind` is closed (`AshMdm.Resolution.kinds/0`): `human`, `inference`,
  `judgment`, `evidence`, `enrichment`. `:validate` refuses an unknown kind,
  empty `produces`, an attribute both produced and required, a non-positive
  `cost_rank`, an empty `reference`, and attributes the golden does not have.
  `reference` is the host's own account of what runs it; the package never
  interprets it.
- `AshMdm.Resolution.plan/3` takes the gaps from `AshMdm.Completeness.gaps/3`,
  the active resolvers and the attributes already held, and answers per gap
  `:planned`, `:needs_input` or `:no_route`. Greedy by `cost_rank` then name; a
  chain resolves in rounds, a requires cycle ends in `:needs_input`. A material
  gap planned to a non-human kind comes back `needs_person: true`: the planner
  never decides a person is unnecessary. A gap's `accepted_origins` narrow the
  candidates to resolvers that can land an accepted origin (on a material gap,
  that origin is `human`); if none can, the answer is `:no_route`. Only gaps
  are planned, so a requirement that is not a gap comes back `:needs_input`
  even if a resolver could produce it. It runs nothing and stores nothing;
  executing a step and recording the attempt are host code.
- `AshMdm.Tuning.propose/3` turns judged pairs into proposed rule weights.
  Write the result with the rule set's `:create_version` and have a person
  activate it. Never apply a proposal directly: a new content hash means the
  bands must be earned again. When some rules lack labels and others are
  tuned, the weights that were earned are rescaled to keep the tuned rules'
  combined share and a floored rule stays at the floor; a rule set tuned whole
  is not rescaled. Pass the rule set's `combine:`: under `independent` it
  proposes probabilities in (0, 1), each rule's smoothed share of agreed
  pairs judged a match, and rescales nothing; that share follows the mix of
  the labelled pairs, so label pairs as the blocker produced them. Conflict
  factors are never tuned. `:create_version` keeps the predecessor's
  `combine` unless given one.
- `AshMdm.Tuning.Split` keeps a proposal from being scored on its own
  training data. `split/2` puts each judged pair on the tune or the held-out
  side by its `:id` alone (SHA-256 of `seed:id`, first 8 bytes mod 100, below
  `held_out_percent` is held out; defaults: seed `"ash_mdm.tuning.split.v1"`,
  30 percent), so a pair keeps its side across proposals. Pass only `tune` to
  `Tuning.propose/3`. Band the held-out pairs under both versions with the
  host's band table, then `measure/2` them: precision, recall and lift per
  version, or `:insufficient` with no measures and no lift below
  `minimum_held_out` (default 10). A nil ratio is no evidence, never zero.
  Record `describe/1` beside the proposal, and never change a host's seed or
  share once proposals were recorded under it: that re-splits its history.
- Score with `AshMdm.Match.judge/4` and store everything it returns on the
  candidate: `score`, `explanation`, `comparisons` and `rule_set_hash`. A rule
  nobody has written yet can only be tried on pairs that kept their
  comparisons, and they cannot be rebuilt once a record has changed. Comparisons
  hold outcomes, never values; name the fields that must never be learned from
  in `:except`, and the only ones worth a similarity in `:similar`.
- To score a judged pair under other rules, call `AshMdm.Match.rescore/3` with
  the rule set, the stored explanation, `scored_by:` the rules that produced it
  and its `comparisons:`. Never re-weight an explanation by hand: guards,
  conflicts, `min` and `combine` all change what an entry is worth.
  `{:error, {:not_replayable, names}}` means the pair cannot answer, so leave
  it out and count it.
- Show people rules in the words of `AshMdm.Match.Describe`, or the
  `AshMdm.Calculations.MatchText` calculation: `rules/2`, `consequences/3`
  (what the weights add up to under the host's bands), `changes/3`, `pair/3`
  and `proposal/2` (what a proposal was learned from and tested on). It is computed from the rule, so what a person approves is what
  runs. Do not have a model write it. Give `labels:` for field names such as
  `email_digest`, and `translate:` for another language.
- `AshMdm.Learning.propose/3` proposes a better rule set from judged pairs, and
  `{:match_rule_proposal, rule_set: ..., source: ...}` is the resource that
  stores one. The host writes an `AshMdm.Learning.Source` (its verdicts and its
  band table) and **gates `:activate` and `:reject` to a person**: nothing in
  this package activates a learned rule. Schedule `:propose` with
  `automatic: true` as the host's machinery, and treat
  `AshMdm.Errors.NothingToPropose.nothing_to_propose?/1` as success.
- After a rule set is activated, waiting pairs still carry the old score. Score
  them again and store it through the candidate's `:rescore`, which refuses a
  decided pair: with `rescore/3` from what was recorded, or with `judge/4` when
  the host still holds both records, writing its `comparisons` too.
- A merge somebody undid is a `:non_match` with `measure?: false`: it teaches,
  and it stays out of the held-out measure because nobody picked it at random.
- Inventing rules (`:induce`) needs the optional `ash_induction` dependency.
  It is **not MIT**; read its licence before adding it. Without it the learner
  only re-weighs and drops rules. With it, the search also tries rules that
  read two fields together (`AshMdm.Induction.Separate`, a separator search
  over the stored comparisons: one rule over both fields, a guarded rule, a
  guarded conflict). It reads only what `AshMdm.Match.Comparisons` recorded,
  so a field the host left out of comparisons (`:except`) is never learned
  from.
- To review the search (which pair a person should decide next, where the
  candidates disagree), pass `on_walk:` to `AshMdm.Learning.propose/3` and keep
  the last snapshot it is given (the only one with `:stop_reason`); a
  `Learning.Source` gets it through the optional `walk/5`. It covers the tune
  side only, never a held-out pair, comes whether or not anything is
  proposed, and carries `:verdicts_digest` to name the run.
- A match rule may list `"standardize"`, a closed vocabulary in
  `AshMdm.Standardize`, applied after trim and lowercase. `lei` returns nil for
  a value that fails its check, so a bad identifier counts as absent. A rule
  using `legal_suffix` should not decide a merge alone: two companies can
  share a stem. `unaccent` removes combining marks only after a Latin base
  letter, because marks in other scripts distinguish words. A blank value is
  missing, not agreement, including one a standardizer has emptied.
  `legal_suffix` strips the Italian form only as dotted `S.p.A.`; bare `spa` is
  a word.
- To match prose (a question against a catalogue item), end a rule's
  `standardize` with `tokens` and give the rule `"locale"`: the field becomes
  its distinct words, stop words dropped and stemmed (`AshMdm.Standardize.locales/0`;
  `"en"` today). An `overlap` rule with `"measure" => "jaccard"` compares the
  word sets. Negations are kept, so a `conflict` rule over the same tokens
  catches `not`. Without a locale `tokens` only splits words; `:activate`
  refuses an unknown locale, a locale without `tokens`, and a standardizer
  after `tokens`. The rule's explanation entry carries `"tokens"`, each
  field's staged and golden word lists.
- `score/3` reads two plain maps, so the second may be any reference row (a
  catalogue item, say), not only a golden record.
- A rule set's `combine` is `weighted_mean` (the default, `Σ w·c / Σ w`) or
  `independent` (`1 − Π(1 − w·c)`, each weight the probability that the
  rule's agreement alone means one entity). Score with the rule set,
  `AshMdm.Match.score(rule_set, staged, golden)`, or pass `combine:` to
  `score/4`: a scorer handed only the rules scores an `independent` set as a
  mean. A host that already owns the table needs a migration: add `combine`
  (text, not null, default `'weighted_mean'`); `mix ash.codegen` writes it.
  A set that never chose scores and hashes exactly as before.
- A `conflict` rule (`"field"`, `"factor"` in (0, 1], no weight) multiplies
  the score by its factor when both sides state the field and differ; a
  missing side is no conflict. A fuzzy rule's `"min"` makes a similarity
  below it contribute 0. An `overlap` rule with neither `measure` nor
  `threshold` agrees when the two lists share one value.
- `"unless_agreed"` and `"when_agreed"` list rule names or groups (lists of
  names, all of which must agree). The rule counts only when none agreed, or
  when one did; a suppressed rule adds nothing, not even to the mean's
  denominator. A rule agreed when its comparison reached 1, or a fuzzy rule's
  `min`. Guards are one level: they may name only unguarded evidence rules.
  The explanation entry carries `"guard"` (items and the ones that agreed),
  and `"suppressed"` with `"suppressed_by"` when it was switched off; a
  conflict entry carries `"factor"` and `"applied"`.
- `:activate` refuses a rule with an unknown kind, algorithm or standardizer,
  a non-positive weight, a duplicate name, an unknown `combine`, a factor or
  `min` outside (0, 1] or on a kind it does not apply to, a guard naming an
  unknown, conflict, guarded or its own rule, and under `independent` an
  evidence rule without a weight in (0, 1]. A missing value adds
  `"missing" => true` to that rule's explanation entry.
- Every create action on a versioned resource stamps `content_hash` with
  `AshMdm.Changes.SetContentHash`, whose `fields:` option names what the hash
  covers: `field_rules` on a mapping, `rules`, `survivorship` and `combine` on
  a rule set. `defaults:` leaves a field out while it holds its default, so
  `combine: "weighted_mean"` hashes as a set that predates it. Guards,
  factors and `min` are in the rules, so in the hash.
- To show what changed between two mapping versions, call
  `AshMdm.Mapping.Diff.diff(old, new)`. It compares the target and each field
  rule by the field it writes, and returns plain maps (`aspect`, `kind`,
  `subject`, `option`, `from`, `to`). `aspects/0` gives English labels to
  translate in the host's catalogue. Rule order is not a change, because rules
  do not chain. An empty list is not identity: compare `content_hash` for that.
- `AshMdm.Survivorship.resolve/2` returns `%{merged:, provenance:}`.
  `provenance` is the per-attribute winner and strategy: record it with the
  merge rather than discarding it.
- Thresholds (match bands) are never literals in package code — they are host
  band-table decisions. The package carries scores and explanations only.
- A `:match_rule_set`'s one-active partial unique index is the macro's, so a
  host needs a migration for it: run `mix ash.codegen` after upgrading.
- Match candidates: the machine `:update` writes `:band` and the machine
  statuses (`:pending`, `:auto_merged`, `:superseded`); it refuses to set
  `:confirmed` or `:rejected`. Those are a person's acts, on actions the host
  defines and gates. `:record_verdict_ref` only stamps `human_verdict_ref`
  after such a decision has committed.
- To check a band table without bias, draw some of the pairs it would admit or
  omit at random (by the candidate's id, never by anything about the pair) and
  send them to a person instead: the machine `:update` sets `band: :review` and
  `audit_of`, the band the table gave. Hide the score from that person. An
  audited pair refuses `:rescore`, so the person decides the pair that was drawn.
- A match candidate pairs a golden with a staged record (`:create`) or with
  another golden of the same `golden_resource` (`:create_golden_pair`): exactly
  one of `staged_record_id` and `other_golden_id` is set, enforced by
  `AshMdm.Validations.ExactlyOnePairing` and by a host check constraint. A
  golden pair is stored with `golden_id < other_golden_id`, a self-pair is
  refused, and the reversed pair is the same candidate (identity
  `:one_golden_pair`; a second create is an identity error). The host owns the
  DDL: `staged_record_id` nullable, `other_golden_id uuid`, a check
  `(staged_record_id IS NULL) <> (other_golden_id IS NULL)`, a unique index
  `<table>_one_golden_pair_index` on `(golden_resource, golden_id,
  other_golden_id) WHERE other_golden_id IS NOT NULL`, plus
  `identity_wheres_to_sql one_golden_pair: "other_golden_id IS NOT NULL"` in
  its `postgres` block. Staged candidates and `:one_pair` are unchanged. A bulk
  upsert must not carry one pair twice in a batch, in either order: Postgres
  refuses the whole batch.
- `AshMdm.Explain.statement/4` explains a golden attribute and
  `AshMdm.Explain.match/3` a match candidate's score, as an
  `AshProvenance.Explanation`. Neither reads anything: read every record as
  the reader and pass it, or `:unreadable`, `nil`, `{:erased, receipt}` or
  `{:error, reason}`, each of which becomes a typed gap. Pass a hidden field as
  `%Ash.ForbiddenField{}` or `:masked`, never as nil, which would read as
  absent. Pass every assertion the fold reads, all attributes and the whole
  merge chain, with the same `depths:` and `incumbent:` the host folds with,
  or the answer explains a different value.
- A competing statement is shown by origin kind, source and date, never its
  value. A compared value is never shown: pass `digest:` a function that keys
  it under the golden's erasure scope (`{:ok, %{scope:, digest:}}`), and key
  both sides of a candidate under that one scope. Return `:erased` once that
  key is gone: the value is then named without a digest, as one whose key
  went with the erased golden, not as an erased value (pass an erased record
  itself as `{:erased, receipt}`). Never return an unkeyed hash: it is refused.
- `readable?:` answers `true`, `false`, or `{:error, reason}` when the read
  failed (a `:failed` gap rather than `:unreadable`; `reason` is never copied).
- Write `origin_ref` with the keys in `AshMdm.OriginRef` (`source_record_id`,
  `source_object_id`, `staged_record_id`, `projector`, `correlation_id`,
  `held`, `source`). Other keys are allowed and never reach an explanation.
  Pass `readable?:` to `statement/4` so a source record the reader may not
  read is an `:unreadable` gap rather than an address.
- Merging golden records is host code; the package neither merges nor
  deletes rows. The mapping validator skips the CDM merge columns (`merged`,
  `master_id`) along with the other system columns when it checks total
  accounting.

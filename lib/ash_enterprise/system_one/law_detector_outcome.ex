defmodule AshEnterprise.SystemOne.LawDetectorOutcome do
  @moduledoc """
  One recorded outcome of a law detector over one source line — the corpus
  the law-detector Space mines (ADR 0096; the synthesis plan's S3).

  The iron-laws judge is pure and stateless: its hits exist only during a
  run, its baseline is a hand-reviewed allow-list, and nothing remembers
  what the detectors saw. This table is the missing corpus, written by
  machinery, append-only, in the S1 refutation-ledger style: digests and
  references, plus the matched line's trimmed text — code, not a person's
  prose and no record's values (the repo's baseline JSON already carries
  exactly these texts).

  `outcome` is one of `:hit` (the judge fired and the baseline does not
  cover it), `:baselined` (the judge fired and the baseline's reviewed
  exception covers it — imported from `scripts/iron-laws.baseline.json`)
  and `:miss` (a line of the same shape that no detector may match; the
  false-negative denominator). `run_digest` names the recording run; the
  baseline import records it as `"baseline_import"`.

  The Space reads this table and nothing else — mining never touches the
  live tree, which is the phase's kill criterion. Erasure of a file leaves
  the rows; they are references and code lines, safe by construction
  (ADR 0067).
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    ownership: :none,
    lifecycle?: false,
    archival?: false,
    policies?: false

  postgres do
    table "system_one_law_detector_outcomes"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:organization_id, :law_id],
        name: "system_one_law_detector_outcomes_tenant_law_idx"
    end
  end

  # ADR 0032: the text is the code line a detector matched (the baseline
  # JSON carries the same strings in the repository); everything else is
  # digests and references.
  greenmask do
    keep(:line_text,
      because: "the trimmed code line the detector matched; no person or record values"
    )
  end

  attributes do
    uuid_primary_key :id

    attribute :law_id, :string do
      allow_nil? false
      public? true
      description "The law id the outcome concerns (core numbering or a project id)."
    end

    attribute :file, :string do
      allow_nil? false
      public? true
      description "The repo-relative path the line came from."
    end

    attribute :line_digest, :string do
      allow_nil? false
      public? true

      description "SHA-256 over the trimmed line text: the identity of the line, so two recordings of the same line collapse."
    end

    attribute :line_text, :string do
      allow_nil? false
      public? true
      constraints trim?: false

      description "The trimmed line text, byte-faithful. The Space evaluates detector candidates against exactly this."
    end

    attribute :tier, :atom do
      allow_nil? true
      public? true
      constraints one_of: [:definite, :likely, :review]
      description "The detector tier that fired, when the outcome came from a judge run."
    end

    attribute :outcome, :atom do
      allow_nil? false
      public? true
      default :hit
      constraints one_of: [:hit, :baselined, :miss]

      description "hit: fired and unbaselined. baselined: fired under a reviewed exception. miss: a line no detector may match."
    end

    attribute :run_digest, :string do
      allow_nil? true
      public? true

      description "Digest of the recording run's identity (tree or diff base); \"baseline_import\" for the seeded rows."
    end

    attribute :recorded_by, :string do
      allow_nil? false
      public? true
      default "ash_induction"
      description "The machinery that recorded the outcome."
    end

    create_timestamp :recorded_at
  end

  policies do
    # Recording is machinery the platform may run on its own.
    bypass AshPlatform.Security.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if AshPlatform.Security.Checks.RoleGrant
      authorize_if AshPlatform.Security.Checks.SharedWithActor
      authorize_if AshPlatform.Security.Checks.HierarchyGrant
    end
  end

  actions do
    read :read do
      primary? true
    end

    read :for_law do
      description "Every recorded outcome for one law id, newest first."
      argument :law_id, :string, allow_nil?: false

      filter expr(law_id == ^arg(:law_id))
      prepare build(sort: [recorded_at: :desc])
    end

    create :record do
      description "Machinery records one detector outcome: digests travel with the line text."

      accept [
        :law_id,
        :file,
        :line_digest,
        :line_text,
        :tier,
        :outcome,
        :run_digest,
        :recorded_by
      ]
    end

    destroy :destroy do
      description "Drops one recorded outcome — corpus hygiene, not history rewriting."
    end
  end
end

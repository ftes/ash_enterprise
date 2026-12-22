defmodule AshEnterprise.Compliance.RuleTrial do
  @moduledoc """
  What a draft rule-set revision would change, measured against the recorded evaluations
  (ADR 0077, the third kind of candidate).

  `measure` compiles the organization's policy bundle as it would be with the draft in force,
  answers the recorded evaluations again under it (`AshCompliance.RuleSet.Trial`, over
  `AshRules.Replay`), and keeps the result: this row, the impact report, and one
  `AshEnterprise.Compliance.RuleTrialFlip` for each answer that would not be the same. It
  writes nothing else. `AshEnterprise.Compliance.RuleTrial.Measurement` says what is read.

  Each measurement is a row of its own and is never edited, so an acknowledgement
  (`AshEnterprise.Compliance.RuleTrialAcknowledgement`) belongs to the report it was given on.
  A draft measured again starts with none.

  `put_into_force` makes the draft the active revision of its name and the bundle compiled
  with it the organization's active one, in one transaction. It refuses while

    * the report is missing, errored, failed, malformed or not current
      (`AshEnterprise.Compliance.RuleTrial.Gate`);
    * the person acting wrote the draft, alone or with others, or nobody is on record as its
      author (`AshEnterprise.Compliance.Authorship`);
    * a flip has no acknowledgement, and says how many have none;
    * the bundle that comes out does not decide by the rules that were measured.

  It is a person's act, and so are measuring and acknowledging. The package's own
  `AshCompliance.Resources.RuleSetRevision.activate` asks for no trial: the seeds and other
  code call it without one, and no page, API or tool offers it. A caller who wants the trial
  to be required calls `put_into_force`. It does refuse the draft's authors, as this act does.

  Findings are not rewritten. They are projected from events, so each one takes the new
  answer with the next event about its subject.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Compliance,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    human_only: [:measure, :put_into_force]

  alias AshEnterprise.Compliance.RuleTrial.{Calculations, Changes, Measurement}
  alias AshEnterprise.Compliance.RuleTrialFlip
  alias AshEnterprise.Execution.Changes.ByAPerson

  postgres do
    table "compliance_rule_trials"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:rule_set_revision_id, :measured_at]
    end

    references do
      reference :measured_by, on_delete: :nilify
      reference :put_into_force_by, on_delete: :nilify
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    keep(:counts, because: "how many cases of each kind; no record values")
    keep(:sample, because: "how many evaluations were read; no record values")
    keep(:warnings, because: "rule ids and rule set names; no record values")
  end

  actions do
    defaults [:read]

    read :for_revision do
      description "The measurements of one draft, the newest first."
      argument :rule_set_revision_id, :uuid, allow_nil?: false, public?: true
      prepare build(sort: [measured_at: :desc, id: :desc])
      filter expr(rule_set_revision_id == ^arg(:rule_set_revision_id))
    end

    create :measure do
      description "Answer the recorded evaluations again as if the draft revision were in force."
      accept [:rule_set_revision_id]

      argument :cap, :integer do
        public? true
        default Measurement.default_cap()
        constraints min: 1, max: Measurement.max_cap()
        description "How many recorded evaluations to read, the newest first."
      end

      change {ByAPerson, act: "measure a rule set"}
      change Changes.Measure
    end

    update :put_into_force do
      description "Make the measured draft the active revision, and its bundle the active one."
      accept []
      require_atomic? false

      change {ByAPerson, act: "put a rule set into force"}
      change Changes.PutIntoForce
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :rule_set_revision_id, :uuid do
      allow_nil? false
      public? true
      description "The draft that was measured (AshCompliance.Resources.RuleSetRevision)."
    end

    attribute :revision_name, :string do
      allow_nil? false
      public? true
    end

    attribute :revision, :string do
      allow_nil? false
      public? true
    end

    attribute :candidate_hash, :string do
      public? true

      description "The content hash of the draft's rules as they were read, or nil if they do not decode."
    end

    attribute :effective_hash, :string do
      public? true

      description "The hash of what the organization would decide by with the draft in force (AshCompliance.RuleSet.Trial.rules_hash/1)."
    end

    attribute :measured_at, :utc_datetime_usec do
      allow_nil? false
      public? true
    end

    attribute :error, :string do
      public? true
      description "Why nothing could be measured. A report with an error holds no flips."
    end

    attribute :counts, :map do
      allow_nil? false
      public? true

      description "How many cases of each kind (AshCompliance.RuleSet.Trial.kinds/0), each kind present."
    end

    attribute :sample, :map do
      allow_nil? false
      public? true

      description "taken: evaluations read; cap; truncated: whether the cap cut them; outside: evaluations other rule sets made, which a trial of this one says nothing about."
    end

    attribute :warnings, {:array, :map} do
      allow_nil? false
      default []
      public? true

      description "What the rule sets would leave to their order with the draft in force: two of one layer that declare one rule differently, or two active revisions of one shared set (AshCompliance.Compiler.warnings/1). Each names the rule (term) and the rule sets (value), the one that applies first."
    end

    attribute :flips_digest, :string do
      allow_nil? false
      public? true
      description "SHA-256 over the flips, so that a report that lost or gained one is refused."
    end

    attribute :put_into_force_at, :utc_datetime_usec do
      public? true
    end

    attribute :policy_bundle_id, :uuid do
      public? true
      description "The bundle that went into force with the draft."
    end
  end

  relationships do
    belongs_to :measured_by, AshEnterprise.Accounts.User do
      public? true
      attribute_public? true
    end

    belongs_to :put_into_force_by, AshEnterprise.Accounts.User do
      public? true
      attribute_public? true
    end

    has_many :flips, RuleTrialFlip do
      public? true
      sort position: :asc
    end
  end

  calculations do
    calculate :refusal, :string, Calculations.Refusal do
      public? true

      description "Why the reader cannot put the draft into force on this report, or nil when they can. It compiles the rules, so load it for one report and not for a list."
    end
  end

  aggregates do
    count :flip_count, :flips do
      public? true
    end

    count :unacknowledged_count, :flips do
      public? true
      filter expr(not acknowledged)
    end

    count :unacknowledged_high_count, :flips do
      public? true
      filter expr(not acknowledged and high_severity)
      description "The ones that each need an acknowledgement of their own."
    end
  end
end

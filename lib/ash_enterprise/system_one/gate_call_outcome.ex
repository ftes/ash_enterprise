defmodule AshEnterprise.SystemOne.GateCallOutcome do
  @moduledoc """
  One recorded tool-call request and how it settled — the corpus the
  gate-question Space mines (ADR 0096; the synthesis plan's S3, second
  half).

  The pre-flight gate (`AshAgentTools.Gate`) is pure and stateless: its
  tables answer from files, and nothing remembers what was asked or what
  the person decided. This table is the missing corpus, written by
  machinery, append-only, in the `LawDetectorOutcome` style: the command
  as the gate's own normalisation writes it (`AshAgentTools.Gate.Request.
  command_input/1` — code, not a person's prose), paths and repo kinds,
  plus digests and references and no record's values.

  `table_decision` and `rule_id` record what the gate's tables answered
  (`allow | ask | deny | defer`), when they were consulted; `settled` is
  the label the Space learns from: `:approved` means the call SHOULD have
  been allowed, `:refused` means it SHOULD be denied — whatever the tables
  said. `session_ref` groups one working session's calls; the Gate 0 split
  draws its keys from it, so the session co-varies the way one file's
  lines do.

  The Space reads this table and nothing else — mining never touches the
  live tree or a real gate, which is the phase's kill criterion. Erasure
  of a session leaves the rows; they are digests, commands and paths, safe
  by construction (ADR 0067).
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    ownership: :none,
    lifecycle?: false,
    archival?: false,
    policies?: false

  postgres do
    table "system_one_gate_call_outcomes"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:organization_id, :session_ref],
        name: "system_one_gate_call_outcomes_tenant_session_idx"
    end
  end

  # ADR 0032: the command is the normalized tool-call text (what the gate's
  # own tables match); everything else is digests and references.
  greenmask do
    keep(:command_input,
      because: "the normalized command the gate's rules match; no person or record values"
    )

    keep(:path, because: "the repo-relative path the call touched; no person or record values")
  end

  attributes do
    uuid_primary_key :id

    attribute :request_digest, :string do
      allow_nil? false
      public? true

      description "SHA-256 over tool, command, path and repo kind: the identity of the request, so two recordings of one call collapse."
    end

    attribute :tool, :string do
      allow_nil? false
      public? true

      description ~S(The normalised tool name: editing tools fold into "edit", shell tools into "bash".)
    end

    attribute :command_input, :string do
      allow_nil? false
      public? true
      constraints trim?: false

      description ~S(The command as `Gate.Request.command_input/1` writes it — the text the table's rules match. Empty for non-bash tools.)
    end

    attribute :path, :string do
      allow_nil? false
      public? true
      constraints trim?: false, allow_empty?: true
      default ""
      description "One path the call touches, relative to its repository root; empty for none."
    end

    attribute :repo_kind, :atom do
      allow_nil? true
      public? true
      constraints one_of: [:first_party, :community_fork, :private]

      description "The repository kind the gate classified, nil when unclassified — unknown never folds into a kind."
    end

    attribute :session_ref, :string do
      allow_nil? false
      public? true
      description "The session the call came from; the Gate 0 split draws its keys from this."
    end

    attribute :table_decision, :atom do
      allow_nil? true
      public? true
      constraints one_of: [:allow, :ask, :deny, :defer]

      description "What the gate's tables answered, when they were consulted. Lineage, not the label."
    end

    attribute :rule_id, :string do
      allow_nil? true
      public? true
      description "The rule that answered, when one did."
    end

    attribute :settled, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:approved, :refused]

      description "The label: approved means the call should have been allowed; refused means it should be denied."
    end

    attribute :run_digest, :string do
      allow_nil? true
      public? true
      description "Digest of the recording run's identity; \"manual\" for fixture rows."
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

    create :record do
      description "Machinery records one settled tool-call outcome: the command as the gate normalises it."

      accept [
        :request_digest,
        :tool,
        :command_input,
        :path,
        :repo_kind,
        :session_ref,
        :table_decision,
        :rule_id,
        :settled,
        :run_digest,
        :recorded_by
      ]
    end

    destroy :destroy do
      description "Drops one recorded outcome — corpus hygiene, not history rewriting."
    end
  end
end

defmodule AshEnterprise.Induction.Verdict do
  @moduledoc """
  What a person says of one candidate on one case of a finished walk: confirm, reject or
  unsure, with a reason (ADR 0096).

  ## Advisory

  Nothing that decides reads it. No evaluation, policy, gate or search does, and neither the
  order nor a status of `AshEnterprise.Induction.ReviewCase` follows from it
  (`test/ash_enterprise/induction/verdict_test.exs` holds both). It changes no recorded
  answer, refutes nothing and rejects no proposal: a proposal is rejected by its own
  `:reject`, and only that keeps a key from being filed again (ADR 0079).

  ## A second verdict by the same person

  It is their present opinion, and the first stays as what they said then. `record` is the
  only write: a verdict is never edited or removed. `current?` is true of a person's latest
  verdict on a candidate and a case, whichever walk it was given on. Two people's verdicts
  stand side by side and are never added up here.

  ## Who may

  `record` is self-service (ADR 0052) for what the person can read: the walk is read as them
  (`AshEnterprise.Induction.Reader`), and a walk, case or candidate that is not in what they
  read is refused. It is for a person acting as themselves: no system actor and no engine
  reaches it (`human_only`, ADR 0059), and no automation principal or call from inside an
  agent's work does (`AshEnterprise.Execution.Changes.ByAPerson`).

  A verdict is read by its author and by a grant, and only where the reader may also read the
  walk and the case it is about (`AshEnterprise.Induction.Preparations.ReadableCases`).

  The reason can be erased: it is sealed under its author's erasure scope (ADR 0024).
  Shredding that scope leaves who said what of which case, and not why.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.SystemOne,
    ownership: :user_owned,
    lifecycle?: false,
    archival?: false,
    self_service: [:read, :record],
    human_only: [:record],
    extra_extensions: [AshCloak]

  postgres do
    table "induction_verdicts"
    repo AshEnterprise.Repo

    references do
      reference :erasure_scope, on_delete: :restrict
    end

    custom_indexes do
      index [:case_ref, :candidate_key]
    end
  end

  cloak do
    vault({AshEnterprise.Erasure.Vault, :resolve, []})
    attributes [:reason]
    encrypt_nil?(false)
  end

  actions do
    defaults [:read]

    create :record do
      description "Say whether a candidate is right about a case, and why."
      accept [:space, :run_ref, :case_ref, :candidate_key, :verdict, :reason]

      change AshEnterprise.Induction.Changes.ReviewedSubject
      change {AshEnterprise.Execution.Changes.ByAPerson, act: "give a verdict"}
    end
  end

  preparations do
    prepare AshEnterprise.Induction.Preparations.ReadableCases
  end

  changes do
    change set_attribute(:owner_id, actor(:id)), on: [:create]
    change AshEnterprise.Execution.Changes.SealingScope, on: [:create]
    change {AshEnterprise.Erasure.Changes.SealUnderScope, fields: [:reason]}, on: [:create]
  end

  attributes do
    uuid_primary_key :id

    attribute :space, :string do
      allow_nil? false
      public? true
      description "The search space, e.g. \"laws\"."
    end

    attribute :run_ref, :string do
      allow_nil? false
      public? true
      description "The walk the person was looking at."
    end

    attribute :case_ref, :uuid do
      allow_nil? false
      public? true
      description "The recorded case."
    end

    attribute :candidate_key, :string do
      allow_nil? false
      public? true
      description "The candidate's content digest."
    end

    attribute :verdict, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:confirm, :reject, :unsure]
      description "What the person thinks of the candidate's answer for the case."
    end

    attribute :reason, :string do
      allow_nil? false
      public? true
      sensitive? true
      constraints max_length: 2000
      description "Why, in the person's words."
    end
  end

  calculations do
    calculate :current?,
              :boolean,
              expr(
                not exists(
                  AshEnterprise.Induction.Verdict,
                  owner_id == parent(owner_id) and space == parent(space) and
                    case_ref == parent(case_ref) and candidate_key == parent(candidate_key) and
                    (created_on > parent(created_on) or
                       (created_on == parent(created_on) and id > parent(id)))
                )
              ) do
      public? true
      description "Whether this is its author's latest verdict on the candidate and the case."
    end
  end

  relationships do
    belongs_to :erasure_scope, AshEnterprise.Erasure.Scope do
      public? true
      attribute_writable? false
      description "The erasure scope `reason` is sealed under."
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    keep(:encrypted_reason,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )
  end
end

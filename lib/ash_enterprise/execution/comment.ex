defmodule AshEnterprise.Execution.Comment do
  @moduledoc """
  What a person says about a piece of agent work: one comment on a step of a run's journal,
  or on a named part of this application's own declarations, by its symbol id
  (`ash:v0:<module>#<path>`, docs/AST-CHECK.md).

  ## Nothing that runs reads it

  A comment is for people. It is not a message to the run, an answer to a question, an
  approval or a reason for one:

    * the model reads a run's journal (`AshEnterprise.Execution.Step`), and a comment is not
      in it;
    * recording one moves nothing: no status, no job, no task;
    * it is in no tool and no trace, and it has no address an agent's lookup could ask about
      (`AshEnterprise.Provenance.Registry` leaves it out), so no model is handed one by
      reading about its own work.

  To tell a run something, decide its review with a note, or answer its question. To stop it,
  `pause` or cancel it.

  ## Append-only

  `record` is the only write. A comment is never edited or removed, and a second one corrects
  the first. Its text can still be erased: it is sealed under the run's erasure scope, since it
  is about what the run held, or under its author's own when it names no run
  (`AshEnterprise.Execution.Changes.SealingScope`, ADR 0024). Shredding that scope leaves who
  commented, when and on what, and not what they said.

  ## Who may

  `record` is self-service (ADR 0052) for what the person can read: the step is read as them,
  and one they cannot read is refused as if it did not exist. It is for a person acting as
  themselves: no system actor and no engine reaches it (`human_only`, ADR 0059), and no
  automation principal or call from inside an agent's work does
  (`AshEnterprise.Execution.Changes.ByAPerson`). A comment is read by its author, by whoever
  started the run it is on (`AshEnterprise.Security.Checks.CommentOnOwnRun`), and by a grant.

  A symbol id is checked for its form and not looked up: a comment may be about a declaration
  that has since been renamed or removed.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Execution,
    ownership: :user_owned,
    lifecycle?: false,
    archival?: false,
    self_service: [:read, :record],
    human_only: [:record],
    extra_grants: [AshEnterprise.Security.Checks.CommentOnOwnRun],
    extra_extensions: [AshCloak]

  # The grammar of a symbol id, as `mix ast.check` reads it.
  @symbol_id ~r|\Aash:v0:[A-Z][A-Za-z0-9_.]*#[^\s#/]+(/[^\s#/]+)*\z|

  postgres do
    table "exec_comments"
    repo AshEnterprise.Repo

    references do
      reference :run, on_delete: :restrict
      reference :step, on_delete: :restrict
      reference :erasure_scope, on_delete: :restrict
    end

    custom_indexes do
      index [:run_id]
      index [:symbol_id]
    end

    check_constraints do
      check_constraint :step_id, "exec_comments_one_subject",
        check: "(step_id IS NULL) <> (symbol_id IS NULL)",
        message: "is on a step or on a symbol, and not both"
    end
  end

  cloak do
    vault({AshEnterprise.Erasure.Vault, :resolve, []})
    attributes [:body]
    encrypt_nil?(false)
  end

  actions do
    defaults [:read]

    create :record do
      description "Comment on a step of a run, or on a declaration by its symbol id."
      accept [:step_id, :symbol_id, :body]

      change AshEnterprise.Execution.Changes.CommentSubject
      change {AshEnterprise.Execution.Changes.ByAPerson, act: "comment"}
    end
  end

  changes do
    change set_attribute(:owner_id, actor(:id)), on: [:create]
    change AshEnterprise.Execution.Changes.SealingScope, on: [:create]
    change {AshEnterprise.Erasure.Changes.SealUnderScope, fields: [:body]}, on: [:create]
  end

  attributes do
    uuid_primary_key :id

    attribute :body, :string do
      allow_nil? false
      public? true
      sensitive? true
      constraints max_length: 4000
      description "What the person said."
    end

    attribute :symbol_id, :string do
      public? true
      constraints max_length: 512, match: @symbol_id
      description "The declaration commented on, when it is not a step: `ash:v0:<module>#<path>`."
    end
  end

  calculations do
    calculate :recorded?, :boolean, expr(erasure_scope.status == :active) do
      public? true

      description "False once the comment's erasure scope is shredded: `body` then reads as erased."
    end
  end

  relationships do
    belongs_to :step, AshEnterprise.Execution.Step do
      public? true
      description "The step commented on, when it is not a declaration."
    end

    belongs_to :run, AshEnterprise.Execution.Run do
      public? true
      attribute_writable? false
      description "The run the step belongs to."
    end

    belongs_to :erasure_scope, AshEnterprise.Erasure.Scope do
      public? true
      attribute_writable? false
      description "The erasure scope `body` is sealed under."
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    keep(:encrypted_body,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )

    keep(:symbol_id,
      because: "the name of a declaration in this application's own code, never a person's data"
    )
  end
end

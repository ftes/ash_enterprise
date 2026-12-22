defmodule AshEnterprise.Execution.FilePatch do
  @moduledoc """
  One changed file of a coder run's workspace, kept so a reviewer can be shown it and an
  approval can bind it (ADR 0082, "A file edit is a patch set"): one row per changed path, in
  table `exec_agent_file_patches`. Written once by machinery when the run completes
  (`record`, `machinery_only`), never changed.

    * **The patch is sealed** under the run's erasure scope, as `ToolCall.args` and `result`
      are (ADR 0024). The path, the kind of change and the counts stay readable: a reviewer
      sees which files changed without opening any.
    * **`patch_digest` is keyed.** An HMAC under `AshEnterprise.Execution.DigestKey` of the
      scope, over the path, the change, the counts and the patch (or, for a file too large to
      keep, its before and after blob digests). A bare digest of known content could be guessed;
      a shredded scope can no longer recompute it. The edit set's digest is taken over these, in
      `seq` order.
    * **A file too large to keep** is stored as its path, its counts, its before and after blob
      digests and `too_large: true`, with no patch, never truncated. The limit is
      `AshEnterprise.Execution.FilePatches.limit/0`.
    * **Not audited** (`audit?: false`): it is a ledger of its own, like the tool-call journal.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Execution,
    ownership: :user_owned,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    lineage?: false,
    self_service: [:read],
    machinery_only: [:record],
    extra_extensions: [AshCloak]

  # GAP: a sealed per-file patch store (ash_agent#92) is general (any host with a coder run needs it), with no
  # product noun. It belongs in `ash_agent` as `AshAgent.FilePatch`, beside `AshAgent.ToolCall`
  # and `AshAgent.Checkpoint`. Local until the second use, then moved up (ADR 0070, 0/1/N).

  postgres do
    table "exec_agent_file_patches"
    repo AshEnterprise.Repo

    references do
      reference :run, on_delete: :restrict
      reference :workspace, on_delete: :restrict
      reference :erasure_scope, on_delete: :restrict
    end

    custom_indexes do
      index [:run_id]
    end
  end

  cloak do
    vault({AshEnterprise.Erasure.Vault, :resolve, []})
    attributes [:patch]
    encrypt_nil?(false)
  end

  actions do
    defaults [:read]
    default_accept []

    create :record do
      description "Keep one changed file of a run: its sealed patch, or a too-large marker."

      accept [
        :run_id,
        :workspace_id,
        :seq,
        :path,
        :from_path,
        :change,
        :additions,
        :deletions,
        :before_digest,
        :after_digest,
        :too_large,
        :byte_size,
        :patch
      ]

      change AshEnterprise.Execution.Changes.FromRunId
      change AshEnterprise.Execution.Changes.DigestFilePatch
      change {AshEnterprise.Erasure.Changes.SealUnderScope, fields: [:patch]}
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :run_id, :uuid do
      allow_nil? false
      public? true
    end

    attribute :workspace_id, :uuid, public?: true

    attribute :seq, :integer do
      allow_nil? false
      public? true
      constraints min: 1
      description "The file's place in the run's patch set, from 1."
    end

    attribute :path, :string do
      allow_nil? false
      public? true
      constraints max_length: 4096
    end

    attribute :from_path, :string do
      public? true
      constraints max_length: 4096
      description "The path before a rename."
    end

    attribute :change, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:added, :modified, :deleted, :renamed]
    end

    attribute :additions, :integer,
      allow_nil?: false,
      public?: true,
      default: 0,
      constraints: [min: 0]

    attribute :deletions, :integer,
      allow_nil?: false,
      public?: true,
      default: 0,
      constraints: [min: 0]

    attribute :before_digest, :string, public?: true
    attribute :after_digest, :string, public?: true

    attribute :too_large, :boolean do
      allow_nil? false
      public? true
      default false
    end

    attribute :patch, :string do
      public? true
      sensitive? true
      description "The file's unified diff, sealed. Nil for a file too large to keep."
    end

    attribute :byte_size, :integer, public?: true, constraints: [min: 0]

    attribute :patch_digest, :string do
      public? true
      writable? false
      description "Keyed digest of this file's change; nil until sealed."
    end

    create_timestamp :recorded_at, public?: true
  end

  identities do
    identity :unique_seq, [:run_id, :seq]
    identity :unique_path, [:run_id, :path]
  end

  relationships do
    belongs_to :run, AshEnterprise.Execution.Run do
      public? true
      define_attribute? false
    end

    belongs_to :workspace, AshEnterprise.Execution.Workspace do
      public? true
      define_attribute? false
    end

    belongs_to :erasure_scope, AshEnterprise.Erasure.Scope do
      public? true
    end
  end

  greenmask do
    keep(:encrypted_patch,
      because:
        "ciphertext sealed under an erasure-scope key; a copy's scope keys are replaced (Erasure.Key.wrapped_key), so it cannot be opened there"
    )
  end
end

defmodule AshEnterprise.Quality.JourneyRun do
  @moduledoc """
  One run of one journey in one locale, kept (`AshEnterprise.Journeys.RunStore`), in
  table `quality_journey_runs`: what the run was, whether a reader may take it as
  evidence (`AshJourneys.RunEvidence`), and the SHA-256 of its manifest and of each of
  its figures, whose bytes are immutable versions in the evidence store.

    * `run_id`, `journey`, `locale` and `attempt` are the run's key
      (`AshJourneys.RunEvidence.key/1`): one row per key, ever. A replayed or
      re-recorded run under a key already kept is refused, so it never refreshes the
      run kept first.
    * `commit`, `tree_id` and `clean` are the checkout the run ran from; `environment`
      and `stack` where it ran.
    * `evidence` is false for a run a reader may not take as evidence, and `reasons`
      say why (`%{"code" => ..., "message" => ...}`). Such a run is kept for diagnosis.
    * `manifest_sha256` addresses the manifest's bytes, a version of kind
      `"journey-run-manifest"`; `figures` lists each figure's key and `file_sha256`, a
      version of kind `"journey-figure"`.

  Append-only and machinery-only: `record` is run by the `oban` system actor, there is
  no update or destroy, and reading follows the grant union. Untenanted: runs come from
  a seeded world or a deployment's own journey, and document the product, not an
  organization's data.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Quality,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    machinery_only: [:record]

  postgres do
    table "quality_journey_runs"
    repo AshEnterprise.Repo
  end

  actions do
    defaults [:read]

    create :record do
      description "Keep one run of a journey, once."

      accept [
        :run_id,
        :journey,
        :locale,
        :attempt,
        :commit,
        :tree_id,
        :clean,
        :environment,
        :stack,
        :status,
        :evidence,
        :reasons,
        :manifest_sha256,
        :figures
      ]
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :run_id, :string do
      allow_nil? false
      public? true
      constraints max_length: 255
    end

    attribute :journey, :string do
      allow_nil? false
      public? true
      constraints max_length: 255
    end

    attribute :locale, :string do
      allow_nil? false
      public? true
      constraints max_length: 32
    end

    attribute :attempt, :integer do
      allow_nil? false
      public? true
      constraints min: 1
    end

    attribute :commit, :string do
      allow_nil? false
      public? true
      constraints match: ~r/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/
      description "The full SHA of the commit the run ran from."
    end

    attribute :tree_id, :string do
      public? true
      constraints match: ~r/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/
      description "The SHA of the commit's git tree, when the run recorded one."
    end

    attribute :clean, :boolean do
      public? true
      description "Whether the checkout had no change; nil when the run could not tell."
    end

    attribute :environment, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:test, :staging, :operated]
    end

    attribute :stack, :string do
      public? true
      constraints max_length: 255
    end

    attribute :status, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:passed, :failed, :errored]
    end

    attribute :evidence, :boolean do
      allow_nil? false
      public? true
    end

    attribute :reasons, {:array, :map} do
      allow_nil? false
      public? true
      default []
    end

    attribute :manifest_sha256, :string do
      allow_nil? false
      public? true
      constraints match: ~r/\A[0-9a-f]{64}\z/
    end

    attribute :figures, {:array, :map} do
      allow_nil? false
      public? true
      default []
    end
  end

  identities do
    identity :unique_run, [:run_id, :journey, :locale, :attempt]
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    keep(:reasons,
      because:
        "a fixed reason code and a message built from the run's own journey, step and tree names; no person's data"
    )

    keep(:figures,
      because: "each figure's key and SHA-256; the figure bytes stay in the evidence store"
    )
  end
end

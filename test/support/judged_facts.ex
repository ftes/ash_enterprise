defmodule AshEnterprise.Test.JudgedFacts do
  @moduledoc """
  One admitted fact with the whole chain behind it, made through the host's own
  seams: an evidence document, an observation citing its atoms, the recorded DMN
  evaluation, the banding step and the materialiser. Used by the judged-fact
  explainer's tests and the facts surface's lineage tests.
  """

  import AshEnterprise.SystemOne.Support, only: [evidence_document: 1, record!: 1]

  require Ash.Query

  alias AshEnterprise.Decisions.Evaluation
  alias AshEnterprise.SystemOne.Banding.Step
  alias AshEnterprise.SystemOne.Fact
  alias AshEnterprise.SystemOne.TestSupport.Standard
  alias AshJudgments.Registry.Info

  @doc "The band table's recorded content hash, for certifying it in a test."
  def content_hash, do: "sha256:" <> String.duplicate("a", 64)

  @doc """
  An admitted fact in `tenant`, banded through `definition` (a published band
  table). `opts`: `:evaluation` overrides what the recorded evaluation says;
  `:atoms?` false records an observation that cites no atoms.

  Returns `%{fact:, banding:, evaluation:, observation:, document:}`.
  """
  def judged_fact!(definition, tenant, opts \\ []) do
    document =
      evidence_document([
        "Fix the bug #{System.unique_integer([:positive])}",
        "Add a test #{System.unique_integer([:positive])}"
      ])

    atom_ids = if Keyword.get(opts, :atoms?, true), do: document.atom_ids, else: []
    observation = record!(tenant: tenant, atom_ids: atom_ids)

    recorded =
      Evaluation.create!(
        Map.merge(
          %{
            definition_id: definition.id,
            definition_key: definition.key,
            definition_version: definition.version,
            matched_rule_ids: ["rule_imperative"],
            hit_policy: "UNIQUE"
          },
          Keyword.get(opts, :evaluation, %{})
        ),
        tenant: tenant,
        authorize?: false
      )

    resolver = fn _family, _tenant, _inputs ->
      {:ok,
       %{
         band_table: %{
           "definition_key" => definition.key,
           "definition_version" => "1",
           "content_hash" => content_hash(),
           "definition_id" => definition.id,
           "tenant_fork" => nil
         },
         outputs: %{"band" => "admit", "fact_value" => true, "reason_code" => "auto_pass"},
         matched_rule_ids: ["rule_imperative"],
         decision_evaluation_id: recorded.id
       }}
    end

    question = Info.question(Standard, :commit_message_imperative)

    answer = %{
      question: question,
      answer: %{
        value: "imperative",
        probabilities: %{"imperative" => 0.9, "other" => 0.08, "insufficient" => 0.02},
        confidence: 0.9
      },
      observation_id: observation.id
    }

    subject_id = "commit-#{System.unique_integer([:positive])}"

    {:ok, %{banding: banding}} =
      Step.band([answer],
        family: "standards_commits",
        tenant: tenant,
        subject: %{"type" => "commit", "id" => subject_id},
        predicate: question.question_id,
        risk_tier: "low",
        jurisdiction: "EX-1",
        resolver: resolver
      )

    [fact] =
      Fact |> Ash.Query.filter(subject_id == ^subject_id) |> Ash.read!(authorize?: false)

    %{
      fact: fact,
      banding: banding,
      evaluation: recorded,
      observation: observation,
      document: document
    }
  end

  @doc """
  Leaves `version_id`'s parse runs and atoms behind it, as a lineage walk sees
  them when an erasure removes the version between the walk's reads.

  Test-only raw SQL, on the evidence store's sandboxed transaction: a version's
  runs and atoms are deleted with it by cascade, and no action deletes the row
  without them, so the test turns the transaction's foreign-key triggers off
  for the one statement.
  """
  def orphan_document_version!(version_id) do
    repo = AshEvidence.Repo
    Ecto.Adapters.SQL.query!(repo, "SET LOCAL session_replication_role = replica", [])

    Ecto.Adapters.SQL.query!(repo, "DELETE FROM document_versions WHERE id = $1", [
      Ecto.UUID.dump!(version_id)
    ])

    Ecto.Adapters.SQL.query!(repo, "SET LOCAL session_replication_role = DEFAULT", [])
    :ok
  end
end

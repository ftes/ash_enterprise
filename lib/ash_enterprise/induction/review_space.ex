defmodule AshEnterprise.Induction.ReviewSpace do
  @moduledoc """
  What the review reads need to know of a search space whose walks are recorded: how to read
  a finished walk's candidates back, which recorded cases the walk could see, and what a
  candidate answers for one of them.

  Two spaces have both a recorded walk and a recorded corpus: `"laws"` (one law's detector)
  and `"gate"` (the pre-flight gate's table). A space that keeps neither has nothing to
  review here.

  The cases are the optimise side of the corpus's split (ADR 0096, Gate 0). The held-out side
  is what a proposal's measure is earned on, so no review read shows it or asks about it.

  A case is `:settled` when the recorded answer is a person's: a reviewed exception or a
  declared look-alike line for a law, a decided call for the gate. It is `:open` when only a
  detector gave it (a `:hit` that nobody has reviewed).
  """

  alias AshAgentTools.Laws.Induction, as: LawInduction
  alias AshDecisions.Induction.Space, as: TableSpace
  alias AshEnterprise.Induction.{GateOutcomes, GateSnapshot, LawOutcomes}

  alias AshEnterprise.SystemOne.{
    GateCallOutcome,
    GateProposal,
    InductionCheckpoint,
    LawDetectorOutcome,
    LawProposal
  }

  @decision "Gate"

  @typedoc "A candidate of a finished walk. `key` is the digest its proposal and refutations use."
  @type candidate :: %{
          key: String.t(),
          label: String.t(),
          score: float(),
          error_score: number(),
          complexity_score: number(),
          root?: boolean(),
          candidate: term()
        }

  @type review_case :: %{
          ref: Ash.UUID.t(),
          label: String.t(),
          text: String.t(),
          recorded: String.t(),
          status: :open | :settled,
          digest: String.t(),
          recorded_run: String.t() | nil,
          row: Ash.Resource.record()
        }

  @doc "The spaces with something to review."
  @spec names() :: [String.t()]
  def names, do: ["gate", "laws"]

  @doc "The resource a space's cases are rows of."
  @spec case_resource(String.t()) :: module()
  def case_resource("laws"), do: LawDetectorOutcome
  def case_resource("gate"), do: GateCallOutcome

  @doc "The resource a space's proposals are rows of, and its field that holds a candidate's key."
  @spec proposals(String.t()) :: {module(), atom()}
  def proposals("laws"), do: {LawProposal, :detector_digest}
  def proposals("gate"), do: {GateProposal, :model_digest}

  @doc "The candidates a finished walk left, best first."
  @spec candidates(InductionCheckpoint.t()) :: {:ok, [candidate()]} | {:error, :malformed}
  def candidates(%{space: space, state: %{"evaluated" => [_ | _] = evaluated}}) do
    {:ok,
     evaluated
     |> Enum.map(fn %{"candidate" => stored, "total_score" => score} = result ->
       candidate = candidate(space, stored)

       %{
         key: key(space, candidate),
         label: label(space, candidate),
         score: score * 1.0,
         error_score: result["error_score"],
         complexity_score: result["complexity_score"],
         root?: to_string(result["proposer"]) == "root",
         candidate: candidate
       }
     end)
     |> Enum.sort_by(&{&1.score, &1.key})
     |> Enum.uniq_by(& &1.key)}
  rescue
    # A stored state that does not hold together is not a shorter list of candidates.
    _error in [ArgumentError, FunctionClauseError, KeyError, MatchError, ArithmeticError] ->
      {:error, :malformed}
  end

  def candidates(_checkpoint), do: {:error, :malformed}

  @doc """
  The recorded cases of the corpus the walk that left `candidates` searched, as it stands now,
  in `tenant`.
  """
  @spec cases(String.t(), [candidate()], Ash.UUID.t()) :: [review_case()]
  def cases("laws", [%{candidate: %{law_id: law_id}} | _], tenant) do
    rows = LawOutcomes.corpus(law_id, tenant: tenant)
    splits = LawOutcomes.split_files(Enum.map(rows, & &1.file))

    for row <- rows, splits[row.file] == :optimise do
      %{
        ref: row.id,
        label: row.file,
        text: row.line_text,
        recorded: if(row.outcome == :miss, do: "no_match", else: "match"),
        status: if(row.outcome == :hit, do: :open, else: :settled),
        digest: row.line_digest,
        recorded_run: row.run_digest,
        row: row
      }
    end
  end

  def cases("gate", _candidates, tenant) do
    rows = GateOutcomes.corpus(tenant: tenant)
    splits = GateOutcomes.split_sessions(rows)

    for row <- rows, splits[row.session_ref] == :optimise do
      %{
        ref: row.id,
        label: row.tool,
        text: row.command_input,
        recorded: GateOutcomes.recorded_decision(row),
        status: :settled,
        digest: row.request_digest,
        recorded_run: row.run_digest,
        row: row
      }
    end
  end

  @doc "What `candidate` answers for `review_case`, in the words the case's answer is recorded in."
  @spec answer(String.t(), review_case(), candidate()) :: {:ok, String.t()} | {:error, term()}
  def answer("laws", %{row: row}, %{candidate: candidate}) do
    with {:ok, matched?} <- LawInduction.Space.evaluate(candidate, row, %{}),
         do: {:ok, if(matched?, do: "match", else: "no_match")}
  end

  def answer("gate", %{row: row}, %{candidate: model}) do
    case GateOutcomes.decision(model, GateOutcomes.inputs(row)) do
      nil -> {:error, :no_answer}
      decision -> {:ok, decision}
    end
  end

  defp candidate("laws", %{"law_id" => law_id, "pattern" => pattern} = stored)
       when is_binary(law_id) and is_binary(pattern) do
    %{
      law_id: law_id,
      kind: String.to_existing_atom(stored["kind"]),
      tier: String.to_existing_atom(stored["tier"]),
      pattern: pattern,
      paths: stored["paths"] || []
    }
  end

  defp candidate("gate", stored), do: %Boxic.DMN.Model{} = GateSnapshot.decode(stored)

  defp key("laws", candidate), do: LawInduction.Space.canonical_key(candidate)
  defp key("gate", model), do: TableSpace.canonical_key(model)

  defp label("laws", %{pattern: pattern}), do: pattern
  defp label("gate", model), do: "#{TableSpace.rule_count(model, @decision)} rules"
end

defmodule AshEnterprise.Forecast.Preparations.TrackRecords do
  @moduledoc """
  The rows of `AshEnterprise.Forecast.TrackRecord`, made when the query runs, with the actor
  it runs as.

  The score of a run is `AshEnterprise.Forecast.Backtest.score/2`, the one place a
  prediction meets what happened, over the stored answer and the stored review.
  """

  use Ash.Resource.Preparation

  require Ash.Query

  alias AshEnterprise.Forecast.{
    Backtest,
    Claim,
    ForecastRun,
    Reader,
    Runner,
    StoredAnswer,
    TrackRecord
  }

  @states [:scored, :unobserved, :not_due, :unreviewed, :abstained, :unreadable, :withheld]

  @impl true
  def prepare(query, _opts, _context) do
    Ash.Query.before_action(query, fn query ->
      spec_key = Ash.Query.get_argument(query, :spec_key)
      actor = get_in(query.context, [:private, :actor])
      opts = [actor: actor, tenant: query.tenant, authorize?: true]

      case rows(spec_key, opts) do
        {:ok, rows} -> Ash.DataLayer.Simple.set_data(query, rows)
        {:error, error} -> Ash.Query.add_error(query, error)
      end
    end)
  end

  defp rows(spec_key, opts) do
    with {:ok, runs} <-
           ForecastRun |> Ash.Query.filter(spec_key == ^spec_key) |> Reader.runs(opts),
         named = for({run, _} <- runs, {:ok, cases} <- [StoredAnswer.cases(run)], do: cases),
         ids = named |> List.flatten() |> Enum.map(& &1.instance_id),
         {:ok, readable} <- Reader.readable(ids, opts) do
      now = DateTime.utc_now()

      # One entry per model, version and cutoff: the newest run, judged.
      judged =
        runs
        |> Enum.group_by(fn {run, _} -> {run.model, run.model_version, run.as_known_at} end)
        |> Enum.map(fn {_key, again} ->
          {run, review} = Enum.max_by(again, &issued/1)

          run
          |> judge(review, readable, now)
          |> Map.merge(%{run: run, superseded: length(again) - 1})
        end)

      baseline = newest_baseline(judged)

      {:ok,
       judged
       |> Enum.group_by(&{&1.run.model, &1.run.model_version})
       |> Enum.map(fn {{model, version}, judged} ->
         row(spec_key, model, version, judged, baseline)
       end)}
    end
  end

  defp issued({run, _review}), do: {DateTime.to_unix(run.inserted_at, :microsecond), run.id}

  # The baseline's run at each cutoff, whichever of its versions answered last.
  defp newest_baseline(judged) do
    judged
    |> Enum.filter(&baseline?(&1.run.model))
    |> Enum.group_by(& &1.run.as_known_at)
    |> Map.new(fn {cutoff, judged} -> {cutoff, Enum.max_by(judged, &issued({&1.run, nil}))} end)
  end

  defp baseline?(model), do: model == Runner.baseline_model()

  # --- one run ---------------------------------------------------------------

  defp judge(run, review, readable, now) do
    with {:ok, cases} <- StoredAnswer.cases(run),
         {:ok, open} <- open_cases(run, cases) do
      answered = Enum.filter(cases, & &1.probability)
      unanswered = open - length(answered)

      cond do
        not Enum.all?(cases, &is_map_key(readable, &1.instance_id)) ->
          blank(:withheld)

        answered == [] ->
          %{blank(:abstained) | unanswered: unanswered}

        is_nil(review) ->
          state = awaiting(run, now)
          %{blank(state) | answered: length(answered), unanswered: unanswered}

        true ->
          score(run, answered, unanswered, StoredAnswer.observed(run, review))
      end
    else
      {:error, :malformed} -> blank(:unreadable)
    end
  end

  defp awaiting(run, now) do
    if DateTime.compare(now, Runner.window_end(run)) == :lt, do: :not_due, else: :unreviewed
  end

  # A run that abstained as a whole names no case. It says how many there were.
  defp open_cases(%{population: %{"open" => open}}, []) when is_integer(open) and open >= 0,
    do: {:ok, open}

  defp open_cases(_run, []), do: {:error, :malformed}
  defp open_cases(_run, cases), do: {:ok, length(cases)}

  defp blank(state),
    do: %{state: state, answered: 0, unanswered: 0, unobserved: 0, late?: false, score: nil}

  defp score(_run, _answered, _unanswered, {:error, :malformed}), do: blank(:unreadable)

  defp score(run, answered, unanswered, {:ok, observed}) do
    score =
      answered
      |> Enum.map(
        &%{
          "instance_id" => &1.instance_id,
          "probability" => &1.probability,
          "sample_size" => &1.settled_cases,
          "outcomes" => %{"completed" => &1.settled.completed}
        }
      )
      |> Backtest.score(Map.new(observed, fn {id, stood} -> {id, to_string(stood)} end))

    scored? = score.observed_count > 0

    %{
      state: if(scored?, do: :scored, else: :unobserved),
      answered: length(answered),
      unanswered: unanswered,
      unobserved: length(answered) - score.observed_count,
      late?: scored? and DateTime.compare(run.inserted_at, Runner.window_end(run)) != :lt,
      score: if(scored?, do: score)
    }
  end

  # --- one model --------------------------------------------------------------

  defp row(spec_key, model, version, judged, baseline) do
    judged = Enum.sort_by(judged, & &1.run.as_known_at, DateTime)
    beside = unless baseline?(model), do: Enum.map(judged, &baseline[&1.run.as_known_at])

    TrackRecord
    |> struct!(record(judged))
    |> struct!(
      id: "#{spec_key}:#{model}:#{version}",
      spec_key: spec_key,
      model: model,
      model_version: version,
      baseline?: baseline?(model),
      baseline: beside && baseline_record(beside),
      cutoffs: cutoffs(judged, beside)
    )
  end

  defp record(judged) do
    states = Enum.frequencies_by(judged, & &1.state)
    scores = for %{score: %{} = score} <- judged, do: score
    claim = scores |> Enum.map(& &1.covered?) |> Claim.assess()

    @states
    |> Map.new(&{&1, Map.get(states, &1, 0)})
    |> Map.merge(%{
      runs: length(judged),
      superseded: sum(judged, & &1.superseded),
      issued_late: Enum.count(judged, & &1.late?),
      answered_cases: sum(judged, & &1.answered),
      unanswered_cases: sum(judged, & &1.unanswered),
      unobserved_cases: sum(judged, & &1.unobserved),
      scored_cases: sum(scores, & &1.observed_count),
      predicted: over_cases(scores, & &1.probability),
      observed_rate: over_cases(scores, & &1.observed_rate),
      error: over_cases(scores, & &1.brier),
      claim: claim,
      claim_label: Claim.label(claim),
      runs_missing: max(Claim.minimum_runs() - claim.n, 0)
    })
  end

  defp baseline_record(beside) do
    beside
    |> Enum.reject(&is_nil/1)
    |> record()
    |> Map.put(:missing, Enum.count(beside, &is_nil/1))
  end

  defp cutoffs(judged, nil), do: Enum.map(judged, &at_cutoff/1)

  defp cutoffs(judged, beside) do
    Enum.zip_with(judged, beside, fn run, baseline ->
      Map.put(at_cutoff(run), :baseline, baseline && at_cutoff(baseline))
    end)
  end

  defp at_cutoff(%{run: run, state: state, score: score}) do
    %{
      run_id: run.id,
      as_known_at: run.as_known_at,
      state: state,
      scored_cases: score && score.observed_count,
      predicted: score && score.probability,
      observed_rate: score && score.observed_rate,
      error: score && score.brier,
      covered?: score && score.covered?
    }
  end

  defp sum(items, fun), do: items |> Enum.map(fun) |> Enum.sum()

  # Each run's score is a mean over its cases, so it weighs as many as it has.
  defp over_cases([], _fun), do: nil

  defp over_cases(scores, fun),
    do: sum(scores, &(fun.(&1) * &1.observed_count)) / sum(scores, & &1.observed_count)
end

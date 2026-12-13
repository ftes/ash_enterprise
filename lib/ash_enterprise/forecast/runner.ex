defmodule AshEnterprise.Forecast.Runner do
  @moduledoc """
  Issues one projection from the recorded workflow log (ADR 0098, F1).

  The only clock that matters is **as-known-at**: events whose `recorded_at`
  is at or before the cutoff inform the run, and nothing else does. A row
  uploaded later with an earlier event time is *not* known at issue time —
  that is what makes a rolling-origin replay honest, and it is why the cutoff
  is stored on the run rather than derived at read time.

  The one model here is the recent-history baseline, and it is deliberately
  the first thing built: the plan says every report carries it beside any
  complex model, win or lose. For a subject type it answers *will a case
  that is open at the cutoff reach terminal success within the horizon after
  it?* Each open case gets its own answer: among past cases that were still open
  at the same age, the rate that completed within the horizon from there, with
  the number of cases behind it.

  An open case with fewer comparable cases than the spec's minimum gets a typed
  abstention of its own, and is listed with it. When no open case has enough, or
  there are none, the whole run abstains — never a zero.

  A run carries no interval. A range is stated only once its coverage has been
  earned (`AshEnterprise.Forecast.Claim`), and no issued run has earned one yet;
  `AshEnterprise.Forecast.Backtest` measures the candidate interval instead.

  What a case is, and how it ended, is `AshEnterprise.Forecast.Cases`' answer.
  Nothing here decides, gates or acts. A person reads the run.
  """

  alias AshEnterprise.Forecast.{Cases, ForecastReview, ForecastRun, ForecastSpec}
  alias AshEnterprise.Platform.SystemActor

  @runner_version "ash_enterprise-forecast/3"
  @model "recent_history_baseline"
  @model_version "2"

  @microseconds_per_day 86_400_000_000

  @history [:completed, :errored, :failed, :cancelled, :still_open]
  @partitions @history ++ [:not_observed]

  @doc "The name every run of the recent-history baseline is issued under."
  @spec baseline_model() :: String.t()
  def baseline_model, do: @model

  @doc """
  Issues a run for `spec` at the information cutoff `as_known_at`.

  Reads the live cases of the spec's subject type from events recorded at or
  before the cutoff, and creates the `ForecastRun` row. Returns the run.

  `scheduled: true` is `AshEnterprise.Forecast.Schedule`'s: the database holds one such run
  per organization, spec and cutoff, and refuses another.
  """
  @spec issue(ForecastSpec.t(), DateTime.t(), keyword()) :: ForecastRun.t()
  def issue(%ForecastSpec{} = spec, %DateTime{} = as_known_at, opts \\ []) do
    tenant = Keyword.fetch!(opts, :tenant)
    actor = Keyword.get(opts, :actor) || SystemActor.process()

    snapshot =
      spec.subject_type
      |> Cases.known_at(tenant, as_known_at)
      |> snapshot(as_known_at, spec.horizon_days)

    answer = predict(snapshot, spec.minimum_cases)

    population = %{
      "open" => length(snapshot),
      "answered" => answer |> answered() |> length(),
      "horizon_days" => spec.horizon_days
    }

    base = %{
      spec_id: spec.id,
      spec_key: spec.key,
      as_known_at: as_known_at,
      horizon_days: spec.horizon_days,
      model: @model,
      model_version: @model_version,
      runner_version: @runner_version,
      judgments: %{},
      split_manifest: Keyword.get(opts, :split_manifest),
      population: population,
      subject_scope_digest: subject_scope_digest(spec.subject_type, Enum.map(snapshot, & &1.id))
    }

    input =
      base
      |> Map.merge(answer)
      |> Map.put(:run_digest, run_digest(base, answer))
      |> Map.put(:scheduled, Keyword.get(opts, :scheduled, false))

    ForecastRun
    |> Ash.Changeset.for_create(:issue, input)
    |> Ash.create!(tenant: tenant, actor: actor)
  end

  @doc """
  Attaches the observed outcomes to an issued run, once its window has
  closed.

  Partitions the run's subjects by how their case stood when the window closed:
  `completed`, `errored`, `failed`, `cancelled`, `still_open` (a known negative)
  and `not_observed` (the case can no longer be read — the typed unknown). A
  subject superseded inside the window is followed into its replacement.
  Refuses before the window closes; never touches the run.
  """
  @spec review(ForecastRun.t(), keyword()) ::
          {:ok, ForecastReview.t()} | {:error, :window_not_closed}
  def review(%ForecastRun{} = run, opts \\ []) do
    tenant = Keyword.fetch!(opts, :tenant)
    actor = Keyword.get(opts, :actor) || SystemActor.process()
    window_end = window_end(run)
    observed_at = Keyword.get(opts, :observed_at, DateTime.utc_now())

    if DateTime.compare(observed_at, window_end) == :lt do
      {:error, :window_not_closed}
    else
      outcomes = run |> subject_ids() |> classify(tenant, window_end)
      counts = Map.new(outcomes, fn {part, ids} -> {part, length(ids)} end)

      input = %{
        run_id: run.id,
        run_digest: run.run_digest,
        observed_at: observed_at,
        window_end: window_end,
        outcomes: outcomes,
        counts: counts,
        review_digest: review_digest(run, outcomes)
      }

      {:ok,
       ForecastReview
       |> Ash.Changeset.for_create(:record, input)
       |> Ash.create!(tenant: tenant, actor: actor)}
    end
  end

  @doc "The instant a run's observation window closes."
  @spec window_end(ForecastRun.t()) :: DateTime.t()
  def window_end(%ForecastRun{} = run) do
    Cases.window_end(run.as_known_at, run.horizon_days)
  end

  # --- the snapshot ---------------------------------------------------------

  @typedoc """
  One case open at the cutoff and the history that speaks to it: `outcomes` counts
  the comparable cases by how each stood one horizon after reaching this `age`, so
  that a "no" the process was designed to give is never read as the engine giving
  up. `cases` is their total; `unknown` ones are in neither.
  """
  @type subject :: %{
          id: Ecto.UUID.t(),
          age: non_neg_integer(),
          outcomes: %{atom() => non_neg_integer()},
          cases: non_neg_integer(),
          unknown: non_neg_integer()
        }

  @doc """
  The as-known-at snapshot: every case open at the cutoff, with the history of
  cases that were still open at the same age (`Cases.comparable/4`).

  `alike?` narrows that history further, for a contender in a backtest: it is given
  the open case, a comparable one and the age. An issued run never passes it.
  """
  @spec snapshot([Cases.t()], DateTime.t(), pos_integer(), alike) :: [subject()]
        when alike: (Cases.t(), Cases.t(), non_neg_integer() -> boolean())
  def snapshot(
        cases,
        %DateTime{} = cutoff,
        horizon_days,
        alike? \\ fn _open, _past, _age -> true end
      )
      when is_list(cases) do
    for open <- cases, Cases.standing(open, cutoff) == :still_open do
      age = Cases.age(open, cutoff)

      counts =
        cases
        |> Cases.comparable(age, horizon_days, cutoff)
        |> Enum.filter(fn {past, _standing} -> alike?.(open, past, age) end)
        |> Enum.frequencies_by(&elem(&1, 1))

      outcomes = Map.new(@history, &{&1, Map.get(counts, &1, 0)})

      %{
        id: open.id,
        age: age,
        outcomes: outcomes,
        cases: outcomes |> Map.values() |> Enum.sum(),
        unknown: Map.get(counts, :unknown, 0)
      }
    end
  end

  # --- the baseline ---------------------------------------------------------

  @doc """
  The recent-history baseline for a snapshot: a result, or a typed abstention.

  `per_subject` lists every open case, each with its own probability or its own
  abstention. `probability` is the mean over the cases that got one: the share of
  them expected to complete. `sample_size` is the fewest comparable cases behind
  any of those probabilities.
  """
  @spec predict([subject()], pos_integer()) ::
          %{result: map()} | %{abstention: atom(), abstention_reason: String.t()}
  def predict([], _minimum_cases) do
    %{
      abstention: :feature_unavailable,
      abstention_reason: "no open subjects at the cutoff"
    }
  end

  def predict(subjects, minimum_cases) do
    per_subject = Enum.map(subjects, &answer(&1, minimum_cases))

    case Enum.filter(per_subject, & &1["probability"]) do
      [] ->
        most = subjects |> Enum.map(& &1.cases) |> Enum.max()

        %{
          abstention: :insufficient_history,
          abstention_reason:
            "no open case has more than #{most} settled case(s) that reached its age; " <>
              "the spec requires #{minimum_cases}"
        }

      answered ->
        probabilities = Enum.map(answered, & &1["probability"])

        %{
          result: %{
            "probability" => Enum.sum(probabilities) / length(probabilities),
            "sample_size" => answered |> Enum.map(& &1["sample_size"]) |> Enum.min(),
            "per_subject" => per_subject,
            "baseline" => "recent_history"
          }
        }
    end
  end

  @doc "The subjects of a prediction or a run that got a probability."
  @spec answered(map()) :: [map()]
  def answered(%{result: %{"per_subject" => per_subject}}),
    do: Enum.filter(per_subject, & &1["probability"])

  def answered(_abstained), do: []

  defp answer(subject, minimum_cases) do
    entry = %{
      "instance_id" => subject.id,
      "age_days" => Float.round(subject.age / @microseconds_per_day, 2),
      "sample_size" => subject.cases,
      "outcomes" => Map.new(subject.outcomes, fn {part, n} -> {to_string(part), n} end),
      "unknown" => subject.unknown
    }

    if subject.cases < minimum_cases,
      do: Map.put(entry, "abstention", "insufficient_history"),
      else: Map.put(entry, "probability", subject.outcomes.completed / subject.cases)
  end

  @doc """
  The Wilson score interval for a binomial proportion (95% by default).

  A nominal interval on the estimated rate — it is not a claim that
  individual outcomes fall inside it, and no percentage label attaches to it
  until a calibration run earns one.
  """
  @spec wilson_interval(non_neg_integer(), pos_integer(), float()) :: {float(), float()}
  def wilson_interval(successes, cases, z \\ 1.96) do
    p = successes / cases
    n = cases
    z2 = z * z
    denominator = 1 + z2 / n
    centre = (p + z2 / (2 * n)) / denominator
    margin = z * :math.sqrt(p * (1 - p) / n + z2 / (4 * n * n)) / denominator

    {max(centre - margin, 0.0), min(centre + margin, 1.0)}
  end

  # --- reviews --------------------------------------------------------------

  defp classify(subjects, tenant, window_end) do
    cases = Cases.following(subjects, tenant, window_end)
    by_instance = for c <- cases, id <- c.instance_ids, into: %{}, do: {id, c}

    observed =
      Enum.group_by(subjects, fn id ->
        case by_instance do
          %{^id => case_item} -> partition(Cases.standing(case_item, window_end))
          _unread -> :not_observed
        end
      end)

    Map.new(@partitions, &{to_string(&1), observed |> Map.get(&1, []) |> Enum.sort()})
  end

  defp partition(:unknown), do: :not_observed
  defp partition(standing), do: standing

  # --- digests --------------------------------------------------------------

  @doc """
  SHA-256 over the sorted subject ids the run is about, with the subject
  type — two runs over different corpora never compare as the same question.
  """
  @spec subject_scope_digest(String.t(), [Ecto.UUID.t()]) :: String.t()
  def subject_scope_digest(subject_type, ids) do
    digest(%{"subject_type" => subject_type, "instance_ids" => Enum.sort(ids)})
  end

  defp run_digest(base, answer) do
    digest(%{
      "spec_key" => base.spec_key,
      "as_known_at" => DateTime.to_iso8601(base.as_known_at),
      "horizon_days" => base.horizon_days,
      "model" => base.model,
      "model_version" => base.model_version,
      "runner_version" => base.runner_version,
      "subject_scope_digest" => base.subject_scope_digest,
      "answer" => answer
    })
  end

  defp review_digest(run, outcomes) do
    digest(%{"run_digest" => run.run_digest, "outcomes" => outcomes})
  end

  defp digest(term) do
    "sha256:" <>
      Base.encode16(:crypto.hash(:sha256, Jason.encode!(term)), case: :lower)
  end

  defp subject_ids(%ForecastRun{result: %{"per_subject" => per_subject}})
       when is_list(per_subject) do
    per_subject |> Enum.map(& &1["instance_id"]) |> Enum.uniq() |> Enum.sort()
  end

  # A run with an abstention names no subject. Any other run must name them: a review of an
  # answer that could not be read would say that nothing was observed.
  defp subject_ids(%ForecastRun{result: nil}), do: []
end

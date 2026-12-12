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
  that is open at the cutoff reach terminal success within the horizon?*
  with the observed rate over cases whose outcome was already knowable by
  the cutoff, the number of cases behind that rate, and a per-subject
  probability. When the history is below the spec's minimum, or there are no
  open subjects, the run stores a typed abstention instead — never a zero.

  A run carries no interval. A range is stated only once its coverage has been
  earned (`AshEnterprise.Forecast.Claim`), and no issued run has earned one yet;
  `AshEnterprise.Forecast.Backtest` measures the candidate interval instead.

  What a case is, and how it ended, is `AshEnterprise.Forecast.Cases`' answer.
  Nothing here decides, gates or acts. A person reads the run.
  """

  alias AshEnterprise.Forecast.{Cases, ForecastReview, ForecastRun, ForecastSpec}
  alias AshEnterprise.Platform.SystemActor

  @runner_version "ash_enterprise-forecast/2"
  @model "recent_history_baseline"
  @model_version "1"

  @seconds_per_day 86_400

  @history [:completed, :errored, :failed, :cancelled, :still_open]
  @partitions @history ++ [:not_observed]

  @doc """
  Issues a run for `spec` at the information cutoff `as_known_at`.

  Reads the live cases of the spec's subject type from events recorded at or
  before the cutoff, and creates the `ForecastRun` row. Returns the run.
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
      "open" => length(snapshot.open),
      "cases" => snapshot.cases,
      "successes" => snapshot.successes,
      "outcomes" => Map.new(snapshot.outcomes, fn {part, n} -> {to_string(part), n} end),
      "unknown" => snapshot.unknown,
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
      subject_scope_digest: subject_scope_digest(spec.subject_type, snapshot.open)
    }

    input =
      base
      |> Map.merge(answer)
      |> Map.put(:run_digest, run_digest(base, answer))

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
    DateTime.add(run.as_known_at, run.horizon_days * @seconds_per_day, :second)
  end

  # --- the snapshot ---------------------------------------------------------

  @doc """
  The as-known-at snapshot: which cases were open at the cutoff, and how the
  cases whose outcome was knowable by then turned out (`Cases.outcome/3`).

  `successes` counts the cases that completed inside their own window, out of
  `cases`. `outcomes` is the same history by how each case stood, so that a "no"
  the process was designed to give is never read as the engine giving up.
  `unknown` cases are in neither count.
  """
  @spec snapshot([Cases.t()], DateTime.t(), pos_integer()) :: %{
          open: [Ecto.UUID.t()],
          cases: non_neg_integer(),
          successes: non_neg_integer(),
          outcomes: %{atom() => non_neg_integer()},
          unknown: non_neg_integer()
        }
  def snapshot(cases, %DateTime{} = cutoff, horizon_days) when is_list(cases) do
    counts = Enum.frequencies_by(cases, &Cases.outcome(&1, horizon_days, cutoff))
    outcomes = Map.new(@history, &{&1, Map.get(counts, &1, 0)})

    %{
      open: for(c <- cases, Cases.standing(c, cutoff) == :still_open, do: c.id),
      cases: outcomes |> Map.values() |> Enum.sum(),
      successes: outcomes.completed,
      outcomes: outcomes,
      unknown: Map.get(counts, :unknown, 0)
    }
  end

  # --- the baseline ---------------------------------------------------------

  @doc """
  The recent-history baseline for a snapshot: a result with a probability, the
  number of cases it rests on and a per-subject list, or a typed abstention.

  A case counts as a success when it completed inside its own window; every
  other knowable case counts as a failure.
  """
  @spec predict(
          %{open: list(), cases: non_neg_integer(), successes: non_neg_integer()},
          pos_integer()
        ) ::
          %{result: map()} | %{abstention: atom(), abstention_reason: String.t()}
  def predict(%{open: []}, _minimum_cases) do
    %{
      abstention: :feature_unavailable,
      abstention_reason: "no open subjects at the cutoff"
    }
  end

  def predict(%{cases: cases}, minimum_cases) when cases < minimum_cases do
    %{
      abstention: :insufficient_history,
      abstention_reason:
        "#{cases} closed-window case(s) in history; the spec requires #{minimum_cases}"
    }
  end

  def predict(%{open: open, cases: cases, successes: successes}, _minimum_cases) do
    probability = successes / cases

    %{
      result: %{
        "probability" => probability,
        "sample_size" => cases,
        "per_subject" => Enum.map(open, &%{"instance_id" => &1, "probability" => probability}),
        "baseline" => "recent_history"
      }
    }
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

  defp subject_ids(_run), do: []
end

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
  the cutoff, a nominal binomial interval on that rate, and a per-subject
  probability. When the history is below the spec's minimum, or there are no
  open subjects, the run stores a typed abstention instead — never a zero.

  Nothing here decides, gates or acts. A person reads the run.
  """

  require Ash.Query

  alias AshEnterprise.Bpmn.{Instance, ProcessEvent}
  alias AshEnterprise.Forecast.{ForecastReview, ForecastRun, ForecastSpec}
  alias AshEnterprise.Platform.SystemActor

  @runner_version "ash_enterprise-forecast/1"
  @model "recent_history_baseline"
  @model_version "1"

  @seconds_per_day 86_400

  @terminal_kinds [
    :instance_completed,
    :instance_failed,
    :instance_errored,
    :instance_cancelled,
    :instance_superseded
  ]

  @doc """
  The event kinds that end a case. `:instance_completed` is the success;
  every other terminal kind is a `terminated` outcome for the review's
  partition.
  """
  @spec terminal_kinds() :: [atom()]
  def terminal_kinds, do: @terminal_kinds

  @doc """
  Issues a run for `spec` at the information cutoff `as_known_at`.

  Reads the `ash_bpmn` event log for the spec's subject type, restricted to
  events recorded at or before the cutoff, and creates the `ForecastRun`
  row. Returns the run.
  """
  @spec issue(ForecastSpec.t(), DateTime.t(), keyword()) :: ForecastRun.t()
  def issue(%ForecastSpec{} = spec, %DateTime{} = as_known_at, opts \\ []) do
    tenant = Keyword.fetch!(opts, :tenant)
    actor = Keyword.get(opts, :actor) || SystemActor.process()

    events = load_events(spec.subject_type, tenant, as_known_at)
    snapshot = snapshot(events, as_known_at, spec.horizon_days)
    answer = predict(snapshot, spec.minimum_cases)

    population = %{
      "open" => length(snapshot.open),
      "cases" => snapshot.cases,
      "successes" => snapshot.successes,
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

  Partitions the run's subjects into `completed`, `terminated`,
  `still_open` (a known negative: still open at day 7) and `not_observed`
  (the subject's record is no longer readable — the typed unknown). Refuses
  before the window closes; never touches the run.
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
      subjects = subject_ids(run)

      outcomes =
        subjects
        |> classify(tenant, run.as_known_at, window_end)
        |> Map.new(fn {part, ids} -> {to_string(part), ids} end)

      counts =
        Map.new(["completed", "terminated", "still_open", "not_observed"], fn part ->
          {part, length(Map.fetch!(outcomes, part))}
        end)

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
  The as-known-at snapshot: which instances were open at the cutoff, and how
  many closed-window cases behind the cutoff were successes.

  An instance is **open** when its `:instance_started` event is at or before
  the cutoff and no terminal event is. Its outcome is **knowable** by the
  cutoff when either its window closed (`start + horizon <= cutoff`) or a
  terminal event was recorded by then; a case that is knowable and did not
  complete within its window is a failure (still open at day 7 is a
  negative for "success within the horizon", not an abstention).
  """
  @spec snapshot([ProcessEvent.t()], DateTime.t(), pos_integer()) :: %{
          open: [Ecto.UUID.t()],
          cases: non_neg_integer(),
          successes: non_neg_integer()
        }
  def snapshot(events, %DateTime{} = cutoff, horizon_days) when is_list(events) do
    horizon = horizon_days * @seconds_per_day

    events
    |> Enum.group_by(& &1.instance_id)
    |> Enum.reduce(%{open: [], cases: 0, successes: 0}, fn {instance_id, evs}, acc ->
      start = earliest(evs, :instance_started)
      terminal = earliest(evs, @terminal_kinds)
      completed = earliest(evs, :instance_completed)

      if start == nil do
        acc
      else
        acc
        |> maybe_open(instance_id, start, terminal, cutoff)
        |> maybe_history(start, terminal, completed, horizon, cutoff)
      end
    end)
    |> Map.update!(:open, &Enum.sort/1)
  end

  defp maybe_open(acc, instance_id, start, terminal, cutoff) do
    open? =
      not after?(start, cutoff) and
        (terminal == nil or after?(terminal, cutoff))

    if open?, do: %{acc | open: [instance_id | acc.open]}, else: acc
  end

  defp maybe_history(acc, start, terminal, completed, horizon, cutoff) do
    case outcome(start, terminal, completed, div(horizon, @seconds_per_day), cutoff) do
      :pending -> acc
      :success -> %{acc | cases: acc.cases + 1, successes: acc.successes + 1}
      :failure -> %{acc | cases: acc.cases + 1}
    end
  end

  @doc """
  One instance's as-known-at outcome at `cutoff`: `:success` when it
  completed inside its own window (start + horizon), `:failure` when it did
  not, `:pending` when the cutoff is too early to know. The induction
  seam's corpus and the issued run's history must agree on this, so it
  lives in one place.
  """
  @spec outcome(DateTime.t(), DateTime.t() | nil, DateTime.t() | nil, pos_integer(), DateTime.t()) ::
          :success | :failure | :pending
  def outcome(start, terminal, completed, horizon_days, cutoff) do
    horizon = horizon_days * @seconds_per_day
    window_end = min_datetime(DateTime.add(start, horizon, :second), cutoff)
    window_closed? = not after?(DateTime.add(start, horizon, :second), cutoff)
    knowable? = window_closed? or (terminal != nil and not after?(terminal, cutoff))

    cond do
      not knowable? -> :pending
      completed != nil and not after?(completed, window_end) -> :success
      true -> :failure
    end
  end

  defp earliest(evs, kinds) do
    evs
    |> Enum.filter(&(&1.kind in List.wrap(kinds)))
    |> Enum.map(& &1.recorded_at)
    |> case do
      [] -> nil
      times -> Enum.min_by(times, &DateTime.to_unix(&1, :microsecond))
    end
  end

  # --- the baseline ---------------------------------------------------------

  @doc """
  The recent-history baseline for a snapshot: a result with a probability,
  a nominal binomial interval and a per-subject list, or a typed abstention.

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
    {low, high} = wilson_interval(successes, cases)

    %{
      result: %{
        "probability" => probability,
        "interval" => %{
          "low" => low,
          "high" => high,
          "level" => 0.95,
          "kind" => "nominal_binomial"
        },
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

  defp classify(subjects, tenant, cutoff, window_end) do
    present =
      Instance
      |> Ash.Query.filter(id in ^subjects)
      |> Ash.Query.select([:id])
      |> Ash.read!(tenant: tenant, authorize?: false)
      |> MapSet.new(& &1.id)

    events =
      if subjects == [] do
        []
      else
        ProcessEvent
        |> Ash.Query.filter(
          instance_id in ^subjects and recorded_at > ^cutoff and recorded_at <= ^window_end
        )
        |> Ash.Query.select([:instance_id, :kind, :recorded_at])
        |> Ash.read!(tenant: tenant, authorize?: false)
      end

    by_instance = Enum.group_by(events, & &1.instance_id)

    Enum.reduce(
      subjects,
      %{completed: [], terminated: [], still_open: [], not_observed: []},
      fn id, acc ->
        cond do
          not MapSet.member?(present, id) ->
            %{acc | not_observed: [id | acc.not_observed]}

          completed?(by_instance, id) ->
            %{acc | completed: [id | acc.completed]}

          terminal?(by_instance, id) ->
            %{acc | terminated: [id | acc.terminated]}

          true ->
            %{acc | still_open: [id | acc.still_open]}
        end
        |> sort_parts()
      end
    )
  end

  defp sort_parts(acc) do
    Map.new(acc, fn {part, ids} -> {part, Enum.sort(ids)} end)
  end

  defp completed?(by_instance, id) do
    by_instance |> Map.get(id, []) |> Enum.any?(&(&1.kind == :instance_completed))
  end

  defp terminal?(by_instance, id) do
    by_instance |> Map.get(id, []) |> Enum.any?(&(&1.kind in @terminal_kinds))
  end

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

  # --- reads ----------------------------------------------------------------

  @doc """
  The stored forms of a subject type name.

  `ash_bpmn` writes the subject's module through `to_string/1`, so a real
  instance carries `"Elixir.MyApp.Thing"` while a spec usually names
  `"MyApp.Thing"`. Both name the same subject, so every reader of the log
  filters on both - the alternative is a forecast that silently sees nothing.
  """
  @spec subject_types(String.t()) :: [String.t()]
  def subject_types("Elixir." <> _ = subject_type),
    do: [subject_type, String.replace_prefix(subject_type, "Elixir.", "")]

  def subject_types(subject_type), do: [subject_type, "Elixir." <> subject_type]

  defp load_events(subject_type, tenant, cutoff) do
    instances =
      Instance
      |> Ash.Query.filter(subject_type in ^subject_types(subject_type))
      |> Ash.Query.select([:id])
      |> Ash.read!(tenant: tenant, authorize?: false)

    ids = Enum.map(instances, & &1.id)

    if ids == [] do
      []
    else
      ProcessEvent
      |> Ash.Query.filter(instance_id in ^ids and recorded_at <= ^cutoff)
      |> Ash.Query.select([:instance_id, :kind, :recorded_at])
      |> Ash.read!(tenant: tenant, authorize?: false)
    end
  end

  defp subject_ids(%ForecastRun{result: %{"per_subject" => per_subject}})
       when is_list(per_subject) do
    per_subject |> Enum.map(& &1["instance_id"]) |> Enum.uniq() |> Enum.sort()
  end

  defp subject_ids(_run), do: []

  # --- time ----------------------------------------------------------------

  defp after?(%DateTime{} = left, %DateTime{} = right),
    do: DateTime.compare(left, right) == :gt

  defp min_datetime(%DateTime{} = a, %DateTime{} = b) do
    if after?(a, b), do: b, else: a
  end
end

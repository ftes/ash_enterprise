defmodule AshEnterprise.Forecast.Schedule do
  @moduledoc """
  What the weekly schedule issues and reviews, and when (ADR 0098).

  Every active spec of every organization gets one run a week of the recent-history
  baseline, and every run gets its review once its window has closed. Both are made by
  `AshEnterprise.Forecast.Runner`, as the machinery. This module only says which are due;
  `AshEnterprise.Forecast.ScheduleWorker` runs them, one job each.

  ## The cutoff is the week's, not the job's

  `cutoff/1` is the latest Monday, 00:00 UTC. The tick is daily, so a day that was missed is
  made up on the next one with the same cutoff: what the run knows does not depend on when it
  was made. A spec declared in the middle of a week gets that week's run at the next tick.

  A week that passed with no run stays without one. A forecast made after its week is a
  replay, and the schedule makes none. `issue/3` therefore refuses any cutoff that is not the
  current week's, and one whose window has already closed.

  ## One run per organization, spec and cutoff

  A run the schedule made says so (`ForecastRun.scheduled`), and the database holds one such
  run per organization, spec and cutoff. A retry or a second delivery finds it and makes
  nothing; two at the same moment are one run and one refused write. A person who issues the
  question again for the same cutoff still can: that run supersedes it in the track record.

  ## What cannot be reviewed stays unreviewed

  A run that abstained named no case, so there is nothing to observe and no review is due.
  Any other run is due until it has one. If the review fails, nothing is written: the track
  record counts the run as `unreviewed`, or as `unreadable` when its stored answer does not
  hold together, and the next day's tick tries again.
  """

  require Ash.Query

  alias AshEnterprise.Forecast.{Cases, ForecastReview, ForecastRun, ForecastSpec, Runner}
  alias AshEnterprise.Platform.SystemActor

  @doc "The cutoff of the week `now` is in: the latest Monday, 00:00 UTC."
  @spec cutoff(DateTime.t()) :: DateTime.t()
  def cutoff(%DateTime{} = now) do
    now
    |> DateTime.shift_zone!("Etc/UTC")
    |> DateTime.to_date()
    |> Date.beginning_of_week(:monday)
    |> DateTime.new!(~T[00:00:00.000000], "Etc/UTC")
  end

  @doc """
  The active specs, of every organization, with no scheduled run for the week of `now`, as
  `{organization, spec_id}`.
  """
  @spec specs_due(DateTime.t()) :: [{Ash.UUID.t(), Ash.UUID.t()}]
  def specs_due(%DateTime{} = now) do
    cutoff = cutoff(now)

    ForecastSpec
    |> Ash.Query.filter(
      status == :active and
        not exists(ForecastRun, scheduled and spec_id == parent(id) and as_known_at == ^cutoff)
    )
    |> Ash.Query.select([:id, :organization_id])
    |> everywhere()
  end

  @doc """
  The runs, of every organization, whose window had closed at `now` and which have no review,
  as `{organization, run_id}`. Runs that abstained are not among them.
  """
  @spec reviews_due(DateTime.t()) :: [{Ash.UUID.t(), Ash.UUID.t()}]
  def reviews_due(%DateTime{} = now) do
    ForecastRun
    |> Ash.Query.filter(
      is_nil(abstention) and datetime_add(as_known_at, horizon_days, :day) <= ^now and
        not exists(ForecastReview, run_id == parent(id))
    )
    |> Ash.Query.select([:id, :organization_id])
    |> everywhere()
  end

  # Ids only, across organizations: each one's work is a job of its own, in its own tenant.
  defp everywhere(query) do
    query
    |> Ash.read!(actor: SystemActor.process(), tenant: nil)
    |> Enum.map(&{&1.organization_id, &1.id})
  end

  @doc """
  Issues the baseline's run for one spec of `tenant` at `cutoff`, unless the schedule
  already did. `:not_due` when the spec is retired or not this organization's, the cutoff is
  not the one of the week of `now`, or the window has closed.
  """
  @spec issue(Ash.UUID.t(), DateTime.t(), keyword()) ::
          {:ok, ForecastRun.t()} | :already_issued | :not_due
  def issue(spec_id, %DateTime{} = cutoff, opts) do
    tenant = Keyword.fetch!(opts, :tenant)
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with %ForecastSpec{status: :active} = spec <- get(ForecastSpec, spec_id, tenant),
         true <- DateTime.compare(cutoff, cutoff(now)) == :eq,
         true <- DateTime.after?(Cases.window_end(cutoff, spec.horizon_days), now) do
      if issued?(spec_id, cutoff, tenant),
        do: :already_issued,
        else: {:ok, Runner.issue(spec, cutoff, tenant: tenant, scheduled: true)}
    else
      _ -> :not_due
    end
  end

  defp issued?(spec_id, cutoff, tenant) do
    ForecastRun
    |> Ash.Query.filter(scheduled and spec_id == ^spec_id and as_known_at == ^cutoff)
    |> Ash.exists?(machinery(tenant))
  end

  @doc """
  Reviews one run of `tenant`, unless it has a review. `:not_due` when there is no such run
  there, it abstained, or its window is still open.
  """
  @spec review(Ash.UUID.t(), keyword()) ::
          {:ok, ForecastReview.t()} | :already_reviewed | :not_due
  def review(run_id, opts) do
    tenant = Keyword.fetch!(opts, :tenant)
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with %ForecastRun{abstention: nil} = run <- get(ForecastRun, run_id, tenant),
         {:reviewed, false} <- {:reviewed, reviewed?(run_id, tenant)},
         {:ok, review} <- Runner.review(run, tenant: tenant, observed_at: now) do
      {:ok, review}
    else
      {:reviewed, true} -> :already_reviewed
      _ -> :not_due
    end
  end

  defp reviewed?(run_id, tenant) do
    ForecastReview
    |> Ash.Query.filter(run_id == ^run_id)
    |> Ash.exists?(machinery(tenant))
  end

  defp get(resource, id, tenant) do
    resource |> Ash.Query.filter(id == ^id) |> Ash.read_one!(machinery(tenant))
  end

  defp machinery(tenant), do: [actor: SystemActor.process(), tenant: tenant]
end

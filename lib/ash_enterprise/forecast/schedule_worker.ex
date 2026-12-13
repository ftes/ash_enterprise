defmodule AshEnterprise.Forecast.ScheduleWorker do
  @moduledoc """
  Issues and reviews the weekly forecasts (`AshEnterprise.Forecast.Schedule`, ADR 0098).

  | Args | Does |
  |---|---|
  | none (the daily tick, `config/config.exs`) | enqueues one job per spec and per run that is due |
  | `organization`, `spec_id`, `cutoff` | issues that spec's run at that cutoff |
  | `organization`, `run_id` | reviews that run |

  A job per spec and per run, so one that fails is retried alone and stops nobody else's. The
  cutoff is in the job's arguments: a retry after midnight on Monday does not move it.

  A job that fails three times is discarded, and the next day's tick enqueues it again while
  it is still due. What makes a repeat harmless is in the database (one scheduled run per
  organization, spec and cutoff; one review per run), not in Oban's uniqueness, which only
  keeps a tick from queueing what is already waiting.
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: :infinity, states: :incomplete]

  alias AshEnterprise.Forecast.Schedule

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) when args == %{} do
    now = DateTime.utc_now()
    cutoff = now |> Schedule.cutoff() |> DateTime.to_iso8601()

    issues =
      for {organization, spec_id} <- Schedule.specs_due(now),
          do: %{"organization" => organization, "spec_id" => spec_id, "cutoff" => cutoff}

    reviews =
      for {organization, run_id} <- Schedule.reviews_due(now),
          do: %{"organization" => organization, "run_id" => run_id}

    Enum.each(issues ++ reviews, &(&1 |> new() |> Oban.insert!()))

    {:ok, %{issues: length(issues), reviews: length(reviews)}}
  end

  def perform(%Oban.Job{
        args: %{"organization" => organization, "spec_id" => spec_id, "cutoff" => cutoff}
      }) do
    {:ok, cutoff, 0} = DateTime.from_iso8601(cutoff)
    done(Schedule.issue(spec_id, cutoff, tenant: organization))
  end

  def perform(%Oban.Job{args: %{"organization" => organization, "run_id" => run_id}}),
    do: done(Schedule.review(run_id, tenant: organization))

  # Not due any more is not a failure: the spec was retired, or the week has passed.
  defp done({:ok, _record}), do: :ok
  defp done(reason) when reason in [:already_issued, :already_reviewed], do: :ok
  defp done(:not_due), do: {:cancel, "not due"}
end

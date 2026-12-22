defmodule AshEnterprise.Bpmn.RecoverySweepScheduleTest do
  @moduledoc """
  The engine's recovery sweep is on the crontab. What it does there is
  `AshEnterprise.Durability.StrandedStepTest`, whose tier runs with the crontab emptied.
  """

  use ExUnit.Case, async: true

  alias AshBpmn.Runtime.SweepWorker

  test "every five minutes, on the engine's queue, and not twice at once" do
    crontab =
      :ash_enterprise
      |> Application.fetch_env!(Oban)
      |> Keyword.fetch!(:plugins)
      |> Enum.find_value(fn
        {Oban.Plugins.Cron, opts} -> opts[:crontab]
        _ -> nil
      end)

    assert [{"*/5 * * * *", SweepWorker, opts}] =
             Enum.filter(crontab, &(elem(&1, 1) == SweepWorker))

    assert opts == [queue: :bpmn, max_attempts: 1]
    assert %{unique: %{states: states}} = SweepWorker.new(%{}, opts).changes
    assert Enum.sort(states) == ~w(available executing retryable scheduled)a
  end
end

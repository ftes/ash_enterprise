defmodule AshEnterprise.Acceptance.PlanTest do
  @moduledoc """
  `mix ash_acceptance.plan --check` (in `check` and CI) over this application's own
  criteria (`AshEnterprise.Acceptance.Offboarding`) and journeys (JRN-93).

  It passes on the configured journeys: every criterion has a step of a journey whose
  purposes include `:acceptance` that can evidence it, in English and French. Then the
  step a criterion needs is deleted, and the check fails, naming the criterion and what
  ran out. The documentation journeys alone evidence nothing: they are not acceptance
  journeys, so the criteria are unreachable without the acceptance one.
  """

  # Swaps `config :ash_journeys, journeys:` for the task's run.
  use ExUnit.Case, async: false

  alias AshAcceptance.Plan
  alias AshEnterprise.Journeys.{Offboarding, OffboardingAcceptance, Teams}
  alias AshEnterprise.Test.Acceptance.JourneyWithoutDeactivate

  defp declared do
    {:ok, declared} = AshAcceptance.Specs.declared()
    declared
  end

  defp plan(modules) do
    {:ok, journeys} = AshJourneys.Lock.declared(modules)
    Plan.plan(declared(), journeys)
  end

  defp entry(report, id), do: Enum.find(report["criteria"], &(&1["id"] == id))

  defp with_journeys(modules, fun) do
    before = Application.fetch_env!(:ash_journeys, :journeys)
    Application.put_env(:ash_journeys, :journeys, modules)

    try do
      fun.()
    after
      Application.put_env(:ash_journeys, :journeys, before)
    end
  end

  defp plan_check, do: Mix.Tasks.AshAcceptance.Plan.run(["--check"])

  test "the configured criteria are this application's offboarding and steward criteria" do
    assert declared() |> Map.keys() |> Enum.sort() == [
             "MDM-1/AC-1",
             "MDM-1/AC-2",
             "MDM-1/AC-3",
             "MDM-1/AC-4",
             "MDM-1/AC-5",
             "OFF-1/AC-1",
             "OFF-1/AC-2",
             "OFF-1/AC-3"
           ]
  end

  test "every criterion is reachable on the configured journeys, by the acceptance journey only" do
    report = plan(Application.fetch_env!(:ash_journeys, :journeys))

    assert Plan.failing(report) == []
    assert report["journeys"] == %{"declared" => 4, "eligible" => 2}

    for entry <- report["criteria"] do
      assert entry["status"] == "reachable", inspect(entry)
      assert entry["candidates"] != []
    end

    assert [%{"step" => "deactivate"}] = entry(report, "OFF-1/AC-1")["candidates"]

    assert entry(report, "OFF-1/AC-2")["candidates"] |> Enum.map(& &1["step"]) |> Enum.sort() ==
             ["leaver_is_signed_in", "signed_out"]

    assert [%{"step" => "open_the_users"}] = entry(report, "OFF-1/AC-3")["candidates"]

    # The steward criteria are evidenced by the steward journey's steps.
    for id <- ~w(MDM-1/AC-1 MDM-1/AC-2 MDM-1/AC-3 MDM-1/AC-4 MDM-1/AC-5) do
      entry = entry(report, id)
      assert Enum.all?(entry["candidates"], &(&1["journey"] == "decide_a_match_candidate"))
    end

    assert entry(report, "MDM-1/AC-1")["candidates"] |> Enum.map(& &1["step"]) |> Enum.sort() ==
             ["confirm_the_match", "mark_it_unsure", "read_the_pair_and_the_evidence"]
  end

  test "the plan check passes on the configured journeys" do
    Mix.shell(Mix.Shell.Process)

    try do
      plan_check()
      assert_received {:mix_shell, :info, [summary]}
      assert summary =~ "8 reachable, 0 partial, 0 unreachable"
    after
      Mix.shell(Mix.Shell.IO)
    end
  end

  test "with the deactivate step deleted, the criterion that needs it is unreachable and the check fails" do
    report = plan([Offboarding, Teams, JourneyWithoutDeactivate])

    assert %{"status" => "unreachable", "missing" => [%{"dimension" => "interaction"}]} =
             entry(report, "OFF-1/AC-1")

    # The steward journey is not configured either, so its five criteria are
    # unreachable beside the offboarding one.
    assert Enum.map(Plan.failing(report), & &1["id"]) == [
             "MDM-1/AC-1",
             "MDM-1/AC-2",
             "MDM-1/AC-3",
             "MDM-1/AC-4",
             "MDM-1/AC-5",
             "OFF-1/AC-1"
           ]

    Mix.shell(Mix.Shell.Process)

    try do
      with_journeys([Offboarding, Teams, JourneyWithoutDeactivate], fn ->
        error = assert_raise Mix.Error, &plan_check/0
        assert error.message =~ "OFF-1/AC-1 (unreachable)"
        refute error.message =~ "OFF-1/AC-2"
      end)
    after
      Mix.shell(Mix.Shell.IO)
    end
  end

  test "the documentation journeys alone evidence no criterion: their purpose is docs only" do
    report = plan([Offboarding, Teams])

    assert report["journeys"] == %{"declared" => 2, "eligible" => 0}

    for entry <- report["criteria"] do
      assert %{"status" => "unreachable", "missing" => [%{"dimension" => "purpose"}]} = entry
    end

    with_journeys([Offboarding, Teams], fn ->
      Mix.shell(Mix.Shell.Process)

      try do
        assert_raise Mix.Error, ~r/8 criteria/, &plan_check/0
      after
        Mix.shell(Mix.Shell.IO)
      end
    end)
  end

  test "the acceptance journey is not documentation: it is never approved or published" do
    {:ok, journeys} = AshJourneys.Lock.declared([OffboardingAcceptance])
    %{ir: ir} = journeys["a_leaver_loses_access"]

    assert AshJourneys.Purpose.of(ir) == [:acceptance, :regression]
    refute AshJourneys.Purpose.docs?(ir)
  end
end

defmodule AshEnterprise.Forecast.DemoDataTest do
  @moduledoc """
  The demo's forecasts (`AshEnterprise.Forecast.DemoData`): what a person reads of them is
  what the runner made of the recorded history, and filling the tenant again adds nothing.
  """

  use AshEnterprise.DataCase, async: false

  # The clinic's demo data ingests its licence documents into the evidence store.
  @moduletag evidence: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Bpmn.Instance
  alias AshEnterprise.Credentialing.DemoData, as: ClinicData
  alias AshEnterprise.Forecast
  alias AshEnterprise.Forecast.{DemoData, Runner, Schedule}

  # A Thursday.
  @now ~U[2026-03-05 10:00:00.000000Z]

  test "the question has cases to read and a track record, made by the runner" do
    admin = tenant!()
    ClinicData.populate(admin.tenant)
    opts = [actor: admin.actor, tenant: admin.tenant]

    %{spec: spec, runs: runs} = DemoData.populate(admin.tenant, now: @now)

    assert [this_week | before] = Enum.sort_by(runs, & &1.as_known_at, {:desc, DateTime})
    assert this_week.as_known_at == Schedule.cutoff(@now)
    assert this_week.scheduled
    assert length(before) == 6
    refute Enum.any?(before, & &1.scheduled)

    cases = Forecast.list_case_forecasts!(this_week.id, opts)
    assert length(cases) > 2
    assert Enum.any?(cases, &is_float(&1.probability))
    assert Enum.all?(cases, &(&1.subject_type =~ "Clinician"))

    assert [record] = Forecast.list_track_records!(DemoData.spec_key(), opts)
    assert %{runs: 7, scored: 6, withheld: 0, unreadable: 0, issued_late: 6} = record
    assert record.baseline?
    assert record.scored_cases > 0

    # The same question asked again of the same history: nothing here was written by hand.
    for run <- runs do
      assert Runner.issue(spec, run.as_known_at, tenant: admin.tenant).run_digest ==
               run.run_digest
    end
  end

  test "filling it again adds nothing, and a later week adds its own run" do
    admin = tenant!()
    ClinicData.populate(admin.tenant)
    cases = fn -> Ash.count!(Instance, tenant: admin.tenant, authorize?: false) end

    %{runs: first} = DemoData.populate(admin.tenant, now: @now)
    started = cases.()
    %{runs: again} = DemoData.populate(admin.tenant, now: @now)

    assert Enum.map(again, & &1.id) == Enum.map(first, & &1.id)

    %{runs: later} = DemoData.populate(admin.tenant, now: DateTime.add(@now, 7, :day))
    assert length(later) == length(first) + 1
    assert cases.() == started
  end
end

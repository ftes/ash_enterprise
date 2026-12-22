defmodule AshEnterprise.Forecast.DemoData do
  @moduledoc """
  The demo tenant's forecasts (ADR 0098): one question, the recorded history that answers it,
  and what the runner and the schedule made of it.

  The question is whether an open registration check will be finished within seven days. The
  **history is synthetic**: eighty days of registration checks of the demo clinic's
  clinicians, one started every second day, with the time of each start and end written as if
  the engine had recorded it then. Nothing runs them, so they have a start and an end and no
  steps between.

  The **forecasts are not written here**. `AshEnterprise.Forecast.Runner` issues one run at
  each of the six Mondays before this week's, as a replay of what was known then, and reviews
  it; the track record counts all six as `issued_late`, since nobody could have acted on them.
  This week's run is the one the weekly schedule makes (`AshEnterprise.Forecast.Schedule`).

  A second run finds the question and adds nothing but the run and the reviews that have
  fallen due since.
  """

  require Ash.Query

  alias AshEnterprise.Bpmn.{Definition, Instance, ProcessEvent}
  alias AshEnterprise.Credentialing.Clinician
  alias AshEnterprise.Forecast
  alias AshEnterprise.Forecast.{ForecastRun, ForecastSpec, Runner, Schedule}
  alias AshEnterprise.Platform.SystemActor

  @spec_key "registration_check.finished_7d"
  @process_key "demo.registration_check"
  @horizon_days 7
  @replayed_weeks 6

  # How long each check took, in days, in turn; every fifth ended in a refusal.
  @days_taken [4, 9, 6, 12, 20, 5, 15, 8]
  @started_days_ago Enum.to_list(80..2//-2)

  @xml ~S(<?xml version="1.0" encoding="UTF-8"?>) <>
         ~S(<definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL" ) <>
         ~S(targetNamespace="urn:demo-registration-check">) <>
         ~S(<process id="demo_registration_check" isExecutable="true">) <>
         ~S(<startEvent id="start"/><endEvent id="end"/>) <>
         ~S(<sequenceFlow id="flow" sourceRef="start" targetRef="end"/>) <>
         ~S(</process></definitions>)

  @doc "The key of the demo's question."
  @spec spec_key() :: String.t()
  def spec_key, do: @spec_key

  @doc """
  Fills `tenant`, whose clinic must exist already, and returns `%{spec:, runs:}`. `:now` is
  the instant to count the history back from.
  """
  @spec populate(Ash.UUID.t(), keyword()) :: %{spec: ForecastSpec.t(), runs: [ForecastRun.t()]}
  def populate(tenant, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    machinery = [actor: SystemActor.process(), tenant: tenant]
    spec = spec(machinery) || first_time!(now, machinery)

    Schedule.issue(spec.id, Schedule.cutoff(now), tenant: tenant, now: now)

    runs =
      Forecast.list_forecast_runs!(
        [query: [filter: [spec_id: spec.id], sort: [as_known_at: :asc]]] ++ machinery
      )

    for run <- runs, do: Schedule.review(run.id, tenant: tenant, now: now)

    %{spec: spec, runs: runs}
  end

  defp spec(opts) do
    ForecastSpec |> Ash.Query.filter(key == ^@spec_key) |> Ash.read_one!(opts)
  end

  # All of it or none, so that the question being there means that its history is.
  defp first_time!(now, opts) do
    {:ok, spec} =
      Ash.transact([ForecastSpec, ForecastRun, Instance, ProcessEvent, Definition], fn ->
        # Only the engine writes these records, and no engine ran this history.
        history!(Schedule.cutoff(now), now, [authorize?: false] ++ opts)

        spec =
          Forecast.declare_forecast_spec!(
            %{
              key: @spec_key,
              question: "Will an open registration check be finished within 7 days?",
              subject_type: inspect(Clinician),
              horizon_days: @horizon_days,
              minimum_cases: 5
            },
            opts
          )

        for week <- @replayed_weeks..1//-1 do
          cutoff = now |> Schedule.cutoff() |> DateTime.add(-7 * week, :day)
          Runner.issue(spec, cutoff, opts)
        end

        spec
      end)

    spec
  end

  defp history!(monday, now, opts) do
    definition =
      %{key: @process_key, name: "Registration check (recorded history)", xml: @xml}
      |> Definition.create!(opts)
      |> Definition.publish!(opts)

    clinicians =
      Clinician |> Ash.Query.sort(last_name: :asc) |> Ash.Query.select([:id]) |> Ash.read!(opts)

    @started_days_ago
    |> Enum.with_index()
    |> Enum.each(fn {days_ago, index} ->
      started = DateTime.add(monday, -days_ago, :day)
      ended = DateTime.add(started, Enum.at(@days_taken, rem(index, length(@days_taken))), :day)
      clinician = Enum.at(clinicians, rem(index, length(clinicians)))

      instance = instance!(clinician, definition, started, opts)
      event!(instance, :instance_started, started, opts)

      if not DateTime.after?(ended, now), do: end!(instance, index, ended, opts)
    end)
  end

  defp end!(instance, index, at, opts) when rem(index, 5) == 4 do
    event!(instance, :instance_errored, at, opts)
    instance |> Ash.Changeset.for_update(:mark_errored, %{}, opts) |> Ash.update!()
  end

  defp end!(instance, _index, at, opts) do
    event!(instance, :instance_completed, at, opts)
    instance |> Ash.Changeset.for_update(:mark_completed, %{}, opts) |> Ash.update!()
  end

  defp instance!(clinician, definition, started, opts) do
    Instance
    |> Ash.Changeset.for_create(
      :create,
      %{
        subject_type: to_string(Clinician),
        subject_id: clinician.id,
        process_key: @process_key,
        execution_context: :live,
        definition_id: definition.id
      },
      opts
    )
    |> Ash.Changeset.force_change_attribute(:inserted_at, started)
    |> Ash.create!()
  end

  defp event!(instance, kind, at, opts) do
    ProcessEvent
    |> Ash.Changeset.for_create(:create, %{instance_id: instance.id, kind: kind}, opts)
    |> Ash.Changeset.force_change_attribute(:recorded_at, at)
    |> Ash.create!()
  end
end

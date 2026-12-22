defmodule AshEnterprise.Execution.RunReadingsTest do
  @moduledoc """
  How a run is doing, read from this application's own rows as the person asking
  (`AshEnterprise.Execution.RunReadings`, ADR 0056). What each fact means is tested in the
  package (`AshAgent.Run.Reading`); here it is that the facts are the recorded ones, that a
  reader learns nothing they may not read, and that the cost does not grow with the tree.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Delegating
  import AshEnterprise.Test.Execution.Runs

  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{Invocation, Run, RunReadings, Step}
  alias AshEnterprise.Test.DailyFixtures

  setup do
    in_zone!()
    clinic = clinic!()
    agents!(clinic)
    lead = DailyFixtures.member!(clinic.admin, "Clinic lead", [])
    %{clinic: clinic, lead: lead, nurse: clinic.nurse, run: lead!(clinic.nurse)}
  end

  defp read(run, member) do
    {:ok, readings} = RunReadings.read([run.id], actor: member.actor, tenant: member.tenant)
    readings[run.id]
  end

  defp codes(reading), do: Enum.map(reading.reasons, & &1.code)
  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds)

  # The run has asked for a note that a person has to approve.
  defp asked!(run) do
    title = "SYNTHETIC: approved #{System.unique_integer([:positive])}"

    script!([
      {:tools, [{"c1", "clinic_note_record_approved", %{"input" => %{"title" => title}}}]}
    ])

    :waiting = step!(run)
    call(run, "c1")
  end

  defp approve!(call, %{actor: actor, tenant: tenant}) do
    %{approval_task: task} = Ash.load!(call, :approval_task, authorize?: false)

    {:ok, _decided} =
      AshBpmn.complete_task(task, outcome: "approved", actor: actor, tenant: tenant)
  end

  describe "a run" do
    test "is read from its start to its end", ctx do
      %{run: run, nurse: nurse, clinic: clinic} = ctx

      assert %{reading: :thinking, last_progress: nil, reasons: [%{code: :queued}]} =
               read(run, nurse)

      call = asked!(run)
      waits = read(run, nurse)
      assert {waits.reading, codes(waits)} == {:waiting_on_person, [:needs_approval]}
      assert %{kind: :turn} = waits.last_progress
      assert [%{state: :awaiting_approval}] = waits.open_calls

      # Decided, though the nurse may not read the task, and not applied yet.
      approve!(call, ctx.lead)
      decided = read(run, nurse)
      assert {decided.reading, codes(decided)} == {:thinking, [:decided_not_applied]}

      # Applied, and not run: that is what it says, and a person's decision is no progress.
      %{status: :ready} = Execution.apply_invocation_decision!(call(call), oban(clinic.tenant))
      approved = read(run, nurse)
      assert {approved.reading, codes(approved)} == {:thinking, [:approved_not_run]}
      assert [%{state: :approved_not_run, id: id}] = approved.open_calls
      assert id == call.id
      assert approved.last_progress == waits.last_progress

      {:ok, :succeeded} = execute(call)
      ran = read(run, nurse)
      assert {ran.last_progress.kind, ran.last_progress.id} == {:call, call.id}
      assert {ran.open_calls, codes(ran)} == {[], [:calls_ended]}

      script!([{:text, "SYNTHETIC: done"}])
      :completed = step!(run)
      assert %{reading: :completed, silent_for: nil, reasons: []} = read(run, nurse)
    end

    test "that is approved and never run is stalled after a while", ctx do
      call = asked!(ctx.run)
      approve!(call, ctx.lead)
      Execution.apply_invocation_decision!(call(call), oban(ctx.clinic.tenant))
      Ash.Seed.update!(call(call), %{modified_on: ago(900)}, tenant: ctx.clinic.tenant)

      assert %{reading: :stalled, reasons: [%{code: :approved_not_run, since: _, limit: 300}]} =
               read(ctx.run, ctx.nurse)
    end

    test "whose worker dies at every claim is stalled while its lease holds", ctx do
      for _claim <- 1..4 do
        script!([{:exit, :killed}])
        catch_exit(step!(ctx.run))
        elapse_lease!(ctx.run)
        Execution.recover_agent_run!(run(ctx.run), oban(ctx.clinic.tenant))
      end

      reading = read(ctx.run, ctx.nurse)
      assert {reading.reading, hd(codes(reading))} == {:stalled, :claimed_without_turn}
      assert reading.last_progress == nil
    end

    test "that a person resumed has not got anywhere by it", ctx do
      opts = [actor: ctx.clinic.admin.actor, tenant: ctx.clinic.tenant]
      Execution.pause_agent_run!(ctx.run.id, opts)
      assert %{reading: :paused, reasons: [%{code: :paused} | _]} = read(ctx.run, ctx.nurse)

      Execution.resume_agent_run!(ctx.run.id, opts)
      assert %{reading: :thinking, last_progress: nil} = read(ctx.run, ctx.nurse)
    end

    test "gets nowhere by a call a person settled, or a question a person answered", ctx do
      call = asked!(ctx.run)
      resolver = ctx.clinic.admin.user.id

      for by <- [%{resolved_by_id: resolver}, %{effect_system: "human_input"}] do
        ended = Map.merge(%{status: :succeeded, resolved_by_id: nil}, by)
        Ash.Seed.update!(call(call), ended, tenant: ctx.clinic.tenant)

        assert %{last_progress: %{kind: :turn}} = read(ctx.run, ctx.nurse)
      end
    end
  end

  describe "a run and the child it waits for" do
    setup %{run: run} do
      {call, child} = delegated!(run)
      %{call: call, child: child}
    end

    test "says when the child is stuck", %{run: run, child: child, call: call, nurse: nurse} do
      assert %{reading: :thinking, reasons: [%{code: :child_at_work}]} = read(run, nurse)

      set!(child, status: "running", lease_expires_at: ago(900))
      reading = read(run, nurse)

      assert reading.reading == :stalled
      assert [%{code: :child_stalled, child: child_id, call: call_id}] = reading.reasons
      assert {child_id, call_id} == {child.id, call.id}
      assert reading.stuck == [child.id]
      assert [%{reading: :stalled, reasons: [%{code: :lease_expired}]}] = reading.children
    end

    test "a child asked for alone knows that the run above it is paused", ctx do
      Execution.pause_agent_run!(ctx.run.id,
        actor: ctx.clinic.admin.actor,
        tenant: ctx.clinic.tenant
      )

      assert %{reading: :paused, reasons: [%{code: :paused_above, run: above}]} =
               read(ctx.child, ctx.nurse)

      assert above == ctx.run.id
    end

    test "a child the reader may not read is there, and how it is doing is not known", ctx do
      Ash.Seed.update!(run(ctx.child), %{owner_id: ctx.lead.user.id}, tenant: ctx.clinic.tenant)

      reading = read(ctx.run, ctx.nurse)
      assert [%{run_id: id, reading: :not_known}] = reading.children
      assert {id, reading.reading} == {ctx.child.id, :not_known}
    end

    test "costs the same however many there are", ctx do
      opts = [actor: ctx.nurse.actor, tenant: ctx.nurse.tenant]
      {one, {:ok, _}} = queries(fn -> RunReadings.read([ctx.run.id], opts) end)

      # Another tree, whose run also waits on a call, and a call of the child's.
      other = lead!(ctx.nurse)
      {_call, _child} = delegated!(other)
      script!([{:tools, [record_call("n1", "SYNTHETIC: a"), record_call("n2", "SYNTHETIC: b")]}])
      :waiting = step!(ctx.child)

      ids = [ctx.run.id, other.id, ctx.child.id]
      {many, {:ok, readings}} = queries(fn -> RunReadings.read(ids, opts) end)

      assert map_size(readings) == 3
      assert many == one
    end
  end

  describe "who may read it" do
    test "a run the reader may not read has no reading, in its tenant or another's", ctx do
      stranger = DailyFixtures.member!(ctx.clinic.admin, "Porter", [])
      other = DailyFixtures.tenant!()

      for member <- [stranger, other] do
        assert {:ok, %{}} ==
                 RunReadings.read([ctx.run.id], actor: member.actor, tenant: member.tenant)
      end

      # Nor has one asked for from another tenant by someone who may read it in its own.
      assert {:ok, %{}} ==
               RunReadings.read([ctx.run.id], actor: ctx.nurse.actor, tenant: other.tenant)
    end

    test "what a reader of the run may not see is not known, and never none", ctx do
      asked!(ctx.run)

      grants = [{Run, :read, :global}, {Step, :read, :global}, {Invocation, :read, :global}]

      auditor = fn grants ->
        name = "Auditor #{System.unique_integer([:positive])}"
        DailyFixtures.member!(ctx.clinic.admin, name, grants)
      end

      assert %{reading: :waiting_on_person} = read(ctx.run, auditor.(grants))

      reading = read(ctx.run, auditor.([{Run, :read, :global}, {Step, :read, :global}]))
      assert {reading.reading, reading.open_calls} == {:not_known, :unknown}
      assert %{code: :not_known, fact: :calls} in reading.reasons
      assert reading.last_progress == :unknown

      reading = read(ctx.run, auditor.([{Run, :read, :global}, {Invocation, :read, :global}]))
      assert {reading.reading, reading.last_progress} == {:waiting_on_person, :unknown}
    end
  end

  describe "the package's gatherer, on this application's tenanted resources" do
    defp gather(ids, opts) do
      AshAgent.Run.Readings.read(
        ids,
        Keyword.merge([run: Run, step: Step, invocation: Invocation], opts)
      )
    end

    test "reads in the tenant it is given and in no other", ctx do
      other = DailyFixtures.tenant!()
      own = [actor: ctx.nurse.actor, tenant: ctx.nurse.tenant]

      assert {:ok, %{} = mine} = gather([ctx.run.id], own)
      assert %{reading: :thinking, reasons: [%{code: :queued}]} = mine[ctx.run.id]

      assert {:ok, elsewhere} = gather([ctx.run.id], actor: ctx.nurse.actor, tenant: other.tenant)
      assert elsewhere == %{}
    end

    test "gives what the host's module gives for the same reader", ctx do
      asked!(ctx.run)
      opts = [actor: ctx.nurse.actor, tenant: ctx.nurse.tenant]

      {:ok, host} = RunReadings.read([ctx.run.id], opts)

      {:ok, package} =
        gather([ctx.run.id],
          actor: ctx.nurse.actor,
          tenant: ctx.nurse.tenant,
          tasks: %{awaiting_approval: {:approval_task, [:completed, :cancelled]}}
        )

      assert Map.keys(package) == Map.keys(host)
      assert package[ctx.run.id].reading == host[ctx.run.id].reading
      assert package[ctx.run.id].reasons == host[ctx.run.id].reasons
    end
  end

  defp queries(fun) do
    handler = "run-readings-#{System.unique_integer([:positive])}"
    test = self()

    :telemetry.attach(
      handler,
      [:ash_enterprise, :repo, :query],
      fn _event, _measurements, _metadata, _config -> send(test, {handler, :query}) end,
      nil
    )

    result = fun.()
    :telemetry.detach(handler)
    {count(handler, 0), result}
  end

  defp count(handler, so_far) do
    receive do
      {^handler, :query} -> count(handler, so_far + 1)
    after
      0 -> so_far
    end
  end
end

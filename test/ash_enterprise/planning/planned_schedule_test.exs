defmodule AshEnterprise.Planning.PlannedScheduleTest do
  @moduledoc """
  What a reviewer sees before an apply and what a task carries after one (ADR 0062, ADR
  0078): the candidate's preview counts, the stamp an applied plan leaves on each task, and
  the explanation of a planned schedule down to the snapshot's inputs.

  The negative cases come first: an erased plan, a stale or decided candidate, a reader
  without the planning grant, a stamp naming an unknown candidate or another snapshot, and a
  schedule written by hand.

  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Planning.TestKit
  import AshEnterprise.Test.DailyFixtures, only: [member!: 3]

  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Erasure
  alias AshEnterprise.Planning
  alias AshEnterprise.Planning.CheckPipeline
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.Explainers.PlannedSchedule

  @preview [:preview_status, :preview_schedules, :preview_unschedules]

  setup do
    publish_requirements!()
    w = world!()
    a = task!(w, "write", 60)
    b = task!(w, "review", 30)
    {run, payload} = solved!(w)
    :ok = CheckPipeline.process(run)
    [candidate] = Planning.list_planning_candidates!(w.aopts)
    {:ok, snapshot} = AshPlanning.Snapshot.from_payload(payload)
    %{w: w, run: run, candidate: candidate, snapshot: snapshot, tasks: [a, b]}
  end

  defp preview(w, candidate) do
    candidate
    |> Ash.load!(@preview, w.aopts)
    |> Map.take(@preview)
  end

  defp applied!(%{w: w, candidate: candidate}) do
    candidate
    |> Planning.approve_planning_candidate!(%{}, w.aopts)
    |> Planning.apply_planning_candidate!(%{}, w.aopts)
  end

  defp shred_plan!(run) do
    scope = Ash.get!(Erasure.Scope, run.erasure_scope_id, authorize?: false)
    Erasure.shred_scope!(scope, scope.ref, "planned schedule test", authorize?: false)
  end

  defp explain(reader, task, field \\ "scheduled_start_at") do
    Provenance.explain("#{Provenance.base()}/task/#{task.id}##{field}",
      actor: reader.actor,
      tenant: reader.tenant
    )
  end

  defp planned_steps(explanation) do
    Enum.filter(
      explanation.steps,
      &(is_binary(&1.activity) and String.starts_with?(&1.activity, "planning_candidate:"))
    )
  end

  defp task(w, id), do: Task.read!(w.aopts) |> Enum.find(&(&1.id == id))

  # Calls the explainer as the walk would, with the reader's own read of the task.
  defp explain_direct(reader, task) do
    {:ok, address} =
      AshProvenance.Address.parse("#{Provenance.base()}/task/#{task.id}#scheduled_start_at",
        base: Provenance.base()
      )

    PlannedSchedule.explain(
      %{
        address: address,
        resource: Task,
        record: task,
        field: :scheduled_start_at,
        value: task.scheduled_start_at
      },
      %{actor: reader.actor, tenant: reader.tenant}
    )
  end

  describe "preview" do
    test "an erased plan has no preview and no counts", ctx do
      shred_plan!(ctx.run)

      assert %{preview_status: :erased, preview_schedules: nil, preview_unschedules: nil} =
               preview(ctx.w, ctx.candidate)
    end

    test "a source that moved since the snapshot reads as stale, without counts", ctx do
      [a, _] = ctx.tasks
      Task.set_estimate_mine!(a.id, 90, ctx.w.aopts)

      assert %{preview_status: :stale, preview_schedules: nil} = preview(ctx.w, ctx.candidate)
    end

    test "a decided candidate has nothing to preview", ctx do
      applied = applied!(ctx)
      assert %{preview_status: :decided, preview_schedules: nil} = preview(ctx.w, applied)
    end

    test "a reader without the planning grant cannot reach the candidate or its preview", ctx do
      reader = member!(ctx.w.admin, "No planning", [])

      assert [] =
               Planning.list_planning_candidates!(
                 actor: reader.actor,
                 tenant: reader.tenant,
                 load: @preview
               )
    end

    test "loading the preview, however often, writes nothing: no event, no row, no change", ctx do
      tenant = ctx.w.aopts[:tenant]

      footprint = fn ->
        candidate = Planning.get_planning_candidate!(ctx.candidate.id, ctx.w.aopts)

        %{
          events: Ash.count!(AshEnterprise.Audit.EventLog, authorize?: false, tenant: tenant),
          planning:
            for resource <- [
                  Planning.Run,
                  Planning.Candidate,
                  Planning.CheckResult,
                  Planning.Binding,
                  Planning.ModelVersion
                ] do
              {resource, Ash.count!(resource, authorize?: false, tenant: tenant)}
            end,
          tasks:
            Task.read!(ctx.w.aopts) |> Enum.map(&{&1.id, &1.scheduled_start_at, &1.modified_on}),
          candidate:
            Map.take(candidate, [:disposition, :freshness, :version_number, :modified_on])
        }
      end

      before = footprint.()

      for _ <- 1..3 do
        assert %{preview_status: :ready} = preview(ctx.w, ctx.candidate)
      end

      assert footprint.() == before
    end

    test "a current candidate counts what the apply would write, and writes nothing", ctx do
      assert %{preview_status: :ready, preview_schedules: 2, preview_unschedules: 0} =
               preview(ctx.w, ctx.candidate)

      for task <- Task.read!(ctx.w.aopts), do: assert(is_nil(task.scheduled_start_at))
    end
  end

  describe "stamp" do
    test "a schedule written by hand carries no stamp, and clears one", ctx do
      %{w: w, candidate: candidate, snapshot: snapshot, tasks: [a, _]} = ctx
      applied!(ctx)

      stamped = task(w, a.id)
      assert stamped.planning_candidate_id == candidate.id
      assert stamped.planning_snapshot_digest == snapshot.digest
      assert stamped.planning_execution_context == :live

      from = DateTime.utc_now() |> DateTime.add(86_400, :second) |> DateTime.truncate(:second)
      Task.schedule_mine!(a.id, from, DateTime.add(from, 3600, :second), w.aopts)

      by_hand = task(w, a.id)
      assert is_nil(by_hand.planning_candidate_id)
      assert is_nil(by_hand.planning_snapshot_digest)
      assert is_nil(by_hand.planning_execution_context)
    end

    test "the stamp is not an input of the self-service actions", ctx do
      [a, _] = ctx.tasks
      from = DateTime.utc_now() |> DateTime.add(86_400, :second) |> DateTime.truncate(:second)

      assert {:error, %Ash.Error.Invalid{}} =
               Task.schedule_mine(
                 a.id,
                 from,
                 DateTime.add(from, 3600, :second),
                 %{planning_candidate_id: ctx.candidate.id},
                 ctx.w.aopts
               )
    end

    test "every task the apply placed carries the candidate, the snapshot and the context", ctx do
      %{w: w, candidate: candidate, snapshot: snapshot, tasks: tasks} = ctx
      applied!(ctx)

      for %{id: id} <- tasks do
        assert %{
                 planning_candidate_id: candidate_id,
                 planning_snapshot_digest: digest,
                 planning_execution_context: :live
               } = task(w, id)

        assert candidate_id == candidate.id
        assert digest == snapshot.digest
      end
    end
  end

  describe "explain" do
    test "an erased plan is an erased gap, and names no input", ctx do
      [a, _] = ctx.tasks
      applied!(ctx)
      shred_plan!(ctx.run)

      assert {:ok, %{gaps: gaps, steps: []}} = explain_direct(ctx.w.admin, task(ctx.w, a.id))
      assert [%{kind: :erased}] = gaps
    end

    test "a reader without the planning grant learns nothing of the plan", ctx do
      [a, _] = ctx.tasks
      applied!(ctx)
      stamped = task(ctx.w, a.id)
      reader = member!(ctx.w.admin, "No planning", [])

      # The explainer reads the candidate as the reader: withheld, and nothing named.
      assert {:ok, %{gaps: [%{kind: :unreadable}], steps: []}} = explain_direct(reader, stamped)

      # Through the walk the reader cannot reach the task at all.
      result = explain(reader, stamped)
      refute inspect(result) =~ ctx.snapshot.digest
      refute inspect(result) =~ ctx.candidate.id
    end

    test "a stamp naming an unknown candidate is unreadable; another snapshot is failed", ctx do
      [a, _] = ctx.tasks
      applied!(ctx)
      stamped = task(ctx.w, a.id)

      unknown = %{stamped | planning_candidate_id: Ash.UUID.generate()}
      assert {:ok, %{gaps: [%{kind: :unreadable}]}} = explain_direct(ctx.w.admin, unknown)

      other = %{stamped | planning_snapshot_digest: hex("e")}
      assert {:ok, %{gaps: [%{kind: :failed}], steps: []}} = explain_direct(ctx.w.admin, other)
    end

    test "a schedule written by hand is left to the other explainers", ctx do
      [a, _] = ctx.tasks
      from = DateTime.utc_now() |> DateTime.add(86_400, :second) |> DateTime.truncate(:second)
      Task.schedule_mine!(a.id, from, DateTime.add(from, 3600, :second), ctx.w.aopts)

      assert :pass = explain_direct(ctx.w.admin, task(ctx.w, a.id))

      assert {:ok, %{explanation: explanation}} = explain(ctx.w.admin, task(ctx.w, a.id))
      assert planned_steps(explanation) == []
    end

    test "a planned schedule explains itself down to the snapshot's inputs", ctx do
      %{w: w, candidate: candidate, run: run, snapshot: snapshot, tasks: [a, b]} = ctx
      applied!(ctx)

      for field <- ["scheduled_start_at", "scheduled_end_at"] do
        assert {:ok, %{explanation: explanation}} = explain(w.admin, task(w, a.id), field)

        assert [generated | used] = planned_steps(explanation)
        assert generated.relation == :was_generated_by
        assert generated.activity == "planning_candidate:#{candidate.id}"
        assert generated.execution_context == :live
        assert %AshProvenance.Plan{key: key} = generated.plan
        assert key == w.mv.key

        assert Enum.any?(
                 explanation.steps,
                 &(&1.relation == :was_derived_from and &1.antecedent.type == "planning_run" and
                     &1.antecedent.id == run.id)
               )

        refs = for %{relation: :used, entity: ref} <- used, do: {ref.resource, ref.id}
        assert {"task", a.id} in refs
        assert {"task", b.id} in refs

        for %{entity: ref} <- used do
          assert ref.as_of == snapshot.knowledge_cutoff
          assert is_integer(ref.version_number)
        end
      end
    end
  end
end

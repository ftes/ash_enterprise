defmodule AshEnterprise.Execution.ResolutionTest do
  @moduledoc """
  A person settles an invocation whose outcome is unknown (ADR 0055): the outside call's
  acknowledgement was lost, its target has no lookup that can tell, so the row waits on
  a resolution task, and an administrator records `succeeded`, `failed` or `retry` on it
  through `HumanTask.resolve`. The `:apply_resolution` trigger applies the decision, and
  the row follows.

  The outside board is `AshEnterprise.Test.Execution.FakeBoard`, a `Req.Test` stub
  behind the Nango façade.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3, actor: 1]

  require Ash.Query

  alias AshBpmn.Runtime.Oban.TestJobs
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{Invocation, Resolution}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Test.Execution.FakeBoard

  @unchecked "AshEnterprise.Test.Execution.ReferralBoard.refer_unchecked"

  setup do
    FakeBoard.start!()
    admin = tenant!()
    nurse = member!(admin, "Nurse #{System.unique_integer([:positive])}", [])
    %{admin: admin, nurse: nurse, tenant: admin.tenant}
  end

  defp oban(ctx), do: [actor: SystemActor.oban(), tenant: ctx.tenant]
  defp get(row, ctx), do: Execution.get_invocation!(row.id, oban(ctx))

  # The nurse refers a patient; the board takes the referral and the answer is lost.
  defp unknown!(ctx) do
    FakeBoard.mode(:lose_ack)

    row =
      Execution.invoke!(
        @unchecked,
        %{"patient" => "SYNTHETIC patient #{System.unique_integer([:positive])}"},
        %{key: "refer:#{System.unique_integer([:positive])}"},
        actor: ctx.nurse.actor,
        tenant: ctx.tenant
      )

    assert :outcome_unknown = Execution.execute_invocation!(%{"id" => row.id}, oban(ctx))
    assert :resolution_requested = Execution.reconcile_invocation!(%{"id" => row.id}, oban(ctx))
    FakeBoard.mode(:accept)
    get(row, ctx)
  end

  defp resolution_task(row, ctx) do
    key = Resolution.key()
    id = row.id

    HumanTask
    |> Ash.Query.filter(subject_id == ^id and node_id == ^key)
    |> Ash.read_one!(authorize?: false, tenant: ctx.tenant)
  end

  # The task's pending timers: in tests the engine keeps them in its own store.
  defp timers(task), do: Enum.filter(TestJobs.all(), &(&1.args["task_id"] == task.id))

  defp act(action, task, who, ctx, extra \\ %{}) do
    HumanTask
    |> Ash.ActionInput.for_action(action, Map.put(extra, :record_id, task.id),
      actor: actor(who.user),
      tenant: ctx.tenant
    )
    |> Ash.run_action()
  end

  defp interventions(row, ctx) do
    AshEnterprise.Execution.Intervention
    |> Ash.Query.filter(invocation_id == ^row.id)
    |> Ash.read!(authorize?: false, tenant: ctx.tenant)
  end

  # What the outside system says about the referral, by a callback.
  defp told!(row, ctx, outcome, extra \\ %{}) do
    Execution.complete_invocation_externally!(
      get(row, ctx),
      Map.merge(%{outcome: outcome, via: "callback"}, extra),
      oban(ctx)
    )
  end

  defp contradictions(row, ctx) do
    ctx.tenant
    |> AshCompliance.Domain.findings_for_organization!(authorize?: false)
    |> Enum.filter(&(&1.subject_id == row.id))
  end

  defp apply_resolutions do
    AshOban.Test.schedule_and_run_triggers({Invocation, :apply_resolution},
      drain_queues?: true
    )
  end

  test "an unknown outcome waits on a task the administrators may resolve", ctx do
    row = unknown!(ctx)
    assert {row.status, row.error_code} == {:outcome_unknown, "server_error"}

    task = resolution_task(row, ctx)
    assert {task.status, task.instance_id} == {:open, nil}
    assert task.subject_type == to_string(Invocation)

    # Nothing applies it until someone decides.
    apply_resolutions()
    assert get(row, ctx).status == :outcome_unknown

    # The requester holds no role and is not a candidate.
    assert {:error, _} =
             act(:resolve, task, ctx.nurse, ctx, %{outcome: :succeeded, comment: "Checked."})

    assert get(row, ctx).status == :outcome_unknown
  end

  for {outcome, status} <- [succeeded: :succeeded, failed: :failed, retry: :ready] do
    test "an administrator records #{outcome} and the row follows", ctx do
      row = unknown!(ctx)
      task = resolution_task(row, ctx)

      assert {:ok, _message} =
               act(:resolve, task, ctx.admin, ctx, %{
                 outcome: unquote(outcome),
                 comment: "Checked with the board."
               })

      assert %{status: :completed, outcome: outcome} = resolution_task(row, ctx)
      assert outcome == to_string(unquote(outcome))

      apply_resolutions()

      resolved = get(row, ctx)
      assert resolved.resolved_by_id == ctx.admin.user.id
      assert resolved.reconciled_via == "operator"

      if unquote(outcome) == :retry do
        # Ready again with its `:execute` job enqueued in the same transaction (the
        # settlement's own apply job may already have run it); run, it refers the patient
        # a second time, on purpose: the operator said the first referral did not happen.
        assert resolved.status in [unquote(status), :succeeded]

        if resolved.status == :ready,
          do: assert(:succeeded = Execution.execute_invocation!(%{"id" => row.id}, oban(ctx)))

        assert get(row, ctx).status == :succeeded
        assert FakeBoard.calls() == 2
      else
        assert resolved.status == unquote(status)
        assert FakeBoard.calls() == 1
      end
    end
  end

  test "a resolution task is decided only through resolve, and resolve only decides one",
       ctx do
    row = unknown!(ctx)
    task = resolution_task(row, ctx)

    for action <- [:approve, :reject] do
      assert {:error, error} = act(action, task, ctx.admin, ctx)
      assert Exception.message(error) =~ "resolve it with succeeded, failed or retry"
    end

    assert resolution_task(row, ctx).status == :open

    # Nor through the board's Complete, once claimed.
    assert {:ok, _} = act(:claim_task, task, ctx.admin, ctx)

    assert {:error, error} =
             act(:complete_task, task, ctx.admin, ctx, %{outcome: :approved})

    assert Exception.message(error) =~ "resolve it with succeeded, failed or retry"
    assert resolution_task(row, ctx).status == :claimed

    # And resolve refuses any other task.
    approval = %{task | node_id: "invocation.approval"}
    assert {:error, _} = Resolution.check(approval, :resolve)
    assert :ok = Resolution.check(approval, :decide)
  end

  test "settled from the task, it is recorded as the recovery surface's act, and needs a reason",
       ctx do
    row = unknown!(ctx)
    task = resolution_task(row, ctx)

    for comment <- [nil, ""] do
      assert {:error, _} =
               act(:resolve, task, ctx.admin, ctx, %{outcome: :retry, comment: comment})
    end

    assert resolution_task(row, ctx).status == :open
    assert interventions(row, ctx) == []

    assert {:ok, _} =
             act(:resolve, task, ctx.admin, ctx, %{
               outcome: :retry,
               comment: "The board has no such referral."
             })

    assert [%{act: :resolve, resolution: :retry, reason: "The board has no such referral."} = i] =
             interventions(row, ctx)

    assert i.owner_id == ctx.admin.user.id
  end

  test "a resolution task is due in a day, reminds then, and escalates after three", ctx do
    task = ctx |> unknown!() |> resolution_task(ctx)
    assert_in_delta DateTime.diff(task.due_at, task.inserted_at, :hour), 24, 1

    timers =
      Map.new(
        timers(task),
        &{&1.args["kind"], DateTime.diff(&1.scheduled_at, task.inserted_at, :hour)}
      )

    assert_in_delta timers["remind"], 24, 1
    assert_in_delta timers["escalate"], 72, 1
    assert map_size(timers) == 2
  end

  for outcome <- [:succeeded, :failed] do
    test "a callback that settles it as #{outcome} first takes the question back", ctx do
      row = unknown!(ctx)
      task = resolution_task(row, ctx)
      assert [_, _] = timers(task)

      assert told!(row, ctx, unquote(outcome)).status == unquote(outcome)
      assert %{status: :cancelled, outcome: nil, decided_by_id: nil} = resolution_task(row, ctx)
      assert timers(task) == []

      # Nobody can answer it any more, and nothing applies it.
      assert {:error, _} =
               act(:resolve, task, ctx.admin, ctx, %{outcome: :retry, comment: "Too late."})

      apply_resolutions()
      assert get(row, ctx).status == unquote(outcome)
      assert contradictions(row, ctx) == []
    end
  end

  test "a person's decision that is not applied yet gives way to a callback, and stays", ctx do
    row = unknown!(ctx)

    assert {:ok, _} =
             act(:resolve, resolution_task(row, ctx), ctx.admin, ctx, %{
               outcome: :failed,
               comment: "The board has no such referral."
             })

    unless get(row, ctx).status == :failed, do: told!(row, ctx, :failed)
    assert %{status: :completed, outcome: "failed"} = resolution_task(row, ctx)
  end

  describe "a callback about a row that is final" do
    setup ctx do
      row = unknown!(ctx)
      told!(row, ctx, :failed, %{error_code: "no_such_referral"})
      %{row: row}
    end

    test "that says the opposite is filed for a person to look into, once", ctx do
      for _ <- 1..2, do: told!(ctx.row, ctx, :succeeded, %{effect_ref: "REF-1"})

      # The row does not change: a callback never rewrites what was recorded, and one sent
      # again is not kept twice.
      assert %{status: :failed, evidence: [%{"outcome" => "succeeded"}]} = get(ctx.row, ctx)

      assert [finding] = contradictions(ctx.row, ctx)
      assert {finding.severity, finding.gap} == {:high, "outcome_contradicted"}
      assert is_nil(finding.resolved_at)
      assert finding.explanation =~ "is recorded as failed"
      assert finding.explanation =~ "evidence (callback) says it succeeded"
      # Neither what was sent nor the outside system's reference is copied into it.
      refute finding.explanation =~ "REF-1"
    end

    test "that says the same is kept as evidence and files nothing", ctx do
      told!(ctx.row, ctx, :failed)
      assert %{status: :failed, evidence: [%{"outcome" => "failed"}]} = get(ctx.row, ctx)
      assert contradictions(ctx.row, ctx) == []
    end
  end

  test "no surface offers the task's own decision, only the recorded settlement" do
    # `settle` is what `Intervention.resolve` runs.
    for surface <- AshEnterprise.Surfaces.all(), surface.ui do
      view = AshA2ui.ResolvedView.resolve(surface.ui, [])
      acts = Enum.flat_map([view | view.tables], &List.wrap(Map.get(&1, :row_actions)))
      refute :settle in acts, inspect(surface.key)
    end
  end

  test "the board offers exactly the three outcomes" do
    %{arguments: arguments} = Ash.Resource.Info.action(HumanTask, :resolve)
    outcome = Enum.find(arguments, &(&1.name == :outcome))
    assert outcome.constraints[:one_of] == [:succeeded, :failed, :retry]
    assert Resolution.outcomes() == ~w(succeeded failed retry)
  end
end

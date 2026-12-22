defmodule AshEnterprise.Durability.EngineLockOrderTest do
  @moduledoc """
  The process engine and the decision tables lock rows inside transactions of their own, and
  write audited ones after them. Other writers of those rows hold the tenant's audit lock
  already: an audited change that cancels a process instance, a publish. Both packages are
  given that lock to take first (`host_lock` in `config/config.exs`,
  `AshEnterprise.Audit.LockOrder`), so one waits for the other and both finish.

  Every interleaving is forced (`AshEnterprise.Durability.in_turn/3`, `before_commit/2`): without the lock the
  second writer holds its row when it starts waiting, the first wants that row, and Postgres
  ends one of the two with `40P01`.
  """

  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Mdm.TestSupport, only: [staged_candidate!: 4]
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]

  alias AshEnterprise.Bpmn
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Decisions
  alias AshEnterprise.Platform.SystemActor

  require Ash.Query

  @bpmn File.read!("priv/bpmn/mdm_steward_review.bpmn")
  @dmn File.read!("priv/dmn/mdm_match_bands.dmn")

  setup do
    admin = tenant!()
    %{admin: admin, org: admin.tenant, opts: [actor: SystemActor.process(), tenant: admin.tenant]}
  end

  describe "a duplicate's review" do
    setup ctx do
      definition = publish!(draft!(Bpmn.Definition, @bpmn, ctx), ctx)
      n = System.unique_integer([:positive])

      {candidate, _staged, _golden} =
        staged_candidate!(ctx.org, ctx.admin.user, "Bea #{n}", "bea-#{n}@engine.synthetic.test")

      instance =
        AshBpmn.start_instance!(
          Bpmn,
          [execution_context: :live, definition: definition, subject: candidate] ++ ctx.opts
        )

      task =
        HumanTask
        |> Ash.Query.filter(instance_id == ^instance.id and status == :open)
        |> Ash.read_one!(tenant: ctx.org, authorize?: false)

      # An audited write of the candidate, and the cancellation of its review after it.
      supersede = fn ->
        candidate
        |> Ash.Changeset.for_update(:update, %{status: :superseded}, ctx.opts)
        |> Ash.update()
      end

      # What the administrator does with the task, as one of its candidates.
      claim = fn -> AshBpmn.claim_task(task, actor: ctx.admin.user, tenant: ctx.org) end

      complete = fn ->
        AshBpmn.complete_task(task, outcome: "reject", actor: ctx.admin.user, tenant: ctx.org)
      end

      %{
        instance: instance,
        task: task,
        supersede: supersede,
        claim: claim,
        complete: complete
      }
    end

    test "superseded while its task is completed: the review is cancelled", ctx do
      {:ok, _claimed} = ctx.claim.()

      {superseded, completed} = in_turn(ctx.org, ctx.supersede, ctx.complete)

      assert {:ok, %{status: :superseded}} = superseded
      assert refusal(completed) =~ "task must be claimed"
      assert {:cancelled, :cancelled} = {status(ctx.instance), status(ctx.task)}
    end

    test "superseded while its task is claimed: the review is cancelled", ctx do
      {superseded, claimed} = in_turn(ctx.org, ctx.supersede, ctx.claim)

      assert {:ok, %{status: :superseded}} = superseded
      assert refusal(claimed) =~ "task must be open to claim"
      assert {:cancelled, :cancelled} = {status(ctx.instance), status(ctx.task)}
    end

    test "completed while it is superseded: the answer stands, and the review ends", ctx do
      {:ok, _claimed} = ctx.claim.()

      {completed, superseded} = in_turn(ctx.org, ctx.complete, ctx.supersede)

      assert {:ok, _task} = completed
      assert {:ok, %{status: :superseded}} = superseded
      assert status(ctx.task) == :completed
      # The process goes on after the answer is committed, or is cancelled before it can.
      assert status(ctx.instance) in [:completed, :cancelled]
    end

    # A worker claims a token under no lock but the token's own row, and the row carries a
    # version: the cancel has to read it as the claim left it.
    test "superseded while a worker claims one of its tokens: the review is cancelled", ctx do
      token =
        Bpmn.Token.create!(
          %{instance_id: ctx.instance.id, node_id: ctx.task.node_id, status: :active},
          ctx.opts
        )

      superseded = before_commit(fn -> Bpmn.Token.claim(token, ctx.opts) end, ctx.supersede)

      assert {:ok, %{status: :superseded}} = superseded
      assert {:cancelled, :dead} = {status(ctx.instance), status(token)}
    end
  end

  for {name, definition, xml} <- [
        {"process", Bpmn.Definition, @bpmn},
        {"decision", Decisions.Definition, @dmn}
      ] do
    test "a #{name}'s draft published while it is discarded: it stays, published", ctx do
      draft = draft!(unquote(definition), unquote(xml), ctx)
      publish = fn -> {:ok, publish!(draft, ctx)} end

      discard = fn ->
        draft |> Ash.Changeset.for_destroy(:discard, %{}, ctx.opts) |> Ash.destroy()
      end

      {published, discarded} = in_turn(ctx.org, publish, discard)

      assert {:ok, %{status: :published}} = published
      assert refusal(discarded) =~ "draft"
      assert status(draft) == :published
    end
  end

  defp draft!(definition, xml, ctx) do
    key = "engine.lock_order.#{System.unique_integer([:positive])}"
    definition.create!(%{key: key, name: "SYNTHETIC lock order", xml: xml}, ctx.opts)
  end

  defp publish!(%definition{} = draft, ctx), do: definition.publish!(draft, ctx.opts)

  # Why it was refused. The engine returns an error it rescued, a deadlock's among them.
  defp refusal({:error, error}) do
    message = Exception.message(error)
    refute message =~ "40P01"
    message
  end

  defp status(%resource{id: id, organization_id: org}),
    do: Ash.get!(resource, id, tenant: org, authorize?: false).status
end

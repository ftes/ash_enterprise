defmodule AshEnterprise.Durability.RuleTrialTest do
  @moduledoc """
  The acts on a rule trial against each other, on connections of their own: each takes the
  tenant's audit lock before it reads what it decides by, so the second sees what the first
  wrote (`AshEnterprise.Audit.LockOrder`).

  Every interleaving is forced (`AshEnterprise.Durability.in_turn/3`).
  """

  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.RuleTrialFixtures

  alias AshCompliance.Domain
  alias AshEnterprise.Compliance
  alias AshEnterprise.Compliance.{RuleTrial, RuleTrialFlip}
  alias AshEnterprise.Test.DailyFixtures

  @officer [
    {RuleTrial, :read, :global},
    {RuleTrial, :write, :global},
    {RuleTrialFlip, :read, :global}
  ]

  setup do
    world!()
  end

  defp put(trial, ctx), do: fn -> Compliance.put_rule_set_into_force(trial, ctx.opts) end
  defp message({:error, error}), do: Exception.message(error)

  test "measured again while it goes into force: the older report is refused", ctx do
    {draft, trial} = measured!(ctx, :same)

    {measured, put} =
      in_turn(
        ctx.org,
        fn -> Compliance.measure_rule_set(draft.id, %{}, ctx.opts) end,
        put(trial, ctx)
      )

    assert {:ok, %{error: nil}} = measured
    assert message(put) =~ "the draft was measured again since"
    assert revision!(draft.id).status == :draft
  end

  test "put into force twice at once: one does", ctx do
    {_draft, trial} = measured!(ctx, :same)
    {first, second} = in_turn(ctx.org, put(trial, ctx), put(trial, ctx))

    assert {:ok, %{policy_bundle_id: bundle_id}} = first
    assert message(second) =~ "the revision is active"
    assert [%{id: ^bundle_id}] = active_bundles(ctx.org)
  end

  test "its author and a colleague put it into force at once: only the colleague does", ctx do
    author = DailyFixtures.member!(ctx, "Author", @officer)

    for {name, author_first?} <- [{"one", true}, {"two", false}] do
      {draft, trial} =
        measured!(ctx, :extra, name: name, revision: "1", author: author.actor)

      acknowledge_all!(trial, ctx)
      by_author = put(trial, %{opts: [actor: author.actor, tenant: ctx.org]})
      by_colleague = put(trial, ctx)

      {refused, done} =
        if author_first? do
          in_turn(ctx.org, by_author, by_colleague)
        else
          {done, refused} = in_turn(ctx.org, by_colleague, by_author)
          {refused, done}
        end

      assert {:ok, %{put_into_force_by_id: id}} = done
      assert id == ctx.user.id

      assert message(refused) =~
               if(author_first?, do: "you wrote these rules", else: "the revision is active")

      assert revision!(draft.id).status == :active
      Domain.retire_rule_set_revision!(draft.id, authorize?: false)
    end
  end

  test "two drafts put into force at once: the second was measured without the first", ctx do
    {_draft, one} = measured!(ctx, :same)
    {other, two} = measured!(ctx, :extra, name: "trial-others", revision: "1")
    acknowledge_all!(two, ctx)
    # Each adds its own control, so the effective rules differ with either draft in force,
    # and neither declares a rule of the other differently.
    {third, three} = measured!(ctx, :another, name: "trial-thirds", revision: "1")
    acknowledge_all!(three, ctx)
    assert one.error == nil

    {first, second} = in_turn(ctx.org, put(two, ctx), put(three, ctx))

    assert {:ok, _} = first
    assert message(second) =~ "no longer the ones this trial measured"
    assert revision!(other.id).status == :active
    assert revision!(third.id).status == :draft
  end

  test "a flip acknowledged twice at once is acknowledged once", ctx do
    {_draft, trial} = measured!(ctx, :identity)
    [flip | _] = flips(trial, ctx)
    acknowledge = fn -> Compliance.acknowledge_flip(flip.id, %{}, ctx.opts) end

    {first, second} = in_turn(ctx.org, acknowledge, acknowledge)
    assert {:ok, %{id: id}} = first
    assert message(second) =~ "already acknowledged"
    assert %{id: ^id} = hd(flips(trial, ctx)).acknowledgement
  end

  test "measured again while a flip is acknowledged: the word is not given on the old report",
       ctx do
    {draft, trial} = measured!(ctx, :identity)
    [flip | _] = flips(trial, ctx)

    {measured, acknowledged} =
      in_turn(
        ctx.org,
        fn -> Compliance.measure_rule_set(draft.id, %{}, ctx.opts) end,
        fn -> Compliance.acknowledge_flip(flip.id, %{}, ctx.opts) end
      )

    assert {:ok, again} = measured
    assert message(acknowledged) =~ "the draft was measured again since"
    refute Enum.any?(flips(again, ctx), & &1.acknowledged)
  end

  test "the last flip acknowledged while the draft goes into force: the act waits and passes",
       ctx do
    {draft, trial} = measured!(ctx, :identity)
    [last | rest] = flips(trial, ctx)
    for flip <- rest, do: Compliance.acknowledge_flip!(flip.id, %{}, ctx.opts)

    {acknowledged, put} =
      in_turn(
        ctx.org,
        fn -> Compliance.acknowledge_flip(last.id, %{}, ctx.opts) end,
        put(trial, ctx)
      )

    assert {:ok, _} = acknowledged
    assert {:ok, _} = put
    assert revision!(draft.id).status == :active
  end

  test "put into force before the last flip is acknowledged: refused, and nothing moved", ctx do
    {draft, trial} = measured!(ctx, :identity)
    [last | rest] = flips(trial, ctx)
    for flip <- rest, do: Compliance.acknowledge_flip!(flip.id, %{}, ctx.opts)
    [former] = active_bundles(ctx.org)

    {put, acknowledged} =
      in_turn(ctx.org, put(trial, ctx), fn ->
        Compliance.acknowledge_flip(last.id, %{}, ctx.opts)
      end)

    assert message(put) =~ "1 flip(s) are not acknowledged"
    assert {:ok, _} = acknowledged
    assert revision!(draft.id).status == :draft
    assert Enum.map(active_bundles(ctx.org), & &1.id) == [former.id]
  end
end

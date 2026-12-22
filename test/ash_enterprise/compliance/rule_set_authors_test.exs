defmodule AshEnterprise.Compliance.RuleSetAuthorsTest do
  @moduledoc """
  A draft rule set goes into force only by a person who did not write it (ADR 0077), through
  the rule trial and through the package's own `activate` alike.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.RuleTrialFixtures

  alias AshCompliance.Domain
  alias AshEnterprise.Compliance

  alias AshEnterprise.Compliance.{
    Authorship,
    RuleTrial,
    RuleTrialAcknowledgement,
    RuleTrialFlip
  }

  alias AshEnterprise.Platform.{AutomationPrincipal, SystemActor}
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Test.DailyFixtures
  alias AshPlatform.Attribution

  @author "you wrote these rules or worked on them"
  @unknown "it is not on record who wrote this draft"
  @nobody "only a person with an active account can put rules into force"

  setup do
    ctx = world!()

    Map.merge(ctx, %{
      ann: officer!(ctx, "Officer one"),
      ben: officer!(ctx, "Officer two"),
      cat: officer!(ctx, "Officer three")
    })
  end

  # Somebody who may measure, acknowledge and put into force, with no administrator's role.
  defp officer!(ctx, role) do
    grants =
      for(right <- [:read, :create, :write], do: {RuleTrial, right, :global}) ++
        [
          {RuleTrialFlip, :read, :global},
          {RuleTrialAcknowledgement, :read, :global},
          {RuleTrialAcknowledgement, :create, :global}
        ]

    DailyFixtures.member!(ctx, role, grants)
  end

  # Measured by the administrator, who wrote nothing, and with no flip to acknowledge.
  defp trial!(ctx, author, opts \\ []), do: measured!(ctx, :same, [author: author] ++ opts)

  defp put(trial, actor, ctx),
    do: Compliance.put_rule_set_into_force(trial, actor: actor, tenant: ctx.org)

  defp refusal(trial, actor, ctx),
    do: Ash.load!(trial, :refusal, actor: actor, tenant: ctx.org, authorize?: false).refusal

  defp activate(draft, actor, opts \\ []) do
    draft
    |> Domain.validate_rule_set_revision!(authorize?: false)
    |> Domain.approve_rule_set_revision!(authorize?: false)
    |> Domain.activate_rule_set_revision([actor: actor] ++ opts)
  end

  defp error({:error, error}), do: Exception.message(error)

  # What the act answers, what a page is told beforehand, and that nothing moved.
  defp refused(trial, actor, ctx, text) do
    former = Enum.map(active_bundles(ctx.org), & &1.id)

    assert refusal(trial, actor, ctx) =~ text
    assert error(put(trial, actor, ctx)) =~ text
    assert revision!(trial.rule_set_revision_id).status == :draft
    assert Enum.map(active_bundles(ctx.org), & &1.id) == former
  end

  test "this application names who writes and who puts into force" do
    assert AshCompliance.Authorship.configured() == Authorship
  end

  describe "refused" do
    test "its author", ctx do
      {draft, trial} = trial!(ctx, ctx.ann.actor)
      assert draft.author_ids == [ctx.ann.user.id]
      refused(trial, ctx.ann.actor, ctx, @author)
    end

    test "its author who administers the organization too", ctx do
      {_draft, trial} = trial!(ctx, ctx.actor)
      refused(trial, ctx.actor, ctx, @author)
    end

    test "its author before the flips, which are then somebody else's to judge", ctx do
      {_draft, trial} = measured!(ctx, :contact, author: ctx.ann.actor)
      assert refusal(trial, ctx.ann.actor, ctx) =~ @author
      assert refusal(trial, ctx.ben.actor, ctx) =~ "3 flip(s) are not acknowledged"
    end

    test "both, when one changed the other's draft", ctx do
      first = draft!("2", ctx.org, rules(:both), author: ctx.ann.actor)

      {second, trial} =
        trial!(ctx, ctx.ben.actor, revision: "3", based_on_id: first.id)

      assert second.author_ids == [ctx.ben.user.id, ctx.ann.user.id]
      for author <- [ctx.ann, ctx.ben], do: refused(trial, author.actor, ctx, @author)
      assert {:ok, _done} = put(trial, ctx.cat.actor, ctx)
    end

    test "the one who wrote it, when a colleague drafts the same rules for them", ctx do
      draft!("2", ctx.org, rules(:same), author: ctx.ann.actor)
      {_second, trial} = trial!(ctx, ctx.ben.actor, revision: "3", name: "another-name")

      for author <- [ctx.ann, ctx.ben], do: refused(trial, author.actor, ctx, @author)
    end

    test "everybody, when nobody is on record", ctx do
      {draft, trial} = trial!(ctx, nil)
      assert draft.author_ids == nil

      for person <- [ctx, ctx.ann], do: refused(trial, person.actor, ctx, @unknown)
    end

    test "until it is copied, and then whoever copied it", ctx do
      {unknown, _trial} = trial!(ctx, nil)

      {_copy, trial} =
        trial!(ctx, ctx.ann.actor, revision: "3", based_on_id: unknown.id)

      refused(trial, ctx.ann.actor, ctx, @author)
      assert {:ok, _done} = put(trial, ctx.ben.actor, ctx)
    end

    test "no actor, and the system, which is not a person", ctx do
      {_draft, trial} = trial!(ctx, ctx.ann.actor)
      former = active_bundles(ctx.org)

      for actor <- [nil, SystemActor.seed(), SystemActor.ai()], authorize? <- [true, false] do
        assert {:error, _refused} =
                 Compliance.put_rule_set_into_force(trial,
                   actor: actor,
                   tenant: ctx.org,
                   authorize?: authorize?
                 )
      end

      assert revision!(trial.rule_set_revision_id).status == :draft
      assert active_bundles(ctx.org) == former
    end

    test "another organization's person, who is told nothing of the authors", ctx do
      {draft, trial} = trial!(ctx, ctx.ann.actor)
      other = DailyFixtures.tenant!()

      for tenant <- [other.tenant, ctx.org] do
        result = Compliance.put_rule_set_into_force(trial, actor: other.actor, tenant: tenant)
        refute error(result) =~ "wrote"
      end

      refute error(activate(draft, other.actor)) =~ "wrote"
      assert revision!(draft.id).status == :approved
    end

    test "a person whose account was disabled since their session began", ctx do
      {draft, trial} = trial!(ctx, ctx.ann.actor)
      held = ctx.ben.actor
      assert refusal(trial, held, ctx) == nil

      DailyFixtures.deactivate!(ctx.ben)

      refused(trial, held, ctx, @nobody)
      assert error(activate(draft, held)) =~ "active account"
    end

    test "its author whose account was disabled and who comes back", ctx do
      {_draft, trial} = trial!(ctx, ctx.ann.actor)
      gone = DailyFixtures.deactivate!(ctx.ann)
      refused(trial, gone.actor, ctx, @nobody)

      gone.user |> Ash.Changeset.for_update(:activate, %{}, authorize?: false) |> Ash.update!()
      refused(trial, ctx.ann.actor, ctx, @author)
    end

    test "its author acting as a colleague, and a colleague acting as its author", ctx do
      {_draft, trial} = trial!(ctx, ctx.ann.actor)

      for actor <- [
            Attribution.acting_as(ctx.ben.actor, ctx.ann.user),
            Attribution.acting_as(ctx.ann.actor, ctx.ben.user)
          ],
          do: refused(trial, actor, ctx, @author)
    end

    test "both, when one drafted it acting as the other", ctx do
      {draft, trial} = trial!(ctx, Attribution.acting_as(ctx.ben.actor, ctx.ann.user))
      assert draft.author_ids == [ctx.ben.user.id, ctx.ann.user.id]
      for author <- [ctx.ann, ctx.ben], do: refused(trial, author.actor, ctx, @author)
    end

    test "an agent, whoever it works for; and what it drafts is that person's", ctx do
      principal = AutomationPrincipal.recipe_runner()
      context = ActorContext.for_actor(ctx.ann.actor)
      agent = AutomationPrincipal.acting(principal, ctx.ann.user.id, "recipe", context)

      {draft, trial} = trial!(ctx, agent)
      assert draft.author_ids == [ctx.ann.user.id]
      refused(trial, ctx.ann.actor, ctx, @author)

      {other, _trial} = trial!(ctx, ctx.ben.actor, revision: "3", name: "others")
      assert error(activate(other, agent)) =~ "only a person"

      started = AutomationPrincipal.start(ctx.ann.actor, :recipe_runner, "recipe")
      assert {:automation, [_ann]} = Authorship.who(started)
    end
  end

  describe "the package's own activation, which asks for no trial" do
    test "refuses the author, whatever the call says of authorization", ctx do
      for {opts, n} <- Enum.with_index([[], [authorize?: true], [authorize?: false]]) do
        draft =
          draft!("2", ctx.org, rules(:both), name: "direct-#{n}", author: ctx.ann.actor)

        assert error(activate(draft, ctx.ann.actor, opts)) =~ "you wrote these rules"
        assert revision!(draft.id).status == :approved
      end
    end

    test "refuses a call that names nobody, or only the label for a model's work", ctx do
      for {actor, n} <- Enum.with_index([nil, SystemActor.ai()]) do
        draft =
          draft!("2", ctx.org, rules(:both), name: "nobody-#{n}", author: ctx.ann.actor)

        assert error(activate(draft, actor, authorize?: false)) =~ "only a person"
        assert revision!(draft.id).status == :approved
      end
    end

    test "takes a colleague and the system, named as such", ctx do
      one = draft!("2", ctx.org, rules(:both), author: ctx.ann.actor)
      assert {:ok, %{status: :active}} = activate(one, ctx.ben.actor)

      two = draft!("3", ctx.org, rules(:contact), author: ctx.ann.actor)

      assert {:ok, %{status: :active}} =
               activate(two, SystemActor.seed(), authorize?: false)
    end
  end

  describe "allowed" do
    test "a colleague, once", ctx do
      {draft, trial} = trial!(ctx, ctx.ann.actor)
      assert refusal(trial, ctx.ben.actor, ctx) == nil
      assert {:ok, done} = put(trial, ctx.ben.actor, ctx)
      assert done.put_into_force_by_id == ctx.ben.user.id
      assert revision!(draft.id).author_ids == [ctx.ann.user.id]
    end

    test "anybody, for a draft the seed wrote" do
      org = DailyFixtures.tenant!()
      ctx = %{org: org.tenant, opts: [actor: org.actor, tenant: org.tenant]}
      {:ok, _bundle} = Compliance.Seeds.seed(ctx.org)
      drafts = Domain.rule_set_revisions_for_organization!(ctx.org, authorize?: false)

      assert [_, _, _, _] = drafts
      for draft <- drafts, do: assert(draft.author_ids == [])

      draft = Enum.find(drafts, &(&1.status == :draft))
      trial = Compliance.measure_rule_set!(draft.id, %{}, ctx.opts)
      assert refusal(trial, org.actor, ctx) == nil
      assert {:ok, _done} = put(trial, org.actor, ctx)
    end

    test "the author of a version that has been in force, for what others made of it", ctx do
      {first, trial} = trial!(ctx, ctx.ann.actor)
      assert {:ok, _done} = put(trial, ctx.ben.actor, ctx)

      {_next, trial} =
        trial!(ctx, ctx.ben.actor, revision: "3", based_on_id: first.id)

      refused(trial, ctx.ben.actor, ctx, @author)
      assert {:ok, _done} = put(trial, ctx.ann.actor, ctx)
    end
  end

  test "each refusal is in French for a French reader, and names nobody", ctx do
    {_draft, mine} = trial!(ctx, ctx.ann.actor)
    {_draft, unknown} = trial!(ctx, nil, revision: "3", name: "unknown")
    backend = AshEnterpriseWeb.Gettext

    Gettext.with_locale(backend, "fr", fn ->
      assert refusal(mine, ctx.ann.actor, ctx) =~ "vous"
      assert error(put(mine, ctx.ann.actor, ctx)) =~ "vous"
      assert refusal(unknown, ctx.ann.actor, ctx) =~ "brouillon"
    end)

    for text <- [refusal(mine, ctx.ann.actor, ctx), error(put(mine, ctx.ann.actor, ctx))] do
      refute text =~ ctx.ann.user.id
      refute text =~ ctx.ann.email
    end
  end
end

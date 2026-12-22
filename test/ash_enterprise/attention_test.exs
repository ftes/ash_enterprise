defmodule AshEnterprise.AttentionTest do
  @moduledoc """
  What needs someone (ADR 0092): what the read says when it cannot know, what it does not
  say to whom, the order, and the bound. The happy path comes last.

  Broken sources are really broken: the table is gone for the length of the test.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.AttentionFixtures
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]
  import ExUnit.CaptureLog

  alias AshCompliance.Resources.Finding
  alias AshEnterprise.Attention
  alias AshEnterprise.Attention.{Item, Reading, Scale}
  alias AshEnterprise.Execution.{Approval, HumanInput, InfoRequest, Resolution}
  alias AshEnterprise.Security.ActorContext

  @modes [:unacked, :all, :shelved, :blocked, :rectified]

  setup do
    admin = tenant!()

    %{
      admin: admin,
      member: member!(admin, "Nurse #{System.unique_integer([:positive])}", []),
      reviewer:
        member!(admin, "Compliance #{System.unique_integer([:positive])}", [
          {Finding, :read, :global}
        ])
    }
  end

  defp as(who), do: [actor: who.actor, tenant: who.tenant]
  defp items(who, mode \\ :all), do: Attention.items(mode, as(who)) |> elem(1)
  defp summary(who), do: Attention.summary!(as(who))
  defp worst(who), do: Attention.worst_open_severity!(as(who))
  defp ids(items), do: Enum.map(items, & &1.id)

  # A source that fails says so in the log, for the operator.
  defp quietly(fun) do
    {result, log} = with_log(fun)
    assert log =~ "could not be read"
    result
  end

  describe "a source that cannot be read" do
    for {table, source} <- [
          {"bpmn_human_tasks", :task},
          {"exec_agent_runs", :run},
          {"ash_compliance_findings", :finding}
        ] do
      test "#{source}: is unknown, not nothing", %{admin: admin} do
        break!(unquote(table))

        quietly(fn ->
          for mode <- [:unacked, :all, :blocked] do
            assert [%Item{} = item] = items(admin, mode)
            assert item.id == "unread:#{unquote(source)}"
            assert {item.severity, item.state, item.unread?} == {:critical, :blocked, true}
            assert item.title =~ "could not be read"
            assert item.title =~ "not known"
          end

          assert worst(admin) == :critical
          assert %{worst: :critical, count: 0, unread?: true} = summary(admin)
        end)
      end
    end

    test "does not take the others with it", %{admin: admin} do
      task = task!(admin, "review")
      break!("ash_compliance_findings")

      quietly(fn ->
        assert ids(items(admin)) == ["unread:finding", "task:#{task.id}"]
        assert %{worst: :critical, count: 1, unread?: true} = summary(admin)
      end)
    end

    test "is said in the modes it has a part in, and only those", %{admin: admin} do
      break!("ash_compliance_findings")
      quietly(fn -> assert ids(items(admin, :rectified)) == ["unread:finding"] end)

      break!("bpmn_human_tasks")
      quietly(fn -> assert ids(items(admin, :rectified)) == ["unread:finding"] end)
    end

    test "someone with no tenant, or no account any more, is refused, not answered", ctx do
      stateless = ActorContext.attach(ctx.admin.user, %ActorContext{})
      gone = %{ctx.member.actor | lifecycle_status: :inactive}

      for actor <- [stateless, gone], tenant <- [nil, ctx.member.tenant], mode <- @modes do
        assert {:error, %Ash.Error.Forbidden{}} =
                 Attention.items(mode, actor: actor, tenant: tenant)

        assert {:error, %Ash.Error.Forbidden{}} = Attention.summary(actor: actor, tenant: tenant)
      end
    end

    test "a read with no tenant is unknown throughout", %{admin: admin} do
      assert {:ok, items} = Attention.items(:all, actor: admin.actor, authorize?: false)
      assert ids(items) == ["unread:finding", "unread:run", "unread:task"]
      assert Enum.all?(items, & &1.unread?)
    end

    test "no actor is refused, not answered" do
      for mode <- @modes do
        assert {:error, %Ash.Error.Forbidden{}} =
                 Attention.items(mode, tenant: Ash.UUID.generate())
      end

      assert {:error, %Ash.Error.Forbidden{}} = Attention.summary(tenant: Ash.UUID.generate())
    end
  end

  describe "a state that means not known" do
    test "is blocked, in any source's words, and so is a word nobody has read yet" do
      for word <- [
            :insufficient,
            :review,
            :unreachable,
            :not_replayed,
            :unknown,
            :error,
            nil,
            :new
          ] do
        assert Scale.blocked?(word), inspect(word)
        assert Scale.blocked?(word, [:budget]), inspect(word)
      end

      refute Scale.blocked?(:budget, [:budget])
      # Knowing the word does not make it known.
      assert Scale.blocked?(:insufficient, [:insufficient])
    end

    test "a run waiting for a review, or on nothing it can name, is blocked", %{admin: admin} do
      review = waiting_run!(admin, :review)
      nameless = waiting_run!(admin, nil)
      budget = waiting_run!(admin, :budget)

      states = Map.new(items(admin), &{&1.id, {&1.state, &1.severity}})
      assert states["run:#{review.id}"] == {:blocked, :warning}
      assert states["run:#{nameless.id}"] == {:blocked, :critical}
      assert states["run:#{budget.id}"] == {:open, :warning}

      assert ids(items(admin, :blocked)) == ["run:#{nameless.id}", "run:#{review.id}"]
    end

    test "a finding whose status or severity is not known is blocked, and critical", %{
      admin: admin
    } do
      unknown = finding!(admin.tenant, :unknown, :low)
      failed = finding!(admin.tenant, :error, nil)
      unrated = finding!(admin.tenant, :noncompliant, nil)

      states = Map.new(items(admin), &{&1.id, {&1.state, &1.severity}})
      assert states["finding:#{unknown.id}"] == {:blocked, :caution}
      assert states["finding:#{failed.id}"] == {:blocked, :critical}
      assert states["finding:#{unrated.id}"] == {:open, :critical}
    end

    test "an outcome nobody could tell stays blocked and unacknowledged when claimed", %{
      admin: admin
    } do
      task =
        task!(admin, Resolution.key(),
          status: :claimed,
          assignee_type: :user,
          assignee_id: admin.user.id
        )

      for mode <- [:unacked, :all, :blocked] do
        assert [%{severity: :critical, state: :blocked, source: :resolution} = item] =
                 items(admin, mode)

        assert item.id == "resolution:#{task.id}"
      end
    end

    test "a severity is never less than it might be" do
      assert Scale.severity(nil) == :critical
      assert Scale.severity(:garbled) == :critical
      assert Scale.severity(-1) == :critical
    end
  end

  describe "who is told what" do
    test "the compliance findings are silent to someone their door refuses", ctx do
      before = {items(ctx.member), summary(ctx.member)}
      finding!(ctx.admin.tenant, :noncompliant, :critical)
      finding!(ctx.admin.tenant, :unknown, nil)
      finding!(ctx.admin.tenant, :compliant, :critical, resolved_at: DateTime.utc_now())

      assert same?(before, {items(ctx.member), summary(ctx.member)})
      for mode <- @modes, do: assert(items(ctx.member, mode) == [])
      assert worst(ctx.member) == nil

      # The grant alone opens the door.
      assert length(items(ctx.reviewer)) == 3
      assert worst(ctx.reviewer) == :critical
    end

    test "and so is their failing", ctx do
      before = {items(ctx.member), summary(ctx.member)}
      break!("ash_compliance_findings")

      assert capture_log(fn ->
               assert same?(before, {items(ctx.member), summary(ctx.member)})
             end) == ""

      quietly(fn -> assert ids(items(ctx.reviewer)) == ["unread:finding"] end)
    end

    test "nobody is told of another tenant's", %{admin: admin} do
      other = tenant!()
      finding!(other.tenant, :noncompliant, :critical)
      task!(other, Approval.key())
      waiting_run!(other, :budget)

      assert items(admin) == []
      assert summary(admin).count == 0
      assert length(items(other)) == 3
    end

    test "nor is a person told of another's tasks and runs", ctx do
      task!(ctx.admin, Approval.key())
      waiting_run!(ctx.admin, :budget)

      assert items(ctx.member) == []
      assert worst(ctx.member) == nil
    end

    test "the actor is asked for even when the caller skips authorization", ctx do
      finding!(ctx.admin.tenant, :noncompliant, :critical)
      task!(ctx.admin, Approval.key())

      assert {:ok, []} = Attention.items(:all, [authorize?: false] ++ as(ctx.member))

      assert {:ok, %{worst: nil, count: 0}} =
               Attention.summary([authorize?: false] ++ as(ctx.member))
    end
  end

  # The same but for when it was read.
  defp same?({items, summary}, {items, other}),
    do: Map.delete(summary, :read_at) == Map.delete(other, :read_at)

  defp same?(_before, _now), do: false

  describe "the order" do
    test "is severity, active before resolved, unacknowledged first, newest, then id" do
      at = ~U[2026-03-04 05:06:07.000000Z]

      item = fn id, severity, state, at ->
        %Item{id: id, severity: severity, state: state, at: at}
      end

      ordered = [
        item.("a", :critical, :blocked, DateTime.add(at, 60)),
        item.("b", :critical, :open, at),
        item.("c", :critical, :acknowledged, DateTime.add(at, 3600)),
        item.("d", :critical, :resolved, DateTime.add(at, 7200)),
        item.("e", :warning, :open, at),
        item.("f", :warning, :open, at),
        item.("g", :caution, :open, DateTime.add(at, 9000))
      ]

      for _ <- 1..20, do: assert(Scale.sort(Enum.shuffle(ordered)) == ordered)
    end

    test "is the same on every read", %{admin: admin} do
      at = ~U[2026-03-04 05:06:07.000000Z]
      for _ <- 1..5, do: task!(admin, "review", inserted_at: at)
      for _ <- 1..5, do: finding!(admin.tenant, :noncompliant, :high, last_seen_at: at)
      for _ <- 1..5, do: waiting_run!(admin, :budget, modified_on: at)

      first = ids(items(admin))
      assert length(first) == 15
      for _ <- 1..5, do: assert(ids(items(admin)) == first)
    end
  end

  describe "the bound" do
    test "keeps the worst, however old, and says there is more", %{admin: admin} do
      now = DateTime.utc_now()

      for n <- 1..(Reading.bound() + 5),
          do: task!(admin, "review", inserted_at: DateTime.add(now, -n))

      worst = task!(admin, Resolution.key(), inserted_at: DateTime.add(now, -400, :day))

      items = items(admin)
      assert hd(items).id == "resolution:#{worst.id}"
      assert length(items) == Reading.bound() + 1
      assert [%{title: title, severity: :caution, state: :open}] = Enum.filter(items, & &1.more?)
      assert title =~ "More tasks wait on you than the 100 listed"

      assert %{worst: :critical, count: 100, more?: true} = summary(admin)
    end

    test "a full source that had no more says nothing of more", %{admin: admin} do
      for _ <- 1..Reading.bound(), do: task!(admin, "review")

      assert %{count: 100, more?: false} = summary(admin)
      refute Enum.any?(items(admin), & &1.more?)
    end
  end

  describe "what needs someone" do
    test "each kind of task, with its severity, its state and where it is decided", %{
      admin: admin
    } do
      late = DateTime.add(DateTime.utc_now(), -1, :hour)

      expected =
        for {key, attrs, source, severity} <- [
              {Approval.key(), [], :approval, :warning},
              {Approval.key(), [due_at: late], :approval, :critical},
              {InfoRequest.key(), [], :info_request, :caution},
              {HumanInput.key(), [], :question, :caution},
              {HumanInput.key(), [due_at: late], :question, :warning},
              {"review", [], :task, :caution}
            ],
            into: %{} do
          task = task!(admin, key, attrs)
          {"#{source}:#{task.id}", {source, severity, :open, task.name}}
        end

      items = items(admin)

      assert Map.new(items, &{&1.id, {&1.source, &1.severity, &1.state, title(&1)}}) == expected
      assert Enum.all?(items, &String.starts_with?(&1.href, "/app/"))
      assert worst(admin) == :critical
    end

    test "a claimed task is acknowledged, and leaves what nobody has taken", %{admin: admin} do
      task =
        task!(admin, "review",
          status: :claimed,
          assignee_type: :user,
          assignee_id: admin.user.id
        )

      assert [%{state: :acknowledged}] = items(admin)
      assert items(admin, :unacked) == []
      assert items(admin, :blocked) == []
      # Taken is not done: it still counts.
      assert %{worst: :caution, count: 1} = summary(admin)
      assert task.id
    end

    test "a run that goes on by itself, a run made to measure and a finished run do not", %{
      admin: admin
    } do
      waiting_run!(admin, :tools)
      waiting_run!(admin, :budget, mode: :eval)
      waiting_run!(admin, nil, status: :completed)

      assert items(admin) == []
    end

    test "a run a person paused is set aside, unless what it waits on is not known", %{
      admin: admin
    } do
      paused = %{paused_at: DateTime.utc_now()}
      budget = waiting_run!(admin, :budget, paused)
      queued = waiting_run!(admin, nil, Map.put(paused, :status, :queued))
      tools = waiting_run!(admin, :tools, paused)
      review = waiting_run!(admin, :review, paused)
      waiting_run!(admin, nil, Map.put(paused, :status, :cancelled))

      aside = Enum.sort(for run <- [budget, queued, tools], do: "run:#{run.id}")
      assert admin |> items(:shelved) |> ids() |> Enum.sort() == aside
      assert Enum.all?(items(admin, :shelved), &(&1.state == :shelved))

      # Pausing it did not say whether it met its criteria.
      assert ids(items(admin, :unacked)) == ["run:#{review.id}"]
      assert ids(items(admin, :blocked)) == ["run:#{review.id}"]
      assert %{count: 1, worst: :warning} = summary(admin)

      assert [first | rest] = ids(items(admin, :all))
      assert first == "run:#{review.id}"
      assert Enum.sort(rest) == aside
    end

    test "a finding resolved this week is rectified, and no longer counts", %{admin: admin} do
      now = DateTime.utc_now()

      lately =
        finding!(admin.tenant, :compliant, :critical, resolved_at: DateTime.add(now, -2, :day))

      finding!(admin.tenant, :compliant, :critical, resolved_at: DateTime.add(now, -8, :day))
      finding!(admin.tenant, :compliant, :critical)

      assert [%{state: :resolved} = item] = items(admin, :rectified)
      assert item.id == "finding:#{lately.id}"
      assert ids(items(admin, :all)) == [item.id]
      assert items(admin, :unacked) == []
      assert worst(admin) == nil
      assert summary(admin).count == 0
    end

    test "nothing is nothing when all of it was read", %{admin: admin} do
      for mode <- @modes, do: assert(items(admin, mode) == [])
      assert %{worst: nil, count: 0, more?: false, unread?: false} = summary(admin)
    end

    test "a filter, a sort and a limit on the list are kept", %{admin: admin} do
      task!(admin, "review")
      approval = task!(admin, Approval.key())

      assert {:ok, [%{source: :approval} = item]} =
               Attention.items(:all, [query: [filter: [severity: :warning]]] ++ as(admin))

      assert item.id == "approval:#{approval.id}"
      assert {:ok, [_one]} = Attention.items(:all, [query: [limit: 1]] ++ as(admin))
    end
  end

  # A task's own name, before what it is about.
  defp title(item), do: item.title |> String.split(" · ") |> hd()
end

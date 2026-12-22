# The surfaces are here and not in test/support, whose surfaces would have their labels put
# into the application's translation catalog.
defmodule AshEnterprise.Test.Worlds.ReachingRunsUI do
  @moduledoc false
  # Runs are of a world. The model version a run was asked with is not.
  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Planning.Run
    surface_id "reaching_runs"

    component :table do
      fields [:solve_status, :model_key]
      read_action :read
    end

    field :model_key do
      source [:model_version, :key]
    end
  end
end

defmodule AshEnterprise.Test.Worlds.CountedRunsUI do
  @moduledoc false
  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Planning.Run
    surface_id "counted_runs"

    query :default do
      path_filters model: [:model_version, :key]
      facet_counts [:model]
    end

    component :table do
      fields [:solve_status]
      read_action :read
      query :default
    end
  end
end

defmodule AshEnterprise.Test.Worlds.MixedUI do
  @moduledoc false
  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Planning.Candidate
    surface_id "mixed"

    component :table, :candidates do
      fields [:index]
      read_action :read
    end

    component :table, :tasks do
      resource AshEnterprise.Canonical.Task
      fields [:title]
      read_action :read
    end
  end
end

defmodule AshEnterprise.Test.Worlds.ApplyUI do
  @moduledoc false
  # Offers Apply on every row, as `PlanningUI` does not.
  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Planning.Candidate
    surface_id "apply_anything"

    component :table do
      fields [:index]
      read_action :read
      row_actions [:apply]
    end

    action :apply do
      label "Apply"
    end
  end
end

defmodule AshEnterprise.WorldsTest do
  @moduledoc """
  What a page shows and does in a world that is not live (`AshEnterprise.Worlds`, ADR 0080),
  read and acted on through its surface: the rows of one scenario and nothing else, one
  refusal for every world a person may not open, and acts that leave the live records alone.
  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Planning.TestKit
  import AshEnterprise.Test.DailyFixtures, only: [member!: 3]
  import ExUnit.CaptureLog

  require Ash.Query

  alias AshA2ui.{Info, World}
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Bpmn.Instance
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Planning
  alias AshEnterprise.Planning.{Candidate, CheckPipeline, CheckResult, Run, RunWorker}
  alias AshEnterprise.Test.Worlds.{ApplyUI, CountedRunsUI, MixedUI, ReachingRunsUI}
  alias AshEnterprise.Worlds
  alias AshEnterpriseWeb.A2ui.{Host, PlanningUI}

  @unread "This world could not be read. No records are shown."

  setup do
    publish_requirements!()
    w = world!()
    task!(w, "write", 60)
    task!(w, "review", 30)
    {run, _payload} = solved!(w)
    :ok = CheckPipeline.process(run)
    [live] = Planning.list_planning_candidates!(w.aopts)

    scenario = scenario!(w, "winter")
    other = scenario!(w, "summer")
    %{w: w, live: live, scenario: scenario, other: other}
  end

  # The whole data model of `ui` as `person` reads it at `ref`, and what was logged.
  defp read(ui, person_opts, ref, opts \\ []) do
    {data, _log} =
      with_log(fn ->
        %{"updateDataModel" => %{"value" => value}} =
          Info.build_data_model(
            ui,
            Keyword.take(person_opts, [:actor, :tenant]) ++ [world: World.open(ref)] ++ opts
          )

        value
      end)

    data
  end

  defp ids(data, table), do: data |> get_in(["records", table]) |> List.wrap() |> ids()
  defp ids(rows), do: rows |> Enum.map(& &1["id"]) |> Enum.sort()

  # No record of any table, context or count anywhere in what was sent.
  defp shows_no_records?(data), do: not (Jason.encode!(data) =~ ~r/"id":/)

  defp act(ui, person_opts, ref, action, record \\ nil) do
    {name, context} =
      if record,
        do: {"invoke", %{"action" => action, "recordId" => record.id}},
        else: {action, %{"from" => "plan:summer"}}

    {answer, _log} =
      with_log(fn ->
        Host.act(
          ui,
          AshEnterprise.A2uiMessage.ash_action(ui, name, context),
          Keyword.take(person_opts, [:actor, :tenant]) ++ [world: World.open(ref)]
        )
      end)

    answer
  end

  defp events_since(sequence) do
    EventLog
    |> Ash.Query.filter(sequence > ^sequence)
    |> Ash.read!(authorize?: false)
  end

  defp last_event,
    do: EventLog |> Ash.max!(:sequence, authorize?: false) |> Kernel.||(0)

  describe "what is read" do
    test "the live page shows every plan; a scenario's page shows that scenario's only", ctx do
      live = read(PlanningUI, ctx.w.aopts, nil)
      all = Enum.sort([ctx.live.id, ctx.scenario.id, ctx.other.id])
      assert ids(live, "candidates") == all

      winter = read(PlanningUI, ctx.w.aopts, "plan:winter")
      assert ids(winter, "candidates") == [ctx.scenario.id]
      assert ids(winter, "runs") == [ctx.scenario.run_id]
      assert winter["world"]["text"] =~ "the scenario winter, not at the live records"
    end

    test "every resource of the application that has no rows of a world is refused", ctx do
      world = World.open("plan:winter")
      of_worlds = Enum.map(Worlds.resources(), &elem(&1, 0))
      assert of_worlds == [Run, Candidate, CheckResult]

      others =
        :ash_enterprise
        |> Ash.Info.domains()
        |> Enum.flat_map(&Ash.Domain.Info.resources/1)
        |> Enum.reject(&(&1 in of_worlds))

      assert length(others) > 100

      for resource <- others do
        assert_raise Worlds.WorldMismatch, fn ->
          Worlds.prepare_query(Ash.Query.new(resource), world.value)
        end
      end

      for resource <- of_worlds do
        rows =
          resource
          |> Ash.Query.new()
          |> Worlds.prepare_query(world.value)
          |> Ash.read!(ctx.w.aopts)

        assert [_row] = rows
      end
    end

    test "a page with a table of live records shows neither, and says so", ctx do
      assert [_, _] = read(MixedUI, ctx.w.aopts, nil)["records"]["tasks"]

      data = read(MixedUI, ctx.w.aopts, "plan:winter")
      assert data["world"]["text"] == @unread
      assert shows_no_records?(data)
    end

    test "nor does a relationship, a filter or a count reach a live record", ctx do
      key = ctx.w.mv.key
      assert Jason.encode!(read(ReachingRunsUI, ctx.w.aopts, nil)) =~ key

      counted = read(CountedRunsUI, ctx.w.aopts, nil, catalog: :admin_v1)
      assert counted["query"]["facets"]["model"] == %{key => 3}

      for ui <- [ReachingRunsUI, CountedRunsUI] do
        data = read(ui, ctx.w.aopts, "plan:winter", catalog: :admin_v1)
        assert data["world"]["text"] == @unread, inspect(ui)
        assert shows_no_records?(data)
        refute Jason.encode!(data) =~ key
      end
    end

    # A calculation or an aggregate a resource declares is not narrowed by a query's
    # filter. These are all there are; read the next one before it is added here.
    test "no calculation of a resource with rows of a world reads a live record", ctx do
      sealed = [:problem_payload, :result_payload, :assignments, :violation_details]
      preview = [:preview_status, :preview_schedules, :preview_unschedules]
      # Of the run's own columns and nothing else (`Run.standing`).
      own = [:standing]

      for {resource, _path} <- Worlds.resources() do
        declared = resource |> Ash.Resource.Info.calculations() |> Enum.map(& &1.name)
        assert declared -- (sealed ++ preview ++ own) == [], inspect(resource)
        assert Ash.Resource.Info.aggregates(resource) == []

        relationships = Ash.Resource.Info.relationships(resource)
        refute Enum.any?(relationships, &(&1.type == :many_to_many))
      end

      assert %{preview_status: :ready, preview_schedules: 2} =
               Ash.load!(ctx.live, preview, ctx.w.aopts)

      assert %{preview_status: :scenario, preview_schedules: nil, preview_unschedules: nil} =
               Ash.load!(ctx.scenario, preview, ctx.w.aopts)
    end
  end

  test "a scenario is called by its name, and one the server named by the start of it" do
    assert Worlds.label({:plan, "winter"}) == "the scenario winter"
    assert Worlds.label({:plan, "sixteen-letters!"}) == "the scenario sixteen-letters!"

    assert Worlds.label({:plan, "27113dea-5813-46fb-ad4f-4d16973e7fe9"}) ==
             "the scenario 27113dea"
  end

  describe "an address that opens nothing" do
    test "a malformed or unavailable ref shows no records and says why", ctx do
      unnamed = "The address does not name a scenario."

      for {ref, reason} <- [
            {"", unnamed},
            {"live", unnamed},
            {"winter", unnamed},
            {"plan", unnamed},
            {"plan:", unnamed},
            {"plan: winter", unnamed},
            {"plan:win\nter", unnamed},
            {<<"plan:win", 0x202E::utf8, "ter">>, unnamed},
            {"plan:" <> String.duplicate("a", 256), unnamed},
            {"PLAN:winter", unnamed},
            {"sim:winter", "Simulation runs are not available here."},
            {"sim:", "Simulation runs are not available here."},
            {"mission:" <> Ash.UUID.generate(),
             "A workspace is not something a page can be read in."}
          ] do
        data = read(PlanningUI, ctx.w.aopts, ref)

        assert data["world"]["text"] ==
                 "This world could not be opened. No records are shown. " <> reason,
               inspect(ref)

        assert shows_no_records?(data), inspect(ref)
      end

      for ref <- [["plan:winter"], %{"a" => "plan:winter"}, <<"plan:", 255>>] do
        data = read(PlanningUI, ctx.w.aopts, ref)
        assert data["world"]["refused"], inspect(ref)
        assert shows_no_records?(data), inspect(ref)
      end
    end

    test "unknown, another organization's and not yours to read are one answer", ctx do
      neighbour = world!()
      task!(neighbour, "theirs", 30)
      scenario!(neighbour, "their-winter")
      colleague = member!(ctx.w.admin, "Plans nothing", [])

      # It is there, for the person whose it is.
      assert [_] =
               PlanningUI
               |> read(neighbour.aopts, "plan:their-winter")
               |> ids("candidates")

      answer = fn opts, name ->
        PlanningUI
        |> read(opts, "plan:" <> name)
        |> Jason.encode!()
        |> String.replace(name, "X")
      end

      unknown = answer.(ctx.w.aopts, "never-was")
      assert unknown =~ @unread
      assert shows_no_records?(Jason.decode!(unknown))
      assert answer.(ctx.w.aopts, "their-winter") == unknown

      theirs = [actor: colleague.actor, tenant: colleague.tenant]
      assert answer.(theirs, "winter") == answer.(theirs, "never-was")

      # Nor does an act tell them apart.
      forks =
        for name <- ["their-winter", "never-was"] do
          {:error, messages} = act(PlanningUI, ctx.w.aopts, "plan:" <> name, "fork_world")

          messages
          |> Jason.encode!()
          |> String.replace(name, "X")
          |> String.replace(~r{fc_[\w-]+}, "fc")
        end

      assert [same, same] = forks

      for name <- ["their-winter", "never-was", ""] do
        assert {:error, %Ash.Error.Invalid{errors: [%{field: :from, message: message}]}} =
                 fork(ctx.w.aopts, "plan:" <> name)

        assert message == "names no plan of yours to start from"
      end
    end

    test "nobody signed in reads nothing", ctx do
      assert_raise Worlds.WorldMismatch, fn ->
        Worlds.read_options({:plan, "winter"}, tenant: ctx.w.admin.tenant)
      end
    end
  end

  describe "what is done" do
    test "approve, reject and fork write the scenario's rows only, stamped scenario", ctx do
      tasks = tasks(ctx)
      jobs = Repo.aggregate(Oban.Job, :count)
      instances = Ash.count!(Instance, authorize?: false, tenant: ctx.w.admin.tenant)
      since = last_event()

      assert {:ok, _} = act(PlanningUI, ctx.w.aopts, "plan:winter", "approve", ctx.scenario)
      assert {:ok, _} = act(PlanningUI, ctx.w.aopts, "plan:winter", "reject", ctx.scenario)
      assert {:ok, _} = act(PlanningUI, ctx.w.aopts, "plan:winter", "fork_world")

      assert reload(ctx.scenario, ctx).disposition == :rejected
      assert reload(ctx.live, ctx).disposition == :proposed

      events = events_since(since)
      assert length(events) == 3
      assert Enum.all?(events, &(&1.metadata["execution_context"] == "scenario"))
      assert events |> Enum.map(& &1.resource) |> Enum.uniq() |> Enum.sort() == [Candidate, Run]

      assert tasks(ctx) == tasks
      # One job, the copy's solve.
      assert Repo.aggregate(Oban.Job, :count) == jobs + 1
      assert Ash.count!(Instance, authorize?: false, tenant: ctx.w.admin.tenant) == instances
    end

    test "a live record, or another scenario's, is not found to act on", ctx do
      since = last_event()

      for record <- [ctx.live, ctx.other] do
        {:error, messages} = act(PlanningUI, ctx.w.aopts, "plan:winter", "approve", record)
        assert Jason.encode!(messages) =~ "not found"
        assert reload(record, ctx).disposition == :proposed
      end

      assert events_since(since) == []
    end

    test "an action that is not made for a world is refused before it runs", ctx do
      Planning.approve_planning_candidate!(ctx.scenario, ctx.w.aopts)
      since = last_event()

      {:error, messages} = act(ApplyUI, ctx.w.aopts, "plan:winter", "apply", ctx.scenario)

      assert Jason.encode!(messages) =~ "This action cannot run in this world. It was not run."
      assert reload(ctx.scenario, ctx).disposition == :approved
      assert events_since(since) == []

      # Closed: what is not on the list is refused, whatever it is called.
      assert Worlds.actions() == %{Candidate => [:approve, :reject, :fork_world]}
      opts = Keyword.take(ctx.w.aopts, [:actor, :tenant])

      for resource <- [Run, Candidate, CheckResult, Task],
          %{name: action} <- Ash.Resource.Info.actions(resource),
          action not in Map.get(Worlds.actions(), resource, []) do
        assert_raise Worlds.WorldMismatch, fn ->
          Worlds.action_context(
            {:plan, "winter"},
            [resource: resource, action: action] ++ opts
          )
        end
      end
    end

    test "nothing is given a context in a scenario the person cannot read", ctx do
      opts = Keyword.take(ctx.w.aopts, [:actor, :tenant])
      made = [resource: Candidate, action: :approve]

      assert %{shared: %{execution_context: :scenario, world: "plan:winter"}} =
               Worlds.action_context({:plan, "winter"}, made ++ opts)

      for {world, opts} <- [
            {{:plan, "never-was"}, opts},
            {{:plan, "winter"}, Keyword.delete(opts, :actor)}
          ] do
        assert_raise Worlds.WorldMismatch, fn -> Worlds.action_context(world, made ++ opts) end
      end
    end

    test "a write that carries the world cannot leave it, or say it is live", ctx do
      since = last_event()
      carrying = fn shared -> ctx.w.aopts ++ [context: %{shared: shared}] end
      winter = %{execution_context: :scenario, world: "plan:winter"}

      assert {:error, %Ash.Error.Invalid{} = error} =
               Task.capture("from a scenario", carrying.(winter))

      assert Exception.message(error) =~ "not part of the scenario"

      for shared <- [
            Map.delete(winter, :execution_context),
            %{winter | execution_context: :live},
            %{winter | execution_context: "nonsense"},
            %{winter | execution_context: nil}
          ] do
        assert {:error, %Ash.Error.Invalid{} = error} =
                 Planning.approve_planning_candidate(ctx.scenario, carrying.(shared))

        assert Exception.message(error) =~ "does not say which execution context"
      end

      assert events_since(since) == []
      assert {:ok, _} = Planning.approve_planning_candidate(ctx.scenario, carrying.(winter))
    end
  end

  describe "making a world" do
    test "the ref is the server's, and the new scenario has a run of its own", ctx do
      for {ref, from} <- [{nil, ctx.live}, {"plan:winter", ctx.scenario}] do
        assert {:ok, messages} =
                 act(PlanningUI, ctx.w.aopts, ref, "fork_world")

        assert "plan:" <> name = new = forked(messages)
        assert {:ok, _} = Ecto.UUID.cast(name)

        data = read(PlanningUI, ctx.w.aopts, new)
        assert ids(data, "candidates") == []
        # With no candidate to show, the page says where the copy stands and what it copies.
        assert [%{"id" => id, "forked_from_run_id" => source} = row] = data["records"]["runs"]
        assert source == from.run_id
        assert inspect(row) =~ "waiting"

        run = Planning.get_planning_run!(id, ctx.w.aopts)
        from = Planning.get_planning_run!(from.run_id, ctx.w.aopts)
        assert %{world: :scenario, scenario_ref: ^name, solve_status: nil} = run
        assert run.binding_id == from.binding_id
        assert run.model_version_id == from.model_version_id
        assert run.forked_from_run_id == from.id
        assert run.forked_from_scenario_ref == from.scenario_ref
      end
    end

    test "only from a plan of one's own", ctx do
      reader =
        member!(ctx.w.admin, "Reads plans", [{Run, :read, :global}, {Candidate, :read, :global}])

      opts = [actor: reader.actor, tenant: reader.tenant]
      assert ids(read(PlanningUI, opts, "plan:winter"), "candidates") == [ctx.scenario.id]

      since = last_event()
      jobs = length(all_enqueued(worker: RunWorker))
      assert {:error, _} = fork(opts, "plan:winter")
      assert {:error, _} = fork(opts, nil)
      assert events_since(since) == []
      assert length(all_enqueued(worker: RunWorker)) == jobs
    end

    # A run says which world it is of when it is asked for, and nothing changes it after.
    test "nothing makes a scenario's records live" do
      for {resource, _path} <- Worlds.resources(),
          %{type: type} = action when type in [:update, :destroy] <-
            Ash.Resource.Info.actions(resource) do
        named = action.accept ++ Enum.map(action.arguments, & &1.name)

        refute Enum.any?(
                 [:world, :scenario_ref, :run_id, :candidate_id] ++
                   [:forked_from_run_id, :forked_from_scenario_ref],
                 &(&1 in named)
               )
      end

      assert %{type: :action, arguments: [%{name: :from}]} =
               Ash.Resource.Info.action(Candidate, :fork_world)
    end
  end

  test "deciding who may fork reads nothing", ctx do
    person = ctx.w.admin.actor
    handler = "worlds-queries-#{System.unique_integer([:positive])}"
    test_pid = self()

    :telemetry.attach(
      handler,
      [:ash_enterprise, :repo, :query],
      fn _event, _measurements, metadata, _config ->
        send(test_pid, {:queried, metadata[:source]})
      end,
      nil
    )

    try do
      assert Ash.can?({Candidate, :fork_world}, person, tenant: ctx.w.admin.tenant)
      refute Ash.can?({Candidate, :fork_world}, nil, tenant: ctx.w.admin.tenant)
    after
      :telemetry.detach(handler)
    end

    refute_received {:queried, _source}
  end

  test "no resource with rows of a world takes access away" do
    for {resource, _path} <- Worlds.resources(),
        policy <- Ash.Policy.Info.policies(resource) do
      refute Enum.any?(policy.policies, &(&1.type == :forbid_if)), inspect(resource)
    end
  end

  defp forked(messages) do
    Enum.find_value(messages, fn
      %{"updateDataModel" => %{"path" => "/ui/feedback", "value" => value}} ->
        get_in(value, ["result", "world"])

      _other ->
        nil
    end)
  end

  defp fork(opts, from) do
    Candidate
    |> Ash.ActionInput.for_action(
      :fork_world,
      %{from: from},
      Keyword.take(opts, [:actor, :tenant])
    )
    |> Ash.run_action()
  end

  defp tasks(ctx) do
    Task
    |> Ash.Query.sort(:id)
    |> Ash.read!(ctx.w.aopts)
    |> Enum.map(&Map.take(&1, [:id, :version_number, :modified_on]))
  end

  defp reload(record, ctx), do: Ash.get!(record.__struct__, record.id, ctx.w.aopts)
end

defmodule AshEnterprise.Execution.RunPauseTest do
  @moduledoc """
  Who may pause and resume a run, and what either says when it cannot be done
  (`AshEnterprise.Execution.Run`, ADR 0056).

  What a paused run does not do, against workers, sweeps and a restart, is
  `AshEnterprise.Durability.RunPauseTest`.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Runs

  alias AshAgent.Invocation.Target
  alias AshEnterprise.Acp.Commands
  alias AshEnterprise.Assistant.Lookups.Work
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{Comment, Run}
  alias AshEnterprise.Platform.{AutomationPrincipal, SystemActor}
  alias AshEnterprise.Test.Execution.Authority

  setup do
    in_zone!()
    clinic = clinic!()
    published!(clinic)
    {:ok, run} = start(clinic.nurse)
    %{clinic: clinic, run: run}
  end

  defp as(member), do: [actor: member.actor, tenant: member.tenant]

  defp pause(run, opts), do: Execution.pause_agent_run(run.id, opts)
  defp resume(run, opts), do: Execution.resume_agent_run(run.id, opts)

  defp refused(result) do
    assert {:error, error} = result
    Exception.message(error)
  end

  describe "who may" do
    test "a grant, and not having started the run", %{clinic: clinic, run: run} do
      # The nurse started it and reads it, and holds no role.
      assert {:ok, _readable} = Execution.get_agent_run(run.id, as(clinic.nurse))
      assert {:error, %Ash.Error.Forbidden{}} = pause(run, as(clinic.nurse))

      assert {:ok, %{paused_at: %DateTime{}}} = pause(run, as(clinic.admin))
      assert {:error, %Ash.Error.Forbidden{}} = resume(run, as(clinic.nurse))
      assert %{paused_at: %DateTime{}} = run(run)
    end

    test "nobody in another tenant, who is told the run does not exist", %{run: run} do
      other = clinic!()
      assert refused(pause(run, as(other.admin))) =~ "not found"
      assert %{paused_at: nil} = run(run)
    end

    test "no machinery, with every grant it has", %{clinic: %{admin: admin}, run: run} do
      engines = SystemActor.all()
      assert SystemActor.oban() in engines

      for engine <- engines do
        assert {:error, %Ash.Error.Forbidden{}} = pause(run, actor: engine, tenant: admin.tenant)
      end

      {:ok, _paused} = pause(run, as(admin))

      for engine <- engines do
        assert {:error, %Ash.Error.Forbidden{}} = resume(run, actor: engine, tenant: admin.tenant)
      end

      assert %{paused_at: %DateTime{}} = run(run)
    end

    test "no agent, though it carries an administrator's grants", %{clinic: clinic, run: run} do
      %{admin: admin} = clinic
      # They may start the agent, so being refused is about who acts and nothing else.
      Authority.start_grant!(admin, admin, agent())
      starting = AutomationPrincipal.start(admin.actor, :evidence_admitter, agent())

      as_agent = [
        # An administrator's actor, marked as asking for an agent to act.
        [actor: starting, tenant: admin.tenant],
        # What a tool call of a run, and an executing invocation, carry.
        as(admin) ++ [context: %{shared: %{ash_agent: %{run_id: run.id}}}],
        as(admin) ++ [context: %{shared: %{ash_agent: %{invocation_id: Ash.UUID.generate()}}}]
      ]

      for opts <- as_agent, do: assert(refused(pause(run, opts)) =~ "only a person")
      assert %{paused_at: nil} = run(run)

      {:ok, _paused} = pause(run, as(admin))
      for opts <- as_agent, do: assert(refused(resume(run, opts)) =~ "only a person")
      assert %{paused_at: %DateTime{}} = run(run)
    end
  end

  describe "where it is offered" do
    test "to no model, over no API and in no protocol", %{clinic: %{admin: admin}} do
      held = for action <- [:pause, :resume], do: {Run, action}
      held = [{Comment, :record} | held]
      domains = Application.fetch_env!(:ash_enterprise, :ash_domains)
      resources = Enum.flat_map(domains, &Ash.Domain.Info.resources/1)

      tools = for owner <- domains ++ resources, tool <- AshAi.Info.tools(owner), do: tool

      routes =
        for owner <- domains ++ resources,
            path <- [[:json_api, :routes], [:graphql, :queries], [:graphql, :mutations]],
            route <- Spark.Dsl.Extension.get_entities(owner, path),
            do: Map.put_new(route, :resource, owner)

      offered =
        for(entry <- tools ++ routes, do: {Map.get(entry, :resource), Map.get(entry, :action)}) ++
          for(%{resource: resource, action: action} <- Commands.verbs(), do: {resource, action})

      # The lists are not empty, so their not holding these says something.
      assert Enum.count(tools) > 10
      assert Enum.count(routes) > 10
      assert held -- offered == held

      # An agent's toolset and a governed call both name a target with declared effects.
      for {resource, action} <- held do
        name = Target.name(resource, action)
        assert {:error, _not_a_target} = Target.resolve(name)
        assert {:error, _refused} = Execution.invoke(name, %{}, %{key: name}, as(admin))
      end
    end
  end

  describe "what it answers" do
    test "pausing twice and resuming twice are refused, and say why", ctx do
      %{clinic: %{admin: admin}, run: run} = ctx

      assert refused(resume(run, as(admin))) =~ "the run is not paused"
      {:ok, paused} = pause(run, as(admin))
      assert refused(pause(run, as(admin))) =~ "the run is paused already"
      assert run(run).paused_at == paused.paused_at

      assert {:ok, %{paused_at: nil, status: :queued}} = resume(run, as(admin))
      assert refused(resume(run, as(admin))) =~ "the run is not paused"
    end

    test "a finished run can be neither paused nor resumed", ctx do
      %{clinic: %{admin: admin}, run: run} = ctx
      {:ok, _paused} = pause(run, as(admin))
      %{status: :cancelled} = run |> run() |> Execution.request_agent_run_cancel!(as(admin))

      assert refused(pause(run, as(admin))) =~ "the run is cancelled"
      assert refused(resume(run, as(admin))) =~ "the run is cancelled"
    end

    test "each is in the audit log, as the person", %{clinic: %{admin: admin}, run: run} do
      require Ash.Query
      {:ok, _paused} = pause(run, as(admin))
      {:ok, _resumed} = resume(run, as(admin))
      id = run.id

      events =
        AshEnterprise.Audit.EventLog
        |> Ash.Query.filter(record_id == ^id and action in [:pause, :resume])
        |> Ash.Query.sort(id: :asc)
        |> Ash.read!(authorize?: false)

      assert Enum.map(events, &{&1.action, &1.user_id}) == [
               {:pause, admin.user.id},
               {:resume, admin.user.id}
             ]
    end

    test "a person asking what the run waits on is told a person paused it", ctx do
      %{clinic: %{admin: admin}, run: run} = ctx
      {:ok, _paused} = pause(run, as(admin))

      %{entries: entries} = Execution.trace!(%{root_ref: "run:#{run.id}"}, as(admin))
      assert [entry] = Enum.filter(entries, &(&1.source_ref == "run:#{run.id}"))
      assert {entry.status, entry.blocked_on} == {:waiting, :pause}

      assert [%{meaning: meaning}] = Work.rows(:trace, %{}, [entry], [])
      assert meaning == "waiting: paused by a person, until a person resumes it"
    end
  end
end

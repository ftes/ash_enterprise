defmodule AshEnterprise.Planning.DemoData do
  @moduledoc """
  The demo tenant's data for the planning loop (ADR 0062, ADR 0078): two people who each asked
  for a plan for their week, solved and checked, with the candidate waiting for them. Every
  row is made by the application's own actions: the model version is drafted and published,
  the binding is bound, the run is requested, prepared, started and given its result, and the
  check pipeline proposes and checks the candidate. The solve itself is a recorded answer, as
  the licence reader's turns are: the demo calls no solver, so the files it publishes as the
  model are a placeholder model and checker, and a real validator.

  Two people plan, each with only what the role grants:

    * `planner_email/0` holds the candidate for the week. Nothing in the seed applies it, so a
      scripted check can preview it, approve it, apply it and ask where a scheduled time came
      from. They also hold the same week planned from a later start, as the scenario
      `scenario_ref/0`: it is read at `/app/planning?world=plan:<ref>` (ADR 0080) and is never
      applied;
    * `late_planner_email/0` holds a second candidate over a second set of tasks, which the
      scripted check lets go stale by moving one of the tasks, to show the refusal;
    * `outsider_email/0` holds no grant at all, so no plan, candidate or task of the others is
      theirs to read.

  The model files are data under `planning_model_dir` (`PLANNING_MODEL_DIR`): the seed writes
  its three files there, and returns `nil` without writing anything when the directory is
  not configured, so `mix ash_enterprise.demo` still runs where no planning model can.

  `populate/3` finds each row before it makes it, so running it again changes nothing, and
  returns the handles the scripted check asks about (`scripts/planning-demo.sh`).
  """

  require Ash.Query

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Decisions.Definition, as: DecisionDefinition
  alias AshEnterprise.Planning
  alias AshEnterprise.Planning.{Candidate, CheckPipeline, ModelVersion, SnapshotBuilder}
  alias AshEnterprise.Platform.{DemoData, Seeder, SystemActor}
  alias AshEnterprise.Process.Resolver
  alias AshEnterprise.Security.ActorContext

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused (see Zones).
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @planner "planning-demo-planner@example.com"
  @late_planner "planning-demo-late-planner@example.com"
  @outsider "planning-demo-outsider@example.com"

  @scenario_ref "demo-later-start"

  @key "demo_personal_week"
  @version 1
  @purpose "planning.personal_week"
  @validator_module "AshEnterprise.Planning.DemoData.Validator"

  @model "% placeholder model: the demo records its solve and calls no solver\n"
  @checker "% placeholder checker: the demo records its solve and calls no solver\n"

  @validator """
  defmodule AshEnterprise.Planning.DemoData.Validator do
    @moduledoc false

    # A task may not start before the week does.
    def validate(_problem, %{"assignments" => assignments}) do
      if Enum.any?(assignments, &(&1["kind"] == "task" and &1["start_slot"] < 0)),
        do: {:error, [%{code: :negative_start, subject: "task", detail: %{}}]},
        else: :ok
    end
  end
  """

  @tasks %{
    @planner => [{"Write the quarterly summary", 90}, {"Review the on-call rota", 45}],
    @late_planner => [{"Prepare the audit pack", 60}, {"Reply to the supplier", 30}]
  }

  # What a person who plans may do with a plan: read, approve and apply it, and their tasks.
  @planning_rights [
    {Candidate, :read},
    {Candidate, :write},
    {Task, :read},
    {Task, :write}
  ]

  @doc "The people this seed adds besides the ones the rest of the demo makes."
  @spec emails() :: [String.t()]
  def emails, do: [@planner, @late_planner, @outsider]

  @doc "The person whose candidate the scripted check previews, approves and applies."
  @spec planner_email() :: String.t()
  def planner_email, do: @planner

  @doc "The planner's scenario, as their runs in it name it."
  @spec scenario_ref() :: String.t()
  def scenario_ref, do: @scenario_ref

  @doc "The person whose candidate the scripted check lets go stale."
  @spec late_planner_email() :: String.t()
  def late_planner_email, do: @late_planner

  @doc "The person who holds no grant at all."
  @spec outsider_email() :: String.t()
  def outsider_email, do: @outsider

  @doc "The key of the model version the plans were made under."
  @spec model_key() :: String.t()
  def model_key, do: @key

  @doc """
  `email` as an actor in `tenant`, their grants rebuilt from their rows now.
  """
  @spec actor!(String.t(), Ash.UUID.t()) :: ActorContext.actor()
  def actor!(email, tenant) do
    User
    |> Ash.Query.filter(email == ^email)
    |> Ash.read_one!(authorize?: false)
    |> as_person(tenant)
  end

  @doc """
  Fills `tenant` and returns the handles `%{model_version:, planner_candidate:,
  late_candidate:}` (row ids), or `nil` when no `planning_model_dir` is configured.

  `admin` is the tenant's administrator, who publishes the model and binds it. `opts` takes
  `:password`, the one the new people get.
  """
  @spec populate(Ash.UUID.t(), User.t(), keyword()) :: map() | nil
  def populate(tenant, admin, opts \\ []) do
    case Application.get_env(:ash_enterprise, :planning_model_dir) do
      dir when is_binary(dir) -> fill(dir, tenant, admin, opts)
      _ -> nil
    end
  end

  defp fill(dir, tenant, admin, opts) do
    password = Keyword.get_lazy(opts, :password, &Seeder.default_password!/0)
    publish_requirements!()
    write_model_files!(dir)

    people = people!(tenant, password)
    admin_actor = as_person(admin, tenant)
    version = model_version!(admin_actor, tenant)
    binding = bind!(admin_actor, tenant, version)

    planner = candidate!(people.planner, tenant, version, binding, @tasks[@planner])
    late = candidate!(people.late_planner, tenant, version, binding, @tasks[@late_planner])

    candidate!(people.planner, tenant, version, binding, @tasks[@planner],
      world: :scenario,
      scenario_ref: @scenario_ref,
      first_slot: 480
    )

    %{model_version: version.id, planner_candidate: planner.id, late_candidate: late.id}
  end

  # -- people ---------------------------------------------------------------

  defp people!(tenant, password) do
    actor = SystemActor.seed()
    root = DemoData.root_business_unit!(tenant, actor)

    role =
      DemoData.ensure_role!(
        "Personal planner",
        "Plans their own week: reads, approves and applies their own plan.",
        DemoData.privileges_for(@planning_rights),
        :basic,
        root,
        tenant,
        actor
      )

    for email <- [@planner, @late_planner] do
      user = DemoData.ensure_user!(email, root, tenant, password)
      DemoData.ensure_user_role!(user, role, root, tenant, actor)
    end

    DemoData.ensure_user!(@outsider, root, tenant, password)

    %{planner: actor!(@planner, tenant), late_planner: actor!(@late_planner, tenant)}
  end

  defp as_person(user, tenant),
    do: ActorContext.attach(user, ActorContext.build(user, tenant: tenant))

  # -- the platform's definition and the model's files ------------------------

  # The requirements decision is the platform's baseline: published into the platform
  # organization when none is there, the way a deploy publishes the others.
  # The path is a constant under this application's own priv dir: no caller input reaches it.
  @sobelow_skip ["Traversal.FileModule"]
  defp publish_requirements! do
    platform = Seeder.seed_platform_organization()
    key = "canonical_planning.requirements"
    opts = [actor: SystemActor.process(), tenant: platform.id]

    unless DecisionDefinition
           |> Ash.Query.filter(key == ^key and status == :published)
           |> Ash.exists?(tenant: platform.id, authorize?: false) do
      xml =
        :ash_enterprise
        |> :code.priv_dir()
        |> Path.join("dmn/canonical_planning_requirements.dmn")
        |> File.read!()

      %{key: key, name: "Canonical planning requirements", xml: xml}
      |> DecisionDefinition.create!(opts)
      |> DecisionDefinition.publish!(opts)

      Resolver.forget_platform_tenant()
    end

    :ok
  end

  # The operator's own configured directory, and a constant key: never request input.
  @sobelow_skip ["Traversal.FileModule"]
  defp write_model_files!(dir) do
    base = Path.join(dir, @key)
    File.mkdir_p!(base)

    for {name, contents} <- [
          {@key <> ".mzn", @model},
          {@key <> ".mzc.mzn", @checker},
          {"validator.ex", @validator}
        ] do
      path = Path.join(base, name)
      unless File.read(path) == {:ok, contents}, do: File.write!(path, contents)
    end

    :ok
  end

  # -- the model version and its binding -------------------------------------

  defp model_version!(admin, tenant) do
    opts = [actor: admin, tenant: tenant]

    existing =
      ModelVersion
      |> Ash.Query.filter(key == ^@key and version == ^@version)
      |> Ash.read_one!(opts)

    existing ||
      %{
        key: @key,
        version: @version,
        model_sha256: sha(@model),
        checker_sha256: sha(@checker),
        validator_module: @validator_module,
        validator_sha256: sha(@validator),
        backend_profile: %{"backend" => "recorded", "solver" => "gecode"}
      }
      |> Planning.draft_model_version!(opts)
      |> Planning.publish_model_version!(opts)
  end

  defp bind!(admin, tenant, version) do
    opts = [actor: admin, tenant: tenant]

    find_binding(opts) ||
      Planning.bind_planning_model!(
        %{
          model_key: @key,
          purpose: @purpose,
          selection: AshEnterprise.Planning.DemoData.selection(version),
          backend_profile_hash: String.duplicate("d", 64)
        },
        opts ++ [as_of: DateTime.add(DateTime.utc_now(), -3600, :second)]
      )
  end

  @doc false
  # The binding selection that agrees with a model version: its model, checker and validator,
  # each with the version's pinned hash.
  def selection(mv) do
    [
      %{kind: "mzn", key: mv.key, version: to_string(mv.version), content_hash: mv.model_sha256},
      %{
        kind: "mzn",
        key: mv.key <> ".checker",
        version: to_string(mv.version),
        content_hash: mv.checker_sha256
      },
      %{
        kind: "validator",
        key: mv.validator_module,
        version: to_string(mv.version),
        content_hash: mv.validator_sha256
      }
    ]
  end

  # -- a person's plan -------------------------------------------------------

  # `plan` is the run's world and scenario, and the slot its recorded answer starts at.
  defp candidate!(person, tenant, version, binding, tasks, plan \\ []) do
    opts = [actor: person, tenant: tenant]
    world = Keyword.get(plan, :world, :operational)
    for {title, minutes} <- tasks, do: task!(person, tenant, title, minutes)

    asked =
      Enum.find(
        Planning.my_planning_runs!(opts),
        &(&1.model_version_id == version.id and &1.world == world)
      )

    request = %{
      binding_id: binding.id,
      model_version_id: version.id,
      world: world,
      scenario_ref: plan[:scenario_ref]
    }

    # One transaction: asking enqueues the run's job, and a server beside this seed would start a
    # real solve of a run that is about to be given its recorded answer. Its job now finds the
    # run solved and checked, and repeats nothing.
    {:ok, candidate} =
      Ash.transaction(Planning.Run, fn ->
        run = asked || Planning.request_planning_run!(request, opts)
        if is_nil(run.solve_status), do: solve!(run, tenant, Keyword.get(plan, :first_slot, 400))
        checked!(run, opts)
      end)

    candidate
  end

  defp checked!(run, opts) do
    of_run = Keyword.put(opts, :query, filter: [run_id: run.id])

    case Planning.list_planning_candidates!(of_run) do
      [] ->
        :ok =
          CheckPipeline.process(
            Ash.get!(Planning.Run, run.id, tenant: opts[:tenant], authorize?: false)
          )

        hd(Planning.list_planning_candidates!(of_run))

      [candidate | _] ->
        candidate
    end
  end

  # The binding is found by the model key its selector names.
  defp find_binding(opts) do
    Enum.find(Planning.list_planning_bindings!(opts), fn binding ->
      match?({:ok, %{"model_key" => @key}}, Jason.decode(binding.selector))
    end)
  end

  defp task!(person, tenant, title, minutes) do
    opts = [actor: person, tenant: tenant]

    existing =
      Task
      |> Ash.Query.filter(title == ^title and owner_id == ^person.id)
      |> Ash.read_one!(authorize?: false, tenant: tenant)

    case existing do
      nil ->
        title |> Task.capture!(%{}, opts) |> then(&Task.set_estimate_mine!(&1.id, minutes, opts))

      task ->
        task
    end
  end

  # The run is prepared (the snapshot is sealed), started under a recorded session, and given
  # one feasible candidate that places every task from `first_slot`, as the machinery actor does.
  defp solve!(run, tenant, first_slot) do
    oban = [actor: SystemActor.oban(), tenant: tenant]
    {:ok, prepared} = SnapshotBuilder.prepare(run)
    {:ok, payload} = SnapshotBuilder.problem_payload(prepared)
    tasks = length(payload["ids"]["tasks"])
    meetings = length(payload["ids"]["meetings"])

    candidate = %{
      "index" => 1,
      "objective" => "3",
      "checker_output" => nil,
      "checker_ok" => true,
      "data" => %{
        "scheduled" => List.duplicate(true, tasks),
        "start" => Enum.map(0..(tasks - 1)//1, &(first_slot + &1 * 10)),
        "attended" => List.duplicate(true, meetings)
      }
    }

    started =
      Planning.start_planning_run!(
        prepared,
        %{backend: %{"backend" => "recorded"}, session_pid: "recorded"},
        oban
      )

    Planning.record_planning_result!(
      started,
      %{
        solve_status: :feasible,
        complete?: false,
        optimality: :none,
        outcome_reason: :time_limit,
        result_payload: Jason.encode!(%{"candidates" => [candidate]}),
        epoch: started.lease_epoch
      },
      oban
    )
  end

  defp sha(text), do: :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)
end

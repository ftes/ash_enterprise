defmodule AshEnterprise.Quality.Changes.StartCases do
  @moduledoc """
  A suite run's `start`: pins the candidate and starts one agent run per case, in the
  suite run's transaction.

  The suite is read as the person starting the run and must be published; its
  `content_hash` is recorded as `suite_content_hash`. The candidate is the agent's
  latest published version in the tenant; its id and `content_hash` are recorded as
  `agent_version_id` and `candidate_digest`.

  Each case is then an eval-mode mission (ADR 0089, section 4). Its assertions are its
  goal, as agent-run criteria (`AshEnterprise.Quality.Criteria`): the person defines an
  `AshEnterprise.Execution.Mission` for the pinned version with those criteria and their
  lock (`AshEnterprise.Execution.Missions.criteria_lock/1`), and approves it over its
  digest. Starting the suite run is that person's act: the missions cause no effects, and
  the person's act a release needs is still the suite's publication. A case with no
  assertions has no goal, so no mission: its run starts on its own, as before.

  Each case then starts an `AshEnterprise.Execution.Run` under its mission, as the same
  person, so they need the agent's start grant (a refusal fails the whole start): the
  case's `input`, its `fixtures`, `origin: :eval`, the run key
  `AshEnterprise.Quality.SuiteRun.run_key/3`, and `mode: :eval` for an `:offline` suite
  run or `:shadow` for a `:shadow` one. Either mode causes no effects. A run under a
  mission is done when its criteria are met (`AshEnterprise.Execution.Missions.DoneCondition`):
  one that does not meet them is given the repair turns its version allows, and one that
  cannot be decided waits on a person, which an evaluation never is, so the suite run
  scores it as it stands (`AshEnterprise.Quality.Changes.Finish`).
  """

  use Ash.Resource.Change

  alias AshAgent.AgentVersion.Definition
  alias AshAgent.Mission.Approval
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Missions
  alias AshEnterprise.Quality.{Case, Criteria, Suite, SuiteRun}

  @epoch 1

  @impl true
  def change(changeset, _opts, context) do
    changeset
    |> Ash.Changeset.before_action(&pin(&1, context))
    |> Ash.Changeset.after_action(&start_cases(&1, &2, context))
  end

  defp pin(changeset, context) do
    tenant = changeset.tenant
    opts = Ash.Context.to_opts(context, tenant: tenant)
    suite_id = Ash.Changeset.get_attribute(changeset, :suite_id)
    agent = Ash.Changeset.get_attribute(changeset, :agent_key)
    mode = Ash.Changeset.get_attribute(changeset, :mode)
    named = Ash.Changeset.get_attribute(changeset, :agent_version_id)

    with {:ok, %Suite{} = suite} <- Ash.get(Suite, suite_id, opts),
         {:ok, %{} = version} <- candidate(mode, named, agent, opts, tenant),
         :ok <- runnable(suite, mode),
         :ok <- variables(mode, suite, version) do
      changeset
      |> Ash.Changeset.force_change_attributes(%{
        agent_version_id: version.id,
        candidate_digest: version.content_hash,
        suite_content_hash: suite.content_hash
      })
      |> Ash.Changeset.set_context(%{quality: %{suite: suite, version: version}})
    else
      {:error, error} -> Ash.Changeset.add_error(changeset, error)
    end
  end

  defp runnable(%Suite{status: :published}, _mode), do: :ok
  defp runnable(%Suite{status: :draft}, :adhoc), do: :ok

  defp runnable(%Suite{status: status}, mode) do
    {:error,
     Ash.Error.Changes.InvalidAttribute.exception(
       field: :suite_id,
       message:
         "is #{status}; #{if mode == :adhoc, do: "a retired", else: "only a published"} suite is not run"
     )}
  end

  defp candidate(:adhoc, nil, _agent, _opts, _tenant),
    do:
      {:error,
       Ash.Error.Changes.InvalidArgument.exception(
         field: :agent_version_id,
         message: "is required: an adhoc suite run names the version it tries"
       )}

  defp candidate(:adhoc, id, agent, opts, _tenant) do
    case Execution.get_agent_version(id, opts) do
      {:ok, %{key: ^agent, status: status} = version} when status in [:draft, :published] ->
        {:ok, version}

      {:ok, _other} ->
        {:error,
         Ash.Error.Changes.InvalidArgument.exception(
           field: :agent_version_id,
           message: "is not a draft or published version of #{agent}"
         )}

      {:error, error} ->
        {:error, error}
    end
  end

  defp candidate(_mode, named, _agent, _opts, _tenant) when not is_nil(named),
    do:
      {:error,
       Ash.Error.Changes.InvalidArgument.exception(
         field: :agent_version_id,
         message: "is only for an adhoc suite run; the others measure the published version"
       )}

  defp candidate(_mode, nil, agent, _opts, tenant) do
    case Execution.latest_published_agent_version(agent,
           authorize?: false,
           tenant: tenant,
           not_found_error?: false
         ) do
      {:ok, nil} ->
        {:error,
         Ash.Error.Changes.InvalidAttribute.exception(
           field: :agent_key,
           message: "has no published version"
         )}

      other ->
        other
    end
  end

  # Before any run exists: what each case leaves the prompt without.
  defp variables(:adhoc, suite, version) do
    gaps =
      for c <- suite.cases,
          missing = Definition.missing_variables(version.instructions, Case.variables(c)),
          missing != [],
          do: "case #{c[:id]} gives no value for #{Enum.join(missing, ", ")}"

    case gaps do
      [] ->
        :ok

      gaps ->
        {:error,
         Ash.Error.Changes.InvalidAttribute.exception(
           field: :suite_id,
           message: Enum.join(gaps, "; ")
         )}
    end
  end

  defp variables(_mode, _suite, _version), do: :ok

  defp start_cases(changeset, suite_run, context) do
    %{suite: suite, version: version} = changeset.context.quality
    opts = Ash.Context.to_opts(context, tenant: changeset.tenant)

    Enum.reduce_while(suite.cases, {:ok, suite_run}, fn c, ok ->
      extra =
        %{
          mode: run_mode(suite_run.mode),
          fixtures: c[:fixtures] || %{},
          origin: :eval,
          run_key: SuiteRun.run_key(suite_run.id, c[:id], @epoch)
        }
        |> adhoc(suite_run, c)

      with {:ok, extra} <- mission(extra, suite, c, version, opts),
           {:ok, _run} <- Execution.start_agent_run(suite_run.agent_key, c[:input], extra, opts) do
        {:cont, ok}
      else
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  # The case's mission: its assertions as the goal, defined and approved by the person
  # starting the suite run, for the version the suite run pinned.
  defp mission(extra, suite, c, version, opts) do
    case Criteria.of_case(suite, c) do
      [] ->
        {:ok, extra}

      criteria ->
        with {:ok, mission} <-
               Execution.define_mission(
                 %{
                   goal_item: "quality:#{suite.key}/#{c[:id]}",
                   goal_version: suite.version,
                   criteria: criteria,
                   criteria_lock: Missions.criteria_lock(criteria),
                   agent_key: version.key,
                   agent_version_id: version.id,
                   durable?: false
                 },
                 opts
               ),
             {:ok, mission} <-
               Execution.approve_mission(mission, Approval.shown_digest(mission), opts) do
          {:ok, Map.put(extra, :mission_id, mission.id)}
        end
    end
  end

  # An adhoc run pins the version it tries, and carries the case's variable values.
  defp adhoc(extra, %{mode: :adhoc} = suite_run, c),
    do:
      Map.merge(extra, %{
        agent_version_id: suite_run.agent_version_id,
        variables: Case.variables(c)
      })

  defp adhoc(extra, _suite_run, _c), do: extra

  defp run_mode(:offline), do: :eval
  defp run_mode(:adhoc), do: :eval
  defp run_mode(:shadow), do: :shadow
end

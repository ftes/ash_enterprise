defmodule AshEnterprise.Execution.Missions.Pins do
  @moduledoc """
  What a mission's runs are judged and governed by, as this host says it is now
  (`AshAgent.Mission.Pins`, named as `pins` in `AshEnterprise.Execution.Mission`). A person's
  approval records the answer, and a run is refused once it moves.

  Each answer is read from a record that already exists, and is `nil` when there is none:
  the mission page then says it is not known, and nothing is compared.

    * **`code_revision`** is the commit this deployment runs: `DEPLOYMENT_COMMIT`
      (`config :ash_enterprise, :deployment_commit`), the same value an operated journey run
      is tied to. A deployment that names none (dev, test, a demo) answers `nil`.
    * **`policy_version`** is the content hash of the mission's organization's active
      compliance policy bundle (`AshCompliance.Resources.PolicyBundle`), as
      `bundle:<first twelve hex>`. An organization with none in force answers `nil`. The
      Ash policies and grants a call is authorized under are code and rows, and the code is
      what `code_revision` names.
    * **`evaluator_suite`** names the published suites that have been run against the
      mission's agent, each as `<key>@v<version>:<first eight hex of its content hash>`,
      sorted and joined with a comma. A suite published as a new version changes it. An agent
      no suite has been run against answers `nil`.

  Asked at every point an approval is checked, so these are one or two small reads, made
  without authorization: they are facts about the deployment, not a person's access.
  """

  @behaviour AshAgent.Mission.Pins

  alias AshCompliance.Resources.PolicyBundle
  alias AshEnterprise.Quality.{Suite, SuiteRun}

  require Ash.Query

  @impl true
  def current(mission) do
    tenant = tenant(mission)

    %{
      code_revision: code_revision(),
      policy_version: policy_version(tenant),
      evaluator_suite: evaluator_suite(mission.agent_key, tenant)
    }
  end

  @doc "The commit this deployment runs, or `nil`."
  @spec code_revision() :: String.t() | nil
  def code_revision do
    case Application.get_env(:ash_enterprise, :deployment_commit) do
      commit when is_binary(commit) and commit != "" -> commit
      _unset -> nil
    end
  end

  @doc "The active policy bundle of `tenant` as `bundle:<hash prefix>`, or `nil`."
  @spec policy_version(term()) :: String.t() | nil
  def policy_version(nil), do: nil

  def policy_version(tenant) do
    PolicyBundle
    |> Ash.Query.filter(organization_id == ^tenant and status == :active and is_nil(scheme))
    |> Ash.Query.sort(inserted_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.Query.select([:content_hash])
    |> Ash.read!(authorize?: false)
    |> case do
      [%{content_hash: hash}] -> "bundle:" <> String.slice(hash, 0, 12)
      [] -> nil
    end
  end

  @doc "The published suites run against `agent_key` in `tenant`, named, or `nil`."
  @spec evaluator_suite(String.t() | nil, term()) :: String.t() | nil
  def evaluator_suite(nil, _tenant), do: nil
  def evaluator_suite(_agent_key, nil), do: nil

  def evaluator_suite(agent_key, tenant) do
    ids =
      SuiteRun
      |> Ash.Query.filter(agent_key == ^agent_key and imported == false)
      |> Ash.Query.select([:suite_id])
      |> Ash.read!(authorize?: false, tenant: tenant)
      |> Enum.map(& &1.suite_id)
      |> Enum.uniq()

    published =
      Suite
      |> Ash.Query.filter(id in ^ids and status == :published)
      |> Ash.Query.select([:key, :version, :content_hash])
      |> Ash.read!(authorize?: false, tenant: tenant)

    case published |> Enum.map(&name/1) |> Enum.sort() do
      [] -> nil
      names -> Enum.join(names, ",")
    end
  end

  defp name(%{key: key, version: version, content_hash: hash}),
    do: "#{key}@v#{version}:#{String.slice(hash || "", 0, 8)}"

  defp tenant(mission) do
    case Ash.Resource.Info.multitenancy_attribute(mission.__struct__) do
      nil -> nil
      attribute -> Map.get(mission, attribute)
    end
  end
end

defmodule AshEnterprise.Compliance.RepositorySettingsWorker do
  @moduledoc """
  Records CC8.1's repository-settings evidence once a day (`config/config.exs` crontab):
  whether the default branch of each declared repository requires a reviewed pull request,
  requires status checks, and refuses force pushes and deletion, read through the declared
  operations (`AshEnterprise.Compliance.GithubApi` over the `ash_operations_github` pack)
  and recorded through `AshCompliance.Evidence.Runner` over the package producer
  (`AshCompliance.Evidence.Producers.GithubBranchProtection`).

  The runner opens a finding at a failed production check's grain and resolves the
  findings an earlier run opened when the check passes again; a declared production scope
  that reports nothing opens a `scope_missing` finding. A repository the forge refuses
  never fails the sweep: the producer records one `:unknown` check for it the runner
  drops, and the other repositories still record.

  The job does nothing until a deployment enables it
  (`config :ash_enterprise, __MODULE__, enabled: true`) and names its repositories, the
  organization the evidence belongs to, and a token the forge will answer
  (`EVIDENCE_GITHUB_TOKEN`, `config/runtime.exs`).
  """

  use Oban.Worker, queue: :default, max_attempts: 3, unique: [period: 3600]

  alias AshCompliance.Evidence.Producers.GithubBranchProtection
  alias AshCompliance.Evidence.Runner
  alias AshEnterprise.Compliance.GithubApi

  @doc "The criteria the package producer records evidence for."
  def evidence_controls, do: GithubBranchProtection.evidence_controls()

  @doc "The producer name every artifact and finding carries."
  def producer, do: GithubBranchProtection.producer()

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    config = Application.get_env(:ash_enterprise, __MODULE__) || []

    if config[:enabled] == true and config[:repositories] not in [nil, []] do
      run(config)
    else
      {:ok, :disabled}
    end
  end

  @doc """
  Collects the repository settings and records them through `AshCompliance.Evidence.Runner`
  for every organization, the way the freshness sweep enumerates them (one
  `:organization` names just that one, in tests).

  Returns `{:ok, [{scope, outcome}]}` — one entry per criterion and scope: `:ok` when
  every check the scope reported passed, `:compensated` when a declared compensating
  control holds, `:unknown` when nothing the scope reported counted, or the number of
  failed checks; or `{:error, reason}` when a run could not be recorded. The `:collect`
  option of earlier versions is gone: the recording path is the runner's.
  """
  @spec run(keyword()) :: {:ok, [{String.t(), term()}]} | {:error, term()}
  def run(config) do
    now = Keyword.get_lazy(config, :now, &DateTime.utc_now/0)
    production_scopes = Enum.map(config[:repositories] || [], &"github:#{&1}")

    organizations =
      case config[:organization] do
        nil -> Enum.map(AshEnterprise.Accounts.list_organizations!(authorize?: false), & &1.id)
        id -> [id]
      end

    organizations
    |> Enum.reduce_while({:ok, []}, fn org, {:ok, acc} ->
      case Runner.run(GithubBranchProtection, org,
             config: Keyword.put(config, :operations, GithubApi),
             production_scopes: production_scopes,
             now: now
           ) do
        {:ok, recorded} -> {:cont, {:ok, Enum.map(recorded, &{&1.scope, outcome(&1)}) ++ acc}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
    |> case do
      {:ok, recorded} -> {:ok, Enum.reverse(recorded)}
      error -> error
    end
  end

  defp outcome(%{failed: failed}) when failed > 0, do: failed
  defp outcome(%{compensated: compensated}) when compensated > 0, do: :compensated
  defp outcome(%{passed: 0}), do: :unknown
  defp outcome(_recorded), do: :ok
end

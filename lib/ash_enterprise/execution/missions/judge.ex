defmodule AshEnterprise.Execution.Missions.Judge do
  @moduledoc """
  The judged stage of a mission's done-condition (ADR 0089, section 3): a criterion with
  no `"observe"` and no journey is judged over the run's evidence by
  `AshAcceptance.AgentRun.Judged`, with the `ash_acceptance` judge this module loads.

  Off unless configured; off, a judged criterion is `insufficient` and a person decides,
  as before. `config/runtime.exs` turns it on with `AE_MISSION_JUDGE=1`:

      config :ash_enterprise, AshEnterprise.Execution.Missions.Judge,
        residency: :sub_processor,
        judge: [
          embedder: {AshAcceptance.Adapters.Voyage, ...},
          reranker: {AshAcceptance.Adapters.Voyage, ...},
          decider: {AshJudgments.Acceptance, profile: :mission_judge},
          verdicter: {AshJudgments.Acceptance, profile: :mission_judge},
          ledger: {AshJudgments.Acceptance.Ledger, resource: AshEnterprise.SystemOne.Judgment}
        ]

  `judge` is an `AshAcceptance.Judge` configuration. Its decide and verdict stages are
  `AshJudgments.Acceptance` over an `ash_judgments` profile, so the model, its host and
  its residency are the profile's, declared beside the other instruments.

  ## The ledger

  Every decision and verdict is recorded before it is used, in this application's
  judgment ledger (`AshEnterprise.SystemOne.Judgment`) through
  `AshJudgments.Acceptance.Ledger`: a row of family `ash_acceptance` in the mission's
  tenant, written by the system actor, beside every other observation. A row that
  cannot be written stops the cascade, and the criterion is `insufficient`.

  `residency` is the strictest residency class any component sends the run's evidence
  to. The tenant must be allowed it (`AshEnterprise.Zones.ResidencyPolicy`): a
  sub-processor needs the tenant's recorded opt-in, and none is allowed under
  `REQUIRE_IN_ZONE_MODELS`. Refused, the criterion is `insufficient` and nothing is sent.

  ## The verdict

  `AshAcceptance.AgentRun.Judged` is `met` or `not_met` only when a certified band table
  admits the model's answer. This application has none, so a judged criterion the model
  answers is `review`: a person decides. Unknown never passes.

  A judge that cannot load or ready (a component down, a canary failing), or that stops
  mid-cascade, is not an answer: the criterion is `insufficient` with the reason, and
  the run waits on a person. Nothing falls back to another model.

  The loaded, readied judge is kept per configuration (`:persistent_term`), so its
  canaries run once per VM, not once per criterion.
  """

  alias AshAcceptance.AgentRun.Judged
  alias AshAcceptance.Judge, as: AcceptanceJudge
  alias AshAgent.Mission.DoneCondition
  alias AshEnterprise.Accounts.Organization
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Zones.ResidencyPolicy

  @doc """
  The verdict of `criterion` over the run's evidence (`opts[:evidence]`, as the
  done-condition gathered it) in `opts[:tenant]`: what `AshAcceptance.AgentRun.Judged`
  returns (`{:ok, entry}` or `{:error, stop}`), or an `insufficient` entry when the judge
  is off, unavailable, refused for the tenant, or has no evidence.
  """
  @spec verdict(map(), keyword()) :: {:ok, map()} | {:error, Exception.t()} | map()
  def verdict(criterion, opts) do
    with {:ok, config} <- configured(),
         :ok <- allowed(config, opts[:tenant]),
         {:ok, record} <- evidence(opts[:evidence]),
         {:ok, judge} <- fetch(in_tenant(config[:judge], opts[:tenant])) do
      Judged.verdict(judge, criterion, [record], tree: record.tree)
    else
      :off -> DoneCondition.unjudged(criterion)
      {:insufficient, reason} -> insufficient(criterion, reason)
    end
  end

  defp configured do
    config = Application.get_env(:ash_enterprise, __MODULE__, [])
    if config[:judge], do: {:ok, config}, else: :off
  end

  defp allowed(config, tenant) do
    residency = config[:residency] || :sub_processor

    if ResidencyPolicy.allow?(tenant, residency, :mission_judge),
      do: :ok,
      else:
        {:insufficient,
         "the judge sends evidence to a #{residency} instrument, which this tenant does not allow"}
  end

  defp evidence({:ok, %AshAcceptance.AgentRun{} = record}), do: {:ok, record}
  defp evidence({:error, reason}), do: {:insufficient, "no evidence: #{describe(reason)}"}
  defp evidence(_none), do: {:insufficient, "no evidence to judge over"}

  # The ledger records in the mission's tenant, as the system actor: the ledger's
  # configuration is part of the judge, so a judge is loaded (and its canaries run) once
  # per tenant.
  defp in_tenant(config, tenant) do
    case config[:ledger] do
      {AshJudgments.Acceptance.Ledger, ledger} ->
        Keyword.put(
          config,
          :ledger,
          {AshJudgments.Acceptance.Ledger,
           Keyword.merge(ledger, tenant: tenant_id(tenant), actor: SystemActor.system())}
        )

      _other ->
        config
    end
  end

  defp tenant_id(%Organization{id: id}), do: id
  defp tenant_id(tenant), do: tenant

  defp fetch(config) do
    key = {__MODULE__, :erlang.phash2(config)}

    case :persistent_term.get(key, nil) do
      nil -> load(key, config)
      judge -> {:ok, judge}
    end
  end

  defp load(key, config) do
    with {:ok, judge} <- AcceptanceJudge.load(config),
         {:ok, judge} <- AcceptanceJudge.ready(judge) do
      :persistent_term.put(key, judge)
      {:ok, judge}
    else
      {:error, stop} -> {:insufficient, "the judge is unavailable: #{Exception.message(stop)}"}
    end
  end

  @doc "Forgets every loaded judge (a configuration change, tests)."
  @spec reset() :: :ok
  def reset do
    for {{__MODULE__, _} = key, _} <- :persistent_term.get(), do: :persistent_term.erase(key)
    :ok
  end

  defp insufficient(criterion, reason),
    do: %{"id" => criterion["id"], "verdict" => "insufficient", "reasons" => [reason]}

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(%{__exception__: true} = error), do: Exception.message(error)
  defp describe(reason), do: inspect(reason)
end

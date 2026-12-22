defmodule AshEnterprise.Lineage.AgentEmitter do
  @moduledoc """
  The agent runs' OpenLineage sink: the module `config :ash_agent, :open_lineage`
  names when `config :ash_enterprise, :agent_open_lineage` is true (off by default,
  matching the package's own switch, `AshAgent.OpenLineage`).

  Each event `AshAgent.OpenLineage` builds — structural names only: the run's id,
  the agent's key as the job, the run's recorded tool-call targets as datasets — goes
  to `AshEnterprise.Lineage.Transport`, so an agent run, delegated child run included,
  is a job run in the lineage store, on the Lineage app's Mermaid view and Cytoscape
  DAG, beside the platform's other lineage. The package also asks this module for a
  run's facets (`config :ash_agent, :open_lineage_run_facets`): a run under a mission
  carries one more structural name, a `mission` run facet whose `criteriaLock` is the
  digest the approval bound — a name, not data. The tenant is never in an event: an
  agent run's event carries no host metadata, so the store places it under the
  platform organization, as the recorder places any correlation that never sees a
  tenant.

  Never raises: a lineage failure must not take a run's write down with it — the
  package contains the emitter after the run's write commits, and the transport
  contains the store.
  """

  @mission_schema_url "https://openlineage.io/spec/facets/1-0-1/CustomFacet.json"

  @doc "Hands one built event to the host transport."
  @spec emit(AshAgent.OpenLineage.event()) :: :ok
  def emit(event), do: AshEnterprise.Lineage.Transport.send(event)

  @doc """
  The run facets the package merges under `run.facets`: a run under a mission
  names its bound criteria lock as the `mission` facet's `criteriaLock` digest;
  a run with no mission names none.
  """
  @spec run_facets(map()) :: map()
  def run_facets(%{criteria_lock: digest}) when is_binary(digest),
    do: %{"mission" => mission_facet(digest)}

  def run_facets(_run), do: %{}

  defp mission_facet(digest),
    do: %{
      "_producer" => AshAgent.OpenLineage.producer(),
      "_schemaURL" => @mission_schema_url,
      "criteriaLock" => digest
    }
end

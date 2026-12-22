defmodule AshEnterprise.Process.DefinitionLoader do
  @moduledoc """
  Loads the definition an instance is pinned to, wherever it lives.

  The seam `ash_bpmn` provides for exactly this application's shape. The engine's default
  reads a definition in the *instance's* tenant, which is right whenever a tenant runs its own
  processes and wrong the moment it runs a platform baseline: the instance is the tenant's and
  the definition is the platform organization's.

  Getting this wrong is quiet rather than loud, which is why the seam exists at all. The token
  claims, the loader finds nothing, and the process sits at its start node with no error
  anywhere — which is precisely how it presented before this module existed.

  ## `load/4` is a lookup, never a resolution

  The definition returned must be **the one the instance pinned**. Returning "the latest
  version of that key" instead would silently migrate a running instance onto a definition it
  was never verified against — the one failure the whole versioning design exists to prevent.

  ## `resolve/3` is the resolution, once, at start

  Choosing *which* definition a new instance runs happens once, in
  `AshEnterprise.Process.Resolver`, and `resolve/3` hands the engine that answer. So a start is
  `AshBpmn.start_instance(domain, process: key, ...)` with no `:definition`, and a call
  activity's child reaches the same definition the tenant runs. A key with no binding and no
  baseline is `:default`, so the engine runs what the tenant published itself.
  """

  @behaviour AshBpmn.DefinitionLoader

  require Ash.Query

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.Resolver

  @impl true
  def load(resource, definition_id, instance, scope) do
    # The instance's own tenant first: a tenant that has customized this process owns the
    # definition, and that is the common case once anyone has diverged.
    case read(resource, definition_id, Map.get(scope, :tenant)) do
      {:ok, definition} ->
        {:ok, definition}

      :not_found ->
        # Then the platform organization, which is where a baseline lives. The one legitimate
        # cross-tenant read in the design, and it goes through the named function rather than
        # a `tenant:` of this module's choosing.
        platform_fallback(resource, definition_id, instance)
    end
  end

  # The tenant's binding, else the platform's baseline. A key that has neither is not an error
  # here: it is `:default`, the engine's own answer, which is the latest definition the tenant
  # itself published. A start by key then names the key when nothing is published at all.
  @impl true
  def resolve(_resource, key, scope) do
    case Resolver.resolve(:process, key, scope.tenant) do
      {:error, {:no_published_baseline, :process, _key}} -> :default
      {:error, {:no_platform_organization, _key}} -> :default
      resolved -> resolved
    end
  end

  defp platform_fallback(resource, definition_id, instance) do
    case read(resource, definition_id, Resolver.platform_tenant()) do
      {:ok, definition} ->
        {:ok, definition}

      :not_found ->
        {:error,
         {:definition_not_found, definition_id,
          "not in the instance's tenant #{inspect(Map.get(instance, :organization_id))} " <>
            "nor in the platform organization"}}
    end
  end

  defp read(_resource, _definition_id, nil), do: :not_found

  defp read(resource, definition_id, tenant) do
    resource
    |> Ash.Query.for_read(:read)
    |> Ash.Query.filter(id == ^definition_id)
    |> Ash.read_one!(actor: SystemActor.process(), tenant: tenant)
    |> case do
      nil -> :not_found
      definition -> {:ok, definition}
    end
  rescue
    _ -> :not_found
  end
end

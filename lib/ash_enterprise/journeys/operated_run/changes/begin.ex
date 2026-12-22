defmodule AshEnterprise.Journeys.OperatedRun.Changes.Begin do
  @moduledoc """
  Begins an operated run (`AshEnterprise.Journeys.OperatedRun`): checks who may begin it and
  of what, activates the members a previous run deactivated, and records this deployment's
  clock, commit, personas and bindings. Every refusal is an error naming why, and writes
  nothing.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias AshEnterprise.Journeys.{OperatedRun, OperatedTenant}
  alias AshJourneys.Ir

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.before_action(changeset, &begin(&1, context.actor))
  end

  defp begin(changeset, actor) do
    tenant = changeset.to_tenant || changeset.tenant

    with {:ok, commit} <- commit(),
         :ok <- tenant(tenant),
         {:ok, journey} <- journey(changeset),
         {:ok, bound} <- OperatedTenant.bound(journey.ir, tenant),
         :ok <- administrator(actor, journey.ir, bound),
         {:ok, personas} <- personas(journey.ir, bound),
         :ok <- expire(tenant),
         :ok <- not_open(tenant),
         :ok <- activate(bound, actor, tenant) do
      Ash.Changeset.force_change_attributes(changeset, %{
        commit: commit,
        begun_at: DateTime.utc_now(),
        personas: personas,
        bindings: Map.new(bound, fn {binding, user} -> {binding, user.id} end)
      })
    else
      {:error, message} -> Ash.Changeset.add_error(changeset, message: message)
    end
  end

  defp commit do
    case Application.get_env(:ash_enterprise, :deployment_commit) do
      commit when is_binary(commit) and commit != "" ->
        {:ok, commit}

      _none ->
        {:error,
         "this deployment names no commit (DEPLOYMENT_COMMIT), so a run of it could not be " <>
           "tied to what it ran"}
    end
  end

  defp tenant(tenant) do
    if OperatedTenant.operated?(tenant),
      do: :ok,
      else:
        {:error,
         "operated runs are begun only in the operated tenant (#{OperatedTenant.slug()}), " <>
           "not in this one"}
  end

  defp journey(changeset) do
    id = Ash.Changeset.get_attribute(changeset, :journey)
    locale = Ash.Changeset.get_attribute(changeset, :locale)
    version = Ash.Changeset.get_attribute(changeset, :version)
    hash = Ash.Changeset.get_attribute(changeset, :declaration_hash)

    case Map.fetch(OperatedTenant.journeys(), id) do
      :error ->
        {:error,
         "journey #{id} is not one this deployment runs operated: it is not configured, or " <>
           "names no controls"}

      {:ok, %{ir: ir} = journey} ->
        cond do
          locale not in ir["locales"] ->
            {:error, "journey #{id} is not declared in locale #{locale}"}

          version != ir["version"] ->
            {:error, "journey #{id} is at version #{ir["version"]} here, not #{version}"}

          hash != Ir.hash(ir) ->
            {:error,
             "journey #{id} is declared here as #{String.slice(Ir.hash(ir), 0, 12)}, not " <>
               "#{String.slice(to_string(hash), 0, 12)}: the runner and this deployment run " <>
               "different declarations"}

          true ->
            {:ok, journey}
        end
    end
  end

  defp administrator(actor, ir, bound) do
    admin = Map.get(bound, OperatedTenant.admin_binding(ir))

    if admin && actor && Map.get(actor, :id) == admin.id,
      do: :ok,
      else:
        {:error,
         "an operated run is begun by the operated tenant's administrator persona only, " <>
           "with its own key"}
  end

  # Each persona of the journey is the binding of its world with its name.
  defp personas(ir, bound) do
    Enum.reduce_while(ir["personas"], {:ok, %{}}, fn %{"name" => name}, {:ok, acc} ->
      case Map.fetch(bound, name) do
        {:ok, user} ->
          {:cont, {:ok, Map.put(acc, name, user.id)}}

        :error ->
          {:halt, {:error, "persona #{name} is bound to no account by the journey's world"}}
      end
    end)
  end

  # A run left open after its window can never be finished: it is closed, so the one open
  # run the tenant may hold is a live one.
  defp expire(tenant) do
    OperatedRun
    |> Ash.Query.filter(is_nil(finished_at) and begun_at <= ^since())
    |> Ash.bulk_update(:expire, %{},
      tenant: tenant,
      authorize?: false,
      strategy: [:atomic, :stream],
      return_errors?: true
    )
    |> case do
      %{status: :success} -> :ok
      %{errors: errors} -> {:error, "an expired run could not be closed: #{inspect(errors)}"}
    end
  end

  # Every run acts on the tenant's same accounts, so another open run, of any journey or
  # locale, could be proven by this run's walk: one walk proves one run.
  defp not_open(tenant) do
    OperatedRun
    |> Ash.Query.filter(is_nil(finished_at) and begun_at > ^since())
    |> Ash.read_one(tenant: tenant, authorize?: false)
    |> case do
      {:ok, nil} ->
        :ok

      {:ok, open} ->
        {:error,
         "a run of #{open.journey} in #{open.locale} is still open in this tenant; one walk " <>
           "proves one run, so finish it, or begin again once " <>
           "#{OperatedRun.window_minutes()} minutes have passed since it began"}

      {:error, error} ->
        {:error, "the open runs could not be read: #{Exception.message(error)}"}
    end
  end

  defp since, do: DateTime.add(DateTime.utc_now(), -OperatedRun.window_minutes() * 60, :second)

  # A member a previous run deactivated is activated again, as the administrator, so every
  # run starts from the same people.
  defp activate(bound, actor, tenant) do
    bound
    |> Map.values()
    |> Enum.filter(&(&1.lifecycle_status == :inactive))
    |> Enum.reduce_while(:ok, fn user, :ok ->
      user
      |> Ash.Changeset.for_update(:activate, %{}, actor: actor, tenant: tenant)
      |> Ash.update()
      |> case do
        {:ok, _user} ->
          {:cont, :ok}

        {:error, error} ->
          {:halt,
           {:error,
            "#{user.email} could not be activated again for the run: " <>
              Exception.message(error)}}
      end
    end)
  end
end

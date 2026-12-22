defmodule AshEnterprise.Platform.Correlation do
  @moduledoc """
  A correlation id carried for the life of a request, and stamped onto every
  audit event it produces.

  ## Why this matters more than it looks

  An audit trail that records *what* changed but not *which changes happened
  together* cannot reconstruct an operation. One user action routinely writes
  several rows — assigning a role touches the assignment, and a business-unit
  reorganization touches a subtree — and after the fact those rows are
  indistinguishable from several unrelated actions that happened to be close in
  time.

  Dataverse solves this with `audit.transactionid`, documented as carrying *"the
  same GUID for all the audit rows generated in a single transaction"*. This is
  that, plus a `depth` counter borrowed from `plugintracelog` so nested action
  invocations can be told apart from sibling ones.

  ## Why the process dictionary

  The id has to reach `AshEvents` without every action, changeset and code
  interface call threading it explicitly — which would be the kind of
  cross-cutting noise this platform exists to avoid. It is set once per request
  by `AshEnterpriseWeb.Plugs.LoadActorContext` and read by the platform's global
  change.

  The tradeoff is real: process-dictionary state does not cross process
  boundaries, so work handed to a `Task` or an Oban job starts a *new*
  correlation id unless it is passed along deliberately. `with_correlation/2`
  exists for that. This is a genuine limitation rather than an oversight —
  propagating implicitly across processes is how you end up with one correlation
  id spanning an entire server lifetime.
  """

  @key :ash_enterprise_correlation
  @trigger_depth_key :ash_enterprise_trigger_depth

  @doc """
  The current correlation id, or nil. Unlike `id/0` this never generates one: the
  span processor reads it for every span, and minting there would give each
  background sweep a unique id that joins nothing.
  """
  def current do
    case Process.get(@key) do
      %{id: id} -> id
      _ -> nil
    end
  end

  @doc "Sets the current id, for restoring one carried across a process boundary."
  def put(id) when is_binary(id), do: Process.put(@key, %{id: id, depth: 0})

  @doc """
  The current correlation id, generating and storing one if absent.

  Generating on demand means code paths with no HTTP request — an Oban job, a
  mix task, a test — still produce correlated audit events rather than null ones.
  """
  def id do
    case Process.get(@key) do
      %{id: id} ->
        id

      _ ->
        id = Ash.UUID.generate()
        Process.put(@key, %{id: id, depth: 0})
        id
    end
  end

  @doc "How deeply nested the current action invocation is. Zero at the top."
  def depth do
    case Process.get(@key) do
      %{depth: depth} -> depth
      _ -> 0
    end
  end

  @doc """
  Runs `fun` under an explicit correlation id.

  Use this when handing work to another process — a `Task`, an Oban worker — so
  the audit events it writes join the originating operation instead of forming an
  orphaned group.
  """
  def with_correlation(id, fun) when is_binary(id) and is_function(fun, 0) do
    previous = Process.get(@key)
    Process.put(@key, %{id: id, depth: 0})

    try do
      fun.()
    after
      if previous, do: Process.put(@key, previous), else: Process.delete(@key)
    end
  end

  @doc """
  The trigger depth of the process step running in this process, or nil outside one.

  Not the nested-action `depth/0`. This is the hop count of the BPMN instance whose step is
  writing (`AshBpmn` starts an instance a trigger caused at the dispatch's depth), and the
  trigger sweep reads it back from the audit row (`metadata.trigger_depth`) to bound a
  process that writes the resource its own subscription watches.
  """
  def trigger_depth, do: Process.get(@trigger_depth_key)

  @doc """
  Runs `fun` with `depth` as the trigger depth stamped on every audit row it writes.

  `AshEnterprise.Process.ActionInvoker` wraps each service task in it. Restores the
  previous value afterwards, so a nested call cannot leak its depth to its caller.
  """
  def with_trigger_depth(depth, fun) when is_function(fun, 0) do
    previous = Process.get(@trigger_depth_key)

    if is_integer(depth), do: Process.put(@trigger_depth_key, depth)

    try do
      fun.()
    after
      if is_nil(previous),
        do: Process.delete(@trigger_depth_key),
        else: Process.put(@trigger_depth_key, previous)
    end
  end

  @doc "Starts a fresh correlation scope. Called once per request."
  def start_new do
    id = Ash.UUID.generate()
    Process.put(@key, %{id: id, depth: 0})
    id
  end

  @doc """
  The metadata stamped onto every audit event.

  `system_actor` is included here because a system actor cannot be persisted as
  a foreign key -- it is a compile-time constant, not a row -- so this is where
  its attribution actually lives. See `AshEnterprise.Platform.SystemActor`. The
  same holds for an automation principal: `automation_principal` names it and
  `on_behalf_of_id` the person it acted for. `trigger_depth` is present while a
  process step writes (`with_trigger_depth/2`).

  A recipe runner (ADR 0069) also names the dispatch, the audit event and the start grant
  the step ran under, as `recipe_dispatch_id`, `recipe_event_id` and `recipe_grant_id`:
  why the work ran, recorded beside who it ran for, and never a source of authority.
  """
  def audit_metadata(actor) do
    %{
      "correlation_id" => id(),
      "depth" => depth(),
      "system_actor" => system_actor_name(actor),
      # Present only while someone is acting on another user's behalf, which is
      # what makes it useful: `metadata ? 'impersonator_id'` is the query for
      # "show me every support access this month". See
      # `AshEnterprise.Security.Impersonation`.
      "impersonator_id" => AshPlatform.Attribution.operator_id(actor),
      # An automation principal (ADR 0043) is not a user row either, so its name lives
      # here, beside the person it acted for: "this principal, for this person".
      "automation_principal" => automation_name(actor),
      "on_behalf_of_id" => automation_for(actor),
      # Only while a process step is writing: the hop its instance is. See `trigger_depth/0`.
      "trigger_depth" => trigger_depth()
    }
    |> Map.merge(recipe(actor))
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  defp system_actor_name(%AshPlatform.SystemActor{} = actor),
    do: AshEnterprise.Platform.SystemActor.to_string(actor)

  defp system_actor_name(_), do: nil

  defp automation_name(%AshEnterprise.Platform.AutomationPrincipal{} = actor),
    do: AshEnterprise.Platform.AutomationPrincipal.to_string(actor)

  defp automation_name(_), do: nil

  defp automation_for(%AshEnterprise.Platform.AutomationPrincipal{id: id}), do: id
  defp automation_for(_), do: nil

  defp recipe(%AshEnterprise.Platform.AutomationPrincipal{recipe: %{} = recipe}) do
    %{
      "recipe_dispatch_id" => recipe[:dispatch_id],
      "recipe_event_id" => recipe[:event_id],
      "recipe_grant_id" => recipe[:grant_id]
    }
  end

  defp recipe(_actor), do: %{}
end

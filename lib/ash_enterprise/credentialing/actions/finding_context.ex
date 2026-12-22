defmodule AshEnterprise.Credentialing.Actions.FindingContext do
  @moduledoc """
  What a licence finding's action context says about the agent run that is writing it,
  decided here and only here (`AshEnterprise.Credentialing.Actions.RecordLicenceFinding`).

  The context is one of three things:

    * `:absent`: no agent data at all (`nil`, no `:ash_agent`, or an empty one), as when
      someone reads a document by hand. The finding is recorded with no lineage.
    * `{:valid, lineage}`: agent data that names an invocation, or a run, this tenant
      stores, and that the stored rows agree with. The lineage is what
      `AshAgent.Lineage.from_context/1` reads from it.
    * `{:malformed, reason}`: agent data that is present and wrong. The finding is
      refused, no lineage is guessed, and `reason` says why without repeating the context.

  The stored invocation is the source of truth: a context's run, step and tool call are
  the columns the executor read off that row,
  so they must equal the row's, in this tenant. The invocation's key is chosen by whoever requested it and is never parsed: a
  key that looks like a run's, with no stored run behind it, is malformed, and when a
  stored run and a key disagree the stored run wins.
  """

  alias AshEnterprise.Execution

  @type reason ::
          :not_a_map
          | :no_invocation_or_run
          | :invalid_invocation_id
          | :invalid_run_id
          | :key_without_run
          | :unknown_invocation
          | :unknown_run
          | :run_not_the_invocations

  @type t ::
          :absent | {:valid, AshAgent.Lineage.t()} | {:malformed, reason()} | {:error, term()}

  @doc "Classify `context` (an action's `context`) for `tenant`."
  @spec classify(term(), term()) :: t()
  def classify(nil, _tenant), do: :absent

  def classify(context, tenant) when is_map(context) do
    case Map.get(context, :ash_agent) do
      nil -> :absent
      empty when is_map(empty) and map_size(empty) == 0 -> :absent
      %{} = agent -> classify_agent(agent, tenant)
      _other -> {:malformed, :not_a_map}
    end
  end

  def classify(_other, _tenant), do: {:malformed, :not_a_map}

  @doc "A sentence for a reason, naming it without the context."
  @spec message(reason()) :: String.t()
  def message(reason) do
    "the agent context of this call is malformed (#{describe(reason)}); nothing was recorded"
  end

  defp describe(:not_a_map), do: "it is not a map"
  defp describe(:no_invocation_or_run), do: "it names neither an invocation nor a run"
  defp describe(:invalid_invocation_id), do: "its invocation id is not an id"
  defp describe(:invalid_run_id), do: "its run id is not an id"

  defp describe(:key_without_run),
    do: "its invocation key looks like a run's but no run is stored"

  defp describe(:unknown_invocation), do: "this tenant stores no such invocation"
  defp describe(:unknown_run), do: "this tenant stores no such run"
  defp describe(:run_not_the_invocations), do: "its run is not the one stored with the invocation"

  defp classify_agent(agent, tenant) do
    case verify(agent, tenant) do
      :ok -> lineage(agent)
      {:reason, reason} -> {:malformed, reason}
      {:error, error} -> {:error, error}
    end
  end

  # An invocation: its id, and the run, step and tool call the context carries, must be
  # the columns the tenant stores with it.
  defp verify(%{invocation_id: invocation_id} = agent, tenant) do
    with {:ok, id} <- uuid(invocation_id, :invalid_invocation_id),
         {:ok, run_id} <- optional_uuid(Map.get(agent, :run_id), :invalid_run_id),
         {:ok, stored} <- stored_invocation(id, tenant),
         :ok <- same_run(agent, run_id, stored) do
      stored_run(run_id, tenant)
    end
  end

  # A governed read the run makes directly: the run only.
  defp verify(%{run_id: run_id}, tenant) when not is_nil(run_id) do
    with {:ok, run_id} <- uuid(run_id, :invalid_run_id) do
      stored_run(run_id, tenant)
    end
  end

  defp verify(_agent, _tenant), do: {:reason, :no_invocation_or_run}

  # An invocation stored with no run names none: a key that claims one is no evidence.
  defp same_run(agent, run_id, stored) do
    claimed = {run_id, id(Map.get(agent, :step_seq)), id(Map.get(agent, :tool_call_id))}
    held = {stored.run_id, id(stored.step_seq), id(stored.tool_call_id)}

    cond do
      claimed != held ->
        {:reason, :run_not_the_invocations}

      is_nil(stored.run_id) and run_key?(Map.get(agent, :invocation_key)) ->
        {:reason, :key_without_run}

      true ->
        :ok
    end
  end

  defp run_key?("run:" <> _), do: true
  defp run_key?(_other), do: false

  defp id(value) when is_binary(value) or is_integer(value), do: to_string(value)
  defp id(_none), do: nil

  defp stored_invocation(id, tenant) do
    case Execution.list_invocations(
           authorize?: false,
           tenant: tenant,
           query: [filter: [id: id], limit: 1]
         ) do
      {:ok, [invocation]} -> {:ok, invocation}
      {:ok, []} -> {:reason, :unknown_invocation}
      {:error, error} -> {:error, error}
    end
  end

  defp stored_run(nil, _tenant), do: :ok

  defp stored_run(run_id, tenant) do
    case Execution.list_agent_runs(
           authorize?: false,
           tenant: tenant,
           query: [filter: [id: run_id], limit: 1]
         ) do
      {:ok, [_run]} -> :ok
      {:ok, []} -> {:reason, :unknown_run}
      {:error, error} -> {:error, error}
    end
  end

  defp optional_uuid(nil, _reason), do: {:ok, nil}
  defp optional_uuid(value, reason), do: uuid(value, reason)

  defp uuid(value, reason) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:reason, reason}
    end
  end

  defp uuid(_value, reason), do: {:reason, reason}

  # The lineage the stored columns give, in `AshAgent.Lineage`'s shape.
  defp lineage(agent) do
    case AshAgent.Lineage.from_context(%{ash_agent: agent}) do
      nil -> {:malformed, :no_invocation_or_run}
      lineage -> {:valid, lineage}
    end
  end
end

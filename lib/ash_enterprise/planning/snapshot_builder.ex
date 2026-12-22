defmodule AshEnterprise.Planning.SnapshotBuilder do
  @moduledoc """
  Prepares a `:pending` `AshEnterprise.Planning.Run` (ADR 0062) through the package loop
  (`AshPlanning.Loop.prepare/3`) with the run's model, `AshEnterprise.Planning.PersonalWeek`:

      SnapshotBuilder.prepare(run) :: {:ok, %Run{}} | {:error, term}

  A run that is not `:pending` is returned unchanged, so a retried job is idempotent. The
  write is `Run.prepare` as the `oban` machinery actor, the only way the axis moves.

  The loop reads the inputs through the model as of the knowledge cutoff (taken once, on the
  first attempt), pins the binding valid at the cutoff, which must agree with the run's model
  version on the model, checker and validator hashes, seals the references-and-hashes
  envelope (`AshOpenLineage.Snapshot`) into the problem payload and records the outcome:

    * `:prepared`: every input is a `:value`; the payload is sealed on the run and
      `Run.snapshot_digest` is the envelope's digest.
    * `:needs_input`: an input is `:unresolved` (a task with no estimate) or `:invalid` (a
      non-positive one); `unresolved_inputs` names each source and its reason code, never a
      value. The digest is recorded; there is no problem, so no solve starts.
    * `:preparation_failed`: the binding, the model version, the purpose, the decision or a
      read could not be resolved, or the binding was reviewed against another model
      (`definition_drift`); the reason code is in `stats["reason"]`.

  The payload's helpers live here too: `problem_payload/1` and `unseal/3` open what the run
  and its candidates seal.
  """

  alias AshEnterprise.Planning.{ModelVersion, PersonalWeek, Run}
  alias AshEnterprise.Platform.SystemActor

  @doc "The key the shipped requirements decision is published under."
  @spec decision_key() :: String.t()
  def decision_key, do: PersonalWeek.decision_key()

  @doc """
  Prepares a pending run. See the moduledoc.

  Option `:completeness` is the run's declared *scope* (the envelope's
  `authority.completeness`): `:authorized_subset` (default: the run reads only what
  authorization admits) or `:declared_complete` (an explicit declaration that the input set is
  the complete universe). It never reflects input resolution; that is each input's `status`.
  """
  @spec prepare(struct(), keyword()) :: {:ok, struct()} | {:error, term()}
  def prepare(run, opts \\ [])

  def prepare(%Run{preparation_status: :pending} = run, opts) do
    completeness = Keyword.get(opts, :completeness, :authorized_subset)

    unless completeness in [:authorized_subset, :declared_complete],
      do: raise(ArgumentError, "unknown completeness #{inspect(completeness)}")

    AshPlanning.Loop.prepare(run, PersonalWeek,
      actor: SystemActor.oban(),
      tenant: run.organization_id,
      model_version: model_version(run),
      binding: fn cutoff -> Run.resolve_binding(%{run | knowledge_cutoff: cutoff}) end,
      completeness: completeness
    )
  end

  def prepare(%Run{} = run, _opts), do: {:ok, run}

  defp model_version(run) do
    case Ash.get(ModelVersion, run.model_version_id,
           tenant: run.organization_id,
           authorize?: false
         ) do
      {:ok, version} -> version
      {:error, _} -> nil
    end
  end

  @doc "The run's decoded, unsealed problem payload (decimals as `Decimal`)."
  @spec problem_payload(struct()) :: {:ok, map()} | {:error, term()}
  def problem_payload(%Run{} = run) do
    case AshPlanning.Loop.payload(run, :problem_payload,
           unseal: &unseal(&1, &2, run.organization_id)
         ) do
      {:error, {:unreadable, _field}} -> {:error, :problem_payload_unreadable}
      other -> other
    end
  end

  @doc false
  # Opens a sealed attribute of `record`: `{:error, :shredded}` once its scope is gone.
  @spec unseal(struct(), atom(), String.t()) :: {:ok, binary()} | {:error, term()}
  def unseal(record, field, tenant) do
    case Ash.load(record, field, tenant: tenant, authorize?: false) do
      {:ok, loaded} ->
        case Map.get(loaded, field) do
          value when is_binary(value) -> {:ok, value}
          %AshEnterprise.Erasure.Shredded{} -> {:error, :shredded}
          nil -> {:error, :empty}
          _other -> {:error, :unreadable}
        end

      {:error, error} ->
        {:error, error}
    end
  end
end

defmodule AshEnterprise.Provenance.Explainers.ProviderWrite do
  @moduledoc """
  Where a value a provider wrote came from, down to the outbound call that returned it (ADR
  0078, section 4; ADR 0063): the explainer for `Credential.registry_reference`.

  The registry's activation answers with a reference, and the activation records it with the
  call's own id (`registry_call_id`, the `correlation_id` `AshOperations` puts on the call's
  telemetry and errors; `AshEnterprise.Credentialing.Changes.ActivateInRegistry` mints it).
  The answer names that call: a `was_generated_by` step whose activity is the call
  (`operation_call:<id>`) and whose summary names the provider and the operation as the
  resource declares them. The write that recorded the reference follows, as the audit
  explainer reports it (who, when, and the execution context the write was stamped with):
  the call and the write are two different things, and both are shown.

  What the registry's call and the write leave is asked of the generic explainers as the walk
  would ask them, in their order: the audit explainer, and the record columns when it does not
  answer with steps. A reader who may not read the audit log therefore still gets the call and
  the record's own columns, never the event.

  The id is a non-personal UUID. The reference is shown only as far as the field allows
  (`AshEnterprise.Provenance.Explainer.render_value/3`); nothing the provider said, and
  nothing sent to it (the licence number is a secured column), is in the answer.

  A credential with no call id (its reference was written before calls were identified, or
  by hand) passes, and the generic explainers answer with the write alone. A reader who may
  not read the field gets the generic answer's masking, never the call: a call id is not
  offered for a value the reader cannot see.
  """

  @behaviour AshEnterprise.Provenance.Explainer

  alias AshEnterprise.Credentialing.{Credential, RegistryApi}
  alias AshEnterprise.Provenance.Explainer
  alias AshEnterprise.Provenance.Explainers.{Audit, RecordColumns}
  alias AshProvenance.Step

  @operation :activate

  @impl true
  def explain(%{value: %Ash.ForbiddenField{}}, _ctx), do: :pass

  def explain(%{resource: Credential, field: :registry_reference, record: record} = subject, ctx) do
    with call_id when is_binary(call_id) <- Map.get(record, :registry_call_id),
         {:ok, call_id} <- Ecto.UUID.cast(call_id) do
      {:ok, answer(call_id, subject, ctx)}
    else
      _no_call_recorded -> :pass
    end
  end

  def explain(_subject, _ctx), do: :pass

  defp answer(call_id, subject, ctx) do
    write = recorded(subject, ctx)

    call =
      Step.new!(
        relation: :was_generated_by,
        entity: subject.address,
        activity: "operation_call:" <> call_id,
        execution_context: context_of(write),
        granularity: :value,
        value: Explainer.render_value(subject.resource, subject.field, subject.value),
        summary: "returned by the " <> describe()
      )

    %{write | steps: [call | write.steps]}
  end

  # The provider and operation as the resource declares them, never a string kept here.
  defp describe do
    provider = AshOperations.Info.provider(RegistryApi)
    "#{provider} #{@operation} call"
  end

  # The context the recording write was stamped with, when the audit answer has a step for it.
  defp context_of(%{steps: steps}) do
    Enum.find_value(steps, fn
      %Step{relation: :was_generated_by, execution_context: context} -> context
      _other -> nil
    end)
  end

  # What the generic explainers say of the write, in the walk's order: the first that answers
  # with steps ends it, and an answer of gaps alone leaves the next explainer to be asked.
  defp recorded(subject, ctx) do
    Enum.reduce_while([Audit, RecordColumns], empty(), &ask(&1, &2, subject, ctx))
  end

  defp ask(explainer, acc, subject, ctx) do
    case explainer.explain(subject, ctx) do
      :pass -> {:cont, acc}
      {:ok, answer} -> settle(merge(acc, answer), answer)
    end
  end

  defp settle(merged, %{steps: [], antecedents: []}), do: {:cont, merged}
  defp settle(merged, _answered_with_steps), do: {:halt, merged}

  defp merge(acc, answer) do
    %{
      steps: acc.steps ++ answer.steps,
      gaps: acc.gaps ++ List.wrap(answer.gaps),
      antecedents: acc.antecedents ++ answer.antecedents,
      correlation_ids: Map.merge(acc.correlation_ids, Map.get(answer, :correlation_ids, %{})),
      cache: Map.merge(acc.cache, Map.get(answer, :cache, %{}))
    }
  end

  defp empty, do: %{steps: [], gaps: [], antecedents: [], correlation_ids: %{}, cache: %{}}
end

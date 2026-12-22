defmodule AshEnterprise.SystemOne.BandTableRequest do
  @moduledoc """
  What an agent's request to certify a band table, or to revoke a certification, runs
  (`CalibrationRun.request_certification`, `BandTableCertification.request_revocation`):
  it finds the record the request is about from the family (and version) the caller
  names, then asks for the governed target through
  `AshEnterprise.Execution.Actions.RequestInvocation`, keyed to that record.

      run {AshEnterprise.SystemOne.BandTableRequest,
           subject: :run, target: :certify_and_publish, key: "certify", key_argument: :record_id}

  `subject: :run` reads the family's calibration run: the one `record_id` names, or,
  without one, the family's newest run whose proposed table no one has certified
  (`:awaiting_certification`). `subject: :certification` reads the certification in
  force for the family at `definition_version` (`:certified`). Both reads run as the
  caller, under their own grants, after the action's policies have passed; a record they
  cannot read is a record they cannot name.

  Each refusal is an `Ash.Error.Action.InvalidArgument` on the input it is about: a
  family no question declares (`family`), a run that does not exist or calibrated
  another family (`record_id`), a family with nothing awaiting certification
  (`family`), a version with no certification in force (`definition_version`).

  Only `record_id` reaches the target, so the request's arguments, and its idempotency
  digest, are the same whichever way the record was named. `reason`, the caller's own
  words for the person who decides, goes to the invocation as its reason
  (`reason_argument: :reason`), never to the target: no digest covers it, and a repeat
  request keeps the reason it was first made with. Nothing is certified or
  revoked here: the target runs once a person who may approve it does.
  """

  use Ash.Resource.Actions.Implementation

  require Ash.Query

  alias Ash.Error.Action.InvalidArgument
  alias AshEnterprise.Execution.Actions.RequestInvocation
  alias AshEnterprise.SystemOne.BandTableCertification
  alias AshEnterprise.SystemOne.CalibrationInput
  alias AshEnterprise.SystemOne.CalibrationRun

  @impl true
  def run(input, opts, context) do
    {subject, opts} = Keyword.pop!(opts, :subject)
    read_opts = context |> Ash.Context.to_opts() |> Keyword.take([:actor, :tenant, :authorize?])
    family = input.arguments.family

    with :ok <- declared_family(family),
         {:ok, record_id} <- resolve(subject, family, input.arguments, read_opts) do
      RequestInvocation.run(
        %{input | arguments: %{record_id: record_id, reason: Map.get(input.arguments, :reason)}},
        opts,
        context
      )
    end
  end

  defp declared_family(family) do
    if CalibrationInput.family_questions(family) == [] do
      refuse(:family, "no question family named #{inspect(family)} is declared")
    else
      :ok
    end
  end

  defp resolve(:run, family, arguments, opts),
    do: family_run(family, Map.get(arguments, :record_id), opts)

  defp resolve(:certification, family, %{definition_version: version}, opts),
    do: certification_in_force(family, version, opts)

  # The family's newest run whose proposed table no one has certified.
  defp family_run(family, nil, opts) do
    CalibrationRun
    |> Ash.Query.for_read(:awaiting_certification, %{}, opts)
    |> Ash.Query.filter(family == ^family)
    |> Ash.Query.sort(finished_at: :desc, id: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one()
    |> case do
      {:ok, %{id: id}} ->
        {:ok, id}

      {:ok, nil} ->
        refuse(
          :family,
          "family #{inspect(family)} has no calibration run with a proposed band table awaiting certification"
        )

      error ->
        error
    end
  end

  defp family_run(family, id, opts) do
    case Ash.get(CalibrationRun, id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %{family: ^family}} ->
        {:ok, id}

      {:ok, %{family: other}} ->
        refuse(
          :record_id,
          "calibration run #{id} calibrated family #{inspect(other)}, not #{inspect(family)}"
        )

      {:ok, nil} ->
        refuse(:record_id, "no calibration run #{id}")

      error ->
        error
    end
  end

  defp certification_in_force(family, version, opts) do
    BandTableCertification
    |> Ash.Query.for_read(:certified, %{}, opts)
    |> Ash.Query.filter(family == ^family and definition_version == ^version)
    |> Ash.Query.sort(certified_at: :desc, id: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one()
    |> case do
      {:ok, %{id: id}} ->
        {:ok, id}

      {:ok, nil} ->
        refuse(
          :definition_version,
          "family #{inspect(family)} has no band-table certification in force at version #{inspect(version)}"
        )

      error ->
        error
    end
  end

  defp refuse(field, message),
    do: {:error, InvalidArgument.exception(field: field, message: message)}
end

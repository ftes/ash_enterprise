defmodule AshEnterprise.Induction.Changes.ReviewedSubject do
  @moduledoc """
  Refuses an act on a candidate, or on a case, that is not in the walk the person can read.

  The walk is read as the person acting (`AshEnterprise.Induction.Reader`), so one they may
  not read is refused as that reader refuses it. The row names the walk in `run_ref`, or in
  the attribute of the `:walk` option; its `candidate_key` must be one of the walk's, and its
  `case_ref`, where it has one, too.

  With `refuted?: true` the candidate must also have a recorded refutation.

  It runs as a hook: a replay rebuilds the row from its event and reads no walk.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Induction.Reader
  alias AshEnterprise.SystemOne

  @impl true
  def change(changeset, opts, context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      space = Ash.Changeset.get_attribute(changeset, :space)
      run_ref = Ash.Changeset.get_attribute(changeset, opts[:walk] || :run_ref)
      key = Ash.Changeset.get_attribute(changeset, :candidate_key)

      reader = [actor: context.actor, tenant: changeset.tenant, authorize?: true]

      with {:ok, walk} <- Reader.walk(space, run_ref, reader),
           :ok <- candidate(walk, key),
           :ok <- case_of(walk, Ash.Changeset.get_attribute(changeset, :case_ref)),
           :ok <- refuted(walk, key, reader, opts[:refuted?]) do
        changeset
      else
        {:error, {field, message}} ->
          Ash.Changeset.add_error(changeset, field: field, message: message)

        {:error, error} ->
          Ash.Changeset.add_error(changeset, error)
      end
    end)
  end

  defp candidate(walk, key) do
    if Enum.any?(walk.candidates, &(&1.key == key)),
      do: :ok,
      else: {:error, {:candidate_key, "names a candidate the walk does not have"}}
  end

  defp case_of(_walk, nil), do: :ok

  defp case_of(walk, ref) do
    if Enum.any?(walk.cases, &(&1.ref == ref)),
      do: :ok,
      else: {:error, {:case_ref, "names a case the walk does not have"}}
  end

  defp refuted(walk, key, reader, true) do
    reader = Keyword.put(reader, :tenant, walk.tenant)

    with {:ok, refutations} <- SystemOne.induction_refutations_for_space(walk.space, reader) do
      if Enum.any?(refutations, &(&1.canonical_key == key)),
        do: :ok,
        else: {:error, {:candidate_key, "names a candidate with no recorded refutation"}}
    end
  end

  defp refuted(_walk, _key, _reader, _any), do: :ok
end

defmodule AshEnterprise.Execution.Changes.DigestFilePatch do
  @moduledoc """
  On `FilePatch.record`: takes the file's keyed digest (`AshEnterprise.Execution.DigestKey`,
  under the run's erasure scope) over what the row says about the change, before the patch is
  sealed (so it runs after `FromRunId` has set the scope and before `SealUnderScope` takes the
  patch argument away). A row whose scope has no live key is refused: nothing is recorded that cannot be
  digested, and nothing is digested under a guessed key.
  """

  use Ash.Resource.Change

  alias AshAgent.Digest
  alias AshEnterprise.Execution.DigestKey

  @impl true
  def change(changeset, _opts, _context), do: digest(changeset)

  @impl true
  def atomic(_changeset, _opts, _context), do: :ok

  defp digest(changeset) do
    scope_id = Ash.Changeset.get_attribute(changeset, :erasure_scope_id)

    case DigestKey.digest_key(%{erasure_scope_id: scope_id}) do
      {:ok, key} ->
        Ash.Changeset.force_change_attribute(
          changeset,
          :patch_digest,
          Digest.hmac_hex(key, body(changeset))
        )

      {:error, _no_key} ->
        Ash.Changeset.add_error(changeset,
          field: :erasure_scope_id,
          message: "has no live key to digest under"
        )
    end
  end

  defp text(patch) when is_binary(patch), do: patch
  defp text(_none), do: nil

  defp body(changeset) do
    get = &Ash.Changeset.get_attribute(changeset, &1)
    patch = changeset |> Ash.Changeset.get_argument(:patch) |> text()

    %{
      "path" => get.(:path),
      "from_path" => get.(:from_path),
      "change" => get.(:change),
      "additions" => get.(:additions),
      "deletions" => get.(:deletions),
      "too_large" => get.(:too_large),
      "before" => get.(:before_digest),
      "after" => get.(:after_digest),
      "patch" => patch && Digest.sha256_hex(patch)
    }
  end
end

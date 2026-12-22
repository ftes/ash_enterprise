defmodule AshEnterprise.SystemOne.GateProposal.Changes.CompileTable do
  @moduledoc """
  Propose-time gate for a mined gate table: the DMN XML must render through
  the package's own loader, the content hash is derived from the exact
  bytes that rendered, and the model's canonical key comes from the Space's
  own derivation — the rejection memory's key, so a re-proposed candidate
  and the table it was rejected as land on the same key. An artifact that
  does not render is refused here — never remembered broken and never
  discovered broken at landing.
  """

  use Ash.Resource.Change

  alias AshDecisions.Induction

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, &compile_and_key/1)
  end

  defp compile_and_key(changeset) do
    xml = Ash.Changeset.get_attribute(changeset, :xml)

    case Boxic.DMN.load_xml(xml) do
      {:ok, model} ->
        changeset
        |> Ash.Changeset.force_change_attribute(:content_hash, hash(xml))
        |> Ash.Changeset.force_change_attribute(
          :model_digest,
          Induction.Space.canonical_key(model)
        )

      {:error, error} ->
        Ash.Changeset.add_error(changeset,
          field: :xml,
          message: "the DMN XML does not render: #{inspect(error, limit: 30)}"
        )
    end
  end

  defp hash(xml), do: "sha256:" <> Base.encode16(:crypto.hash(:sha256, xml), case: :lower)
end

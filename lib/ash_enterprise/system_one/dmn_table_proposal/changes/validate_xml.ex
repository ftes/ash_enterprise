defmodule AshEnterprise.SystemOne.DmnTableProposal.Changes.ValidateXml do
  @moduledoc """
  Propose-time gate for an induced artifact: the DMN XML must render through
  the package's own loader, and the content hash is derived from the exact
  bytes that rendered. An artifact that does not render is refused here —
  never remembered broken and never discovered broken at activation.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, &validate_and_hash/1)
  end

  defp validate_and_hash(changeset) do
    xml = Ash.Changeset.get_attribute(changeset, :xml)

    case Boxic.DMN.load_xml(xml) do
      {:ok, _model} ->
        Ash.Changeset.force_change_attribute(changeset, :content_hash, hash(xml))

      {:error, error} ->
        Ash.Changeset.add_error(changeset,
          field: :xml,
          message: "the DMN XML does not render: #{inspect(error, limit: 30)}"
        )
    end
  end

  defp hash(xml), do: Base.encode16(:crypto.hash(:sha256, xml), case: :lower)
end

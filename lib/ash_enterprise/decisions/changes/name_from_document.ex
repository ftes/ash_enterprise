defmodule AshEnterprise.Decisions.Changes.NameFromDocument do
  @moduledoc """
  A decision definition created with its key for a name is named by its DMN document: the
  `name` of the document's `definitions` element ("Review route"), which the package's
  compiler keeps in the definition's `graph`. A page names a definition by its name, and a
  key such as `credentialing.review_route` is not words a person reads. A name of its own,
  or a document without one, is left as it is.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context),
    do: Ash.Changeset.before_action(changeset, &named/1)

  defp named(changeset) do
    key = Ash.Changeset.get_attribute(changeset, :key)

    with ^key <- Ash.Changeset.get_attribute(changeset, :name),
         %{"name" => name} when is_binary(name) <- Ash.Changeset.get_attribute(changeset, :graph),
         name = String.trim(name),
         true <- name != "" do
      Ash.Changeset.force_change_attribute(changeset, :name, name)
    else
      _named_or_no_document_name -> changeset
    end
  end
end

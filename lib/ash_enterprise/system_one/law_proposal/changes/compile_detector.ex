defmodule AshEnterprise.SystemOne.LawProposal.Changes.CompileDetector do
  @moduledoc """
  Propose-time gate for a mined detector: the regex source must compile,
  and the canonical key is derived from the detector spec — the same
  derivation the law-detector Space uses for a candidate's key, so what
  was reviewed is what would land. A detector that does not compile is
  refused, never remembered broken.
  """

  use Ash.Resource.Change

  alias AshAgentTools.Laws.Induction

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, &compile_and_key/1)
  end

  defp compile_and_key(changeset) do
    detector = Ash.Changeset.get_attribute(changeset, :detector)
    pattern = detector["pattern"] || detector[:pattern]

    case Induction.Space.compile(pattern) do
      {:ok, _regex} ->
        Ash.Changeset.force_change_attribute(
          changeset,
          :detector_digest,
          Induction.Space.canonical_key(stringify(detector))
        )

      {:error, reason} ->
        Ash.Changeset.add_error(changeset,
          field: :detector,
          message: "the detector pattern does not compile: #{inspect(reason, limit: 30)}"
        )
    end
  end

  # The canonical key travels through term_to_binary, so every value in the
  # spec must be a stable term: atom keys and an atom tier, string values.
  defp stringify(detector) do
    %{
      law_id: det(detector, "law_id") || det(detector, :law_id),
      kind: to_atom(det(detector, "kind") || det(detector, :kind) || :line),
      tier: to_atom(det(detector, "tier") || det(detector, :tier) || :likely),
      pattern: det(detector, "pattern") || det(detector, :pattern),
      paths: det(detector, "paths") || det(detector, :paths) || []
    }
  end

  defp det(map, key) when is_map(map), do: Map.get(map, key)
  defp det(_, _), do: nil

  defp to_atom(v) when is_atom(v), do: v
  defp to_atom(v), do: String.to_existing_atom(v)
end

defmodule AshEnterprise.Quality.Certification.Changes.Ingest do
  @moduledoc """
  `CertificationCandidate.ingest`: keeps a candidate only when it verifies
  (`AshAcceptance.Candidate.verify/1`) in format 2, whose atoms are checked against every
  criterion's evidence, and names a full commit SHA. After the insert, an older candidate
  of the same line still in review or signing is superseded, and the candidate's review
  items (`AshAcceptance.Review.items/1`) are written, each with the atoms it cites.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias AshAcceptance.{Candidate, Review}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Quality.{CertificationCandidate, CertificationReviewItem}

  @impl true
  def change(changeset, _opts, _context) do
    candidate = Ash.Changeset.get_argument(changeset, :candidate)

    case candidate(candidate) do
      {:ok, json} ->
        changeset
        |> Ash.Changeset.force_change_attributes(%{
          tree_commit: json["tree"]["commit"],
          tree_id: json["tree"]["id"],
          digest: json["digest"],
          content: json,
          summary: json["summary"] || %{},
          author_id: Ash.Changeset.get_argument(changeset, :author_id)
        })
        |> Ash.Changeset.after_action(&after_insert/2)

      {:error, reason} ->
        Ash.Changeset.add_error(changeset, field: :candidate, message: reason)
    end
  end

  defp candidate(%{} = candidate) do
    json = Review.json(candidate)

    cond do
      (json["format"] || 1) < 2 ->
        {:error, "a candidate to certify is format 2 or later: its atoms are carried"}

      not full_sha?(get_in(json, ["tree", "commit"])) ->
        {:error, "a candidate names the full commit SHA of the tree it certifies"}

      true ->
        case Candidate.verify(json) do
          :ok -> {:ok, json}
          {:error, reason} -> {:error, "the candidate does not verify: #{reason}"}
        end
    end
  end

  defp candidate(_other), do: {:error, "a candidate is its JSON data"}

  defp full_sha?(sha), do: is_binary(sha) and sha =~ ~r/\A[0-9a-f]{40}\z/

  defp after_insert(_changeset, candidate) do
    opts = [actor: SystemActor.oban(), tenant: candidate.organization_id]

    CertificationCandidate
    |> Ash.Query.filter(
      line == ^candidate.line and id != ^candidate.id and status in [:in_review, :signing]
    )
    |> Ash.read!(opts)
    |> Enum.each(&Ash.update!(&1, %{}, Keyword.put(opts, :action, :supersede)))

    atoms = candidate.content["atoms"] || %{}

    candidate.content
    |> Review.items()
    |> Enum.each(fn item ->
      CertificationReviewItem
      |> Ash.Changeset.for_create(:record, item_attributes(candidate, item, atoms), opts)
      |> Ash.create!()
    end)

    {:ok, candidate}
  end

  defp item_attributes(candidate, item, atoms) do
    cited =
      for id <- Enum.uniq((item["cited"] || []) ++ (item["shortlist"] || [])),
          atom = atoms[id],
          do: %{
            "id" => id,
            "cited" => id in (item["cited"] || []),
            "kind" => atom["kind"],
            "text" => atom["text"],
            "digest" => atom["digest"],
            "figure_sha256" => get_in(atom, ["figure", "file_sha256"])
          }

    %{
      candidate_id: candidate.id,
      item_key: item["id"],
      item_digest: item["digest"],
      criterion: item["criterion"],
      criterion_version: to_string(item["criterion_version"]),
      kind: item["kind"],
      observation: item["observation"],
      locale: item["locale"],
      claim: item["claim"],
      model_verdict: item["model_verdict"],
      band: item["band"] && to_string(item["band"]),
      model_reason: item["reason"],
      cited_atoms: cited,
      figure_sha256: Enum.find_value(cited, & &1["figure_sha256"])
    }
  end
end

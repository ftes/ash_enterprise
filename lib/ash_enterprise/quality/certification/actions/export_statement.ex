defmodule AshEnterprise.Quality.Certification.Actions.ExportStatement do
  @moduledoc """
  `CertificationCandidate.export_statement`: the in-toto statement of a signed
  certification, read as the caller, so a candidate the caller cannot read is not found.
  A candidate with no statement (not signed yet) is an error, not an empty statement.
  """

  use Ash.Resource.Actions.Implementation

  alias AshEnterprise.Quality.CertificationCandidate

  @impl true
  def run(input, _opts, context) do
    opts = Ash.Context.to_opts(context)

    case Ash.get(CertificationCandidate, input.arguments.record_id, opts) do
      {:ok, %{statement: %{} = statement}} ->
        {:ok, statement}

      {:ok, candidate} ->
        {:error, "the candidate is #{candidate.status}: it has no statement"}

      {:error, error} ->
        {:error, error}
    end
  end
end

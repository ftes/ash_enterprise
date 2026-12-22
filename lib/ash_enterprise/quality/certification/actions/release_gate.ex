defmodule AshEnterprise.Quality.Certification.Actions.ReleaseGate do
  @moduledoc """
  `CertificationCandidate.release_gate`: whether a deploy of `tree_commit` may go ahead
  (`AshEnterprise.Quality.Certification.release_gate/3`), in the caller's tenant.

  Returns `%{"passed" => true, ...summary}` or `%{"passed" => false, "problems" => [...]}`
  rather than an error, so a deploy script reads one shape; no certification, or a call
  with no tenant, does not pass.
  """

  use Ash.Resource.Actions.Implementation

  alias AshEnterprise.Quality.Certification

  @impl true
  def run(input, _opts, context) do
    tree_commit = input.arguments[:tree_commit]
    tree_id = input.arguments[:tree_id]

    case context.tenant && Certification.release_gate(tree_commit, tree_id, context.tenant) do
      {:ok, summary} ->
        {:ok, Map.merge(summary, %{"passed" => true, "problems" => []})}

      {:refused, problems} ->
        {:ok, %{"passed" => false, "tree" => tree_commit, "problems" => problems}}

      nil ->
        {:ok, %{"passed" => false, "tree" => tree_commit, "problems" => ["no tenant was named"]}}
    end
  end
end

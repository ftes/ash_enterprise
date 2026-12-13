defmodule AshEnterprise.Compliance.ReadScope do
  @moduledoc """
  Which organization's compliance rows an actor reads and writes: the one their
  `AshEnterprise.Security.ActorContext` was built for.

  Findings, evaluations, bundles, catalogs and the rest are `ash_compliance`'s resources.
  They carry an `organization_id` and no multitenancy, because a catalog or a rule set may
  belong to every organization (`organization_id` nil). Their one read policy asks this
  module (`config :ash_compliance, read_scope:`), so every authorized read is filtered to
  the actor's own rows and the shared ones: a page, a lookup by id, or any read added
  later.

  Writes ask it too (`write_scope:`, `AshCompliance.WriteScope`). A person creates and
  changes their own organization's rows, and never a shared one or another organization's,
  whoever calls the action and from where. This application's own writes (the seeds, the
  projectors and the workers) name `authorize?: false`.

  A system actor reads and writes every organization's, as it does on this application's own
  resources. Nobody, a person of no organization, and the `ai` label, which carries no
  authority, read and write nothing.

  The scope says whose rows these are. Whether someone may look at compliance at all is
  the `:compliance` door (`AshEnterprise.Surfaces.Doors`), and no page, API or tool here
  offers one of these writes.

  Never queries for an actor whose context is attached, as every request's is.
  """

  @behaviour AshCompliance.ReadScope

  alias AshEnterprise.Security.ActorContext

  @impl true
  def organization(actor) do
    case ActorContext.for_actor(actor) do
      %{system?: true} -> :every
      %{organization_id: nil} -> :none
      %{organization_id: organization_id} -> {:ok, organization_id}
    end
  end
end

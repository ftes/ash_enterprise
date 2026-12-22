defmodule AshEnterprise.Security.Checks.UnplacedPeople do
  @moduledoc """
  The grant path to the people in no business unit: **the platform operator's alone.**

  A person signs up, or is provisioned, before anyone places them, and until then they
  belong to no organization. They are therefore nobody's to list, look up or change but the
  platform's: the operator reads them, changes them and places them in an organization's
  unit (`AshEnterprise.Accounts.User`'s `assign_to_business_unit`).

  The operator is who `AshEnterprise.Execution.Authority` names as one
  (`c:AshAgent.Approval.Authority.operator?/1`), as for an approval posture
  (`AshEnterprise.Security.Checks.PostureOperator`). Declared on `Accounts.User` with
  `extra_grants:`, so it only ever adds to the inherited union, and it adds only these rows.
  `AshEnterprise.Security.Checks.OwnTenantRow`, beside the union, is what keeps them from
  an organization's administrator, whose grant on users is `:global`.

  Never queries: the operator's grants are on the actor's precomputed context, and whether
  a person is placed is part of the filter.
  """

  use Ash.Policy.FilterCheck

  alias AshEnterprise.Execution.Authority

  require Ash.Expr
  import Ash.Expr, only: [expr: 1]

  @impl true
  def describe(_opts),
    do: "the person is in no business unit and the actor is the platform operator"

  @impl true
  def filter(actor, %{action: %{type: type}}, _opts) when type in [:read, :update] do
    if Authority.operator?(actor), do: expr(is_nil(owning_business_unit_id)), else: false
  end

  def filter(_actor, _authorizer, _opts), do: false
end

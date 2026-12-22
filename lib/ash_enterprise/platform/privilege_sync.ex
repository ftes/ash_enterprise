defmodule AshEnterprise.Platform.PrivilegeSync do
  @moduledoc """
  Keeps the privilege catalogue and every tenant's Administrator grants in step with the
  resources this build defines, at every boot (`AshPlatform.PrivilegeSync`).

  The catalogue is `Seeder.seed_privileges/0`; each tenant's grants are
  `Seeder.regrant_administrator_privileges/1`. Both are idempotent and diff-only: an
  up-to-date deployment pays a handful of reads. Only the Administrator role is widened,
  only with globally grantable, non-operator privileges, the rule
  `regrant_administrator_privileges/1` documents; every other role stays the tenant's to
  manage.

  Off in `:test` (`config :ash_enterprise, privilege_sync?: false`), where each test seeds
  what it needs inside its own sandbox.
  """

  use AshPlatform.PrivilegeSync

  require Ash.Query

  alias AshEnterprise.Accounts.Organization
  alias AshEnterprise.Platform.{Seeder, SystemActor}

  @impl true
  def sync_catalogue, do: Seeder.seed_privileges()

  # Every real tenant; the platform organization holds baselines and has no roles, so
  # there is nothing to regrant there.
  @impl true
  def tenants do
    platform = Seeder.platform_unique_name()

    Organization
    |> Ash.Query.filter(unique_name != ^platform or is_nil(unique_name))
    |> Ash.Query.select([:id])
    |> Ash.read!(actor: SystemActor.seed())
    |> Enum.map(& &1.id)
  end

  @impl true
  def regrant(tenant), do: Seeder.regrant_administrator_privileges(tenant)
end

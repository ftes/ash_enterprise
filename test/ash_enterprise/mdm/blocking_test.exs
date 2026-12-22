# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshEnterprise.Mdm.BlockingTest do
  @moduledoc """
  The name shortlist keeps the closest names, not the alphabetically first
  ones (ADR 0017).

  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: true

  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Mdm.Blocking
  alias AshEnterprise.Platform.Seeder

  setup do
    %{organization: org, user: admin} =
      Seeder.seed_tenant(
        name: "Mdm Blocking #{System.unique_integer([:positive])}",
        unique_name: "mdm-blocking-#{System.unique_integer([:positive])}",
        email: "admin-#{System.unique_integer([:positive])}@example.test"
      )

    %{org: org.id, admin: admin}
  end

  defp person!(org, admin, name) do
    Person
    |> Ash.Changeset.for_create(:upsert_from_source, %{
      name: name,
      email: "p#{System.unique_integer([:positive])}@example.com",
      owner_id: admin.id,
      owning_business_unit_id: admin.owning_business_unit_id
    })
    |> Ash.create!(tenant: org, authorize?: false)
  end

  defp shortlist(org, name) do
    Person
    |> Blocking.name_shortlist(name)
    |> Ash.read!(tenant: org, authorize?: false)
  end

  test "the same name is kept when more close names than the cut sort before it", ctx do
    for i <- 1..Blocking.limit(), do: person!(ctx.org, ctx.admin, "Abe#{i} Quillfeather")
    target = person!(ctx.org, ctx.admin, "Zed Quillfeather")

    found = shortlist(ctx.org, " zed QUILLFEATHER ")

    assert length(found) == Blocking.limit()
    assert hd(found).id == target.id
  end
end

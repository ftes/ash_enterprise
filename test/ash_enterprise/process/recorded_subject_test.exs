defmodule AshEnterprise.Process.RecordedSubjectTest do
  @moduledoc """
  A subject read back from its audit events (`AshEnterprise.Process.RecordedSubject`): from
  the hot log, the archive and the untenanted chain, and nothing the log does not say.
  """

  use AshEnterprise.DataCase, async: false

  import ExUnit.CaptureLog

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.Retention
  alias AshEnterprise.Process.RecordedSubject
  alias AshEnterprise.Repo
  alias AshEnterprise.Security.UserRole

  setup do
    %{org: Ash.UUID.generate(), id: Ash.UUID.generate(), user: Ash.UUID.generate()}
  end

  test "an extended assignment names its holder, also when the assignment is in the archive",
       %{org: org, id: id, user: user} do
    plant!(org, UserRole, id, "assign", %{"user_id" => user}, days_ago: 120)
    extended = %{"valid_until" => "2027-03-01T00:00:00.000000Z"}
    plant!(org, UserRole, id, "set_valid_until", extended, type: "update")
    assert {:ok, _steps} = Retention.archive()

    assert [[1]] =
             Repo.query!("SELECT count(*) FROM audit_events WHERE record_id = $1", [uuid(id)]).rows

    assert %UserRole{id: ^id, user_id: ^user, valid_until: %DateTime{year: 2027}} =
             load(UserRole, id, org)
  end

  test "an assignment written with no tenant is read, another tenant's is not",
       %{org: org, id: id, user: user} do
    plant!(nil, UserRole, id, "assign", %{"user_id" => user})
    assert %UserRole{user_id: ^user} = load(UserRole, id, org)

    other = Ash.UUID.generate()
    plant!(Ash.UUID.generate(), UserRole, other, "assign", %{"user_id" => user})
    assert capture_log(fn -> assert load(UserRole, other, org) == nil end) =~ other
  end

  test "an argument of an attribute's name, and a sensitive attribute, are not read",
       %{org: org, id: id, user: user} do
    plant!(org, UserRole, id, "set_valid_until", %{"user_id" => user}, type: "update")
    assert %UserRole{user_id: nil} = load(UserRole, id, org)

    plant!(org, User, id, "update", %{}, type: "update", changed: %{"email" => "a@example.test"})
    assert %User{email: nil} = load(User, id, org)
  end

  test "an instance about nothing has no subject", %{org: org} do
    assert load(nil, nil, org) == nil
  end

  defp load(resource, id, org) do
    type = resource && to_string(resource)
    RecordedSubject.load(%{tenant: org, instance: %{subject_type: type, subject_id: id}})
  end

  # An event as the log would hold it, where no action can be made to write it: dated in the
  # past, or in a chain of its own.
  defp plant!(org, resource, record_id, action, data, opts \\ []) do
    Repo.query!(
      "INSERT INTO audit_events (record_id, metadata, occurred_at, resource, action, action_type, " <>
        "data, changed_attributes) " <>
        "VALUES ($1, $2, now() - make_interval(days => $3), $4, $5, $6, $7, $8)",
      [
        uuid(record_id),
        if(org, do: %{"organization_id" => org}, else: %{}),
        Keyword.get(opts, :days_ago, 0),
        to_string(resource),
        action,
        Keyword.get(opts, :type, "create"),
        data,
        Keyword.get(opts, :changed, %{})
      ]
    )
  end

  defp uuid(value), do: Ecto.UUID.dump!(value)
end

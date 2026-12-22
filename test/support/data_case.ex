defmodule AshEnterprise.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use AshEnterprise.DataCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      alias AshEnterprise.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import AshEnterprise.DataCase
    end
  end

  setup tags do
    AshEnterprise.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(AshEnterprise.Repo, sandbox_options(tags))
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)

    if tags[:evidence], do: evidence_sandbox(tags)
  end

  # The sandbox disconnects an owner that has held its connection for longer than
  # `:ownership_timeout`, two minutes unless told otherwise, whatever the test's own
  # timeout is. Every query after that, the test's or a job's it drains, fails with
  # `DBConnection.OwnershipError`. A test given longer than two minutes keeps its
  # connection for as long as it may run.
  @ownership_timeout 120_000

  @doc """
  The options a test's sandbox owner starts with: shared unless the test is async, and
  owning its connection for as long as the test's `timeout` tag allows when that is
  longer than the sandbox's own two minutes.
  """
  @spec sandbox_options(map()) :: keyword()
  def sandbox_options(tags) do
    [shared: not tags[:async]] ++ ownership_timeout(tags[:timeout])
  end

  defp ownership_timeout(:infinity), do: [ownership_timeout: :infinity]

  defp ownership_timeout(timeout) when is_integer(timeout) and timeout > @ownership_timeout,
    do: [ownership_timeout: timeout]

  defp ownership_timeout(_timeout), do: []

  @doc """
  Gives the test a sandbox owner on the evidence store's repo (`AshEvidence.Repo`, the
  same database), as a test tagged `evidence: true` gets: one that ingests documents, such
  as the clinic's demo data (`AshEnterprise.Credentialing.DemoData`).
  """
  def evidence_sandbox(tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(AshEvidence.Repo, sandbox_options(tags))
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end

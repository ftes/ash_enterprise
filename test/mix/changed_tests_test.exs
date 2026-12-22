defmodule AshEnterprise.Mix.ChangedTestsTest do
  # Pure: no database, no application state.
  use ExUnit.Case, async: true

  # The script runs `main/1` on load unless told it is only being loaded.
  System.put_env("CHANGED_TESTS_LIB", "1")
  Code.require_file("scripts/changed-tests.exs")

  @all [
    "test/e2e/page_rail_test.exs",
    "test/playwright/invoice_test.exs",
    "test/ash_enterprise/billing/invoice_test.exs",
    "test/ash_enterprise/billing/invoice_line_test.exs",
    "test/ash_enterprise/reports/summary_test.exs",
    "test/ash_enterprise/unrelated_test.exs"
  ]

  @contents %{
    "test/e2e/page_rail_test.exs" => "alias AshEnterprise.Billing.Invoice",
    "test/playwright/invoice_test.exs" => "alias AshEnterprise.Billing.Invoice",
    "test/ash_enterprise/billing/invoice_test.exs" => "alias AshEnterprise.Billing.Invoice",
    "test/ash_enterprise/billing/invoice_line_test.exs" =>
      "AshEnterprise.Billing.InvoiceLine.new()",
    "test/ash_enterprise/reports/summary_test.exs" => "AshEnterprise.Billing.Invoice.total(x)",
    "test/ash_enterprise/unrelated_test.exs" => "assert true"
  }

  defp select(changed, sources, contents \\ @contents) do
    read = fn path ->
      case Map.fetch(sources, path) do
        {:ok, src} -> {:ok, src}
        :error -> {:error, :enoent}
      end
    end

    ChangedTests.select(changed, @all, contents, read)
  end

  test "a changed lib file selects its counterpart and every test naming its module, as a whole word" do
    {files, _notes} =
      select(
        ["lib/ash_enterprise/billing/invoice.ex"],
        %{
          "lib/ash_enterprise/billing/invoice.ex" =>
            "defmodule AshEnterprise.Billing.Invoice do\nend"
        }
      )

    # InvoiceLine mentions `AshEnterprise.Billing.InvoiceLine`, which is not the module that changed.
    assert files == [
             "test/ash_enterprise/billing/invoice_test.exs",
             "test/ash_enterprise/reports/summary_test.exs"
           ]
  end

  test "a module named by more tests than the limit is reported, not expanded" do
    many = for n <- 1..26, into: %{}, do: {"test/many_#{n}_test.exs", "AshEnterprise.Repo.all()"}
    all = Map.keys(many)

    {files, notes} =
      ChangedTests.select(
        ["lib/ash_enterprise/repo.ex"],
        all,
        many,
        fn _ -> {:ok, "defmodule AshEnterprise.Repo do\nend"} end
      )

    assert files == []
    assert Enum.any?(notes, &(&1 =~ "AshEnterprise.Repo is mentioned by 26 test files"))
  end

  test "a changed test file passes through, the browser tier does not, and unmapped changes are named" do
    {files, notes} =
      select(
        [
          "test/ash_enterprise/unrelated_test.exs",
          "test/e2e/page_rail_test.exs",
          "test/playwright/invoice_test.exs",
          "config/test.exs",
          "priv/repo/migrations/1_x.exs"
        ],
        %{}
      )

    assert files == ["test/ash_enterprise/unrelated_test.exs"]
    assert [note] = notes
    assert note =~ "config/test.exs"
    assert note =~ "CI decides"
  end

  test "a deleted lib file selects nothing and does not crash" do
    assert {[], []} = select(["lib/ash_enterprise/gone.ex"], %{})
  end
end

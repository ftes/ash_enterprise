defmodule AshBrowserTests.PendingJourneysTest do
  @moduledoc false
  # The generated suite for a pending journey: a test per locale, each skipped.
  use AshBrowserTests.Journeys,
    host: AshBrowserTests.Fixture.JourneyHost,
    journeys: [AshBrowserTests.Fixture.PendingJourneys],
    pseudo_locale: "en_XA",
    async: true
end

defmodule AshBrowserTests.JourneyPendingTest do
  @moduledoc false
  # A pending journey is never run: its generated tests are skipped with its
  # reason and blockers, the runner and operated mode refuse it, and it never
  # counts as documenting a surface.
  use ExUnit.Case, async: true

  alias AshBrowserTests.Fixture.Journeys, as: Passing
  alias AshBrowserTests.Fixture.OperatedHost
  alias AshBrowserTests.Fixture.PendingJourneys
  alias AshBrowserTests.Journeys
  alias AshBrowserTests.Journeys.Operated
  alias AshJourneys.Lock

  @reason "needs archiving in the fixture application"

  test "each generated test is skipped, with the reason and every blocker" do
    tests = AshBrowserTests.PendingJourneysTest.__ex_unit__().tests

    assert tests |> Enum.map(&to_string(&1.name)) |> Enum.sort() == [
             "test journey archive_a_widget (en)",
             "test journey archive_a_widget (en_XA, never approved)",
             "test journey archive_a_widget (fr)"
           ]

    for test <- tests do
      skip = test.tags.skip
      assert skip =~ "journey archive_a_widget is pending (#{@reason}); it waits for: "
      assert skip =~ ~s(step :archive: row action "widgets.archive": surface :widgets has no)
      assert skip =~ "step :find_it: :widget_archive is not a surface"
    end
  end

  test "each generated test keeps the declaration's tags beside the skip" do
    for test <- AshBrowserTests.PendingJourneysTest.__ex_unit__().tests do
      assert %{
               journey: :archive_a_widget,
               journey_ref: {PendingJourneys, :archive_a_widget, locale},
               locale: locale,
               "journey_purpose=docs": true,
               skip: "journey archive_a_widget is pending" <> _
             } = test.tags
    end
  end

  test "a journey that is not pending is not skipped" do
    assert Journeys.skip(Passing, :activate_a_widget) == false
  end

  test "the runner refuses to run one, even when the skip is lifted" do
    error =
      assert_raise ExUnit.AssertionError, fn ->
        Journeys.run!(
          AshBrowserTests.Fixture.JourneyHost,
          {PendingJourneys, :archive_a_widget, "en"},
          %{}
        )
      end

    assert error.message =~ "journey archive_a_widget is pending (#{@reason})"
  end

  test "operated mode refuses it before it asks the deployment anything", %{} do
    root = Path.join(System.tmp_dir!(), "pending-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)

    result =
      Operated.run(OperatedHost, "archive_a_widget", "en",
        base_url: "http://127.0.0.1:9",
        root: root,
        journeys: [PendingJourneys]
      )

    assert result.status == :errored
    assert result.manifest == nil

    assert result.reason ==
             "journey archive_a_widget is pending (#{@reason}); " <>
               "a pending journey is never run, approved or published"
  end

  test "it never documents a surface: it is unproven as :pending in each locale" do
    root = Path.join(System.tmp_dir!(), "pending-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)
    Lock.write!(%Lock{}, root)

    assert {:ok, %{documented: [], unproven: unproven}} =
             Journeys.proven([PendingJourneys], root)

    refusal =
      "pending (#{@reason}); a pending journey is never run, approved or published"

    assert unproven == [
             {"archive_a_widget", "en", :pending, [refusal]},
             {"archive_a_widget", "fr", :pending, [refusal]}
           ]
  end
end

defmodule AshBrowserTests.JourneyToursTest do
  @moduledoc false
  # The tour check (`tours: true`), in a real browser: each tour a reader could
  # be shown is played inside the run and must point at what the step acts on.
  # Tours exist only for proven journeys, so each test approves the journeys it
  # runs under a fresh project root first (`ApprovedRuns`). With `tours: :all`, a
  # journey the lock does not prove is checked on its declaration's tour.
  use AshBrowserTests.Case, async: true

  alias AshBrowserTests.Fixture.ApprovedRuns
  alias AshBrowserTests.Fixture.FormJourneys
  alias AshBrowserTests.Fixture.JourneyHost
  alias AshBrowserTests.Fixture.Journeys, as: Passing
  alias AshBrowserTests.Fixture.MoreJourneys
  alias AshBrowserTests.Fixture.TourJourneys
  alias AshBrowserTests.Journeys
  alias AshBrowserTests.Journeys.Tours
  alias AshJourneys.Manifest
  alias AshJourneys.Run

  @moduletag screenshot: false
  @moduletag timeout: 300_000

  @modules [Passing, FormJourneys, MoreJourneys, TourJourneys]

  # A project root whose lock proves `journeys` in English.
  defp proven(journeys) do
    root = ApprovedRuns.root()

    :ok =
      ApprovedRuns.approve!(root, @modules, "ci-#{System.unique_integer([:positive])}", journeys)

    root
  end

  defp run!(context, ref, root, tours) do
    Journeys.run!(JourneyHost, ref, Map.merge(context, %{tours: tours, journeys_root: root}))
  end

  defp dir(%Manifest{} = manifest),
    do: Run.candidate_dir(File.cwd!(), manifest.run_id, manifest.journey, manifest.locale)

  defp json_steps(manifest) do
    dir(manifest)
    |> Path.join("manifest.json")
    |> File.read!()
    |> Jason.decode!()
    |> Map.get("steps")
  end

  defp checked(manifest), do: Map.new(manifest.steps, &{&1.name, &1.tour_checked})

  # A run that fails raises with its message and the directory it wrote, and
  # its manifest records the failure.
  defp fails_with(context, ref, root, pattern, tours \\ true) do
    error = assert_raise ExUnit.AssertionError, fn -> run!(context, ref, root, tours) end
    assert error.message =~ pattern
    [_, dir] = Regex.run(~r/\(run manifest and figures in (.+)\)$/, error.message)
    {:ok, manifest} = Manifest.read(Path.join(dir, Manifest.file_name()))
    assert manifest.status == :failed
    manifest
  end

  describe "a proven journey, with tours: true" do
    @tag browser_context_opts: Journeys.framing("en")
    test "a row action: checked, and its figures are the ones taken without the check",
         context do
      root = proven(["remove_a_widget"])

      off = run!(context, {Passing, :remove_a_widget, "en"}, root, false)
      on = run!(context, {Passing, :remove_a_widget, "en"}, root, true)

      assert on.status == :passed
      assert checked(on) == %{"remove" => true}

      # Byte for byte, what a run without the check records: no key at all.
      assert checked(off) == %{"remove" => nil}
      refute Enum.any?(json_steps(off), &Map.has_key?(&1, "tour_checked"))
      assert Enum.all?(json_steps(on), &(&1["tour_checked"] == true))

      # The dialog left open by the step and the page after it: the same pixels.
      rasters = fn manifest ->
        for step <- manifest.steps,
            figure <- step.figures,
            do: {figure.name, figure.raster_sha256}
      end

      assert rasters.(on) == rasters.(off)
      assert length(rasters.(on)) == 2
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a step that acts on nothing is checked; another persona's step is not", context do
      root = proven(["activate_a_widget"])
      manifest = run!(context, {Passing, :activate_a_widget, "en"}, root, true)

      assert manifest.status == :passed
      # The viewer is the main persona and only looks; the admin's step has no tour.
      assert checked(manifest) == %{"viewer_sees_the_widgets" => true, "activate" => false}
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a form filled and walked, a search, and a row opened, are checked", context do
      root = proven(["fills_a_form_and_leaves", "find_and_rename_a_gadget"])

      filled = run!(context, {MoreJourneys, :fills_a_form_and_leaves, "en"}, root, true)
      assert filled.status == :passed
      assert checked(filled) == %{"fill" => true}

      found = run!(context, {FormJourneys, :find_and_rename_a_gadget, "en"}, root, true)
      assert found.status == :passed
      assert checked(found) == %{"find" => true, "rename" => true}
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a journey the lock does not prove has no tour: nothing is checked, nothing claimed",
         context do
      root = proven(["activate_a_widget"])
      manifest = run!(context, {Passing, :remove_a_widget, "en"}, root, true)

      assert manifest.status == :passed
      assert Enum.all?(json_steps(manifest), &(&1["tour_checked"] == false))
    end
  end

  describe "a journey the lock does not prove, with tours: :all" do
    @tag browser_context_opts: Journeys.framing("en")
    test "is checked on the tour its declaration gives, so the run that proves it checked it",
         context do
      root = proven(["activate_a_widget"])
      manifest = run!(context, {Passing, :remove_a_widget, "en"}, root, :all)

      assert manifest.status == :passed
      assert checked(manifest) == %{"remove" => true}
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "fails on a tour that does not point at what the step acts on", context do
      # Nothing is approved: with tours: true this run would check nothing.
      root = proven(["activate_a_widget"])

      manifest =
        fails_with(
          context,
          {MoreJourneys, :misses_a_search_box, "en"},
          root,
          ~r/tour of surface gadgets_without_search, at its step needs_it: the tour stopped .* names nothing on the page/,
          :all
        )

      assert [_start, needs_it, _after_it] = manifest.steps
      assert {needs_it.status, needs_it.tour_checked} == {:failed, false}
    end
  end

  describe "a tour that does not point at what the step acts on fails the step" do
    @tag browser_context_opts: Journeys.framing("en")
    test "its anchor removed from the page", context do
      root = proven(["misses_a_search_box"])

      manifest =
        fails_with(
          context,
          {MoreJourneys, :misses_a_search_box, "en"},
          root,
          ~r/tour of surface gadgets_without_search, at its step needs_it: the tour stopped .* names nothing on the page/
        )

      assert [start, needs_it, after_it] = manifest.steps
      assert {start.status, start.tour_checked} == {:passed, true}
      assert {needs_it.status, needs_it.tour_checked} == {:failed, false}
      assert {after_it.status, after_it.tour_checked} == {:skipped, false}
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "its anchor matching two elements", context do
      root = proven(["activate_where_an_anchor_is_doubled"])

      manifest =
        fails_with(
          context,
          {TourJourneys, :activate_where_an_anchor_is_doubled, "en"},
          root,
          ~r/the tour stopped before it showed the step: .* names more than one element/
        )

      assert [%{status: :failed, tour_checked: false}] = manifest.steps
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "an overlay that never starts", context do
      root = proven(["activate_where_no_tour_starts"])

      manifest =
        fails_with(
          context,
          {TourJourneys, :activate_where_no_tour_starts, "en"},
          root,
          ~r/the tour did not start: Driver.js drew no overlay/
        )

      assert [%{status: :failed, tour_checked: false}] = manifest.steps
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "its highlight on a different element than the one the step acts on", context do
      root = proven(["activate_where_the_anchors_are_swapped"])

      manifest =
        fails_with(
          context,
          {TourJourneys, :activate_where_the_anchors_are_swapped, "en"},
          root,
          ~r/the tour pointed at its anchor .* but the step acted on click on <button.*"Activate"/
        )

      assert [%{status: :failed, tour_checked: false}] = manifest.steps
    end
  end

  describe "what the check needs" do
    test "Driver.js beside the Playwright driver, and ash_a2ui's player, as scripts" do
      scripts = Tours.scripts!()
      assert scripts.driver =~ "this.driver.js="
      assert scripts.css =~ ".driver-popover"
      assert scripts.player =~ "return {playTour, resolveAnchor, hook: AshA2uiTour};"
      refute scripts.player =~ ~r/^\s*(import|export)\b/m
    end

    test "a lock that does not read is an error, never an empty set of tours" do
      root = ApprovedRuns.root()
      File.mkdir_p!(Path.dirname(AshJourneys.Lock.path(root)))
      File.write!(AshJourneys.Lock.path(root), "{not json")

      error = assert_raise ExUnit.AssertionError, fn -> Tours.load!(root) end
      assert error.message =~ "does not read, so which tours exist cannot be told"
    end
  end
end

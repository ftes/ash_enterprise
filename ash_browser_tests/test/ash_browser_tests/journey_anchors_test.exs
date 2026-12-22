defmodule AshBrowserTests.JourneyAnchorsTest do
  @moduledoc false
  # The step kinds that act through a manifest anchor, in a real browser over the
  # gizmos (`JourneyGizmosLive`): each records its anchor and proves its effect in
  # the step's evidence, and fails, naming why, when its control is absent, hidden
  # or disabled, when it changes nothing, or when what it should prove cannot be
  # read. A failure is never recorded as a pass.
  use AshBrowserTests.Case, async: true

  require Ash.Query

  alias AshBrowserTests.Fixture.AnchorJourneys
  alias AshBrowserTests.Fixture.Gizmo
  alias AshBrowserTests.Fixture.JourneyHost
  alias AshBrowserTests.Journeys
  alias AshJourneys.Manifest

  @moduletag screenshot: false
  @moduletag timeout: 300_000

  defp run!(context, journey),
    do:
      Journeys.run!(
        JourneyHost,
        {AnchorJourneys, journey, "en"},
        Map.put(context, :evidence, true)
      )

  # The manifest a run that raised left behind, and the error it raised.
  defp failed_run(context, journey) do
    error = assert_raise ExUnit.AssertionError, fn -> run!(context, journey) end
    [_, dir] = Regex.run(~r/\(run manifest and figures in (.+)\)$/, error.message)
    {:ok, manifest} = Manifest.read(Path.join(dir, Manifest.file_name()))
    {error.message, manifest}
  end

  defp gizmo_id(name) do
    Gizmo
    |> Ash.Query.filter(name == ^name)
    |> Ash.read_one!(authorize?: false)
    |> Map.fetch!(:id)
  end

  defp anchored(manifest) do
    for step <- manifest.steps,
        interaction <- step.interactions || [],
        Map.has_key?(interaction, "anchor"),
        do: {interaction["type"], interaction["anchor"], interaction["effect"]}
  end

  @tag browser_context_opts: Journeys.framing("en")
  test "each kind acts through its anchor and records what it changed", context do
    manifest = run!(context, :browse_the_gizmos)
    assert manifest.status == :passed
    alpha = to_string(gizmo_id("Alpha"))

    assert [
             {"tab", "gizmos.tab.archived", archived},
             {"tab", "gizmos.tab.current", current},
             {"select_card", "gizmos.card.open", card},
             {"sort", "gizmos.sort.name", sort},
             {"page", "gizmos.page", page},
             {"reveal", "gizmos.reveal.site", revealed},
             {"primary_action", "gizmos.primary_action", landed},
             {"back", "gizmos.history", restored}
           ] = anchored(manifest)

    assert archived == %{
             "kind" => "state",
             "path" => "/query/preset",
             "before" => "current",
             "after" => "archived"
           }

    assert %{"before" => "archived", "after" => "current"} = current

    assert card == %{
             "kind" => "state",
             "path" => "/query/filters",
             "before" => "{}",
             "after" => ~s({"status":["open"]})
           }

    assert sort == %{
             "kind" => "state",
             "path" => "/query/sort",
             "before" => ~s({"dir":"asc","field":"name"}),
             "after" => ~s({"dir":"desc","field":"name"})
           }

    assert page == %{"kind" => "state", "path" => "/query/page", "before" => "1", "after" => "2"}

    # Sorted down and on its second page, Alpha is the row the persona looks at.
    assert revealed == %{"kind" => "revealed", "after" => ~s(["Yard","Shed"])}

    assert %{"kind" => "landed", "after" => "/journey/gizmos/" <> ^alpha} = landed
    assert landed["before"] =~ ~r{^/journey/gizmos\?q}

    # The list comes back on its address, at the page, card and sort it was left.
    assert %{"kind" => "restored", "before" => left, "after" => left} = restored

    assert %{
             "path" => "/journey/gizmos?" <> _query,
             "query" => %{
               "filters" => %{"status" => ["open"]},
               "page" => 2,
               "preset" => "current",
               "sort" => %{"dir" => "desc", "field" => "name"}
             }
           } = Jason.decode!(left)
  end

  @tag browser_context_opts: Journeys.framing("en")
  test "a page step turns either way, each through its own control", context do
    manifest = run!(context, :pages_there_and_back)
    assert manifest.status == :passed

    assert [{"page", "gizmos.page", forward}, {"page", "gizmos.page", back}] = anchored(manifest)
    assert %{"path" => "/query/page", "before" => "1", "after" => "2"} = forward
    assert %{"path" => "/query/page", "before" => "2", "after" => "1"} = back
  end

  # The page left was reading in the test's one sandboxed connection. A read cut off while it
  # holds that connection takes it, and the world in it, away from the page gone back to.
  @tag browser_context_opts: Journeys.framing("en")
  test "back from a page still reading leaves the list its rows", context do
    manifest = run!(context, :goes_back_from_a_page_still_reading)

    assert manifest.status == :passed
    assert {"back", "gizmos.history", _restored} = manifest |> anchored() |> Enum.at(1)
  end

  # Each fails at its second step, naming the reason, and the third never runs.
  for {journey, message} <- [
        lacks_a_tab:
          ~s|tab "gizmos.tab.archived": its control [data-a2ui-tab="archived"] is absent|,
        hides_a_sort:
          ~s|sort "gizmos.sort.name" desc: its control | <>
            ~s|[data-a2ui-id="data_grid"] [data-a2ui-sort="name"] is hidden|,
        disables_a_card:
          ~s|select_card "gizmos.card.open": its control [data-a2ui-card="open"] is disabled|,
        sorts_to_no_effect:
          ~s|sort "gizmos.sort.name" desc: the click changed nothing: /query/sort stayed|,
        reveals_nothing: ~s|reveal "gizmos.reveal.site" on alpha: the click revealed nothing|,
        opens_nothing:
          ~s|primary_action "gizmos.primary_action" on alpha: the page did not land on record|,
        pages_past_the_last:
          ~s|page "gizmos.page" next: there is no next page from page 2: its control | <>
            ~s|[data-a2ui-pager="pagination"] [data-a2ui-page="next"] is disabled|,
        goes_back_to_no_list:
          ~s|back to :gizmos: the persona left no list of :gizmos to go back to|,
        comes_back_to_a_fresh_list: ~s|back to :gizmos_forgetful: the page came back as |,
        reads_two_surfaces: ~s|surface "gizmos" is bound 2 times on the page, not once|
      ] do
    @tag browser_context_opts: Journeys.framing("en")
    test "#{journey}: that step fails, naming why, and is never a pass", context do
      {message, manifest} = failed_run(context, unquote(journey))

      assert message =~ "step 02-needs_it (as admin): "
      assert message =~ unquote(message)
      assert manifest.status == :failed
      assert Enum.map(manifest.steps, & &1.status) == [:passed, :failed, :skipped]

      # The failed act is recorded as failed, with no effect.
      [needs_it] = Enum.filter(manifest.steps, &(&1.name == "needs_it"))
      failed = Enum.filter(needs_it.interactions || [], &(&1["status"] == "failed"))
      assert [%{} = act] = failed
      refute Map.has_key?(act, "effect")
    end
  end
end

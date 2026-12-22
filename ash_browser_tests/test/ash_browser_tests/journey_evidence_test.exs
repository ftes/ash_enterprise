defmodule AshBrowserTests.JourneyEvidenceTest do
  @moduledoc false
  # Evidence capture (`evidence: true`), in a real browser: what a run records of
  # each step it walked, what it records when it cannot take a value, and that a
  # run without it writes the manifest it always wrote.
  use AshBrowserTests.Case, async: true

  require Ash.Query

  alias AshBrowserTests.Fixture.EvidenceJourneys
  alias AshBrowserTests.Fixture.JourneyHost
  alias AshBrowserTests.Fixture.Journeys, as: Passing
  alias AshBrowserTests.Fixture.Seeded
  alias AshBrowserTests.Fixture.Widget
  alias AshBrowserTests.Journeys
  alias AshJourneys.Info
  alias AshJourneys.Ir
  alias AshJourneys.Manifest
  alias AshJourneys.RunEvidence

  @moduletag screenshot: false
  @moduletag timeout: 300_000

  @run_keys ~w(capture tree stack)
  @step_keys ~w(snapshot interactions expectations audit)

  defp run!(context, ref, extra \\ %{}),
    do: Journeys.run!(JourneyHost, ref, Map.merge(context, extra))

  defp dir(%Manifest{} = manifest),
    do:
      AshJourneys.Run.candidate_dir(
        File.cwd!(),
        manifest.run_id,
        manifest.journey,
        manifest.locale
      )

  defp bytes(manifest), do: File.read!(Path.join(dir(manifest), Manifest.file_name()))

  # The manifest a run that raised left behind.
  defp failed_run(context, ref, extra) do
    error = assert_raise ExUnit.AssertionError, fn -> run!(context, ref, extra) end
    [_, dir] = Regex.run(~r/\(run manifest and figures in (.+)\)$/, error.message)
    {:ok, manifest} = Manifest.read(Path.join(dir, Manifest.file_name()))
    manifest
  end

  defp step(manifest, name), do: Enum.find(manifest.steps, &(&1.name == name))

  # The index of each node of `type` in the step's body in the journey's IR.
  defp nodes(module, journey, step, type) do
    module
    |> Info.journey!(journey)
    |> Ir.build()
    |> Map.fetch!("steps")
    |> Enum.find(&(&1["name"] == step))
    |> Map.fetch!("body")
    |> Enum.with_index()
    |> Enum.flat_map(fn {node, index} -> if node["type"] == type, do: [index], else: [] end)
  end

  describe "without evidence: true" do
    @tag browser_context_opts: Journeys.framing("en")
    test "the manifest has none of the evidence keys, so it is the one it always was",
         context do
      manifest = run!(context, {Passing, :activate_a_widget, "en"})
      json = Jason.decode!(bytes(manifest))

      assert manifest.status == :passed
      for key <- @run_keys, do: refute(Map.has_key?(json, key), key)

      for step <- json["steps"] do
        for key <- @step_keys, do: refute(Map.has_key?(step, key), key)
        for figure <- step["figures"], do: refute(Map.has_key?(figure, "a11y"))
      end

      assert {manifest.capture, manifest.tree, manifest.stack} == {nil, nil, nil}
      assert Enum.all?(manifest.steps, &(&1.snapshot == nil and &1.interactions == nil))
    end
  end

  describe "evidence: true" do
    @tag browser_context_opts: Journeys.framing("en")
    test "records what each step did, checked and showed, redacted of its token",
         context do
      manifest =
        run!(context, {EvidenceJourneys, :activate_with_evidence, "en"}, %{
          evidence: true,
          audit_rows: true,
          stack: "stack-a"
        })

      raw = bytes(manifest)
      assert {:ok, _read} = Manifest.read(Path.join(dir(manifest), Manifest.file_name()))

      # Run: a seeded-world run, its checkout and its stack.
      assert manifest.status == :passed
      assert manifest.environment == :test
      assert manifest.capture == Manifest.capture_kinds()
      assert manifest.stack == "stack-a"
      assert Manifest.full_sha?(manifest.tree.commit)
      assert Manifest.full_sha?(manifest.tree.id)
      assert manifest.tree.commit == manifest.commit
      assert is_boolean(manifest.tree.clean)

      [widget] = Widget |> Ash.Query.filter(name == "Sprocket") |> Ash.read!(authorize?: false)
      widget_id = to_string(widget.id)

      activate = step(manifest, "activate")
      [open] = nodes(EvidenceJourneys, :activate_with_evidence, "activate", "open")
      [row_action] = nodes(EvidenceJourneys, :activate_with_evidence, "activate", "row_action")
      expects = nodes(EvidenceJourneys, :activate_with_evidence, "activate", "expect")

      assert activate.interactions == [
               %{
                 "node" => open,
                 "type" => "open",
                 "surface" => "widgets_evidence",
                 "status" => "performed"
               },
               %{
                 "node" => row_action,
                 "type" => "row_action",
                 "id" => "widgets.activate",
                 "surface" => "widgets_evidence",
                 "record" => widget_id,
                 "status" => "performed"
               }
             ]

      assert activate.expectations ==
               Enum.map(expects, &%{"node" => &1, "type" => "expect", "status" => "passed"})

      assert [audit] = activate.audit

      assert audit == %{
               "resource" => "AshBrowserTests.Fixture.Widget",
               "action" => "activate",
               "record" => widget_id,
               "status" => "measured",
               "rows" => ["audit-" <> widget_id]
             }

      # The surface region's text and data model, the token in each redacted.
      %{"url" => url, "a11y" => a11y, "data_model" => model} = activate.snapshot
      assert url == %{"status" => "measured", "path" => "/journey/widgets?evidence=1"}
      assert %{"status" => "measured", "region" => "surface", "text" => text} = a11y
      assert text =~ "Sprocket"
      assert text =~ "Session key: [redacted]"
      # aria-current, which Playwright's snapshot leaves out, added in its own
      # syntax: a light-DOM link, and one in a host's shadow root.
      assert text =~ ~s(link "All widgets" [current=page])
      assert text =~ ~s(link "3 Active" [current])
      refute text =~ ~s(link "Active widgets" [current)
      assert %{"status" => "measured", "surface_id" => "widgets", "value" => value} = model
      assert value["api_token"] == "[redacted]"
      assert value["note"] == "billing key [redacted]"
      assert [%{"name" => "Sprocket", "active" => true}] = value["widgets"]

      # Each figure's frame, as a reader hears it.
      [before, activated] = activate.figures
      assert %{"status" => "measured", "region" => "page", "text" => page} = before.a11y
      assert page =~ "[redacted]"
      assert %{"status" => "measured", "region" => "table", "text" => table} = activated.a11y
      assert table =~ "Sprocket"

      # A surface with no A2UI UI: the page's text, and no data model.
      looks = step(manifest, "viewer_looks")
      assert looks.snapshot["a11y"]["region"] == "page"
      assert looks.snapshot["data_model"]["status"] == "unmeasured"
      assert looks.snapshot["data_model"]["reason"] == "no_surface"
      assert looks.audit == []
      assert looks.expectations == []

      # No token reaches the stored bytes.
      refute raw =~ Seeded.jwt()
      refute raw =~ Seeded.api_key()

      # A reader takes it as evidence once its tree is clean and it is a first
      # attempt (this checkout may be neither).
      classified = RunEvidence.classify(manifest)
      assert Keyword.keys(classified.reasons) -- [:dirty_tree, :retried] == []

      clean = %{manifest | tree: %{manifest.tree | clean: true}, retries: 0}
      assert %{evidence?: true, steps: steps} = RunEvidence.classify(clean)
      assert Enum.map(steps, & &1.class) == [:evidence, :evidence]
      assert Enum.all?(Map.values(hd(steps).measured), &(&1 == :measured))
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a failed expectation is failed, the ones after it not run, and a skipped step has none",
         context do
      manifest =
        failed_run(context, {EvidenceJourneys, :fails_with_evidence, "en"}, %{evidence: true})

      [first, second, third] =
        nodes(EvidenceJourneys, :fails_with_evidence, "expects_too_soon", "expect")

      expects = step(manifest, "expects_too_soon")
      assert expects.status == :failed

      assert expects.expectations == [
               %{"node" => first, "type" => "expect", "status" => "passed"},
               %{"node" => second, "type" => "expect", "status" => "failed"},
               %{"node" => third, "type" => "expect", "status" => "not_run"}
             ]

      assert [%{"type" => "open", "status" => "performed"}] = expects.interactions
      assert expects.snapshot["a11y"]["status"] == "measured"

      never = step(manifest, "never_runs")
      assert never.status == :skipped

      assert {never.snapshot, never.interactions, never.expectations, never.audit} ==
               {nil, nil, nil, nil}

      %{steps: [ran, skipped]} = RunEvidence.classify(manifest)
      assert ran.class == :evidence
      assert skipped.class == :skipped
      assert Enum.all?(Map.values(skipped.measured), &(&1 == :absent))
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a data model over the bound is refused by name, never cut", context do
      manifest =
        run!(context, {EvidenceJourneys, :sees_a_huge_model, "en"}, %{evidence: true})

      %{"data_model" => model, "a11y" => a11y} = step(manifest, "look").snapshot
      assert %{"status" => "unmeasured", "reason" => "too_large"} = model
      refute Map.has_key?(model, "value")
      assert a11y["status"] == "measured"
      assert byte_size(bytes(manifest)) < Manifest.Measurement.max_bytes()
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a surface bound twice is not read, and not read from the page instead", context do
      manifest =
        run!(context, {EvidenceJourneys, :sees_a_surface_twice, "en"}, %{evidence: true})

      %{"a11y" => a11y, "data_model" => model, "url" => url} = step(manifest, "look").snapshot
      assert url["status"] == "measured"

      for missing <- [a11y, model] do
        assert %{"status" => "unmeasured", "reason" => "no_surface", "detail" => detail} = missing
        assert detail =~ "2 <a2ui-surface> elements"
      end
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "an A2UI surface whose element is not on the page, and a host that only asserts",
         context do
      manifest = run!(context, {Passing, :activate_a_widget, "en"}, %{evidence: true})

      activate = step(manifest, "activate")
      assert %{"status" => "unmeasured", "reason" => "no_surface"} = activate.snapshot["a11y"]

      assert %{"status" => "unmeasured", "reason" => "no_surface"} =
               activate.snapshot["data_model"]

      assert [%{"status" => "unmeasured", "reason" => "not_recorded", "action" => "activate"}] =
               activate.audit

      assert manifest.stack == nil
      refute Map.has_key?(Jason.decode!(bytes(manifest)), "stack")
    end
  end

  describe "runs that never capture" do
    test "an operated run, and a pseudo-locale run, record no evidence", context do
      claim = %{run_id: "never", prior: nil, earlier_attempts: 0}
      ref = {EvidenceJourneys, :sees_a_huge_model, "en"}

      for {mode, extra} <- [{:operated, %{}}, {:test, %{pseudo: true}}] do
        run =
          Journeys.new_run(
            JourneyHost,
            ref,
            Map.merge(context, Map.put(extra, :evidence, true)),
            mode
          )

        manifest = Journeys.manifest(run, claim, Journeys.skipped(run.journey))
        assert {manifest.capture, manifest.tree, manifest.stack} == {nil, nil, nil}
        assert manifest.environment == mode
      end
    end

    test "evidence: takes true or false" do
      assert_raise ArgumentError, ~r/:evidence is true or false/, fn ->
        Code.compile_quoted(
          quote do
            defmodule AshBrowserTests.JourneyEvidenceTest.Bad do
              use AshBrowserTests.Journeys, host: JourneyHost, journeys: [], evidence: :yes
            end
          end
        )
      end
    end
  end
end

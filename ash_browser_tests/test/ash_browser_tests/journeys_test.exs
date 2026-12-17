defmodule AshBrowserTests.JourneysTest do
  @moduledoc false
  # The generated suite: one test per journey and locale the fixture declares.
  use AshBrowserTests.Journeys,
    host: AshBrowserTests.Fixture.JourneyHost,
    journeys: [AshBrowserTests.Fixture.Journeys, AshBrowserTests.Fixture.FormJourneys],
    async: true
end

defmodule AshBrowserTests.JourneysRunTest do
  @moduledoc false
  # The runner itself, in a real browser: what a run writes, and how a journey
  # fails. These run the fixture's journeys by hand, beside the generated suite
  # above, so a journey runs twice at once in one VM and its two runs must land
  # in two directories.
  use AshBrowserTests.Case, async: true

  require Ash.Query

  alias AshBrowserTests.Figure
  alias AshBrowserTests.Fixture.FormJourneys
  alias AshBrowserTests.Fixture.Gadget
  alias AshBrowserTests.Fixture.JourneyHost
  alias AshBrowserTests.Fixture.Journeys, as: Passing
  alias AshBrowserTests.Fixture.MoreJourneys
  alias AshBrowserTests.Fixture.Widget
  alias AshBrowserTests.Journeys
  alias AshBrowserTests.Journeys.Candidates
  alias AshBrowserTests.Trace
  alias AshJourneys.Approval
  alias AshJourneys.Lock
  alias AshJourneys.Manifest
  alias AshJourneys.Raster
  alias AshJourneys.Run

  @moduletag screenshot: false
  @moduletag timeout: 180_000

  defp dir(%Manifest{} = manifest),
    do: Run.candidate_dir(File.cwd!(), manifest.run_id, manifest.journey, manifest.locale)

  defp approval_problems(manifest, modules) do
    {:ok, declared} = Lock.declared(modules)
    {:ok, lock} = Lock.read(Path.join(File.cwd!(), "tmp/no-lock"))

    candidate = %{
      journey: manifest.journey,
      locale: manifest.locale,
      dir: dir(manifest),
      manifest: manifest
    }

    Approval.check(candidate, declared, lock)
  end

  # The manifest a run that raised left behind.
  defp written(journey) do
    path =
      File.cwd!()
      |> Run.candidate_dir(Candidates.run_id(), Atom.to_string(journey), "en")
      |> Path.join(Manifest.file_name())

    {:ok, manifest} = Manifest.read(path)
    manifest
  end

  defp widget(name) do
    Widget |> Ash.Query.filter(name == ^name) |> Ash.read_one!(authorize?: false)
  end

  defp gadget(name) do
    Gadget |> Ash.Query.filter(name == ^name) |> Ash.read_one!(authorize?: false)
  end

  describe "a passing journey" do
    @tag browser_context_opts: Journeys.framing("en")
    test "two personas, two steps: an approvable manifest, one window per step", context do
      manifest = Journeys.run!(JourneyHost, {Passing, :activate_a_widget, "en"}, context)

      assert %Manifest{status: :passed, retries: 0, environment: :test, locale: "en"} = manifest
      assert manifest.browser.name == "chromium" and manifest.browser.version != ""
      assert [viewer, admin] = manifest.steps
      assert {viewer.actor, admin.actor} == {"viewer", "admin"}
      assert Enum.all?(manifest.steps, &(&1.status == :passed and &1.attempts == 1))

      # Each step's window ends where the next one's starts, and holds its spans.
      assert viewer.cursor.from <= viewer.cursor.to
      assert viewer.cursor.to == admin.cursor.from
      assert admin.cursor.from < admin.cursor.to
      assert viewer.span_ids != [] and admin.span_ids != []

      # The step that asked for its audit row asked for it by its correlation id,
      # its row action's action and record, and the time the step began.
      assert is_binary(admin.correlation_id)
      assert_received {:audit_asserted, id, acted}
      assert id == admin.correlation_id
      assert %{resource: Widget, action: :activate, since: %DateTime{}} = acted
      assert acted.record.id == widget("Sprocket").id
      refute_received {:audit_asserted, _, _}

      # What its pages say, as the run resolved it.
      assert manifest.texts["title"] == "Activate a widget"
      assert manifest.texts["activate.narration.1"] =~ "Choose "
      assert is_binary(manifest.texts["activate.ui.action"])

      assert [%{name: "widgets"}] = viewer.figures
      assert [figure] = admin.figures
      assert figure.file == "activate.activated.png"
      assert figure.settled
      assert %{x: _, y: _, width: width, height: height} = figure.highlight
      assert width > 0 and height > 0

      bytes = File.read!(Path.join(dir(manifest), figure.file))
      {:ok, raster} = Raster.decode(bytes)
      assert Raster.hash(raster) == figure.raster_sha256
      assert {raster.width, raster.height} == {figure.width, figure.height}

      assert widget("Sprocket").active
      assert approval_problems(manifest, [Passing]) == []

      # The fixture's host has no task/2 and its journeys expect no task: the
      # run records none, and its manifest writes no `tasks`, as before them.
      assert Enum.all?(manifest.steps, &(&1.tasks == []))
      json = dir(manifest) |> Path.join("manifest.json") |> File.read!() |> Jason.decode!()
      assert Enum.all?(json["steps"], &(not Map.has_key?(&1, "tasks")))
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a confirmation left open is captured, then confirmed", context do
      manifest = Journeys.run!(JourneyHost, {Passing, :remove_a_widget, "en"}, context)

      assert [%{status: :passed, figures: [confirm, removed]}] = manifest.steps
      assert {confirm.file, removed.file} == {"remove.confirm.png", "remove.removed.png"}
      assert confirm.width < removed.width
      assert widget("Gizmo") == nil
    end
  end

  describe "a journey that fails" do
    @tag browser_context_opts: Journeys.framing("en")
    test "stops at the failing step, names it, and records it", context do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(JourneyHost, {MoreJourneys, :stops_at_a_failing_step, "en"}, context)
        end

      assert error.message =~
               "journey stops_at_a_failing_step (en), step 01-expects_too_soon (as viewer): " <>
                 "expect record widget: active is false"

      manifest = written(:stops_at_a_failing_step)
      assert manifest.status == :failed
      assert [failed, skipped] = manifest.steps
      assert {failed.status, skipped.status} == {:failed, :skipped}
      assert failed.error =~ "active is false"
      # The step after it never ran: the widget was never activated.
      refute widget("Sprocket").active
    end

    # S2: the second step's action is real but leaves no span. Its expectation
    # must fail in that step: over the whole test, the first step's spans would
    # satisfy it.
    @tag browser_context_opts: Journeys.framing("en")
    test "a span lost in one step fails that step, not the next", %{test_key: key} = context do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(JourneyHost, {MoreJourneys, :loses_a_span, "en"}, context)
        end

      assert error.message =~ "step 02-activate_the_second (as admin)"

      manifest = written(:loses_a_span)
      assert Enum.map(manifest.steps, & &1.status) == [:passed, :failed, :skipped]
      assert widget("Untraced sprocket").active

      # What the cursor is for: the same expectation over the test's key passes.
      Trace.assert_chain(key, [Trace.handle_event(), Trace.ash_action(action: :activate)])
    end

    # A browser failure fails the step it was reported in, for every persona's
    # context, so the manifest never says passed for a test that fails at exit.
    @tag browser_context_opts: Journeys.framing("en")
    test "a console error fails the step it happened in", context do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(JourneyHost, {MoreJourneys, :meets_a_console_error, "en"}, context)
        end

      assert error.message =~
               "step 02-admin_opens_a_broken_page (as admin): persona admin: " <>
                 "the browser reported failures"

      assert error.message =~ "fixture console error"

      manifest = written(:meets_a_console_error)
      assert manifest.status == :failed
      assert Enum.map(manifest.steps, & &1.status) == [:passed, :failed]
      assert List.last(manifest.steps).error =~ "fixture console error"
      assert Enum.any?(approval_problems(manifest, [MoreJourneys]), &(&1 =~ "the run failed"))
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "an audit expectation with no row action in the step fails it", context do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(JourneyHost, {MoreJourneys, :audits_without_a_row_action, "en"}, context)
        end

      assert error.message =~ "step 01-viewer_looks (as viewer): expect audit:"
      assert written(:audits_without_a_row_action).status == :failed
    end

    test "a page that does not settle is not captured", %{conn: conn} do
      path = Path.join(["tmp", "settle", "#{System.unique_integer([:positive])}.png"])
      conn = Fluffy.visit(conn, "/busy")

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Figure.capture(conn, path, settle: [timeout: 1_000])
        end

      assert error.message =~ "did not settle within 1000ms"
      assert error.message =~ ~s("busy" => 1)
      refute File.exists?(path)
    end
  end

  # The runner seals a passed run's manifest when the test exits, after the last
  # step's check, and each capture's own exit check runs after that seal (exit
  # callbacks run last in, first out). A browser failure must never fail the test
  # while the manifest says passed. These deliver a page error to the first
  # persona's capture, the way the browser does, on either side of the seal.
  describe "a browser failure after the last step" do
    defp page_error(capture, text) do
      send(capture, {:playwright_event, RuntimeError.exception(text)})
      # The capture has handled it, if it is still recording.
      _ = :sys.get_state(capture)
      :ok
    end

    # The manifest this test's run left on disk: the run hands its directory over,
    # because another test may run the same journey at the same time.
    defp handover do
      {:ok, pid} = Agent.start(fn -> nil end)
      pid
    end

    defp left_behind(handover) do
      manifest = Agent.get(handover, & &1)
      Agent.stop(handover)
      {:ok, written} = Manifest.read(Path.join(dir(manifest), Manifest.file_name()))
      written
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "one that reaches a capture after the seal leaves the test and the manifest passed",
         context do
      capture = context.browser_failures
      run = handover()

      # Registered before the run: it runs after the seal and before the capture's
      # own check, the window the seal used to miss.
      on_exit(fn ->
        page_error(capture, "after the seal")
        assert left_behind(run).status == :passed
      end)

      manifest = Journeys.run!(JourneyHost, {Passing, :activate_a_widget, "en"}, context)
      assert manifest.status == :passed
      Agent.update(run, fn _ -> manifest end)
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "one that reaches a capture before the seal fails the manifest", context do
      capture = context.browser_failures
      run = handover()

      # Runs after the seal: the manifest it left, then the failure taken, so this
      # test can pass and say so.
      on_exit(fn ->
        manifest = left_behind(run)
        assert manifest.status == :failed
        assert List.last(manifest.steps).error =~ "after the last step"
        assert List.last(manifest.steps).error =~ "before the seal"
        assert [_] = AshBrowserTests.FailureCapture.take(capture, ~r/before the seal/)
      end)

      manifest = Journeys.run!(JourneyHost, {Passing, :activate_a_widget, "en"}, context)
      assert manifest.status == :passed
      Agent.update(run, fn _ -> manifest end)

      # Registered after the run: it runs before the seal.
      on_exit(fn -> page_error(capture, "before the seal") end)
    end
  end

  # The form kinds, against a surface that draws what its manifest names: a
  # stepped form, a search box its Apply control applies, rows with a primary action.
  describe "a form journey" do
    @tag browser_context_opts: Journeys.framing("en")
    test "a stepped form is filled, walked forward and back, submitted and bound", context do
      manifest =
        Journeys.run!(JourneyHost, {FormJourneys, :create_a_gadget_step_by_step, "en"}, context)

      assert %Manifest{status: :passed, retries: 0} = manifest
      assert [%{status: :passed, attempts: 1, figures: [figure]} = step] = manifest.steps

      created = gadget("Ratchet")
      assert {created.kind, created.note} == {:toy, "Clicks."}
      assert step.bound == %{"gadget" => created.id}

      # What its `expect shows:` found, so approval sees the check was made.
      assert step.shown == [%{"type" => "field", "in" => "form.create", "field" => "name"}]

      # The submit is what the step's audit expectation asked about: its action,
      # and the record the host found it created.
      assert_received {:audit_asserted, id, acted}
      assert id == step.correlation_id
      assert %{resource: Gadget, action: :create, since: %DateTime{}} = acted
      assert acted.record.id == created.id

      # Framed on the form: its last step, not the page.
      assert figure.file == "create.how.png"
      assert figure.settled and figure.width < 1280

      assert approval_problems(manifest, [FormJourneys]) == []
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a search applies, a row opens by its primary action, and its edit form saves",
         context do
      manifest =
        Journeys.run!(JourneyHost, {FormJourneys, :find_and_rename_a_gadget, "en"}, context)

      assert %Manifest{status: :passed, retries: 0} = manifest
      assert [find, rename] = manifest.steps
      assert [%{name: "found", highlight: %{height: height}}] = find.figures
      assert height > 0

      assert gadget("Sprocket") == nil
      renamed = gadget("Sprocket II")
      assert_received {:audit_asserted, _id, %{action: :update, record: %{id: id}}}
      assert id == renamed.id
      assert rename.bound == %{}

      assert approval_problems(manifest, [FormJourneys]) == []
    end
  end

  # One per step kind: the surface leaves out the anchor the second step needs
  # (`JourneyGadgetsLive`'s `?omit=`), so that step fails, naming it, and the
  # third never runs.
  describe "a form journey missing an anchor" do
    for {journey, message} <- [
          misses_a_field: ~s|fill "form.create": field :note ([data-a2ui-field="/form/note"])|,
          misses_a_next_control:
            ~s|next_step "form.create": the Next control of step "what": | <>
              ~s|nothing shown matches [data-a2ui-step="what.next"]|,
          misses_a_back_control:
            ~s|back "form.create": the Back control of step "how": | <>
              ~s|nothing shown matches [data-a2ui-step="how.back"]|,
          misses_a_submit_control:
            ~s|the submit control of form "form.create": | <>
              ~s|nothing shown matches [data-a2ui-action="submit_form"]|,
          misses_a_primary_action: ~s|the primary action of row "|,
          misses_a_search_box: ~s|search "gadgets" ([data-a2ui-field="/query/search"])|,
          misses_an_apply_control:
            ~s|the control that applies the search of "gadgets": | <>
              ~s|nothing shown matches [data-a2ui-apply=|,
          searches_a_table_that_never_reads:
            ~s|search "gadgets": the table did not read again for the search|
        ] do
      @tag browser_context_opts: Journeys.framing("en")
      test "#{journey}: that step fails, not a later one", context do
        error =
          assert_raise ExUnit.AssertionError, fn ->
            Journeys.run!(JourneyHost, {MoreJourneys, unquote(journey), "en"}, context)
          end

        assert error.message =~ "step 02-needs_it (as admin): "
        assert error.message =~ unquote(message)

        manifest = written(unquote(journey))
        assert Enum.map(manifest.steps, & &1.status) == [:passed, :failed, :skipped]
      end
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a value the server refuses fails the submit with the field's error", context do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(JourneyHost, {MoreJourneys, :is_refused_a_value, "en"}, context)
        end

      assert error.message =~
               ~s|step 02-create_it (as admin): submit "form.create": the server refused it: | <>
                 "name (Name): must start with a capital letter"

      manifest = written(:is_refused_a_value)
      assert Enum.map(manifest.steps, & &1.status) == [:passed, :failed, :skipped]
      assert gadget("ratchet") == nil
    end
  end

  describe "a retried run" do
    @tag browser_context_opts: Journeys.framing("en")
    test "counts the retry and the step's attempts, and is not approvable", context do
      first = Journeys.run!(JourneyHost, {MoreJourneys, :passes_on_a_retry, "en"}, context)
      assert first.retries == 0

      # The same run id, claimed by another VM: a re-run of the same run.
      File.write!(Path.join(dir(first), ".claim"), "another-vm")

      retried = Journeys.run!(JourneyHost, {MoreJourneys, :passes_on_a_retry, "en"}, context)

      assert retried.run_id == first.run_id
      assert retried.status == :passed
      assert retried.retries == 1
      assert [%{attempts: 2}] = retried.steps

      assert Enum.any?(approval_problems(retried, [MoreJourneys]), &(&1 =~ "retr"))
    end
  end
end

defmodule AshBrowserTests.Journeys.CandidatesTest do
  @moduledoc false
  use ExUnit.Case, async: true

  alias AshBrowserTests.Journeys.Candidates

  @tag :tmp_dir
  test "concurrent runs of one journey never share a directory", %{tmp_dir: root} do
    claims =
      1..8
      |> Task.async_stream(fn _n -> Candidates.claim!(root, "run", "a_journey", "en") end,
        max_concurrency: 8
      )
      |> Enum.map(fn {:ok, claim} -> claim end)

    assert claims |> Enum.map(& &1.dir) |> Enum.uniq() |> length() == 8

    assert claims |> Enum.map(& &1.run_id) |> Enum.sort() ==
             Enum.sort(["run" | Enum.map(2..8, &"run-#{&1}")])

    assert Enum.all?(claims, &(&1.prior == nil))
  end

  @tag :tmp_dir
  test "a claim left by another process is taken over as a retry", %{tmp_dir: root} do
    %{dir: dir} = Candidates.claim!(root, "run", "a_journey", "en")
    File.write!(Path.join(dir, ".claim"), "another-vm")
    File.write!(Path.join(dir, "step.figure.png"), "old")

    assert %{dir: ^dir, run_id: "run", prior: :unreadable} =
             Candidates.claim!(root, "run", "a_journey", "en")

    assert File.ls!(dir) == [".claim"]
  end

  @tag :tmp_dir
  test "a later attempt of the run counts the earlier ones, in a fresh directory", %{
    tmp_dir: root
  } do
    assert %{prior: nil, earlier_attempts: 0} = Candidates.claim!(root, "run", "a", "en", 1)
    assert %{prior: nil, earlier_attempts: 2} = Candidates.claim!(root, "other", "a", "en", 3)
  end

  test "without JOURNEYS_RUN_ID, every VM at one commit is one run" do
    {head, 0} = System.cmd("git", ["rev-parse", "--short=12", "HEAD"])
    assert Candidates.local_run_id() == "local-" <> String.trim(head)
  end
end

defmodule AshBrowserTests.Journeys.UntranslatedTest do
  @moduledoc false
  # The untranslated check in the pseudo-locale: which masks it skips (the
  # as-of region is read though pixels mask it) and what it calls English.
  use AshBrowserTests.Case, async: true

  alias AshBrowserTests.Fixture.JourneyHost
  alias AshBrowserTests.Journeys
  alias AshBrowserTests.Journeys.Untranslated

  @moduletag screenshot: false

  # A host with a mask other than the fixture's, and no `:as_of` clause.
  defmodule NoAsOfHost do
    @moduledoc false
    def mask(:clock), do: "#clock"
  end

  describe "the masks the check skips" do
    test "the as-of region is read, with or without a width" do
      assert Journeys.read_masks([:as_of], JourneyHost) == []
      assert Journeys.read_masks([{:as_of, width: "6rem"}], JourneyHost) == []
    end

    test "every other mask is skipped" do
      assert Journeys.read_masks([{:as_of, width: "6rem"}, :clock], __MODULE__.TwoMaskHost) ==
               ["#clock"]

      assert Journeys.read_masks([:clock], NoAsOfHost) == ["#clock"]
    end
  end

  defmodule TwoMaskHost do
    @moduledoc false
    def mask(:as_of), do: "#as-of"
    def mask(:clock), do: "#clock"
  end

  describe "the text the check reads, in a real page" do
    setup %{conn: conn} do
      conn = conn |> visit("/widgets") |> assert_connected()
      frame_id = AshBrowserTests.Settle.ids(conn).frame_id

      body = fn html ->
        {:ok, _} =
          Playwright.Frame.evaluate(
            frame_id,
            "(html) => { document.body.innerHTML = html }",
            html
          )

        conn
      end

      %{body: body}
    end

    defp english(conn, masks),
      do: conn |> Untranslated.texts(nil, masks) |> Untranslated.english([])

    test "an English label in the as-of region is reported", %{body: body} do
      conn = body.(~s(<p id="as-of">As of 16:48</p>))
      masks = Journeys.read_masks([{:as_of, width: "6rem"}], JourneyHost)

      assert english(conn, masks) == ["As of 16:48"]
    end

    test "a translated label there is not reported", %{body: body} do
      # The pseudo-locale accents every ASCII letter of a translated message.
      conn = body.(~s(<p id="as-of">Àú 16:48</p>))
      masks = Journeys.read_masks([{:as_of, width: "6rem"}], JourneyHost)

      assert english(conn, masks) == []
    end

    test "text inside another mask is skipped", %{body: body} do
      conn = body.(~s(<p id="clock">Server time</p><p id="as-of">Àú 16:48</p>))
      masks = Journeys.read_masks([{:as_of, width: "6rem"}, :clock], __MODULE__.TwoMaskHost)

      assert english(conn, masks) == []
      assert english(conn, []) == ["Server time"]
    end

    test "a time of day alone is never reported", %{body: body} do
      conn = body.(~s(<p id="as-of">16:48</p><p>09:05:33</p>))
      masks = Journeys.read_masks([:as_of], JourneyHost)

      assert english(conn, masks) == []
    end
  end
end

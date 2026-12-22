defmodule AshBrowserTests.JourneySpaTest do
  @moduledoc false
  # Journeys over a single-page app (`AshBrowserTests.Fixture.SpaApp`), in a real
  # browser: a boot gate, a cookie wait, in-app navigation, a bounded retry of a
  # load the network cut off, the failure snapshot of a step that stops, and a
  # session provider whose sessions expire during the run. Not async: the
  # provider's plan and the app's description are global to the suite.
  use AshBrowserTests.Case, async: false

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog

  alias AshBrowserTests.Fixture.SpaApp
  alias AshBrowserTests.Fixture.SpaHost
  alias AshBrowserTests.Fixture.SpaJourneys
  alias AshBrowserTests.Fixture.SpaSessions
  alias AshBrowserTests.Journeys
  alias AshJourneys.Approval
  alias AshJourneys.Lock
  alias AshJourneys.Manifest
  alias AshJourneys.Run
  alias AshJourneys.RunEvidence

  @moduletag screenshot: false
  @moduletag timeout: 180_000

  setup do
    on_exit(&SpaHost.reset_spa/0)
    :ok
  end

  defp dir(%Manifest{} = manifest),
    do: Run.candidate_dir(File.cwd!(), manifest.run_id, manifest.journey, manifest.locale)

  # The manifest a run that raised `error` wrote: a journey run twice in the
  # suite writes a second claim, so it is found where the error says.
  defp written(error) do
    [_, dir] = Regex.run(~r/\(run manifest and figures in (\S+)\)/, error.message)
    {:ok, manifest} = Manifest.read(Path.join(dir, Manifest.file_name()))
    manifest
  end

  defp approval_problems(manifest) do
    {:ok, declared} = Lock.declared([SpaJourneys])
    {:ok, lock} = Lock.read(Path.join(File.cwd!(), "tmp/no-lock"))

    candidate = %{
      journey: manifest.journey,
      locale: manifest.locale,
      dir: dir(manifest),
      manifest: manifest
    }

    Approval.check(candidate, declared, lock)
  end

  # Every value of every session the provider gave.
  defp secrets do
    Enum.flat_map(SpaSessions.given(), &[&1.token, &1.cookie])
  end

  defp refute_secrets(text, where) do
    for secret <- secrets(), do: refute(text =~ secret, "a session value is in #{where}")
  end

  defp assert_failure_recorded(manifest, step) do
    assert %{
             "screenshot" => %{"status" => "measured", "file" => file, "sha256" => sha256},
             "a11y" => %{"status" => "measured"},
             "url" => %{"status" => "measured"}
           } = step.failure

    bytes = File.read!(Path.join(dir(manifest), file))
    assert :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower) == sha256
    assert file == "#{step.label}.failure.png"
  end

  describe "a single-page app" do
    @tag browser_context_opts: Journeys.framing("en")
    test "boots once, waits for its cookie, and is walked inside the app", context do
      start_supervised!(SpaSessions.plan([60_000]))

      manifest = Journeys.run!(SpaHost, {SpaJourneys, :walks_the_spa, "en"}, context)

      assert manifest.status == :passed
      assert [opened, details] = manifest.steps
      assert opened.retries == [] and details.retries == []
      assert opened.failure == nil

      # The boot gate's request is the first step's; the second step reached the
      # details by a history push, so the app's shell was loaded once.
      assert Enum.any?(opened.requests, &(&1["route"] =~ "/api/me"))
      assert SpaApp.loads(SpaApp.find("Kettle")) == 1
      assert SpaSessions.asked() == 1

      assert Enum.map(RunEvidence.classify(manifest).steps, & &1.class) == [:evidence, :evidence]
      assert approval_problems(manifest) == []
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a load the network cut off is made again: the run passes but is flaky", context do
      start_supervised!(SpaSessions.plan([60_000]))

      stderr =
        capture_io(:stderr, fn ->
          manifest =
            Journeys.run!(
              SpaHost,
              {SpaJourneys, :walks_the_spa_over_a_broken_network, "en"},
              context
            )

          send(self(), {:manifest, manifest})
        end)

      assert_received {:manifest, manifest}
      assert manifest.status == :passed
      assert [%{status: :passed, retries: [retry]}] = manifest.steps
      assert %{"kind" => "navigation", "app" => "spa"} = retry
      assert SpaApp.loads(SpaApp.find("Teapot")) == 1

      # A pass that needed a retry is flaky, and is never evidence.
      evidence = RunEvidence.classify(manifest)
      assert [%{class: :flaky, retries: 1}] = evidence.steps
      refute evidence.evidence?
      assert Enum.any?(evidence.reasons, &match?({:flaky, _}, &1))
      assert Enum.any?(approval_problems(manifest), &(&1 =~ "flaky"))
      assert stderr =~ "retr"
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a load cut off past its retries errors the step", context do
      start_supervised!(SpaSessions.plan([60_000]))

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(SpaHost, {SpaJourneys, :walks_the_spa_over_a_dead_network, "en"}, context)
        end

      assert error.message =~ "app spa:"
      assert error.message =~ "after 1 retry"

      manifest = written(error)
      assert manifest.status == :errored
      assert [%{status: :errored, retries: [%{"kind" => "navigation"}]} = step] = manifest.steps
      assert step.failure["screenshot"]["status"] in ["measured", "unmeasured"]
      assert [%{class: :errored}] = RunEvidence.classify(manifest).steps
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a boot gate that never fires errors the step, with its failure snapshot", context do
      start_supervised!(SpaSessions.plan([60_000]))
      SpaHost.put_spa(%{boot: [anchor: {:item, "spa.title"}, within: 1_000]})

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(SpaHost, {SpaJourneys, :opens_an_app_that_never_boots, "en"}, context)
        end

      assert error.message =~ "app spa:"
      assert error.message =~ "the boot gate (anchor \"spa.title\" on item) did not fire"

      manifest = written(error)
      assert manifest.status == :errored
      assert [%{status: :errored, retries: [%{"kind" => "boot"}]} = step] = manifest.steps
      assert_failure_recorded(manifest, step)
      assert step.failure["a11y"]["text"] =~ "Loading"
      assert step.failure["url"]["path"] =~ "/items/"
    end
  end

  describe "a session provider" do
    @tag browser_context_opts: Journeys.framing("en"), har: true
    test "an expired session is asked for again, and no value of either is written",
         context do
      # The first session outlives the first step's cookie wait by nothing: it
      # has expired by the second step, which asks for a new one.
      start_supervised!(SpaSessions.plan([800, 60_000]))

      run = fn -> Journeys.run!(SpaHost, {SpaJourneys, :outlives_its_session, "en"}, context) end

      {stderr, log} =
        with_log(fn -> capture_io(:stderr, fn -> send(self(), {:manifest, run.()}) end) end)

      assert_received {:manifest, manifest}
      assert manifest.status == :passed
      assert SpaSessions.asked() == 2
      assert [_, _, _, _] = secrets()

      written = File.read!(Path.join(dir(manifest), Manifest.file_name()))
      har = File.read!(Path.join(dir(manifest), "requests.har"))

      refute_secrets(written, "the manifest")
      refute_secrets(har, "the HAR")
      refute_secrets(log, "the log")
      refute_secrets(stderr, "stderr")

      # The page asked a route that carries the token: the HAR keeps the route
      # and drops the value.
      assert har =~ "/api/seen/"
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a provider that fails to refresh errors the step it was asked for", context do
      start_supervised!(SpaSessions.plan([800, {:error, "minting refused"}]))

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(SpaHost, {SpaJourneys, :outlives_its_session, "en"}, context)
        end

      assert error.message =~ "the session provider"
      assert error.message =~ "minting refused"

      manifest = written(error)
      assert manifest.status == :errored
      assert [%{status: :passed}, %{status: :errored} = refreshed] = manifest.steps
      assert refreshed.failure != nil
      refute_secrets(File.read!(Path.join(dir(manifest), Manifest.file_name())), "the manifest")
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a provider that fails at the start errors the run, and no step passes", context do
      start_supervised!(SpaSessions.plan([{:error, "no session for this persona"}]))

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(SpaHost, {SpaJourneys, :walks_the_spa, "en"}, context)
        end

      assert error.message =~ "no session for this persona"

      manifest = written(error)
      assert manifest.status == :errored
      refute Enum.any?(manifest.steps, &(&1.status == :passed))
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a session that is already expired is never used", context do
      start_supervised!(SpaSessions.plan([-1_000]))

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(SpaHost, {SpaJourneys, :walks_the_spa, "en"}, context)
        end

      assert error.message =~ "an expired session is never used"
      refute Enum.any?(written(error).steps, &(&1.status == :passed))
    end

    @tag browser_context_opts: Journeys.framing("en")
    test "a step that fails on a page showing the session writes none of it", context do
      start_supervised!(SpaSessions.plan([60_000]))

      error =
        assert_raise ExUnit.AssertionError, fn ->
          Journeys.run!(SpaHost, {SpaJourneys, :reads_the_session_back, "en"}, context)
        end

      refute_secrets(error.message, "the error")

      manifest = written(error)
      assert [%{status: :failed} = step] = manifest.steps
      assert_failure_recorded(manifest, step)
      assert step.failure["a11y"]["text"] =~ "Session [redacted]"
      refute_secrets(File.read!(Path.join(dir(manifest), Manifest.file_name())), "the manifest")
    end
  end

  describe "a failure snapshot" do
    test "with no page records that there was none" do
      assert %{
               "screenshot" => %{"status" => "unmeasured", "reason" => "no_page"},
               "a11y" => %{"status" => "unmeasured", "reason" => "no_page"},
               "url" => %{"status" => "unmeasured", "reason" => "no_page"}
             } = AshBrowserTests.Journeys.FailureSnapshot.take(nil, nil, "01-step", [])
    end
  end
end

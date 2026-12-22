defmodule AshBrowserTests.OperatedTest do
  @moduledoc false
  # Operated mode against the fixture started as a deployment of its own: another
  # OS process with its own database and port, reached only by its base URL
  # (`AshBrowserTests.Fixture.OperatedServer`). Not async: the credentials file is
  # named by an environment variable, which is the whole VM's.
  use ExUnit.Case, async: false
  use Playwright.Test, trace: :off, screenshot: :off

  alias AshBrowserTests.Fixture.FormJourneys
  alias AshBrowserTests.Fixture.JourneyHost
  alias AshBrowserTests.Fixture.Journeys, as: Passing
  alias AshBrowserTests.Fixture.MoreJourneys
  alias AshBrowserTests.Fixture.OperatedHost
  alias AshBrowserTests.Fixture.OperatedServer
  alias AshBrowserTests.Journeys
  alias AshBrowserTests.Journeys.Operated
  alias AshJourneys.Lock
  alias AshJourneys.Manifest

  @moduletag timeout: 300_000

  @env "JOURNEYS_CREDENTIALS_FILE"
  @key "operated-api-token-6b1f0c"
  @accounts %{"viewer" => "viewer-password-41d2", "admin" => "admin-password-93ce"}
  @journeys [Passing, FormJourneys, MoreJourneys]

  setup_all do
    {peer, base_url} = OperatedServer.start!(@accounts, @key)
    on_exit(fn -> stop(peer) end)

    build = Journeys.browser_build(Playwright.Test.BrowserPool.browser())

    %{peer: peer, base_url: base_url, build: build}
  end

  setup %{build: build} = context do
    root = Path.join(System.tmp_dir!(), "operated-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    Lock.write!(%Lock{browser: context[:pinned] || build}, root)

    credentials =
      Path.join(root, "credentials.json")
      |> tap(&File.write!(&1, Jason.encode!(credentials(context[:key] || @key))))

    previous = System.get_env(@env)
    System.put_env(@env, credentials)

    on_exit(fn ->
      if previous, do: System.put_env(@env, previous), else: System.delete_env(@env)
      File.rm_rf!(root)
    end)

    %{root: root, credentials: credentials}
  end

  defp stop(peer) do
    :peer.stop(peer)
  catch
    :exit, _stopped -> :ok
  end

  defp credentials(key) do
    %{
      "key" => key,
      "personas" =>
        Map.new(@accounts, fn {user, password} ->
          {user, %{"user" => user, "password" => password}}
        end)
    }
  end

  defp run(context, journey, opts \\ []) do
    Operated.run(
      Keyword.get(opts, :host, OperatedHost),
      journey,
      Keyword.get(opts, :locale, "en"),
      base_url: Keyword.get(opts, :base_url, context.base_url),
      root: context.root,
      journeys: @journeys
    )
  end

  defp pngs(dir), do: Path.wildcard(Path.join(dir, "*.png"))

  defp no_secret!(text) do
    for secret <- [@key | Map.values(@accounts)], do: refute(text =~ secret)
  end

  describe "a run against a running deployment" do
    test "walks the journey there: begun and finished by the host, no figure, no trace",
         context do
      result = run(context, "activate_a_widget")

      assert %{status: :passed, reason: nil} = result
      assert result.note =~ ~r/^run .+, passed$/

      # The host began the run on the deployment, which bound the widget, and
      # finished it there with the manifest the runner wrote.
      assert_received {:operated_begin, begun, host_context}
      assert begun.journey == "activate_a_widget" and begun.locale == "en"
      assert begun.personas == [%{name: :viewer, role: :viewer}, %{name: :admin, role: :admin}]
      assert is_binary(begun.declaration_hash) and begun.version == 1
      assert host_context.base_url == context.base_url
      no_secret!(inspect(host_context))

      assert_received {:operated_finish, token, manifest}
      assert is_binary(token)
      assert manifest == result.manifest
      refute_received {:operated_begin, _, _}

      # The row action ran on the deployment's own record.
      assert_received {:operated_bound, %{widget: %{id: id}}}
      assert :peer.call(context.peer, OperatedServer, :widget, [id]).active

      assert %Manifest{environment: :operated, status: :passed, retries: 0} = manifest
      assert %DateTime{} = manifest.started_at
      assert %DateTime{} = manifest.finished_at
      assert DateTime.compare(manifest.started_at, manifest.finished_at) in [:lt, :eq]
      assert manifest.browser |> Map.take([:name, :version]) == context.build

      # What the browser cannot see is not recorded as seen.
      assert [viewer, admin] = manifest.steps

      for step <- [viewer, admin] do
        assert %{status: :passed, attempts: 1, figures: [], cursor: nil} = step
        assert step.correlation_id == nil and step.span_ids == []
      end

      assert pngs(result.dir) == []
      assert {:ok, written} = Manifest.read(Path.join(result.dir, Manifest.file_name()))
      assert Manifest.encode(written) == Manifest.encode(manifest)
    end

    test "a second attempt of the run is a retry", context do
      first = run(context, "remove_a_widget")
      assert %{status: :passed, manifest: %{retries: 0}} = first

      # The attempt before was another process's: the run id is the same.
      File.write!(Path.join(first.dir, ".claim"), "an earlier attempt")

      second = run(context, "remove_a_widget")
      assert second.dir == first.dir, inspect(second.reason)
      assert %{status: :passed, manifest: %{retries: 1, steps: [step]}} = second
      assert step.attempts == 2
      assert pngs(second.dir) == []
    end

    test "a step the browser disproves fails the run, and the deployment still gets it",
         context do
      result = run(context, "misses_a_field")

      assert result.status == :failed
      assert result.reason =~ "journey misses_a_field (en), step 02-needs_it (as admin): fill"
      assert_received {:operated_finish, _token, %Manifest{status: :failed} = manifest}
      assert Enum.map(manifest.steps, & &1.status) == [:passed, :failed, :skipped]
    end
  end

  describe "a run that reaches no verdict is :errored" do
    test "when the deployment does not answer, naming its URL", context do
      url = "http://127.0.0.1:#{AshBrowserTests.free_port()}"
      result = run(context, "activate_a_widget", base_url: url)

      assert %{status: :errored, manifest: nil, dir: nil} = result
      assert result.reason =~ "the deployment at #{url} does not answer"
      refute_received {:operated_begin, _, _}
    end

    test "when the base URL is not an http URL", context do
      result = run(context, "activate_a_widget", base_url: "ftp://example.test")
      assert %{status: :errored} = result
      assert result.reason =~ ~s(the base URL "ftp://example.test" is not an http or https URL)

      result = run(context, "activate_a_widget", base_url: "https://admin:#{@key}@example.test")
      assert %{status: :errored} = result
      assert result.reason =~ "the base URL carries credentials before its host"
      no_secret!(result.reason)
    end

    test "when the credentials variable is not set", context do
      System.delete_env(@env)
      result = run(context, "activate_a_widget")

      assert %{status: :errored} = result
      assert result.reason =~ "JOURNEYS_CREDENTIALS_FILE is not set"
      refute_received {:operated_begin, _, _}
    end

    test "when it names no file, naming the variable", context do
      missing = Path.join(context.root, "missing.json")
      System.put_env(@env, missing)
      result = run(context, "activate_a_widget")

      assert %{status: :errored} = result
      assert result.reason =~ "JOURNEYS_CREDENTIALS_FILE names #{missing}, which cannot be read"
    end

    test "when the file is not a JSON object, without quoting it", context do
      File.write!(context.credentials, ~s(key=#{@key}))
      result = run(context, "activate_a_widget")

      assert %{status: :errored} = result
      assert result.reason =~ "does not hold a JSON object"
      no_secret!(result.reason)
    end

    @tag key: "a-key-the-deployment-refuses"
    test "when the deployment refuses to begin, never quoting the key", context do
      result = run(context, "activate_a_widget")

      assert %{status: :errored, manifest: nil} = result

      assert result.reason ==
               "the deployment refused to begin the run: /operated/begin answered 403"

      assert_received {:operated_begin, _, _}
      refute_received {:operated_finish, _, _}
    end

    test "when the host implements no operated callbacks", context do
      result = run(context, "activate_a_widget", host: JourneyHost)

      assert %{status: :errored} = result

      assert result.reason =~
               "AshBrowserTests.Fixture.JourneyHost implements no operated_begin/3, " <>
                 "operated_sign_in/4, operated_finish/4"
    end

    test "when the journey or its locale is not declared", context do
      assert run(context, "no_such_journey").reason =~
               ~s(no configured module declares journey "no_such_journey")

      assert run(context, "activate_a_widget", locale: "fr").reason =~
               ~s(journey activate_a_widget is not declared in locale "fr")
    end

    @tag pinned: %{name: "chromium", version: "1.0.0.0"}
    test "when the browser is not the build the lock pins", context do
      result = run(context, "activate_a_widget")

      assert %{status: :errored} = result

      assert result.reason ==
               "the browser is chromium #{context.build.version}, but the lock pins " <>
                 "chromium 1.0.0.0; an operated run runs only on the pinned build"

      refute_received {:operated_begin, _, _}
    end

    test "when the lock pins no browser build", context do
      Lock.write!(%Lock{}, context.root)
      result = run(context, "activate_a_widget")
      assert result.reason =~ "pins no browser build"
    end

    test "when a persona cannot sign in, after the deployment began the run", context do
      wrong = credentials(@key) |> put_in(["personas", "admin", "password"], "not-the-password")
      File.write!(context.credentials, Jason.encode!(wrong))

      result = run(context, "activate_a_widget")

      assert %{status: :errored} = result
      assert result.reason =~ "before the first step: "
      assert result.reason =~ "persona admin did not sign in"
      refute result.reason =~ "not-the-password"
      no_secret!(result.reason)

      assert_received {:operated_finish, _token, %Manifest{status: :errored} = manifest}
      assert Enum.all?(manifest.steps, &(&1.status == :skipped))
      assert pngs(result.dir) == []
    end
  end

  describe "mix ash_browser_tests.operated exit codes" do
    alias Mix.Tasks.AshBrowserTests.Operated, as: Task

    @args ~w(--host AshBrowserTests.Fixture.JourneyHost --base-url http://x.test --journey j --locale en)

    defp exit_code(args, walk) do
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        send(self(), {:code, Task.execute(args, walk)})
      end)
      |> then(fn stderr ->
        assert_received {:code, code}
        {code, stderr}
      end)
    end

    defp ended(status),
      do: fn _host, _opts ->
        %{status: status, reason: nil, manifest: nil, dir: nil, note: nil}
      end

    test "passed is 0, failed is 1, errored is 2" do
      assert {0, _} = exit_code(@args, ended(:passed))
      assert {1, _} = exit_code(@args, ended(:failed))
      assert {2, _} = exit_code(@args, ended(:errored))
    end

    test "a raise, exit or throw after the run begins is 2 with a one-line reason" do
      for {walk, text} <- [
            {fn _, _ -> raise "boom\nsecond line" end, "boom"},
            {fn _, _ -> exit(:killed) end, "exited: :killed"},
            {fn _, _ -> throw(:oops) end, "threw: :oops"}
          ] do
        assert {2, stderr} = exit_code(@args, walk)
        assert stderr =~ "mix ash_browser_tests.operated errored: "
        assert stderr =~ text
        refute stderr =~ "second line"
        assert length(String.split(stderr, "\n", trim: true)) == 1
      end
    end

    test "bad options and a host this project does not compile are 2, not a crash" do
      walk = fn _, _ -> flunk("must not walk") end

      assert {2, stderr} = exit_code(~w(--host X --journey j --locale en), walk)
      assert stderr =~ "needs --base-url"

      assert {2, stderr} =
               exit_code(
                 ~w(--host No.Such.Host --base-url http://x.test --journey j --locale en),
                 walk
               )

      assert stderr =~ "--host No.Such.Host is not a module"
    end

    test "run/1 exits {:shutdown, 2} for a raise, and returns :ok for a pass" do
      capture = fn fun -> ExUnit.CaptureIO.capture_io(:stderr, fun) end

      capture.(fn ->
        assert {:shutdown, 2} = catch_exit(Task.run(~w(--host X)))
      end)
    end

    test "a deployment that never answers, a missing credentials file and an unreadable one are 2",
         %{} do
      System.put_env("JOURNEYS_CREDENTIALS_FILE", "/nonexistent/creds.json")
      on_exit(fn -> System.delete_env("JOURNEYS_CREDENTIALS_FILE") end)

      walk = fn host, opts ->
        AshBrowserTests.Journeys.Operated.run(host, opts[:journey], opts[:locale],
          base_url: opts[:base_url]
        )
      end

      assert {2, stderr} = exit_code(@args, walk)
      assert stderr != ""
    end
  end
end

if Code.ensure_loaded?(AshJourneys.Info) do
  defmodule Mix.Tasks.AshBrowserTests.Operated do
    @shortdoc "Walks one journey against a running deployment"

    @moduledoc """
    Walks one journey, in one locale, against a deployment that is already
    running, and hands the deployment the run (`AshBrowserTests.Journeys.Operated`).

        JOURNEYS_CREDENTIALS_FILE=/path/to/credentials.json \\
          MIX_ENV=test mix ash_browser_tests.operated \\
            --host MyAppWeb.E2E.JourneyHost \\
            --base-url https://app.example.test \\
            --journey revoke_a_leavers_access --locale en

    Options, all required:

      * `--host MODULE` - the host's `AshBrowserTests.Journeys.Host`, with its
        operated callbacks;
      * `--base-url URL` - the deployment;
      * `--journey ID` - a journey a module in `config :ash_journeys, journeys:
        [...]` declares;
      * `--locale LOCALE` - one of the locales it declares.

    It loads the project's configuration and code, and starts only what the
    walk needs: the browser driver, an HTTP client and ExUnit, in which the walk
    runs as a single test, since a browser session lives under a test's
    supervisor. No endpoint, repo, sandbox or world seed is started. Run it in
    the environment that compiles the host's module (`MIX_ENV=test` when it is
    in `test/support`).

    `JOURNEYS_RUN_ID` and `JOURNEYS_RUN_ATTEMPT` name the run as they do for the
    browser tier (`AshBrowserTests.Journeys.Candidates`): give each scheduled
    run an id of its own, or a second run at one commit is a retry of the
    first.

    It prints how the run ended and where its manifest is. The exit code:

      * 0 - the deployment recorded a pass;
      * 1 - the run reached the deployment's verdict and was judged failed (a
        recorded result, and the only 1);
      * 2 - no verdict: the run errored or the deployment refused it, or
        anything raised, exited or threw before or after the run began (no
        Playwright, bad options, a missing credentials file, an unreachable
        base URL). A one-line reason goes to stderr, and a run left open at the
        deployment is left for it to expire.
    """

    use Mix.Task

    alias AshBrowserTests.Journeys.Operated

    @requirements ["app.config"]
    @switches [host: :string, base_url: :string, journey: :string, locale: :string]
    @run_timeout 600_000

    @impl Mix.Task
    def run(args) do
      case execute(args, &walk/2) do
        0 -> :ok
        code -> exit({:shutdown, code})
      end
    end

    @doc false
    # The exit code for `args`, with `walk` run once the task has started what
    # the walk needs. Anything that escapes (a raise, an exit or a throw, before
    # or after the run begins) is an error with no verdict: 2, with a one-line
    # reason on stderr. A run the deployment took and judged failed is the only
    # 1. A run already open at the deployment is left for it to expire.
    @spec execute([String.t()], (module(), keyword() -> map())) :: 0 | 1 | 2
    def execute(args, walk) do
      opts = options!(args)
      host = host!(opts[:host])

      {:ok, _apps} = Application.ensure_all_started([:ex_unit, :req])
      start_playwright()

      result = walk.(host, opts)
      report(result, opts)

      case result.status do
        :passed -> 0
        :failed -> 1
        :errored -> 2
      end
    rescue
      error -> escaped(Exception.message(error))
    catch
      :exit, reason -> escaped("exited: " <> inspect(reason, limit: 5))
      :throw, value -> escaped("threw: " <> inspect(value, limit: 5))
    end

    defp start_playwright do
      {:ok, _} = Application.ensure_all_started(:playwright)
    end

    defp escaped(reason) do
      line = reason |> String.split("\n", trim: true) |> List.first("") |> String.trim()
      Mix.shell().error("mix ash_browser_tests.operated errored: " <> line)
      2
    end

    defp options!(args) do
      case OptionParser.parse(args, strict: @switches) do
        {opts, [], []} ->
          for key <- Keyword.keys(@switches), opts[key] in [nil, ""] do
            Mix.raise("mix ash_browser_tests.operated needs --#{dashed(key)}")
          end

          opts

        {_opts, rest, invalid} ->
          Mix.raise(
            "mix ash_browser_tests.operated takes --host, --base-url, --journey and " <>
              "--locale only, not #{inspect(rest ++ Enum.map(invalid, &elem(&1, 0)))}"
          )
      end
    end

    defp dashed(key), do: key |> Atom.to_string() |> String.replace("_", "-")

    defp host!(name) do
      host = Module.concat([name])

      if Code.ensure_loaded?(host),
        do: host,
        else: Mix.raise("--host #{name} is not a module this project compiles in #{Mix.env()}")
    end

    # The walk runs as the one test of a module made here, so the browser
    # sessions have a test supervisor. It hands its result back to this process.
    defp walk(host, opts) do
      ExUnit.start(autorun: false, formatters: [], timeout: @run_timeout)
      :persistent_term.put(__MODULE__, {self(), host, opts})

      Module.create(
        AshBrowserTests.Journeys.OperatedRun,
        quote do
          use ExUnit.Case
          use Playwright.Test, trace: :off, screenshot: :off

          test "operated run" do
            {caller, host, opts} = :persistent_term.get(unquote(__MODULE__))

            result =
              unquote(Operated).run(host, opts[:journey], opts[:locale],
                base_url: opts[:base_url]
              )

            send(caller, {unquote(__MODULE__), result})
          end
        end,
        Macro.Env.location(__ENV__)
      )

      _summary = ExUnit.run()

      receive do
        {__MODULE__, result} -> result
      after
        0 ->
          %{
            status: :errored,
            reason: "the run ended without an answer (it crashed or timed out)",
            manifest: nil,
            dir: nil,
            note: nil
          }
      end
    end

    defp report(result, opts) do
      Mix.shell().info(
        "journey #{opts[:journey]} (#{opts[:locale]}) against #{opts[:base_url]}: #{result.status}"
      )

      if result.reason, do: Mix.shell().error(result.reason)
      if result.note, do: Mix.shell().info("the deployment recorded: " <> result.note)

      if result.dir,
        do: Mix.shell().info("run manifest in #{Path.relative_to_cwd(result.dir)}")
    end
  end
end

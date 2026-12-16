if Code.ensure_loaded?(AshJourneys.Info) do
  defmodule AshBrowserTests.Journeys.Operated do
    # `Candidates` is defined only when `AshJourneys.Run` is loadable (see
    # candidates.ex); a host without journeys compiles this module against a
    # code path without it.
    @compile {:no_warn_undefined, [AshBrowserTests.Journeys.Candidates]}

    @moduledoc """
    Walks one journey, in one locale, against a deployment that is already
    running: operated mode. `mix ash_browser_tests.operated` runs it from the
    command line; `run/4` is the same thing for an ExUnit test.

    It starts no endpoint, checks out no sandbox and seeds no world. The
    deployment is the host's, reached at a base URL, and the host's
    `AshBrowserTests.Journeys.Host` implements three more callbacks for it:

      * `c:AshBrowserTests.Journeys.Host.operated_begin/3` begins the run on the
        deployment, which answers a token and the records the journey's world
        binds (the deployment prepares them, not this package);
      * `c:AshBrowserTests.Journeys.Host.operated_sign_in/4` signs each persona in
        through a door the deployment's own users use, in a browser context of
        its own with the journey's locale;
      * `c:AshBrowserTests.Journeys.Host.operated_finish/4` hands the deployment
        the run manifest when the walk is over, whether it passed or not.

    A host without them cannot run operated mode, and is told so before
    anything starts.

    ## Credentials

    What the callbacks sign in and begin with is read from the JSON object in
    the file `JOURNEYS_CREDENTIALS_FILE` names. Its shape is the host's. The
    runner hands it to the callbacks and nowhere else: never into the run's
    context, the manifest or a message. Every string of eight characters or more
    in it is also cut out, as `[redacted]`, of everything the run reports, so a
    host's error that quotes one does not carry it further.

    ## What a run claims

    The steps run as `AshBrowserTests.Journeys` runs them, as each step's
    persona, but the browser proves only what a browser can see: `open`, row
    actions, forms, `open_row` and `search` are driven and must succeed, and
    `expect lands_on:` and `expect shows:` are checked. The rest is the
    deployment's to prove when the run finishes, from what it recorded itself:

      * an operated step records no trace: no cursor window, correlation id or
        span ids, since the deployment's spans are not this package's to read;
      * `expect audit:`, `expect record:` and `expect task:` are not checked and
        nothing is recorded for them;
      * a `search` is typed and applied, but whether the table read again is not
        checked (that needs the trace);
      * a `figure` writes no file and the manifest records none: a deployment's
        pages show its people's data.

    The manifest says `environment: :operated` and carries the run clock as the
    runner's machine saw it (`started_at` when the deployment had begun the run,
    `finished_at` when the last step was done), which the deployment may replace
    with its own. Its run id, candidate directory and retries are those of
    `AshBrowserTests.Journeys.Candidates`, under the project root: a second
    attempt of one run (a run id already claimed by another process, or
    `JOURNEYS_RUN_ATTEMPT` above 1) is a retry, recorded as one. The manifest is
    written to the candidate directory too, for whoever runs it.

    ## Errored is not failed

    Each of these is `:errored`, with a reason naming the variable, file, URL or
    callback at fault, and never a credential. No verdict is reached and the
    deployment is not asked to begin:

      * the host implements no operated callbacks;
      * the base URL is not an http(s) URL or carries credentials before its
        host, or the deployment does not answer it (or answers it with a 5xx);
      * the journey is not one the configured modules declare, or not in that
        locale, or it is pending (`AshJourneys.Pending`): a pending journey is
        never run;
      * `JOURNEYS_CREDENTIALS_FILE` is not set, names no readable file, or the
        file is not a JSON object;
      * the lock under the project root pins no browser build, or the browser
        is another build than the pinned one;
      * the start-of-run check or the journey's texts fail;
      * the deployment refuses to begin the run.

    Once the deployment has begun the run, a persona that cannot sign in, a
    binding the deployment did not prepare, or a step that errors (the browser
    crashed, say) makes the run `:errored` too, and the deployment still
    receives the manifest. A step whose expectation the browser disproves is
    `:failed`. A run whose finish the deployment refuses is `:errored`.

    It requires the browser build `journeys.lock.json` pins, from a browser pool
    (`config :phoenix_test, playwright: [browser_pool: ...]`).
    """

    alias AshBrowserTests.Callbacks
    alias AshBrowserTests.FailureCapture
    alias AshBrowserTests.Journeys
    alias AshBrowserTests.Journeys.Candidates
    alias AshJourneys.Ir
    alias AshJourneys.Lock
    alias AshJourneys.Manifest
    alias AshJourneys.Pending

    @credentials_env "JOURNEYS_CREDENTIALS_FILE"
    @callbacks [operated_begin: 3, operated_sign_in: 4, operated_finish: 4]
    @secret_length 8
    @answer_timeout 10_000

    @typedoc """
    How an operated run ended: `:passed` or `:failed` as its manifest says, once
    the deployment took it; `:errored` with a `reason` otherwise. `manifest` and
    `dir` are the run's when it began; `note` is what the deployment said it
    recorded.
    """
    @type result :: %{
            status: :passed | :failed | :errored,
            reason: String.t() | nil,
            manifest: Manifest.t() | nil,
            dir: Path.t() | nil,
            note: String.t() | nil
          }

    @doc """
    Walks journey `journey_id` in `locale` against the deployment at
    `opts[:base_url]`, with `host`'s operated callbacks, and returns how it
    ended. Call it from an ExUnit test: the browser sessions live under the
    test's supervisor.

    Options:

      * `:base_url` (required) - the deployment's base URL;
      * `:journeys` - the modules declaring journeys
        (default `config :ash_journeys, journeys: [...]`);
      * `:root` - the project root, where the lock is read and the candidate
        directory written (default the current directory).
    """
    @spec run(module(), String.t(), String.t(), keyword()) :: result()
    def run(host, journey_id, locale, opts) do
      root = Keyword.get_lazy(opts, :root, &File.cwd!/0)

      modules =
        Keyword.get_lazy(opts, :journeys, fn ->
          Application.get_env(:ash_journeys, :journeys, [])
        end)

      with :ok <- operated_host(host),
           {:ok, base_url} <- base_url(Keyword.get(opts, :base_url)),
           {:ok, journey_ref} <- journey(modules, journey_id, locale),
           {:ok, credentials} <- credentials(),
           {:ok, pinned} <- pinned(root),
           :ok <- answers(base_url),
           {:ok, browser_id} <- browser(pinned) do
        context = %{base_url: base_url, browser_id: browser_id}
        secrets = secrets(credentials)

        host
        |> Journeys.new_run(journey_ref, context, :operated)
        |> begin_and_walk(credentials, secrets, root)
        |> redact(secrets)
      else
        {:error, reason} -> errored(reason)
      end
    end

    # --- Before the deployment is asked anything --------------------------------------

    defp operated_host(host) do
      case Enum.reject(@callbacks, fn {name, arity} -> Callbacks.defines?(host, name, arity) end) do
        [] ->
          :ok

        missing ->
          {:error,
           "#{inspect(host)} implements no " <>
             Enum.map_join(missing, ", ", fn {name, arity} -> "#{name}/#{arity}" end) <>
             ", so it cannot run a journey against a deployment (AshBrowserTests.Journeys.Host)"}
      end
    end

    defp base_url(url) when is_binary(url) do
      case URI.new(url) do
        {:ok, %URI{userinfo: userinfo}} when is_binary(userinfo) ->
          # Not quoted: the part before the host is a credential.
          {:error,
           "the base URL carries credentials before its host; they belong in the file " <>
             "#{@credentials_env} names"}

        {:ok, %URI{scheme: scheme, host: host} = uri}
        when scheme in ["http", "https"] and is_binary(host) and host != "" ->
          {:ok, uri |> URI.to_string() |> String.trim_trailing("/")}

        _other ->
          {:error, "the base URL #{inspect(url)} is not an http or https URL"}
      end
    end

    defp base_url(_url), do: {:error, "no base URL was given (:base_url)"}

    defp journey(modules, journey_id, locale) do
      with {:ok, declared} <- Lock.declared(modules),
           {:ok, %{module: module, ir: ir}} <- declared_journey(declared, journey_id) do
        cond do
          refusal = Pending.refusal(ir) ->
            {:error, "journey #{journey_id} is #{refusal}"}

          locale in ir["locales"] ->
            {:ok, {module, String.to_existing_atom(journey_id), locale}}

          true ->
            {:error,
             "journey #{journey_id} is not declared in locale #{inspect(locale)} " <>
               "(it declares #{Enum.join(ir["locales"], ", ")})"}
        end
      else
        {:error, problems} when is_list(problems) ->
          {:error, "the configured journeys do not read: " <> Enum.join(problems, "; ")}

        {:error, reason} ->
          {:error, reason}
      end
    end

    defp declared_journey(declared, journey_id) do
      case Map.fetch(declared, journey_id) do
        {:ok, entry} ->
          {:ok, entry}

        :error ->
          {:error,
           "no configured module declares journey #{inspect(journey_id)} " <>
             "(they declare #{declared |> Map.keys() |> Enum.sort() |> Enum.join(", ")})"}
      end
    end

    defp credentials do
      with {:ok, path} <- credentials_path(),
           {:ok, bytes} <- read_credentials(path) do
        case Jason.decode(bytes) do
          {:ok, %{} = credentials} ->
            {:ok, credentials}

          _not_an_object ->
            # The decoder's message quotes the file; this one does not.
            {:error, "#{@credentials_env} names #{path}, which does not hold a JSON object"}
        end
      end
    end

    defp credentials_path do
      case System.get_env(@credentials_env) do
        path when path in [nil, ""] ->
          {:error,
           "#{@credentials_env} is not set; it names the file holding the credentials " <>
             "the host signs in and begins the run with"}

        path ->
          {:ok, path}
      end
    end

    defp read_credentials(path) do
      case File.read(path) do
        {:ok, bytes} ->
          {:ok, bytes}

        {:error, reason} ->
          {:error,
           "#{@credentials_env} names #{path}, which cannot be read " <>
             "(#{:file.format_error(reason)})"}
      end
    end

    defp pinned(root) do
      case Lock.read(root) do
        {:ok, %Lock{browser: %{name: _, version: _} = build}} ->
          {:ok, build}

        {:ok, %Lock{browser: nil}} ->
          {:error,
           "the lock (#{Lock.path(root)}) pins no browser build, and an operated run " <>
             "runs only on the pinned one"}

        {:error, problems} ->
          {:error, "the lock does not read: " <> Enum.join(problems, "; ")}
      end
    end

    # Any answer below 500 is the deployment answering: a sign-in redirect or a
    # 404 at the root is still a deployment that is up.
    defp answers(base_url) do
      case Req.get(base_url,
             retry: false,
             redirect: false,
             receive_timeout: @answer_timeout,
             connect_options: [timeout: @answer_timeout]
           ) do
        {:ok, %Req.Response{status: status}} when status < 500 ->
          :ok

        {:ok, %Req.Response{status: status}} ->
          {:error, "the deployment at #{base_url} answered #{status}"}

        {:error, exception} ->
          {:error,
           "the deployment at #{base_url} does not answer (#{Exception.message(exception)})"}
      end
    end

    defp browser(pinned) do
      [browser_id: browser_id] = PhoenixTest.Playwright.Case.do_setup_all(%{})
      build = Journeys.browser_build(browser_id)

      if build == pinned,
        do: {:ok, browser_id},
        else:
          {:error,
           "the browser is #{build.name} #{build.version}, but the lock pins " <>
             "#{pinned.name} #{pinned.version}; an operated run runs only on the pinned build"}
    catch
      :exit, reason ->
        {:error,
         "no browser could be checked out (#{inspect(reason, limit: 3)}); operated mode " <>
           "takes one from the configured browser pool"}
    end

    # --- With the deployment -----------------------------------------------------------

    defp begin_and_walk(run, credentials, secrets, root) do
      run = Journeys.resolve!(run)

      case begin(run, credentials) do
        {:ok, token, bindings} ->
          claim = Candidates.claim!(root, Candidates.run_id(), run.ir["id"], run.locale)

          run = %{
            run
            | dir: claim.dir,
              bindings: bindings,
              started_at: DateTime.utc_now()
          }

          {run, results, failure} =
            case sign_in(run, credentials) do
              {:ok, run} ->
                {results, failure} = Journeys.walk(run)
                {run, results, failure}

              {:error, error} ->
                {run, Journeys.skipped(run.journey), {nil, error}}
            end

          run = %{run | finished_at: DateTime.utc_now()}

          manifest =
            run
            |> Journeys.seal(Journeys.manifest(run, claim, results))
            |> redact_steps(secrets)

          finish(run, manifest, token, credentials, claim.dir, failure)

        {:error, reason} ->
          errored(reason)
      end
    rescue
      error -> errored(where(run, nil) <> message(error))
    end

    defp begin(run, credentials) do
      begun = %{
        journey: run.ir["id"],
        version: run.ir["version"],
        declaration_hash: Ir.hash(run.ir),
        locale: run.locale,
        personas: personas(run)
      }

      case call(run.host, :operated_begin, [begun, credentials, host_context(run, nil)]) do
        {:ok, {:ok, %{token: token, bindings: %{} = bindings}}}
        when is_binary(token) and token != "" ->
          {:ok, token, bindings}

        {:ok, {:error, reason}} when is_binary(reason) ->
          {:error, "the deployment refused to begin the run: " <> reason}

        {:ok, _other} ->
          {:error,
           "#{inspect(run.host)}.operated_begin/3 answered neither " <>
             "{:ok, %{token: token, bindings: bindings}} nor {:error, reason}"}

        {:error, reason} ->
          {:error, reason}
      end
    end

    # Every record the world binds is one the deployment prepared, and every
    # persona signs in on a browser context of its own.
    defp sign_in(run, credentials) do
      :ok = bound!(run)

      signed_in =
        Enum.map(run.journey.personas, fn persona ->
          {conn, capture} = session!(run)
          who = %{name: persona.name, role: persona.role}

          conn =
            case call(run.host, :operated_sign_in, [
                   conn,
                   who,
                   credentials,
                   host_context(run, persona.name)
                 ]) do
              {:ok, conn} -> conn
              {:error, reason} -> raise "persona #{persona.name} did not sign in: #{reason}"
            end

          {persona.name, conn, capture}
        end)

      {:ok,
       %{
         run
         | conns: Map.new(signed_in, fn {name, conn, _capture} -> {name, conn} end),
           captures: Map.new(signed_in, fn {name, _conn, capture} -> {name, capture} end)
       }}
    rescue
      error -> {:error, error}
    end

    defp bound!(%{journey: %{world: nil}}), do: :ok

    defp bound!(%{journey: %{world: world}, bindings: bindings}) do
      missing =
        for {binding, _reference} <- world.bind,
            not match?(%{id: id} when id not in [nil, ""], Map.get(bindings, binding)),
            do: binding

      if missing == [],
        do: :ok,
        else:
          raise(
            "the deployment began the run but prepared no record for " <>
              Enum.map_join(missing, ", ", &inspect/1)
          )
    end

    # A browser context on the deployment's base URL, framed for the journey's
    # locale, with no sandbox: the deployment's own users' kind of session.
    defp session!(run) do
      config = PhoenixTest.Playwright.Config.validate!(%{})
      timeout = config[:timeout]

      opts =
        run.locale
        |> Journeys.framing()
        |> Keyword.merge(base_url: run.context.base_url, timeout: timeout)

      {:ok, context} = PlaywrightEx.Browser.new_context(run.context.browser_id, opts)
      ExUnit.Callbacks.on_exit(fn -> close_context(context.guid, timeout) end)

      for {name, source} <- PhoenixTest.Playwright.Selector.Engines.custom() do
        {:ok, _} =
          PlaywrightEx.BrowserContext.register_selector_engine(context.guid,
            selector_engine: [name: to_string(name), source: source],
            timeout: timeout
          )
      end

      {:ok, page} = PlaywrightEx.BrowserContext.new_page(context.guid, timeout: timeout)

      for event <- [:console, :dialog] do
        {:ok, _} =
          PlaywrightEx.Page.update_subscription(page.guid,
            event: event,
            enabled: true,
            timeout: timeout
          )
      end

      conn =
        PhoenixTest.Playwright.build(%{
          context_id: context.guid,
          page_id: page.guid,
          frame_id: page.main_frame.guid,
          tracing_id: context.tracing.guid,
          config: config
        })

      capture = FailureCapture.start!(conn)
      ExUnit.Callbacks.on_exit(fn -> FailureCapture.stop(capture) end)
      {conn, capture}
    end

    defp close_context(guid, timeout) do
      PlaywrightEx.BrowserContext.close(guid, timeout: timeout)
    catch
      :exit, _closed -> :ok
    end

    defp finish(run, manifest, token, credentials, dir, failure) do
      Manifest.write!(manifest, dir)

      case call(run.host, :operated_finish, [token, manifest, credentials, host_context(run, nil)]) do
        {:ok, {:ok, note}} when is_binary(note) ->
          %{
            status: verdict(manifest.status),
            reason: reason(run, manifest, failure),
            manifest: manifest,
            dir: dir,
            note: note
          }

        {:ok, {:error, reason}} when is_binary(reason) ->
          errored("the deployment refused to finish the run: " <> reason, manifest, dir)

        {:ok, _other} ->
          errored(
            "#{inspect(run.host)}.operated_finish/4 answered neither {:ok, note} nor " <>
              "{:error, reason}",
            manifest,
            dir
          )

        {:error, reason} ->
          errored(reason, manifest, dir)
      end
    end

    defp verdict(:passed), do: :passed
    defp verdict(:failed), do: :failed
    defp verdict(:errored), do: :errored

    defp reason(_run, %Manifest{status: :passed}, _failure), do: nil

    defp reason(run, _manifest, {label, error, _stacktrace}),
      do: where(run, label) <> message(error)

    defp reason(run, _manifest, {nil, error}), do: where(run, nil) <> message(error)

    # A browser failure reported after the last step (`Journeys.seal/2`).
    defp reason(run, manifest, nil),
      do: where(run, List.last(manifest.steps).label) <> List.last(manifest.steps).error

    defp where(run, nil), do: "journey #{run.ir["id"]} (#{run.locale}), before the first step: "

    defp where(run, label),
      do: "journey #{run.ir["id"]} (#{run.locale}), step #{label}: "

    defp message(%ExUnit.AssertionError{message: message}), do: message
    defp message(error), do: "#{inspect(error.__struct__)}: " <> Exception.message(error)

    defp personas(run) do
      for persona <- run.journey.personas, do: %{name: persona.name, role: persona.role}
    end

    defp host_context(run, persona) do
      Map.merge(run.context, %{locale: run.locale, persona: persona, bindings: run.bindings})
    end

    # A host callback's answer, or what it raised or exited with, by name.
    defp call(host, name, args) do
      {:ok, apply(host, name, args)}
    rescue
      error ->
        {:error,
         "#{inspect(host)}.#{name}/#{length(args)} raised " <>
           "#{inspect(error.__struct__)}: #{Exception.message(error)}"}
    catch
      :exit, reason ->
        {:error, "#{inspect(host)}.#{name}/#{length(args)} exited: #{inspect(reason, limit: 5)}"}
    end

    defp errored(reason, manifest \\ nil, dir \\ nil),
      do: %{status: :errored, reason: reason, manifest: manifest, dir: dir, note: nil}

    # --- Keeping the credentials in their file --------------------------------------

    defp secrets(credentials) do
      credentials
      |> leaves()
      |> Enum.filter(&(String.length(&1) >= @secret_length))
      |> Enum.uniq()
      |> Enum.sort_by(&(-byte_size(&1)))
    end

    defp leaves(value) when is_binary(value), do: [value]
    defp leaves(%{} = map), do: Enum.flat_map(map, fn {_key, value} -> leaves(value) end)
    defp leaves(list) when is_list(list), do: Enum.flat_map(list, &leaves/1)
    defp leaves(_other), do: []

    defp redact_steps(manifest, secrets) do
      steps =
        Enum.map(manifest.steps, fn step ->
          %{step | error: step.error && cut(step.error, secrets)}
        end)

      %{manifest | steps: steps}
    end

    defp redact(result, secrets) do
      %{
        result
        | reason: result.reason && cut(result.reason, secrets),
          note: result.note && cut(result.note, secrets)
      }
    end

    defp cut(text, secrets),
      do: Enum.reduce(secrets, text, &String.replace(&2, &1, "[redacted]"))
  end
end

if Code.ensure_loaded?(AshJourneys.Info) do
  defmodule AshBrowserTests.Journeys.Navigation do
    @moduledoc """
    How `open` takes a persona to a page of an app, as the app's description
    (`AshBrowserTests.Journeys.Apps`) says it must be driven:

      * **a boot gate** (`:boot`): after a full load, the app counts as booted
        only once it has made a request (`request: {:graphql, operation, type}`
        or `{:http, method, route}`, as `expect request:` names one, to one of
        its API origins) or drawn an anchor (`anchor: {surface, id}`), within
        `:within` ms (default 30 000). A gate that does not fire errors the step;
      * **a cookie wait** (`:cookie`): after the app's first boot in the
        persona's browser context, the context must hold a cookie named `:name`
        (a string, or a regex) within `:within` ms (default 30 000), or the step
        errors. Only the first boot waits for it;
      * **in-app navigation** (`navigation: :in_app`): once the app has booted in
        the context and the page is on the app's origin, `open` moves the way a
        single-page app moves itself: a `history.pushState` to the new path and a
        `popstate` event, with no page load. Off the app's origin it loads the
        page in full;
      * **a bounded retry** (`network_retries: n`, default 0): a full load that
        fails on a network error (`net::ERR_…`, an error page), or whose boot
        gate does not fire, is made again, at most `n` times in all for one
        `open`. Each retry is recorded (`AshJourneys.Manifest.Step`'s `retries`),
        and a step with one is flaky: it is never evidence and never approvable.

    An app that declares none of these opens its pages as it always has
    (`Fluffy.visit/2`).
    """

    alias AshBrowserTests.Journeys.Apps
    alias AshBrowserTests.Journeys.Requests
    alias Playwright.BrowserContext
    alias Playwright.Frame

    @poll_ms 100
    @network ~r/net::ERR_|chrome-error:|NS_ERROR_|interrupted by another navigation/

    @push """
    (path) => {
      history.pushState({}, "", path)
      dispatchEvent(new PopStateEvent("popstate", { state: {} }))
    }
    """

    @typedoc """
    What a navigation did besides moving the page: the retries it made, the
    requests it took from the persona's capture while it waited on a boot gate
    (they are the step's), and whether the app has now booted in the context.
    """
    @type outcome :: %{retries: [map()], taken: [Requests.t()], booted?: boolean()}

    @doc "Whether `app` declares any way of being driven beyond a plain page load."
    @spec driven?(Apps.t()) :: boolean()
    def driven?(app),
      do:
        app.boot != nil or app.cookie != nil or app.navigation == :in_app or
          app.network_retries > 0

    @doc """
    Takes the page of `conn` to `url` on `app`. `opts`: `:booted?` (whether the
    app has booted in this context already), `:requests` (the persona's request
    capture, or `nil`) and `:locale` (for an anchor gate).

    `{:ok, conn, outcome}`, or `{:error, exception, outcome}` when the page did
    not load or the app did not boot: what the navigation did before it stopped
    is kept, so its retries are recorded either way. A load that fails for any
    reason but the network is not retried.
    """
    @spec visit(struct(), Apps.t(), String.t(), keyword()) ::
            {:ok, struct(), outcome()} | {:error, Exception.t(), outcome()}
    def visit(conn, app, url, opts) do
      booted? = Keyword.get(opts, :booted?, false)
      outcome = %{retries: [], taken: [], booted?: booted?}

      cond do
        not driven?(app) ->
          {:ok, Fluffy.visit(conn, url), %{outcome | booted?: true}}

        app.navigation == :in_app and booted? and on_origin?(conn, app) ->
          push(conn, url, outcome)

        true ->
          load(conn, app, url, opts, outcome, app.network_retries)
      end
    end

    # --- In-app ----------------------------------------------------------------------

    defp on_origin?(conn, app) do
      case Frame.evaluate(frame_id(conn), "location.origin") do
        {:ok, origin} -> origin == app.origin
        _no_page -> false
      end
    catch
      :exit, _closed -> false
    end

    defp push(conn, url, outcome) do
      uri = URI.parse(url)
      path = (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: "")
      path = path <> if(uri.fragment, do: "#" <> uri.fragment, else: "")

      case Frame.evaluate(frame_id(conn), @push, path) do
        {:ok, _} ->
          {:ok, conn, outcome}

        error ->
          {:error, %RuntimeError{message: "in-app navigation to #{path}: #{describe(error)}"},
           outcome}
      end
    end

    # --- A full load -----------------------------------------------------------------

    @backoff_ms 500

    defp load(conn, app, url, opts, outcome, retries_left) do
      started = DateTime.utc_now()

      with {:ok, conn} <- goto(conn, app, url, outcome),
           {:ok, outcome} <- boot(conn, app, started, opts, outcome),
           {:ok, outcome} <- first_cookie(conn, app, outcome) do
        {:ok, conn, %{outcome | booted?: true}}
      else
        {:retry, kind, reason, outcome} when retries_left > 0 ->
          retry = %{"kind" => kind, "app" => Atom.to_string(app.name), "reason" => reason}
          outcome = %{outcome | retries: outcome.retries ++ [retry]}
          # A browser that failed a load goes on to show its error page; a load
          # made at once would be cut short by that navigation.
          Process.sleep(@backoff_ms)
          load(conn, app, url, opts, outcome, retries_left - 1)

        {:retry, _kind, reason, outcome} ->
          {:error, %RuntimeError{message: exhausted(app, reason)}, outcome}

        {:error, exception, outcome} ->
          {:error, exception, outcome}
      end
    end

    defp exhausted(app, reason) do
      case app.network_retries do
        0 -> "app #{app.name}: #{reason}"
        n -> "app #{app.name}: #{reason}, after #{n} retr#{if n == 1, do: "y", else: "ies"}"
      end
    end

    # A load that fails on the network may be made again; any other failure may not.
    defp goto(conn, app, url, outcome) do
      opts = [timeout: load_timeout()]
      opts = if app.boot, do: Keyword.put(opts, :wait_until, :domcontentloaded), else: opts

      case Frame.goto(frame_id(conn), url, opts) do
        {:ok, _} ->
          {:ok, conn}

        {:error, %{error: %{message: "Download is starting"}}} ->
          {:ok, conn}

        error ->
          message = describe(error)

          if Regex.match?(@network, message),
            do: {:retry, "navigation", "the page did not load (#{message})", outcome},
            else:
              {:error, %RuntimeError{message: "app #{app.name}: #{url} did not load: #{message}"},
               outcome}
      end
    end

    defp load_timeout do
      Playwright.Test.config()[:navigation_timeout] || 30_000
    end

    # --- The boot gate ---------------------------------------------------------------

    defp boot(_conn, %{boot: nil}, _started, _opts, outcome), do: {:ok, outcome}

    defp boot(
           conn,
           %{boot: %{anchor: {surface, id}, within: within}} = app,
           _started,
           opts,
           outcome
         ) do
      locator = Apps.locator!(app, surface, id, Keyword.get(opts, :locale, "en"))

      case Frame.wait_for_selector(frame_id(conn), Apps.selector(locator),
             state: :attached,
             timeout: within
           ) do
        {:ok, _} ->
          {:ok, outcome}

        _not_drawn ->
          {:retry, "boot",
           "the boot gate (anchor #{inspect(id)} on #{surface}) did not fire within #{within} ms",
           outcome}
      end
    end

    defp boot(conn, %{boot: %{request: expected, within: within}} = app, started, opts, outcome) do
      deadline = System.monotonic_time(:millisecond) + within
      await_boot(conn, app, expected, started, Keyword.get(opts, :requests), deadline, outcome)
    end

    defp await_boot(conn, app, expected, started, requests, deadline, outcome) do
      taken = Requests.take(requests, conn, false)
      outcome = %{outcome | taken: outcome.taken ++ taken}

      booted? =
        Enum.any?(outcome.taken, fn request ->
          request.app == app.name and DateTime.compare(request.at, started) != :lt and
            Requests.matches?(request, expected)
        end)

      cond do
        booted? ->
          {:ok, outcome}

        System.monotonic_time(:millisecond) < deadline ->
          Process.sleep(@poll_ms)
          await_boot(conn, app, expected, started, requests, deadline, outcome)

        true ->
          {:retry, "boot",
           "the boot gate (#{Requests.describe(expected)}) did not fire within " <>
             "#{app.boot.within} ms", outcome}
      end
    catch
      :exit, _closed ->
        {:error, %RuntimeError{message: "app #{app.name}: the page closed while it booted"},
         outcome}
    end

    # --- The cookie wait -------------------------------------------------------------

    defp first_cookie(_conn, %{cookie: nil}, outcome), do: {:ok, outcome}
    defp first_cookie(_conn, _app, %{booted?: true} = outcome), do: {:ok, outcome}

    defp first_cookie(conn, %{cookie: %{name: name, within: within}} = app, outcome) do
      deadline = System.monotonic_time(:millisecond) + within
      await_cookie(conn, app, name, deadline, outcome)
    end

    defp await_cookie(conn, app, name, deadline, outcome) do
      found? =
        case BrowserContext.cookies(Fluffy.unwrap_and_return(conn, &Playwright.Page.context/1)) do
          {:ok, cookies} -> Enum.any?(cookies, &named?(&1.name, name))
          _error -> false
        end

      cond do
        found? ->
          {:ok, outcome}

        System.monotonic_time(:millisecond) < deadline ->
          Process.sleep(@poll_ms)
          await_cookie(conn, app, name, deadline, outcome)

        true ->
          {:error,
           %RuntimeError{
             message:
               "app #{app.name}: the cookie #{describe_name(name)} was not set within " <>
                 "#{app.cookie.within} ms of the app's first boot"
           }, outcome}
      end
    end

    defp named?(cookie, %Regex{} = name), do: Regex.match?(name, cookie)
    defp named?(cookie, name), do: cookie == name

    defp describe_name(%Regex{source: source}), do: "~r/#{source}/"
    defp describe_name(name), do: inspect(name)

    # --- Helpers ---------------------------------------------------------------------

    defp frame_id(conn), do: AshBrowserTests.Settle.ids(conn).frame_id

    defp describe({:error, %{error: %{message: message}}}) when is_binary(message),
      do: message |> String.split("\n") |> hd()

    defp describe({:error, %{message: message}}) when is_binary(message),
      do: message |> String.split("\n") |> hd()

    defp describe(other), do: inspect(other, limit: 5)
  end
end

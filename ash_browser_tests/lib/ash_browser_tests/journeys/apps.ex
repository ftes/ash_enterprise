if Code.ensure_loaded?(AshJourneys.Info) do
  defmodule AshBrowserTests.Journeys.Apps do
    @moduledoc """
    The apps a journey walks, as a run sees them (`AshJourneys.App`): where each
    one is served, which of its origins are its API, how its spans are read, and
    how its DOM anchors are found on a page.

    A journey module that declares one app has nothing here to configure: its
    app is the host's (`c:AshBrowserTests.Journeys.Host.path/2`). For a journey
    module with more than one app, the host describes each app other than the
    default one with `c:AshBrowserTests.Journeys.Host.app/1`, and opens its
    surfaces with `c:AshBrowserTests.Journeys.Host.url/3`:

        @impl true
        def app(:second),
          do: %{
            origin: "https://second.test:4443",
            api_origins: ["https://api.second.test:4443"],
            graphql_paths: ["/graphql"],
            ignore_https_errors: true,
            backend: [backend: MyApp.SecondSpans]
          }

    An app's keys:

      * `:origin`, the scheme, host and port it is served from;
      * `:api_origins`, the origins of the requests it makes that a run captures
        and traces (default: `[origin]`). A request to any other origin is
        neither captured nor given trace headers;
      * `:graphql_paths`, the paths of its API that answer GraphQL (default
        `["/graphql"]`): a request to one is named by its operation;
      * `:ignore_https_errors`, `true` for an app served over HTTPS with a
        certificate the browser does not trust, such as a local one. Every
        persona's browser context then ignores certificate errors;
      * `:backend`, the `AshBrowserTests.Backend` options its spans are read
        with (`AshBrowserTests.Backend.spans_for/3`), or `nil` (the default)
        when its spans are not read;
      * `:trace`, whether its API requests are sent a `traceparent` and a
        `baggage` header (default `true`);
      * `:boot`, `:cookie`, `:navigation` and `:network_retries`, how its pages
        are opened when it is not a plain page load: a boot gate, a cookie to
        wait for after its first boot, in-app navigation for a single-page app,
        and a bounded retry of a load that fails on the network
        (`AshBrowserTests.Journeys.Navigation`):

            boot: [request: {:graphql, "Viewer", :query}, within: 60_000],
            cookie: [name: "shared_session", within: 30_000],
            navigation: :in_app,
            network_retries: 2

      * `:session`, a session provider that signs each persona in to it
        (`AshBrowserTests.Journeys.SessionProvider`), as `{provider, opts}`, and
        `:session_refresh_ms`, how long before a session expires the runner asks
        for a fresh one (default 60 000).

    The default app may be described too, to capture and trace its API requests;
    it still opens its surfaces with `c:AshBrowserTests.Journeys.Host.path/2`.
    """

    alias AshBrowserTests.Callbacks
    alias AshJourneys.Info
    alias PlaywrightEx.ElementHandle
    alias PlaywrightEx.Frame

    @keys ~w(origin api_origins graphql_paths ignore_https_errors backend trace boot cookie
             navigation network_retries session session_refresh_ms)a
    @within_ms 30_000
    @refresh_ms 60_000
    @wait_ms 5_000

    @typedoc "An app as a run sees it."
    @type t :: %{
            name: atom(),
            default?: boolean(),
            app: AshJourneys.App.t(),
            origin: String.t() | nil,
            api_origins: [String.t()],
            graphql_paths: [String.t()],
            ignore_https_errors: boolean(),
            backend: keyword() | nil,
            trace?: boolean(),
            boot:
              %{request: tuple(), within: pos_integer()}
              | %{anchor: {atom(), String.t()}, within: pos_integer()}
              | nil,
            cookie: %{name: String.t() | Regex.t(), within: pos_integer()} | nil,
            navigation: :full | :in_app,
            network_retries: non_neg_integer(),
            session: {module(), keyword()} | nil,
            session_refresh_ms: non_neg_integer()
          }

    @doc """
    Every app journey `journey` of `module` walks, by name, as `host` describes it.
    The default app is always one of them.
    """
    @spec resolve!(module(), module(), struct()) :: %{atom() => t()}
    def resolve!(host, module, journey) do
      default = Info.default_app(module)

      names =
        Enum.uniq([default | for(step <- journey.steps, do: step.app || default)])

      Map.new(names, fn name -> {name, describe!(host, module, name, name == default)} end)
    end

    defp describe!(host, module, name, default?) do
      declared =
        cond do
          Callbacks.defines?(host, :app, 1) -> host.app(name)
          default? -> nil
          true -> missing!(host, name, "app/1")
        end

      declared =
        case declared do
          nil when default? -> %{}
          map when is_map(map) -> map
          other -> invalid!(host, name, "answers a map, got #{inspect(other)}")
        end

      unknown = Map.keys(declared) -- @keys
      if unknown != [], do: invalid!(host, name, "has unknown keys #{inspect(unknown)}")

      if not default? and not Callbacks.defines?(host, :url, 3), do: missing!(host, name, "url/3")

      origin = declared |> Map.get(:origin) |> origin!(host, name, default?)
      api_origins = Map.get(declared, :api_origins, List.wrap(origin))

      unless is_list(api_origins),
        do: invalid!(host, name, ":api_origins is a list, got #{inspect(api_origins)}")

      api_origins = Enum.map(api_origins, &origin!(&1, host, name, false))

      %{
        name: name,
        default?: default?,
        app: Info.app!(module, name),
        origin: origin,
        api_origins: api_origins,
        graphql_paths: Map.get(declared, :graphql_paths, ["/graphql"]),
        ignore_https_errors: Map.get(declared, :ignore_https_errors, false) == true,
        backend: Map.get(declared, :backend),
        trace?: Map.get(declared, :trace, true) != false,
        boot: boot!(Map.get(declared, :boot), api_origins, host, name),
        cookie: cookie!(Map.get(declared, :cookie), host, name),
        navigation: navigation!(Map.get(declared, :navigation, :full), origin, host, name),
        network_retries:
          count!(Map.get(declared, :network_retries, 0), :network_retries, host, name),
        session: session!(Map.get(declared, :session), host, name),
        session_refresh_ms:
          count!(
            Map.get(declared, :session_refresh_ms, @refresh_ms),
            :session_refresh_ms,
            host,
            name
          )
      }
    end

    defp boot!(nil, _api_origins, _host, _name), do: nil

    defp boot!(opts, api_origins, host, name) when is_list(opts) do
      within = Keyword.get(opts, :within, @within_ms)

      unless is_integer(within) and within > 0,
        do:
          invalid!(
            host,
            name,
            ":boot's :within is a number of milliseconds, got #{inspect(within)}"
          )

      case Keyword.drop(opts, [:within]) do
        [request: {:graphql, operation, type}]
        when is_binary(operation) and type in [:query, :mutation, :subscription] ->
          requests!(api_origins, host, name)
          %{request: {:graphql, operation, type}, within: within}

        [request: {:http, method, "/" <> _ = route}] when is_atom(method) ->
          requests!(api_origins, host, name)
          %{request: {:http, method, route}, within: within}

        [anchor: {surface, id}] when is_atom(surface) and is_binary(id) ->
          %{anchor: {surface, id}, within: within}

        _other ->
          invalid!(
            host,
            name,
            ":boot is [request: {:graphql, operation, type} | {:http, method, route}] or " <>
              "[anchor: {surface, id}], with an optional :within, got #{inspect(opts)}"
          )
      end
    end

    defp boot!(other, _api_origins, host, name),
      do: invalid!(host, name, ":boot is a keyword list, got #{inspect(other)}")

    defp requests!([], host, name),
      do:
        invalid!(
          host,
          name,
          "a :boot request gate needs API origins, where its requests are captured"
        )

    defp requests!(_api_origins, _host, _name), do: :ok

    defp cookie!(nil, _host, _name), do: nil

    defp cookie!(opts, host, name) when is_list(opts) do
      within = Keyword.get(opts, :within, @within_ms)

      case Keyword.get(opts, :name) do
        cookie when (is_binary(cookie) and cookie != "") or is_struct(cookie, Regex) ->
          if is_integer(within) and within > 0 and Keyword.keys(opts) -- [:name, :within] == [],
            do: %{name: cookie, within: within},
            else:
              invalid!(host, name, ":cookie is [name: name, within: ms], got #{inspect(opts)}")

        _other ->
          invalid!(host, name, ":cookie needs a :name, a string or a regex, got #{inspect(opts)}")
      end
    end

    defp cookie!(other, host, name),
      do: invalid!(host, name, ":cookie is a keyword list, got #{inspect(other)}")

    defp navigation!(:full, _origin, _host, _name), do: :full

    defp navigation!(:in_app, nil, host, name),
      do: invalid!(host, name, "navigation: :in_app needs the app's :origin")

    defp navigation!(:in_app, _origin, _host, _name), do: :in_app

    defp navigation!(other, _origin, host, name),
      do: invalid!(host, name, ":navigation is :full or :in_app, got #{inspect(other)}")

    defp count!(n, _key, _host, _name) when is_integer(n) and n >= 0, do: n

    defp count!(other, key, host, name),
      do: invalid!(host, name, "#{inspect(key)} is a whole number, got #{inspect(other)}")

    defp session!(nil, _host, _name), do: nil

    defp session!(provider, host, name) when is_atom(provider),
      do: session!({provider, []}, host, name)

    defp session!({provider, opts}, host, name) when is_atom(provider) and is_list(opts) do
      if Callbacks.defines?(provider, :session, 2),
        do: {provider, opts},
        else:
          invalid!(
            host,
            name,
            ":session names #{inspect(provider)}, which implements no " <>
              "AshBrowserTests.Journeys.SessionProvider session/2"
          )
    end

    defp session!(other, host, name),
      do: invalid!(host, name, ":session is {provider, opts}, got #{inspect(other)}")

    defp origin!(nil, _host, _name, true), do: nil

    defp origin!(origin, host, name, _default?) when is_binary(origin) do
      case URI.parse(origin) do
        %URI{scheme: scheme, host: h, path: path, query: nil}
        when scheme in ["http", "https"] and is_binary(h) and path in [nil, "", "/"] ->
          origin |> String.trim_trailing("/")

        _other ->
          invalid!(host, name, "origin #{inspect(origin)} is not a scheme, host and port")
      end
    end

    defp origin!(other, host, name, _default?),
      do: invalid!(host, name, "needs an origin, got #{inspect(other)}")

    defp missing!(host, name, callback) do
      raise ArgumentError,
            "#{inspect(host)} implements no #{callback}, so app #{inspect(name)} cannot be walked"
    end

    defp invalid!(host, name, message) do
      raise ArgumentError, "#{inspect(host)}.app(#{inspect(name)}) #{message}"
    end

    @doc "Whether any of `apps` needs its browser contexts to ignore certificate errors."
    @spec ignore_https_errors?(%{atom() => t()}) :: boolean()
    def ignore_https_errors?(apps),
      do: Enum.any?(apps, fn {_name, app} -> app.ignore_https_errors end)

    @doc """
    Where `open` takes the persona on `app`: the default app's path
    (`c:AshBrowserTests.Journeys.Host.path/2`), or another app's URL
    (`c:AshBrowserTests.Journeys.Host.url/3`).
    """
    @spec url(module(), t(), atom(), map()) :: String.t()
    def url(host, %{default?: true}, surface, bindings), do: host.path(surface, bindings)
    def url(host, %{name: name}, surface, bindings), do: host.url(name, surface, bindings)

    @doc "Whether `app` addresses its pages through A2UI."
    @spec a2ui?(t()) :: boolean()
    def a2ui?(%{app: app}), do: AshJourneys.App.a2ui?(app)

    # --- DOM anchors -------------------------------------------------------------

    @doc """
    The Playwright selector of anchor `id` on `surface` of `app` in `locale`, from
    its provider's locator (`c:AshJourneys.AnchorProvider.locator/4`): by test id,
    or by ARIA role and the accessible name it has in the locale, inside its scope
    when it has one.
    """
    @spec selector!(t(), atom(), String.t(), String.t()) :: String.t()
    def selector!(app, surface, id, locale),
      do: app |> locator!(surface, id, locale) |> selector()

    @doc "The locator of anchor `id`, raising with the provider's reason when it has none."
    @spec locator!(t(), atom(), String.t(), String.t()) :: map()
    def locator!(%{app: %{provider: provider, state: state}, name: name}, surface, id, locale) do
      unless Callbacks.defines?(provider, :locator, 4) do
        raise ArgumentError,
              "app #{inspect(name)}: #{inspect(provider)} cannot locate anchors on a page"
      end

      case provider.locator(state, surface, id, locale) do
        {:ok, locator} ->
          locator

        {:error, message} ->
          raise ExUnit.AssertionError, message: "app #{inspect(name)}: #{message}"
      end
    end

    @doc """
    The selector a locator names. A scoped locator chains its scope, outermost
    first, before the anchor: each part is looked for inside the one before.
    """
    @spec selector(map()) :: String.t()
    def selector(%{scope: [_ | _] = scope} = locator) do
      Enum.map_join(scope, " >> ", &testid_selector/1) <>
        " >> " <> selector(Map.delete(locator, :scope))
    end

    def selector(%{testid: testid}), do: testid_selector(testid)

    def selector(%{role: role, name: name}),
      do: "internal:role=#{role}[name=#{JSON.encode!(name)}s]"

    @doc """
    The selector of the row anchor `locator` names for the record whose key is
    `key`: the anchor's element whose `key_attribute` holds the key.
    """
    @spec row_selector(map(), String.t()) :: String.t()
    def row_selector(%{key_attribute: attribute} = locator, key) do
      css = "[#{attribute}=#{JSON.encode!(key)}]"
      "#{selector(locator)} >> internal:and=#{JSON.encode!(css)}"
    end

    def row_selector(locator, _key) do
      raise ArgumentError, "the row anchor #{inspect(locator)} declares no key_attribute"
    end

    defp testid_selector(testid), do: "internal:testid=[data-testid=#{JSON.encode!(testid)}s]"

    @typedoc """
    What an anchor preflight finds wrong with an anchor: it did not render within
    the wait, a test id of its scope is not on the page, or its locator finds more
    than one element.
    """
    @type anchor_problem :: :missing | {:scope_absent, String.t()} | {:matches, pos_integer()}

    @doc """
    What an anchor preflight finds wrong with the anchors in `ids`, each with its
    problem (`t:anchor_problem/0`); `[]` when each is on the page exactly once. A
    locator that finds several elements is a problem, never a pick of the first.
    """
    @spec preflight(struct(), t(), atom(), [String.t()], String.t()) ::
            [{String.t(), anchor_problem()}]
    def preflight(conn, app, surface, ids, locale) do
      frame_id = frame_id(conn)

      Enum.flat_map(ids, fn id ->
        locator = locator!(app, surface, id, locale)

        case Frame.wait_for_selector(frame_id,
               selector: selector(locator),
               state: "attached",
               strict: true,
               timeout: @wait_ms
             ) do
          {:ok, _element} ->
            []

          error ->
            case matches(error) do
              nil -> [{id, absent(frame_id, locator)}]
              count -> [{id, {:matches, count}}]
            end
        end
      end)
    end

    @doc "A preflight's problems as one sentence each, joined: what a step that fails it says."
    @spec describe_problems([{String.t(), anchor_problem()}]) :: String.t()
    def describe_problems(problems) do
      {missing, others} = Enum.split_with(problems, &match?({_id, :missing}, &1))

      missing =
        case missing do
          [] -> []
          ids -> ["the anchors #{Enum.map_join(ids, ", ", &inspect(elem(&1, 0)))} did not render"]
        end

      others =
        Enum.map(others, fn
          {id, {:matches, count}} ->
            "the anchor #{inspect(id)} matches #{count} elements; give it a scope in the " <>
              "manifest so it names one"

          {id, {:scope_absent, scope}} ->
            "the anchor #{inspect(id)}: its scope #{inspect(scope)} is not on the page"
        end)

      Enum.join(missing ++ others, "; ")
    end

    # How many elements a strict wait found, from its strict mode violation, or nil.
    defp matches({:error, error}) do
      message =
        case error do
          %{error: %{message: message}} -> message
          %{message: message} -> message
          _other -> ""
        end

      case Regex.run(~r/strict mode violation: .* resolved to (\d+) elements/s, message) do
        [_, count] -> String.to_integer(count)
        nil -> nil
      end
    end

    defp matches(_other), do: nil

    # An anchor that did not render: the first test id of its scope, outermost
    # first, that is not on the page either, or `:missing`.
    defp absent(frame_id, %{scope: [_ | _] = scope}) do
      scope
      |> Enum.scan([], &(&2 ++ [&1]))
      |> Enum.find_value(:missing, fn prefix ->
        found =
          Frame.wait_for_selector(frame_id,
            selector: Enum.map_join(prefix, " >> ", &testid_selector/1),
            state: "attached",
            strict: false,
            timeout: 100
          )

        if match?({:ok, _}, found), do: nil, else: {:scope_absent, List.last(prefix)}
      end)
    end

    defp absent(_frame_id, _locator), do: :missing

    @doc "Clicks the element `selector` names."
    @spec click!(struct(), String.t(), String.t()) :: :ok
    def click!(conn, selector, what) do
      conn |> frame_id() |> Frame.click(selector: selector, timeout: @wait_ms) |> ok!(what)
    end

    @doc "Types `value` into the field `selector` names."
    @spec fill!(struct(), String.t(), String.t(), String.t()) :: :ok
    def fill!(conn, selector, value, what) do
      conn
      |> frame_id()
      |> Frame.fill(selector: selector, value: value, timeout: @wait_ms)
      |> ok!(what)
    end

    @doc "Chooses `option` in the select `selector` names: by its value, else by its label."
    @spec select!(struct(), String.t(), String.t(), String.t()) :: :ok
    def select!(conn, selector, option, what) do
      frame_id = frame_id(conn)

      case Frame.select_option(frame_id,
             selector: selector,
             options: [%{value: option}],
             timeout: @wait_ms
           ) do
        {:ok, [_ | _]} ->
          :ok

        _not_by_value ->
          frame_id
          |> Frame.select_option(
            selector: selector,
            options: [%{label: option}],
            timeout: @wait_ms
          )
          |> ok!(what)
      end
    end

    @doc """
    Waits until the element `selector` names shows text containing every one of
    `texts` (a field's value, or an element's text, with white space collapsed).
    Returns the text it read; raises with the last one on timeout.
    """
    @spec await_text!(struct(), String.t(), [String.t()], String.t()) :: String.t()
    def await_text!(conn, selector, texts, what) do
      deadline = System.monotonic_time(:millisecond) + @wait_ms
      await_text(frame_id(conn), selector, texts, what, deadline)
    end

    defp await_text(frame_id, selector, texts, what, deadline) do
      read = read_text(frame_id, selector)

      cond do
        match?({:matches, _}, read) ->
          {:matches, count} = read

          raise ExUnit.AssertionError,
            message: "#{what}: #{selector} matches #{count} elements, never read as one"

        is_binary(read) and Enum.all?(texts, &String.contains?(read, collapse(&1))) ->
          read

        System.monotonic_time(:millisecond) < deadline ->
          Process.sleep(50)
          await_text(frame_id, selector, texts, what, deadline)

        is_binary(read) ->
          raise ExUnit.AssertionError,
            message: "#{what}: expected #{inspect(texts)}, the page shows #{inspect(read)}"

        true ->
          raise ExUnit.AssertionError, message: "#{what}: #{selector} is not on the page"
      end
    end

    defp read_text(frame_id, selector) do
      with {:ok, %{guid: element}} <- wait_for_one(frame_id, selector),
           {:ok, text} when is_binary(text) <-
             ElementHandle.evaluate(element,
               expression:
                 "(el) => (el.matches('input, textarea, select') ? el.value : el.textContent) || ''",
               is_function: true,
               timeout: @wait_ms
             ) do
        collapse(text)
      else
        {:matches, _count} = several -> several
        _absent -> nil
      end
    end

    defp wait_for_one(frame_id, selector) do
      found =
        Frame.wait_for_selector(frame_id,
          selector: selector,
          state: "attached",
          strict: true,
          timeout: 250
        )

      case {found, matches(found)} do
        {{:ok, element}, _} -> {:ok, element}
        {_error, nil} -> :absent
        {_error, count} -> {:matches, count}
      end
    end

    defp collapse(text), do: text |> String.split() |> Enum.join(" ")

    defp ok!({:ok, _result}, _what), do: :ok

    defp ok!(error, what) do
      raise ExUnit.AssertionError, message: "#{what}: #{describe(error)}"
    end

    defp describe({:error, %{message: message}}) when is_binary(message),
      do: message |> String.split("\n") |> hd()

    defp describe(other), do: inspect(other, limit: 5)

    defp frame_id(conn), do: AshBrowserTests.Settle.ids(conn).frame_id
  end
end

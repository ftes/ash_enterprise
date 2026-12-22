defmodule AshBrowserTests.Journeys.Requests do
  @moduledoc """
  The requests a persona's browser context makes to the API origins of the apps
  a journey walks (`AshBrowserTests.Journeys.Apps`), captured as evidence of what
  each step asked of each app.

  A capture is started on a browser context before anything is opened in it
  (`start!/3`), and reads each request two ways:

    * from the network (`"network"`): the context routes every request to a
      declared API origin through the run, which reads its method, URL and body,
      gives it trace headers when its app is traced, and lets it go on; the
      context's response events then add its status and timing;
    * from the page (`"page"`): a script added to every page of the context
      records each `fetch` and `XMLHttpRequest` to a declared API origin, with its
      status and duration, and the run drains that record (`take/3`). A request
      the network side missed is still captured; one both saw is captured once,
      from the network.

  A request is named by its method and route, the URL's path with each id
  written `:id` (an integer) or `:uuid` (`route/1`), and a request to one of the
  app's GraphQL paths also by its operation and operation type, read from its
  body (`graphql/2`).

  A traced request carries a `traceparent` with a trace id of the run's own
  (unless it already had one, which is kept) and a `baggage` header naming the
  step and the run: `journey.step=<step label>,journey.run=<run id>`. Only
  requests to a declared API origin are given headers; nothing else the page
  loads is touched.

  A page record is per page, so a request still in flight when the page
  navigates away is not captured from the page.
  """

  use GenServer

  alias Playwright.BrowserContext
  alias Playwright.Frame
  alias Playwright.Route

  alias Playwright.Request
  alias Playwright.Response
  @timeout 5_000

  @uuid ~r/\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z/
  @integer ~r/\A[0-9]+\z/
  @operation ~r/\A\s*(query|mutation|subscription)\b\s*([_A-Za-z][_0-9A-Za-z]*)?/

  @page_script """
  (() => {
    if (window.__ashJourneyRequests) return
    const origins = __ORIGINS__
    const log = (window.__ashJourneyRequests = [])
    const keep = (url) => {
      try {
        const u = new URL(url, location.href)
        return origins.includes(u.origin) ? u : null
      } catch (e) {
        return null
      }
    }
    const text = (body) => (typeof body === "string" ? body : null)
    const record = (method, u, body) => {
      const entry = { method: String(method || "GET").toUpperCase(), url: u.href, body: text(body),
                      status: null, duration_ms: null, done: false, t0: performance.now() }
      log.push(entry)
      return entry
    }
    const finish = (entry, status) => {
      entry.status = status
      entry.duration_ms = performance.now() - entry.t0
      entry.done = true
    }
    const fetch = window.fetch
    if (fetch) {
      window.fetch = function (input, init) {
        const url = typeof input === "string" ? input : (input && input.url) || String(input)
        const u = keep(url)
        const result = fetch.apply(this, arguments)
        if (!u) return result
        const entry = record((init && init.method) || (input && input.method), u, init && init.body)
        return result.then(
          (response) => { finish(entry, response.status); return response },
          (error) => { finish(entry, null); throw error }
        )
      }
    }
    const open = XMLHttpRequest.prototype.open
    const send = XMLHttpRequest.prototype.send
    XMLHttpRequest.prototype.open = function (method, url) {
      this.__ashJourney = { method, url }
      return open.apply(this, arguments)
    }
    XMLHttpRequest.prototype.send = function (body) {
      const asked = this.__ashJourney
      const u = asked && keep(asked.url)
      if (u) {
        const entry = record(asked.method, u, body)
        this.addEventListener("loadend", () => finish(entry, this.status || null))
      }
      return send.apply(this, arguments)
    }
  })()
  """

  @drain """
  (all) => {
    const log = window.__ashJourneyRequests || []
    const out = []
    for (let i = log.length - 1; i >= 0; i--) {
      if (all || log[i].done) out.unshift(log.splice(i, 1)[0])
    }
    return out.map((e) => ({ method: e.method, url: e.url, body: e.body, status: e.status,
                             duration_ms: e.duration_ms }))
  }
  """

  @typedoc """
  A captured request: its app, method, URL, route, GraphQL operation and type
  (or `nil`), status and duration once known, where it was read from, the trace
  id it carried and when the run saw it.
  """
  @type t :: %{
          app: atom(),
          method: String.t(),
          url: String.t(),
          route: String.t(),
          operation: String.t() | nil,
          operation_type: String.t() | nil,
          status: non_neg_integer() | nil,
          duration_ms: number() | nil,
          source: :network | :page,
          trace_id: String.t() | nil,
          at: DateTime.t()
        }

  # --- Starting --------------------------------------------------------------------

  @doc """
  Starts capturing the requests the browser context of `conn` makes to the API
  origins of `apps` (`AshBrowserTests.Journeys.Apps`), or returns `nil` when none
  declares one. Call it from the process that walks the journey, before the
  context opens anything: the route it registers lives as long as that process.
  `opts`: `:run_id`, the run's id, named in each traced request's baggage.
  """
  @spec start!(struct(), [map()], keyword()) :: pid() | nil
  def start!(conn, apps, opts \\ []) do
    origins = origins(apps)

    if origins == %{} do
      nil
    else
      context = Fluffy.unwrap_and_return(conn, &Playwright.Page.context/1)
      {:ok, pid} = GenServer.start(__MODULE__, %{context: context, origins: origins})
      ExUnit.Callbacks.on_exit(fn -> stop(pid) end)

      source = String.replace(@page_script, "__ORIGINS__", JSON.encode!(Map.keys(origins)))

      {:ok, _} =
        BrowserContext.add_init_script(context, source)

      run_id = Keyword.get(opts, :run_id)

      {:ok, _} =
        BrowserContext.route(
          context,
          glob(origins),
          fn route, request -> route(route, request, pid, origins, run_id) end
        )

      pid
    end
  end

  defp origins(apps) do
    for app <- apps, origin <- app.api_origins, into: %{}, do: {origin, app}
  end

  # One API origin is routed alone; several, or a page that is one of them, are
  # filtered here, where each request's origin is read.
  defp glob(origins) do
    case Map.keys(origins) do
      [origin] -> origin <> "/**"
      _several -> "**"
    end
  end

  defp stop(pid) do
    if Process.alive?(pid), do: GenServer.stop(pid, :normal, @timeout)
  catch
    :exit, _gone -> :ok
  end

  @doc """
  Starts the step labelled `label`: what was captured before it is dropped, and
  the requests from now on are the step's, and say so in their baggage.
  """
  @spec step(pid() | nil, struct(), String.t()) :: :ok
  def step(nil, _conn, _label), do: :ok

  def step(pid, conn, label) do
    _ = drain(conn, true)
    GenServer.call(pid, {:step, label})
  end

  @doc """
  The requests captured since the last `take/3` or `step/3`. Only finished ones,
  unless `all?`, which also takes those still waiting for an answer.
  """
  @spec take(pid() | nil, struct(), boolean()) :: [t()]
  def take(pid, conn, all? \\ false)
  def take(nil, _conn, _all?), do: []
  def take(pid, conn, all?), do: GenServer.call(pid, {:take, drain(conn, all?), all?})

  defp drain(conn, all?) do
    case Frame.evaluate(AshBrowserTests.Settle.ids(conn).frame_id, @drain, all?) do
      {:ok, entries} when is_list(entries) -> AshBrowserTests.Browser.json_value(entries)
      _no_page -> []
    end
  catch
    :exit, _closed -> []
  end

  # --- The route -------------------------------------------------------------------

  defp route(route, request, pid, origins, run_id) do
    case Map.get(origins, origin(Request.url(request))) do
      nil ->
        :ok = Route.continue(route)

      app ->
        label = GenServer.call(pid, :label)
        headers = Request.headers(request)
        {headers, trace_id} = if app.trace?, do: trace(headers, label, run_id), else: {nil, nil}

        send(
          pid,
          {:routed,
           %{
             guid: request,
             app: app,
             method: Request.method(request),
             url: Request.url(request),
             body: Request.post_data(request),
             trace_id: trace_id || trace_id(Request.headers(request)["traceparent"]),
             at: DateTime.utc_now(),
             started: System.monotonic_time(:millisecond)
           }}
        )

        :ok =
          if headers, do: Route.continue(route, headers: headers), else: Route.continue(route)
    end

    :ok
  end

  defp trace(headers, label, run_id) do
    {headers, trace_id} =
      case Map.fetch(headers, "traceparent") do
        {:ok, traceparent} ->
          {headers, trace_id(traceparent)}

        :error ->
          trace_id = hex(16)
          {Map.put(headers, "traceparent", "00-#{trace_id}-#{hex(8)}-01"), trace_id}
      end

    entries =
      [{"journey.step", label}, {"journey.run", run_id}]
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Enum.map_join(",", fn {key, value} -> "#{key}=#{URI.encode_www_form(value)}" end)

    baggage =
      case {Map.get(headers, "baggage"), entries} do
        {_any, ""} -> Map.get(headers, "baggage")
        {nil, entries} -> entries
        {existing, entries} -> existing <> "," <> entries
      end

    headers = if baggage, do: Map.put(headers, "baggage", baggage), else: headers
    {headers, trace_id}
  end

  defp trace_id("00-" <> <<trace_id::binary-size(32), "-", _rest::binary>>), do: trace_id
  defp trace_id(_other), do: nil

  defp hex(bytes), do: bytes |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)

  defp origin(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host, port: port} when is_binary(host) ->
        default = URI.default_port(scheme)
        if port in [nil, default], do: "#{scheme}://#{host}", else: "#{scheme}://#{host}:#{port}"

      _other ->
        nil
    end
  end

  # --- The collector ---------------------------------------------------------------

  @impl GenServer
  def init(%{context: context, origins: origins}) do
    collector = self()

    BrowserContext.on(context, :response, fn response ->
      send(collector, {:answer, Response.request(response), %{status: Response.status(response)}})
    end)

    BrowserContext.on(context, :request_finished, fn request ->
      send(collector, {:answer, request, %{timing: Request.timing(request)[:response_end]}})
    end)

    BrowserContext.on(context, :request_failed, &send(collector, {:answer, &1, %{failed: true}}))
    {:ok, %{origins: origins, label: nil, entries: [], seen: []}}
  end

  @impl GenServer
  def handle_call(:label, _from, state), do: {:reply, state.label, state}

  def handle_call({:step, label}, _from, state),
    do: {:reply, :ok, %{state | label: label, entries: [], seen: []}}

  def handle_call({:take, page, all?}, _from, state) do
    known = length(state.seen)
    {page, paired} = pair(page, state.seen ++ state.entries, state.origins)
    {seen, entries} = Enum.split(paired, known)
    {done, pending} = Enum.split_with(entries, &(all? or &1.status != nil or &1.failed))
    taken = Enum.map(done, &captured(&1, :network)) ++ page

    {:reply, taken, %{state | entries: pending, seen: seen ++ done}}
  end

  @impl GenServer
  def handle_info({:routed, entry}, state) do
    entry = Map.merge(entry, %{status: nil, duration_ms: nil, failed: false, paired: false})
    {:noreply, %{state | entries: state.entries ++ [entry]}}
  end

  def handle_info({:answer, request, answer}, state),
    do: {:noreply, put_answer(state, request, answer)}

  def handle_info(_other, state), do: {:noreply, state}

  # An answer about a request the route never saw is about something else the
  # page loaded: the route hears of every API request before it goes out, so
  # before any answer about it.
  defp put_answer(state, guid, answer) do
    case Enum.find_index(state.entries, &(&1.guid == guid)) do
      nil -> state
      index -> %{state | entries: List.update_at(state.entries, index, &answer(&1, answer))}
    end
  end

  defp answer(entry, answer) do
    elapsed = System.monotonic_time(:millisecond) - entry.started

    entry
    |> then(&if(answer[:status], do: %{&1 | status: answer.status}, else: &1))
    |> then(&if(answer[:timing], do: %{&1 | duration_ms: answer.timing}, else: &1))
    |> then(
      &if(answer[:status] && &1.duration_ms == nil, do: %{&1 | duration_ms: elapsed}, else: &1)
    )
    |> then(&if(answer[:failed], do: %{&1 | failed: true}, else: &1))
  end

  # A page entry the network also saw (same method and URL, not yet paired) fills
  # in what the network lacks and is dropped; any other is a request only the page
  # saw.
  defp pair(page, seen, origins) do
    Enum.flat_map_reduce(page, seen, fn entry, seen ->
      method = String.upcase(to_string(entry["method"]))
      url = entry["url"]

      case Enum.find_index(seen, &(not &1.paired and &1.method == method and &1.url == url)) do
        nil ->
          case Map.get(origins, origin(url)) do
            nil -> {[], seen}
            app -> {[page_entry(entry, app, method)], seen}
          end

        index ->
          {[], List.update_at(seen, index, &%{&1 | paired: true})}
      end
    end)
  end

  defp page_entry(entry, app, method) do
    captured(
      %{
        app: app,
        method: method,
        url: entry["url"],
        body: entry["body"],
        status: entry["status"],
        duration_ms: entry["duration_ms"],
        trace_id: nil,
        at: DateTime.utc_now()
      },
      :page
    )
  end

  defp captured(entry, source) do
    path = URI.parse(entry.url).path || "/"
    {operation, type} = operation(entry, path)

    %{
      app: entry.app.name,
      method: entry.method,
      url: entry.url,
      route: route(path),
      operation: operation,
      operation_type: type,
      status: entry.status,
      duration_ms: entry.duration_ms,
      source: source,
      trace_id: entry.trace_id,
      at: entry.at
    }
  end

  defp operation(entry, path) do
    if path in entry.app.graphql_paths,
      do: graphql(entry.body, URI.parse(entry.url).query),
      else: {nil, nil}
  end

  # --- Naming a request ------------------------------------------------------------

  @doc """
  A request path as a route: each segment that is a UUID written `:uuid`, each
  that is an integer `:id`.

      iex> AshBrowserTests.Journeys.Requests.route("/api/items/42/notes/0b9a6e1c-1f6c-4a53-9d7c-6a4f3b8f2e10")
      "/api/items/:id/notes/:uuid"
  """
  @spec route(String.t()) :: String.t()
  def route(path) do
    path
    |> String.split("/")
    |> Enum.map_join("/", fn segment ->
      cond do
        Regex.match?(@uuid, segment) -> ":uuid"
        Regex.match?(@integer, segment) -> ":id"
        true -> segment
      end
    end)
  end

  @doc """
  The GraphQL operation a request names, and its type, from its JSON body (or,
  for a GET, its query string): the body's `operationName`, else the name the
  query gives; the type its query starts with (`query` for a bare selection
  set). `{nil, nil}` when it names none.

      iex> AshBrowserTests.Journeys.Requests.graphql(~s|{"query":"mutation UpdateItem($id: ID!) { x }"}|, nil)
      {"UpdateItem", "mutation"}
  """
  @spec graphql(String.t() | nil, String.t() | nil) :: {String.t() | nil, String.t() | nil}
  def graphql(body, query_string) do
    params =
      case body && JSON.decode(body) do
        {:ok, %{} = params} -> params
        _no_body -> if query_string, do: URI.decode_query(query_string), else: %{}
      end

    query = params["query"]

    {named, type} =
      cond do
        not is_binary(query) -> {nil, nil}
        match = Regex.run(@operation, query) -> {Enum.at(match, 2), Enum.at(match, 1)}
        String.starts_with?(String.trim_leading(query), "{") -> {nil, "query"}
        true -> {nil, nil}
      end

    operation =
      case params["operationName"] do
        name when is_binary(name) and name != "" -> name
        _none -> if named in [nil, ""], do: nil, else: named
      end

    {operation, operation && (type || "query")}
  end

  # --- Matching an expectation -----------------------------------------------------

  @doc "Whether captured request `request` is the one `expected` names (an `expect request:`)."
  @spec matches?(t(), tuple()) :: boolean()
  def matches?(request, {:graphql, operation, type}),
    do: request.operation == operation and request.operation_type == to_string(type)

  def matches?(request, {:http, method, route}),
    do: request.method == String.upcase(to_string(method)) and request.route == route

  @doc "How an `expect request:` names its request, for a failure message."
  @spec describe(tuple()) :: String.t()
  def describe({:graphql, operation, type}), do: "GraphQL #{type} #{operation}"
  def describe({:http, method, route}), do: "#{String.upcase(to_string(method))} #{route}"

  @doc """
  A captured request as the run manifest records it (`AshJourneys.Manifest.Step`'s
  `requests`), with `node` when it matched an `expect request` of the step.

  `trace_id` is the trace the request carried, and `server` the span of its own
  trace that the backend recorded for it, when the step read one. Both are kept
  only as W3C ids (lower-case hex, not all zeros); anything else is left out, so
  the manifest never claims a server span it cannot name.

      iex> AshBrowserTests.Journeys.Requests.manifest_entry(%{
      ...>   app: :main, method: "POST", route: "/graphql", source: :network,
      ...>   operation: nil, operation_type: nil, status: 200,
      ...>   trace_id: "4bf92f3577b34da6a3ce929d0e0e4736",
      ...>   server: %{trace_id: "4bf92f3577b34da6a3ce929d0e0e4736", span_id: "00f067aa0ba902b7"}
      ...> })["server"]
      %{"trace_id" => "4bf92f3577b34da6a3ce929d0e0e4736", "span_id" => "00f067aa0ba902b7"}
  """
  @spec manifest_entry(t()) :: map()
  def manifest_entry(request) do
    %{
      "app" => Atom.to_string(request.app),
      "method" => request.method,
      "route" => request.route,
      "source" => Atom.to_string(request.source)
    }
    |> put("operation", request.operation)
    |> put("operation_type", request.operation_type)
    |> put("status", request.status)
    |> put("duration_ms", request[:duration_ms] && round_ms(request.duration_ms))
    |> put("node", request[:node])
    |> put("trace_id", w3c_id(request[:trace_id], 32))
    |> put("server", server(request[:server]))
  end

  defp server(%{trace_id: trace_id, span_id: span_id}) do
    with trace_id when is_binary(trace_id) <- w3c_id(trace_id, 32),
         span_id when is_binary(span_id) <- w3c_id(span_id, 16) do
      %{"trace_id" => trace_id, "span_id" => span_id}
    end
  end

  defp server(_other), do: nil

  defp w3c_id(id, length) when is_binary(id) and byte_size(id) == length do
    if id =~ ~r/\A[0-9a-f]+\z/ and id != String.duplicate("0", length), do: id
  end

  defp w3c_id(_id, _length), do: nil

  defp put(map, _key, nil), do: map
  defp put(map, key, value), do: Map.put(map, key, value)

  defp round_ms(ms) when is_float(ms), do: Float.round(ms, 1)
  defp round_ms(ms), do: ms

  # --- HAR -------------------------------------------------------------------------

  @doc """
  The run's captured requests as a HAR 1.2 log, redacted: each entry has its
  method, its URL with the query string's values replaced, its status and time,
  and none of its headers, cookies or bodies. Each entry's `comment` names the
  step that made it. `steps` is `[{step label, [request]}]`.
  """
  @spec har([{String.t(), [t()]}], map()) :: map()
  def har(steps, browser) do
    entries =
      for {label, requests} <- steps, request <- requests do
        %{
          "startedDateTime" => DateTime.to_iso8601(request.at),
          "time" => request.duration_ms || 0,
          "comment" => label,
          "request" => %{
            "method" => request.method,
            "url" => redact_url(request.url),
            "httpVersion" => "",
            "headers" => [],
            "queryString" => [],
            "cookies" => [],
            "headersSize" => -1,
            "bodySize" => -1
          },
          "response" => %{
            "status" => request.status || 0,
            "statusText" => "",
            "httpVersion" => "",
            "headers" => [],
            "cookies" => [],
            "content" => %{"size" => -1, "mimeType" => ""},
            "redirectURL" => "",
            "headersSize" => -1,
            "bodySize" => -1
          },
          "cache" => %{},
          "timings" => %{"send" => 0, "wait" => request.duration_ms || 0, "receive" => 0}
        }
      end

    %{
      "log" => %{
        "version" => "1.2",
        "creator" => %{"name" => "ash_browser_tests", "version" => version()},
        "browser" => %{"name" => browser.name, "version" => browser.version},
        "entries" => entries
      }
    }
  end

  defp redact_url(url) do
    uri = URI.parse(url)

    query =
      uri.query &&
        uri.query
        |> URI.query_decoder()
        |> Enum.map_join("&", fn {key, _value} -> URI.encode_www_form(key) <> "=redacted" end)

    URI.to_string(%{uri | query: query, fragment: nil, userinfo: nil})
  end

  defp version do
    case Application.spec(:ash_browser_tests, :vsn) do
      nil -> "0.0.0"
      vsn -> to_string(vsn)
    end
  end
end

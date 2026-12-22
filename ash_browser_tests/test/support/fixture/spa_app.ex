defmodule AshBrowserTests.Fixture.SpaApp do
  @moduledoc false
  # A single-page app on a port of its own, for the runner's navigation and
  # session defaults (`AshBrowserTests.Journeys.Navigation`,
  # `AshBrowserTests.Journeys.SessionProvider`). The suite starts it once
  # (`start!/0`).
  #
  #   * `GET /items/<id>` and `GET /items/<id>/details` serve one shell page; its
  #     script routes on the path and again on each `popstate`. On boot it asks
  #     `GET /api/me` (the boot gate), unless the item is set not to boot, then
  #     posts `/api/shared-session` after `cookie_ms`, which sets the cookie
  #     `spa_shared`;
  #   * an item set to drop loads has its next document loads fail the way the
  #     browser reports a broken network, `net::ERR_…` (`drop_loads/2`). Each
  #     is sent round a redirect loop until the browser gives up with
  #     `net::ERR_TOO_MANY_REDIRECTS`: a connection cut with no answer would
  #     do, but a browser retries that on its own when it had the socket open
  #     in advance, so how many loads it costs would be up to the browser;
  #   * `GET /api/items/<id>` answers only a browser whose `spa_auth` cookie and
  #     `x-spa-token` header (from `localStorage["spa.token"]`) are a session
  #     `mint/1` made, before it expired. Its route also says the token
  #     (`GET /api/seen/<token>`), and the page shows it, so a run that leaks it
  #     anywhere is caught.
  #
  # Every answer closes its connection.

  @behaviour Plug

  @store __MODULE__.Store

  def start! do
    {:ok, _} =
      Agent.start(fn -> %{items: %{}, sessions: %{}, loads: %{}, port: nil} end, name: @store)

    {:ok, server} =
      Bandit.start_link(
        plug: __MODULE__,
        scheme: :http,
        ip: {127, 0, 0, 1},
        port: 0,
        startup_log: false
      )

    Process.unlink(server)
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    Agent.update(@store, &%{&1 | port: port})
    :ok
  end

  def url, do: "http://127.0.0.1:#{Agent.get(@store, & &1.port)}"
  def origin, do: url()

  def put_item(title, opts \\ []) do
    id = System.unique_integer([:positive, :monotonic])

    item = %{
      id: id,
      title: title,
      boots: Keyword.get(opts, :boots, true),
      cookie_ms: Keyword.get(opts, :cookie_ms, 100),
      drop: 0
    }

    Agent.update(@store, &put_in(&1, [:items, id], item))
    item
  end

  def drop_loads(%{id: id}, n), do: Agent.update(@store, &put_in(&1, [:items, id, :drop], n))

  # The item last put with `title`.
  def find(title) do
    Agent.get(@store, fn state ->
      state.items |> Map.values() |> Enum.filter(&(&1.title == title)) |> Enum.max_by(& &1.id)
    end)
  end

  # Document loads of the item's pages that were answered.
  def loads(%{id: id}), do: Agent.get(@store, &Map.get(&1.loads, id, 0))

  # A session the app accepts until `ttl_ms` from now: a token for storage and a
  # cookie value, both secrets.
  def mint(ttl_ms) do
    token = "tok" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
    cookie = "ck" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
    expires_at = DateTime.add(DateTime.utc_now(), ttl_ms, :millisecond)

    Agent.update(
      @store,
      &put_in(&1, [:sessions, token], %{cookie: cookie, expires_at: expires_at})
    )

    %{token: token, cookie: cookie, expires_at: expires_at}
  end

  # --- The server ------------------------------------------------------------------

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    conn = Plug.Conn.put_resp_header(conn, "connection", "close")

    case {conn.method, conn.path_info} do
      {"GET", ["items", _id | rest]}
      when rest in [[], ["details"]] and conn.query_string == "loop" ->
        loop(conn)

      {"GET", ["items", id | rest]} when rest in [[], ["details"]] ->
        page(conn, id)

      {"GET", ["api", "me"]} ->
        json(conn, 200, %{"ok" => true})

      {"POST", ["api", "shared-session"]} ->
        shared(conn)

      {"GET", ["api", "items", id]} ->
        item(conn, id)

      {"GET", ["api", "seen", _token]} ->
        json(conn, 200, %{})

      _other ->
        json(conn, 404, %{"error" => "not found"})
    end
  end

  defp page(conn, id) do
    case lookup(id) do
      nil ->
        Plug.Conn.send_resp(conn, 404, "not found")

      %{drop: drop} = item when drop > 0 ->
        Agent.update(@store, &put_in(&1, [:items, item.id, :drop], drop - 1))
        loop(conn)

      item ->
        Agent.update(@store, fn state ->
          %{state | loads: Map.update(state.loads, item.id, 1, &(&1 + 1))}
        end)

        conn
        |> Plug.Conn.put_resp_header("content-type", "text/html; charset=utf-8")
        |> Plug.Conn.send_resp(200, shell(item))
    end
  end

  defp loop(conn) do
    conn
    |> Plug.Conn.put_resp_header("location", conn.request_path <> "?loop")
    |> Plug.Conn.send_resp(302, "")
  end

  defp shared(conn) do
    conn
    |> Plug.Conn.put_resp_header("set-cookie", "spa_shared=1; Path=/; SameSite=Lax")
    |> Plug.Conn.send_resp(204, "")
  end

  defp item(conn, id) do
    conn = Plug.Conn.fetch_cookies(conn)
    token = conn |> Plug.Conn.get_req_header("x-spa-token") |> List.first()
    session = token && Agent.get(@store, &Map.get(&1.sessions, token))

    cond do
      session == nil ->
        json(conn, 401, %{"error" => "no session"})

      conn.cookies["spa_auth"] != session.cookie ->
        json(conn, 401, %{"error" => "no session cookie"})

      DateTime.compare(session.expires_at, DateTime.utc_now()) != :gt ->
        json(conn, 401, %{"error" => "expired"})

      item = lookup(id) ->
        json(conn, 200, %{"title" => item.title})

      true ->
        json(conn, 404, %{"error" => "no such item"})
    end
  end

  defp lookup(id) do
    case Integer.parse(id) do
      {id, ""} -> Agent.get(@store, &get_in(&1, [:items, id]))
      _other -> nil
    end
  end

  defp json(conn, status, body) do
    conn
    |> Plug.Conn.put_resp_header("content-type", "application/json")
    |> Plug.Conn.send_resp(status, Jason.encode!(body))
  end

  defp shell(item) do
    """
    <!doctype html>
    <html lang="en">
    <head><meta charset="utf-8"><title>Single-page app</title></head>
    <body>
    <main id="app"><p>Loading</p></main>
    <script>
      const boots = #{item.boots}
      const token = () => localStorage.getItem("spa.token") || ""
      const api = (path, init = {}) =>
        fetch(path, { ...init, headers: { ...(init.headers || {}), "x-spa-token": token() } })
      const esc = (text) => String(text).replace(/[&<>"]/g, (c) => "&#" + c.charCodeAt(0) + ";")

      async function render() {
        const app = document.getElementById("app")
        const m = location.pathname.match(/^\\/items\\/(\\d+)(\\/details)?$/)
        if (!m) { app.innerHTML = "<p>Not found</p>"; return }
        api("/api/seen/" + encodeURIComponent(token()))
        const res = await api("/api/items/" + m[1])
        if (res.status !== 200) {
          app.innerHTML = '<p data-testid="spa-title">Signed out (' + res.status + ')</p>'
          return
        }
        const item = await res.json()
        const debug = '<p data-testid="spa-debug">Session ' + esc(token()) + '</p>'
        app.innerHTML = m[2]
          ? '<h1 data-testid="spa-details">Details of ' + esc(item.title) + '</h1>' + debug
          : '<h1 data-testid="spa-title">' + esc(item.title) + '</h1>' + debug
      }

      addEventListener("popstate", render)

      ;(async () => {
        if (!boots) return
        await api("/api/me")
        setTimeout(() => fetch("/api/shared-session", { method: "POST" }), #{item.cookie_ms})
        render()
      })()
    </script>
    </body>
    </html>
    """
  end
end

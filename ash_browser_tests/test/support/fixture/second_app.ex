defmodule AshBrowserTests.Fixture.SecondApp do
  @moduledoc false
  # A second app that is not drawn with A2UI: plain HTML and a little JavaScript,
  # served by an `AshBrowserTests.Fake` on a port of its own, with its items in an
  # agent. The suite starts it once (`start!/0`).
  #
  #   * `GET /sign-in?as=<role>` signs the browser in with a cookie;
  #   * `GET /items/<id>` is an item's page: a title field, a status select, a
  #     Save button (its name in the browser's language), a saved message and the
  #     item's row. Save posts the GraphQL mutation `UpdateItem` (the title) and
  #     then `PATCH /api/items/<id>` (the status); the row shows both once they
  #     are answered;
  #   * `POST /graphql` and `PATCH /api/items/<id>` answer only a signed-in
  #     browser. A patched item becomes visible elsewhere a moment later
  #     (`visible_at`), as a system that publishes its changes would.

  alias AshBrowserTests.Fake

  @server __MODULE__.Server
  @store __MODULE__.Store
  @cookie "second_session"
  @publish_ms 400

  def start! do
    {:ok, _} = Agent.start(fn -> %{} end, name: @store)
    {:ok, _} = Fake.start_link(name: @server, handler: &handle/2)
    :ok
  end

  def url, do: Fake.url(@server)
  def requests, do: Fake.requests(@server)

  def put_item(title) do
    id = System.unique_integer([:positive])
    item = %{id: id, title: title, status: "open", visible_at: nil}
    Agent.update(@store, &Map.put(&1, id, item))
    item
  end

  def item(id), do: Agent.get(@store, &Map.get(&1, id))

  defp update(id, fun), do: Agent.get_and_update(@store, &update(&1, id, fun))

  defp update(items, id, fun) do
    case Map.fetch(items, id) do
      {:ok, item} ->
        item = fun.(item)
        {item, Map.put(items, id, item)}

      :error ->
        {nil, items}
    end
  end

  # --- The server ------------------------------------------------------------------

  defp handle(%{method: "GET", path: "/sign-in", query: query}, data) do
    role = URI.decode_query(query || "")["as"] || ""
    cookie = "#{@cookie}=#{URI.encode_www_form(role)}; Path=/; SameSite=Lax"

    {{200, [{"content-type", "text/html; charset=utf-8"}, {"set-cookie", cookie}],
      page("Signed in", "<p>Signed in.</p>")}, data}
  end

  defp handle(%{method: "GET", path: "/items/" <> id} = request, data) do
    with {:ok, role} <- signed_in(request),
         {id, ""} <- Integer.parse(id),
         %{} = item <- item(id) do
      {{200, [{"content-type", "text/html; charset=utf-8"}], item_page(item, role, request)},
       data}
    else
      _no ->
        {{404, [{"content-type", "text/html"}], page("Not found", "<p>Not found.</p>")}, data}
    end
  end

  defp handle(%{method: "POST", path: "/graphql", json: json} = request, data) do
    with {:ok, _role} <- signed_in(request),
         %{"operationName" => "UpdateItem", "variables" => %{"id" => id, "title" => title}} <-
           json,
         %{} <- update(to_integer(id), &%{&1 | title: title}) do
      {json(200, %{"data" => %{"updateItem" => %{"id" => to_string(id)}}}), data}
    else
      {:error, :signed_out} -> {json(401, %{"errors" => [%{"message" => "signed out"}]}), data}
      _other -> {json(200, %{"errors" => [%{"message" => "unknown operation"}]}), data}
    end
  end

  defp handle(%{method: "PATCH", path: "/api/items/" <> id, json: json} = request, data) do
    with {:ok, _role} <- signed_in(request),
         %{"status" => status} <- json,
         at = DateTime.add(DateTime.utc_now(), @publish_ms, :millisecond),
         %{} = item <- update(to_integer(id), &%{&1 | status: status, visible_at: at}) do
      {json(200, %{"id" => item.id, "status" => item.status}), data}
    else
      {:error, :signed_out} -> {json(401, %{"error" => "signed out"}), data}
      _other -> {json(404, %{"error" => "no such item"}), data}
    end
  end

  defp handle(%{path: "/favicon.ico"}, data), do: {{204, [], ""}, data}
  defp handle(_request, data), do: {json(404, %{"error" => "not found"}), data}

  defp signed_in(%{headers: headers}) do
    cookies = headers |> Map.get("cookie", "") |> Plug.Conn.Cookies.decode()

    case cookies[@cookie] do
      role when is_binary(role) and role != "" -> {:ok, role}
      _none -> {:error, :signed_out}
    end
  end

  defp to_integer(id) when is_integer(id), do: id

  defp to_integer(id) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} -> id
      _other -> nil
    end
  end

  defp to_integer(_id), do: nil

  defp json(status, body),
    do: {status, [{"content-type", "application/json"}], Jason.encode!(body)}

  # --- The pages -------------------------------------------------------------------

  defp french?(%{headers: headers}),
    do: headers |> Map.get("accept-language", "") |> String.starts_with?("fr")

  defp item_page(item, role, request) do
    save = if french?(request), do: "Enregistrer", else: "Save"
    status = fn value -> if value == item.status, do: " selected", else: "" end
    esc = &Plug.HTML.html_escape/1

    page("Item", """
    <h1>Item</h1>
    <p>Signed in as #{esc.(role)}.</p>
    <label for="title">Title</label>
    <input id="title" data-testid="item-title" value="#{esc.(item.title)}">
    <label for="status">Status</label>
    <select id="status" data-testid="item-status">
      <option value="open"#{status.("open")}>Open</option>
      <option value="done"#{status.("done")}>Done</option>
    </select>
    <button type="button" id="save">#{save}</button>
    <p data-testid="item-saved" aria-live="polite"></p>
    <section data-testid="item-notes">
      <input data-testid="section-text" aria-label="Notes">
      <button type="button" data-testid="section-clear">Clear</button>
    </section>
    <section data-testid="item-tags">
      <input data-testid="section-text" aria-label="Tags">
      <button type="button" data-testid="section-clear">Clear</button>
    </section>
    <table data-testid="item-list">
      <tr data-testid="item-row" data-key="#{item.id}">
        <td class="title">#{esc.(item.title)}</td>
        <td class="status">#{if item.status == "done", do: "Done", else: "Open"}</td>
      </tr>
    </table>
    <script>
      const id = #{item.id}
      const field = (testid) => document.querySelector(`[data-testid="${testid}"]`)
      for (const button of document.querySelectorAll('[data-testid="section-clear"]')) {
        button.addEventListener("click", () => {
          button.closest("section").querySelector('[data-testid="section-text"]').value = ""
        })
      }
      document.getElementById("save").addEventListener("click", async () => {
        const title = field("item-title").value
        const status = field("item-status").value
        const mutation = "mutation UpdateItem($id: ID!, $title: String!) { updateItem(id: $id, title: $title) { id } }"
        const graphql = await fetch("/graphql", {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ operationName: "UpdateItem", query: mutation, variables: { id: String(id), title } })
        })
        const patch = await fetch(`/api/items/${id}`, {
          method: "PATCH",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ status })
        })
        if (graphql.ok && patch.ok) {
          const row = document.querySelector(`[data-testid="item-row"][data-key="${id}"]`)
          row.querySelector(".title").textContent = title
          row.querySelector(".status").textContent = status === "done" ? "Done" : "Open"
          field("item-saved").textContent = "Saved"
        }
      })
    </script>
    """)
  end

  defp page(title, body) do
    """
    <!doctype html>
    <html lang="en">
    <head><meta charset="utf-8"><title>#{title}</title></head>
    <body>
    #{body}
    </body>
    </html>
    """
  end
end

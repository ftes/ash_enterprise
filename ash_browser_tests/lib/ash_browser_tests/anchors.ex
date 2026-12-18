defmodule AshBrowserTests.Anchors do
  @moduledoc """
  Driving a table through its manifest anchors (`AshA2ui.Manifest`'s `anchors`):
  find an anchor's control, say why it cannot be used, click it, read the A2UI
  data model at the anchor's state path, read a revealed list, and go back in
  the browser's history.

  An anchor is found by its manifest `selector`, never by its text, through
  shadow roots (`AshBrowserTests.Browser.walker/0`), inside a shown row when it
  acts on one. A control that cannot be used is never clicked: `control/3` says
  whether it is `:absent`, `:hidden` or `:disabled`, and the caller fails the
  step with that reason.

  The data model is the one the AshA2ui hook bound to the surface's
  `<a2ui-surface>` element (`surface.dataModel`), as
  `AshBrowserTests.Journeys.Evidence` reads it.
  """

  alias AshBrowserTests.Browser
  alias AshBrowserTests.Settle

  @connection PlaywrightEx.Supervisor.Connection
  @wait_ms 15_000
  @poll_ms 100

  @doc "How long `await/3` waits for an effect, in milliseconds."
  @spec wait_ms() :: pos_integer()
  def wait_ms, do: @wait_ms

  @doc """
  Whether the control `selector` names (inside a shown element `scope` names,
  when given) can be used: `:ready`, or why not: `:absent` (nothing matches),
  `:hidden` (nothing that matches is shown) or `:disabled` (the native control
  under the one shown is disabled).
  """
  @spec control(struct(), String.t() | nil, String.t()) ::
          :ready | :absent | :hidden | :disabled
  def control(conn, scope, selector) do
    {conn, _state} = Settle.wait!(conn)

    expression = """
    (() => {
      #{Browser.walker()}
      #{helpers_js()}
      const found = candidates(#{Jason.encode!(scope)}, #{Jason.encode!(selector)})
      if (found.length === 0) return "absent"
      const shownOne = found.find(shown)
      if (!shownOne) return "hidden"
      return disabled(shownOne) ? "disabled" : "ready"
    })()
    """

    case eval(conn, expression) do
      status when status in ~w(ready absent hidden disabled) -> String.to_existing_atom(status)
      :navigating -> :absent
      other -> raise ExUnit.AssertionError, message: "the page answered #{inspect(other)}"
    end
  end

  @doc """
  Waits up to `wait_ms/0` for the control to be `:ready` (a page renders its
  controls a round trip after it connects), and returns the last status.
  """
  @spec await_control(struct(), String.t() | nil, String.t()) ::
          :ready | :absent | :hidden | :disabled
  def await_control(conn, scope, selector), do: await_control(conn, scope, selector, deadline())

  defp await_control(conn, scope, selector, deadline) do
    case control(conn, scope, selector) do
      :ready ->
        :ready

      status ->
        if System.monotonic_time(:millisecond) < deadline do
          Process.sleep(@poll_ms)
          await_control(conn, scope, selector, deadline)
        else
          status
        end
    end
  end

  @doc """
  Clicks the native control the shown element `selector` names stands for
  (inside a shown `scope`, when given): the element itself when it is a native
  control, else the control its own shadow root renders, else the first native
  control under it — a summary card's own link, never a link slotted into it.
  Returns `false` when there is none to click.
  """
  @spec click(struct(), String.t() | nil, String.t()) :: boolean()
  def click(conn, scope, selector) do
    expression = """
    (() => {
      #{Browser.walker()}
      #{helpers_js()}
      const el = candidates(#{Jason.encode!(scope)}, #{Jason.encode!(selector)}).find(shown)
      if (!el || disabled(el)) return false
      native(el).click()
      return true
    })()
    """

    eval(conn, expression) == true
  end

  @doc """
  What the page holds now: its `href`, and the value of the data model of the
  surface whose A2UI surface id is `surface_id` at `path` (`nil` reads none).
  `{:error, reason}` when the surface's element is not on the page once, or its
  data model cannot be read.
  """
  @spec read(struct(), String.t(), String.t() | nil) ::
          {:ok, %{href: String.t(), value: term()}} | {:error, String.t()}
  def read(conn, surface_id, path) do
    expression = """
    (() => {
      const surface = #{Jason.encode!(surface_id)}
      const path = #{Jason.encode!(path)}
      const bound = []
      const walk = (root) => {
        for (const el of root.querySelectorAll("*")) {
          if (el.localName === "a2ui-surface" && el.surface && el.surface.id === surface) bound.push(el)
          if (el.shadowRoot) walk(el.shadowRoot)
        }
      }
      walk(document)
      const out = {href: window.location.href, found: bound.length, value: null, error: null}
      if (bound.length !== 1 || path === null) return out
      try {
        const value = bound[0].surface.dataModel.get(path)
        out.value = value === undefined ? null : JSON.parse(JSON.stringify(value))
      } catch (e) {
        out.error = String(e && e.message || e)
      }
      return out
    })()
    """

    case eval(conn, expression) do
      %{"error" => error} when is_binary(error) ->
        {:error, "the data model of surface #{inspect(surface_id)} could not be read: #{error}"}

      %{"found" => 1, "href" => href, "value" => value} ->
        {:ok, %{href: href, value: value}}

      %{"found" => 0, "href" => href} when is_nil(path) ->
        {:ok, %{href: href, value: nil}}

      %{"found" => found, "href" => href} ->
        {:error,
         "surface #{inspect(surface_id)} is bound #{found} times on the page, not once " <>
           "(the page is at #{URI.parse(href).path})"}

      :navigating ->
        {:error, "the page is navigating"}

      other ->
        {:error, "the page answered #{inspect(other, limit: 5)}"}
    end
  end

  @doc """
  Polls `read/3` until `done?` holds for what it read, for up to `wait_ms/0`:
  `{:ok, read}` with the first read that does, or `{:timeout, last}` with the
  last one (`{:error, reason}` when the page could not be read).
  """
  @spec await(struct(), String.t(), String.t() | nil, (map() -> boolean())) ::
          {:ok, map()} | {:timeout, map() | {:error, String.t()}}
  def await(conn, surface_id, path, done?),
    do: await(conn, surface_id, path, done?, deadline())

  defp await(conn, surface_id, path, done?, deadline) do
    read = read(conn, surface_id, path)

    cond do
      match?({:ok, _}, read) and done?.(elem(read, 1)) ->
        read

      System.monotonic_time(:millisecond) < deadline ->
        Process.sleep(@poll_ms)
        await(conn, surface_id, path, done?, deadline)

      true ->
        {:timeout, if(match?({:ok, _}, read), do: elem(read, 1), else: read)}
    end
  end

  @doc """
  The texts of the list `selector` names inside a shown `scope` (a revealed
  list: its `li` items, or its own text when it has none), or `nil` when no
  shown element matches. Waits up to `wait_ms/0` for one to render.
  """
  @spec list(struct(), String.t() | nil, String.t()) :: [String.t()] | nil
  def list(conn, scope, selector), do: list(conn, scope, selector, deadline())

  defp list(conn, scope, selector, deadline) do
    expression = """
    (() => {
      #{Browser.walker()}
      #{helpers_js()}
      const el = candidates(#{Jason.encode!(scope)}, #{Jason.encode!(selector)}).find(shown)
      if (!el) return null
      const items = deep(el, "li")
      return (items.length ? items : [el]).map((li) => li.textContent.trim()).filter((t) => t !== "")
    })()
    """

    case eval(conn, expression) do
      items when is_list(items) ->
        items

      _none ->
        if System.monotonic_time(:millisecond) < deadline do
          Process.sleep(@poll_ms)
          list(conn, scope, selector, deadline)
        end
    end
  end

  @doc """
  Goes back one entry in the browser's history, as the Back button does.

  The driver presses Back and answers once the page it leads to is committed, whether
  that is a new document or the same one at another address. `history.back()` run in the
  page cannot say that: the navigation it starts may destroy the page before the page has
  answered, and the call then fails although Back worked.

  It leaves the page at once, as the button does. In a test whose pages share its one
  sandboxed connection, wait for the page to settle first (`AshBrowserTests.Settle.wait!/2`):
  a read cut off while it holds that connection takes the connection with it.
  """
  @spec back(struct()) :: struct()
  def back(conn) do
    message = %{guid: conn.page_id, method: :go_back, params: %{wait_until: :commit}}

    case PlaywrightEx.Connection.send(@connection, message, @wait_ms) do
      %{error: error} ->
        raise ExUnit.AssertionError, message: "the browser did not go back: #{inspect(error)}"

      _went_back ->
        conn
    end
  end

  defp helpers_js do
    """
    #{Browser.native()}
    const box = (el) => !!(el.offsetParent || el.getClientRects().length)
    const shown = (el) => box(el) || [...el.children, ...(el.shadowRoot ? el.shadowRoot.children : [])].some(shown)
    const disabled = (el) => {
      const target = native(el)
      return !!(target.disabled || target.getAttribute("aria-disabled") === "true" ||
        el.hasAttribute("disabled") || el.getAttribute("aria-disabled") === "true")
    }
    const candidates = (scope, selector) => {
      const scopes = scope === null ? [document] : deep(document, scope).filter(shown)
      return scopes.flatMap((root) => deep(root, selector))
    }
    """
  end

  defp deadline, do: System.monotonic_time(:millisecond) + @wait_ms

  # A page that is navigating (a history back, a live redirect) has no context to
  # evaluate in: that reads as nothing yet, and the callers' polls read again.
  defp eval(conn, expression) do
    parent = self()
    ref = make_ref()
    PhoenixTest.Playwright.evaluate(conn, expression, &send(parent, {ref, &1}))

    receive do
      {^ref, result} -> result
    after
      5_000 -> raise ExUnit.AssertionError, message: "the page did not answer evaluate"
    end
  rescue
    error ->
      if Exception.message(error) =~ ~r/context was destroyed|navigat/i,
        do: :navigating,
        else: reraise(error, __STACKTRACE__)
  end
end

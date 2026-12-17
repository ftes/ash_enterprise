defmodule AshBrowserTests.Settle do
  @moduledoc """
  Whether a page has finished what it was doing, so a screenshot or an
  expectation sees an outcome and not the moment before it.

  Playwright's screenshot expectation waits for two identical consecutive
  frames. That is not enough on its own: a pending state can hold still for
  longer than two frames. An A2UI action writes `/ui/feedback =
  %{kind: "pending"}` the moment it is clicked, and its row-action button is
  disabled and busy until the answer lands, a round trip later; with
  animations stopped, that "Working…" frame is perfectly stable.

  The wait has two parts, both read from the page. Until every LiveView root
  (`[data-phx-session]`) is `phx-connected`, the page is waiting on its server
  to answer its join, and the `:timeout` is not spent: before this split a
  loaded host spent the whole budget on the join, on a page that settled
  moments later. A join LiveView gave up on (the root shows `phx-error`, for a
  crash and for a timeout alike) still counts as joining, because LiveView
  reloads the page and joins again by itself, and under load the second join
  is the one that answers. Those retries have no end of their own, so the join
  has `:join_timeout`; the failure then says whether the root showed
  `phx-error`. Once every root has joined, the page has `:timeout` to settle.

  The page is settled when every one of these holds for `:frames`
  consecutive animation frames:

    * the document has loaded and `document.fonts` is `"loaded"`;
    * every LiveView root (`[data-phx-session]`) is `phx-connected`, and no
      element carries a `phx-*-loading` class (an event not yet acknowledged);
    * no A2UI surface is still showing its bootstrap skeleton
      (`[data-ash-a2ui-skeleton]`), and no A2UI hook container carries
      `data-a2ui-pending` (a call sent and not yet answered);
    * no A2UI surface's data model has `/ui/feedback/kind == "pending"` (an
      outcome-bearing action not yet answered, including the slow `TIMEOUT`
      notice) or `/ui/loading == true` (a query or report fetch in flight).
      The model is read through each `<a2ui-surface>` element's
      `surface.dataModel`, which the AshA2ui hook binds; an `ash_a2ui` that
      sets `data-a2ui-pending` makes this read redundant, one that does not
      needs it;
    * nothing in the composed tree, shadow roots included, is
      `aria-busy="true"` (busy buttons, the skeleton);
    * nothing carries `data-a2ui-flashed` (a document's three-second flash on
      the value it just scrolled to);
    * every `<img>` has finished loading.

  `data-a2ui-live` is not a settle signal: it marks a link the surface
  declared live (a LiveView navigation), whatever the page is doing.
  """

  alias PhoenixTest.Playwright
  alias PlaywrightEx.Frame

  # What the wait throws when the page joined and did not settle, before the
  # state it read.
  @unsettled "ash_browser_tests:unsettled:"

  @probe """
  () => {
    const all = []
    const walk = (root) => {
      for (const el of root.querySelectorAll("*")) {
        all.push(el)
        if (el.shadowRoot) walk(el.shadowRoot)
      }
    }
    walk(document)
    const loadingClasses = [
      "phx-click-loading", "phx-submit-loading", "phx-change-loading",
      "phx-keyup-loading", "phx-keydown-loading", "phx-focus-loading",
      "phx-blur-loading", "phx-hook-loading"
    ]
    const errorClasses = ["phx-error", "phx-client-error", "phx-server-error"]
    const views = [...document.querySelectorAll("[data-phx-session]")]
    const surfaces = all
      .filter((el) => el.localName === "a2ui-surface" && el.surface && el.surface.dataModel)
      .map((el) => {
        const get = (path) => {
          try { return el.surface.dataModel.get(path) } catch (_e) { return undefined }
        }
        return {
          feedback: get("/ui/feedback/kind") ?? null,
          loading: get("/ui/loading") === true
        }
      })
    const state = {
      ready: document.readyState,
      fonts: document.fonts ? document.fonts.status : "loaded",
      views: views.length,
      unconnected: views.filter((el) => !el.classList.contains("phx-connected")).length,
      errored: views.filter((el) => errorClasses.some((c) => el.classList.contains(c))).length,
      lv_loading: all.filter((el) => loadingClasses.some((c) => el.classList.contains(c))).length,
      skeleton: all.filter((el) => el.hasAttribute("data-ash-a2ui-skeleton")).length,
      pending_marks: all.filter((el) => el.hasAttribute("data-a2ui-pending")).length,
      surfaces: surfaces.length,
      pending: surfaces.filter((s) => s.feedback === "pending").length,
      loading: surfaces.filter((s) => s.loading).length,
      busy: all.filter((el) => el.getAttribute("aria-busy") === "true").length,
      flashed: all.filter((el) => el.hasAttribute("data-a2ui-flashed")).length,
      images: [...document.images].filter((img) => !img.complete).length,
      feedback: surfaces.map((s) => s.feedback)
    }
    state.settled =
      state.ready === "complete" && state.fonts === "loaded" && state.unconnected === 0 &&
      state.lv_loading === 0 && state.skeleton === 0 && state.pending_marks === 0 &&
      state.pending === 0 && state.loading === 0 && state.busy === 0 &&
      state.flashed === 0 && state.images === 0
    return state
  }
  """

  # The predicate `wait_for_function` polls once per animation frame: settled
  # for `frames` frames in a row, counted under a token so two waits never
  # share a count. The budget runs from the moment every LiveView root has
  # joined, and starts again if one leaves or LiveView reloads the page; when it
  # runs out the wait throws, with the state, for `wait!/2` to report.
  @wait """
  ({token, frames, budget}) => {
    const probe = (#{@probe})
    const state = probe()
    const now = performance.now()
    const prior = window.__ashBrowserTestsSettle
    const mark = prior && prior.token === token ? prior : {token, count: 0, joinedAt: null}
    window.__ashBrowserTestsSettle = mark
    if (state.unconnected > 0) {
      mark.joinedAt = null
      mark.count = 0
      return false
    }
    if (mark.joinedAt === null) mark.joinedAt = now
    mark.count = state.settled ? mark.count + 1 : 0
    if (mark.count >= frames) return state
    if (now - mark.joinedAt > budget) throw new Error(#{inspect(@unsettled)} + JSON.stringify(state))
    return false
  }
  """

  @type state :: %{optional(String.t()) => term()}

  @doc "The page's state now, as the settle wait reads it (`\"settled\"` among it)."
  @spec probe(struct()) :: state()
  def probe(conn) do
    case Frame.evaluate(frame_id(conn), expression: @probe, is_function: true, timeout: 5_000) do
      {:ok, state} ->
        stringify(state)

      {:error, error} ->
        raise ExUnit.AssertionError, message: "settle probe failed: #{inspect(error)}"
    end
  end

  @doc """
  Waits until the page is settled and returns `{conn, state}`, the state read
  once it was. Raises with the last state read when it does not settle: a page
  that never settles is a failure to report, never one to shoot anyway.

  Options: `:timeout` (ms, default 15 000), the time the page has to settle
  once its LiveView roots have joined; `:join_timeout` (ms, default 60 000),
  the time its LiveView has to join, retries included (see the module doc);
  `:frames` (consecutive settled frames, default 3).
  """
  @spec wait!(struct(), keyword()) :: {struct(), state()}
  def wait!(conn, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 15_000)
    join_timeout = Keyword.get(opts, :join_timeout, 60_000)
    frames = Keyword.get(opts, :frames, 3)
    token = Integer.to_string(System.unique_integer([:positive]))

    case Frame.wait_for_function(frame_id(conn),
           expression: @wait,
           is_function: true,
           arg: %{token: token, frames: frames, budget: timeout},
           polling: "raf",
           timeout: timeout + join_timeout
         ) do
      {:ok, _handle} ->
        {conn, probe(conn)}

      {:error, error} ->
        raise ExUnit.AssertionError, message: failure(error, timeout, join_timeout, conn)
    end
  end

  defp failure(error, timeout, join_timeout, conn) do
    case thrown(error) do
      {@unsettled, state} ->
        "the page did not settle within #{timeout}ms of joining; last state: " <>
          inspect(state)

      nil ->
        state = safe_probe(conn)

        shows =
          if is_map(state) and state["errored"] > 0,
            do: " (it shows phx-error: LiveView gave up on a join and is trying again)",
            else: ""

        "the page's LiveView did not join within #{join_timeout}ms#{shows}; last state: " <>
          inspect(state) <> "\n" <> inspect(error, limit: 3)
    end
  end

  # The state the wait threw when the page joined and did not settle, from
  # Playwright's error message.
  defp thrown(error) do
    message = get_in(error, [Access.key(:error, %{}), Access.key(:message)]) || ""

    with [_before, rest] <- String.split(message, @unsettled, parts: 2),
         [json | _] <- String.split(rest, "\n", parts: 2),
         {:ok, state} <- Jason.decode(json) do
      {@unsettled, stringify(state)}
    else
      _other -> nil
    end
  end

  defp safe_probe(conn) do
    probe(conn)
  rescue
    _error -> :unavailable
  end

  defp stringify(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), stringify(v)} end)

  defp stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
  defp stringify(value), do: value

  @doc false
  # The Playwright ids behind a session.
  @spec ids(struct()) :: %{page_id: String.t(), frame_id: String.t()}
  def ids(conn) do
    parent = self()
    ref = make_ref()
    Playwright.unwrap(conn, &send(parent, {ref, &1}))

    receive do
      {^ref, ids} -> ids
    end
  end

  defp frame_id(conn), do: ids(conn).frame_id
end

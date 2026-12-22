defmodule AshBrowserTests.Browser do
  @moduledoc """
  Helpers for driving a page: session-cookie sign-in, assertions that see through
  shadow roots, and console and 5xx failure checks.

  Fluffy's helpers are unaffected. Use these where a selector must cross a
  shadow boundary that Playwright's own CSS does not pierce from your starting
  point, or where the assertion is about the composed tree as a whole.
  """

  alias AshBrowserTests.FailureCapture

  @capture_key {__MODULE__, :failure_capture}

  @walker """
  const deep = (root, selector, found = []) => {
    for (const el of root.querySelectorAll("*")) {
      if (el.matches(selector)) found.push(el)
      if (el.shadowRoot) deep(el.shadowRoot, selector, found)
    }
    return found
  }
  """

  @doc "The JavaScript that defines `deep(root, selector)`, for hand-written `evaluate` calls."
  @spec walker() :: String.t()
  def walker, do: @walker

  @doc "Convert Playwright's JavaScript nulls to the nils expected in JSON data."
  def json_value(:null), do: nil
  def json_value(list) when is_list(list), do: Enum.map(list, &json_value/1)

  def json_value(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), json_value(v)} end)

  def json_value(value), do: value

  @native """
  const native = (el) => {
    if (el.matches("button, a, input, select, textarea")) return el
    // The element's own control, DRAWN, before anything slotted into it: a
    // card's own link is the element's affordance, while slotted children are
    // the page's content projected into it. "Own shadow root" means directly
    // in it — a control inside another component the element embeds is that
    // component's, not the element's — and a control the page does not draw
    // (a slot's fallback with something slotted over it, a hidden control)
    // is not one either.
    const own = el.shadowRoot
      ? [...el.shadowRoot.querySelectorAll("button, a, input, select, textarea")].find(
          (control) => control.getClientRects().length > 0
        )
      : null
    if (own) return own
    return [el, ...(el.shadowRoot ? [el.shadowRoot] : [])]
      .flatMap((root) => deep(root, "button, a"))[0] || el
  }
  """

  @doc """
  The JavaScript that defines `native(el)`, for hand-written `evaluate` calls:
  the native control the element stands for. The element itself when it is one;
  else the first drawn control directly in its own shadow root; else the first
  native control under it, in the light DOM and then the shadow tree. Needs
  `AshBrowserTests.Browser.walker/0` in scope (`deep`), which every caller
  includes before it.

  "Drawn" means the control has client rects. Two shapes a host should not
  draw are resolved worse than a person reads them, and stay that way on
  purpose: a control styled `display: contents` has no rects of its own and is
  skipped (the light DOM below answers instead), and an empty placeholder
  `<a>` in a shadow root (no `href`, nothing to follow) would be taken.
  """
  @spec native() :: String.t()
  def native, do: @native

  # --- Sign-in ---------------------------------------------------------------------

  @doc """
  Puts `session` in the browser's signed session cookie, for hosts whose LiveView
  and controller sessions read it.

      sign_in(conn, %{"user_token" => token}, MyAppWeb.Endpoint.session_options())
  """
  @spec sign_in(struct(), map(), keyword()) :: struct()
  def sign_in(conn, session, session_options) when is_map(session) do
    Fluffy.add_session_cookie(conn, session, session_options: session_options)
  end

  # --- Connection ------------------------------------------------------------------

  @doc """
  Asserts the LiveView on the page has joined its channel. Fluffy's `visit` already
  waits for that.
  """
  @spec assert_connected(struct(), keyword()) :: struct()
  def assert_connected(conn, opts \\ []) do
    Fluffy.Assert.assert_has(conn, Fluffy.Locator.by_css("body .phx-connected"),
      timeout: Keyword.get(opts, :timeout, 15_000)
    )
  end

  @doc """
  Ends the browser's connect span and flushes pending browser spans, if the page's
  tracer exposes `window.__otelEndConnect` and `window.__otelFlush`.
  """
  @spec flush_browser_spans(struct()) :: struct()
  def flush_browser_spans(conn) do
    Fluffy.Playwright.evaluate(conn, """
    (() => {
      if (window.__otelEndConnect) window.__otelEndConnect()
      if (window.__otelFlush) window.__otelFlush()
    })()
    """)

    conn
  end

  # --- The composed tree -----------------------------------------------------------

  @doc "The elements matching `selector` in the document and every open shadow root below it."
  @spec deep_query(struct(), String.t()) :: [map()]
  def deep_query(conn, selector) do
    Fluffy.Playwright.evaluate(conn, """
    (() => {
      #{@walker}
      return deep(document, #{Jason.encode!(selector)}).map((el) => ({
        tag: el.tagName.toLowerCase(),
        text: el.textContent.trim().replace(/\\s+/g, " ")
      }))
    })()
    """)
  end

  @doc "How many elements match `selector` across shadow roots."
  @spec deep_count(struct(), String.t()) :: non_neg_integer()
  def deep_count(conn, selector), do: length(deep_query(conn, selector))

  @doc """
  Waits for `selector` to match across shadow roots. Options: `:text` (substring or
  regex), `:count` (exact), `:timeout` (default 5000).
  """
  @spec assert_deep(struct(), String.t(), keyword()) :: struct()
  def assert_deep(conn, selector, opts \\ []) do
    deadline = System.monotonic_time(:millisecond) + Keyword.get(opts, :timeout, 5_000)
    wait_deep(conn, selector, opts, deadline)
  end

  @doc "Asserts nothing matches `selector` across shadow roots, right now."
  @spec refute_deep(struct(), String.t(), keyword()) :: struct()
  def refute_deep(conn, selector, opts \\ []) do
    matches = conn |> deep_query(selector) |> filter_text(opts[:text])

    if matches != [] do
      raise ExUnit.AssertionError,
        message: "expected nothing to match #{selector}, found: #{inspect(matches)}"
    end

    conn
  end

  @doc """
  Clicks the first element matching `selector` across shadow roots, optionally only
  one whose text contains `:text`. A host element's inner `button` receives the click.
  """
  @spec deep_click(struct(), String.t(), keyword()) :: struct()
  def deep_click(conn, selector, opts \\ []) do
    text = Keyword.get(opts, :text)

    clicked =
      Fluffy.Playwright.evaluate(conn, """
      (() => {
        #{@walker}
        const text = #{Jason.encode!(text)}
        const el = deep(document, #{Jason.encode!(selector)}).find((candidate) =>
          text === null || candidate.textContent.includes(text))
        if (!el) return false
        const inner = el.shadowRoot && el.shadowRoot.querySelector("button")
        ;(inner || el).click()
        return true
      })()
      """)

    if clicked != true do
      raise ExUnit.AssertionError,
        message: "no element matches #{selector}" <> if(text, do: " with text #{text}", else: "")
    end

    conn
  end

  defp wait_deep(conn, selector, opts, deadline) do
    matches = conn |> deep_query(selector) |> filter_text(opts[:text])
    expected = Keyword.get(opts, :count)

    cond do
      satisfied?(matches, expected) ->
        conn

      System.monotonic_time(:millisecond) < deadline ->
        Process.sleep(50)
        wait_deep(conn, selector, opts, deadline)

      true ->
        raise ExUnit.AssertionError,
          message:
            "expected #{expected || "at least one"} element(s) to match #{selector}" <>
              if(opts[:text], do: " with text #{inspect(opts[:text])}", else: "") <>
              ", found #{length(matches)}"
    end
  end

  defp satisfied?(matches, nil), do: matches != []
  defp satisfied?(matches, expected), do: length(matches) == expected

  defp filter_text(matches, nil), do: matches

  defp filter_text(matches, %Regex{} = regex) do
    Enum.filter(matches, &Regex.match?(regex, &1["text"]))
  end

  defp filter_text(matches, text) when is_binary(text) do
    Enum.filter(matches, &String.contains?(&1["text"], text))
  end

  # --- Failure capture --------------------------------------------------------------

  @doc false
  def put_capture(capture), do: Process.put(@capture_key, capture)

  @doc false
  def capture, do: Process.get(@capture_key)

  @doc """
  The browser failures recorded so far in this test: console errors, uncaught page
  errors and 5xx responses, each a map with `:type`, `:text` and, where known, `:url`.
  """
  @spec browser_failures(struct()) :: [FailureCapture.failure()]
  def browser_failures(conn) do
    Fluffy.Playwright.evaluate(conn, "1")
    capture() |> FailureCapture.failures()
  end

  @doc """
  Asserts the browser reported no console error, page error or 5xx. Options:
  `:allow`, a list of regexes over each failure's text and URL.
  """
  @spec assert_no_browser_failures(struct(), keyword()) :: struct()
  def assert_no_browser_failures(conn, opts \\ []) do
    conn
    |> browser_failures()
    |> reject_allowed(Keyword.get(opts, :allow, []))
    |> case do
      [] ->
        conn

      failures ->
        raise ExUnit.AssertionError, message: FailureCapture.format(failures)
    end
  end

  @doc """
  Consumes the failures matching `pattern` (a regex over text and URL) and returns
  them, so an expected failure does not fail the test at exit.
  """
  @spec take_browser_failures(struct(), Regex.t()) :: [FailureCapture.failure()]
  def take_browser_failures(conn, %Regex{} = pattern) do
    Fluffy.Playwright.evaluate(conn, "1")
    capture() |> FailureCapture.take(pattern)
  end

  defp reject_allowed(failures, []), do: failures

  defp reject_allowed(failures, allowed) do
    Enum.reject(failures, fn failure ->
      Enum.any?(allowed, &FailureCapture.matches?(failure, &1))
    end)
  end
end

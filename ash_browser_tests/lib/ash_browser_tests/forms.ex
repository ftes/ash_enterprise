defmodule AshBrowserTests.Forms do
  @moduledoc """
  Driving an A2UI surface's forms, rows and search box from its manifest
  (`AshA2ui.Manifest`, version 3, as `AshBrowserTests.A2uiManifest.check!/1`
  passes it): open a form, fill its fields, walk a stepped form, submit it, open
  a row, search a table, check what the page shows, and find the element that
  frames a form.

  Every control is found by the manifest's selectors, never by its text, and
  through shadow roots (`AshBrowserTests.Browser.walker/0` for clicks and
  checks, Playwright's CSS engine for typing), so a catalog whose anchors sit in
  a shadow root (`locators`' `shadow: true`) is driven the same way as one
  whose anchors do not. A click lands on the native button or link the marked
  element stands for — its own, in its shadow root, before anything slotted
  into it — and only on one that is shown: the
  admin grid draws each row twice (a table row and a narrow-layout card), and
  only one of them is visible.

  Each function acts on a settled page (`AshBrowserTests.Settle`), waits for
  what it needs to render (a form opens a round trip after its control is
  clicked), and raises `ExUnit.AssertionError` naming the
  anchor it did not find, so the step that needed it fails, never a later one.
  """

  alias AshBrowserTests.Browser
  alias AshBrowserTests.Settle
  alias PlaywrightEx.Frame

  # The waits below poll the page with `Process.sleep/1` between reads, as
  # `AshBrowserTests.RowActions` does: the state waited on lives in Chromium,
  # which sends the test no message when it changes.
  @wait_ms 15_000
  @poll_ms 100

  @frame_attribute "data-ash-browser-tests-frame"

  @doc "How long a function here waits for an anchor to render, in milliseconds."
  @spec wait_ms() :: pos_integer()
  def wait_ms, do: @wait_ms

  # --- Forms ---------------------------------------------------------------------

  @doc """
  Opens `form`: a create form from the control that opens it, an edit form from
  its open control in the row whose id is `row_id` (the row a step opened with
  `open_row/4`). Waits for the form's first field to render.
  """
  @spec open(struct(), map(), String.t() | nil, map()) :: struct()
  def open(conn, %{mode: :create} = form, _row_id, _manifest) do
    conn
    |> click!(nil, form.open_selector, "the control that opens form #{inspect(form.id)}")
    |> await_fields!(form)
  end

  def open(conn, %{mode: :update} = form, row_id, manifest) do
    conn
    |> click!(
      row_selector(manifest, row_id),
      form.open_selector,
      "the control that opens form #{inspect(form.id)} in row #{inspect(row_id)}"
    )
    |> await_fields!(form)
  end

  @doc """
  Fills `values` (field name to value) into the open `form`, each through the
  input its manifest selector marks: a text or date field is typed into, a
  choice picker selects the option whose value it is, a check box is checked
  or unchecked. A field the form does not have, or an option its picker does
  not offer, raises `ArgumentError`.
  """
  @spec fill(struct(), map(), keyword()) :: struct()
  def fill(conn, form, values) do
    Enum.reduce(values, conn, fn {name, value}, conn ->
      field =
        Enum.find(form.fields, &(&1.name == name)) ||
          raise ArgumentError,
                "form #{inspect(form.id)} has no field #{inspect(name)} " <>
                  "(it has #{inspect(Enum.map(form.fields, & &1.name))})"

      fill_field(conn, form, field, value)
    end)
  end

  defp fill_field(_conn, form, %{widget: :select, name: name}, _value) do
    raise ArgumentError,
          "field #{inspect(name)} of form #{inspect(form.id)} is a relationship select, " <>
            "which the runner does not fill"
  end

  defp fill_field(_conn, form, %{selector: nil, name: name}, _value) do
    raise ArgumentError, "field #{inspect(name)} of form #{inspect(form.id)} has no selector"
  end

  defp fill_field(conn, form, %{widget: :choice_picker} = field, value) do
    value = to_string(value)

    unless Enum.any?(field.options || [], &(&1.value == value)) do
      raise ArgumentError,
            "field #{inspect(field.name)} of form #{inspect(form.id)} offers no option " <>
              "#{inspect(value)} (it offers #{inspect(Enum.map(field.options || [], & &1.value))})"
    end

    run!(conn, form, field, &Frame.select_option/2, options: [%{value: value}])
  end

  defp fill_field(conn, form, %{widget: :check_box} = field, value) do
    run!(conn, form, field, if(value, do: &Frame.check/2, else: &Frame.uncheck/2), [])
  end

  defp fill_field(conn, form, field, value) do
    run!(conn, form, field, &Frame.fill/2, value: to_string(value))
  end

  # The native input under the marked element (or the element itself, when the
  # catalog marks the input), as Playwright finds it through open shadow roots.
  defp run!(conn, form, field, fun, opts) do
    native = ":is(input, textarea, select)"

    selector =
      ":is(#{field.selector}) #{native}, #{native}:is(#{field.selector}) >> visible=true"

    case fun.(conn.frame_id, [selector: selector, timeout: @wait_ms] ++ opts) do
      {:ok, _result} ->
        conn

      {:error, error} ->
        raise ExUnit.AssertionError,
          message:
            "fill #{inspect(form.id)}: field #{inspect(field.name)} (#{field.selector}): " <>
              error_message(error)
    end
  end

  @doc """
  Moves the open stepped form from step `from` to step `to` (both the
  manifest's), by `from`'s Next control, and waits for `to`'s page.
  """
  @spec next_step(struct(), map(), map(), map() | nil) :: struct()
  def next_step(_conn, form, from, nil) do
    raise ExUnit.AssertionError,
      message: "next_step #{inspect(form.id)}: step #{inspect(from.id)} is its last"
  end

  def next_step(conn, form, from, to) do
    conn
    |> click!(
      nil,
      from.next_selector,
      "next_step #{inspect(form.id)}: the Next control of step #{inspect(from.id)}"
    )
    |> await!(nil, to.selector, "next_step #{inspect(form.id)}: step #{inspect(to.id)}")
  end

  @doc "Moves the open stepped form from step `from` back to step `to`, by `from`'s Back control."
  @spec back(struct(), map(), map(), map() | nil) :: struct()
  def back(_conn, form, from, nil) do
    raise ExUnit.AssertionError,
      message: "back #{inspect(form.id)}: step #{inspect(from.id)} is its first"
  end

  def back(conn, form, from, to) do
    conn
    |> click!(
      nil,
      from.back_selector,
      "back #{inspect(form.id)}: the Back control of step #{inspect(from.id)}"
    )
    |> await!(nil, to.selector, "back #{inspect(form.id)}: step #{inspect(to.id)}")
  end

  @doc """
  Submits the open `form` by its submit control and waits for the page to
  settle. A field the server refused (an input marked `aria-invalid="true"`)
  fails it with the field and its error; so does a form still open with no
  field marked, with what the page announced.
  """
  @spec submit(struct(), map()) :: struct()
  def submit(conn, form) do
    conn =
      click!(conn, nil, form.submit_selector, "the submit control of form #{inspect(form.id)}")

    {conn, _state} = Settle.wait!(conn)

    case refusal(conn, form) do
      nil ->
        conn

      message ->
        raise ExUnit.AssertionError,
          message: "submit #{inspect(form.id)}: the server refused it: #{message}"
    end
  end

  defp refusal(conn, form) do
    selectors = form.fields |> Enum.map(& &1.selector) |> Enum.reject(&is_nil/1)

    expression = """
    (() => {
      #{Browser.walker()}
      #{visible_js()}
      const fields = #{Jason.encode!(Enum.map(form.fields, &%{name: &1.name, label: &1.label, selector: &1.selector}))}
      const refused = []
      for (const field of fields) {
        if (!field.selector) continue
        for (const el of deep(document, field.selector).filter(shown)) {
          const inputs = [el, ...deep(el, "*"), ...(el.shadowRoot ? deep(el.shadowRoot, "*") : [])]
            .filter((node) => node.getAttribute && node.getAttribute("aria-invalid") === "true")
          for (const input of inputs) {
            const root = input.getRootNode()
            const ids = (input.getAttribute("aria-describedby") || "").split(/\\s+/).filter(Boolean)
            const text = ids
              .map((id) => (root.getElementById ? root.getElementById(id) : document.getElementById(id)))
              .filter(Boolean)
              .map((node) => node.textContent.trim())
              .join(" ")
            refused.push(field.name + " (" + field.label + "): " + (text || "marked invalid"))
          }
        }
      }
      if (refused.length > 0) return {refused, open: true}
      const open = #{Jason.encode!(selectors)}.some((selector) => deep(document, selector).some(shown))
      const alerts = deep(document, '[role="alert"]').filter(shown).map((el) => el.textContent.trim())
      return {refused, open, alerts}
    })()
    """

    case eval(conn, expression) do
      %{"refused" => [_ | _] = refused} ->
        Enum.join(refused, "; ")

      %{"open" => true, "alerts" => alerts} ->
        "the form is still open, with no field marked invalid" <>
          if(alerts == [], do: "", else: "; the page says: " <> Enum.join(alerts, " "))

      _closed ->
        nil
    end
  end

  # --- Rows and search -----------------------------------------------------------

  @doc """
  Opens the row whose id is `row_id` in `table`: by the table's primary action
  where the catalog draws one, else by clicking the row, which selects it.
  """
  @spec open_row(struct(), map(), String.t(), map()) :: struct()
  def open_row(conn, table, row_id, manifest) do
    row = row_selector(manifest, row_id)

    case table.primary_action do
      %{selector: selector} ->
        click!(conn, row, selector, "the primary action of row #{inspect(row_id)}")

      nil ->
        click!(conn, row, nil, "row #{inspect(row_id)} of table #{inspect(table.id)}")
    end
  end

  @doc """
  Types `text` into `table`'s search box and applies it: clicks the control the
  manifest names (`search.apply_selector`), or, when it names none (an
  `apply_on_change` query), leaves it to the pause in typing that applies it.
  Typing alone applies nothing, and neither does Enter.
  """
  @spec search(struct(), map(), String.t()) :: struct()
  def search(_conn, %{search: nil} = table, _text) do
    raise ExUnit.AssertionError,
      message: "search #{inspect(table.id)}: the table draws no search box"
  end

  def search(conn, table, text) do
    {conn, _state} = Settle.wait!(conn)

    selector =
      ":is(#{table.search.selector}) input, input:is(#{table.search.selector}) >> visible=true"

    case Frame.fill(conn.frame_id, selector: selector, value: text, timeout: @wait_ms) do
      {:ok, _} ->
        apply_search(conn, table)

      {:error, error} ->
        raise ExUnit.AssertionError,
          message:
            "search #{inspect(table.id)} (#{table.search.selector}): " <> error_message(error)
    end
  end

  defp apply_search(conn, %{search: %{apply_selector: nil}}), do: conn

  defp apply_search(conn, %{search: %{apply_selector: selector}} = table),
    do: click!(conn, nil, selector, "the control that applies the search of #{inspect(table.id)}")

  # --- What the page shows ---------------------------------------------------------

  @doc """
  Asserts the page shows each of `shown`: `{:section, id}` is the section drawn
  and shown; `{:field, form, name}` is the form's field shown; `{:field, section,
  name}` is the section shown with the field's label in it.
  """
  @spec assert_shows!(struct(), map(), [tuple()]) :: struct()
  def assert_shows!(conn, manifest, shown) do
    Enum.reduce(shown, conn, fn
      {:section, id}, conn ->
        section = find!(manifest.sections, id, "section")
        await!(conn, nil, section.selector, "expect shows: section #{inspect(id)}")

      {:field, container, name}, conn ->
        case Enum.find(manifest.forms, &(&1.id == container)) do
          %{} = form ->
            field = find_field!(form, name)

            await!(
              conn,
              nil,
              field.selector,
              "expect shows: field #{inspect(name)} of form #{inspect(container)}"
            )

          nil ->
            section = find!(manifest.sections, container, "form or section")
            field = find_field!(section, name)

            await!(
              conn,
              nil,
              section.selector,
              "expect shows: field #{inspect(name)} of section #{inspect(container)}",
              field.label
            )
        end
    end)
  end

  # --- Frames -------------------------------------------------------------------

  @doc """
  A Playwright selector for the element that frames the open `form` in a
  figure: the innermost element holding every one of its shown fields and its
  shown controls (submit, and a stepped form's Next and Back), across shadow
  roots. The element is marked `#{@frame_attribute}="<key>"` for the capture to
  find it.
  """
  @spec frame_selector(struct(), map(), String.t()) :: String.t()
  def frame_selector(conn, form, key) do
    selectors =
      Enum.map(form.fields, & &1.selector) ++
        [form.submit_selector] ++
        Enum.flat_map(form.steps, &[&1.selector, &1.next_selector, &1.back_selector])

    expression = """
    (() => {
      #{Browser.walker()}
      #{visible_js()}
      const anchors = #{Jason.encode!(Enum.reject(selectors, &is_nil/1))}
        .flatMap((selector) => deep(document, selector).filter(shown))
      if (anchors.length === 0) return false
      const up = (node) => node.parentNode instanceof ShadowRoot ? node.parentNode.host : node.parentElement
      const chain = (node) => { const all = []; for (let n = node; n; n = up(n)) all.push(n); return all }
      let common = chain(anchors[0])
      for (const anchor of anchors.slice(1)) {
        const theirs = new Set(chain(anchor))
        common = common.filter((n) => theirs.has(n))
      }
      const frame = common[0]
      if (!frame) return false
      frame.setAttribute(#{Jason.encode!(@frame_attribute)}, #{Jason.encode!(key)})
      return true
    })()
    """

    case eval(conn, expression) do
      true ->
        ~s([#{@frame_attribute}="#{key}"] >> visible=true)

      _none ->
        raise ExUnit.AssertionError,
          message: "figure: form #{inspect(form.id)} is not open, so there is nothing to frame"
    end
  end

  # --- Lookups and clicks ----------------------------------------------------------

  @doc "The CSS selector of the row whose id is `row_id`, by the manifest's row anchor."
  @spec row_selector(map(), String.t()) :: String.t()
  def row_selector(manifest, row_id) do
    ~s([#{row_attribute(manifest)}="#{row_id}"])
  end

  defp row_attribute(%{locators: %{row_id: %{attribute: attribute}}}), do: attribute
  defp row_attribute(%{attributes: %{row_id: attribute}}), do: attribute

  defp find!(items, id, kind) do
    Enum.find(items, &(&1.id == id)) ||
      raise ArgumentError, "the surface has no #{kind} #{inspect(id)}"
  end

  defp find_field!(container, name) do
    Enum.find(container.fields, &(&1.name == name)) ||
      raise ArgumentError, "#{inspect(container.id)} has no field #{inspect(name)}"
  end

  defp await_fields!(conn, form) do
    case Enum.find(form.fields, & &1.selector) do
      nil -> conn
      field -> await!(conn, nil, field.selector, "form #{inspect(form.id)}")
    end
  end

  # Waits for a shown element matching `selector` (inside a shown `scope`), and
  # with `text` in it when given.
  defp await!(conn, scope, selector, what, text \\ nil) do
    expression = """
    (() => {
      #{Browser.walker()}
      #{visible_js()}
      const scopes = #{Jason.encode!(scope)} === null ? [document] : deep(document, #{Jason.encode!(scope)}).filter(shown)
      const text = #{Jason.encode!(text)}
      return scopes.some((root) => deep(root, #{Jason.encode!(selector)})
        .some((el) => shown(el) && (text === null || deepText(el).includes(text))))
    })()
    """

    poll!(conn, expression, deadline(), fn ->
      "#{what}: nothing shown matches #{selector}" <>
        if(scope, do: " in #{scope}", else: "") <>
        if(text, do: " with #{inspect(text)}", else: "")
    end)
  end

  # Clicks the native control a shown element matching `control` stands for,
  # inside a shown `scope` (the whole document when `nil`), or the scope itself
  # when `control` is `nil`, once one renders. The page settles first: a control a
  # LiveView's first, unconnected render draws does nothing when clicked.
  defp click!(conn, scope, control, what) do
    {conn, _state} = Settle.wait!(conn)

    expression = """
    (async () => {
      #{Browser.walker()}
      #{Browser.native()}
      #{visible_js()}
      const scope = #{Jason.encode!(scope)}
      const control = #{Jason.encode!(control)}
      const scopes = scope === null ? [document] : deep(document, scope).filter(shown)
      const hunt = (root) => {
        const candidates = control === null ? [root] : deep(root, control)
        for (const el of candidates) {
          const target = control === null ? el : native(el)
          if (shown(target)) {
            target.click()
            return true
          }
        }
        return false
      }
      for (const root of scopes) {
        if (hunt(root)) return true
      }
      // A closed "More actions" menu draws nothing (contract row 3, and the
      // compact band's single inline action): when the named control is
      // missing inside a row scope, open the row's reveal and hunt again.
      for (const root of scopes) {
        const reveal = deep(root, '[data-a2ui-reveal="actions"]')[0]
        if (reveal) {
          const revealNative = native(reveal)
          if (shown(revealNative)) {
            revealNative.click()
            await new Promise((done) => setTimeout(done, 60))
            if (hunt(root)) return true
          }
        }
      }
      return false
    })()
    """

    poll!(conn, expression, deadline(), fn ->
      "#{what}: nothing shown matches #{control || scope}" <>
        if(scope && control, do: " in #{scope}", else: "")
    end)
  end

  defp poll!(conn, expression, deadline, message) do
    case eval(conn, expression) do
      true ->
        conn

      _not_yet ->
        if System.monotonic_time(:millisecond) < deadline do
          Process.sleep(@poll_ms)
          poll!(conn, expression, deadline, message)
        else
          raise ExUnit.AssertionError, message: message.()
        end
    end
  end

  defp deadline, do: System.monotonic_time(:millisecond) + @wait_ms

  # An element is shown when it has a box, or (a `display: contents` wrapper)
  # when something under it does.
  defp visible_js do
    """
    const box = (el) => !!(el.offsetParent || el.getClientRects().length)
    const shown = (el) => box(el) || [...el.children, ...(el.shadowRoot ? el.shadowRoot.children : [])].some(shown)
    const deepText = (el) => (el.shadowRoot ? [...el.shadowRoot.childNodes] : [])
      .concat([...el.childNodes])
      .map((node) => node.nodeType === Node.TEXT_NODE ? node.textContent : node.nodeType === Node.ELEMENT_NODE ? deepText(node) : "")
      .join("")
    """
  end

  defp error_message(%{error: %{message: message}}), do: message
  defp error_message(error), do: inspect(error, limit: 5)

  defp eval(conn, expression) do
    parent = self()
    ref = make_ref()
    PhoenixTest.Playwright.evaluate(conn, expression, &send(parent, {ref, &1}))

    receive do
      {^ref, result} -> result
    after
      5_000 -> raise ExUnit.AssertionError, message: "the page did not answer evaluate"
    end
  end
end

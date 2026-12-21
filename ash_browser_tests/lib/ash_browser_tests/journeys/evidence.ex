if Code.ensure_loaded?(AshJourneys.Manifest.Measurement) do
  defmodule AshBrowserTests.Journeys.Evidence do
    @moduledoc """
    What a journey run that captures evidence (`use AshBrowserTests.Journeys,
    evidence: true`) reads off the page and the checkout, as
    `AshJourneys.Manifest.Measurement`s. Nothing here fails a step: a value it
    cannot take is recorded as unmeasured, with the reason.

      * `tree/1`: the checkout the run ran from: the commit's full SHA, its
        git tree's SHA, and whether `git status` showed no change to a tracked
        or unignored file;
      * `snapshot/2`: once a step's last entry is done, the page's path, the
        accessibility snapshot of the step's surface region, and the A2UI data
        model of its surface;
      * `region_text/3`: the accessibility snapshot of a figure's frame.

    ## The surface region

    The region of an A2UI surface is its `<a2ui-surface>` element, the one the
    AshA2ui hook bound to the surface whose id the surface's A2UI manifest names
    (`surface_id`): the data model is that element's `surface.dataModel`, read
    whole (`get("/")`), as `AshBrowserTests.Settle` reads it. A surface with no
    A2UI UI has no data model (unmeasured, `no_surface`), and its region is the
    page's `main` element, or its `body` when it has none (`"region": "page"`).
    An A2UI surface whose element is not on the page, or is bound twice, has
    neither (unmeasured, `no_surface`): the runner never falls back to the
    page for it.

    The text is Playwright's ARIA snapshot of the region: each element's role
    and accessible name, and the text a reader hears, in reading order, open
    shadow roots included, as the page rendered it in its locale. Masks are not
    applied: a mask keeps a raster stable, and the text is not compared byte for
    byte.

    The snapshot writes an element's checked, disabled, expanded, level,
    pressed and selected states, never `aria-current`, the state a screen
    reader announces as "current" on the link to the page, tab, filter or step
    the person is on. So the runner adds it, in the snapshot's own syntax: the
    element's line ends `[current]` (`aria-current="true"`) or
    `[current=<token>]` (`page`, `step`, `location`, `date`, `time`). An element
    is found by its own snapshot's first line; one whose line appears more than
    once in the region (two links with the same name) is left unmarked rather
    than marked on a guess.

    Every value is redacted of token-shaped values and bounded before it is
    recorded (`AshJourneys.Manifest.Measurement.text/2`, `data_model/2`).
    """

    alias AshBrowserTests.Settle
    alias AshJourneys.Manifest.Measurement
    alias PlaywrightEx.Connection
    alias PlaywrightEx.Frame

    @mark "data-journey-evidence"
    @current_mark "data-journey-current"
    @timeout 10_000

    # Finds the surface's bound `<a2ui-surface>`, marks it for the ARIA
    # snapshot, and reads its data model whole.
    @locate """
    ({surface, mark, token}) => {
      const out = {href: window.location.href, found: 0, model: null, error: null, main: false}
      out.main = document.querySelector("main") !== null
      if (surface === null) return out
      const bound = []
      const walk = (root) => {
        for (const el of root.querySelectorAll("*")) {
          if (el.localName === "a2ui-surface" && el.surface && el.surface.id === surface) bound.push(el)
          if (el.shadowRoot) walk(el.shadowRoot)
        }
      }
      walk(document)
      out.found = bound.length
      if (bound.length !== 1) return out
      bound[0].setAttribute(mark, token)
      try {
        const model = bound[0].surface.dataModel.get("/")
        out.model = model === undefined ? null : JSON.parse(JSON.stringify(model))
      } catch (e) {
        out.error = String(e && e.message || e)
      }
      return out
    }
    """

    @unmark """
    ({mark}) => {
      const walk = (root) => {
        for (const el of root.querySelectorAll("*")) {
          if (el.hasAttribute(mark)) el.removeAttribute(mark)
          if (el.shadowRoot) walk(el.shadowRoot)
        }
      }
      walk(document)
      return true
    }
    """

    # Marks every element, open shadow roots included, whose `aria-current` is
    # set and not "false", and lists them with the value.
    @mark_current """
    ({mark}) => {
      const out = []
      const walk = (root) => {
        for (const el of root.querySelectorAll("*")) {
          const value = el.getAttribute("aria-current")
          if (value !== null && value !== "" && value !== "false") {
            const id = String(out.length)
            el.setAttribute(mark, id)
            out.push({id, value})
          }
          if (el.shadowRoot) walk(el.shadowRoot)
        }
      }
      walk(document)
      return out
    }
    """

    @doc "What a capturing run captures of each step (`AshJourneys.Manifest`'s `capture`)."
    @spec capture() :: [String.t()]
    def capture, do: AshJourneys.Manifest.capture_kinds()

    @doc """
    The checkout under `root` (the current directory by default):
    `%{commit:, id:, clean:}`, each `nil` when git cannot tell.
    """
    @spec tree(Path.t()) :: AshJourneys.Manifest.tree()
    def tree(root \\ File.cwd!()) do
      %{
        commit: git(root, ["rev-parse", "HEAD"]),
        id: git(root, ["rev-parse", "HEAD^{tree}"]),
        clean:
          case git(root, ["status", "--porcelain"], allow_empty: true) do
            nil -> nil
            "" -> true
            _changes -> false
          end
      }
    end

    defp git(root, args, opts \\ []) do
      case System.cmd("git", args, cd: root, stderr_to_stdout: true) do
        {out, 0} ->
          out = String.trim(out)
          if out == "" and not Keyword.get(opts, :allow_empty, false), do: nil, else: out

        _not_a_checkout ->
          nil
      end
    rescue
      _no_git -> nil
    end

    @doc """
    What the page `conn` is on shows of the surface whose A2UI surface id is
    `surface_id` (`nil` for a surface with no A2UI UI): `%{"url" => m, "a11y" =>
    m, "data_model" => m}`. Waits for the page to settle first; a page that does
    not settle leaves the snapshot and the data model unmeasured, as does
    `{:error, detail}`, a surface whose A2UI manifest could not be built.
    """
    @spec snapshot(struct(), String.t() | nil | {:error, String.t()}) ::
            %{String.t() => Measurement.t()}
    def snapshot(conn, surface_id) do
      frame_id = Settle.ids(conn).frame_id

      case settled(conn) do
        :ok ->
          read(frame_id, surface_id)

        {:error, detail} ->
          unsettled = Measurement.unmeasured("unsettled", detail)

          %{
            "url" => url(frame_id),
            "a11y" => unsettled,
            "data_model" => unsettled
          }
      end
    rescue
      error -> all_unmeasured("errored", Exception.message(error))
    catch
      :exit, reason -> all_unmeasured("errored", "exited: #{inspect(reason, limit: 5)}")
    end

    defp all_unmeasured(reason, detail) do
      m = Measurement.unmeasured(reason, String.slice(detail, 0, 500))
      %{"url" => m, "a11y" => m, "data_model" => m}
    end

    defp settled(conn) do
      _ = Settle.wait!(conn, timeout: @timeout)
      :ok
    rescue
      error in ExUnit.AssertionError -> {:error, String.slice(error.message, 0, 500)}
    end

    defp read(frame_id, {:error, detail}) do
      unknown = Measurement.unmeasured("errored", String.slice(detail, 0, 500))
      %{"url" => url(frame_id), "a11y" => unknown, "data_model" => unknown}
    end

    defp read(frame_id, surface_id) do
      token = Integer.to_string(System.unique_integer([:positive]))

      case evaluate(frame_id, @locate, %{surface: surface_id, mark: @mark, token: token}) do
        {:ok, %{} = found} ->
          found = Map.new(found, fn {key, value} -> {to_string(key), value} end)

          try do
            measure(frame_id, surface_id, token, found)
          after
            _ = evaluate(frame_id, @unmark, %{mark: @mark})
          end

        other ->
          all_unmeasured("errored", "the page could not be read: #{inspect(other, limit: 5)}")
      end
    end

    defp measure(frame_id, nil, _token, found) do
      selector = if found["main"], do: "main", else: "body"

      %{
        "url" => Measurement.url(found["href"]),
        "a11y" => aria(frame_id, selector, "page"),
        "data_model" =>
          Measurement.unmeasured("no_surface", "the surface has no A2UI UI, so no data model")
      }
    end

    defp measure(frame_id, surface_id, token, %{"found" => 1} = found) do
      data_model =
        if found["error"],
          do:
            Measurement.unmeasured(
              "errored",
              "the data model could not be read: " <> String.slice(found["error"], 0, 500)
            ),
          else: Measurement.data_model(surface_id, stringify(found["model"]))

      %{
        "url" => Measurement.url(found["href"]),
        "a11y" => aria(frame_id, ~s([#{@mark}="#{token}"]), "surface"),
        "data_model" => data_model
      }
    end

    defp measure(_frame_id, surface_id, _token, found) do
      detail =
        if found["found"] == 0,
          do: "no <a2ui-surface> on the page is bound to surface #{inspect(surface_id)}",
          else:
            "#{found["found"]} <a2ui-surface> elements are bound to surface #{inspect(surface_id)}"

      missing = Measurement.unmeasured("no_surface", detail)
      %{"url" => Measurement.url(found["href"]), "a11y" => missing, "data_model" => missing}
    end

    defp url(frame_id) do
      case evaluate(frame_id, "() => window.location.href", nil) do
        {:ok, href} when is_binary(href) -> Measurement.url(href)
        other -> Measurement.unmeasured("errored", "no url: #{inspect(other, limit: 5)}")
      end
    end

    @doc """
    The accessibility snapshot of the element `selector` finds on the page
    `conn` is on (the page's `main`, or its `body`, when `nil`), as a measurement
    of `region` (`AshJourneys.Manifest.Measurement.regions/0`).
    """
    @spec region_text(struct(), String.t() | nil, String.t()) :: Measurement.t()
    def region_text(conn, selector, region) do
      frame_id = Settle.ids(conn).frame_id

      selector =
        selector ||
          case evaluate(frame_id, "() => document.querySelector('main') !== null", nil) do
            {:ok, true} -> "main"
            _none -> "body"
          end

      aria(frame_id, selector, region)
    rescue
      error -> Measurement.unmeasured("errored", String.slice(Exception.message(error), 0, 500))
    catch
      :exit, reason ->
        Measurement.unmeasured("errored", "exited: #{inspect(reason, limit: 5)}")
    end

    # Playwright's ARIA snapshot (`Frame.ariaSnapshot`) of the first element
    # `selector` matches, with `aria-current` added (the moduledoc).
    defp aria(frame_id, selector, region) do
      case aria_text(frame_id, selector) do
        {:ok, text} -> Measurement.text(region, with_current(frame_id, text))
        {:error, detail} -> Measurement.unmeasured("errored", detail)
      end
    end

    defp aria_text(frame_id, selector) do
      message = %{
        guid: frame_id,
        method: :aria_snapshot,
        params: %{selector: selector, timeout: @timeout}
      }

      case Connection.send(PlaywrightEx.Supervisor.Connection, message, @timeout + 1_000) do
        %{result: %{snapshot: text}} when is_binary(text) ->
          {:ok, text}

        %{error: error} ->
          {:error,
           "no accessibility snapshot of #{selector}: " <> String.slice(inspect(error), 0, 400)}

        other ->
          {:error, "no accessibility snapshot: #{inspect(other, limit: 5)}"}
      end
    end

    # The region's text with each current element's line marked. A page with
    # none costs one evaluate; a mark that cannot be placed leaves the text as
    # Playwright wrote it.
    defp with_current(frame_id, text) do
      case evaluate(frame_id, @mark_current, %{mark: @current_mark}) do
        {:ok, [_ | _] = current} ->
          try do
            Enum.reduce(current, text, &mark_current(frame_id, &1, &2))
          after
            _ = evaluate(frame_id, @unmark, %{mark: @current_mark})
          end

        _none ->
          text
      end
    end

    defp mark_current(frame_id, element, text) do
      id = field(element, "id")
      value = field(element, "value")

      with {:ok, own} <- aria_text(frame_id, ~s([#{@current_mark}="#{id}"])),
           [head | _] <- String.split(own, "\n", parts: 2),
           head = head |> String.trim() |> String.trim_trailing(":"),
           lines = String.split(text, "\n"),
           [index] <- lines_of(lines, head) do
        lines
        |> List.update_at(index, &current_line(&1, value))
        |> Enum.join("\n")
      else
        _not_placed -> text
      end
    end

    # The indexes of the lines that are `head`, with or without children.
    defp lines_of(lines, head) do
      for {line, index} <- Enum.with_index(lines),
          String.trim(line) in [head, head <> ":"],
          do: index
    end

    @doc false
    # A snapshot line with the current state added before its children's colon.
    def current_line(line, value) do
      state = if value == "true", do: "[current]", else: "[current=#{value}]"

      if String.ends_with?(line, ":"),
        do: String.trim_trailing(line, ":") <> " " <> state <> ":",
        else: line <> " " <> state
    end

    defp field(map, key), do: Map.get(map, key) || Map.get(map, String.to_existing_atom(key))

    defp evaluate(frame_id, expression, arg) do
      Frame.evaluate(frame_id,
        expression: expression,
        is_function: true,
        arg: arg,
        timeout: @timeout
      )
    end

    defp stringify(map) when is_map(map),
      do: Map.new(map, fn {k, v} -> {to_string(k), stringify(v)} end)

    defp stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
    defp stringify(value), do: value

    @doc """
    What the host's `c:AshBrowserTests.Journeys.Host.assert_audit/3` answered,
    as the step's `audit` entry for `acted`: the audit rows it proved the action
    by when it answered `{:ok, [row_id]}`, else unmeasured (`not_recorded`): a
    host that only asserts says which row did not, not which did.
    """
    @spec audit_entry(map(), term()) :: map()
    def audit_entry(acted, answer) do
      base = %{
        "resource" => inspect(acted.resource),
        "action" => to_string(acted.action),
        "record" => to_string(acted.record.id)
      }

      case answer do
        {:ok, [_ | _] = rows} ->
          if Enum.all?(rows, &(is_binary(&1) and &1 != "")),
            do: Map.merge(base, %{"status" => "measured", "rows" => rows}),
            else: not_recorded(base, "the host's assert_audit/3 answered rows that are not ids")

        _other ->
          not_recorded(base, "the host's assert_audit/3 did not answer {:ok, [row id]}")
      end
    end

    defp not_recorded(base, detail) do
      Map.merge(base, Measurement.unmeasured("not_recorded", detail))
    end
  end
end

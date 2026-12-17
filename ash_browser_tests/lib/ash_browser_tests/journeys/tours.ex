if Code.ensure_loaded?(AshJourneys.Tour) do
  defmodule AshBrowserTests.Journeys.Tours do
    @moduledoc """
    The tour check of a journey run (`use AshBrowserTests.Journeys, tours: true`):
    each tour a reader can be shown is played inside the run, on the page the
    step acts on, and must point at the element the step acts on.

    A journey's tour of a surface is `AshJourneys.Tour.for_surface/6`'s, read
    under the project root's lock, so only a journey proven in the run's locale
    has one, exactly as a reader's "Show me" would. With `tours: :all`, a journey
    the lock does not prove there (it is new, changed, or not yet run in that
    locale) is checked on `AshJourneys.Tour.for_declaration/4`'s tour instead, so
    the run that approves it has checked what it proves. For each step of the main
    persona that has a step in that tour, the runner, once the figures the step
    takes before its first action are taken, and before that action:

      1. plays the tour at that step on the page, with the player a host plays
         it with (ash_a2ui's `priv/js/ash_a2ui_tour.js`, on Driver.js), as a tour
         of that one step;
      2. requires that it started (Driver.js drew its overlay and a visible
         popover), that it did not stop (the player's `data-a2ui-tour-error`:
         an anchor that names nothing, or more than one element), and that the
         element Driver.js highlighted is the one the anchor names;
      3. closes the tour, puts back the page's scroll positions and focus, and
         requires that nothing of the tour is left on the page, so the step's
         later figures are what they would be without the check;
      4. watches the step's first action as it happens: one of the `click`,
         `input` or `change` events it causes must pass through the highlighted
         element. For a step on a table row, the tour points at the control on
         the first row the reader can see, while the step acts on its bound
         record's row: there the anchor, read in the row the step acted on, must
         name an element the event passed through.

    A step whose tour step points at nothing (the step acts on nothing) is
    checked by steps 1 to 3, and must not highlight anything.

    Any other outcome fails the step with its reason, and the step records
    `tour_checked: false`. A step records `tour_checked: true` only when every
    check held. A step with no tour step (another persona's, or a journey not
    proven in the locale) records `false`: nothing was checked, and nothing is
    claimed. A tour the lock proves but whose step has no anchor in the
    surface's manifest (`:unanchored`) fails the step it was refused for.

    ## What it needs

    Driver.js (the npm package `driver.js`, the version ash_a2ui's
    `priv/js/package.json` names), installed in the `node_modules` of the
    Playwright assets directory (`config :ash_browser_tests,
    [assets_dir: ...]`), and ash_a2ui with its tour player. A run without them
    errors before its first step, naming the file it looked for.
    """

    alias AshBrowserTests.Browser
    alias AshBrowserTests.Settle
    alias AshJourneys.Lock
    alias AshJourneys.Tour

    @global "__ashBrowserTestsTour"
    @store "ash-browser-tests:tour"
    @css_id "ash-browser-tests-tour-css"
    @events ~w(click input change)
    @import ~s(import {driver} from "driver.js";)
    @wait_ms 15_000
    @poll_ms 100

    @typedoc "What a run checks tours with: the lock it reads them under, the scripts it plays them with, and the tours it has read."
    @type t :: %{
            root: Path.t(),
            lock: Lock.t(),
            unproven?: boolean(),
            scripts: %{driver: String.t(), css: String.t(), player: String.t()},
            tours: %{String.t() => {:ok, Tour.t()} | {:error, atom(), [String.t()]}}
          }

    @typedoc "What one step checks: its tour step, a refusal that fails it, or nothing."
    @type check ::
            :none
            | {:check, Tour.t(), Tour.step(), acts? :: boolean()}
            | {:refused, String.t()}

    @doc false
    @spec load!(Path.t(), keyword()) :: t()
    def load!(root, opts \\ []) do
      lock =
        case Lock.read(root) do
          {:ok, lock} ->
            lock

          {:error, problems} ->
            raise ExUnit.AssertionError,
              message:
                "tours: the lock under #{root} does not read, so which tours exist " <>
                  "cannot be told:\n  " <> Enum.join(problems, "\n  ")
        end

      %{
        root: root,
        lock: lock,
        unproven?: Keyword.get(opts, :unproven, false),
        scripts: scripts!(),
        tours: %{}
      }
    end

    @doc false
    @spec scripts!() :: %{driver: String.t(), css: String.t(), player: String.t()}
    def scripts! do
      assets = Application.get_env(:ash_browser_tests, :assets_dir, "./assets")
      dist = Path.join([assets, "node_modules", "driver.js", "dist"])
      what = "Driver.js (npm driver.js, installed in #{assets}, the Playwright assets directory)"

      %{
        driver: read!(Path.join(dist, "driver.js.iife.js"), what),
        css: read!(Path.join(dist, "driver.css"), what),
        player: player!()
      }
    end

    defp read!(path, what) do
      case File.read(path) do
        {:ok, source} ->
          source

        {:error, reason} ->
          raise ArgumentError,
                "tours: #{what}: #{path} cannot be read (#{:file.format_error(reason)})"
      end
    end

    # The player as a classic script: its one import is Driver.js's global, and
    # its exports are what the script returns.
    defp player! do
      path =
        case :code.priv_dir(:ash_a2ui) do
          {:error, _} -> raise ArgumentError, "tours: ash_a2ui is not loaded, and it plays tours"
          priv -> Path.join([to_string(priv), "js", "ash_a2ui_tour.js"])
        end

      source = read!(path, "ash_a2ui's tour player")

      unless length(String.split(source, @import)) == 2 do
        raise ArgumentError,
              "tours: #{path} does not import Driver.js as `#{@import}` once, " <>
                "so it cannot be played here"
      end

      body =
        source
        |> String.replace(@import, "const {driver} = window.driver.js;")
        |> String.replace(~r/^export /m, "")

      if Regex.match?(~r/^\s*(import|export)\b/m, body) do
        raise ArgumentError, "tours: #{path} has an import or export this check cannot read"
      end

      "(() => {\n#{body}\nreturn {playTour, resolveAnchor, hook: AshA2uiTour};\n})()"
    end

    @doc """
    What a step checks: `step` is `%{name:, persona:, surface:, acts?:}`, the step
    of `journey` (`%{module:, ir:}`), the persona it runs as, the surface it is
    on (`nil` for none) and whether it acts on the page (a row action, fill,
    Next, Back, submit, row opened or search), in `locale`, with the surfaces'
    `manifest_opts`. A surface's tour is read once per run.
    """
    @spec check(t(), map(), map(), String.t(), keyword()) :: {t(), check()}
    def check(tours, _journey, %{surface: nil}, _locale, _manifest_opts), do: {tours, :none}

    def check(tours, %{ir: ir} = journey, step, locale, manifest_opts) do
      surface = to_string(step.surface)

      if step.persona == main_persona(ir) do
        {tours, tour} = tour(tours, journey, surface, locale, manifest_opts)
        {tours, check_of(tour, step.name, surface, step.acts?)}
      else
        {tours, :none}
      end
    end

    defp main_persona(%{"personas" => [%{"name" => name} | _]}), do: name
    defp main_persona(_ir), do: nil

    defp tour(tours, journey, surface, locale, manifest_opts) do
      case Map.fetch(tours.tours, surface) do
        {:ok, tour} ->
          {tours, tour}

        :error ->
          tour =
            tours.root
            |> Tour.for_surface(tours.lock, journey, surface, locale,
              manifest_opts: manifest_opts
            )
            |> unproven(tours, journey, surface, locale, manifest_opts)

          {put_in(tours.tours[surface], tour), tour}
      end
    end

    # With `tours: :all`, a journey the lock does not prove in this locale is checked
    # on the tour its declaration gives now: this run may be the one that proves it.
    # A journey that is never documented has no tour either way.
    defp unproven({:error, refusal, _reasons}, %{unproven?: true}, journey, surface, locale, opts)
         when refusal in [:unapproved, :stale, :unrecorded, :altered, :drifted],
         do: Tour.for_declaration(journey, surface, locale, manifest_opts: opts)

    defp unproven(tour, _tours, _journey, _surface, _locale, _opts), do: tour

    defp check_of({:ok, tour}, step, surface, acts?) do
      case Enum.find(tour.steps, &(&1.name == step)) do
        nil ->
          :none

        %{anchor: nil} when acts? ->
          {:refused,
           "tour of surface #{surface}: its step #{step} points at nothing, " <>
             "but the step acts on the page"}

        %{anchor: %{}} when not acts? ->
          {:refused,
           "tour of surface #{surface}: its step #{step} points at an element, " <>
             "but the step acts on nothing"}

        tour_step ->
          {:check, tour, tour_step, acts?}
      end
    end

    # A tour the lock proves whose step has no anchor is broken for its readers.
    defp check_of({:error, :unanchored, reasons}, _step, surface, _acts?) do
      {:refused,
       "tour of surface #{surface} is refused, its anchors do not read:\n  " <>
         Enum.join(reasons, "\n  ")}
    end

    # Not proven in this locale (or no step of the main persona here), or, with
    # `tours: :all`, text that does not resolve in it: there is no tour to show, so
    # there is none to check, and the step records `tour_checked: false`.
    defp check_of({:error, _refusal, _reasons}, _step, _surface, _acts?), do: :none

    # --- In the page ---------------------------------------------------------------

    @doc """
    Plays `tour_step` of `tour` on the page and checks what it drew (steps 1 to 3
    of the moduledoc), then, when the step acts, starts watching for its action.
    Raises `ExUnit.AssertionError` with the reason.
    """
    @spec play!(struct(), t() | map(), Tour.t(), Tour.step(), boolean()) :: struct()
    def play!(conn, %{scripts: scripts}, tour, tour_step, acts?) do
      {conn, _state} = Settle.wait!(conn)
      :ok = inject!(conn, scripts)
      await_anchor(conn, tour_step.anchor, deadline())
      where = where(tour, tour_step)

      one =
        Jason.encode!(%{
          locale: tour.locale,
          steps: [Map.take(tour_step, [:name, :title, :body, :anchor])],
          continues: nil
        })

      result = eval(conn, play_js(one, Jason.encode!(tour_step.anchor), scripts.css))
      :ok = played!(result, where, tour_step.anchor)

      if acts?, do: eval(conn, watch_js(Jason.encode!(tour_step.anchor)))
      conn
    end

    @doc """
    After the step's first action: requires that one of the events it caused
    passed through the element the tour pointed at (step 4 of the moduledoc), and
    stops watching. Raises `ExUnit.AssertionError` otherwise.
    """
    @spec acted!(struct(), Tour.t(), Tour.step()) :: struct()
    def acted!(conn, tour, tour_step) do
      where = where(tour, tour_step)

      case eval(conn, verdict_js()) do
        missing when missing in [nil, :null] ->
          fail!(where, "the page lost what the step acted on, so it cannot be compared")

        [] ->
          fail!(where, "the step's action reached nothing on the page while it was watched")

        entries when is_list(entries) ->
          if Enum.any?(entries, & &1["hit"]) do
            conn
          else
            acted =
              entries
              |> Enum.map(&"#{&1["type"]} on #{&1["target"]}")
              |> Enum.uniq()
              |> Enum.join(", ")

            fail!(
              where,
              "the tour pointed at #{anchor_text(tour_step.anchor)}, but the step acted on " <>
                acted <> named(entries)
            )
          end
      end
    end

    defp named(entries) do
      case for(%{"named" => named} <- entries, named != nil, uniq: true, do: named) do
        [] -> ""
        names -> " (in that row the anchor names #{Enum.join(names, ", ")})"
      end
    end

    defp played!(%{"stopped" => reason}, where, anchor) do
      fail!(
        where,
        "the tour stopped before it showed the step: " <>
          case reason do
            "missing" -> "#{anchor_text(anchor)} names nothing on the page"
            "ambiguous" -> "#{anchor_text(anchor)} names more than one element on the page"
            other -> "the player refused it (#{other})"
          end
      )
    end

    defp played!(%{"started" => false} = result, where, _anchor) do
      fail!(
        where,
        "the tour did not start: Driver.js drew no overlay or no visible popover " <>
          "(the page had #{Enum.join(result["lacking"] || [], ", ")})"
      )
    end

    defp played!(%{"no_row" => true}, where, anchor) do
      fail!(
        where,
        "the tour found no row to point at for #{anchor_text(anchor)}, " <>
          "while the step acts on a row"
      )
    end

    defp played!(%{"same" => false} = result, where, anchor) do
      fail!(
        where,
        "the tour highlighted #{result["highlighted"] || "nothing"}, not the element " <>
          "#{anchor_text(anchor)} names (#{result["expected"] || "none"})"
      )
    end

    defp played!(%{"left" => [_ | _] = left}, where, _anchor) do
      fail!(where, "the tour left #{Enum.join(left, ", ")} on the page after it closed")
    end

    defp played!(%{"started" => true, "same" => true, "left" => []}, _where, _anchor), do: :ok

    defp played!(other, where, _anchor),
      do: fail!(where, "the page answered #{inspect(other, limit: 10)}")

    defp fail!(where, message), do: raise(ExUnit.AssertionError, message: "#{where}: #{message}")

    defp where(tour, tour_step),
      do: "tour of surface #{tour.surface}, at its step #{tour_step.name}"

    defp anchor_text(nil), do: "nothing"

    defp anchor_text(%{selector: selector, row: nil}), do: "its anchor #{selector}"

    defp anchor_text(%{selector: selector, row: row}),
      do: "its anchor #{selector || "(the row)"} in a row #{row.selector}"

    # Waits, as the step's own action would, for the anchor to name an element:
    # a row the grid has not drawn yet is not a missing one. An anchor that still
    # names nothing, or one that names several, is the player's to report.
    defp await_anchor(_conn, nil, _deadline), do: :ok

    defp await_anchor(conn, anchor, deadline) do
      found =
        eval(conn, """
        (() => {
          const found = window.#{@global}.resolveAnchor(#{Jason.encode!(anchor)})
          return !(found.error === "missing" || found.noRow)
        })()
        """)

      if found != true and System.monotonic_time(:millisecond) < deadline do
        open_row_menus(conn, anchor)
        Process.sleep(@poll_ms)
        await_anchor(conn, anchor, deadline)
      else
        :ok
      end
    end

    # Contract row 3, and the compact band's single inline action: a row
    # action beyond the inline ones lives in the row's closed "More actions"
    # menu, which draws nothing until it opens. When a tour step anchors on
    # such an action, walk the rows opening each reveal until the anchor
    # resolves — the tour then points at the open menu's item.
    defp open_row_menus(conn, anchor) do
      row_selector =
        case anchor do
          %{row: %{selector: selector}} -> selector
          %{"row" => %{"selector" => selector}} -> selector
          _missing_row -> nil
        end

      if row_selector do
        eval(conn, """
        (() => {
          const deep = (root, selector, found = []) => {
            for (const el of root.querySelectorAll("*")) {
              if (el.matches(selector)) found.push(el)
              if (el.shadowRoot) deep(el.shadowRoot, selector, found)
            }
            return found
          }
          const native = (el) => el.matches("button, a")
            ? el
            : [el, ...(el.shadowRoot ? [el.shadowRoot] : [])].flatMap((root) => deep(root, "button, a"))[0]
          const rows = deep(document, #{Jason.encode!(row_selector)})
          for (const row of rows) {
            const reveal = deep(row, '[data-a2ui-reveal="actions"]')[0]
            const button = reveal && (native(reveal) || reveal)
            if (!button || button.getAttribute("aria-expanded") === "true") continue
            button.click()
            const found = window.#{@global}.resolveAnchor(#{Jason.encode!(anchor)})
            if (!(found.error === "missing" || found.noRow)) return true
          }
          return false
        })()
        """)
      end

      :ok
    end

    defp deadline, do: System.monotonic_time(:millisecond) + @wait_ms

    # Driver.js and the player, once per page: a script sets the globals they
    # need, and nothing the page draws.
    defp inject!(conn, scripts) do
      ready =
        eval(conn, """
        (() => {
          if (window.#{@global}) return true
          ;(function () {
        #{scripts.driver}
          }).call(window)
          window.#{@global} = #{scripts.player}
          return !!(window.#{@global} && window.#{@global}.playTour)
        })()
        """)

      if ready == true,
        do: :ok,
        else:
          raise(ExUnit.AssertionError, message: "tours: the tour player did not load on the page")
    end

    @describe_js """
    const describe = (el) => {
      if (!el || !el.tagName) return String(el)
      const attributes = [...el.attributes]
        .filter((a) => a.name.startsWith("data-") || a.name === "id" || a.name === "name")
        .map((a) => a.value === "" ? `[${a.name}]` : `[${a.name}="${a.value}"]`)
        .join("")
      const text = (el.textContent || "").trim().replace(/\\s+/g, " ").slice(0, 40)
      return `<${el.tagName.toLowerCase()}${attributes}>` + (text ? ` "${text}"` : "")
    }
    """

    defp play_js(tour, anchor, css) do
      """
      (async () => {
        #{Browser.walker()}
        #{@describe_js}
        const T = window.#{@global}
        const anchor = #{anchor}
        const all = [document.documentElement, ...deep(document, "*")]
        const scrolled = all
          .filter((el) => el.scrollHeight > el.clientHeight || el.scrollWidth > el.clientWidth)
          .map((el) => [el, el.scrollTop, el.scrollLeft])
        let focused = document.activeElement
        while (focused && focused.shadowRoot && focused.shadowRoot.activeElement) {
          focused = focused.shadowRoot.activeElement
        }
        const style = document.createElement("style")
        style.id = #{Jason.encode!(@css_id)}
        style.textContent = #{Jason.encode!(css)}
        document.head.appendChild(style)

        const result = {}
        let instance = null
        T.highlight = null
        try {
          instance = T.playTour(#{tour}, {animate: false})
          // Driver.js draws its overlay on the next animation frame.
          await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)))
          const stop = document.querySelector("[data-a2ui-tour-error]")
          const popover = document.querySelector(".driver-popover")
          if (stop) {
            result.stopped = stop.getAttribute("data-a2ui-tour-error")
          } else if (
            !instance || !instance.isActive() || !document.querySelector(".driver-overlay") ||
            !popover || !popover.checkVisibility()
          ) {
            result.started = false
            result.lacking = [
              !instance && "no Driver.js instance",
              instance && !instance.isActive() && "an inactive Driver.js instance",
              !document.querySelector(".driver-overlay") && "no overlay",
              !popover && "no popover",
              popover && !popover.checkVisibility() && "a popover that is not visible"
            ].filter(Boolean)
          } else {
            result.started = true
            const active = instance.getActiveElement()
            const dummy = !active || active.id === "driver-dummy-element"
            const expected = T.resolveAnchor(anchor)
            result.no_row = !!expected.noRow && anchor !== null
            result.highlighted = dummy ? null : describe(active)
            result.expected = expected.element ? describe(expected.element) : null
            result.same = dummy
              ? anchor === null
              : active === expected.element && active.classList.contains("driver-active-element")
            T.highlight = dummy ? null : active
          }
        } finally {
          if (instance) instance.destroy()
          T.hook.destroyed()
          style.remove()
          for (const [el, top, left] of scrolled) {
            el.scrollTop = top
            el.scrollLeft = left
          }
          if (focused && focused !== document.body) focused.focus({preventScroll: true})
          else if (document.activeElement && document.activeElement !== document.body) document.activeElement.blur()
          const left = deep(document,
            ".driver-active-element, .driver-no-interaction, #driver-dummy-element, " +
            ".driver-popover, .driver-overlay, [data-a2ui-tour-error], " +
            "[aria-controls='driver-popover-content'], ##{@css_id}"
          ).map(describe)
          const classes = [...document.body.classList].filter((c) => c.startsWith("driver-"))
          result.left = classes.length ? [...left, `body.${classes.join(".")}`] : left
        }
        return result
      })()
      """
    end

    defp watch_js(anchor) do
      """
      (() => {
        #{@describe_js}
        const T = window.#{@global}
        const anchor = #{anchor}
        const highlight = T.highlight
        const key = #{Jason.encode!(@store)}
        sessionStorage.setItem(key, "[]")
        const listener = (event) => {
          const path = event.composedPath()
          let hit = false
          let named = null
          if (anchor.row) {
            const frame = path.find((node) => node instanceof Element && node.matches(anchor.row.selector))
            if (frame) {
              const found = anchor.selector === null
                ? {element: frame}
                : T.resolveAnchor({selector: anchor.selector, shadow: anchor.shadow, row: null}, frame)
              hit = !!found.element && path.includes(found.element)
              named = found.element ? describe(found.element) : (found.error || "nothing")
            }
          } else {
            const found = T.resolveAnchor(anchor)
            hit = (!!highlight && path.includes(highlight)) || (!!found.element && path.includes(found.element))
          }
          const entries = JSON.parse(sessionStorage.getItem(key) || "[]")
          if (entries.length < 20) entries.push({type: event.type, hit, target: describe(path[0]), named})
          sessionStorage.setItem(key, JSON.stringify(entries))
        }
        for (const type of #{Jason.encode!(@events)}) window.addEventListener(type, listener, true)
        T.watching = listener
        return true
      })()
      """
    end

    defp verdict_js do
      """
      (() => {
        const T = window.#{@global}
        if (T && T.watching) {
          for (const type of #{Jason.encode!(@events)}) window.removeEventListener(type, T.watching, true)
          T.watching = null
          T.highlight = null
        }
        const key = #{Jason.encode!(@store)}
        const entries = JSON.parse(sessionStorage.getItem(key) || "null")
        sessionStorage.removeItem(key)
        return entries
      })()
      """
    end

    defp eval(conn, expression) do
      Fluffy.Playwright.evaluate(conn, expression)
    end
  end
end

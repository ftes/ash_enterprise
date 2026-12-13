if Code.ensure_loaded?(AshJourneys.Info) do
  defmodule AshBrowserTests.Journeys do
    @moduledoc """
    Runs the journeys a host declares with `ash_journeys` in a real browser: one
    test per journey per locale, which walks the journey's steps as its personas,
    proves each step's expectations, captures its figures and writes the run
    manifest `mix ash_journeys.approve` reads.

        defmodule MyAppWeb.E2E.JourneysTest do
          use AshBrowserTests.Journeys,
            host: MyAppWeb.E2E.JourneyHost,
            journeys: [MyApp.Journeys.Offboarding],
            async: true
        end

    `host` implements `AshBrowserTests.Journeys.Host`. `tours: true` checks the
    journeys' tours inside each run (see "Tours"), and `evidence: true` records
    what each step showed and did (see "Evidence"). `tag_metadata:` names the
    metadata keys whose ids become tags (see "Tags"). Other options are
    `AshBrowserTests.Case`'s; `:timeout` defaults to three minutes. It needs
    `ash_journeys` (an optional dependency of this package), and `ash_a2ui` for a
    journey that acts on A2UI rows.

    ## Tags

    Each generated test is tagged from its journey's declaration (`tags/2`), so a
    subset is selected with `mix test --only` and nothing is listed by hand:

      * `journey: name`, the journey's name as an atom: `--only journey:offboard_a_leaver`;
      * `locale: locale`, a string: `--only locale:fr`. The pseudo-locale test has
        the pseudo-locale (`--only locale:en_XA`), and `pseudo: true` as before;
      * `"journey_purpose=<purpose>": true`, one per purpose the journey declares
        (`AshJourneys.Purpose`): `--only journey_purpose=acceptance`;
      * `"<key>=<id>": true`, one per id under each metadata key `tag_metadata:`
        names: with `tag_metadata: [:proves]` and `metadata proves: ["AC2", "AC3"]`,
        the test is tagged `"proves=AC2": true` and `"proves=AC3": true`, and
        `--only proves=AC2` selects it;
      * `journey_ref: {module, name, locale}`, what the test runs.

    ExUnit matches `--only key:value` against a test's single value for `key`, so a
    key that holds several values (purposes, a list of ids) is one boolean tag per
    value instead, whose name joins the key and the value with `=`. A single value
    under a tagged metadata key is tagged the same way as a list of one, so a value
    that becomes a list later selects the same. Several `--only` select the union;
    `--exclude` takes the same names.

    A value under a tagged metadata key is an id (a non-empty string, an atom or an
    integer, without a `:`, which ExUnit splits a filter at) or a list of ids. A
    metadata key the journey does not have adds no tag. Anything else under a
    tagged key (a map, a keyword list, a nested list, `nil`, a float) fails the
    test module's compilation with the journey and the value: it has no one
    spelling to select it by. Name a key that holds ids instead. Without
    `tag_metadata:` no metadata becomes a tag.

    ## A run

    Before the first step the test checks the journey against its surfaces as
    they render in the locale (`AshJourneys.Preflight.check/3`), seeds its world
    and pins its timestamps (`AshJourneys.World`), resolves the journey's texts in
    the locale (`AshJourneys.L10n.texts/3`), and signs every persona in, each in a
    browser context of its own (`AshJourneys.Persona`, then
    `c:AshBrowserTests.Journeys.Host.sign_in/3`). The contexts share the test's
    sandbox and test key, and each has its own `AshBrowserTests.FailureCapture`.

    Then each step, as its persona, in order:

      * a span cursor is taken before the step acts
        (`AshBrowserTests.Trace.cursor/2`), and every trace expectation of the
        step is asserted against it: a span lost in one step fails that step,
        never the next;
      * `open` visits the surface's path; `row_action` performs the manifest's row
        action on the bound record's row (`AshBrowserTests.RowActions`), leaving
        a declared confirmation open until the step's next entry that is not a
        `:dialog` figure;
      * `fill`, `next_step`, `back` and `submit` drive a form by its manifest
        anchors (`AshBrowserTests.Forms`), opening it first when the persona
        has not: a create form from the control that opens it, an edit form from
        its control in the row the persona last opened with `open_row` on its
        table. A field the server refuses fails the `submit`, with the field and
        its error. `submit … as:` binds the record the form wrote, for later
        steps and the run manifest's `bound`: an edit form's is the opened row's
        record, a create form's is the one
        `c:AshBrowserTests.Journeys.Host.created/2` finds;
      * `open_row` opens a bound record's row (the table's primary action, or a
        click on the row when it draws none), and `search` types into a table's
        search box and applies it (`AshBrowserTests.Forms.search/3`), then
        waits for a LiveView event that read the table's resource again: a
        search the table never applied fails its step;
      * every `figure` and every `expect` first waits for the page to settle
        (`AshBrowserTests.Settle`); a page that does not settle fails the step
        with the state it saw, and is never shot anyway;
      * `figure` captures the page, the confirmation dialog, a table, a bound
        record's row, an open form or a section under `framing/1`, with its
        masks, and records the file and raster hashes and the highlighted row's
        box;
      * `expect` asserts the trace chain (and one correlation id), the audit row
        each of the step's row actions and form submits wrote
        (`c:AshBrowserTests.Journeys.Host.assert_audit/3`), a bound record's
        attributes, the surface the persona landed on, what the page shows
        (`AshBrowserTests.Forms.assert_shows!/3`, each section or field it found
        recorded in the step's `shown`), or that the process instance of a bound
        record waits at, or has completed, a user task (`task!/6`, through
        `c:AshBrowserTests.Journeys.Host.task/2`, recorded in the step's
        `tasks`);
      * when the step is done, a console error, page error or 5xx that any
        persona's browser context reported during it fails the step, unless the
        test is tagged `allow_browser_failures: true`. So a run whose browser
        reported a failure is never recorded as passed.

    A step that fails stops the journey: the steps after it are recorded as
    skipped and never run. Every error is prefixed with the journey, the locale,
    the step and its persona: `journey revoke_a_leavers_access (en), step
    03-deactivate (as admin): …`.

    ## What it writes

    The manifest (`AshJourneys.Manifest`) and the figures, named
    `<step>.<figure>.png`, go to the run's candidate directory
    (`AshBrowserTests.Journeys.Candidates`), whether the journey passed or not.
    The step's cursor window, its correlation id and span ids, each figure's
    settled state and hashes, and the journey's texts are recorded as measured,
    and nothing unmeasured is filled in. The run's retries count the earlier
    attempts of the same run (`AshBrowserTests.Journeys.Candidates`). The
    driver's own end-of-test screenshot is off for these tests.

    A browser failure reported after the last step, before the test ends, still
    fails the test at exit (`AshBrowserTests.Case`); the runner then rewrites the
    manifest as failed, so it never says passed.

    ## Tours

    `tours: true` (off by default) checks, inside the run, every tour a reader
    can be shown of the journey (`AshJourneys.Tour.for_surface/6`, read under the
    lock in the project root, or under the test context's `:journeys_root`): on
    each step of the main persona that has a step in its surface's tour, after
    the figures taken before the step's first action and just before that
    action, the runner plays the tour at that step on the page and requires
    that it points at the element the action then acts on. A missing,
    ambiguous or different anchor, or a tour that does not start, fails the
    step with its reason (`AshBrowserTests.Journeys.Tours`). The tour is closed
    and the page's scroll and focus put back before the step acts, so the
    step's figures are what they are without the check.

    `tours: :all` also checks the tours of a journey the lock does not prove in
    the run's locale (a new or changed declaration, a new locale), as the
    declaration gives them now (`AshJourneys.Tour.for_declaration/4`): the run
    that approves a journey has then checked the tours it proves, which
    `AshJourneys.Approval` can require (`tours: true`). With `tours: true` such a
    journey has no tour to check, as a reader is shown none.

    Each step then records `tour_checked` in the manifest: `true` only for a
    step whose tour step was checked and held. With `tours: false` the runner
    plays nothing and the manifest has no such key. An operated run, and a
    pseudo-locale run, never check tours.

    ## Evidence

    `evidence: true` (off by default) records, in the run manifest, what each
    step of the run showed and did, for a reader that judges the journey from
    its runs (`AshJourneys.RunEvidence`). The manifest then carries `capture`
    (every kind `AshJourneys.Manifest.capture_kinds/0` names), `tree` (the
    checkout the run ran from, `AshBrowserTests.Journeys.Evidence.tree/1`) and
    `stack` (`c:AshBrowserTests.Journeys.Host.stack/1`, when the host names one),
    and each step that ran:

      * `interactions`: each action the step attempted (`open`, `fill`,
        `next_step`, `back`, `submit`, `open_row`, `search`, `row_action`, and on
        a DOM app `click` and `select`), by its
        node's index in the step's body in the journey's IR, its type, its
        surface and target (`id`, `form` or `table`, as the IR names them), the
        record it acted on when there is one, and whether it was `performed` or
        `failed`. An action after the one that failed was not attempted and is
        not listed;
      * `expectations`: each `expect`, `shows`, `task`, `text`, `row` and
        `request` node of the step's body: `passed`, `failed`, or `not_run` when
        the step stopped before it;
      * `audit`: what `c:AshBrowserTests.Journeys.Host.assert_audit/3` answered
        for each row action and submit it proved (empty when the step expects no
        audit row);
      * `snapshot`: once the step is done, the page's path, the accessibility
        snapshot of the step's surface region and the A2UI data model of its
        surface (`AshBrowserTests.Journeys.Evidence.snapshot/2`);

    and each figure its `a11y`, the accessibility snapshot of its frame. A value
    the runner cannot take is recorded as unmeasured, with the reason, and never
    fails the step. Every text is redacted of token-shaped values and bounded
    before it is written (`AshJourneys.Manifest.Measurement`).

    Without `evidence: true` the manifest has none of these keys, byte for byte
    as before. An operated run, and a pseudo-locale run, never capture.

    ## More than one app

    A journey module that walks more than one app (`AshJourneys.Journeys`'s
    `apps:`) is run the same way, with each persona in one browser context for
    every app it walks (`AshBrowserTests.Journeys.Apps`):

      * a persona signs in to the default app through
        `c:AshBrowserTests.Journeys.Host.sign_in/3`, and to each other app it
        walks through `c:AshJourneys.Persona.sign_in/3`, in the same context,
        except on an app that names a session provider
        (`AshBrowserTests.Journeys.SessionProvider`): its session is installed
        instead, asked for again before each step once it is about to expire,
        and every value of it is scrubbed from all the run writes;
      * `open` on another app visits `c:AshBrowserTests.Journeys.Host.url/3`,
        through the app's boot gate, cookie wait, in-app navigation and bounded
        retries when it declares them (`AshBrowserTests.Journeys.Navigation`);
        a step that passed with a retry is flaky, never evidence;
        `click`, `fill … with:`, `select`, `expect text:` and `expect row:` find
        their anchors through the app's provider
        (`c:AshJourneys.AnchorProvider.locator/4`). After each `open` on a DOM app,
        every anchor the step acts on up to its first `click` must render, or the
        step fails before it acts;
      * the requests each context makes to the apps' API origins are captured
        and traced (`AshBrowserTests.Journeys.Requests`) and recorded in each
        step's `requests`; `expect request:` waits for its request, answered
        below 400, and, when its app's spans are read, for the server's span
        under the trace id it carried;
      * `await` asks the journey module's probe (`AshJourneys.Probe.await/7`) and
        records each measurement in the step's `awaits`; one that times out
        errors the step.

    Every step that fails or errors, on any app, records its failure snapshot
    (`AshBrowserTests.Journeys.FailureSnapshot`): a screenshot, the page's
    accessibility snapshot and its path, each unmeasured as `no_page` when there
    is no page to read.

    `har: true` (off by default) writes the captured requests beside the manifest
    as a redacted HAR file, recorded in the manifest's `har`.

    ## Pending journeys

    A pending journey (`AshJourneys.Pending`) is never run. Its test, in each
    locale and in the pseudo-locale, is generated skipped (`@tag skip:`), with
    its reason and each blocker it waits for (`AshJourneys.Info.blockers/2`), so
    the suite lists it without walking it; `run!/3` refuses one. Nothing it does
    is evidence, and it is never counted as documenting a surface (`proven/3`).
    A pending journey with no blocker left fails its module's verification, so
    the suite never quietly skips a journey that could run.

    ## The pseudo-locale run

    `pseudo_locale: "xx_XA"` adds one more test per journey, which walks it in a
    locale the host answers with every message accented (the host owns the
    pseudo-locale; `AshBrowserTests.Journeys.Untranslated`). After each figure,
    the text visible in the figured region, outside its masks, must have no word of
    ASCII letters left, except the strings the host names as data
    (`c:AshBrowserTests.Journeys.Host.visible_data/1`). The step fails with the
    text and the surface it was on.

    The run writes its manifest and figures under a run id of its own
    (`pseudo-<run id>`), beside the real run, and is never approvable: the journey
    declares no such locale, so `mix ash_journeys.approve` refuses it, and it never
    stops the real run from being approved.

    ## The evidence run

    A journey whose purposes do not include `:docs` (`purpose [:acceptance]` and
    the like) is never approved or published, and `mix ash_journeys.approve`
    refuses a whole run that holds one. Its walk is recorded under a run id of
    its own (`evidence-<run id>`), beside the approvable run and never inside it,
    so a run of documentation journeys stays approvable while the walk keeps what
    it evidenced — the certify workflow compiles acceptance criteria from these
    runs, and the documentation ledger counts nothing from an evidence run.
    """

    alias AshBrowserTests.Anchors
    alias AshBrowserTests.Browser
    alias AshBrowserTests.FailureCapture
    alias AshBrowserTests.Figure
    alias AshBrowserTests.Forms
    alias AshBrowserTests.Journeys.Apps
    alias AshBrowserTests.Journeys.Candidates
    alias AshBrowserTests.Journeys.Evidence
    alias AshBrowserTests.Journeys.FailureSnapshot
    alias AshBrowserTests.Journeys.Navigation
    alias AshBrowserTests.Journeys.Requests
    alias AshBrowserTests.Journeys.Secrets
    alias AshBrowserTests.Journeys.Session
    alias AshBrowserTests.Journeys.Tours
    alias AshBrowserTests.Journeys.Untranslated
    alias AshBrowserTests.Ledger
    alias AshBrowserTests.RowActions
    alias AshBrowserTests.Trace
    alias AshBrowserTests.Trace.Cursor
    alias AshJourneys.Dsl
    alias AshJourneys.Info
    alias AshJourneys.Ir
    alias AshJourneys.L10n
    alias AshJourneys.Lock
    alias AshJourneys.Manifest
    alias AshJourneys.Pending
    alias AshJourneys.Preflight
    alias AshJourneys.Probe
    alias AshJourneys.Raster

    @compile {:no_warn_undefined,
              [
                Ash,
                Ash.Resource.Info,
                AshA2ui.Manifest,
                AshBrowserTests.Journeys.Candidates,
                AshBrowserTests.Journeys.Evidence,
                AshStateMachine.Info,
                PhoenixTest.Playwright
              ]}

    @correlation_id "ash.correlation_id"
    @dialog ~s|:is([role="dialog"], [role="alertdialog"], dialog[open]) >> visible=true|

    defmacro __using__(opts) do
      {host, opts} = Keyword.pop!(opts, :host)
      {journeys, opts} = Keyword.pop!(opts, :journeys)
      {pseudo_locale, opts} = Keyword.pop(opts, :pseudo_locale)
      {tours, opts} = Keyword.pop(opts, :tours, false)
      {evidence, opts} = Keyword.pop(opts, :evidence, false)
      {har, opts} = Keyword.pop(opts, :har, false)
      {tag_metadata, opts} = Keyword.pop(opts, :tag_metadata, [])

      unless is_list(tag_metadata) and Enum.all?(tag_metadata, &is_atom/1) do
        raise ArgumentError,
              "AshBrowserTests.Journeys: :tag_metadata is a list of metadata keys (atoms), " <>
                "got #{inspect(tag_metadata)}"
      end

      unless tours in [true, false, :all] do
        raise ArgumentError,
              "AshBrowserTests.Journeys: :tours is true, :all or false, got #{inspect(tours)}"
      end

      unless is_boolean(evidence) do
        raise ArgumentError,
              "AshBrowserTests.Journeys: :evidence is true or false, got #{inspect(evidence)}"
      end

      unless is_boolean(har) do
        raise ArgumentError,
              "AshBrowserTests.Journeys: :har is true or false, got #{inspect(har)}"
      end

      opts = Keyword.put_new(opts, :timeout, 180_000)

      quote do
        use AshBrowserTests.Case, unquote(opts)

        # A journey's figures are its own, under the runner's names; the driver's
        # end-of-test screenshot would add one more file per browser context.
        @moduletag screenshot: false

        @journeys_host unquote(host)

        for {module, name, locale} = ref <- AshBrowserTests.Journeys.planned(unquote(journeys)) do
          @tag AshBrowserTests.Journeys.tags(ref, unquote(tag_metadata))
          @tag tours: unquote(tours)
          @tag evidence: unquote(evidence)
          @tag har: unquote(har)
          @tag browser_context_opts: AshBrowserTests.Journeys.framing(locale)
          @tag skip: AshBrowserTests.Journeys.skip(module, name)
          test "journey #{name} (#{locale})", context do
            AshBrowserTests.Journeys.run!(@journeys_host, context.journey_ref, context)
          end
        end

        for {module, name, locale} = ref <-
              AshBrowserTests.Journeys.pseudo(unquote(journeys), unquote(pseudo_locale)) do
          @tag AshBrowserTests.Journeys.tags(ref, unquote(tag_metadata))
          @tag pseudo: true
          # A Gettext locale is spelled `en_XA`; the browser is told `en-XA`.
          @tag browser_context_opts:
                 AshBrowserTests.Journeys.framing(String.replace(locale, "_", "-"))
          @tag skip: AshBrowserTests.Journeys.skip(module, name)
          test "journey #{name} (#{locale}, never approved)", context do
            AshBrowserTests.Journeys.run!(@journeys_host, context.journey_ref, context)
          end
        end
      end
    end

    @doc """
    Every journey `modules` declare once, in the pseudo-locale `locale`, as
    `{module, name, locale}`; none without one.
    """
    @spec pseudo([module()], String.t() | nil) :: [{module(), atom(), String.t()}]
    def pseudo(_modules, nil), do: []

    def pseudo(modules, locale) do
      modules
      |> planned()
      |> Enum.uniq_by(fn {module, name, _locale} -> {module, name} end)
      |> Enum.map(fn {module, name, _locale} -> {module, name, locale} end)
    end

    @doc """
    Why the test of journey `name` of `module` is skipped: `false` when the journey
    is not pending, else its pending reason and every blocker it waits for
    (`AshJourneys.Info.blockers/2`). A pending journey is never run.
    """
    @spec skip(module(), atom()) :: String.t() | false
    def skip(module, name) do
      case Info.pending(module, name) do
        nil ->
          false

        reason ->
          blockers =
            case Info.blockers(module, name) do
              [] -> "nothing left: it is ready to run, remove `pending`"
              blockers -> Enum.map_join(blockers, "; ", &Pending.describe/1)
            end

          "journey #{name} is pending (#{reason}); it waits for: #{blockers}"
      end
    end

    @doc "Every journey and locale `modules` declare, as `{module, name, locale}`."
    @spec planned([module()]) :: [{module(), atom(), String.t()}]
    def planned(modules) do
      for module <- modules,
          journey <- Info.journeys(module),
          locale <- journey.locales,
          do: {module, journey.name, Atom.to_string(locale)}
    end

    @doc """
    The ExUnit tags of the test that runs the journey `ref` (`{module, name,
    locale}`), with one tag per id under each metadata key in `tag_metadata`
    (see "Tags" in the module documentation). Raises `ArgumentError` for a value
    under one of those keys that is not an id or a list of ids.
    """
    @spec tags({module(), atom(), String.t()}, [atom()]) :: keyword()
    def tags({module, name, locale} = ref, tag_metadata) do
      journey = Info.journey!(module, name)

      [journey: name, journey_ref: ref, locale: locale] ++
        Enum.map(journey.purpose, &{id_tag(:journey_purpose, &1), true}) ++
        Enum.flat_map(tag_metadata, &metadata_tags(journey, &1))
    end

    defp metadata_tags(journey, key) do
      case Keyword.fetch(journey.metadata, key) do
        :error -> []
        {:ok, ids} when is_list(ids) -> Enum.map(ids, &{metadata_id_tag!(journey, key, &1), true})
        {:ok, id} -> [{metadata_id_tag!(journey, key, id), true}]
      end
    end

    # An id is what `--only key=id` can name: a string, an atom or an integer,
    # spelled without the `:` ExUnit splits a filter at. A map, a keyword list, a
    # nested list, `nil` or a float under a tagged key has no one spelling, so it
    # raises rather than becoming a tag nobody can select.
    defp metadata_id_tag!(journey, key, id) do
      spelled = id_string(id)

      if spelled in [nil, ""] or String.contains?(spelled, ":") do
        raise ArgumentError, """
        AshBrowserTests.Journeys: journey #{inspect(journey.name)} has #{inspect(id)} under \
        metadata #{inspect(key)}, which :tag_metadata names. A tagged metadata key holds an id \
        or a list of ids, and an id is a non-empty string, an atom or an integer without a ":"; \
        maps, keyword lists, nested lists, nil and floats are not tagged.\
        """
      end

      id_tag(key, spelled)
    end

    defp id_string(id) when is_binary(id), do: id
    defp id_string(id) when is_integer(id), do: Integer.to_string(id)
    defp id_string(id) when is_atom(id) and not is_nil(id), do: Atom.to_string(id)
    defp id_string(_not_an_id), do: nil

    # The tag key `:"key=id"`. ExUnit tag keys are atoms; `tags/2` runs in the
    # body of the generated test module, so the set is fixed when it compiles.
    # law-10: compile-time — test module body over the declared purposes and metadata ids
    defp id_tag(key, id), do: :"#{key}=#{id}"

    @typedoc "A journey and locale whose approved run does not prove it, and why."
    @type unproven :: {String.t(), String.t(), Lock.refusal(), [String.t()]}

    @doc """
    What the journeys `modules` declare walk, for the documentation ledger
    (`AshBrowserTests.Ledger.documentation_problems/3`), counting only the
    journeys the lock under the project root `root` holds current in every
    locale they declare (`AshJourneys.Lock.check/4`: approved from a recorded CI
    job, and not stale, altered or drifted). A counted journey walks each surface a step is on, as
    `{:journey, id, {:surface, surface_id}}`; each row action a step performs, as
    `{:journey, id, {:action, surface_id, "row:" <> row_action_id}}`; each form a
    step submits, as `{:action, surface_id, "form:" <> form_id}` (a form a
    journey only fills or steps through is not walked); and each table a step opens a row of, as `{:action, surface_id,
    "primary:" <> table_id}`.
    The others are `unproven`, one entry per locale that is not current, with
    the lock's reasons; a journey whose purposes do not include `:docs` is never
    approved, so it is never counted and is `unproven` in each locale it declares
    as `:not_docs`, with `AshJourneys.Purpose.refusal/1`'s reason, and a pending
    journey likewise as `:pending`, with `AshJourneys.Pending.refusal/1`'s.
    `opts` are `AshJourneys.Lock.verify/6`'s.
    """
    @spec proven([module()], Path.t(), keyword()) ::
            {:ok, %{documented: [AshBrowserTests.Ledger.documented()], unproven: [unproven()]}}
            | {:error, [String.t()]}
    def proven(modules, root, opts \\ []) do
      with {:ok, %{current: current, unproven: unproven}} <- current(modules, root, opts) do
        documented =
          for module <- modules,
              journey <- Info.journeys(module),
              Atom.to_string(journey.name) in current,
              entry <- walks(journey),
              uniq: true,
              do: entry

        {:ok, %{documented: documented, unproven: unproven}}
      end
    end

    # The journeys `modules` declare, by id, the ids of those the lock holds
    # current in every locale they declare, and why each other locale is not.
    defp current(modules, root, opts) do
      with {:ok, declared} <- Lock.declared(modules),
           {:ok, lock} <- Lock.read(root) do
        status = Lock.check(root, lock, declared, opts)
        current = MapSet.new(status.current)

        # A journey that is not documentation is never approved, so it is never
        # current: it is named in each locale it declares, with its purposes.
        not_docs =
          for refusal <- [:not_docs, :pending],
              {id, reasons} <- Map.get(status, refusal, []),
              locale <- declared[id].ir["locales"],
              do: {id, locale, refusal, reasons}

        unproven =
          Enum.sort(
            for({id, locale} <- status.unapproved, do: {id, locale, :unapproved, []}) ++
              for(
                refusal <- [:unrecorded, :stale, :altered, :drifted],
                {id, locale, reasons} <- Map.fetch!(status, refusal),
                do: {id, locale, refusal, reasons}
              ) ++ not_docs
          )

        ids =
          for {id, %{ir: ir}} <- declared,
              Enum.all?(ir["locales"], &MapSet.member?(current, {id, &1})),
              do: id

        {:ok, %{declared: declared, current: Enum.sort(ids), unproven: unproven}}
      end
    end

    @doc """
    The documentation ledger of a host's declared surfaces, with their forms and
    primary actions (`documented_surfaces/1` of `surfaces_host`, and its waivers),
    walked by the journeys `modules` declare that the lock proves (`proven/3`).
    Raises `ExUnit.AssertionError` on any problem of
    `AshBrowserTests.Ledger.documentation_problems/3`. The message names every
    journey that was not counted, and why.

    `opts`: `:root`, the project root the lock is read under (the current
    directory by default); the rest are `AshJourneys.Lock.verify/6`'s.
    """
    @spec assert_documented!(module(), [module()], keyword()) :: :ok
    def assert_documented!(surfaces_host, modules, opts \\ []) do
      {root, opts} = Keyword.pop_lazy(opts, :root, &File.cwd!/0)

      %{documented: documented, unproven: unproven} =
        case proven(modules, root, opts) do
          {:ok, proven} ->
            proven

          {:error, problems} ->
            raise ExUnit.AssertionError,
              message:
                "the journeys or their lock do not read:\n  " <> Enum.join(problems, "\n  ")
        end

      problems =
        Ledger.documentation_problems(
          documented_surfaces(surfaces_host),
          surfaces_host.waivers(),
          documented
        )

      if problems != [] do
        raise ExUnit.AssertionError,
          message:
            "the documentation ledger is not complete:\n" <>
              Enum.map_join(problems, "\n", &Ledger.format_problem/1) <>
              uncounted(unproven)
      end

      :ok
    end

    @doc """
    What the journeys `modules` declare document in the ledger's `:transition`
    and `:task` accounts (`AshBrowserTests.Ledger.account_problems/4`), counting
    only the journeys the lock holds current in every locale they declare, as
    `proven/3` does: each transition a row action a step performs or a form it
    submits runs, as `{:journey, id, {:transition, {resource, action}}}`, and
    each process task a step expects, as `{:journey, id, {:task, {process_key,
    task_id}}}`, both as `AshJourneys.Index.references/1` resolves them. The
    others are `unproven`, as in `proven/3`. A row action or form a counted
    journey names that its surface no longer has is an error, never a gap.
    """
    @spec proven_processes([module()], Path.t(), keyword()) ::
            {:ok, %{documented: [AshBrowserTests.Ledger.documented()], unproven: [unproven()]}}
            | {:error, [String.t()]}
    def proven_processes(modules, root, opts \\ []) do
      with {:ok, %{declared: declared, current: current, unproven: unproven}} <-
             current(modules, root, opts),
           {:ok, documented} <- process_walks(Enum.map(current, &declared[&1])) do
        {:ok, %{documented: documented, unproven: unproven}}
      end
    end

    defp process_walks(journeys) do
      Enum.reduce_while(journeys, {:ok, []}, fn %{ir: ir} = journey, {:ok, acc} ->
        case AshJourneys.Index.references(journey) do
          {:ok, references} ->
            id = ir["id"]

            walks =
              for(
                edge <- references.transitions,
                do: {:journey, id, {:transition, {edge.resource, edge.action}}}
              ) ++
                for(
                  task <- references.tasks,
                  do: {:journey, id, {:task, {task.process, task.task}}}
                )

            {:cont, {:ok, Enum.uniq(acc ++ walks)}}

          {:error, problems} ->
            {:halt, {:error, Enum.map(problems, &"journey #{ir["id"]}: #{&1}")}}
        end
      end)
    end

    @doc """
    The transitions people can trigger on a host's declared surfaces, for the
    ledger's `:transition` account: each state-machine transition
    (`AshStateMachine`) that a row action or a form of a declared surface's A2UI
    manifest runs, as `{resource, action}`, once each. Without ash_state_machine
    loaded, or without A2UI manifests, there are none.
    """
    @spec transitions(module()) :: [AshBrowserTests.Ledger.transition()]
    def transitions(surfaces_host) do
      Code.ensure_loaded(surfaces_host)

      if function_exported?(surfaces_host, :a2ui_manifest, 0) do
        manifests = surfaces_host.a2ui_manifest()

        for surface <- AshBrowserTests.Surfaces.declared(surfaces_host),
            manifest = AshBrowserTests.A2uiManifest.check!(manifests.manifest(surface.id)),
            manifest != nil,
            entry <- manifest.row_actions ++ (manifest[:forms] || []),
            {resource, action} = runs!(surface.id, entry),
            transition?(resource, action),
            uniq: true,
            do: {resource, action}
      else
        []
      end
      |> Enum.sort()
    end

    # The resource and action a row action or form runs. One that names no
    # resource, or a resource that does not load, cannot be told apart from a
    # transition, so it is an error rather than a row left out of the account.
    defp runs!(surface_id, %{ash_action: action} = entry)
         when is_atom(action) and action != nil do
      resource =
        case Map.get(entry, :resource) do
          resource when is_atom(resource) and resource != nil -> resource
          "Elixir." <> _ = name -> existing_module(name)
          name when is_binary(name) and name != "" -> existing_module("Elixir." <> name)
          _ -> nil
        end

      if resource && Code.ensure_loaded?(resource) do
        {resource, action}
      else
        raise ArgumentError,
              "surface #{inspect(surface_id)}: #{inspect(Map.get(entry, :id))} runs " <>
                "#{inspect(action)} on #{inspect(Map.get(entry, :resource))}, which is no " <>
                "loaded resource, so whether it is a transition cannot be told"
      end
    end

    defp runs!(surface_id, entry) do
      raise ArgumentError,
            "surface #{inspect(surface_id)}: #{inspect(Map.get(entry, :id))} names no " <>
              "Ash action, so whether it is a transition cannot be told"
    end

    defp existing_module(name) do
      String.to_existing_atom(name)
    rescue
      ArgumentError -> nil
    end

    defp transition?(resource, action) do
      Code.ensure_loaded?(AshStateMachine.Info) and
        AshStateMachine in Ash.Resource.Info.extensions(resource) and
        AshStateMachine.Info.state_machine_transitions(resource, action) != []
    end

    @doc """
    The user tasks of the processes a host publishes, for the ledger's `:task`
    account: its `user_tasks/0` (`AshBrowserTests.Surfaces.Host`), sorted, once
    each; none when it has no such callback.
    """
    @spec user_tasks(module()) :: [AshBrowserTests.Ledger.task()]
    def user_tasks(surfaces_host) do
      Code.ensure_loaded(surfaces_host)

      if function_exported?(surfaces_host, :user_tasks, 0),
        do: surfaces_host.user_tasks() |> Enum.uniq() |> Enum.sort(),
        else: []
    end

    @doc """
    The ledger's `:transition` and `:task` accounts of a host
    (`transitions/1`, `user_tasks/1` and its waivers), documented by the
    journeys `modules` declare that the lock proves (`proven_processes/3`).
    Raises `ExUnit.AssertionError` on any problem of
    `AshBrowserTests.Ledger.account_problems/4`, naming every journey that was
    not counted, and why. `opts` are `assert_documented!/3`'s.
    """
    @spec assert_processes_documented!(module(), [module()], keyword()) :: :ok
    def assert_processes_documented!(surfaces_host, modules, opts \\ []) do
      {root, opts} = Keyword.pop_lazy(opts, :root, &File.cwd!/0)

      %{documented: documented, unproven: unproven} =
        case proven_processes(modules, root, opts) do
          {:ok, proven} ->
            proven

          {:error, problems} ->
            raise ExUnit.AssertionError,
              message:
                "the journeys or their lock do not read:\n  " <> Enum.join(problems, "\n  ")
        end

      waivers = surfaces_host.waivers()

      problems =
        Ledger.account_problems(:transition, transitions(surfaces_host), waivers, documented) ++
          Ledger.account_problems(:task, user_tasks(surfaces_host), waivers, documented)

      if problems != [] do
        raise ExUnit.AssertionError,
          message:
            "the process ledger is not complete:\n" <>
              Enum.map_join(problems, "\n", &Ledger.format_problem/1) <>
              uncounted(unproven)
      end

      :ok
    end

    # One line per journey that is not documentation, whatever locales it declares.
    defp uncounted(unproven) do
      unproven
      |> Enum.map(&uncounted_line/1)
      |> Enum.uniq()
      |> Enum.join()
    end

    defp uncounted_line({id, _locale, :not_docs, reasons}) do
      "\n  journey #{id} is not counted: it is not a documentation journey" <>
        Enum.map_join(reasons, "", &"\n    #{&1}")
    end

    defp uncounted_line({id, locale, refusal, reasons}) do
      "\n  journey #{id} walks nothing yet: #{locale} is #{refusal}" <>
        Enum.map_join(reasons, "", &"\n    #{&1}")
    end

    defp walks(journey) do
      for {step, surface} <- Ir.step_surfaces(journey),
          surface != nil,
          key <- [{:surface, Atom.to_string(surface)} | actions(step, surface)],
          uniq: true,
          do: {:journey, Atom.to_string(journey.name), key}
    end

    defp actions(step, surface) do
      for entity <- step.body,
          id = action_id(entity),
          id != nil,
          do: {:action, Atom.to_string(surface), id}
    end

    defp action_id(%Dsl.RowAction{id: id}), do: "row:" <> id

    # A form is documented by the step that submits it: filling it, or stepping
    # through it and back, shows how to use it but never what submitting does.
    defp action_id(%Dsl.Submit{form: id}), do: "form:" <> id

    defp action_id(%Dsl.OpenRow{table: id}), do: "primary:" <> id
    defp action_id(_entity), do: nil

    @doc """
    The surfaces the documentation account holds a host to: its declared
    surfaces (`AshBrowserTests.Surfaces.declared/1`, with their row actions),
    each with the forms and primary actions of its A2UI manifest added
    (`manifest_actions/1`). The generated suite has no test for those: a journey
    documents them, or an `:undocumented` waiver says why none does.
    """
    @spec documented_surfaces(module()) :: [AshBrowserTests.Surface.t()]
    def documented_surfaces(surfaces_host) do
      for surface <- AshBrowserTests.Surfaces.declared(surfaces_host) do
        manifest =
          if function_exported?(surfaces_host, :a2ui_manifest, 0),
            do:
              surfaces_host.a2ui_manifest().manifest(surface.id)
              |> AshBrowserTests.A2uiManifest.check!()

        %{surface | actions: surface.actions ++ manifest_actions(manifest)}
      end
    end

    @doc """
    What a surface's A2UI manifest adds to the documentation account, as
    actions: each form, as `"form:<form id>"`, and each table's primary action
    where the manifest's catalog draws one, as `"primary:<table id>"`. A journey
    walks a form by submitting it, and a primary action by opening a row of its
    table (`open_row`).
    """
    @spec manifest_actions(map() | nil) :: [AshBrowserTests.Action.t()]
    def manifest_actions(nil), do: []

    def manifest_actions(manifest) do
      Enum.map(manifest[:forms] || [], &%AshBrowserTests.Action{id: "form:" <> &1.id}) ++
        for %{primary_action: %{}} = table <- manifest[:tables] || [],
            do: %AshBrowserTests.Action{id: "primary:" <> table.id}
    end

    @task_timeout 15_000
    @task_poll 250

    @doc """
    Proves one `expect task: {process, task, state}, subject: binding`, as the
    runner does for each: asks `host` (`c:AshBrowserTests.Journeys.Host.task/2`)
    where the process instance whose subject is `record`, the record `binding`
    names, stands with `task`, until the answer is `state`, for up to `:timeout`
    milliseconds (#{@task_timeout} by default, which the runner uses), since a
    host's engine may start or move the instance after the step's own action
    returned. Before each ask it runs the host's scheduled work once
    (`c:AshBrowserTests.Journeys.Host.run_scheduled/1`), when the host has any, so
    an engine that moves only when its scheduler runs is answered without a job
    runner in the browser tier. Returns what the run records in the step
    (`AshJourneys.Manifest.Step`'s `tasks`).

    Raises `ExUnit.AssertionError` when the answer never is `state`, with the last
    answer, or when `run_scheduled/1` answers anything but `:ok`, and
    `ArgumentError` when `host` implements no `task/2`. An exception
    `run_scheduled/1` raises is not caught.
    """
    @spec task!(
            module(),
            {String.t(), String.t(), :waiting | :completed},
            atom(),
            struct(),
            map(),
            keyword()
          ) :: Manifest.Step.task()
    def task!(host, {process, task, state}, binding, record, context, opts \\ []) do
      Code.ensure_loaded(host)

      unless function_exported?(host, :task, 2) do
        raise ArgumentError,
              "#{inspect(host)} implements no task/2, so `expect task: " <>
                "{#{inspect(process)}, #{inspect(task)}, #{inspect(state)}}` cannot be proven"
      end

      asked = %{process: process, task: task, subject: record}
      timeout = Keyword.get(opts, :timeout, @task_timeout)
      deadline = System.monotonic_time(:millisecond) + timeout

      case await_task(host, asked, state, context, deadline) do
        {:ok, %{state: ^state, instance: instance}} when instance not in [nil, ""] ->
          %{
            process: process,
            task: task,
            state: state,
            subject: Atom.to_string(binding),
            instance: to_string(instance)
          }

        last ->
          found =
            case last do
              {:ok, %{state: ^state}} -> "it gave no instance id"
              {:ok, %{state: found}} when found in [:waiting, :completed] -> "it is #{found}"
              {:error, reason} when is_binary(reason) -> reason
              other -> "the host answered #{inspect(other)}"
            end

          raise ExUnit.AssertionError,
            message:
              "expect task #{task} of #{process} #{state} for #{binding}: #{found}, " <>
                "after #{timeout} ms"
      end
    end

    defp await_task(host, asked, state, context, deadline) do
      run_scheduled!(host, context)
      answer = host.task(asked, context)

      cond do
        match?({:ok, %{state: ^state}}, answer) ->
          answer

        System.monotonic_time(:millisecond) >= deadline ->
          answer

        true ->
          Process.sleep(@task_poll)
          await_task(host, asked, state, context, deadline)
      end
    end

    # The host's scheduled work, once. A host without any has nothing to run. An
    # answer other than `:ok` fails the step: work that did not run never lets a
    # task be found as though it had.
    defp run_scheduled!(host, context) do
      if function_exported?(host, :run_scheduled, 1) do
        case host.run_scheduled(context) do
          :ok ->
            :ok

          other ->
            raise ExUnit.AssertionError,
              message:
                "#{inspect(host)}.run_scheduled/1 answered #{inspect(other)}, not :ok, " <>
                  "so the work a task expectation waits on did not run"
        end
      end

      :ok
    end

    @doc """
    The browser-context options every persona context of a journey in `locale`
    is created with: `AshBrowserTests.Figure.framing/1` in that locale.
    """
    @spec framing(String.t()) :: keyword()
    def framing(locale), do: Figure.framing(locale: locale)

    @doc """
    Runs journey `name` of `module` in `locale` against `host`, in the test whose
    ExUnit context is `context` (it needs the `AshBrowserTests.Case` context:
    `:conn`, `:test_key`, `:browser_id`). Writes the run manifest and returns it;
    raises, after writing it, when the journey did not pass.
    """
    @spec run!(module(), {module(), atom(), String.t()}, map()) :: Manifest.t()
    def run!(host, {module, name, _locale} = journey_ref, context) do
      if reason = skip(module, name), do: raise(ExUnit.AssertionError, message: reason)

      run = host |> new_run(journey_ref, context, :test) |> evidence!()
      run_id = run_id(run)
      claim = Candidates.claim!(File.cwd!(), run_id, run.ir["id"], run.locale)
      run = %{run | dir: claim.dir, run_id: run_id}

      {run, results, failure} =
        case prepare(run) do
          {:ok, run} ->
            {results, failure} = walk(run)
            {run, results, failure}

          {:error, error, stacktrace} ->
            {run, skipped(run.journey), {nil, error, stacktrace}}
        end

      manifest = manifest(run, claim, results)
      Manifest.write!(manifest, claim.dir)
      seal_on_exit(run, manifest, claim.dir)
      warn_if_flaky(manifest, claim.dir)

      case failure do
        nil -> manifest
        {label, error, stacktrace} -> reraise prefixed(run, label, error, claim.dir), stacktrace
      end
    end

    # What one run of a journey in a locale carries from step to step. `mode` is
    # `:test` (`run!/3`) or `:operated` (`AshBrowserTests.Journeys.Operated`).

    # The run id one walk is recorded under. A journey whose purposes do not
    # include `:docs` is never approved or published (`AshJourneys.Purpose`),
    # and `mix ash_journeys.approve` refuses a whole run that holds one, so its
    # walk goes under its own id, beside the approvable run and never inside it.
    # The certify workflow compiles acceptance criteria from these runs, so the
    # walk keeps its evidence; the documentation ledger counts nothing from it.
    @spec run_id(map()) :: String.t()
    defp run_id(%{pseudo?: true}), do: "pseudo-" <> Candidates.run_id()

    defp run_id(%{ir: ir}) do
      if AshJourneys.Purpose.docs?(ir),
        do: Candidates.run_id(),
        else: "evidence-" <> Candidates.run_id()
    end

    @doc false
    @spec new_run(module(), {module(), atom(), String.t()}, map(), :test | :operated) :: map()
    def new_run(host, {module, name, locale}, context, mode) do
      journey = Info.journey!(module, name)

      %{
        host: host,
        mode: mode,
        module: module,
        journey: journey,
        ir: Ir.build(journey),
        locale: locale,
        pseudo?: context[:pseudo] == true,
        context: context,
        key: context[:test_key],
        dir: nil,
        run_id: nil,
        apps: %{},
        bindings: %{},
        conns: %{},
        captures: %{},
        requests: %{},
        walked: %{},
        left: %{},
        texts: nil,
        tours: nil,
        sessions: %{},
        secrets: [],
        booted: MapSet.new(),
        tree: nil,
        stack: nil,
        started_at: nil,
        finished_at: nil
      }
    end

    # --- Before the first step -------------------------------------------------------

    # The start-of-run check and the journey's texts, which need nothing but the
    # host's code: an operated run makes them before it asks the deployment for
    # anything.
    @doc false
    @spec resolve!(map()) :: map()
    def resolve!(run) do
      :ok = preflight!(run)
      %{run | texts: texts!(run), apps: Apps.resolve!(run.host, run.module, run.journey)}
    end

    defp prepare(run) do
      run = run |> resolve!() |> tours!()
      bindings = seed!(run)
      run = %{run | bindings: bindings}
      {conns, captures, requests, sessions} = sign_in_personas(run)

      {:ok,
       %{
         run
         | conns: conns,
           captures: captures,
           requests: requests,
           sessions: sessions,
           secrets: sessions |> Map.values() |> Enum.flat_map(&Session.secrets(&1.session))
       }}
    rescue
      error -> {:error, error, __STACKTRACE__}
    end

    # The tours a reader could be shown, read under the project root's lock
    # (`AshBrowserTests.Journeys.Tours`), for a run that checks them. Only a run
    # in a seeded world in a declared locale does: an operated run never does,
    # and a pseudo-locale run has no proven tour.
    defp tours!(run) do
      if tours?(run),
        do: %{
          run
          | tours:
              Tours.load!(run.context[:journeys_root] || File.cwd!(),
                unproven: run.context[:tours] == :all
              )
        },
        else: run
    end

    defp tours?(%{mode: mode, pseudo?: pseudo?, context: context}),
      do: mode == :test and not pseudo? and context[:tours] in [true, :all]

    # What a run that captures evidence records once: the checkout it runs from,
    # read before it writes anything, and the host's stack.
    defp evidence!(run) do
      cond do
        not evidence?(run) ->
          run

        not Code.ensure_loaded?(Evidence) ->
          raise ArgumentError,
                "`evidence: true` needs an ash_journeys whose manifests carry evidence " <>
                  "(AshJourneys.Manifest.Measurement)"

        true ->
          %{run | tree: Evidence.tree(), stack: stack!(run)}
      end
    end

    # Only a run in a seeded world in a declared locale captures evidence.
    defp evidence?(%{mode: mode, pseudo?: pseudo?, context: context}),
      do: mode == :test and not pseudo? and context[:evidence] == true

    defp stack!(%{host: host, context: context}) do
      if function_exported?(host, :stack, 1) do
        case host.stack(context) do
          nil ->
            nil

          stack when is_binary(stack) and stack != "" ->
            stack

          other ->
            raise ArgumentError,
                  "#{inspect(host)}.stack/1 answers a non-empty string or nil, got #{inspect(other)}"
        end
      end
    end

    defp preflight!(%{module: module, journey: journey, host: host, locale: locale}) do
      case Preflight.check(module, journey.name, host.manifest_opts(locale)) do
        :ok ->
          :ok

        {:error, errors} ->
          raise ExUnit.AssertionError,
            message: "the start-of-run check failed:\n" <> Enum.map_join(errors, "\n", &"  #{&1}")
      end
    end

    # What the run's pages will say, resolved as the surfaces render in this
    # locale: the manifest records it, and a projection shows it only while it
    # still resolves the same.
    defp texts!(%{module: module, ir: ir, host: host, locale: locale}) do
      case L10n.texts(%{module: module, ir: ir}, locale, host.manifest_opts(locale)) do
        {:ok, texts} ->
          texts

        {:error, errors} ->
          raise ExUnit.AssertionError,
            message:
              "the journey's text does not resolve:\n" <> Enum.map_join(errors, "\n", &"  #{&1}")
      end
    end

    defp seed!(%{journey: %{world: nil}}), do: %{}

    defp seed!(%{journey: %{world: world} = journey, module: module, locale: locale}) do
      world_module = Info.world_module(module)

      bindings =
        case world_module.seed(world, journey: journey.name, locale: locale) do
          {:ok, bindings} -> bindings
          {:error, reason} -> raise "the world did not seed: #{inspect(reason)}"
        end

      if world.clock do
        pins =
          Map.new(world.timestamps, fn {binding, attributes} ->
            {binding,
             Map.new(attributes, fn {attr, offset} -> {attr, Ir.offset_seconds(offset)} end)}
          end)

        case world_module.pin_timestamps(bindings, world.clock, pins) do
          :ok -> :ok
          {:error, reason} -> raise "the world's timestamps were not pinned: #{inspect(reason)}"
        end
      end

      bindings
    end

    # The first persona signs in on the test's own browser context; every other
    # persona gets a new context in the same browser, through the setup the case
    # template ran for the first. Its user agent carries the same sandbox
    # metadata, so its requests share the test's sandbox and its spans the test's
    # key. When an app the journey walks needs certificate errors ignored, the
    # first persona gets a new context too, made with that option.
    #
    # Each persona's context captures its requests to the apps' API origins
    # (`AshBrowserTests.Journeys.Requests`) from before it opens anything. It
    # signs in to the default app through the host, and to each other app it
    # walks through its persona module, in the same context.
    defp sign_in_personas(%{journey: journey, module: module, host: host} = run) do
      personas = Info.persona_module(module)
      https? = Apps.ignore_https_errors?(run.apps)
      context = if https?, do: ignoring_https_errors(run.context), else: run.context
      default = Info.default_app(module)

      signed_in =
        journey.personas
        |> Enum.with_index()
        |> Enum.map(fn {persona, index} ->
          {conn, capture} =
            if index == 0 and not https?,
              do: {run.context.conn, run.context[:browser_failures]},
              else: new_context(context, persona.name)

          requests = Requests.start!(conn, Map.values(run.apps), run_id: run.run_id)

          actor =
            case personas.actor(persona.role, persona.name, run.bindings) do
              {:ok, actor} -> actor
              {:error, reason} -> raise "persona #{persona.name} has no actor: #{inspect(reason)}"
            end

          walks =
            journey.steps
            |> Enum.filter(&(&1.as == persona.name))
            |> Enum.map(&(&1.app || default))
            |> then(&Enum.uniq([default | &1]))

          # An app with a session provider is signed in by it, and by nothing else.
          sessions =
            for name <- walks, run.apps[name].session != nil, into: %{} do
              held = %{persona: persona, actor: actor, app: name}
              {{persona.name, name}, Map.put(held, :session, fetch_session!(run, held))}
            end

          Enum.each(sessions, fn {_key, held} -> Session.install!(conn, held.session) end)

          conn =
            if Map.has_key?(sessions, {persona.name, default}),
              do: conn,
              else: host.sign_in(conn, actor, host_context(run, persona.name))

          conn =
            walks
            |> Enum.reject(&(&1 == default or Map.has_key?(sessions, {persona.name, &1})))
            |> Enum.reduce(conn, &sign_in_to_app(personas, &2, persona, actor, &1, run))

          {persona.name, conn, capture, requests, sessions}
        end)

      {Map.new(signed_in, fn {name, conn, _capture, _requests, _sessions} -> {name, conn} end),
       for(
         {name, _conn, capture, _requests, _sessions} <- signed_in,
         capture != nil,
         into: %{},
         do: {name, capture}
       ),
       for(
         {name, _conn, _capture, requests, _sessions} <- signed_in,
         requests != nil,
         into: %{},
         do: {name, requests}
       ), signed_in |> Enum.map(&elem(&1, 4)) |> Enum.reduce(%{}, &Map.merge/2)}
    end

    # The session `held.persona` has on app `held.app` now, from the app's
    # provider: a provider that fails, raises or answers an expired session
    # raises, so the run (at its start) or the step (before it) errors and never
    # passes on a session it did not get.
    defp fetch_session!(run, held) do
      app = run.apps[held.app]
      {provider, opts} = app.session

      asked = %{
        name: held.persona.name,
        role: held.persona.role,
        actor: held.actor,
        app: held.app,
        locale: run.locale
      }

      what =
        "persona #{held.persona.name}: the session provider #{inspect(provider)} of app #{held.app}"

      answer =
        try do
          provider.session(asked, opts)
        rescue
          error -> {:error, "raised #{inspect(error.__struct__)}: #{Exception.message(error)}"}
        catch
          :exit, reason -> {:error, "exited: #{inspect(reason, limit: 5)}"}
        end

      with {:ok, session} <- answer,
           {:ok, session} <- Session.check(session) do
        if Session.stale?(session, DateTime.utc_now(), 0) do
          raise "#{what} answered a session that expired at " <>
                  "#{DateTime.to_iso8601(session.expires_at)}; an expired session is never used"
        end

        session
      else
        {:error, reason} when is_binary(reason) ->
          {reason, _count} = AshJourneys.Manifest.Measurement.redact(reason)
          raise "#{what} failed: #{Secrets.scrub(reason, run.secrets)}"

        _other ->
          raise "#{what} answered neither {:ok, session} nor {:error, reason}"
      end
    end

    # Before a step, every session its persona holds that is expired, or will be
    # within its app's refresh margin, is asked for again and installed: an
    # expired session is never reused.
    defp refresh_sessions(acc) do
      now = DateTime.utc_now()

      Enum.reduce(acc.run.sessions, acc, fn
        {{persona, app_name} = key, held}, acc when persona == acc.step.as ->
          margin = acc.run.apps[app_name].session_refresh_ms

          if Session.stale?(held.session, now, margin) do
            session = fetch_session!(acc.run, held)
            :ok = Session.install!(conn(acc), session)

            acc
            |> put_in([:run, :sessions, key], %{held | session: session})
            |> update_in([:run, :secrets], &Enum.uniq(&1 ++ Session.secrets(session)))
          else
            acc
          end

        _other, acc ->
          acc
      end)
    end

    defp sign_in_to_app(personas, conn, persona, actor, app, run) do
      unless function_exported?(personas, :sign_in, 3) do
        raise ArgumentError,
              "#{inspect(personas)} implements no sign_in/3, so persona #{persona.name} cannot " <>
                "sign in to app #{inspect(app)}"
      end

      signing_in = %{
        name: persona.name,
        role: persona.role,
        actor: actor,
        bindings: run.bindings,
        locale: run.locale
      }

      case personas.sign_in(conn, signing_in, app) do
        {:ok, conn} ->
          conn

        {:error, reason} ->
          raise "persona #{persona.name} did not sign in to app #{inspect(app)}: #{inspect(reason)}"
      end
    end

    defp ignoring_https_errors(context) do
      Map.update(context, :browser_context_opts, [ignore_https_errors: true], fn opts ->
        Keyword.put(opts || [], :ignore_https_errors, true)
      end)
    end

    defp new_context(context, persona) do
      [conn: conn] = PhoenixTest.Playwright.Case.do_setup(context)
      capture = FailureCapture.start!(conn)
      strict? = not Map.get(context, :allow_browser_failures, false)

      ExUnit.Callbacks.on_exit(fn ->
        failures = FailureCapture.stop(capture)

        if strict? and failures != [] do
          raise ExUnit.AssertionError,
            message: "persona #{persona}: " <> FailureCapture.format(failures)
        end
      end)

      {conn, capture}
    end

    defp host_context(run, persona) do
      Map.merge(run.context, %{locale: run.locale, persona: persona, bindings: run.bindings})
    end

    # --- The steps ---------------------------------------------------------------------

    # Every step of the journey, in order, as its persona: the results the
    # manifest records, and the failure that stopped the journey, if one did.
    @doc false
    @spec walk(map()) :: {[map()], {String.t(), Exception.t(), list()} | nil}
    def walk(run) do
      steps = Ir.step_surfaces(run.journey)

      {results, {_run, failure}} =
        steps
        |> Enum.with_index(1)
        |> Enum.map_reduce({run, nil}, fn
          {{step, _surface}, _n}, {run, failure} when failure != nil ->
            {skipped_step(step), {run, failure}}

          {{step, surface}, n}, {run, nil} ->
            {result, run, failure} = run_step(run, step, surface, n)
            {result, {run, failure}}
        end)

      {close_windows(results, run), failure}
    end

    defp run_step(run, %Dsl.Step{} = step, surface, n) do
      label = "#{String.pad_leading(Integer.to_string(n), 2, "0")}-#{step.name}"
      app = run.apps[step.app || Info.default_app(run.module)]
      {run, tour} = if Apps.a2ui?(app), do: tour_check(run, step, surface), else: {run, :none}
      evidence? = evidence?(run)
      # Every entity carries its node in the IR: an `await` and an `expect
      # request` are recorded by it in any run.
      body = indexed_body(run, step)
      requests = run.requests[step.as]
      :ok = Requests.step(requests, Map.fetch!(run.conns, step.as), label)

      acc = %{
        run: run,
        step: step,
        app: app,
        surface: surface,
        cursor: cursor(run, label),
        figures: [],
        correlation_id: nil,
        span_ids: [],
        unconfirmed: nil,
        acted: [],
        bound: %{},
        tasks: [],
        shown: [],
        tour_checked: false,
        on: surface,
        effect: nil,
        interactions: [],
        expectations: [],
        audits: [],
        node: nil,
        halt: nil,
        awaits: [],
        requests: [],
        retries: [],
        preflights: preflights(step.body),
        started_at: DateTime.utc_now()
      }

      {acc, error} =
        [:refresh_sessions]
        |> Kernel.++(with_tour(body, tour))
        |> Kernel.++([:end_of_step])
        |> Enum.reduce_while({acc, nil}, fn entity, {acc, nil} ->
          case attempt(acc, entity) do
            {:ok, %{halt: {error, stacktrace}} = after_entity} ->
              {:halt, {observe(%{after_entity | halt: nil}, entity, :error), {error, stacktrace}}}

            {:ok, after_entity} ->
              {:cont, {observe(after_entity, entity, :ok), nil}}

            {:error, error, stacktrace} ->
              {:halt, {observe(acc, entity, :error), {error, stacktrace}}}
          end
        end)

      acc = take_requests(acc, true)
      error = error || browser_failures(acc.run)
      secrets = acc.run.secrets

      # What the page showed when the step stopped, in any run.
      failure =
        error &&
          FailureSnapshot.take(Map.get(acc.run.conns, step.as), acc.run.dir, label, secrets)

      cursor = acc.cursor && Cursor.close(acc.cursor)

      result = %{
        name: Atom.to_string(step.name),
        actor: Atom.to_string(step.as),
        label: label,
        status: status(error),
        cursor: cursor,
        correlation_id: acc.correlation_id,
        span_ids: acc.span_ids,
        figures: Enum.reverse(acc.figures),
        bound: acc.bound,
        tasks: acc.tasks,
        shown: acc.shown,
        tour_checked: acc.tour_checked,
        awaits: acc.awaits,
        requests: Enum.map(acc.requests, &Requests.manifest_entry/1),
        captured_requests: acc.requests,
        retries: acc.retries,
        failure: failure,
        error: error && Exception.message(elem(error, 0))
      }

      result = if evidence?, do: Map.merge(result, step_evidence(acc, body)), else: result

      # No value of a session the run installed leaves the step: not in what the
      # manifest, the HAR and the failure snapshot record, nor in its error.
      result =
        Map.new(result, fn
          {:cursor, cursor} -> {:cursor, cursor}
          {key, value} -> {key, Secrets.scrub(value, secrets)}
        end)

      failure =
        error &&
          {label <> " (as #{step.as})", scrub_exception(elem(error, 0), secrets), elem(error, 1)}

      {result, acc.run, failure}
    end

    defp scrub_exception(error, []), do: error

    defp scrub_exception(%ExUnit.AssertionError{message: message} = error, secrets),
      do: %{error | message: Secrets.scrub(message, secrets)}

    defp scrub_exception(error, secrets) do
      message = Exception.message(error)
      scrubbed = Secrets.scrub(message, secrets)
      if scrubbed == message, do: error, else: %RuntimeError{message: scrubbed}
    end

    # What the step checks of its surface's tour (`AshBrowserTests.Journeys.Tours`).
    defp tour_check(%{tours: nil} = run, _step, _surface), do: {run, :none}

    defp tour_check(run, step, surface) do
      {tours, check} =
        Tours.check(
          run.tours,
          %{module: run.module, ir: run.ir, hash: Ir.hash(run.ir)},
          %{
            name: Atom.to_string(step.name),
            persona: Atom.to_string(step.as),
            surface: surface,
            acts?: Enum.any?(step.body, &acts?/1)
          },
          run.locale,
          run.host.manifest_opts(run.locale)
        )

      {%{run | tours: tours}, check}
    end

    # The tour is played after the figures taken before the step's first action
    # and just before it, then that action is judged as soon as it is done; a
    # step that acts on nothing plays it after its last entry.
    defp with_tour(body, :none), do: body

    defp with_tour(body, check) do
      case Enum.split_while(body, &(not acts?(&1))) do
        {before, [first | rest]} ->
          before ++ [{:tour, check}, first, {:tour_acted, check}] ++ rest

        {all, []} ->
          all ++ [{:tour, check}]
      end
    end

    # The steps that act through a manifest anchor (`AshA2ui.Manifest`'s `anchors`),
    # besides a `back` in the browser's history.
    @anchored [Dsl.PrimaryAction, Dsl.Reveal, Dsl.SelectCard, Dsl.Tab, Dsl.Sort, Dsl.Page]

    defp acts?({:node, entity, _ref}), do: acts?(entity)

    defp acts?(%struct{}),
      do:
        struct in ([
                     Dsl.RowAction,
                     Dsl.Fill,
                     Dsl.NextStep,
                     Dsl.Back,
                     Dsl.Submit,
                     Dsl.OpenRow,
                     Dsl.Search
                   ] ++ @anchored)

    defp acts?(_entity), do: false

    # A span window per step, over the test's own spans. A deployment's spans are
    # not this package's to read, so an operated step has none.
    defp cursor(%{mode: :test, key: key}, label), do: Trace.cursor(key, label)
    defp cursor(%{mode: :operated}, _label), do: nil

    # What any persona's browser reported going wrong since the last step, taken
    # from its capture so the step, not the test's exit, reports it. A round trip
    # to each page first delivers the events it has already sent.
    defp browser_failures(%{context: context} = run) do
      if Map.get(context, :allow_browser_failures, false) do
        nil
      else
        failures =
          for {persona, capture} <- Enum.sort(run.captures),
              failure <- take_failures(run.conns[persona], capture),
              do: {persona, failure}

        case failures do
          [] ->
            nil

          failures ->
            message =
              failures
              |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
              |> Enum.map_join("\n", fn {persona, failures} ->
                "persona #{persona}: " <> FailureCapture.format(failures)
              end)

            {%ExUnit.AssertionError{message: message}, []}
        end
      end
    end

    defp take_failures(conn, capture) do
      _ = conn && PhoenixTest.Playwright.evaluate(conn, "1")
      FailureCapture.take(capture, ~r//)
    catch
      :exit, _closed -> FailureCapture.take(capture, ~r//)
    end

    # A failure reported after the last step's check fails the test at exit, in
    # each capture's own callback, registered before this one and so run after it.
    # This callback makes the verdict final first (`seal/2`), so each capture's
    # own check later sees exactly what this one saw, and the test and the
    # manifest always agree.
    defp seal_on_exit(run, %Manifest{status: :passed} = manifest, dir) do
      ExUnit.Callbacks.on_exit(fn ->
        sealed = seal(run, manifest)
        if sealed != manifest, do: Manifest.write!(sealed, dir)
      end)

      :ok
    end

    defp seal_on_exit(_run, _manifest, _dir), do: :ok

    # Makes a passed run's verdict final: a round trip to each page delivers what
    # the browser already reported, then each capture is closed, and a failure a
    # browser reported after the last step's check rewrites the manifest as
    # failed. A failure reported after the close is ignored.
    @doc false
    @spec seal(map(), Manifest.t()) :: Manifest.t()
    def seal(%{context: context} = run, %Manifest{status: :passed} = manifest) do
      late =
        if Map.get(context, :allow_browser_failures, false),
          do: [],
          else:
            Enum.flat_map(run.captures, fn {persona, capture} ->
              close_capture(run.conns[persona], capture)
            end)

      if late == [] do
        manifest
      else
        message = "after the last step: " <> FailureCapture.format(late)

        steps =
          List.update_at(manifest.steps, -1, fn step ->
            %{step | status: :failed, error: message}
          end)

        %{manifest | status: :failed, steps: steps}
      end
    end

    def seal(_run, manifest), do: manifest

    defp close_capture(conn, capture) do
      _ = conn && PhoenixTest.Playwright.evaluate(conn, "1")
      FailureCapture.close(capture)
    catch
      :exit, _closed -> FailureCapture.close(capture)
    end

    defp status(nil), do: :passed
    defp status({%ExUnit.AssertionError{}, _stacktrace}), do: :failed
    defp status({_error, _stacktrace}), do: :errored

    defp attempt(acc, entity) do
      {:ok, act(acc, entity)}
    rescue
      error -> {:error, error, __STACKTRACE__}
    catch
      :exit, reason ->
        {:error, %RuntimeError{message: "exited: #{inspect(reason, limit: 5)}"}, __STACKTRACE__}
    end

    defp act(acc, :end_of_step), do: confirm_pending(acc)
    defp act(acc, :refresh_sessions), do: refresh_sessions(acc)

    # The tour's check never confirms a pending dialog: a figure of it may follow.
    defp act(_acc, {:tour, {:refused, message}}),
      do: raise(ExUnit.AssertionError, message: message)

    defp act(acc, {:tour, {:check, tour, tour_step, acts?}}) do
      acc = put_conn(acc, Tours.play!(conn(acc), acc.run.tours, tour, tour_step, acts?))
      if acts?, do: acc, else: %{acc | tour_checked: true}
    end

    defp act(acc, {:tour_acted, {:check, tour, tour_step, true}}) do
      %{put_conn(acc, Tours.acted!(conn(acc), tour, tour_step)) | tour_checked: true}
    end

    defp act(acc, {:tour_acted, {:refused, _message}}), do: acc

    defp act(acc, %Dsl.Figure{frame: :dialog} = figure), do: capture(acc, figure)
    defp act(acc, %Dsl.Figure{} = figure), do: acc |> confirm_pending() |> capture(figure)

    defp act(acc, %Dsl.Open{surface: surface, bindings: params}) do
      acc = confirm_pending(acc)

      bindings =
        Map.merge(acc.run.bindings, Map.new(params, fn {k, b} -> {k, binding!(acc.run, b)} end))

      url = Apps.url(acc.run.host, acc.app, surface, bindings)
      booted = {acc.step.as, acc.app.name}

      {result, outcome} =
        case Navigation.visit(conn(acc), acc.app, url,
               booted?: MapSet.member?(acc.run.booted, booted),
               requests: acc.run.requests[acc.step.as],
               locale: acc.run.locale
             ) do
          {:ok, conn, outcome} -> {{:ok, conn}, outcome}
          {:error, error, outcome} -> {{:error, error}, outcome}
        end

      acc = %{
        acc
        | retries: acc.retries ++ outcome.retries,
          requests: acc.requests ++ outcome.taken
      }

      acc =
        if outcome.booted?,
          do: update_in(acc, [:run, :booted], &MapSet.put(&1, booted)),
          else: acc

      case result do
        {:ok, conn} ->
          [anchors | preflights] = if acc.preflights == [], do: [[]], else: acc.preflights

          %{acc | on: surface, preflights: preflights}
          |> put_conn(conn)
          |> put_walked(%{rows: %{}, forms: %{}})
          |> anchor_preflight(anchors)

        # The page did not load or the app did not boot: the step errors, and
        # keeps the retries it made.
        {:error, error} ->
          halt(acc, error)
      end
    end

    # A DOM app's fields and controls are found by their anchors
    # (`AshBrowserTests.Journeys.Apps.selector!/4`).
    defp act(acc, %Dsl.Fill{form: nil, anchor: id, with: value}) do
      acc = confirm_pending(acc)
      what = "fill #{inspect(id)}"
      :ok = Apps.fill!(conn(acc), dom_selector!(acc, id), to_string(value), what)
      acc
    end

    defp act(acc, %Dsl.Click{anchor: id}) do
      acc = confirm_pending(acc)
      :ok = Apps.click!(conn(acc), dom_selector!(acc, id), "click #{inspect(id)}")
      acc
    end

    defp act(acc, %Dsl.Select{anchor: id, option: option}) do
      acc = confirm_pending(acc)
      what = "select #{inspect(id)} #{inspect(option)}"
      :ok = Apps.select!(conn(acc), dom_selector!(acc, id), option, what)
      acc
    end

    defp act(acc, %Dsl.Await{visible: {kind, binding}, within: within}) do
      record = binding!(acc.run, binding)
      app = acc.app.name
      context = host_context(acc.run, acc.step.as)

      {status, measured} =
        case Probe.await(Info.probe(acc.run.module), app, kind, record, within, context) do
          {:ok, measured} -> {"visible", measured}
          {:timeout, measured} -> {"timeout", measured}
          {:error, reason, measured} -> {"error", Map.put(measured, :reason, inspect(reason))}
        end

      entry =
        %{
          "kind" => Atom.to_string(kind),
          "binding" => Atom.to_string(binding),
          "app" => Atom.to_string(app),
          "status" => status,
          "within" => within,
          "waited_ms" => measured.waited_ms,
          "attempts" => measured.attempts
        }
        |> put_present("node", acc.node && acc.node.index)
        |> put_present("stalled_at", measured[:stalled_at] && to_string(measured.stalled_at))
        |> put_present("reason", measured[:reason])

      acc = %{acc | awaits: acc.awaits ++ [entry]}
      what = "await #{kind} #{binding} within #{within} ms"

      # A record that never became visible is not a failed expectation but a
      # system that did not finish: the step errors.
      case entry do
        %{"status" => "visible", "waited_ms" => waited} when waited <= within ->
          acc

        %{"status" => "visible", "waited_ms" => waited} ->
          halt(acc, %ExUnit.AssertionError{message: "#{what}: it took #{waited} ms"})

        %{"status" => "timeout"} ->
          stage = if entry["stalled_at"], do: " (stalled at #{entry["stalled_at"]})", else: ""

          halt(acc, %RuntimeError{
            message: "#{what}: not visible after #{measured.waited_ms} ms#{stage}"
          })

        %{"status" => "error"} ->
          halt(acc, %RuntimeError{message: "#{what}: the probe failed: #{entry["reason"]}"})
      end
    end

    defp act(acc, %Dsl.Fill{form: id, values: values}) do
      acc = acc |> confirm_pending() |> open_form(id)
      put_conn(acc, Forms.fill(conn(acc), form!(acc, id), values))
    end

    defp act(acc, %Dsl.NextStep{form: id}), do: walk_steps(acc, id, 1, &Forms.next_step/4)
    defp act(acc, %Dsl.Back{form: nil, to: to, anchor: id}), do: history_back(acc, to, id)
    defp act(acc, %Dsl.Back{form: id}), do: walk_steps(acc, id, -1, &Forms.back/4)

    defp act(acc, %Dsl.Submit{form: id, as: as}) do
      acc = acc |> confirm_pending() |> open_form(id)
      form = form!(acc, id)
      subject = walked(acc).rows[form.table]
      acc = put_conn(acc, Forms.submit(conn(acc), form))
      record = submitted(acc, form, subject, as)

      acc =
        acc
        |> put_walked(update_in(walked(acc).forms, &Map.delete(&1, id)))
        |> Map.update!(
          :acted,
          &(&1 ++ [%{resource: form.resource, action: form.ash_action, record: record}])
        )

      if as,
        do: %{
          put_in(acc.run.bindings[as], record)
          | bound: Map.put(acc.bound, Atom.to_string(as), to_string(record.id))
        },
        else: acc
    end

    defp act(acc, %Dsl.OpenRow{table: id, on: binding}) do
      acc = confirm_pending(acc)
      record = binding!(acc.run, binding)
      conn = Forms.open_row(conn(acc), table!(acc, id), to_string(record.id), manifest!(acc))
      acc |> put_conn(conn) |> put_walked(put_in(walked(acc).rows[id], binding))
    end

    # A search counts once the table read again for it: a LiveView event that ran
    # a read of the table's resource, after the text went in. Typing that applies
    # nothing fails here, not at a later step.
    defp act(%{run: %{mode: :operated}} = acc, %Dsl.Search{table: id, text: text}) do
      acc = confirm_pending(acc)
      settle(put_conn(acc, Forms.search(conn(acc), table!(acc, id), text)))
    end

    defp act(acc, %Dsl.Search{table: id, text: text}) do
      acc = confirm_pending(acc)
      table = table!(acc, id)
      cursor = Trace.cursor(acc.run.key, acc.cursor.label)
      acc = put_conn(acc, Forms.search(conn(acc), table, text))
      acc = put_conn(acc, Browser.flush_browser_spans(conn(acc)))

      chain =
        try do
          Trace.assert_chain(
            cursor,
            [Trace.handle_event(), Trace.ash_action(resource: inspect(table.resource))],
            timeout: Forms.wait_ms()
          )
        rescue
          error in ExUnit.AssertionError ->
            reraise ExUnit.AssertionError,
                    [
                      message:
                        "search #{inspect(id)}: the table did not read again for the search; " <>
                          error.message
                    ],
                    __STACKTRACE__
        end

      settle(%{acc | span_ids: Enum.uniq(acc.span_ids ++ Enum.map(chain, & &1.span_id))})
    end

    defp act(acc, %Dsl.RowAction{} = row_action) do
      acc = confirm_pending(acc)
      action = row_action!(acc, row_action.id)
      record = binding!(acc.run, row_action.on)
      row = %{id: to_string(record.id), text: "#{row_action.on} (#{record.id})", inputs: %{}}

      conn = RowActions.perform(conn(acc), row, action, confirm: not row_action.confirm)
      acted = %{resource: action.resource, action: action.ash_action, record: record}
      acc = %{put_conn(acc, conn) | acted: acc.acted ++ [acted]}
      if row_action.confirm, do: %{acc | unconfirmed: action}, else: acc
    end

    defp act(acc, %Dsl.Tab{anchor: id}) do
      anchor = anchor!(acc, id, :tab)
      preset = to_string(anchor.preset)

      change_state(acc, anchor, "tab #{inspect(id)}", nil, anchor.selector, &(&1 == preset))
    end

    defp act(acc, %Dsl.SelectCard{anchor: id}) do
      anchor = anchor!(acc, id, :card)

      change_state(acc, anchor, "select_card #{inspect(id)}", nil, anchor.selector, fn filters ->
        Enum.all?(anchor.filters, fn {field, values} ->
          filter_values(filters, field) == Enum.sort(Enum.map(values, &to_string/1))
        end)
      end)
    end

    # A header that sorts the other way first is clicked again; a third click
    # would only turn it back.
    defp act(acc, %Dsl.Sort{anchor: id, direction: direction}) do
      anchor = anchor!(acc, id, :sort)
      target = %{"field" => to_string(anchor.sort_field), "dir" => to_string(direction)}
      what = "sort #{inspect(id)} #{direction}"

      change_state(acc, anchor, what, nil, anchor.selector, &sorted?(&1, target), 2)
    end

    defp act(acc, %Dsl.Page{anchor: id, to: to}) do
      anchor = anchor!(acc, id, :page)
      control = page_control(anchor, to)
      what = "page #{inspect(id)} #{to}"
      acc = confirm_pending(acc)
      conn = conn(acc)
      from = page_number(read_state!(acc, conn, anchor, what).value)
      target = if to == :next, do: from + 1, else: from - 1

      case Anchors.await_control(conn, nil, control) do
        :ready ->
          change_state(acc, anchor, what, nil, control, &(page_number(&1) == target))

        status ->
          raise ExUnit.AssertionError,
            message:
              "#{what}: there is no #{to} page from page #{from}: its control #{control} is #{status}"
      end
    end

    defp act(acc, %Dsl.Reveal{anchor: id, on: binding}) do
      acc = confirm_pending(acc)
      anchor = anchor!(acc, id, :reveal)
      what = "reveal #{inspect(id)} on #{binding}"
      conn = conn(acc)
      scope = row_scope(acc, binding)
      usable!(conn, scope, anchor.selector, what)

      unless Anchors.click(conn, scope, anchor.selector),
        do:
          raise(ExUnit.AssertionError,
            message: "#{what}: #{anchor.selector} could not be clicked"
          )

      case Anchors.list(conn, scope, anchor.revealed_selector) do
        [_ | _] = values ->
          %{acc | effect: effect("revealed", nil, :none, values)}

        _nothing ->
          raise ExUnit.AssertionError,
            message: "#{what}: the click revealed nothing (#{anchor.revealed_selector})"
      end
    end

    # The persona leaves the list for the record: what the list held is kept for
    # a later `back`, and the page it lands on must be the record's.
    defp act(acc, %Dsl.PrimaryAction{anchor: id, on: binding}) do
      acc = confirm_pending(acc)
      anchor = anchor!(acc, id, :primary_action)
      what = "primary_action #{inspect(id)} on #{binding}"
      record_id = to_string(binding!(acc.run, binding).id)
      conn = conn(acc)
      scope = row_scope(acc, binding)
      usable!(conn, scope, anchor.selector, what)
      acc = remember_list(acc, anchor.table)
      surface_id = manifest!(acc).surface_id
      before = read!(conn, surface_id, nil, what)

      unless Anchors.click(conn, scope, anchor.selector),
        do:
          raise(ExUnit.AssertionError,
            message: "#{what}: #{anchor.selector} could not be clicked"
          )

      landed? = &(&1.href != before.href and String.contains?(&1.href, record_id))

      case Anchors.await(conn, surface_id, nil, landed?) do
        {:ok, landed} ->
          %{acc | effect: effect("landed", nil, page_path(before.href), page_path(landed.href))}

        {:timeout, last} ->
          raise ExUnit.AssertionError,
            message:
              "#{what}: the page did not land on record #{record_id}: it is #{describe(last)}"
      end
    end

    defp act(acc, %Dsl.Expect{} = expect) do
      acc =
        acc
        |> act({:expect_part, :expect, expect})
        |> expect_shows(expect)
        |> expect_task(expect)

      acc = Enum.reduce(expect.text, acc, &act(&2, {:expect_part, :text, &1}))
      acc = if expect.row, do: act(acc, {:expect_part, :row, expect.row}), else: acc
      Enum.reduce(expect.request, acc, &act(&2, {:expect_part, :request, &1}))
    end

    # A run that captures evidence walks an `expect` as the parts the IR has
    # nodes for (`evidence_body/2`), in the order `act/2` above runs them, so it
    # can tell which part failed.
    defp act(acc, {:expect_part, :expect, expect}) do
      acc = confirm_pending(acc)

      acc =
        if expect.lands_on do
          path = Apps.url(acc.run.host, acc.app, expect.lands_on, acc.run.bindings)
          path = if acc.app.default?, do: path, else: URI.parse(path).path
          conn = PhoenixTest.assert_path(conn(acc), path, timeout: 15_000)
          %{put_conn(acc, conn) | on: expect.lands_on}
        else
          acc
        end

      acc
      |> settle()
      |> expect_trace(expect)
      |> expect_audit(expect)
      |> expect_record(expect)
    end

    defp act(acc, {:expect_part, :shows, expect}), do: expect_shows(acc, expect)
    defp act(acc, {:expect_part, :task, expect}), do: expect_task(acc, expect)

    defp act(acc, {:expect_part, :text, {id, text}}) do
      acc = settle(confirm_pending(acc))
      what = "expect text #{inspect(id)}"
      _read = Apps.await_text!(conn(acc), dom_selector!(acc, id), [text], what)
      acc
    end

    defp act(acc, {:expect_part, :row, {id, opts}}) do
      acc = settle(confirm_pending(acc))
      binding = Keyword.fetch!(opts, :on)
      key = to_string(binding!(acc.run, binding).id)
      locator = Apps.locator!(acc.app, acc.on, id, acc.run.locale)
      what = "expect row #{inspect(id)} on #{binding}"
      texts = List.wrap(Keyword.get(opts, :text, []))
      _read = Apps.await_text!(conn(acc), Apps.row_selector(locator, key), texts, what)
      acc
    end

    defp act(acc, {:expect_part, :request, expected}), do: expect_request(acc, expected)

    defp act(acc, {:node, entity, ref}), do: act(%{acc | node: ref}, entity)

    # The form as the persona has it open, opening it first when it is not.
    defp open_form(acc, id) do
      if Map.has_key?(walked(acc).forms, id) do
        acc
      else
        form = form!(acc, id)

        row_id =
          if form.mode == :update do
            binding =
              walked(acc).rows[form.table] ||
                raise ArgumentError,
                      "form #{inspect(id)} edits a row of table #{inspect(form.table)}; " <>
                        "open that row with open_row first"

            to_string(binding!(acc.run, binding).id)
          end

        conn = Forms.open(conn(acc), form, row_id, manifest!(acc))
        acc |> put_conn(conn) |> put_walked(put_in(walked(acc).forms[id], 0))
      end
    end

    defp walk_steps(acc, id, by, fun) do
      acc = confirm_pending(acc)
      form = form!(acc, id)

      at =
        Map.get(walked(acc).forms, id) ||
          raise ArgumentError, "form #{inspect(id)} is not open; fill it first"

      to = if at + by >= 0, do: Enum.at(form.steps, at + by)
      conn = fun.(conn(acc), form, Enum.at(form.steps, at), to)
      acc |> put_conn(conn) |> put_walked(put_in(walked(acc).forms[id], at + by))
    end

    # The record a submit wrote: an edit form's is the opened row's; a create
    # form's is the one the host finds, when it is bound or audited.
    defp submitted(acc, %{mode: :update}, subject, _as), do: binding!(acc.run, subject)

    defp submitted(acc, form, _subject, as) do
      host = acc.run.host
      acted = %{resource: form.resource, action: form.ash_action, since: acc.started_at}

      cond do
        function_exported?(host, :created, 2) ->
          host.created(acted, host_context(acc.run, acc.step.as))

        as != nil ->
          raise ArgumentError,
                "#{inspect(host)} implements no created/2, so `submit #{inspect(form.id)}, " <>
                  "as: #{inspect(as)}` cannot bind the record it created"

        true ->
          nil
      end
    end

    defp confirm_pending(%{unconfirmed: nil} = acc), do: acc

    defp confirm_pending(%{unconfirmed: action} = acc) do
      %{put_conn(acc, RowActions.confirm(conn(acc), action)) | unconfirmed: nil}
    end

    defp settle(acc) do
      {conn, _state} = AshBrowserTests.Settle.wait!(conn(acc))
      put_conn(acc, conn)
    end

    # The step stops here, keeping what the entity measured before it did.
    defp halt(acc, error) do
      {_, stacktrace} = Process.info(self(), :current_stacktrace)
      %{acc | halt: {error, stacktrace}}
    end

    defp put_present(map, _key, nil), do: map
    defp put_present(map, key, value), do: Map.put(map, key, value)

    # --- DOM apps ----------------------------------------------------------------------

    defp dom_selector!(acc, id), do: Apps.selector!(acc.app, acc.on, id, acc.run.locale)

    # For each `open` of the step, in order, the anchors its `fill`, `select` and
    # `click` entries use up to and including its first `click`, before the next
    # `open`: what must be on the page it opened before anything acts. What
    # appears only once something was clicked is waited for where it is used.
    defp preflights(body) do
      body
      |> Enum.chunk_while(
        nil,
        fn
          %Dsl.Open{}, nil -> {:cont, {[], false}}
          %Dsl.Open{}, {ids, _clicked} -> {:cont, Enum.reverse(ids), {[], false}}
          _entity, nil -> {:cont, nil}
          _entity, {_ids, true} = chunk -> {:cont, chunk}
          %Dsl.Click{anchor: id}, {ids, false} -> {:cont, {[id | ids], true}}
          %Dsl.Fill{form: nil, anchor: id}, {ids, false} -> {:cont, {[id | ids], false}}
          %Dsl.Select{anchor: id}, {ids, false} -> {:cont, {[id | ids], false}}
          _entity, chunk -> {:cont, chunk}
        end,
        fn
          nil -> {:cont, nil}
          {ids, _clicked} -> {:cont, Enum.reverse(ids), nil}
        end
      )
      |> Enum.map(&Enum.uniq/1)
    end

    # Every anchor the step is about to act on renders on the page it opened, inside
    # its scope and exactly once, or the step fails naming each one that does not,
    # before anything acts. A locator that finds several elements fails: the step
    # never acts on the first of them.
    defp anchor_preflight(acc, []), do: acc

    defp anchor_preflight(acc, ids) do
      if Apps.a2ui?(acc.app) do
        acc
      else
        case Apps.preflight(conn(acc), acc.app, acc.on, ids, acc.run.locale) do
          [] ->
            acc

          problems ->
            raise ExUnit.AssertionError,
              message:
                "app #{acc.app.name}, surface #{acc.on}: #{Apps.describe_problems(problems)}"
        end
      end
    end

    # --- Requests ----------------------------------------------------------------------

    defp take_requests(acc, all?) do
      case acc.run.requests[acc.step.as] do
        nil -> acc
        pid -> %{acc | requests: acc.requests ++ Requests.take(pid, conn(acc), all?)}
      end
    catch
      :exit, _closed -> acc
    end

    # The step made the request: one it has not matched yet, answered below 400.
    # Waited for, as a page's request follows the click that made it. When its
    # app's spans are read, the server's span for it must be found by the trace
    # id it carried.
    defp expect_request(acc, expected) do
      what = "expect request #{Requests.describe(expected)}"

      if acc.run.requests[acc.step.as] == nil do
        raise ArgumentError,
              "#{what}: no app the journey walks declares API origins " <>
                "(c:AshBrowserTests.Journeys.Host.app/1), so its requests are not captured"
      end

      deadline = System.monotonic_time(:millisecond) + Forms.wait_ms()
      {acc, index} = await_request(acc, expected, deadline)

      if index == nil do
        seen =
          case acc.requests do
            [] -> "none"
            requests -> Enum.map_join(requests, ", ", &describe_captured/1)
          end

        raise ExUnit.AssertionError,
          message: "#{what}: the step made no such request (it made #{seen})"
      end

      request = Enum.at(acc.requests, index)

      cond do
        request.status == nil ->
          raise ExUnit.AssertionError, message: "#{what}: it had no answer"

        request.status >= 400 ->
          raise ExUnit.AssertionError, message: "#{what}: it was answered #{request.status}"

        true ->
          :ok
      end

      server = expect_server_span(acc, request, expected, what)
      node = acc.node && acc.node.index
      request = request |> Map.put(:node, node) |> Map.put(:server, server)
      %{acc | requests: List.replace_at(acc.requests, index, request)}
    end

    defp await_request(acc, expected, deadline) do
      acc = take_requests(acc, false)

      index =
        Enum.find_index(acc.requests, &(&1[:node] == nil and Requests.matches?(&1, expected)))

      cond do
        index != nil ->
          {acc, index}

        System.monotonic_time(:millisecond) < deadline ->
          Process.sleep(50)
          await_request(acc, expected, deadline)

        true ->
          {acc, nil}
      end
    end

    defp describe_captured(request) do
      name = if request.operation, do: " #{request.operation_type} #{request.operation}", else: ""
      "#{request.method} #{request.route}#{name} (#{request.status || "no answer"})"
    end

    # The server span that answered the request, as `%{trace_id:, span_id:}`, or
    # `nil` when its app reads no backend. The manifest records it, so a reader
    # of the run can tell a request the server is known to have handled from one
    # only the browser saw.
    defp expect_server_span(acc, request, expected, what) do
      app = acc.run.apps[request.app]

      cond do
        app == nil or app.backend == nil ->
          nil

        request.trace_id == nil ->
          raise ExUnit.AssertionError,
            message: "#{what}: it carried no trace id, so its server span cannot be read"

        true ->
          matcher =
            case expected do
              {:graphql, operation, type} ->
                Trace.graphql_operation(operation: operation, type: type)

              {:http, method, route} ->
                Trace.http_server(method: method, route: route)
            end

          span =
            Trace.assert_span(
              {:trace_id, request.trace_id},
              matcher,
              Keyword.merge([timeout: Forms.wait_ms()], app.backend)
            )

          %{trace_id: span.trace_id, span_id: span.span_id}
      end
    end

    # --- Expectations ------------------------------------------------------------------

    defp expect_trace(acc, %Dsl.Expect{trace: []}), do: acc

    # An operated run proves in the browser only what the browser shows: where
    # the persona landed and what the page shows. Its trace, audit rows, records
    # and process tasks are the deployment's to prove when the run finishes
    # (`c:AshBrowserTests.Journeys.Host.operated_finish/4`), so its steps record
    # none of them as measured.
    defp expect_trace(%{run: %{mode: :operated}} = acc, _expect), do: acc

    defp expect_trace(acc, %Dsl.Expect{trace: kinds} = expect) do
      acc = put_conn(acc, Browser.flush_browser_spans(conn(acc)))

      chain =
        case Enum.map(kinds, &matcher/1) do
          [one] -> [Trace.assert_span(acc.cursor, one)]
          matchers -> Trace.assert_chain(acc.cursor, matchers)
        end

      root = hd(chain)

      correlation_id =
        if expect.one_correlation do
          Trace.assert_one_correlation(
            acc.cursor,
            &(&1.trace_id == root.trace_id and &1.span_id == root.span_id)
          )
        else
          Enum.find_value(chain, & &1.attributes[@correlation_id])
        end

      span_ids =
        if correlation_id do
          for span <- Trace.spans(acc.cursor),
              span.attributes[@correlation_id] == correlation_id,
              do: span.span_id
        else
          Enum.map(chain, & &1.span_id)
        end

      %{
        acc
        | correlation_id: correlation_id,
          span_ids: Enum.uniq(acc.span_ids ++ Enum.map(chain, & &1.span_id) ++ span_ids)
      }
    end

    defp matcher({:ash_action, action}), do: Trace.ash_action(action: action)
    defp matcher(kind), do: apply(Trace, kind, [])

    defp expect_audit(acc, %Dsl.Expect{audit: false}), do: acc
    defp expect_audit(%{run: %{mode: :operated}} = acc, _expect), do: acc

    defp expect_audit(%{correlation_id: nil}, %Dsl.Expect{audit: true}) do
      raise ExUnit.AssertionError,
        message: "expect audit: no correlation id was traced in this step to find audit rows by"
    end

    defp expect_audit(%{acted: []}, %Dsl.Expect{audit: true}) do
      raise ExUnit.AssertionError,
        message:
          "expect audit: the step performed no row action or form submit, " <>
            "so there is no action whose audit row to find"
    end

    # Every row action of the step wrote its own row: by its action, about its
    # record, under the step's correlation id, since the step began.
    defp expect_audit(acc, %Dsl.Expect{audit: true}) do
      host = acc.run.host

      unless function_exported?(host, :assert_audit, 3) do
        raise ArgumentError,
              "#{inspect(host)} implements no assert_audit/3, so `expect audit: true` cannot be proven"
      end

      answers =
        for acted <- acc.acted do
          if acted.record == nil do
            raise ArgumentError,
                  "expect audit: #{inspect(host)} implements no created/2, so the record " <>
                    "#{inspect(acted.resource)}.#{acted.action} created is unknown"
          end

          answer =
            host.assert_audit(
              acc.correlation_id,
              Map.put(acted, :since, acc.started_at),
              host_context(acc.run, acc.step.as)
            )

          {acted, answer}
        end

      %{acc | audits: acc.audits ++ answers}
    end

    defp expect_record(acc, %Dsl.Expect{record: nil}), do: acc
    defp expect_record(%{run: %{mode: :operated}} = acc, _expect), do: acc

    defp expect_record(acc, %Dsl.Expect{record: {binding, expected}}) do
      record = acc.run |> binding!(binding) |> Ash.reload!(authorize?: false)

      mismatches =
        Enum.flat_map(expected, fn {attribute, value} ->
          actual = Map.get(record, attribute)

          if actual == value or to_string(actual) == to_string(value),
            do: [],
            else: ["#{attribute} is #{inspect(actual)}, expected #{inspect(value)}"]
        end)

      if mismatches != [] do
        raise ExUnit.AssertionError,
          message: "expect record #{binding}: " <> Enum.join(mismatches, "; ")
      end

      acc
    end

    defp expect_shows(acc, %Dsl.Expect{shows: []}), do: acc

    # What it checked goes in the run manifest, as the declaration writes it, so
    # approval can tell a check made from one never made.
    defp expect_shows(acc, %Dsl.Expect{shows: shows}) do
      acc = put_conn(acc, Forms.assert_shows!(conn(acc), manifest!(acc), shows))
      %{acc | shown: acc.shown ++ Enum.map(shows, &shown/1)}
    end

    defp shown({:section, id}), do: %{"type" => "section", "section" => id}

    defp shown({:field, within, name}),
      do: %{"type" => "field", "in" => within, "field" => to_string(name)}

    defp expect_task(acc, %Dsl.Expect{task: nil}), do: acc
    defp expect_task(%{run: %{mode: :operated}} = acc, _expect), do: acc

    defp expect_task(acc, %Dsl.Expect{task: task, subject: subject}) do
      found =
        task!(
          acc.run.host,
          task,
          subject,
          binding!(acc.run, subject),
          host_context(acc.run, acc.step.as)
        )

      %{acc | tasks: acc.tasks ++ [found]}
    end

    # --- Figures -----------------------------------------------------------------------

    # An operated run records no figures: a deployment's pages show its people's
    # data, and figures come only from a seeded world.
    defp capture(%{run: %{mode: :operated}} = acc, _figure), do: acc

    defp capture(acc, %Dsl.Figure{} = figure) do
      host = acc.run.host

      file =
        Manifest.figure_key(Atom.to_string(acc.step.name), Atom.to_string(figure.name)) <> ".png"

      selector = frame_selector(acc, figure.frame, Path.rootname(file))

      masks =
        Enum.map(figure.mask, fn
          {region, opts} -> {host.mask(region), Keyword.get(opts, :width)}
          region -> {host.mask(region), nil}
        end)

      {conn, shot} =
        Figure.capture(conn(acc), Path.join(acc.run.dir, file), selector: selector, mask: masks)

      raster =
        case Raster.decode(shot.png) do
          {:ok, raster} -> raster
          {:error, reason} -> raise "figure #{figure.name} does not decode: #{reason}"
        end

      fields = [
        name: Atom.to_string(figure.name),
        file: file,
        file_sha256: shot.sha256,
        raster_sha256: Raster.hash(raster),
        width: raster.width,
        height: raster.height,
        settled: shot.settled["settled"] == true,
        highlight: highlight(acc, conn, figure.highlight, selector, raster)
      ]

      fields =
        if evidence?(acc.run),
          do: fields ++ [a11y: Evidence.region_text(conn, selector, region(figure.frame))],
          else: fields

      recorded = struct!(Manifest.Figure, fields)

      if acc.run.pseudo?, do: assert_translated!(acc, conn, selector, figure)

      %{put_conn(acc, conn) | figures: [recorded | acc.figures]}
    end

    defp assert_translated!(acc, conn, selector, figure) do
      host = acc.run.host

      data =
        if function_exported?(host, :visible_data, 1),
          do: host.visible_data(acc.run.bindings),
          else: []

      where = "surface #{acc.surface}, figure #{acc.step.name}.#{figure.name}"

      Untranslated.assert_translated!(conn, selector, read_masks(figure.mask, host), data, where)
    end

    @doc false
    # The selectors the untranslated check skips, from a figure's declared mask
    # regions. The `:as_of` region is masked in pixels for its volatile time of
    # day, which has no words; its label ("As of") is text, so it is read. Every
    # other mask is skipped. Asked of the region name, so a host whose `mask/1`
    # has no `:as_of` clause is not called with it.
    @spec read_masks([atom() | {atom(), keyword()}], module()) :: [String.t()]
    def read_masks(regions, host) do
      for region <- regions,
          name = if(is_tuple(region), do: elem(region, 0), else: region),
          name != :as_of,
          do: host.mask(name)
    end

    defp region(frame) when frame in [:page, :dialog], do: Atom.to_string(frame)
    defp region({kind, _id}), do: Atom.to_string(kind)

    defp frame_selector(_acc, :page, _key), do: nil
    defp frame_selector(_acc, :dialog, _key), do: @dialog
    defp frame_selector(acc, {:row, binding}, _key), do: row_selector(acc, binding)

    defp frame_selector(acc, {:form, id}, key),
      do: Forms.frame_selector(conn(acc), form!(acc, id), key)

    defp frame_selector(acc, {:section, id}, _key) do
      case Enum.find(manifest!(acc).sections, &(&1.id == id)) do
        %{selector: selector} -> selector <> " >> visible=true"
        nil -> raise ArgumentError, "surface #{acc.surface} draws no section #{inspect(id)}"
      end
    end

    defp frame_selector(acc, {:table, table_id}, _key) do
      manifest = manifest!(acc)

      case Enum.find(manifest.tables, &(&1.id == table_id)) do
        %{component_id: id} when is_binary(id) ->
          ~s([#{manifest.attributes.component}="#{id}"] >> visible=true)

        nil ->
          raise ArgumentError, "surface #{acc.surface} has no table #{inspect(table_id)}"

        _sectioned ->
          raise ArgumentError, "table #{inspect(table_id)} has no fixed element to frame"
      end
    end

    # The grid draws each record twice (the wide layout's row and the narrow
    # layout's card), only one of them shown.
    defp row_selector(acc, binding) do
      record = binding!(acc.run, binding)
      Forms.row_selector(manifest!(acc), to_string(record.id)) <> " >> visible=true"
    end

    # The same row as a CSS selector, for `AshBrowserTests.Anchors`, which keeps
    # only the rows that are shown.
    defp row_scope(acc, binding) do
      record = binding!(acc.run, binding)
      Forms.row_selector(manifest!(acc), to_string(record.id))
    end

    # The highlighted row's box in the figure's pixels: relative to the frame
    # element, scaled from CSS pixels to the raster's.
    defp highlight(_acc, _conn, nil, _selector, _raster), do: nil

    defp highlight(acc, conn, {:row, binding}, selector, raster) do
      row = Figure.box(conn, row_selector(acc, binding))

      origin =
        if selector,
          do: Figure.box(conn, selector),
          else: %{x: 0, y: 0, width: raster.width}

      scale = raster.width / origin.width

      %{
        x: (row.x - origin.x) * scale,
        y: (row.y - origin.y) * scale,
        width: row.width * scale,
        height: row.height * scale
      }
    end

    # --- Anchors ----------------------------------------------------------------------

    # Clicks `control` (up to `clicks` times, each until the state moves) until the
    # data model at the anchor's state path satisfies `done?`. A click that moves
    # nothing fails the step, as does a control that cannot be used.
    defp change_state(acc, anchor, what, scope, control, done?, clicks \\ 1) do
      acc = confirm_pending(acc)
      conn = conn(acc)
      usable!(conn, scope, control, what)
      before = read_state!(acc, conn, anchor, what)
      reached = click_until(acc, conn, anchor, what, {scope, control}, done?, before, clicks)
      acc = %{acc | effect: effect("state", anchor.state, before.value, reached.value)}
      remember_list(acc, anchor.table)
    end

    defp click_until(acc, conn, anchor, what, {scope, control} = target, done?, last, clicks) do
      unless Anchors.click(conn, scope, control),
        do: raise(ExUnit.AssertionError, message: "#{what}: #{control} could not be clicked")

      moved? = &(&1.value != last.value)
      surface_id = manifest!(acc).surface_id

      case Anchors.await(conn, surface_id, anchor.state, moved?) do
        {:ok, now} ->
          cond do
            done?.(now.value) ->
              now

            clicks > 1 ->
              click_until(acc, conn, anchor, what, target, done?, now, clicks - 1)

            true ->
              raise ExUnit.AssertionError,
                message:
                  "#{what}: #{anchor.state} became #{inspect(now.value)}, not what the step asks for"
          end

        {:timeout, now} ->
          raise ExUnit.AssertionError,
            message:
              "#{what}: the click changed nothing: #{anchor.state} stayed #{inspect(last.value)} " <>
                "(now #{describe(now)})"
      end
    end

    defp usable!(conn, scope, control, what) do
      case Anchors.await_control(conn, scope, control) do
        :ready ->
          :ok

        status ->
          raise ExUnit.AssertionError,
            message: "#{what}: its control #{control}#{if scope, do: " in #{scope}"} is #{status}"
      end
    end

    defp read_state!(acc, conn, anchor, what),
      do: read!(conn, manifest!(acc).surface_id, anchor.state, what)

    # The page renders its surface a round trip after it connects: the read waits
    # for it.
    defp read!(conn, surface_id, path, what) do
      case Anchors.await(conn, surface_id, path, fn _read -> true end) do
        {:ok, read} -> read
        {:timeout, {:error, reason}} -> raise ExUnit.AssertionError, message: "#{what}: #{reason}"
      end
    end

    # The query state a `back` must bring back: the page, preset, filters, search
    # and sort.
    @restored ~w(preset filters search sort page)

    # Keeps what the persona's list of `table` holds now (the page's address and
    # its query state), for a later `back` to the surface.
    defp remember_list(acc, table) do
      manifest = manifest!(acc)

      case Enum.find(manifest.anchors, &(&1.kind == :history and &1.table == table)) do
        %{state: path} ->
          case Anchors.read(conn(acc), manifest.surface_id, path) do
            {:ok, read} ->
              left = %{href: read.href, query: restored(read.value)}
              put_in(acc, [:run, :left, {acc.step.as, acc.surface}], left)

            {:error, _unreadable} ->
              acc
          end

        nil ->
          acc
      end
    end

    defp restored(query) when is_map(query), do: Map.take(query, @restored)
    defp restored(_none), do: %{}

    # An address as the evidence records one: its path and query, redacted, never
    # the host the run happened to use.
    defp page_path(href), do: AshJourneys.Manifest.Measurement.url(href)["path"]

    # Back in the browser's history to `to`: the page the persona left, with its
    # list as it was left: the same address, page, preset, filters, search and
    # sort.
    defp history_back(acc, to, id) do
      acc = confirm_pending(acc)
      what = "back to #{inspect(to)}"
      manifest = %{acc | surface: to} |> manifest!()

      anchor =
        Enum.find(manifest.anchors, &(&1.id == id and &1.kind == :history)) ||
          raise ExUnit.AssertionError,
            message: "#{what}: surface #{inspect(to)} draws no history anchor #{inspect(id)}"

      left =
        Map.get(acc.run.left, {acc.step.as, to}) ||
          raise ExUnit.AssertionError,
            message: "#{what}: the persona left no list of #{inspect(to)} to go back to"

      # A page left while it still reads takes its read with it. In a sandboxed test that
      # read holds the one connection every page of the test shares, and the connection goes
      # too: the page gone back to finds no persona and no rows, and asks for a sign-in.
      {conn, _state} = AshBrowserTests.Settle.wait!(conn(acc))
      conn = Anchors.back(conn)

      back? = &(&1.href == left.href and restored(&1.value) == left.query)

      case Anchors.await(conn, manifest.surface_id, anchor.state, back?) do
        {:ok, now} ->
          before = Jason.encode!(%{path: page_path(left.href), query: left.query})
          now = %{path: page_path(now.href), query: restored(now.value)}

          %{acc | surface: to, on: to, effect: effect("restored", nil, before, now)}
          |> put_walked(%{rows: %{}, forms: %{}})

        {:timeout, now} ->
          raise ExUnit.AssertionError,
            message:
              "#{what}: the page came back as #{describe(now)}, not as it was left " <>
                "(#{left.href} with #{inspect(left.query)})"
      end
    end

    defp anchor!(acc, id, kind) do
      case Enum.find(manifest!(acc).anchors, &(&1.id == id)) do
        %{kind: ^kind} = anchor ->
          anchor

        %{kind: other} ->
          raise ArgumentError,
                "surface #{acc.surface}: anchor #{inspect(id)} is a #{other} anchor, not a #{kind} one"

        nil ->
          raise ExUnit.AssertionError,
            message:
              "surface #{acc.surface} has no #{kind} anchor #{inspect(id)} as this run renders it"
      end
    end

    defp filter_values(filters, field) when is_map(filters) do
      filters |> Map.get(to_string(field)) |> List.wrap() |> Enum.map(&to_string/1) |> Enum.sort()
    end

    defp filter_values(_none, _field), do: []

    defp sorted?(%{"field" => field, "dir" => dir}, %{"field" => field, "dir" => dir}), do: true
    defp sorted?(_sort, _target), do: false

    # A query that has not paged yet is on its first page.
    defp page_number(page) when is_integer(page), do: page
    defp page_number(_none), do: 1

    # A page step turns to one of the two pages its DSL allows, each with its
    # own control in the anchor.
    defp page_control(anchor, :next), do: Map.fetch!(anchor, :next_selector)
    defp page_control(anchor, :previous), do: Map.fetch!(anchor, :previous_selector)

    defp describe({:error, reason}), do: reason
    defp describe(%{href: href, value: value}), do: "#{href} with #{inspect(value)}"

    # What the interaction changed, for its evidence: each value as JSON, with
    # token-shaped values redacted and the text bounded as a measurement's is.
    # `before` is `:none` when the interaction had nothing to read before it.
    defp effect(kind, path, before, after_value) do
      effect = %{"kind" => kind, "after" => effect_text(after_value)}
      effect = if path, do: Map.put(effect, "path", path), else: effect
      if before == :none, do: effect, else: Map.put(effect, "before", effect_text(before))
    end

    defp effect_text(value) when is_binary(value), do: bound_text(value)
    defp effect_text(value), do: value |> Jason.encode!() |> bound_text()

    defp bound_text(text) do
      {text, _redacted} = AshJourneys.Manifest.Measurement.redact(text)
      max = AshJourneys.Manifest.Measurement.max_bytes()
      if byte_size(text) > max, do: binary_part(text, 0, max), else: text
    end

    # --- Lookups -----------------------------------------------------------------------

    defp row_action!(acc, id) do
      manifest = manifest!(acc)

      case Enum.find(manifest.row_actions, &(&1.id == id)) do
        nil -> raise ArgumentError, "surface #{acc.surface} has no row action #{inspect(id)}"
        action -> Map.put(action, :attributes, manifest.attributes)
      end
    end

    defp form!(acc, id), do: find!(acc, manifest!(acc).forms, id, "form")
    defp table!(acc, id), do: find!(acc, manifest!(acc).tables, id, "table")

    defp find!(acc, items, id, kind) do
      Enum.find(items, &(&1.id == id)) ||
        raise ArgumentError, "surface #{acc.surface} has no #{kind} #{inspect(id)}"
    end

    defp manifest!(%{run: run, surface: surface, app: app}) do
      registry = app.app.surfaces

      case registry.surface(surface) do
        %{ui: ui} when ui != nil ->
          ui
          |> AshA2ui.Manifest.for_surface(run.host.manifest_opts(run.locale))
          |> AshBrowserTests.A2uiManifest.check!()

        _other ->
          raise ArgumentError, "surface #{inspect(surface)} is not an A2UI surface"
      end
    end

    defp binding!(run, binding) do
      case Map.fetch(run.bindings, binding) do
        {:ok, record} -> record
        :error -> raise ArgumentError, "the world bound no record #{inspect(binding)}"
      end
    end

    defp conn(acc), do: Map.fetch!(acc.run.conns, acc.step.as)
    defp put_conn(acc, conn), do: put_in(acc, [:run, :conns, acc.step.as], conn)

    # What the persona has opened since its last `open`: the binding whose row
    # it opened in each table, and each open form's current step.
    defp walked(acc), do: Map.get(acc.run.walked, acc.step.as, %{rows: %{}, forms: %{}})
    defp put_walked(acc, walked), do: put_in(acc, [:run, :walked, acc.step.as], walked)

    # --- Evidence ----------------------------------------------------------------------

    @step_evidence [:snapshot, :interactions, :expectations, :audit]

    @interactions [
                    Dsl.Open,
                    Dsl.Fill,
                    Dsl.NextStep,
                    Dsl.Back,
                    Dsl.Submit,
                    Dsl.OpenRow,
                    Dsl.Search,
                    Dsl.RowAction,
                    Dsl.Click,
                    Dsl.Select
                  ] ++ @anchored

    # The step's body, each entity as `{:node, entity, ref}`, `ref` naming its
    # node in the step's body in the IR (`%{index:, node:}`, or `nil`), and each
    # `expect` as its parts. The IR builds one node per entity, except an
    # `expect` with `shows`, a `task`, `text`, a `row` or a `request`, whose
    # `shows`, `task`, `text`, `row` and `request` nodes follow its own (which
    # it has only when it expects anything else), in that order.
    defp indexed_body(run, step) do
      name = Atom.to_string(step.name)
      ir_step = Enum.find(run.ir["steps"], &(&1["name"] == name)) || %{"body" => []}

      {body, _rest} =
        Enum.flat_map_reduce(step.body, Enum.with_index(ir_step["body"]), &evidence_entity/2)

      body
    end

    defp evidence_entity(%Dsl.Expect{} = expect, nodes) do
      {own, nodes} = take_node(nodes, "expect")
      {shows, nodes} = if expect.shows != [], do: take_node(nodes, "shows"), else: {nil, nodes}
      {task, nodes} = if expect.task, do: take_node(nodes, "task"), else: {nil, nodes}

      {texts, nodes} =
        Enum.map_reduce(expect.text, nodes, fn text, nodes ->
          {node, nodes} = take_node(nodes, "text")
          {{:node, {:expect_part, :text, text}, node}, nodes}
        end)

      {row, nodes} = if expect.row, do: take_node(nodes, "row"), else: {nil, nodes}

      {requests, nodes} =
        Enum.map_reduce(expect.request, nodes, fn request, nodes ->
          {node, nodes} = take_node(nodes, "request")
          {{:node, {:expect_part, :request, request}, node}, nodes}
        end)

      parts =
        [{:node, {:expect_part, :expect, expect}, own}] ++
          if(expect.shows != [], do: [{:node, {:expect_part, :shows, expect}, shows}], else: []) ++
          if(expect.task, do: [{:node, {:expect_part, :task, expect}, task}], else: []) ++
          texts ++
          if(expect.row, do: [{:node, {:expect_part, :row, expect.row}, row}], else: []) ++
          requests

      {parts, nodes}
    end

    defp evidence_entity(entity, [{node, index} | rest]),
      do: {[{:node, entity, %{index: index, node: node}}], rest}

    defp evidence_entity(entity, []), do: {[{:node, entity, nil}], []}

    defp take_node([{%{"type" => type} = node, index} | rest], type),
      do: {%{index: index, node: node}, rest}

    defp take_node(nodes, _type), do: {nil, nodes}

    # What the entity just attempted adds to the step's evidence.
    defp observe(acc, {:node, {:expect_part, kind, _expect}, %{index: index}}, outcome) do
      status = if outcome == :ok, do: "passed", else: "failed"
      seen = %{"node" => index, "type" => Atom.to_string(kind), "status" => status}
      %{acc | expectations: acc.expectations ++ [seen]}
    end

    defp observe(acc, {:node, %struct{} = entity, %{index: index, node: node}}, outcome)
         when struct in @interactions do
      interaction =
        node
        |> Map.take(["surface", "id", "form", "table", "anchor"])
        |> Map.merge(%{
          "node" => index,
          "type" => node["type"],
          "status" => if(outcome == :ok, do: "performed", else: "failed")
        })
        |> put_record(acted_record(acc, entity, outcome))
        |> put_effect(if(outcome == :ok, do: acc.effect))

      %{acc | interactions: acc.interactions ++ [interaction], effect: nil}
    end

    defp observe(acc, _entity, _outcome), do: acc

    defp acted_record(acc, %Dsl.RowAction{on: binding}, _outcome), do: acc.run.bindings[binding]
    defp acted_record(acc, %Dsl.OpenRow{on: binding}, _outcome), do: acc.run.bindings[binding]

    defp acted_record(acc, %struct{on: binding}, _outcome)
         when struct in [Dsl.PrimaryAction, Dsl.Reveal],
         do: acc.run.bindings[binding]

    defp acted_record(%{acted: [_ | _] = acted}, %Dsl.Submit{}, :ok),
      do: List.last(acted).record

    defp acted_record(_acc, _entity, _outcome), do: nil

    defp put_record(interaction, %{id: id}) when id != nil,
      do: Map.put(interaction, "record", to_string(id))

    defp put_record(interaction, _none), do: interaction

    defp put_effect(interaction, nil), do: interaction
    defp put_effect(interaction, effect), do: Map.put(interaction, "effect", effect)

    # The step's evidence once it is done: what it attempted and checked, what
    # the host answered for its audit rows, and what its surface shows now.
    defp step_evidence(acc, body) do
      seen = MapSet.new(acc.expectations, & &1["node"])

      not_run =
        for {:node, {:expect_part, kind, _expect}, %{index: index}} <- body,
            not MapSet.member?(seen, index),
            do: %{"node" => index, "type" => Atom.to_string(kind), "status" => "not_run"}

      %{
        interactions: acc.interactions,
        expectations: Enum.sort_by(acc.expectations ++ not_run, & &1["node"]),
        audit:
          Enum.map(acc.audits, fn {acted, answer} -> Evidence.audit_entry(acted, answer) end),
        snapshot: Evidence.snapshot(conn(acc), a2ui_surface_id(acc.run, acc.app, acc.on))
      }
    end

    # The A2UI surface id of `surface`, `nil` for a surface with no A2UI UI.
    defp a2ui_surface_id(run, app, surface) do
      case Apps.a2ui?(app) && app.app.surfaces.surface(surface) do
        %{ui: ui} when ui != nil ->
          AshA2ui.Manifest.for_surface(ui, run.host.manifest_opts(run.locale)).surface_id

        _other ->
          nil
      end
    rescue
      error -> {:error, "surface #{inspect(surface)}: " <> Exception.message(error)}
    end

    # --- The manifest ------------------------------------------------------------------

    @doc false
    @spec skipped(struct()) :: [map()]
    def skipped(journey), do: Enum.map(journey.steps, &skipped_step/1)

    defp skipped_step(step) do
      %{
        name: Atom.to_string(step.name),
        actor: Atom.to_string(step.as),
        label: nil,
        status: :skipped,
        cursor: nil,
        correlation_id: nil,
        span_ids: [],
        figures: [],
        bound: %{},
        tasks: [],
        shown: [],
        error: nil
      }
    end

    # Each step's window closes where the next step's opened, and the last one
    # where it ended. Positions are counted over every span of the test, once
    # the run is over, so late spans are in the stream.
    defp close_windows(results, %{mode: :operated}), do: results

    defp close_windows(results, %{key: key}) do
      spans = Trace.spans(key)
      cursors = for %{cursor: %Cursor{} = cursor} <- results, do: cursor
      nexts = Enum.map(Enum.drop(cursors, 1), & &1.since) ++ [nil]
      closing = Map.new(Enum.zip(cursors, nexts), fn {c, next} -> {c.label, next} end)

      Enum.map(results, fn
        %{cursor: %Cursor{} = cursor} = result ->
          cursor = if next = closing[cursor.label], do: Cursor.close(cursor, next), else: cursor
          %{result | cursor: Cursor.window(cursor, spans)}

        result ->
          result
      end)
    end

    # The run manifest of `run`, from its step `results`, in the candidate
    # directory `claim` (`AshBrowserTests.Journeys.Candidates`).
    @doc false
    @spec manifest(map(), Candidates.t(), [map()]) :: Manifest.t()
    def manifest(run, claim, results) do
      prior_steps = prior_steps(claim.prior)

      steps =
        Enum.map(results, fn result ->
          ran = if result.status == :skipped, do: 0, else: 1

          fields = [
            name: result.name,
            actor: result.actor,
            label: result.label,
            status: result.status,
            attempts: max(Map.get(prior_steps, result.name, 0) + ran, 1),
            cursor: result.cursor,
            correlation_id: result.correlation_id,
            span_ids: result.span_ids,
            figures: result.figures,
            bound: result.bound,
            tasks: result.tasks,
            shown: result.shown,
            tour_checked: if(tours?(run), do: Map.get(result, :tour_checked) == true),
            awaits: Map.get(result, :awaits, []),
            requests: Map.get(result, :requests, []),
            retries: Map.get(result, :retries, []),
            failure: Map.get(result, :failure),
            error: result.error
          ]

          # Only a run that captures evidence names its keys, so a manifest
          # without them is what it was, and an older `ash_journeys` reads it.
          fields =
            if evidence?(run),
              do: fields ++ Enum.map(@step_evidence, &{&1, Map.get(result, &1)}),
              else: fields

          struct!(Manifest.Step, fields)
        end)

      fields = [
        run_id: claim.run_id,
        commit: commit(),
        journey: run.ir["id"],
        version: run.ir["version"],
        declaration_hash: Ir.hash(run.ir),
        locale: run.locale,
        environment: run.mode,
        browser: browser(run.context),
        framing: Map.new(framing(run.locale)),
        retries: claim.earlier_attempts + retries(claim.prior),
        texts: run.texts || %{},
        status: run_status(steps),
        steps: steps,
        started_at: run.started_at,
        finished_at: run.finished_at
      ]

      fields =
        if evidence?(run),
          do: fields ++ [capture: Evidence.capture(), tree: run.tree, stack: run.stack],
          else: fields

      fields =
        case har!(run, claim, results) do
          nil -> fields
          har -> fields ++ [har: har]
        end

      struct!(Manifest, fields)
    end

    @har "requests.har"

    # A run asked for a HAR (`har: true`) writes its captured requests beside the
    # manifest, redacted (`AshBrowserTests.Journeys.Requests.har/2`), when it
    # captured any.
    defp har!(run, claim, results) do
      steps =
        for result <- results,
            requests = Map.get(result, :captured_requests, []),
            requests != [],
            do: {result.label, requests}

      if har?(run) and steps != [] do
        json = steps |> Requests.har(browser(run.context)) |> Jason.encode!(pretty: true)
        File.write!(Path.join(claim.dir, @har), json)
        %{file: @har, sha256: :crypto.hash(:sha256, json) |> Base.encode16(case: :lower)}
      end
    end

    defp har?(%{mode: mode, pseudo?: pseudo?, context: context}),
      do: mode == :test and not pseudo? and context[:har] == true

    defp run_status(steps) do
      statuses = Enum.map(steps, & &1.status)

      cond do
        :errored in statuses -> :errored
        :failed in statuses -> :failed
        Enum.all?(statuses, &(&1 == :passed)) -> :passed
        true -> :errored
      end
    end

    defp retries(nil), do: 0
    defp retries(:unreadable), do: 1
    defp retries(%Manifest{retries: retries}), do: retries + 1

    defp prior_steps(%Manifest{steps: steps}) do
      for step <- steps, step.status != :skipped, into: %{}, do: {step.name, step.attempts}
    end

    defp prior_steps(_none), do: %{}

    defp warn_if_flaky(%Manifest{retries: retries, status: :passed} = manifest, dir)
         when retries > 0 do
      IO.puts(
        :stderr,
        "journey #{manifest.journey} (#{manifest.locale}) passed after #{retries} " <>
          "retr#{if retries == 1, do: "y", else: "ies"}: flaky, so not approvable (#{dir})"
      )
    end

    defp warn_if_flaky(%Manifest{status: :passed} = manifest, dir) do
      case for step <- manifest.steps, step.retries != [], do: step.name do
        [] ->
          :ok

        names ->
          IO.puts(
            :stderr,
            "journey #{manifest.journey} (#{manifest.locale}) passed after retrying inside " <>
              "step(s) #{Enum.join(names, ", ")}: flaky, so not approvable (#{dir})"
          )
      end
    end

    defp warn_if_flaky(_manifest, _dir), do: :ok

    defp commit do
      System.get_env("GITHUB_SHA") || git_head()
    end

    defp git_head do
      case System.cmd("git", ["rev-parse", "HEAD"], stderr_to_stdout: true) do
        {sha, 0} -> String.trim(sha)
        _not_a_checkout -> "unknown"
      end
    rescue
      _no_git -> "unknown"
    end

    defp browser(context) do
      playwright = Application.get_env(:phoenix_test, :playwright, [])

      pool =
        Enum.find(playwright[:browser_pools] || [], &(&1[:id] == playwright[:browser_pool])) || []

      Map.put(browser_build(context.browser_id), :executable, pool[:executable_path] || "bundled")
    end

    # The name and version of the browser `browser_id` is, as the lock pins one.
    @doc false
    @spec browser_build(String.t()) :: %{name: String.t(), version: String.t()}
    def browser_build(browser_id) do
      initializer =
        PlaywrightEx.Connection.initializer!(PlaywrightEx.Supervisor.Connection, browser_id)

      %{
        name: to_string(initializer[:name] || "chromium"),
        version: to_string(initializer[:version])
      }
    end

    defp prefixed(run, label, error, dir) do
      where = if label, do: "step #{label}", else: "before the first step"
      prefix = "journey #{run.journey.name} (#{run.locale}), #{where}: "
      suffix = "\n(run manifest and figures in #{Path.relative_to_cwd(dir)})"

      message =
        case error do
          %ExUnit.AssertionError{message: message} -> message
          other -> "#{inspect(other.__struct__)}: " <> Exception.message(other)
        end

      %ExUnit.AssertionError{message: prefix <> message <> suffix}
    end
  end
end

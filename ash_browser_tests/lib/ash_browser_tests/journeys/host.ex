defmodule AshBrowserTests.Journeys.Host do
  @moduledoc """
  What a host provides to run its journeys in a browser
  (`AshBrowserTests.Journeys`).

  A journey module already names the host's surface registry, personas and
  world (`AshJourneys.Journeys`); this is the part only a browser needs. Every
  `context` below is the test's ExUnit context, plus `:locale` (the journey's
  locale, a string), `:persona` (the persona's name) and `:bindings` (the
  world's bound records by binding name).

  `operated_begin/3`, `operated_sign_in/4` and `operated_finish/4` are for
  operated mode only (`AshBrowserTests.Journeys.Operated`); a host that runs its
  journeys only in its own test suite leaves them out.
  """

  @doc """
  The path that opens surface `surface` of the default app, for `open` and
  `expect lands_on:`. `bindings` are the world's records by binding name, and
  the records the `open` names by its parameters' names.
  """
  @callback path(surface :: atom(), bindings :: %{atom() => term()}) :: String.t()

  @doc """
  An app of a journey module with more than one app (`AshJourneys.Journeys`'s
  `apps:`), as a run needs it: where it is served, its API origins, how its
  spans are read. Required for every app a journey walks other than the
  default one; the keys are `AshBrowserTests.Journeys.Apps`'s.
  """
  @callback app(app :: atom()) :: map()

  @doc """
  The URL that opens surface `surface` of app `app`, for `open` on an app other
  than the default one (whose surfaces `path/2` opens). `bindings` are the
  world's records by binding name, and the records the `open` names by its
  parameters' names.
  """
  @callback url(app :: atom(), surface :: atom(), bindings :: %{atom() => term()}) :: String.t()

  @doc """
  Signs the browser session `conn` in as `actor`, the one
  `c:AshJourneys.Persona.actor/3` returned for the persona, and returns it. The
  persona's browser context already has the journey's locale
  (`AshBrowserTests.Journeys.framing/1`). This signs in to the default app; a
  persona that walks another app is signed in to it by its persona module
  (`c:AshJourneys.Persona.sign_in/3`), in the same browser context.
  """
  @callback sign_in(conn :: struct(), actor :: term(), context :: map()) :: struct()

  @doc """
  The options a surface renders with in `locale` (`:catalog`, `:locale`,
  `:gettext_backend`, …), for `AshA2ui.Manifest.for_surface/2` and the
  start-of-run check (`AshJourneys.Preflight.check/3`), so row actions are
  found by the labels the reader sees.
  """
  @callback manifest_opts(locale :: String.t()) :: keyword()

  @doc """
  The CSS selector of a masked region a journey's figure names
  (`mask: [{:as_of, width: "6rem"}]`). A plain CSS selector, not a Playwright
  one: it also styles the region to its fixed width for the capture.
  """
  @callback mask(region :: atom()) :: String.t()

  @doc """
  Asserts, for `expect audit: true`, the audit row one of the step's row actions
  or form submits wrote: by `acted.action` of `acted.resource`, about
  `acted.record` (the bound record the row action was performed on, or the
  record the form wrote), under the step's correlation id `correlation_id`, and
  written no earlier than `acted.since`, when the step began. Called once per
  row action and form submit of the step. Raises `ExUnit.AssertionError` when
  there is no such row.

  A correlation id can outlive a step (a LiveView may keep one for its whole
  life), so a row is the proof only when its action, its record and its time
  are the step's.

  It may answer `{:ok, [row_id]}`, the ids of the audit rows it found: a run
  that captures evidence (`use AshBrowserTests.Journeys, evidence: true`)
  records them as the step's `audit`. Any other answer is recorded there as
  unmeasured (`not_recorded`); outside such a run the answer is ignored.
  """
  @callback assert_audit(
              correlation_id :: String.t(),
              acted :: %{
                resource: module(),
                action: atom(),
                record: struct(),
                since: DateTime.t()
              },
              context :: map()
            ) :: any()

  @doc """
  The record a create form's submit wrote, for `submit … as:` and for `expect
  audit: true` on that submit: by `acted.action` of `acted.resource`, written no
  earlier than `acted.since`, when the step began. A page shows no record's id,
  so only the host can find it (by its audit row, say). Raises
  `ExUnit.AssertionError` when there is not exactly one such record.

  An edit form's record needs no lookup: it is the row the step opened.
  """
  @callback created(
              acted :: %{resource: module(), action: atom(), since: DateTime.t()},
              context :: map()
            ) :: struct()

  @doc """
  The strings a figured region shows that are data, not interface copy: what the
  world's records say (`bindings`, by binding name) and the product's own name.
  The pseudo-locale run (`AshBrowserTests.Journeys`) does not count them as
  untranslated. Without it, every visible word of ASCII letters is.
  """
  @callback visible_data(bindings :: %{atom() => term()}) :: [String.t()]

  @doc """
  Where the process instance whose subject is `asked.subject` stands with user
  task `asked.task` of the process the host knows as `asked.process`, for
  `expect task:`: `{:ok, %{state: :waiting, instance: id}}` while the task waits
  for someone, `{:ok, %{state: :completed, instance: id}}` once it is done, and
  `{:error, reason}` while there is no such instance or it has not reached the
  task. `id` is the instance's id, which the run records.

  A journey that expects no task never calls it. The runner asks again until the
  answer is the expected state or a short timeout passes
  (`AshBrowserTests.Journeys.task!/6`), so a host whose engine moves the instance
  after the step's action returned is answered once it has. It only reads: a
  host never starts an instance or opens a task here.
  """
  @callback task(
              asked :: %{process: String.t(), task: String.t(), subject: struct()},
              context :: map()
            ) ::
              {:ok, %{state: :waiting | :completed, instance: term()}}
              | {:error, String.t()}

  @doc """
  Runs, once and in the test's process, the work the host's job scheduler would
  run on its own between a step's action and what it leads to: a cron-driven
  trigger sweep that starts a process from an event the step's action recorded,
  say. Before each `task/2` ask, the runner calls it
  (`AshBrowserTests.Journeys.task!/6`), so a host whose engine only moves when a
  scheduled job runs needs no job runner in the browser tier.

  It runs what production schedules, as production runs it, and nothing else: it
  never starts an instance or opens a task by itself. It may run several times
  for one expectation, so the work must be safe to repeat. Returns `:ok`; any
  other answer fails the step. Without it the runner only asks.
  """
  @callback run_scheduled(context :: map()) :: :ok

  @doc """
  The stack the run's deployment belongs to (a region or a cluster, as the host
  names its stacks), for a run that captures evidence: its manifest records it
  as `stack`. Without it, or when it answers `nil`, the manifest has no `stack`.
  """
  @callback stack(context :: map()) :: String.t() | nil

  # --- Operated mode ------------------------------------------------------------
  #
  # A host that implements the three callbacks below can have its journeys walked
  # against a deployment it runs (`AshBrowserTests.Journeys.Operated`). One that
  # does not cannot, and the operated runner says so before it starts. In these,
  # `context` holds `:base_url` (the deployment's), `:locale` and `:bindings`, and
  # `credentials` is the JSON object of the file `JOURNEYS_CREDENTIALS_FILE` names,
  # which the runner never writes anywhere.

  @doc """
  Begins an operated run on the deployment at `context.base_url`, before the
  first step: the deployment records the run as begun, on its own clock, and
  prepares the records the journey's world binds. `begun` names the journey
  (`:journey`, its id; `:version`; `:declaration_hash`), its `:locale` and its
  `:personas`, as `[%{name: atom, role: atom}]`.

  Returns the deployment's token for the run, which `c:operated_finish/4` hands
  back, and the records it bound, by binding name, each a map with its `:id` as
  the deployment's pages render it in `data-a2ui-row-id`. `{:error, reason}` when
  the deployment refuses: the run is then `:errored` and walks nothing. `reason`
  never holds a credential.
  """
  @callback operated_begin(
              begun :: %{
                journey: String.t(),
                version: pos_integer(),
                declaration_hash: String.t(),
                locale: String.t(),
                personas: [%{name: atom(), role: atom()}]
              },
              credentials :: map(),
              context :: map()
            ) ::
              {:ok, %{token: String.t(), bindings: %{atom() => %{required(:id) => term()}}}}
              | {:error, String.t()}

  @doc """
  Signs `persona` (`%{name: atom, role: atom}`) in on the browser session `conn`,
  through a door the deployment's own users use (its sign-in page, say), with
  what `credentials` holds for it, and returns `conn`. The session has the
  journey's locale and the deployment's base URL. A session cookie made outside
  the deployment is not a real door. Raises when the deployment does not let the
  persona in.
  """
  @callback operated_sign_in(
              conn :: struct(),
              persona :: %{name: atom(), role: atom()},
              credentials :: map(),
              context :: map()
            ) :: struct()

  @doc """
  Finishes the run the deployment began as `token`, handing it `manifest`, the
  run as the browser saw it (`AshJourneys.Manifest`, `environment: :operated`).
  Called once for every run that began, whether it passed, failed or errored.
  The deployment decides what the run proved; nothing in the manifest is taken on
  trust by this package either. `{:ok, note}` is what the deployment says it
  recorded, for the operator; `{:error, reason}` when it refuses the run, which
  is then `:errored`. `reason` never holds a credential.
  """
  @callback operated_finish(
              token :: String.t(),
              manifest :: struct(),
              credentials :: map(),
              context :: map()
            ) :: {:ok, String.t()} | {:error, String.t()}

  @optional_callbacks app: 1,
                      url: 3,
                      mask: 1,
                      assert_audit: 3,
                      created: 2,
                      visible_data: 1,
                      task: 2,
                      run_scheduled: 1,
                      stack: 1,
                      operated_begin: 3,
                      operated_sign_in: 4,
                      operated_finish: 4
end

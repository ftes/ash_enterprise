# ash_browser_tests

Real-browser tests for Phoenix and Ash applications, with assertions on the
OpenTelemetry trace each test produced. Test-only: never a runtime dependency, and
never compiled into a release.

A sparse package of this repository, like `telemetry/` and `battery/`. It has no
dependency on the ash_enterprise application.

What it gives a host, as `AshBrowserTests.*`:

| Module | Purpose |
|---|---|
| `Case` | Case template over `Playwright.Test` and Fluffy: the `:e2e` tag, a per-test key, session-cookie sign-in, failure capture |
| `Browser` | `sign_in/3`, `assert_deep/3` and friends across shadow roots, console and 5xx assertions |
| `SandboxHook` | Telemetry handlers that give a LiveView its database access and test key, with no router change |
| `Trace` | Chain, link, correlation and exception assertions, always selected by test key |
| `Backend` | One `spans_for/3` over the in-VM sink, SigNoz and GlitchTip |
| `Fake`, `Fake.LLM`, `Fake.DSN` | Bandit-served stand-ins for outbound HTTP, which record requests and propagated headers |
| `Surfaces`, `Ledger`, `A2uiManifest` | A generated test per declared surface and action; anything neither exercised nor waived fails |
| `Tables`, `Rows`, `RowActions` | A generated test per A2UI table and preset, with its own ledger; and the row-level helpers (locate by `data-a2ui-row-id`, switch presets, fill prompt widgets) |
| `Journeys`, `Settle`, `Figure`, `Trace.Cursor` | Runs the journeys a host declares with `ash_journeys`: a test per journey and locale, a span window per step, figures of settled pages, and the run manifest approval reads |
| `Reporter`, `Report` | An ExUnit formatter recording each outcome, and the renderer behind `mix ash_browser_tests.report` |

## Adopting it

### 1. Dependency

```elixir
# mix.exs
{:ash_browser_tests,
 github: "lukegalea/ash_enterprise", sparse: "ash_browser_tests", ref: "<sha>", only: :test},
# ...plus, if you do not already take it, the telemetry package the trace helpers read:
{:ash_enterprise_telemetry,
 github: "lukegalea/ash_enterprise", sparse: "telemetry", ref: "<sha>"},
```

Trace assertions need `ash_enterprise_telemetry` for spans. The rest of the package
works without it.

### 2. Chromium

Install Playwright's driver and Chromium with `mix playwright.install chromium` (in CI,
`mix playwright.install chromium --with-deps`). In devenv, Chromium comes from the
environment instead (`pkgs.chromium`, an `executable_path` below).

### 3. `config/test.exs`

```elixir
# The endpoint runs only for the browser tier, gated so the rest of the suite stays server: false.
config :my_app, MyAppWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("E2E_PORT", "4002"))],
  server: System.get_env("E2E") == "1"

config :my_app, :sql_sandbox, true

config :fluffy, endpoint: MyAppWeb.Endpoint, ecto_repos: [MyApp.Repo]

# `AshBrowserTests.SandboxHook` reads the sandbox metadata from the user agent.
config :fluffy, Fluffy.Sandbox, header: "user-agent"

chromium = System.get_env("E2E_CHROMIUM") || System.find_executable("chromium")

config :playwright, :test,
  browser_name: :chromium,
  launch_options: [timeout: 90_000] ++ if(chromium, do: [executable_path: chromium], else: []),
  action_timeout: 30_000,
  navigation_timeout: 30_000,
  expect: [timeout: 30_000],
  # Under test-results/: traces and screenshots of failed tests.
  trace: :retain_on_failure,
  screenshot: :only_on_failure

# The in-VM trace ring must hold a whole run.
config :ash_enterprise_telemetry, :trace_sink, ring_size: 5_000, max_spans: 200_000
config :ash_enterprise_telemetry, :trace_sink?, true
```

Trace assertions also need the telemetry package set up in the `test` environment:

```elixir
config :opentelemetry,
  processors: [
    {AshEnterprise.Telemetry.SpanProcessor, %{}},
    {AshEnterprise.Telemetry.TraceSink.Processor, %{}}
  ]

config :ash, :tracer, [AshEnterprise.Telemetry.AshTracer]
config :ash_enterprise_telemetry, :browser_ingest, enabled: true, rate_limit: 100_000
```

Order matters if the host adds an OTLP exporter: a processor that does not return `true`
from `on_end` starves the ones after it, so a batch exporter goes before the sink.

`config/runtime.exs` often reads `PORT` in every environment and silently overrides
the port above, so either skip it for `:test` or run through
`mix ash_browser_tests.test`, which sets both `E2E_PORT` and `PORT`.

### 4. `test/test_helper.exs`

```elixir
ExUnit.configure(exclude: [:e2e])   # keep browser tests out of plain `mix test`
ExUnit.start(formatters: [ExUnit.CLIFormatter, AshBrowserTests.Reporter])

if System.get_env("E2E") == "1" do
  AshEnterprise.Telemetry.setup(otp_app: :my_app, browser_context: true, db_statement: :enabled)
  AshBrowserTests.start!(endpoint: MyAppWeb.Endpoint)
end
```

`AshBrowserTests.Reporter` records each test's outcome so
`mix ash_browser_tests.report` can join it to the screenshot and trace. Without
it the report still builds, but every row reads "no result" — the media
filenames carry no outcome of their own. It is harmless in a suite with no
browser tests.

Skip the `setup/1` call if the application already makes it at start. It needs
`browser_context: true` in the test environment, or the server never adopts the browser's
span as a parent and every chain from `browser_event/1` or `browser_connect/1` fails.

`AshBrowserTests.start!/1` points Fluffy at the endpoint and attaches the sandbox hook.

### 5. The endpoint

```elixir
socket "/live", Phoenix.LiveView.Socket,
  websocket: [connect_info: [:user_agent, session: @session_options]],
  longpoll: [connect_info: [:user_agent, session: @session_options]]

if Application.compile_env(:my_app, :sql_sandbox, false) do
  plug Phoenix.Ecto.SQL.Sandbox
end
```

There is no `on_mount` and no router change: `AshBrowserTests.SandboxHook` covers every
`live_session` through telemetry. Add `:user_agent` to any other socket a browser test
reaches too.

Browser spans need two more things, and a suite with neither can still assert server
chains:

```elixir
# Endpoint, before Plug.Parsers: where the browser posts its spans.
plug AshEnterprise.Telemetry.OtlpIngest
```

- The telemetry package's browser tracer loaded by the page, and
  `<meta name="otel-browser" content="on">` in the root layout. See "Browser" in
  `telemetry/README.md`.
- `window.__otelFlush` and `window.__otelEndConnect` defined by the page.
  `flush_browser_spans/1` calls them when present, and without them spans arrive only on
  the tracer's own schedule.

## Writing a test

```elixir
defmodule MyAppWeb.E2E.OrdersTest do
  use AshBrowserTests.Case, async: true

  test "creating an order reaches the database", %{conn: conn, test_key: key} do
    conn
    |> sign_in(%{"user_token" => token}, MyAppWeb.Endpoint.session_options())
    |> visit("/orders")
    |> Fluffy.click(Fluffy.Locator.Roles.button("Create order", exact: true))

    assert_chain(key, [browser_event(), handle_event(), ash_action(action: :create), query()])
    assert_one_correlation(key, handle_event())
  end
end
```

The key is the sandbox owner the browser carries in its user agent. Server processes
learn it from that header; `Trace` selects by it and nothing else.

Assertions wait: spans arrive after the browser flushes. Every assertion also takes a
list of `Span`s and checks it once, which is how to test the negative cases.

`allow_browser_failures: true` as a test tag turns off the at-exit check for a test that
provokes a failure on purpose; `take_browser_failures/2` consumes the expected ones
instead.

## The generator

```elixir
defmodule MyAppWeb.E2E.Surfaces do
  @behaviour AshBrowserTests.Surfaces.Host
  alias AshBrowserTests.{Action, Surface}

  @impl true
  def surfaces do
    [
      %Surface{id: "orders", path: "/orders", actor: :admin},
      %Surface{id: "reports", path: "/reports", actor: :manager,
       actions: [%Action{id: "export", run: &MyAppWeb.E2E.Actions.export/2}]},
      %Surface{id: "webhooks", path: nil}
    ]
  end

  @impl true
  def waivers, do: [{:surface, "webhooks", "no page; covered by a hand-written journey"}]

  @impl true
  def sign_in(conn, actor, _context), do: MyAppWeb.E2E.Login.as(conn, actor)
end

defmodule MyAppWeb.E2E.SurfacesTest do
  use AshBrowserTests.Surfaces, host: MyAppWeb.E2E.Surfaces, async: true
end
```

Each surface gets a test: sign in, visit, the LiveView connects, the surface mounts, no
console errors or 5xx, span chain intact. Each action with a `run` gets one too. A
`ledger:` test fails if anything is neither exercised nor waived, if a waiver has no
reason, or if a waiver names something no longer declared.

> #### The default chain assumes browser tracing {: .warning}
>
> A generated surface asserts `[browser_connect(), live_mount()]` and a generated
> action `[browser_event(), handle_event()]` — both rooted at a span the *browser*
> emits. A host without browser tracing (no `otel-browser` meta tag, no tracer in
> `app.js`, no span ingest route) has no such span, so every generated test fails
> on an absent span rather than on anything being wrong.
>
> Such a host supplies its own `chain:` per surface — `[live_mount(), query()]`
> asserts the server half, which is most of the value — and adopts browser tracing
> later. `ash_enterprise`'s own host is the worked example.
>
> `assert_chain/3` takes **two matchers at minimum**: it asserts links, and one span
> is not a chain. A single-element chain raises a `FunctionClauseError` rather than
> a readable error.

The ledger governs **what the host declares**, not the application's whole registry.
It cannot fail for a surface `surfaces/0` never returns, so a host adopting a subset
should make the subset explicit and check that each name still resolves — a renamed
or deleted surface otherwise shrinks coverage silently, with every test still green.

### A2UI row actions

`AshBrowserTests.A2uiManifest` is the interface the generator consumes: a `manifest/1`
returning, per surface, `row_actions` (a stable `id`, the button's accessible `label`,
the Ash action and resource, `visible_when`, `prompt_fields`, and a confirm label if
there is one) and `tables` with their presets.

`ash_a2ui` now builds that — `AshA2ui.Manifest.for_surface/2` — so a host's module is
usually one line per surface over its own registry. A generated row-action test asserts
the chain browser event → `handle_event` → the Ash action; a host without browser
tracing roots it at `handle_event` with the optional `row_action_chain/1`. After the
chain, the optional `assert_audit/2` gets the `handle_event` span's correlation id. A
row action whose manifest says `confirm: :destructive` is confirmed through the control
inside the open dialog, which carries the row button's own label. `A2uiManifest.Stub` answers `nil`
for every surface, for a host with no A2UI; `Static` serves a hand-written map.

### The derived table suite

```elixir
defmodule MyAppWeb.E2E.TablesTest do
  use AshBrowserTests.Tables, host: MyAppWeb.E2E.Surfaces, async: true
end
```

A test per A2UI table and per preset: the rows the page shows must equal the rows the
table's read returns for the same actor, compared by `data-a2ui-row-id` and never by
text. Tables that read nothing until a `require_context` is chosen open through the
surface's own deep link (`?ctx[<name>]=<id>`). It has its own ledger
(`table_waivers/0`), on the same terms as the surface ledger.

`AshBrowserTests.Tables.Host` adds the callbacks: `manifests/0`, `row_opts/2`,
`table_waivers/0`, `context_record/3` and the optional `seed_table/3`. `Rows` and
`RowActions` are the row-level helpers underneath — locating a row by
`data-a2ui-row-id`, switching presets through the picker, filling choice-picker,
checkbox and date prompt widgets — and a host can use them directly when it wants to
declare a row action's `run` itself rather than take the generated one.

Generated row actions go through `RowActions.perform/3` too: the host's `row_for/3`
returns the record's `:id` (as its row's `data-a2ui-row-id` renders it), a `:text` for
failure messages and the prompt `:inputs`, and the action asserts `RowActions.chain/1`.

## Journeys

A host that declares journeys with `ash_journeys` runs them here, one test per
journey and locale:

```elixir
defmodule MyAppWeb.E2E.JourneysTest do
  use AshBrowserTests.Journeys,
    host: MyAppWeb.E2E.JourneyHost,
    journeys: [MyApp.Journeys.Offboarding],
    async: true
end
```

`ash_journeys` is an optional dependency of this package: the host declares it,
test-only, beside its journeys. `AshBrowserTests.Journeys.Host` is the browser half
of the host's side: the path that opens each surface, sign-in, the manifest options a
surface renders with in a locale, the selector of each masked region, the data its
figures show, the audit assertion, and the record a create form wrote. The surface registry, personas and world come from the journey module.

Each test checks the journey against its surfaces, seeds its world, and signs every
persona in on a browser context of its own (one sandbox, one test key, a failure
capture per context). Then, step by step, as the step's persona:

- a span cursor is taken before the step acts (`Trace.cursor/2`), and the step's trace
  expectations are asserted against it, so a span lost in one step fails that step and
  never the next;
- row actions go through `RowActions.perform/4` on the bound record's
  `data-a2ui-row-id`; a confirmation stays open while the step captures it;
- the form kinds go through `AshBrowserTests.Forms`, by the anchors the surface's
  manifest names (its `forms`, `tables` and `locators`), through shadow roots, on a
  settled page: `fill` opens the form if it is not open (an edit form in the row
  `open_row` opened) and fills each field by its widget; `next_step` and `back` move a
  stepped form by the current step's Next and Back controls; `submit` presses the
  form's submit control and fails, with the field and its error, when the server
  refuses a value; `open_row` opens the bound record's row by the table's primary
  action, or by clicking it; `search` types into the table's search box and presses
  Enter; `expect shows:` waits for each section or field. An anchor that never renders
  fails the step that needed it, naming it;
- `submit … as:` binds the record a create form wrote, which the host finds
  (`created/2`, by its audit row, say): a page shows no record's id;
- every figure, every expectation and every `back` in the browser's history first waits
  for the page to settle (`Settle.wait!/2`); a page that does not settle fails the step
  with the state it saw, and is never captured. The time a page has to settle starts
  once its LiveView has joined; the join, LiveView's own retries included, has a
  time of its own (`:join_timeout`), and its failure says whether the root showed
  `phx-error`. `back` waits because the pages of a test
  share one sandboxed connection, and a read cut off while it holds it ends it for them all;
- a figure is captured under one fixed framing (`Journeys.framing/1`), masked, with its
  file and raster hashes and the highlighted row's box;
- `expect audit: true` asks the host's `assert_audit/3` for the row each of the step's
  row actions and form submits wrote: that action, about that record, under the step's
  correlation id, since the step began;
- when the step is done, a console error, page error or 5xx that any persona's context
  reported during it fails the step (unless the test is tagged
  `allow_browser_failures: true`).

A failing step stops the journey; the steps after it are recorded as skipped. Errors
name the journey, locale, step and persona. Whether it passed or not, the test writes
the run manifest and figures to `tmp/journeys/runs/<run>/<journey>/<locale>/`, for
`mix ash_journeys.approve`, with the journey's texts as the run resolved them. The run
is `JOURNEYS_RUN_ID` when set (one id per CI run, without its attempt), else
`local-<commit>`. `JOURNEYS_RUN_ATTEMPT` is the CI attempt (`github.run_attempt`): a
re-run job starts in an empty directory, so the attempt is what records that an earlier
one ran. A test claims its directory first, so two tests of one journey never write the
same file. A second attempt, or a second `mix test` at the same commit, counts as a
retry and is never approvable. The driver's own end-of-test screenshot is off for these
tests.

`pseudo_locale: "xx_XA"` adds one more test per journey, in a locale the host answers with
every message accented. After each figure, the text visible in the figured region, outside
its masks, may have no word of ASCII letters left, except what the host's
`visible_data/1` names as data; a step that finds one fails with the text and the surface.
The run is written under `pseudo-<run>` and is never approvable: the journey declares no
such locale.

```yaml
env:
  JOURNEYS_RUN_ID: ci-${{ github.run_id }}
  JOURNEYS_RUN_ATTEMPT: ${{ github.run_attempt }}
```

The ledger has a second account for them: every surface and action is walked by a
journey whose approved run the lock still holds current in every locale
(`AshJourneys.Lock.check/4`), or carries an `{:undocumented, …}` waiver with a reason of
its own. Beside its row actions, a surface's actions here are the forms and table
primary actions of its manifest (`"form:<id>"` and `"primary:<table id>"`,
`AshBrowserTests.Journeys.manifest_actions/1`), which a journey walks by filling or
submitting the form and by opening a row. A journey that is unapproved, stale,
altered or drifted walks nothing, and the
failure names it. Two waivers of one thing fail, and so do waivers that share a reason,
so a waiver list cannot be mapped from a registry. It needs no browser.

```elixir
test "every surface and action is in an approved journey or waived" do
  AshBrowserTests.Journeys.assert_documented!(MyAppWeb.E2E.Surfaces, [MyApp.Journeys.Offboarding])
end
```

`AshBrowserTests.Ledger.documentation_coverage/2` counts what those journeys walk
against any set of surfaces, such as the host's whole registry, with
`AshBrowserTests.Journeys.proven/3` as its input. Waivers never count toward it.

The report groups a journey's tests under the journey.

### Selecting journeys with tags

Each generated test is tagged from its journey's declaration, so a subset runs with
`mix test --only` and no tag list is kept by hand:

| Tag | Value | Selects with |
|---|---|---|
| `journey` | the journey's name (an atom) | `--only journey:offboard_a_leaver` |
| `locale` | the test's locale (a string) | `--only locale:fr` |
| `"journey_purpose=<purpose>"` | `true`, one per purpose | `--only journey_purpose=acceptance` |
| `"<key>=<id>"` | `true`, one per id under each key in `tag_metadata:` | `--only proves=AC2` |
| `journey_ref` | `{module, name, locale}`, what the test runs | |

```elixir
use AshBrowserTests.Journeys,
  host: MyAppWeb.E2E.JourneyHost,
  journeys: [MyApp.Journeys.Offboarding],
  tag_metadata: [:proves, :walks]

# in a journey: metadata proves: ["AC2", "AC3"], walks: :offboarding
# tags the test "proves=AC2": true, "proves=AC3": true, "walks=offboarding": true
```

ExUnit's `--only key:value` compares a test's one value for `key`, so a key with several
values (purposes, a list of ids) cannot be one tag. It is one boolean tag per value, its
name the key and the value joined by `=`, and `--only` names that tag whole:
`--only proves=AC2`, never `--only proves:AC2` (which selects nothing). A single value is
tagged like a list of one. Several `--only` select the union, and `--exclude` takes the
same names.

Under a key `tag_metadata:` names, a value is an id (a non-empty string, an atom or an
integer, without a `:`) or a list of ids; a journey without the key gets no tag for it.
A map, keyword list, nested list, `nil` or float there fails the test module's
compilation, naming the journey and the value. Without `tag_metadata:` no metadata
becomes a tag. `journey` held `{module, name, locale}` before; that is `journey_ref` now.

### Tours

`use AshBrowserTests.Journeys, tours: true` checks, inside the run, every tour a
reader can be shown. A tour exists for a journey the project's lock proves in the run's
locale (`AshJourneys.Tour.for_surface/6`). On each step of the main persona that has a
step in its surface's tour, once the step's figures before its first action are taken,
the runner plays that tour step on the page with ash_a2ui's player and Driver.js, and
requires that it starts, that its anchor names one element and that Driver.js
highlights that element. It then closes the tour, puts the page's scroll and focus
back, and requires that the step's first action reaches the highlighted element (for a
row, the anchor read in the row the step acts on). A missing, ambiguous or different
anchor fails the step with its reason.

Each step's manifest entry then records `tour_checked`: `true` only when the check held,
`false` otherwise, including a step that has no tour step. Without `tours: true` (the
default) a run and its manifest are what they were: the key is not written. Operated
runs and the pseudo-locale never check tours.

It needs Driver.js in the assets directory (`npm i -E driver.js@1.4.0`), and an ash_a2ui with the tour player.

### Evidence

`use AshBrowserTests.Journeys, evidence: true` records what each step did, checked and
showed, for a reader that judges a journey from its runs (`AshJourneys.RunEvidence`).
The manifest gets `capture`, `tree` (the checkout's commit, tree id and whether it was
clean) and `stack` (`c:AshBrowserTests.Journeys.Host.stack/1`, when the host names one).
Each step that ran gets:

- `interactions`: each action it attempted, by its node's index in the step's body in
  the journey's IR, with its type, surface, target and record, `performed` or `failed`;
- `expectations`: each `expect`, `shows` and `task` node, `passed`, `failed` or
  `not_run`;
- `audit`: the audit rows `assert_audit/3` proved each action by, when it answers
  `{:ok, [row_id]}`, else unmeasured (`not_recorded`);
- `snapshot`: once the step is done, the page's path, the accessibility snapshot (the
  ARIA snapshot Playwright takes: roles, names and visible text in reading order, as the
  locale rendered them) of the step's surface region, and the A2UI data model of its
  surface. The region is the `<a2ui-surface>` element bound to the surface's
  `surface_id`, or the page's `main` (else `body`) for a surface with no A2UI UI.

Each figure gets `a11y`, the accessibility snapshot of its frame. A value that cannot be
taken (the page did not settle, the surface is not on the page or is bound twice, the
value is over 256 KiB) is recorded as unmeasured with its reason, and never fails the
step. Every value is redacted of token-shaped values before it is written
(`AshJourneys.Manifest.Measurement`). Without `evidence: true` (the default) the
manifest has none of these keys. Operated runs and the pseudo-locale never capture.

### More than one app

A journey module may walk more than one app (`AshJourneys.Journeys`'s `apps:`), such as
an A2UI app and a second app with no A2UI, addressed by a DOM anchor manifest
(`AshJourneys.Anchors.Dom`). The host describes each app other than the default one
with `app/1` and opens its surfaces with `url/3`; the default app keeps `path/2`:

```elixir
@impl true
def app(:main), do: nil

def app(:second),
  do: %{
    origin: "https://second.test:4443",
    api_origins: ["https://api.second.test:4443"],
    graphql_paths: ["/graphql"],
    ignore_https_errors: true,
    backend: [backend: MyApp.E2E.SecondSpans]
  }

@impl true
def url(:second, :item, %{item: item}), do: "https://second.test:4443/items/#{item.id}"
```

`AshBrowserTests.Journeys.Apps` documents the keys. Then, in a run:

- each persona has one browser context for every app it walks. It signs in to the
  default app through the host's `sign_in/3`, and to each other app through its persona
  module's `sign_in/3` (`AshJourneys.Persona`), which puts that app's session into the
  same context. An app with `ignore_https_errors: true` makes every persona's context
  ignore certificate errors;
- `open` on another app visits `url/3`, with the world's bindings and the records the
  `open` names (`open :item, item: :item`). `click`, `fill … with:`, `select`,
  `expect text:` and `expect row:` find their anchors through the app's provider: a
  test id, or an ARIA role and its accessible name in the run's locale. A row is the
  row anchor's element whose `key_attribute` holds the bound record's id. A scoped
  anchor (format 2 of the manifest, named `scope/id` in a journey) is looked for only
  inside each test id of its scope, outermost first: a chained Playwright selector;
- after each `open` on a DOM app, every anchor the step acts on up to its first
  `click` must render on the page exactly once, or the step fails before anything
  acts, naming each anchor that did not render, each whose scope is not on the page,
  and each whose locator finds more than one element. A runner never acts on, or
  reads, the first of several elements: actions are strict, and an `expect text:`
  whose anchor finds several fails the same way;
- every request a persona's context makes to an app's `api_origins` is captured
  (`AshBrowserTests.Journeys.Requests`): from the network (a context route, which also
  sends the request a `traceparent` and a `baggage` of
  `journey.step=<step>,journey.run=<run>`), with a fallback to the page's own record of
  its `fetch` and `XMLHttpRequest` calls for what the network side misses. Each step's
  manifest entry records them in `requests`: app, method, route (ids as `:id` and
  `:uuid`), GraphQL operation and type, status, duration and source;
- `expect request:` waits for the step to make the request, answered below 400, and
  records which node it matched. When the app names a `backend`, the server span for it
  must be found under the trace id it carried (`Trace.graphql_operation/1`,
  `Trace.http_server/1`);
- `await visible: {kind, binding}, within: ms` asks the journey module's probe
  (`AshJourneys.Probe`) until the record is visible, and records the measurement in the
  step's `awaits`. A timeout errors the step: the system did not finish, which is not
  a failed expectation.

`use AshBrowserTests.Journeys, har: true` also writes the run's captured requests as a
HAR file beside the manifest (`requests.har`, recorded in the manifest's `har` with its
hash), redacted: methods, URLs with query values replaced, statuses and times, and no
headers, cookies or bodies.

### A single-page app, and sessions from a provider

An app's description may also say how to load it and how a persona is signed in to it.
These keys belong to the environment, not to the journey, so a journey reads the same
whichever way its apps are reached:

```elixir
def app(:spa),
  do: %{
    origin: "https://spa.test",
    # The app has booted once this request was made (or an anchor rendered).
    boot: [request: {:http, :get, "/api/me"}, within: 10_000],
    # ...and, on its first load only, once this cookie is set.
    cookie: [name: "shared_session", within: 10_000],
    # After the first load, `open` moves inside the app with a history push.
    navigation: :in_app,
    # A load that fails on the network is made once more before the step errors.
    network_retries: 1,
    # Each persona is signed in by a session provider, asked again before expiry.
    session:
      {AshBrowserTests.Journeys.SessionProvider.File, path: "tmp/sessions/{persona}.json"},
    session_refresh_ms: 60_000
  }
```

- **Boot gate.** `boot: [request: {:graphql, op, type} | {:http, method, route}]` or
  `boot: [anchor: {surface, id}]`, each with `within:` (ms). A gate that does not fire
  in time counts as a retry, and once the retries are spent the step errors. It does
  not fail, because the app never got as far as being checked.
- **Cookie wait.** `cookie: [name:, within:]` waits on the first load for the app to set
  the cookie.
- **In-app navigation.** `navigation: :in_app` makes every `open` after the app has
  booted a `history.pushState` plus a `popstate` on the page already open, as a link
  inside the app would. A page on another origin is loaded in full, as before.
- **Retries.** `network_retries:` bounds how many times a load is made again after a
  network error (`net::ERR_…`) or a boot gate that did not fire. Each retry is recorded
  in the step's `retries`. A step that passed with any retry is *flaky*
  (`AshJourneys.RunEvidence`), is never evidence, and is never approved.
- **Sessions.** `session: {provider, opts}` names an
  `AshBrowserTests.Journeys.SessionProvider`. Each persona that walks the app asks it
  for a session at the start of the run, which is a set of cookies and `localStorage`
  entries with an expiry. The runner installs that session instead of calling
  `sign_in/3` for the app. Before each step it asks again for any session that has
  expired, or will expire within `session_refresh_ms`. An expired session is never
  used, and a provider that fails errors the run (at the start) or the step (later).
  `AshBrowserTests.Journeys.SessionProvider.File` reads a Playwright storage state
  written by a script outside the run, from a file only its owner can read. Every
  value of every installed session is scrubbed from the manifest, the HAR, the step's
  error and its failure snapshot.

Every step that fails or errors records a **failure snapshot** in its `failure`: a
screenshot written beside the manifest (`<step>.failure.png`, with its hash), the
accessibility snapshot of the page, and its path. If there is no page to read, each
of the three is unmeasured as `no_page`, so the step still records what it can.

### Generating a manifest for a non-A2UI app

For a React app, `tools/anchor-manifest/` scans the JSX and writes the manifest
`AshJourneys.Anchors.Dom` reads, so it is not written by hand. It is a small Node tool
(Node 22, three dependencies), not part of the Elixir package or its Hex/git
dependency; run it from a checkout of this repository.

```bash
cd ash_browser_tests/tools/anchor-manifest && npm ci
node bin/anchor-manifest.mjs --config /path/to/app/anchor-manifest.config.json \
  --out /path/to/host/priv/anchors/second.json
```

A config names the globs, the translation functions and props, the test id props and,
optionally, which source files belong to which surface (the ids of the host's
`AshJourneys.SurfaceRegistry`):

```json
{
  "include": ["src/**/*.tsx"],
  "testIdProps": ["data-testid"],
  "translationFunctions": ["t"],
  "surfaces": {"item": ["src/routes/item/**"], "items": ["src/routes/items/**"]}
}
```

It emits an anchor for each literal `data-testid`, each ARIA role with a literal or
translated accessible name, and each list row (an element returned from a `.map`,
`?.map` or `.flatMap` callback, as a `row` anchor). A test id used inside two or more
different enclosing `data-testid` elements becomes one anchor per enclosing test id,
with the same id and that test id as its `scope`, so a journey names each as
`scope/id`. The manifest is format 2 and validates against the schema `ash_journeys`
publishes (`AshJourneys.Anchors.Dom.schema_path/0`). What it
cannot make a stable anchor of goes to a second file, `anchors.report.json`: weak
anchors (a computed test id or translation key) and gaps (a control with no anchor, or a
repeated test id used outside every scope).
Neither is in the manifest, so a journey cannot name one. Run it in the app's CI and
commit or publish the manifest the journeys compile against. See the tool's README for
the options and what a static scan does not resolve.

### Operated mode

The same steps can walk a deployment that is already running, a deployment we
operate, say, instead of the test endpoint:

```bash
JOURNEYS_CREDENTIALS_FILE=/path/to/credentials.json \
  MIX_ENV=test mix ash_browser_tests.operated \
    --host MyAppWeb.E2E.JourneyHost --base-url https://app.example.test \
    --journey revoke_a_leavers_access --locale en
```

It starts no endpoint, sandbox or world seed. The host's `Host` implements three
optional callbacks for it: `operated_begin/3` begins the run on the deployment (which
answers a token and the records the world binds), `operated_sign_in/4` signs each
persona in through a door the deployment's own users use, and `operated_finish/4`
hands the deployment the manifest. A host without them is told so, and nothing runs.
The credentials those callbacks use come from the JSON file the variable names; the
runner passes them to the callbacks only, and cuts every string of eight characters or
more from what the run reports.

The browser proves what a browser can see. Traces, audit rows, records and tasks are
the deployment's to prove from what it recorded itself, so an operated step records no
cursor window or span, and a figure writes no file and the manifest none. The manifest
says `environment: :operated` and carries the run clock as the runner saw it. A second
attempt of a run is a retry, as above. The run needs the browser build the lock pins.

An unreachable base URL, a missing credentials file, a lock without a pinned build, a
host without the callbacks or a refused begin is `:errored`, never `:failed`, with a
reason naming the URL, variable or callback and never a credential. The task exits 0
when the run passed, 1 when it failed and 2 when it errored.
`AshBrowserTests.Journeys.Operated.run/4` is the same walk for an ExUnit test.

## Running

In Ash Enterprise, use `mix test.browser` for sandboxed tests in `test/e2e`.
For operated journeys, set `E2E_CHROMIUM` to the Chrome Headless Shell executable
matching `.browser.version` in `priv/journeys/journeys.lock.json`.

The scenarios in `test/playwright` use a dev server with background jobs and
demo fault controls. From the repository root, with dependencies and assets built:

```bash
export DB_NAME=ash_enterprise_playwright
mix playwright.install chromium
bash scripts/setup-playwright.sh
mix test.playwright
```

Keep `DB_NAME` set for reruns, for example `mix test.playwright test/playwright/shell_test.exs`.
These tests commit changes. The credentialing tour consumes a case each time it runs;
use a fresh database name and repeat setup when the cases run out.

Inside the environment (devenv provides Postgres, Node and Chromium):

```bash
MIX_ENV=test mix ash_browser_tests.test --assets assets.build test/e2e
```

`--assets` builds Tailwind and esbuild first; without the compiled CSS, hidden forms are
visible and locators become ambiguous. It allocates a free port, sets `E2E=1`,
`E2E_PORT` and `PORT`, then runs `mix test`.

Or in a host's mix project: `def cli, do: [preferred_envs: ["ash_browser_tests.test": :test]]`
and `mix ash_browser_tests.test ...`.

## The report

```bash
MIX_ENV=test mix ash_browser_tests.report
```

Reads the screenshots, the traces and `Reporter`'s results, and writes one
`index.html` beside them: a row per test with its status, duration, screenshot
and a link to its trace, failures first. Inline CSS, no JavaScript, no external
request and only relative links, so it opens from an unzipped CI artifact on a
machine with no network.

When `GITHUB_STEP_SUMMARY` is set it also appends a markdown table there, with
the failure messages in a `<details>` block. A step summary **cannot render a
local image** — only absolute URLs — so the table says which tests have media
and leaves the looking to the page.

In CI, upload on success as well as failure. A screenshot of a page that passed
but looks wrong is the one worth having, and it is the case a failure-only
upload never captures:

```yaml
- name: Report
  if: always()
  run: MIX_ENV=test mix ash_browser_tests.report
- uses: actions/upload-artifact@v4
  if: always()
  with:
    name: browser-tier
    path: test-results/
```

## This package's own suite

```bash
cd ash_browser_tests
mix deps.get
npm ci --prefix test/playwright  # Driver.js for tour tests
MIX_ENV=test mix playwright.install chromium   # or E2E_CHROMIUM=<path>, as in devenv
mix test
```

It runs Chromium against a tiny Phoenix application in `test/support/fixture`. The real
Postgres repo's database is `ash_browser_tests_test`, using the standard `PG*` variables.

The anchor-manifest tool has its own suite: `cd tools/anchor-manifest && npm ci && npm test`.
Run `mix deps.get` here first: the suite compares the tool's copy of the manifest schema
with the one in `deps/ash_journeys`, at the commit `mix.lock` pins, and fails in CI when
that dependency is missing.

### Live backends

`Backend.SigNoz` and `Backend.GlitchTip` have tests against recorded responses. To run
them against a real stack:

```bash
SIGNOZ_URL=... SIGNOZ_API_KEY=... SIGNOZ_OTLP_URL=... \
GLITCHTIP_URL=... GLITCHTIP_TOKEN=... GLITCHTIP_ORG=... GLITCHTIP_DSN=... \
  mix test --only live_backends
```

# Rules for working with ash_browser_tests

Real-browser tests for Phoenix and Ash applications, test-only. The README is the
reference; these are the rules an agent most often needs.

## Selecting journey tests

`use AshBrowserTests.Journeys` tags every generated test from its journey's
declaration. Select subsets with `mix test --only`; never keep a list of journey
names or tags in config or scripts by hand.

| To run | Write |
|---|---|
| one journey, every locale | `mix test --only journey:offboard_a_leaver` |
| one locale | `mix test --only locale:fr` |
| one purpose (`AshJourneys.Purpose`) | `mix test --only journey_purpose=acceptance` |
| every journey with an id under a tagged metadata key | `mix test --only proves=AC2` |
| several of these (their union) | `mix test --only proves=AC2 --only proves=AC3` |

- Metadata becomes tags only for the keys the test module names:
  `use AshBrowserTests.Journeys, ..., tag_metadata: [:proves, :walks]`. Without
  `tag_metadata:` no metadata is a tag.
- A key with several values is one boolean tag per value, named `"<key>=<value>"`.
  Write `--only proves=AC2`, with `=`. `--only proves:AC2`, with `:`, selects
  nothing: ExUnit's `key:value` form compares a single value.
- A single value is tagged exactly like a list of one (`proves: "AC2"` and
  `proves: ["AC2"]` both give `"proves=AC2": true`).
- A value under a tagged key is an id (a non-empty string, an atom or an integer,
  without a `:`) or a list of ids. A map, keyword list, nested list, `nil` or
  float fails the test module's compilation. Put ids under their own flat key
  rather than tagging a key that holds objects.
- `journey` is the journey's name. The `{module, name, locale}` a test runs is
  `journey_ref`.
- `--only` makes the run fail when nothing matches, so a misspelled id is a red
  run, not a silent empty one.

## Journeys over more than one app

- The default app opens with `Host.path/2`; every other app needs `Host.app/1` (its
  origin, `api_origins`, `graphql_paths`, `ignore_https_errors`, `backend`, `trace`)
  and `Host.url/3`. A missing one fails the run before the first step, naming it.
- Sign-in to another app is the persona module's `sign_in/3`, in the persona's one
  browser context. Provision the account once, outside the run; never per run.
- An app may instead name a session provider (`session: {provider, opts}`,
  `AshBrowserTests.Journeys.SessionProvider`): the runner asks it at the start and
  again before expiry, installs the cookies and `localStorage` it answers, and
  scrubs every value from all it writes. Never put a session value in a journey,
  an anchor manifest, a log line or an error message.
- A single-page app declares how it loads (`boot:`, `cookie:`, `navigation:
  :in_app`, `network_retries:`) in `Host.app/1`, never in the journey. A pass that
  needed a retry is flaky and never evidence; do not raise `network_retries` to
  make a run green.
- DOM steps name anchors, never CSS. The provider gives a test id, or an ARIA role
  and its name in the run's locale.
- Only requests to a declared API origin are captured and traced. Declare the origin
  the browser actually calls, which may differ from the page's.
- `expect request:` proves a request was made and answered below 400; with a
  `backend` for the app, it also proves the server's span by the request's trace id.
- An `await` that times out errors the step instead of failing it.

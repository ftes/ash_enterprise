# anchor-manifest

Scans a React app's JSX and writes the DOM anchor manifest that
[`AshJourneys.Anchors.Dom`](https://github.com/lukegalea/ash_journeys) reads, so a browser
journey can find elements without CSS selectors. Generic: it knows nothing about the app it
scans.

```bash
npm ci
node bin/anchor-manifest.mjs --config path/to/anchor-manifest.config.json --out anchors.json
# anchor-manifest: 12 files, 31 anchors, 2 weak, 5 gaps -> anchors.json, anchors.report.json
```

Options: `--config FILE` (default `anchor-manifest.config.json` in the current directory),
`--root DIR` (what the globs are relative to; default the config's directory), `--out FILE`
(default `anchors.json`), `--report FILE` (default `<out>.report.json`), `--fail-on-gaps`.
Exit status: 0 done, 1 `--fail-on-gaps` and there is a gap, 2 error (bad config, a file that
does not parse).

## What it emits

`anchors.json` is format 2 of `priv/schemas/dom-anchors.schema.json` in `ash_journeys`. A
copy is in `schema/`. A test compares it with the one in `../../deps/ash_journeys`, at
the commit `ash_browser_tests/mix.lock` pins, so run `mix deps.get` in `ash_browser_tests`
first; the test skips without it locally and fails without it in CI. An anchor is one of:

- a **test id**: a literal on one of `testIdProps`;
- a **role and accessible name**: an explicit `role`, or the implicit one of `button`,
  `a[href]`, `input`, `select`, `textarea` and `h1`–`h6`, with a name from a translation key
  (`name_key`) or a literal (`names`, under `defaultLocale`). Names come from `aria-label`, a
  `translationProps` prop, a `t('KEY')` child, a `<Trans i18nKey>` child or literal text.
  An element with a test id is a test id anchor and nothing more;
- a **row**: the element a `.map` or `?.map` callback returns directly (also through `&&`, `?:` or a
  `return`), when it has a
  literal test id (`steps: ["row"]`). `key_attribute` is the first of `rowKeyAttributes`
  the row sets to a computed value, such as `data-key={item.id}`.

Anchor ids come from the test id (`item-row`) or the role and key (`button.WIDGETS.REFRESH`).
The same test id inside two different enclosing `data-testid` elements, such as two
dialogs with a cancel button, becomes two anchors with the same id (`confirm-cancel`), each
with its enclosing test id as its `scope` (`item-confirm`, `item-discard`). The scope is
never put in the id. A journey names each as `item-confirm/confirm-cancel`, and the runner
looks for it only inside its scope. An occurrence of that test id outside every scope
cannot be told apart from the scoped ones, so it is a gap (`repeated-anchor-without-scope`),
not an anchor. A test id inside one enclosing test id only, or under none, needs no scope:
the enclosing one is noted in its `description` (`inside data-testid …`).

A scope is the nearest enclosing literal test id made of letters, digits, `_`, `.`, `:` and
`-` (the characters a manifest scope holds); others are passed over. The generator emits
the nearest scope only. When two scopes of one test id are nested in the page, the outer
anchor's locator also finds the inner element, and the runner's anchor preflight fails the
step that names it rather than acting on the first match.

Files matching a `surfaces` glob give that surface's anchors, the rest the global ones. A
surface anchor that repeats a global one is dropped.

`anchors.report.json` (`schema/report.schema.json`) lists what is not a stable anchor:

- **weak**: set, but the scan cannot know the value (a template literal, a variable, a
  concatenation, `t(key)` with a computed key). `pattern` is the literal start when there is
  one (`item-delete-`). Never in the manifest.
- **gaps**: an element a user acts on with no stable anchor: `no-anchor`,
  `weak-anchor-only`, `list-row-without-anchor`, or `repeated-anchor-without-scope`.

Output is sorted and has no timestamps: two runs over the same tree are byte-identical.

## Configuration

JSON, every key optional; an unknown key is an error.

| Key | Default | |
|---|---|---|
| `include` / `exclude` | `src/**/*.{tsx,jsx}` / tests, stories, `node_modules` | globs, relative to the root |
| `testIdProps` | `["data-testid"]` | props that carry a test id; add `testId` for a design-system component |
| `translationFunctions` | `["t"]` | `t` matches a call to any `t(...)` or `x.t(...)`; `i18n.t` matches only that |
| `translationProps` | `["i18nKey"]` | props whose literal value is a translation key |
| `componentRoles` | `{}` | component name to ARIA role, e.g. `{"Button": "button"}`; such a component counts as interactive |
| `listFunctions` | `["map", "flatMap"]` | calls whose callback renders a list |
| `rowKeyAttributes` | `["data-key", "data-id", "data-row-id"]` | |
| `defaultLocale` | `"en"` | the locale of literal names |
| `surfaces` | `{}` | surface id to globs |
| `source` | `{}` | merged into the manifest's free-form `source` |

## What a static scan does not do

Conditional rendering, props passed through local components, imported components and
runtime data are not resolved: an anchor is recorded where its literal appears. A
component that forwards its own `testId` prop is reported at the call site, not inside
the component. Translation keys are recorded, not looked up; the host resolves them with
the provider's `translate` or `gettext` option.

## Tests

`npm test` (node:test). The fixtures in `test/fixtures/app` use neutral items and widgets.

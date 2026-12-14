# The shell: command palette, surface launcher and /open

`AshA2ui.Shell` is one key table, one slash grammar and one way to list what
a person may use. `AshA2ui.Shell.Component` draws it in a page: `ctrl+p`
opens the command palette and `ctrl+k` the surface launcher, from anywhere.

## Mount it once, in the layout

```heex
<.live_component
  module={AshA2ui.Shell.Component}
  id="a2ui-shell"
  host={MyAppWeb.Shell}
  context={@current_user}
/>
```

```javascript
import {AshA2uiShell} from "../../deps/ash_a2ui/priv/js/ash_a2ui_shell_hook.js"
let liveSocket = new LiveSocket("/live", Socket, {hooks: {AshA2uiShell, ...}})
```

- Mount it in the app layout so every page has it. Do not mount a second
  one on a page.
- Pass it the language of the page as any surface has it, `locale="fr"` and
  `gettext_backend={{MyAppWeb.Gettext, "ash_a2ui"}}` (or `gettext_fn`).
  Without them the shell's own words are English on every page. What
  `entries/1` returns is in the language you return it in.
- A button opens it without a key:
  `phx-click={AshA2ui.Shell.Component.open("launcher")}`.

## The host supplies the lists and the effects

Implement `AshA2ui.Shell.Host`:

- `entries(context)` returns `%{commands: [...], surfaces: [...]}` in the
  ACP wire shapes: `AvailableCommand` maps (`"name"`, `"description"`,
  optional `"input" => %{"hint" => ...}`) and `SurfaceEntry` maps (`"id"`,
  `"title"`, `"group"`, `"description"`).
- Build both lists from the functions your ACP server uses for
  `available_commands_update` and `_ash/surfaces/list`. Then the web and a
  terminal client offer the same commands, and nothing is listed that the
  person cannot open.
- The shell filters and routes; it never widens a list. Apply doors and
  policies in `entries/1`, and check them again in `invoke/3`: the list
  was read when the shell opened.
- `entries/1` runs when the shell first opens on a page, not on mount.
- To offer things for where the person is (help for the page they are on,
  say), add `here: %{title: "...", surfaces: [...]}` to the entries: a
  heading you translate and `SurfaceEntry` maps. The palette lists them
  first, under that heading, and filters them with the rest. Leave `here`
  out, or empty, and there is no such group. Pass the place in the
  component's `context` (`%{actor: actor, surface: key}`), so a page with
  another place reads its entries again. The group's heading is
  `#<id>-here` in tests.
- An entry that runs something of yours, and opens no surface, has an
  `"action"`: `%{"id" => "show_planning", "title" => "Show me: plan a week",
  "action" => %{"name" => "tour", "params" => %{"guide" => "plan_week"}}}`.
  Choosing it calls `invoke({:action, "tour", %{"guide" => "plan_week"}},
  context, socket)`. Do not put the action in the `"id"`. Check in `invoke/3`
  what it may do, as for a surface. Leave such entries out of the
  `_ash/surfaces/list` that your ACP server sends: another client would open
  them as surfaces.
- `invoke(invocation, context, socket)` returns `{:ok, socket}` (the shell
  closes) or `{:error, message}` (it stays open and shows the message).

## Invocations

| Typed | Invocation |
|---|---|
| `what is on today` | `{:prompt, text}`: send it to your agent |
| `/open calendar`, `/open people 3`, `/open people <id>` | `{:open_surface, entry, target}` |
| `/open`, `/home` | `:launcher` (handled by the component) |
| `/calendar week` | `{:command, command, ["week"]}` |
| `/agent` | `{:open_surface, entry, nil}`: a surface named directly |
| `/show_planning` | `{:action, name, params}`: an entry with an `"action"` |

- A target is `nil`, `{:nth, n}` or `{:record, id}`. The record id comes
  from the person: re-authorize it, as any deep link.
- Surface names match by id or title, ignoring case, spaces, dashes and
  underscores, or by a prefix only one surface has. An ambiguous name is an
  error, never a guess.
- A command with an input hint goes into the input to finish rather than
  running bare.

## Find a record by a business reference

The launcher (`ctrl+k`) lists the records that a typed reference names, under
the surfaces, when the host implements two optional callbacks of
`AshA2ui.Shell.Host`:

```elixir
@impl true
def searchable(user) do
  [%{key: :contracts, resource: MyApp.Contract, fields: [:number], label: :title,
     title: gettext("Contracts"), path: &"/app/r/contracts/#{&1}"}]
end

@impl true
def search_opts(user), do: [actor: user, tenant: user.org_id]
```

- `searchable/1` says where to look. List the entries from the same registry
  and doors as `entries/1`. Extra keys are kept.
- `search_opts/1` says as whom: the options of `Ash.read/2`, and `limit:`, the
  most records listed of one surface (default 5). `nil` looks nothing up.
  Without this callback the launcher lists surfaces only.
- `fields` are the attributes that identify one record to a person: a
  business reference, or `:id` for a run id. The term is cast to each
  field's type and compared only with the fields it casts to.
- Give a `label`, an attribute or calculation that names a record, when one
  reference can be on several. It is read as the actor: a label the actor may
  not see is left out, and the record is listed by what was typed.
- `title` is the surface's name beside a record. Without it, it is the title of
  the surface with the id `key` in `entries/1`.
- Choosing a record is `{:open_surface, entry, {:record, id}}`, as for `/open`.
  Re-authorize it.
- The read runs outside the page's process, 150 ms after the last key, for
  three characters or more. At most 8 records are listed.
- "No record found." and "Could not search Contracts." are different lines. Do
  not turn the second into the first.

To draw the records yourself, call `AshA2ui.Shell.Search.find(term, entries,
read_opts)` with the same entries. It returns `%{hits: [...], failed: [...]}`:
an entry whose read failed is in `failed`. A hit has the record's `id`, the
`field` that matched, its `label` and its `path`.

## Testing

- The hook pushes `"shell:open"` (`%{"mode" => "palette" | "launcher"}`),
  `"shell:move"` and `"shell:close"` to the component. In a LiveView test,
  push them with `render_hook(element(view, "#a2ui-shell"), "shell:open",
  %{"mode" => "palette"})`.
- The input is the form `#<id>-form` (`render_change` filters,
  `render_submit` runs the highlighted row). Rows are `#<id>-item-<n>`.
- Records come after two tasks, the pause and the read: call
  `render_async(view)` twice. Their heading is `#<id>-records`, what came of
  the lookup `#<id>-status`, and what could not be searched `#<id>-failed`.
- `AshA2ui.Shell.route/2` and `items/3` are pure: test the grammar there.
- Test `Shell.Search.find/3` against your own resources and policies: a
  record the actor may not read is not found, and a broken entry is in
  `failed`.

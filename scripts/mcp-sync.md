# MCP wiring sync note — `.mcp.json` ↔ `opencode.json`

Two project-scoped MCP configs live at the repo root and must not drift silently:

| server | `.mcp.json` (Claude Code & friends) | `opencode.json` (opencode) | notes |
|---|---|---|---|
| `tidewave` | `http://localhost:4000/tidewave/mcp` | same | needs the dev server running (`iex-server`); shows disconnected otherwise. mix.lock holds tidewave 0.9.2; 0.9.0 removed the `get_*_schema` family (incl. `get_ash_resources`), see `docs/research/beam-observer-tooling.md`. |
| `ash-agent` | `http://127.0.0.1:4197` | same | read-only introspection MCP (`ash_describe`, `ash_validate`, `ash_search`, `ash_context`, `ash_forbidden`, `ash_laws`, `ash_daemon_status`, `ash_reload` + concept tools). **No auth by design** (loopback-only, POST-only). |
| `ollaya` | stdio `ollaya mcp`, endpoint from `OLLAYA_BASE_URL` / `OLLAYA_API_KEY` | local `ollaya mcp`, same env, `enabled: false` | optional, advisory, in-zone only; needs the `ollaya` binary on PATH. Claude Code shows it disconnected without one; opencode keeps it off until enabled. |
| `serena` | from the elixir-workbench plugin (`.claude/settings.json`), not this file | local: `sh -c "exec \"$HOME/omp-elixir-workbench/plugins/elixir-workbench/bin/ex-exec\" --serena"` | the workbench launcher starts it inside devenv at the release it pins, with the pinned Expert first on PATH. Needs `uv`/`uvx` and a checkout of lukegalea/omp-elixir-workbench at `~/omp-elixir-workbench` for opencode and omp (omp also gets it from the package's own `.mcp.json`). |

## In-app alternative: `/ash_agent/mcp`

`lib/ash_enterprise_web/router.ex` mounts ash_agent_tools' ash_ai adapter at
`http://localhost:4000/ash_agent/mcp` (dev routes only). It serves seven of the daemon's tools
(`ash_describe`, `ash_validate`, `ash_can`, `ash_forbidden`, `ash_context`, `ash_search`, `ash_laws`)
inside the running dev server, so it needs `iex-server` but no separate daemon. The names
match the daemon's, so it is deliberately in neither config: to use it, point `ash-agent` at
that URL in both files instead of `:4197`. ash_ai wraps tool arguments in an `input` object.

## Port note: why 4197, not 4100

`.mcp.json` originally pointed the ash-agent daemon at `:4100` ("no auth"). Reconciliation
(2026-10-09): the daemon is indeed **no-auth** (see `mix ash_agent.serve` moduledoc:
"the daemon is a dev tool with no auth — do not expose it"; verified: `GET /` → `405`,
`POST tools/list` → 15 tools, no credentials). The observed `401` was **not** the daemon —
host port 4100 is squatted by an unrelated WorkOS-emulation Docker container
(`node dist/cli.js --seed /seed/workos-emulate.config.yaml --port 4100` via docker-proxy).
Both configs therefore use **`http://127.0.0.1:4197`** (the DX-2 cross-client smoke port).

## Launching the ash-agent daemon

```sh
mix ash_agent.serve --port 4197   # compile-only boot; must NOT share the iex-server VM
```

Hand-check it is alive:

```sh
curl -s -X POST http://127.0.0.1:4197 -H 'content-type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | head -c 200
```

## Serena, Expert and the session environment

The elixir-workbench plugin (lukegalea/omp-elixir-workbench, pinned by tag in
`.claude/settings.json`) owns these for Claude Code:

- `expert` (LSP) and `serena` (MCP) start through its `ex-exec` launcher, inside devenv, at the
  versions its `pins.env` names. `.serena/project.yml` keeps serena on Elixir.
- Its SessionStart hook writes devenv's variables to `CLAUDE_ENV_FILE`, so every Bash call in
  the session uses devenv's `mix` and project-local `MIX_HOME`, and prints `ex-doctor`: one line
  per server above with the command that brings it up.
- omp loads the same package from `~/omp-elixir-workbench` (`.omp/config.yml`); `.omp/lsp.json`
  pins Expert through the same launcher.

`devenv.nix` detaches devenv's `git-hooks:run` task from shell entry: devenv 2.4 ran it on every
`devenv shell`, about 27s here, which pushed serena past the 30s MCP start timeout.

## Change protocol

When adding/removing/repointing a project MCP server, update **both** root configs in the
same PR (this file is the checklist). opencode reads `opencode.json` from the project root
and merges it with `~/.config/opencode/opencode.json(c)`; `.mcp.json` is the
Claude-Code-format twin. If one config gains a server the other cannot express, note the
asymmetry in the table above instead of letting it diverge unremarked.

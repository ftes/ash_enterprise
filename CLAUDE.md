# CLAUDE.md

@AGENTS.md

## About this repository

A reference Ash/Phoenix enterprise application template. The architecture is argued in `docs/manifesto/` and the
specific decisions are recorded in `docs/adr/`. **Read `docs/manifesto/00-index.md` before making architectural
changes** — several things here look unusual on purpose, and the reasoning is written down.

## Environment

Everything runs inside `devenv`. Do not invoke `mix` outside it: it will not find the right Elixir, and it will write to
`~/.mix` instead of the project-local `MIX_HOME`. `.envrc` loads devenv for direnv (`direnv allow` once), and the
elixir-workbench plugin's SessionStart hook applies it to Claude Code's Bash calls; when its `ex-doctor` line says
`OK env`, bare `mix` is devenv's. Otherwise prefix commands with `devenv shell --`.

```bash
devenv up -d                       # start Postgres (infrastructure only)
devenv shell -- mix test           # run anything inside the environment
devenv shell -- iex-server         # start Phoenix in IEx
devenv shell -- check              # the full local quality gate
```

**Postgres port is dynamic.** devenv shifts it when 5432 is taken (Docker, another project). Never hardcode it — read
`$PGPORT`, which `enterShell` resolves from the running cluster's `postgresql.conf`. `config/dev.exs` and
`config/test.exs` already do this.

**Do not run `mix phx.server` as a devenv process.** It holds the `_build` lock and blocks every other mix command.
That is why `processes.phoenix` is deliberately absent from `devenv.nix`.

## Non-negotiables

1. **Every resource uses `AshEnterprise.Platform.Resource`.** That is where audit, telemetry, ownership, tenancy, soft
   delete and policies come from. Opting out is explicit and local (`audit: false`), never silent.

2. **Never use `forbid_if` for row access.** The authorization model is a pure union of grants
   (`docs/manifesto/03-authorization-is-data.md`). A single `forbid_if` breaks additivity and reintroduces
   order-dependence. `forbid_if` is only for concerns that are not row access — a disabled account, a dead tenant.

3. **Policy checks must never query.** Everything they need — team ids, business-unit subtree, privilege map, reporting
   chain — is precomputed once per request into `AshEnterprise.Security.ActorContext`. A check that issues a query is a
   bug, not a slow path.

4. **Run `mix ash.codegen <name>` after changing any resource.** Ash derives migrations as a diff against the resource
   snapshots; forgetting means the schema silently drifts. `mix ash.codegen --check` gates CI.

   The background hook (`.claude/hooks/check-ash-codegen.sh`) reports drift *only* when the check actually ran and
   said so — the literal `Pending Code Generation Detected` or a leftover `--dev` migration. A non-zero exit for any
   other reason (build lock held, compile error, missing deps, no devenv) is reported as **"the check could not run"**,
   which is not a licence to generate. Regenerating against a project that could not be checked produces an empty or
   wrong migration plus snapshot churn.

5. **Do not hand-write migrations.** Change the resource and regenerate.

6. **`priv/cdm/schemaDocuments/` is vendored third-party content** (Microsoft CDM, CC-BY-4.0, pinned commit). Never edit
   it. To change a generated resource, edit the resource. See `priv/cdm/ATTRIBUTION.md`.

## Shipping a change

Every change reaches `main` through a pull request, never a direct push, and nothing is ever
force-pushed. Work in your own worktree, run the local checks and the tests you touched, push to a
`ci/<name>` branch and open a pull request from it. CI on the pull request runs the whole suite and every
blocking check in about 25 minutes, where the whole suite run locally takes about two hours. When it is
green, squash-merge the pull request. To bring in other work, merge `origin/main` into your branch;
do not rebase a pushed branch. Do not run the whole suite locally to prove a change: `mix precommit`
runs the static checks and the tests your change affects (`mix test.changed`), and `mix precommit.full`,
which runs the whole suite, is for a deliberate local run. The worktree
pre-flight, the merge rules and how to share the host are in the `ship-a-change` skill
(`.claude/skills/ship-a-change/SKILL.md`).

## Adding or changing a dependency

A git dependency, a fork or an `override:` gets a row in `docs/BLEEDING-EDGE.md` in the same commit, with its
upstream and the path back to a Hex release; `test/ash_enterprise/bleeding_edge_doc_test.exs` fails otherwise. So does
a workaround in `lib/` for a dependency's bug (section 3 of that page). Removing one removes its row.

## Adding a resource

Prefer adopting from the CDM corpus over inventing entities — see `docs/manifesto/02-schema-commons.md` for why, and
`mix cdm.gen.resource` for how. Delete the columns you do not need; CDM entities are wide because they serve everyone.

## MCP

`.mcp.json` wires **Tidewave** (`project_eval`, `execute_sql_query`, version-pinned `get_docs`). Tidewave 0.9 removed the
`get_ash_resources` tool; use `project_eval` or `mix ash_agent.describe` for resource questions.
It talks to the running dev server, so start `iex-server` first or it shows disconnected. `project_eval` is usually a
faster way to answer a question about this app than reading files. The ash_agent_tools daemon (`ash-agent`, :4197)
runs in its own terminal: `devenv shell -- mix ash_agent.serve --port 4197`.

The **elixir-workbench** plugin (enabled in `.claude/settings.json`) brings the Expert language server and serena, both
started inside devenv, and a SessionStart hook that applies devenv's environment to every Bash call and prints which agent
tools are up (`ex-doctor`). omp loads the same workbench through `.omp/`. Details: `scripts/mcp-sync.md`.

## AGENTS.md

Generated by `mix usage_rules.sync --yes` from the `usage-rules.md` files shipped inside dependencies. **Do not edit the
generated sections** — they are replaced on every sync. Configuration lives in `mix.exs` under `usage_rules`. Re-run the
sync after adding or upgrading dependencies so the rules match the locked versions, and commit `AGENTS.md` and
`.claude/skills` with the `mix.lock` change. `scripts/usage-rules-check.sh` (in `check` and CI) fails when they disagree.

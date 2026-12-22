# Contributing

Every change reaches `main` through a pull request: work in your own worktree, push a `ci/<name>`
branch, open a pull request from it, and squash-merge once CI is green. Nobody pushes to `main`
directly and nobody force-pushes. The full workflow, including which checks to run locally, is in
[`.claude/skills/ship-a-change/SKILL.md`](.claude/skills/ship-a-change/SKILL.md).

Before an architectural change, read [`docs/manifesto/00-index.md`](docs/manifesto/00-index.md) and
the decisions in [`docs/adr/`](docs/adr/README.md). [`CLAUDE.md`](CLAUDE.md) lists the
non-negotiables, and [`AGENTS.md`](AGENTS.md) the rules for coding agents.

Before you start, run `git fetch` and `gh pr list`: someone may already be working on the same thing.
Plan and claim work in the issue tracker, not in files in this repository.

`.agents/` holds agent tooling only: `gate.json` (the pre-flight gate's repository classes) and
`logs/`, which git ignores.

{ pkgs, lib, config, ... }:

let
  # MiniZinc 2.10.1, the version the planning backend is tested against (ADR 0062, D10). nixpkgs
  # carries 2.10.0, so the source is overridden; CI (`.github/workflows/ci.yml`, job `integration`)
  # and the Dockerfile pin the same release. Realign by deleting this override the day nixpkgs
  # reaches 2.10.1: `devenv shell -- minizinc --version` must print 2.10.1.
  minizinc = pkgs.minizinc.overrideAttrs (old: rec {
    version = "2.10.1";
    src = pkgs.fetchFromGitHub {
      owner = "MiniZinc";
      repo = "libminizinc";
      tag = version;
      hash = "sha256-FYXofYaAGYMIlzwQV2rP+1Sv8OYbaqH4jHzB4J4c8G4=";
    };
  });

  # Pin the whole BEAM toolchain to one OTP release so Elixir, rebar3 and any
  # NIF-bearing dependency are all built against the same ERTS.
  #
  # OTP 27 + Elixir 1.20 is the pairing validated by the CI canary leg and
  # required by the current dep train (boxic_feel/boxic_dmn declare ~> 1.20.0;
  # see issue #14 and docs/research/elixir-120-viability.md). OTP stays on 27
  # on purpose: releases bake ERTS, and 27 is what production runs.
  #
  # Patch skew, accepted: nixpkgs carries 1.20.3 while CI and the Dockerfile
  # pin 1.20.4 (same minor line; the pathologies the viability doc warns about
  # were fixed by 1.20.3). Realign here the day nixpkgs ships 1.20.4.
  beam = pkgs.beam.packages.erlang_27;

  # devenv's per-project state directory (`.devenv/state`). Everything mutable
  # and machine-local lives under here so the project is reproducible and
  # `rm -rf .devenv` is a genuine clean slate.
  stateDir = config.devenv.state;
in
{
  name = "ash_enterprise";

  # ---------------------------------------------------------------------------
  # Languages
  # ---------------------------------------------------------------------------
  languages.erlang = {
    enable = true;
    package = beam.erlang;
    # We drive this project from Claude Code; the Erlang LSP is a large build
    # with no consumer here. Flip to true if you attach an editor.
    lsp.enable = false;
  };

  languages.elixir = {
    enable = true;
    package = beam.elixir_1_20;
    lsp.enable = false; # see above; `expert` is the modern alternative to elixir-ls
  };

  languages.javascript = {
    enable = true;
    package = pkgs.nodejs_22;
  };

  # Used only by the offline CDM resolver in priv/cdm/tools. Python never enters
  # the build or CI path -- it produces committed intermediate JSON and stops.
  languages.python = {
    enable = true;
    venv.enable = true;
  };

  packages = with pkgs; [
    git
    inotify-tools # Phoenix live reload on Linux
    openssl
    jq
    curl
    # zlib is a runtime dependency of pip-built C extensions that link it
    # (psycopg2 inside Meltano/Singer tap venvs — the ingestion runtime of ADR 0010).
    # The nix python's rpath does not reach the system copy in /usr/lib, so the
    # tap fails with `ImportError: libz.so.1` without this.
    zlib
    graphviz # AshDiagram's Graphviz renderer (Mermaid renders client-side)

    # Lean's toolchain manager, for the proofs under `test/laws/`. The toolchain
    # itself is not pinned here: elan reads `lean-toolchain` from the repository, and
    # `ELAN_HOME` below keeps the download beside this project's other state.
    elan

    # `xmllint`, for DMN. `boxic_dmn` -- the engine under `ash_decisions` -- validates a DMN
    # document against the normative XSD by shelling out to it, so it is a *runtime*
    # dependency of the application and not a development convenience. Without it every model
    # fails to load with `:schema_validator_unavailable`, which presents as "decisions do not
    # work" rather than as a missing binary; `AshEnterprise.Application` checks for it at boot
    # so the failure is one sentence instead.
    #
    # The binary lives in libxml2's `.bin` output, hence `.bin` rather than the bare
    # attribute. Verify with `xmllint --version` in the shell rather than trusting this line.
    libxml2.bin

    # The planning backend's solver (MPL-2.0; NOTICE.md). Solverl shells out to `minizinc`, so it is
    # a runtime dependency like `xmllint`, and the Dockerfile ships it too.
    minizinc
  ] ++ lib.optionals pkgs.stdenv.isLinux [
    # `prlimit`, which bounds every solve (address space, CPU time) so a hostile or runaway model
    # cannot take the host: the Solverl backend refuses to start without it
    # (`:resource_governor_unavailable`, ADR 0062 section 6). Part of util-linux; Linux only.
    util-linux
    # The browser for the ash_browser_tests suite (passed to Playwright as
    # `executable_path`), so nobody needs a Playwright browser download. Linux
    # only: nixpkgs does not build Chromium on macOS.
    chromium
  ];

  # ---------------------------------------------------------------------------
  # Environment
  #
  # devenv's Elixir module sets `packages` and git-hooks only -- it does NOT
  # manage MIX_HOME/HEX_HOME/ERL_AFLAGS. Without the two below, mix and hex
  # write into ~/.mix and ~/.hex and silently leak state between projects.
  # ---------------------------------------------------------------------------
  env = {
    MIX_HOME = "${stateDir}/mix";
    HEX_HOME = "${stateDir}/hex";
    ELAN_HOME = "${stateDir}/elan";

    # erlexec, which runs the planning solver, downloads a prebuilt exec-port when it is
    # compiled as a dependency. With this its Makefile compiles ours from the source in
    # mix.lock. The Dockerfile and .github/actions/setup-beam set it too.
    REBUILD_ERLEXEC = "1";

    # MIX_ENV is deliberately NOT set. Exporting it pins the environment for
    # every mix invocation, so `mix test` runs in :dev -- config/test.exs is
    # never loaded, the Ecto SQL Sandbox pool is never configured, and the
    # suite dies with "cannot invoke sandbox operation with pool
    # DBConnection.ConnectionPool". Mix already defaults to :dev and each task
    # selects its own env.

    # Persistent IEx/erl shell history. The path argument must be a *quoted
    # Erlang string*, hence the nested quoting -- getting this wrong silently
    # disables history rather than erroring (elixir-lang/elixir#6475).
    ERL_AFLAGS = "-kernel shell_history enabled -kernel shell_history_path '\"${stateDir}/erlang-history\"'";

    # Postgres connection. services.postgres below listens on TCP because the
    # devenv default (`listen_addresses = ""`) is unix-socket-only, which
    # Postgrex cannot use.
    #
    # PGHOST and PGPORT are deliberately NOT set here -- the postgres module
    # defines them itself (as an int, in PGPORT's case) and redefining them
    # produces a conflicting-option-types evaluation error. psql picks them up
    # from the module; Ecto uses DATABASE_URL below.
    #
    # PGUSER/PGPASSWORD are likewise NOT set. initdb makes the *OS user* the
    # cluster superuser, and devenv's own setup script shells out to psql --
    # so exporting PGUSER=postgres makes devenv try to bootstrap the cluster as
    # a role that does not exist yet, and postgres never comes up. The
    # application connects as `postgres` via DATABASE_URL; devenv's internal
    # bootstrap connects as the OS user. Keep those two paths separate.
    PGDATABASE = "ash_enterprise_dev";

    # Credentials only. The host and port are NOT fixed here -- see below.
    DB_USER = "postgres";
    DB_PASSWORD = "postgres";

    LANG = "C.UTF-8";
  };

  enterShell = ''
    mkdir -p "$MIX_HOME" "$HEX_HOME" "$ELAN_HOME" "${stateDir}/erlang-history"
    export PATH="$MIX_HOME/bin:$MIX_HOME/escripts:$HEX_HOME/bin:$PATH"

    # Cap open files at 65536, soft AND hard.
    #
    # ERTS raises its soft RLIMIT_NOFILE to the hard limit at boot and sizes its
    # fd and port tables from the result. Under a systemd user service the hard
    # limit is ~1.07e9, and every BEAM -- `mix test`, `iex-server`, a codegen
    # check -- then reserved ~4 GB in ll_alloc and sat at ~2.5 GB resident
    # before doing any work. Several at once OOM-killed the host (2026-10-14).
    # Lowering only the soft limit does nothing, because ERTS raises it back.
    if [ "$(ulimit -Hn)" = unlimited ] || [ "$(ulimit -Hn)" -gt 65536 ]; then
      ulimit -n 65536
    fi

    # Resolve the port Postgres is ACTUALLY listening on.
    #
    # devenv allocates ports dynamically to avoid collisions with whatever is
    # already listening -- a system Postgres, a Docker container, another devenv
    # project. `services.postgres.port` is a request, not a guarantee: on a
    # machine with Docker holding 5432 and 5433, devenv silently settles on
    # 5434.
    #
    # The catch is that it rewrites postgresql.conf but leaves the exported
    # $PGPORT at the requested value, so the two disagree and every client
    # connects to the wrong place. postgresql.conf is the authoritative source,
    # so read it back when it exists (it will not on a cold checkout, before
    # the first `devenv up`).
    if [ -f "${stateDir}/postgres/postgresql.conf" ]; then
      _pgport="$(sed -n 's/^port = \([0-9]\+\).*/\1/p' "${stateDir}/postgres/postgresql.conf" | tail -n1)"
      [ -n "$_pgport" ] && export PGPORT="$_pgport"
      unset _pgport
    fi

    # DB-per-worktree: checkouts that are not the canonical clone get a suffixed
    # database, so parallel agent lanes never share a migrator. Pointing the app
    # at the shared pg18 dev server is host-level: docke2's ~/.bashrc exports
    # PGHOST_REMOTE/PGPORT_REMOTE and config/dev.exs reads them directly (the
    # devenv postgres module re-exports PGHOST/PGPORT after enterShell, so
    # overriding those here would lose). No PGHOST_REMOTE -> plain local cluster.
    case "$(basename "$PWD")" in
      ash_enterprise) : ;;
      *) export PGDATABASE="''${PGDATABASE}__$(printf %s "$(basename "$PWD")" | tr -c 'A-Za-z0-9' '_')" ;;
    esac

    export DATABASE_URL="ecto://$DB_USER:$DB_PASSWORD@''${PGHOST_REMOTE:-$PGHOST}:''${PGPORT_REMOTE:-$PGPORT}/$PGDATABASE"

    # An EMPTY provider key is worse than an absent one, so drop them.
    #
    # `.env.example` ships `ANTHROPIC_API_KEY=` with nothing after it, which is
    # exactly what `cp .env.example .env` leaves behind. ReqLLM's key lookup then
    # *finds* the variable, reports the provider as configured, and fails the
    # request with "ANTHROPIC_API_KEY was found but is empty" -- so the console
    # shows a provider error instead of the "no API key is configured" message
    # written for precisely this situation. Unsetting them here makes ReqLLM's
    # answer and the truth agree.
    for _key in ANTHROPIC_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY GOOGLE_API_KEY; do
      [ -z "''${!_key}" ] && unset "$_key"
    done
    unset _key

    # Point the shared pre-commit hook at the main checkout's config.
    #
    # devenv's git-hooks:install task runs before this block. It installs the
    # hook into the git COMMON dir, which every worktree shares, with the
    # absolute path of whichever checkout entered devenv last. Each new worktree
    # rewrites it to its own path. Once that worktree is removed, every commit
    # in every checkout fails with "config file not found" (seen 2026-11-04,
    # pointing at a deleted .claude/worktrees/ checkout). The main checkout
    # lives as long as the repository does, so pin the hook to its config.
    if command -v git >/dev/null; then
      _common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
      _hook="$_common/hooks/pre-commit"
      _cfg="$(dirname "$_common")/.pre-commit-config.yaml"
      if [ -n "$_common" ] && [ -f "$_hook" ] && [ -e "$_cfg" ] \
        && ! grep -qF -- "--config=\"$_cfg\"" "$_hook"; then
        sed -i "s|--config=\"[^\"]*\"|--config=\"$_cfg\"|" "$_hook"
      fi
      unset _common _hook _cfg
    fi

    # Name the interpreter model after whichever provider actually has a key, so
    # nobody has to pass AI_INTERPRETER_MODEL on the command line to use the
    # helper console.
    #
    # Resolved here rather than set in `env` above, for the same reason PGPORT is:
    # a static value would be wrong on most machines. `AshEnterprise.AI.model/0`
    # defaults to Anthropic, so pinning Openrouter for everyone would break every
    # checkout whose key is an Anthropic one.
    #
    # An explicit AI_INTERPRETER_MODEL always wins. Adding a provider here means
    # naming a real model id for it -- an invented one fails at request time with
    # a message about the model rather than about the configuration.
    #
    # Never when an in-zone generative profile is configured (S1_GEN_BASE_URL and
    # S1_GEN_MODEL, AshEnterprise.AI.Models): that profile is the helper's model,
    # and naming a hosted one here would take precedence over it and send every
    # request out of the zone (ADR 0042).
    if [ -z "$AI_INTERPRETER_MODEL" ] && [ -z "$ANTHROPIC_API_KEY" ] &&
       [ -n "$OPENROUTER_API_KEY" ] &&
       { [ -z "$S1_GEN_BASE_URL" ] || [ -z "$S1_GEN_MODEL" ]; }; then
      export AI_INTERPRETER_MODEL="openrouter:anthropic/claude-haiku-4.5"
    fi
  '';

  # ---------------------------------------------------------------------------
  # PostgreSQL + pgvector
  # ---------------------------------------------------------------------------
  services.postgres = {
    enable = true;
    # PostgreSQL 18: Phase 0 of the Ash temporal-resources work -- the temporal
    # surface builds on range types + GiST/btree_gist behaviour that we want
    # pinned to the server we actually develop against. Changing this package
    # requires reinitializing the data directory: `rm -rf .devenv/state/postgres`.
    package = pkgs.postgresql_18;

    # `extensions` is a FUNCTION from the extension set to a list of packages;
    # devenv applies it as `package.withPackages extensions`. Do not pre-wrap
    # the package yourself or devenv throws a missing-withPackages error.
    extensions = extensions: [
      extensions.pgvector
    ];

    listen_addresses = "127.0.0.1";

    # A preference, not a promise: devenv shifts this if the port is taken.
    # Always read the actual value from $PGPORT (see enterShell).
    port = 5432;

    initdbArgs = [ "--locale=C" "--encoding=UTF8" ];

    # initdb makes the OS user the superuser, so the conventional `postgres`
    # role has to be created explicitly. NOTE: this runs only when the data
    # directory is first initialized -- if you change it, you must
    # `rm -rf .devenv/state/postgres` for the change to take effect.
    initialScript = ''
      CREATE ROLE postgres SUPERUSER LOGIN PASSWORD 'postgres';
    '';

    initialDatabases = [
      { name = "ash_enterprise_dev"; }
      { name = "ash_enterprise_test"; }
    ];

    settings = {
      shared_buffers = "256MB";
      max_connections = 200;
      log_connections = false;
      # Flip to "all" when you want to watch the SQL that Ash generates.
      log_statement = "none";
      # This database is disposable dev/test state, so trade durability for the
      # test-suite speed that matters far more here.
      fsync = false;
      synchronous_commit = false;
      full_page_writes = false;
    };
  };

  # ---------------------------------------------------------------------------
  # Processes (devenv up)
  #
  # `devenv up` runs INFRASTRUCTURE ONLY -- currently just Postgres. The Phoenix
  # server is deliberately not a managed process.
  #
  # Two reasons. First, `mix phx.server` takes the _build lock, so a supervised
  # copy silently blocks every `mix compile`, `mix test` and `mix ash.codegen`
  # you run in another terminal -- and because process-compose restarts it, it
  # takes the lock straight back. Second, you almost always want the app inside
  # IEx anyway, for `Ash.read/2` at a prompt and for Tidewave's project_eval.
  #
  # So: `devenv up -d` for infra, then `iex-server` for the app.
  # ---------------------------------------------------------------------------

  # ---------------------------------------------------------------------------
  # Scripts
  # ---------------------------------------------------------------------------
  scripts.setup = {
    description = "Install deps and create + migrate the database";
    exec = ''
      set -euo pipefail
      mix local.hex --force --if-missing
      mix local.rebar --force --if-missing
      mix deps.get
      mix ash.setup
      if [ -d assets ]; then (cd assets && npm install); fi
    '';
  };

  scripts.reset-db = {
    description = "Drop, recreate and re-migrate the dev database";
    exec = "set -euo pipefail; mix ash.reset";
  };

  scripts.codegen = {
    description = "Check that Ash-generated migrations are in sync with the resources";
    exec = ''
      set -euo pipefail
      mix ash.codegen --check || {
        echo ""
        echo "Ash codegen is out of date. Run: mix ash.codegen <descriptive_name>"
        exit 1
      }
    '';
  };

  scripts.check = {
    description = "Run the full local quality gate (what CI runs)";
    exec = ''
      set -euo pipefail
      mix format --check-formatted
      mix compile --warnings-as-errors
      mix credo --strict
      mix sobelow --config --skip --exit
      mix ash.codegen --check
      mix ash_greenmask.gen.config --check
      mix gettext.extract --check-up-to-date
      mix ash_a2ui.gettext.extract_metadata --check-up-to-date
      mix ash_enterprise.explore.labels --check
      mix ash_journeys.gettext.extract --check-up-to-date
      mix ash_journeys.gettext.extract --check-translated
      mix ash_journeys.lock --check
      mix ash_journeys.manual --check
      mix ash_acceptance.plan --check
      mix ash_acceptance.lock --check
      mix ash_acceptance.export --sdlc --check
      mix ash_enterprise.data_inventory --check
      mix test
      mix test.durability
      mix test --only scale test/ash_enterprise/scale
      "$DEVENV_ROOT"/scripts/iron-laws.sh
      "$DEVENV_ROOT"/scripts/extra-docs.sh
      "$DEVENV_ROOT"/scripts/usage-rules-check.sh
    '';
  };

  scripts.iex-server = {
    description = "Start Phoenix inside IEx";
    exec = "iex -S mix phx.server";
  };

  # ---------------------------------------------------------------------------
  # Git hooks
  # ---------------------------------------------------------------------------
  # The hook runs scripts/mix-format-hook.sh, which formats inside devenv (directly from a
  # devenv shell, otherwise through `devenv shell` of the main checkout) in the checkout
  # being committed, with that checkout's own deps/ and _build/. It skips, saying that
  # formatting was NOT checked, only when devenv or deps/ is missing; an unformatted file, a
  # failing `mix format` or one that does not finish in time refuses the commit.
  #
  # It used to run the pinned `mix format` outside devenv, into a _build/hook tree of its own.
  # That tree went stale when the lock moved and then failed to compile dependencies in
  # fresh worktrees, and the run could hang on the build lock. Inside devenv the hook shares
  # the toolchain and build with every other mix command, so there is no second tree. The
  # entry is relative: the hook runner runs it from the root of the checkout being committed.
  git-hooks.hooks.mix-format = {
    enable = true;
    files = "\\.(ex|exs|heex)$";
    pass_filenames = true;
    entry = "scripts/mix-format-hook.sh";
  };

  # The pre-push gate: hex.audit, the battery pins and the usage-rules check,
  # before the push. Each cost a CI round trip after the push this week
  # (see scripts/pre-push-gate.sh for the dated notes). Skippable with
  # `git push --no-verify`.
  git-hooks.hooks.pre-push-gate = {
    enable = true;
    stages = [ "pre-push" ];
    pass_filenames = false;
    entry = "scripts/pre-push-gate.sh";
  };

  # devenv also ships a `devenv:git-hooks:run` task (`prek run -a`: every hook over every file),
  # ordered before `devenv:enterTest`, and devenv 2.4 runs that on every `devenv shell` too. Here
  # it formatted the whole tree on each shell entry (~27s), so every agent tool started through the
  # environment (Expert, serena) paid it, and serena missed the 30s MCP start timeout. Detach it
  # from the startup graph; it still runs on demand with `devenv tasks run devenv:git-hooks:run`.
  tasks."devenv:git-hooks:run".before = lib.mkForce [ ];

  dotenv.enable = true; # .env carries OPENAI_API_KEY / ANTHROPIC_API_KEY etc.
}

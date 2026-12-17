defmodule AshEnterpriseBattery.MixProject do
  @moduledoc """
  The cross-substrate integration battery for the ash_enterprise platform
  (ADR 0009 family): the flows that span two or more ash_* substrate
  packages, exercised against the battery's OWN reference instantiation of
  those substrates. Single-dep semantics live in each dep's own suite; this
  app exists to prove the seams.

  Run it with `mix platform_battery` from this directory.
  """

  use Mix.Project

  def project do
    [
      app: :ash_enterprise_battery,
      version: "0.1.0",
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      cli: cli()
    ]
  end

  def cli do
    [preferred_envs: [platform_battery: :test]]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # The substrate deps (nine, ash_agent and ash_operations), declared exactly as
  # ash_enterprise declares them (same refs, so the battery resolves the same
  # code the platform ships, and an app that takes the battery as a test
  # dependency resolves nothing the battery chose for it).
  # ash_events carries the platform's `override: true` fork declaration:
  # one package cannot resolve from both hex and git.
  defp deps do
    [
      # --- The judgment substrate (System One) --------------------------------
      {:ash_judgments, github: "lukegalea/ash_judgments"},
      # --- The evidence pipeline substrate (System One adjudication) ----------
      {:ash_evidence,
       github: "lukegalea/ash_evidence",
       ref: "db993068bd107384373d98542598d9aff4056683",
       override: true},
      # --- Rules engine and the compliance plane it powers --------------------
      {:ash_rules, github: "lukegalea/ash_rules"},
      # Declared as the platform root declares it (no ref): the battery's own
      # mix.lock pins the commit. A `ref:` here would diverge from every
      # derived app's declaration and force it to override. See README "Pins".
      # Declared as the host declares it (ref + override): the pinned producer
      # lives at a ref, and the pins-match check compares the options too.
      {:ash_compliance,
       github: "lukegalea/ash_compliance",
       ref: "1cec68700e68fe7f37b399a9913616bd2a616ead",
       override: true},
      # --- Business processes and the decisions they route on -----------------
      # NOTE: ash_decisions brings boxic_dmn, which shells out to `xmllint`:
      # libxml2 must be on PATH (the devenv provides it).
      {:ash_bpmn, github: "lukegalea/ash_bpmn"},
      {:ash_decisions, github: "lukegalea/ash_decisions"},
      # ash_decisions' Induction modules search through the kernel; the
      # host declares it with override (ash_agent_tools scopes it dev/test).
      {:ash_induction, github: "lukegalea/ash_induction", override: true},
      # --- The business-event ledger (BIZEV) -----------------------------------
      {:ash_discrete_business_events, github: "lukegalea/ash_discrete_business_events"},
      # BIZEV declares ash_open_lineage unpinned; the platform pins it (mix.exs,
      # ash_planning PLN-3) with `override: true`, so the battery does the same
      # to resolve the commit the platform runs.
      {:ash_open_lineage,
       github: "lukegalea/ash_open_lineage",
       ref: "911f09517e0ebcad3c70c177fadcceb034e18a82",
       override: true},
      # The platform pins the fork with `override: true` (docs/BLEEDING-EDGE.md):
      # ash_agent declares ash_oban from Hex, so the battery does the same to
      # resolve the commit the platform runs.
      {:ash_oban,
       github: "lukegalea/ash_oban",
       ref: "1cadb5f17d5e0ba0c0389355737f474783eb6803",
       override: true},
      # --- Master data management (builds on the BIZEV raw layer) -------------
      {:ash_mdm, github: "lukegalea/ash_mdm"},
      # The platform base (ADR 0087).
      {:ash_platform, github: "lukegalea/ash_platform"},
      # The planning kernel (fragments, Backend/Fake, IR, validators).
      {:ash_planning, github: "lukegalea/ash_planning"},
      # --- Governed invocations (the agent runtime's fragments) ---------------
      {:ash_agent,
       github: "lukegalea/ash_agent", ref: "ce7f70c41ebc6bbd0d3ee659590a1f6f92a43d95"},
      # --- Declared provider operations (HTTP transport, signed webhook ingress) -
      {:ash_operations,
       github: "lukegalea/ash_operations",
       ref: "11e18d701e64cb4c91fa0f51625ffbadad4dba52",
       override: true},
      {:ash_operations_github,
       github: "lukegalea/ash_operations_github",
       ref: "8f9430ac12f485c0b7ede6ca543da7a6ff007adf",
       override: true},
      # --- Facades over canonical resources (a resource over resources) -------
      {:ash_strangler, github: "lukegalea/ash_strangler"},
      # --- AshEvents (the audit log extension) ---------------------------------
      {:ash_events, github: "lukegalea/ash_events", branch: "main-no-rollback", override: true},
      # The audit log's hash chain, its verifier and its verified move to an archive.
      {:ash_events_chain, github: "lukegalea/ash_events_chain"},

      # --- Platform base --------------------------------------------------------
      {:ash_postgres, "~> 2.0"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:jason, "~> 1.4"},

      # Not optional: Ash's policy authorizer needs a SAT solver (the
      # platform pins the same).
      {:picosat_elixir, "~> 0.2"},

      # ash_judgments' telemetry metrics surface imports Telemetry.Metrics
      # unconditionally (it is an "optional" dep there, but the import is
      # not guarded) — the battery declares it like the platform does.
      {:telemetry_metrics, "~> 1.0"},

      # Formatter only: .formatter.exs runs Spark.Formatter, as the root does,
      # and Spark.Formatter needs sourceror. Declared as the platform declares it.
      {:sourceror, "~> 1.8", only: [:dev, :test]}
    ]
  end
end

[
  import_deps: [
    # ash_a2ui is a git dependency, so its installer never ran -- without this
    # the formatter treats its DSL as ordinary function calls and rewrites
    # `fields [:a, :b]` to `fields([:a, :b])`.
    :ash_a2ui,
    :ash_operations,
    # The journey and manual DSLs (lib/ash_enterprise/journeys/).
    :ash_journeys,
    :ash_strangler,
    :clarity,
    :cinder,
    :ash_ai,
    :ash_state_machine,
    :ash_events,
    :ash_oban,
    :oban,
    :ash_graphql,
    :absinthe,
    :ash_json_api,
    :ash_admin,
    :ash_authentication_phoenix,
    :ash_authentication,
    :ash_postgres,
    :ash_phoenix,
    :ash,
    :reactor,
    :ecto,
    :ecto_sql,
    :phoenix
  ],
  # The provider-operation DSL (AshEnterprise.Integration.Nango.Operations) is
  # an in-repo Spark extension with no package to import_deps from.
  locals_without_parens: [
    integration: 1,
    errors: 1,
    operation: 3,
    operation: 4,
    param: 2,
    param: 3
  ],
  # ash_browser_tests is a package with a formatter configuration of its own, which its CI
  # job checks. Named here, a file of it is formatted by that one from the root as well (the
  # pre-commit hook does), and not by this project's.
  subdirectories: ["priv/*/migrations", "ash_browser_tests"],
  plugins: [Absinthe.Formatter, Spark.Formatter, Phoenix.LiveView.HTMLFormatter],
  inputs: ["*.{heex,ex,exs}", "{config,lib,test}/**/*.{heex,ex,exs}", "priv/*/seeds.exs"]
]

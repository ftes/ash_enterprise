defmodule Mix.Tasks.AshEnterprise.Journeys.Operated.Prepare do
  @shortdoc "Create, or complete, the tenant operated journey runs act in, and the runner's credentials"

  @moduledoc """
  Prepares the operated tenant (`AshEnterprise.Journeys.OperatedTenant`, the organization
  `journeys`) on a deployment we operate, and writes the runner's credentials:

      mix ash_enterprise.journeys.operated.prepare --credentials PATH

  It creates what is missing, in that tenant only, and changes nothing that is there:

    * the organization and its administrator persona;
    * each member the evidence journeys' worlds bind (the leaver among them);
    * each pack those worlds name, installed as drafts, and the recipe runner's role for
      it. Publishing the drafts is a person's act, done in the app as that tenant's
      administrator; until then a journey that expects a process task fails;
    * an API key for the administrator persona, when none it has is live for more than
      #{AshEnterprise.Journeys.OperatedTenant.rotation_days()} more days.

  The key and every persona's password are written to `PATH` (mode 0600), the only copy,
  and never printed. Running it twice changes nothing the second time, and rewrites the
  file only when what it holds changed. A tenant that exists without its file is refused:
  restore the file rather than mint passwords nobody asked for.

  It prints what it created, one line each, or that nothing was missing.
  """

  use Mix.Task

  alias AshEnterprise.Journeys.OperatedTenant
  alias AshEnterprise.Mix.Helpers

  @requirements ["app.config"]

  @impl Mix.Task
  def run(args) do
    {opts, _rest, _invalid} = OptionParser.parse(args, strict: [credentials: :string])

    path =
      opts[:credentials] ||
        Mix.raise("name the credentials file: --credentials PATH (written mode 0600)")

    # The repo, and Oban for inserting what the writes enqueue only: no queues, no
    # endpoint (iron law #23). The application's own nodes run what is enqueued.
    Helpers.boot_repo()
    Helpers.boot_oban_inserts()

    %{organization: organization, changed: changed} = OperatedTenant.prepare!(path)

    case changed do
      [] ->
        Mix.shell().info(
          "#{organization.unique_name}: nothing was missing; the credentials are in #{path}"
        )

      changed ->
        Mix.shell().info(
          "#{organization.unique_name}: created\n" <>
            Enum.map_join(changed, "\n", &("  " <> &1)) <>
            "\nThe credentials are in #{path} (mode 0600). Publish the drafts as the " <>
            "tenant's administrator before the first run."
        )
    end
  end
end

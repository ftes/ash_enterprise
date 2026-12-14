defmodule Mix.Tasks.AshEnterprise.Explore.Labels do
  @shortdoc "Write priv/gettext/explore.pot, the labels the Explore page composes"

  @moduledoc """
  Writes `priv/gettext/explore.pot`: the types, areas, columns and choices the Explore page
  shows (`AshEnterprise.Explore.Labels.messages/0`) that no declared surface has in
  `a2ui_metadata.pot`.

      mix ash_enterprise.explore.labels           # rewrite the file
      mix ash_enterprise.explore.labels --check   # fail if the file is out of date
      mix gettext.merge priv/gettext --locale fr

  Run it when a resource is added, or gains a column or a choice, and fill in the empty
  French messages it merges. Until then the new label reads in English, so `--check` runs
  in CI, `scripts/pre-ci` and `check`.

  The application is compiled and loaded, not started, and no data is read.
  """

  use Mix.Task

  alias AshA2ui.Gettext.Metadata
  alias AshEnterprise.Explore.Labels

  @path "priv/gettext/explore.pot"

  @impl Mix.Task
  def run(argv) do
    {opts, _rest} = OptionParser.parse!(argv, strict: [check: :boolean])
    Mix.Task.run("app.config")
    Application.load(:ash_enterprise)

    messages = Labels.messages()
    content = Metadata.pot(messages, Labels.domain())

    if opts[:check] do
      check!(content)
    else
      File.write!(@path, content)
      Mix.shell().info("#{@path}: #{map_size(messages)} message(s)")
    end
  end

  defp check!(content) do
    if File.read(@path) != {:ok, content} do
      Mix.raise(
        "#{@path} is out of date. Run `mix ash_enterprise.explore.labels`, then " <>
          "`mix gettext.merge priv/gettext --locale fr`, translate what it added, and commit."
      )
    end

    Mix.shell().info("#{@path} is current.")
  end
end

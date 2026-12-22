defmodule AshEnterprise.Mdm.MatchWords do
  @moduledoc """
  The words `AshMdm.Match.Describe` uses here: what each compared field is
  called, and every sentence in the reader's language.

  The sentences are the package's (`AshMdm.Match.Describe.templates/0`), read at
  compile time into the `match_rules` catalog, so a sentence the package adds
  shows up as a message to translate.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshMdm.Match.Describe

  @doc "The words for each field a rule may compare."
  @spec labels() :: %{String.t() => String.t()}
  def labels do
    %{
      "name" => dgettext("match_rules", "name"),
      "email" => dgettext("match_rules", "email"),
      "email_domain" => dgettext("match_rules", "email domain"),
      "co_occurrence" => dgettext("match_rules", "meeting or conversation")
    }
  end

  @doc "One sentence or phrase, translated."
  @spec translate(atom(), map(), String.t()) :: String.t()
  for {key, template} <- Enum.sort(Describe.templates()) do
    def translate(unquote(key), bindings, _english),
      do: dgettext("match_rules", unquote(template), bindings)
  end
end

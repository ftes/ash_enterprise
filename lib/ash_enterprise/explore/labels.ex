defmodule AshEnterprise.Explore.Labels do
  @moduledoc """
  The words of the Explore page and of a record's page (`AshEnterprise.RecordPage`), in the
  reader's language.

  A type's page is composed from the resource, so no surface module declares its labels and
  `mix ash_a2ui.gettext.extract_metadata` does not see them. They have a Gettext domain of
  their own, `explore`, whose template `mix ash_enterprise.explore.labels` writes from the
  build (`messages/0`): the types, their areas, their columns and their choices. A label
  another surface already shows is looked up where that surface has it, in `a2ui_metadata`,
  so one word has one translation.

  A label with no translation reads in English.
  """

  alias Ash.Resource.Info
  alias AshA2ui.{Label, TypeMapper}
  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.{Columns, Page}
  alias AshEnterprise.RecordPage
  alias AshEnterpriseWeb.Gettext, as: Backend
  alias AshOntology.Overlay

  @domain "explore"
  @metadata "a2ui_metadata"

  # Names the module does not spell the way a person reads them.
  @areas %{
    "AI" => "AI",
    "Bpmn" => "Processes",
    "Mdm" => "Master data",
    "Process" => "Process operations",
    "SystemOne" => "Judgments"
  }

  @doc "The Gettext domain of the labels only this page shows."
  @spec domain() :: String.t()
  def domain, do: @domain

  @doc """
  `actor` with the language its page is read in, for a read that answers with words
  (`AshEnterprise.Explore.Type`): the page is built in a task, which has no Gettext locale
  of its own.
  """
  @spec put_locale(Ash.Resource.record() | nil, String.t() | nil) :: Ash.Resource.record() | nil
  def put_locale(%{__metadata__: _} = actor, locale) when is_binary(locale),
    do: Ash.Resource.put_metadata(actor, :explore_locale, locale)

  def put_locale(actor, _locale), do: actor

  @doc "The language `actor` reads in: the one given by `put_locale/2`, else the process's."
  @spec locale(term()) :: String.t()
  def locale(%{__metadata__: %{explore_locale: locale}}) when is_binary(locale), do: locale
  def locale(_actor), do: Gettext.get_locale(Backend)

  @doc "What a person calls `resource`, in `locale`; `nil` is the process's Gettext locale."
  @spec type(Ash.Resource.t(), String.t() | nil) :: String.t()
  def type(resource, locale), do: say(type_name(resource), nil, locale)

  @doc """
  The English name of `resource`. A type that another type of the build shares its name with
  says which part it belongs to: "Definition (Processes)" beside "Definition (Decisions)". A
  façade over another system's table (`AshStrangler`) is the one that says so when it shares
  its name with a type of this application: "User (Legacy)" beside "User".
  """
  @spec type_name(Ash.Resource.t()) :: String.t()
  def type_name(resource) do
    name = Label.resource_name(resource)

    if shared?(resource),
      do: "#{name} (#{resource |> Info.domain() |> area_name()})",
      else: name
  end

  defp facade?(resource),
    do:
      Enum.any?([AshStrangler.Resource, AshStrangler.Facade], &(&1 in Spark.extensions(resource)))

  # A façade says its part beside any type of its name; a type of this application's own, only
  # beside another type a person reads (`AshEnterprise.Explore.all/0`), not a lookup or a façade.
  defp shared?(resource) do
    last = "." <> (resource |> Module.split() |> List.last())

    others =
      if facade?(resource),
        do: Enum.map(Overlay.resources(), & &1.module),
        else: for(%{key: key, resource: other} <- Explore.all(), not facade?(other), do: key)

    Enum.any?(others, &(&1 != inspect(resource) and String.ends_with?(&1, last)))
  end

  @doc "What a person calls the field `name`, in `locale`."
  @spec field(atom(), String.t()) :: String.t()
  def field(name, locale), do: name |> Columns.label() |> say(nil, locale)

  @doc """
  The parts of a name that there are, joined by `between`: one that is empty, missing or
  hidden from the reader (`Ash.ForbiddenField`) is left out, and with none there is no name.
  """
  @spec joined([term()], String.t()) :: String.t() | nil
  def joined(parts, between) do
    case for(part when is_binary(part) <- parts, part = String.trim(part), part != "", do: part) do
      [] -> nil
      parts -> Enum.join(parts, between)
    end
  end

  @doc "What a person calls one of a column's choices: its `label`, in its own context."
  @spec choice(String.t(), String.t() | nil, String.t()) :: String.t()
  def choice(label, context, locale), do: say(label, context, locale)

  @doc "What a person calls the part of the application `domain` is, in `locale`."
  @spec area(module(), String.t()) :: String.t()
  def area(domain, locale), do: domain |> area_name() |> say(nil, locale)

  defp area_name(domain) do
    last = domain |> Module.split() |> List.last()
    Map.get_lazy(@areas, last, fn -> last |> Macro.underscore() |> Label.humanize() end)
  end

  @doc """
  The page's `:gettext_fn` (`AshA2ui.L10n`): a library string in its own domain, a label in
  `a2ui_metadata` and then in `explore`.
  """
  @spec translate(String.t(), keyword(), String.t() | nil, keyword()) :: String.t() | nil
  def translate(msgid, bindings, locale, meta) do
    locale = locale || Gettext.get_locale(Backend)
    bindings = Map.new(bindings)

    case meta[:plural] do
      nil ->
        meta[:domain]
        |> domains()
        |> first(msgid, &Backend.lgettext(locale, &1, meta[:context], msgid, bindings))

      plural ->
        {_found, text} =
          Backend.lngettext(
            locale,
            meta[:domain],
            meta[:context],
            msgid,
            plural,
            meta[:count],
            Map.put(bindings, :count, meta[:count])
          )

        text
    end
  end

  @doc """
  Every label only this page shows, as `{msgctxt, msgid}` keys with what shows it: what
  `mix ash_enterprise.explore.labels` writes to `priv/gettext/explore.pot`.
  """
  @spec messages() :: %{AshA2ui.Gettext.Metadata.key() => [String.t()]}
  def messages do
    elsewhere = declared_elsewhere()

    of_the_page =
      for page <- [Page, RecordPage.Page],
          label <- page.labels(),
          do: {{nil, label}, inspect(page)}

    of_the_types =
      for %{resource: resource, domain: domain} <- Explore.all(),
          key <- [{nil, area_name(domain)} | labels(resource)],
          do: {key, inspect(resource)}

    (of_the_page ++ of_the_types)
    |> Enum.reject(fn {key, _shown_by} -> key in elsewhere end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {key, shown_by} -> {key, Enum.uniq(shown_by)} end)
  end

  defp labels(resource) do
    columns = RecordPage.Page.columns(resource)
    %{one: one, many: many} = RecordPage.Page.relationships(resource)
    choices = for %{kind: :choice, name: name} <- columns, do: name

    [{nil, type_name(resource)}] ++
      for(%{name: name} <- columns, do: {nil, Columns.label(name)}) ++
      for(%{name: name} <- one ++ many, do: {nil, Columns.label(name)}) ++
      for name <- choices,
          {_value, label} <- TypeMapper.choices(resource, name),
          do: {TypeMapper.choice_context(resource, name), label}
  end

  defp declared_elsewhere do
    {:ok, modules} = :application.get_key(:ash_enterprise, :modules)
    _loaded = Enum.each(modules, &Code.ensure_loaded/1)

    :ash_enterprise
    |> AshA2ui.Gettext.Metadata.surfaces()
    |> AshA2ui.Gettext.Metadata.messages()
    |> Map.keys()
    |> MapSet.new()
  end

  defp domains(@metadata), do: [@metadata, @domain]
  defp domains(domain), do: [domain]

  defp say(msgid, context, locale),
    do: translate(msgid, [], locale, domain: @metadata, context: context)

  # `{:ok, text}` is a translation; `{:default, text}` is the msgid, or what the backend
  # makes of a missing one.
  defp first(domains, msgid, lookup) do
    Enum.reduce_while(domains, msgid, fn domain, _text ->
      case lookup.(domain) do
        {:ok, text} -> {:halt, text}
        {_missing, text} -> {:cont, text}
      end
    end)
  end
end

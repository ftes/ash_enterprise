defmodule AshEnterprise.RecordPage.Acts do
  @moduledoc """
  What the reader may do to a record on its page (`AshEnterprise.RecordPage`): the actions its
  own pages offer on its row, as those pages declare them.

  An action is here when

    * a page about the record's type that is open to the reader offers it on a row, and that
      list holds this record for them;
    * its policies let the reader run it on this record. One they may not run is absent;
    * a composed page can carry all that its own page says of it.

  The last holds for all of them or for none. An action that its page draws in red, asks about
  first or gives options by row cannot be said here yet (GAP: lukegalea/ash_a2ui#324). To
  offer *Approve* where *Reject* is left out would lean on the person who decides, so then the
  page offers neither, and the link to the record's own page leads to both.
  """

  require Ash.Query

  alias Ash.Resource.Info
  alias AshA2ui.Dynamic.Importer
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces

  @typedoc "The names of the actions, and what the page's spec says of them."
  @type t :: %{names: [String.t()], actions: [map()], fields: [map()]}

  @none %{names: [], actions: [], fields: []}

  @doc "What `actor` may do to the opened record, or nothing."
  @spec for_reader(AshEnterprise.RecordPage.opened(), term()) :: t()
  def for_reader(%{resource: resource, record: record}, actor) do
    offered =
      for surface <- Surfaces.all(),
          surface.resource == resource and not is_nil(surface.ui),
          Surfaces.admits?(surface, record) and Surfaces.open?(surface, actor),
          act <- of_page(surface.ui),
          allowed = allowed(act, resource, record, actor),
          allowed != :no,
          listed?(act, resource, record, actor),
          do: %{act | whole?: act.whole? and allowed == :yes}

    offered = Enum.uniq_by(offered, & &1.name)

    if Enum.all?(offered, & &1.whole?),
      do: %{
        names: Enum.map(offered, & &1.name),
        actions: Enum.map(offered, & &1.spec),
        fields: offered |> Enum.flat_map(& &1.fields) |> Enum.uniq_by(& &1["name"])
      },
      else: @none
  end

  # The actions a page offers on the rows of its own type, with the library's word on what of
  # each a spec cannot carry. A page is compiled, so this is the same until the next build.
  defp of_page(ui) do
    key = {__MODULE__, ui, ui.module_info(:md5)}

    with nil <- :persistent_term.get(key, nil) do
      acts = import_page(ui)
      :persistent_term.put(key, acts)
      acts
    end
  end

  defp import_page(ui) do
    {:ok, spec, rejections} = Importer.import(ui)
    settings = ui |> AshA2ui.Info.action_settings() |> Enum.with_index()
    actions = Map.new(spec["actions"] || [], &{&1["name"], &1})
    target = AshA2ui.Info.resource!(ui)

    for %{name: :table} = table <- AshA2ui.Info.components(ui),
        table.resource in [nil, target],
        name <- table.row_actions || [] do
      act = Map.get(actions, Atom.to_string(name), %{"name" => Atom.to_string(name)})
      prompts = act["prompt_fields"] || []

      %{
        name: Atom.to_string(name),
        action: name,
        read: table.read_action,
        # Where it refreshes is said of the tables of its own page.
        spec: Map.delete(act, "refreshes"),
        fields: Enum.filter(spec["fields"] || [], &(&1["name"] in prompts)),
        whole?: not Map.has_key?(act, "via") and carried?(name, settings, rejections)
      }
    end
  end

  defp carried?(name, settings, rejections) do
    case Enum.find(settings, fn {setting, _index} -> setting.name == name end) do
      nil ->
        true

      {_setting, index} ->
        path = "actions[#{index}]"

        not Enum.any?(
          rejections,
          &(&1.path == path or
              (String.starts_with?(&1.path, path <> ".") and &1.feature != "refreshes"))
        )
    end
  end

  # The policy of a generic action asks for a read and no more (`AshPlatform`'s access
  # rights), and the action refuses when it runs. So it is asked who it would serve
  # (`may?/4` of what it runs). One that cannot say is not drawn as if they may.
  defp allowed(%{action: name}, resource, record, actor) do
    tenant = ActorContext.tenant(actor)

    case Info.action(resource, name) do
      %{type: :action, run: {module, opts}} ->
        cond do
          not Ash.can?({resource, name, %{record_id: record.id}}, actor, tenant: tenant) -> :no
          not answers?(module) -> :unsaid
          module.may?(record, opts, actor, tenant) -> :yes
          true -> :no
        end

      %{} ->
        if Ash.can?({record, name}, actor, tenant: tenant, maybe_is: false), do: :yes, else: :no
    end
  end

  defp answers?(module),
    do: Code.ensure_loaded?(module) and function_exported?(module, :may?, 4)

  # A page can offer an action on some of the records only, by the read of its list.
  defp listed?(%{read: read}, resource, record, actor) do
    if read in [nil, Info.primary_action!(resource, :read).name] do
      true
    else
      resource
      |> Ash.Query.for_read(read, %{}, actor: actor, tenant: ActorContext.tenant(actor))
      |> Ash.Query.filter(id == ^record.id)
      |> Ash.exists?()
    end
  rescue
    _cannot_tell -> false
  end
end

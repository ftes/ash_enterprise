defmodule AshEnterprise.RecordPage.Acts do
  @moduledoc """
  What the reader may do to a record on its page (`AshEnterprise.RecordPage`): the actions its
  own pages offer on its row, as buttons of the page's header.

  An action is here when

    * a page about the record's type that is open to the reader offers it on a row, and that
      list holds this record for them;
    * its policies let the reader run it on this record. One they may not run is absent.

  What a button says and does (its label, its tone, what it will do, whether it asks first)
  is that page's word: the page's spec names the pages (`actions_from:` of
  `AshA2ui.Dynamic.resolve/2`) and says nothing of it.

  They are buttons of the page's header when each of them can be one: an update that does not
  ask first, ask for inputs, run something else or hide itself by a rule. Otherwise they are
  together on the record's row under the header, where all of that is carried. GAP: a header
  button runs only an update and cannot hide by `visible_when`, and a detail card has no
  actions (lukegalea/ash_a2ui#332).

  One whose own page cannot say who it would serve is not offered, and then none is: to offer
  *Approve* where *Reject* is left out would lean on the person who decides.
  """

  require Ash.Query

  alias Ash.Resource.Info
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces

  @typedoc "The actions, whether all are header buttons, and the pages that have the word on them."
  @type t :: %{names: [String.t()], header?: boolean(), from: [module()]}

  @none %{names: [], header?: true, from: []}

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
          do: %{act | unsaid?: allowed == :unsaid, ui: surface.ui}

    offered = Enum.uniq_by(offered, & &1.name)

    if Enum.any?(offered, & &1.unsaid?),
      do: @none,
      else: %{
        names: Enum.map(offered, & &1.name),
        header?: Enum.all?(offered, &(&1.button? and update?(resource, &1.action))),
        from: offered |> Enum.map(& &1.ui) |> Enum.uniq()
      }
  end

  # The actions a page offers on the rows of its own type, and whether each asks before it
  # acts. A page is compiled, so this is the same until the next build.
  defp of_page(ui) do
    key = {__MODULE__, ui, ui.module_info(:md5)}

    with nil <- :persistent_term.get(key, nil) do
      acts = acts(ui)
      :persistent_term.put(key, acts)
      acts
    end
  end

  defp acts(ui) do
    settings = Map.new(AshA2ui.Info.action_settings(ui), &{&1.name, &1})
    target = AshA2ui.Info.resource!(ui)

    for %{name: :table} = table <- AshA2ui.Info.components(ui),
        table.resource in [nil, target],
        name <- table.row_actions || [] do
      %{
        name: Atom.to_string(name),
        action: name,
        read: table.read_action,
        button?: button?(settings[name]),
        unsaid?: false,
        ui: ui
      }
    end
  end

  # A button of a page header carries none of these (`AshA2ui.Dynamic.HostActions`, and the
  # page layout's verifier for `visible_when`).
  defp button?(nil), do: true

  defp button?(setting) do
    said = [setting.confirm, setting.prompt_fields, setting.via, setting.visible_when]
    Enum.all?(said, &(&1 in [nil, []]))
  end

  defp update?(resource, name), do: match?(%{type: :update}, Info.action(resource, name))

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

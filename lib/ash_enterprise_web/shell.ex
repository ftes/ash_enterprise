defmodule AshEnterpriseWeb.Shell do
  @moduledoc """
  The web's command palette (ctrl+p) and surface launcher (ctrl+k): the
  host half of `AshA2ui.Shell.Component`, which the app layout mounts on
  every page (`AshEnterpriseWeb.Layouts.app/1`).

  ## The same lists as the terminal

  Amber and any other ACP client get their palette and launcher from this
  server, and so does the web, from the same functions:

    * **commands** — `AshEnterprise.Surfaces.candidate_actions/0`, pruned
      for the person by `AshAcp.AvailableActions.for_actor/3` exactly as ACP
      prunes the `available_commands_update` it sends;
    * **surfaces** — `AshEnterprise.Acp.ExtMethods.entries/2`, the
      `_ash/surfaces/list` entries, with the web's hand-written pages kept
      (`:web`): the agent, flights, lineage, audit, time travel.

  Both read the surfaces' doors and policies as the person, so neither the
  palette nor the launcher offers something they could not open. Each open
  checks the door again (`AshEnterprise.Surfaces.Records`), because a list
  read when the shell opened can be older than a role change.

  The lists are read when the shell first opens on a page, not on mount.

  ## Finding a record

  The launcher also looks the typed text up as a reference (a licence number, a person's
  email, a run id) in what `searchable/1` lists, reading as `search_opts/1` says: as the
  person, in their organization. Nothing they may not read is listed or mentioned. Choosing
  a record opens its deep link, which authorizes it again.

  ## How do I…

  On a surface, the palette leads with a "How do I…" group: the guides whose
  journey walks that surface, that the person may read and that an approved run
  proves now (`here/2`, `AshA2ui.Shell`'s `here` entries). A surface no proven
  journey walks has no such group. The layout passes the surface in the
  component's `context` (`context/2`); every callback takes the person from it.

  ## What each invocation does

  | Invocation | Web |
  |---|---|
  | open a surface | navigate to its page |
  | `/open <surface> <id>` | `/app/r/<surface>/<id>`, the deep link (re-authorized there) |
  | `/open <surface> <n>` | `/app/r/<surface>/row/<n>`, the `n`th row as the person reads it |
  | a command that names a surface (`/calendar`, `/approvals`) | that surface's page |
  | `/help` | the launcher page, which lists everything |
  | any other command, or a command with words after it (`/approve 2`, `/calendar week`) | the agent, as a prompt |
  | a "Show me" line of the "How do I…" group | its guide's tour of the open surface (`AshEnterpriseWeb.Tour`) |
  | a typed line | the agent at `/app/agent`, as a prompt |

  A prompt travels as an `AshEnterpriseWeb.AssistantHandoff` token: the
  person's words never sit in the URL in the clear, and only they can ask
  it. The agent asks before it changes anything, so a verb such as
  `/approve` reaches a decision only through its confirmation.
  """

  @behaviour AshA2ui.Shell.Host

  use AshEnterpriseWeb, :verified_routes

  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Acp.ExtMethods
  alias AshEnterprise.Guides
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.{Records, Surface}
  alias AshEnterpriseWeb.AssistantHandoff
  alias AshEnterpriseWeb.Tour
  alias Phoenix.LiveView

  @impl true
  def entries(nil), do: %{commands: [], surfaces: []}

  def entries(%{actor: actor, surface: surface} = context) when not is_struct(context),
    do: actor |> entries() |> Map.merge(here(actor, surface))

  def entries(actor), do: %{commands: commands(actor), surfaces: surfaces(actor)}

  @doc """
  The palette's context for the page: the person, and the registry key of the
  surface they are on (`nil` on a page that is not one). The app layout passes it as
  the component's `context`, so each surface reads its own "How do I…" group.
  """
  @spec context(term(), AshEnterprise.Surfaces.Surface.t() | nil) :: map() | nil
  def context(nil, _surface), do: nil
  def context(actor, surface), do: %{actor: actor, surface: surface && surface.key}

  @doc """
  The "How do I…" group for `surface`: the guides `actor` may read whose journey
  walks it and that an approved run proves now (`AshEnterprise.Guides.for_surface/3`),
  titled in the person's locale, each followed by "Show me" when it has a tour of the
  surface (`AshEnterpriseWeb.Tour`). Absent, not empty, when there are none.
  """
  @spec here(term(), atom() | nil) :: %{optional(:here) => map()}
  def here(_actor, nil), do: %{}

  def here(actor, surface) do
    locale = Gettext.get_locale(AshEnterpriseWeb.Gettext)

    case Guides.for_surface(surface, locale, actor) do
      [] ->
        %{}

      offers ->
        groups = Map.new(Surfaces.groups(), &{&1.key, &1.label})

        # `_ash/surfaces/list`'s shape (`ExtMethods.entries/2`), titled in the locale.
        guides =
          for %{surface: entry, title: title, goal: goal} <- offers do
            %{
              "id" => Atom.to_string(entry.key),
              "title" => title,
              "description" => goal,
              "group" => Surfaces.translate(groups[entry.group])
            }
          end

        # "Show me" follows its guide, for each one that has a tour of this surface.
        shown =
          for %{surface: entry, title: title, goal: goal} <- offers,
              {:ok, _tour} <- [Guides.tour(entry.journey, surface, locale, actor)] do
            guide = Atom.to_string(elem(entry.journey, 1))

            %{
              "id" => "show_" <> guide,
              "action" => %{"name" => "tour", "params" => %{"guide" => guide}},
              "title" => gettext("Show me: %{title}", title: title),
              "description" => goal,
              "group" => Surfaces.translate(groups[entry.group])
            }
          end

        %{here: %{title: gettext("How do I…"), surfaces: guides ++ shown}}
    end
  end

  @doc "The palette's commands for `actor`: ACP's, pruned the way ACP prunes them."
  @spec commands(term()) :: [map()]
  def commands(nil), do: []

  def commands(actor) do
    AshAcp.AvailableActions.for_actor(actor, Surfaces.candidate_actions(),
      tenant: ActorContext.tenant(actor)
    )
  end

  @doc """
  The launcher's surfaces for `actor`: `_ash/surfaces/list`'s, with the web's own pages, in
  the person's locale as `/app` is.
  """
  @spec surfaces(term()) :: [map()]
  def surfaces(actor) do
    for entry <- ExtMethods.entries(actor, :web),
        do: Map.new(entry, &translated/1)
  end

  defp translated({key, text}) when key in ["title", "description", "group"],
    do: {key, Surfaces.translate(text)}

  defp translated(field), do: field

  @doc "What `actor` may search by a business reference or a run id (`AshEnterprise.Surfaces.Search`)."
  @impl true
  def searchable(nil), do: []

  def searchable(%{actor: actor} = context) when not is_struct(context),
    do: searchable(actor)

  def searchable(actor) do
    for %{surface: surface} = entry <- Surfaces.Search.entries(actor),
        do: Map.put(entry, :title, Surfaces.translate(surface.label))
  end

  @doc "As whom the launcher looks records up: the person, in their organization."
  @impl true
  def search_opts(nil), do: nil

  def search_opts(%{actor: actor} = context) when not is_struct(context),
    do: search_opts(actor)

  def search_opts(actor), do: [actor: actor, tenant: ActorContext.tenant(actor)]

  @impl true
  def invoke({:action, "tour", %{"guide" => id}}, %{actor: actor, surface: surface}, socket)
      when surface != nil,
      do: {:ok, Tour.play(socket, id, surface, actor)}

  def invoke(invocation, %{actor: actor} = context, socket) when not is_struct(context),
    do: invoke(invocation, actor, socket)

  def invoke({:open_surface, %{"id" => id}, target}, actor, socket) do
    with {:ok, surface} <- Records.surface_for(id, actor),
         true <- Surfaces.readable?(surface, actor) do
      {:ok, open(socket, surface, target)}
    else
      {:error, error} -> {:error, Records.message(error)}
      false -> {:error, "That surface is not open to you."}
    end
  end

  def invoke({:command, %{"name" => "help"}, []}, _actor, socket),
    do: {:ok, LiveView.push_navigate(socket, to: ~p"/app")}

  def invoke({:command, %{"name" => name}, args}, actor, socket) do
    case {Surfaces.match_command(name), args} do
      {{%Surface{key: key}, ""}, []} ->
        invoke({:open_surface, %{"id" => to_string(key)}, nil}, actor, socket)

      _verb_or_words ->
        invoke({:prompt, Enum.join([name | args], " ")}, actor, socket)
    end
  end

  def invoke({:prompt, text}, actor, socket) do
    {:ok,
     LiveView.push_navigate(socket,
       to: ~p"/app/agent?#{[ask: AssistantHandoff.token(actor, text)]}"
     )}
  end

  # The launcher is the component's own mode; nothing to do here.
  def invoke(:launcher, _actor, socket), do: {:ok, socket}

  # A page in another live_session is a full navigation either way;
  # push_navigate falls back to one. The deep links are controller
  # redirects, so those are plain redirects.
  defp open(socket, surface, nil), do: LiveView.push_navigate(socket, to: surface.path)

  defp open(socket, surface, {:record, id}),
    do: LiveView.redirect(socket, to: ~p"/app/r/#{surface.key}/#{id}")

  defp open(socket, surface, {:nth, n}),
    do: LiveView.redirect(socket, to: ~p"/app/r/#{surface.key}/row/#{n}")
end

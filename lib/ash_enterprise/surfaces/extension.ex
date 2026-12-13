defmodule AshEnterprise.Surfaces.Extension do
  @moduledoc """
  How an application built on this one adds surfaces, groups, menus, doors and a
  skin without editing the registry (ADR 0088).

  Write a module with this behaviour and name it in configuration:

      config :ash_enterprise, :surface_extensions, [MyApp.Field.Extension]

      defmodule MyApp.Field.Extension do
        @behaviour AshEnterprise.Surfaces.Extension

        alias AshEnterprise.Security.ActorContext
        alias AshEnterprise.Surfaces.Surface

        @impl true
        def surfaces do
          [
            # No `live`: the page is generated from the UI module.
            %Surface{
              key: :field_visits,
              audience: [:member],
              label: "Visits",
              blurb: "The visits planned for this week.",
              group: :field,
              order: 10,
              path: "/field/visits",
              ui: MyApp.Field.VisitUI,
              resource: MyApp.Field.Visit,
              door: :field_lead,
              flag: "field.visits",
              acp: %{command: "field visits"}
            },
            # A LiveView of your own.
            %Surface{
              key: :field_board,
              audience: [:operator],
              label: "Field board",
              blurb: "Who is where.",
              group: :field,
              order: 20,
              path: "/field/board",
              live: MyApp.Field.BoardLive
            }
          ]
        end

        @impl true
        def groups, do: [%{key: :field, label: "Field work", menu: :field, blurb: "Visits."}]

        @impl true
        def menus, do: [field: "Field"]

        @impl true
        def doors, do: [:field_lead]

        @impl true
        def open?(:field_lead, actor) do
          grant = ActorContext.grant(ActorContext.for_actor(actor), MyApp.Field.Visit, :write)
          grant.global? or MapSet.size(grant.business_unit_ids) > 0
        end

        @impl true
        def audience(:field_lead), do: "field leads"

        @impl true
        def skin, do: {"field", "light"}
      end

  `surfaces/0` and `groups/0` are required, the rest is optional. Everything derived
  from the registry follows: routes, menus, the launcher, both palettes and the ACP
  commands. The module must compile before the registry does, so it lives in this
  application or in a package it depends on, and its `surfaces/0` must not call
  `AshEnterprise.Surfaces`. A package that cannot see `AshEnterprise.Surfaces.Surface`
  when it compiles builds its entries with `struct!/2`.

  ## Routes

  There is no router to edit. Each surface's `path` is routed to its `live` (and
  `live_action`), in a live session of the extension's own that runs the hooks every
  surface page runs: the sign-in check, the locale, and the door. A page written by
  hand renders `<AshEnterpriseWeb.Layouts.app flash={@flash} page={@page}>`, as this
  application's own pages do. A path is literal, with no parameters: a page that shows
  one record keeps it in the query string, as the generated pages do
  (`?ctx[visit]=<id>`).

  ## Doors

  A surface names one of this application's doors (`AshEnterprise.Surfaces.Doors`) or
  one the extension lists in `doors/0`, which is asked of `open?/2`. Both transports,
  the web and ACP, ask through `AshEnterprise.Surfaces.open?/2`, and a door is closed
  unless something says it is open:

    * with no actor, it is closed and the extension is not asked;
    * it is open only when `open?/2` answers `true`. When the callback is missing, raises,
      throws, exits or answers something that is not a boolean, the door is closed and
      the failure is logged;
    * a door nobody declared is closed.

  `open?/2` reads the actor's precomputed context (`ActorContext.for_actor/1`) and
  never queries: it runs for every surface each time a menu is drawn.

  A door does not protect rows. Each resource's policies do that, whatever the door
  says. Because the grant on a few resources here is checked only at a door (the compliance
  records, ADR 0035), an extension's surface over a resource this application already
  shows also needs one of this application's own surfaces over it to be open to the
  person.

  `closed/1` answers `:no_route` for a door that should answer 404 instead of sending
  the person to the launcher.

  ## Flags

  A surface's `flag` must be on for the person as well as its door being open. It must
  be declared in `AshEnterprise.Flags.Catalogue`, or the registry does not compile.

  ## Skin

  `skin/0` names a skin and the theme its pages have before a person chooses one. The
  root layout then sets `data-skin` on `<html>`, on this extension's pages only, so the
  application's stylesheet can re-declare the tokens of `assets/css/neobrutalism.css`:

      :root[data-skin="field"][data-theme="light"] { --background: ...; }

  Entering or leaving the extension's pages is a full page load, because they are a
  live session of their own, so the attribute is never left behind. A person's own
  theme choice always wins over the default, and the default is never stored.

  ## What does not compile

  An extension adds; it never changes what is there. The registry refuses a surface
  key, path, LiveView, command, group, menu or door that this application or another
  extension already has, a surface placed in a group that is not the extension's own, a
  path or LiveView a route of this application serves, an undeclared flag, and a skin
  name that is not a short slug (`AshEnterprise.Surfaces.Extensions`).
  """

  alias AshEnterprise.Surfaces.Surface

  @typedoc "A group: where it folds in the menus (`menu`), its name and a sentence on it."
  @type group :: %{key: atom(), label: String.t(), menu: atom(), blurb: String.t()}

  @typedoc "A skin's name, and its theme until the person chooses one."
  @type skin :: {name :: String.t(), default_theme :: String.t()}

  @doc "The surfaces this extension adds, each in one of its own groups."
  @callback surfaces() :: [Surface.t()]

  @doc "The groups its surfaces sit in, after this application's own."
  @callback groups() :: [group()]

  @doc "Nav menus for its groups to fold into, beside this application's."
  @callback menus() :: keyword(String.t())

  @doc "The doors it answers for in `c:open?/2`."
  @callback doors() :: [atom()]

  @doc "Whether one of its doors is open for `actor`, who is never `nil`."
  @callback open?(door :: atom(), actor :: term()) :: boolean()

  @doc "Who one of its doors admits, as the end of a sentence (`\"… is for <audience>.\"`)."
  @callback audience(door :: atom()) :: String.t()

  @doc "What one of its doors does when closed: back to the launcher, or no route at all."
  @callback closed(door :: atom()) :: :redirect | :no_route

  @doc "The skin of its pages."
  @callback skin() :: skin()

  @optional_callbacks menus: 0, doors: 0, open?: 2, audience: 1, closed: 1, skin: 0
end

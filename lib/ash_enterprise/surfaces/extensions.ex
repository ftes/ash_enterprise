defmodule AshEnterprise.Surfaces.Extensions do
  @moduledoc """
  Reads the configured surface extensions (`AshEnterprise.Surfaces.Extension`) into the
  registry, at compile time, and refuses one that would change something already there.

      config :ash_enterprise, :surface_extensions, [MyApp.Field.Extension]

  Doors are an authority boundary, so an extension can only add. Whatever it declares
  that this application, or an extension named before it, already has is a compile
  error: a door, a surface key, a path, a LiveView, a command, a group or a menu. The
  router asks the same of its own routes (`refuse_served!/2`), because it serves pages
  the registry does not list.

  `declared/0` is a macro so that the modules it reads are compile-time dependencies of
  the registry: editing an extension, or the configuration, recompiles what was derived
  from it.
  """

  alias AshEnterprise.Surfaces.{Extension, Surface}

  # The first words of the ACP verbs (`AshEnterprise.Acp.Commands`), which are matched
  # after the surfaces' commands: a surface command that starts with one would take it.
  @verbs ~w(open help ? commands brief compose approve reject ask answer retry cancel
            reconcile publish release grant sync todo done)

  @themes ~w(light dark)

  @typedoc "One extension's declarations, with the optional ones filled in."
  @type t :: %{
          module: module(),
          surfaces: [Surface.t()],
          groups: [Extension.group()],
          menus: keyword(String.t()),
          doors: [atom()],
          skin: %{name: String.t(), theme: String.t()} | nil
        }

  @doc "The configured extensions, read (`read!/1`) while the calling module compiles."
  defmacro declared do
    modules = Application.compile_env(__CALLER__, :ash_enterprise, :surface_extensions, [])

    for module <- modules do
      quote do
        # The remote call makes the extension a compile-time dependency of the caller.
        unquote(__MODULE__).read!(unquote(module).__info__(:module))
      end
    end
  end

  @doc "The first words of the ACP verbs, which no extension's command may start with."
  @spec verbs() :: [String.t()]
  def verbs, do: @verbs

  @doc "What `module` declares. Raises when it is not an extension or a declaration is malformed."
  @spec read!(module()) :: t()
  def read!(module) do
    Code.ensure_compiled!(module)

    for {callback, 0} = required <- [surfaces: 0, groups: 0],
        not function_exported?(module, callback, 0),
        do: refuse!(module, "does not define #{format(required)}")

    surfaces = module.surfaces()

    for surface <- surfaces, not is_struct(surface, Surface) do
      refuse!(module, "surfaces/0 returned #{inspect(surface)}, not a #{inspect(Surface)}")
    end

    %{
      module: module,
      surfaces: surfaces,
      groups: module.groups(),
      menus: optional(module, :menus, []),
      doors: optional(module, :doors, []),
      skin: skin!(module, optional(module, :skin, nil))
    }
  end

  defp optional(module, callback, default) do
    if function_exported?(module, callback, 0), do: apply(module, callback, []), else: default
  end

  defp skin!(_module, nil), do: nil

  defp skin!(module, {name, theme}) when is_binary(name) and theme in @themes do
    # It becomes an attribute of <html> and a selector in a stylesheet.
    if name =~ ~r/\A[a-z][a-z0-9-]{0,31}\z/,
      do: %{name: name, theme: theme},
      else: refuse!(module, "names the skin #{inspect(name)}; use a short lower-case slug")
  end

  defp skin!(module, other) do
    refuse!(
      module,
      "skin/0 returned #{inspect(other)}, not {name, theme} with a theme of " <> or_list(@themes)
    )
  end

  @doc """
  Which extension answers for each door: `%{door => module}`. Raises for a door that is one
  of `built_in`, or that two extensions declare.
  """
  @spec door_owners!([t()], [atom()]) :: %{atom() => module()}
  def door_owners!(extensions, built_in) do
    for %{module: module, doors: doors} <- extensions, door <- doors, reduce: %{} do
      owners ->
        cond do
          not is_atom(door) or door in [nil, true, false] ->
            refuse!(module, "declares #{inspect(door)} as a door; a door is an atom")

          door in built_in ->
            refuse!(
              module,
              "declares the door #{inspect(door)}, which is one of this application's"
            )

          is_map_key(owners, door) ->
            refuse!(
              module,
              "declares the door #{inspect(door)}, which #{inspect(owners[door])} declares"
            )

          true ->
            Map.put(owners, door, module)
        end
    end
  end

  @doc """
  Raises unless `extensions` only add to `built_in`: `%{surfaces:, groups:, menus:}` as the
  registry holds them (each surface with its page named), with the declared `flags`.
  """
  @spec validate!([t()], map()) :: :ok
  def validate!(extensions, built_in) do
    for extension <- extensions, reduce: built_in do
      taken -> add!(extension, taken, built_in.flags)
    end

    :ok
  end

  defp add!(%{module: module} = extension, taken, flags) do
    menus = taken.menus ++ extension.menus
    refuse_repeats!(module, "menu", Keyword.keys(taken.menus), Keyword.keys(extension.menus))

    for group <- extension.groups, do: refuse_group!(module, group, menus)

    own_groups = Enum.map(extension.groups, & &1.key)
    refuse_repeats!(module, "group", Enum.map(taken.groups, & &1.key), own_groups)

    surfaces = extension.surfaces
    refuse_repeats!(module, "surface", names(taken.surfaces), names(surfaces))

    refuse_repeats!(
      module,
      "path",
      Enum.map(taken.surfaces, & &1.path),
      Enum.map(surfaces, & &1.path)
    )

    refuse_pages!(module, taken.surfaces, surfaces)
    refuse_commands!(module, words(taken.surfaces), words(surfaces))

    for surface <- surfaces, do: refuse_surface!(module, surface, own_groups, flags)

    %{
      taken
      | menus: menus,
        groups: taken.groups ++ extension.groups,
        surfaces: taken.surfaces ++ surfaces
    }
  end

  defp refuse_group!(module, %{key: key, label: _, menu: menu, blurb: _}, menus) do
    refuse_if(
      not Keyword.has_key?(menus, menu),
      module,
      "puts the group #{inspect(key)} in #{inspect(menu)}, which is no menu"
    )
  end

  defp refuse_group!(module, group, _menus) do
    refuse!(
      module,
      "declares the group #{inspect(group)}, which lacks a key, label, menu or blurb"
    )
  end

  defp refuse_surface!(module, %Surface{} = surface, own_groups, flags) do
    %Surface{group: group, path: path, flag: flag} = surface

    for {refused?, problem} <- [
          {group not in own_groups,
           "is in the group #{inspect(group)}; an extension's surfaces sit in its own groups"},
          {not literal?(path),
           "has the path #{inspect(path)}; use a literal path such as /field/visits"},
          {flag != nil and flag not in flags,
           "is behind the flag #{inspect(flag)}, which AshEnterprise.Flags.Catalogue does not declare"},
          {surface.journey != nil,
           "names a journey; a guide is derived from an approved journey, never declared"},
          {surface.ui != nil and surface.resource == nil,
           "has a UI and no resource; name the resource the UI is over"},
          {surface.acp[:verbs] != nil,
           "declares ACP verbs; an extension's surface opens by its command and acts on its page"}
        ] do
      refuse_if(refused?, module, "the surface #{inspect(surface.key)} #{problem}")
    end
  end

  defp literal?(path), do: is_binary(path) and path =~ ~r"\A(/[a-z0-9][a-z0-9_-]*)+\z"

  # Surfaces are also found by a name somebody typed, in which case and separators do not count.
  defp names(surfaces),
    do: Enum.map(surfaces, &(&1.key |> Atom.to_string() |> String.downcase()))

  # A page is found by its LiveView, so one LiveView serves one surface, or several
  # of the same extension told apart by their live action.
  defp refuse_pages!(module, taken, surfaces) do
    refuse_repeats!(
      module,
      "LiveView",
      Enum.map(taken, & &1.live),
      surfaces |> Enum.map(& &1.live) |> Enum.uniq()
    )

    for {live, [_, _ | _] = shared} <- Enum.group_by(surfaces, & &1.live, & &1.live_action),
        nil in shared or Enum.uniq(shared) != shared do
      refuse!(
        module,
        "serves several surfaces with #{inspect(live)} and no live_action to tell them apart"
      )
    end
  end

  defp words(surfaces) do
    for %Surface{acp: %{command: command} = acp} <- surfaces,
        word <- [command | Map.get(acp, :aliases, [])],
        do: String.downcase(word)
  end

  # The longest command a prompt starts with wins, so a command that continues
  # another one ("calendar week") would take prompts meant for it.
  defp refuse_commands!(module, taken, words) do
    refuse_repeats!(module, "command", taken, words)

    for word <- words do
      refuse_if(
        hd(String.split(word, " ")) in @verbs,
        module,
        "declares the command #{inspect(word)}, which starts with an ACP verb"
      )

      continued = Enum.find(taken, &String.starts_with?(word, &1 <> " "))

      refuse_if(
        continued != nil,
        module,
        "declares the command #{inspect(word)}, which the command #{inspect(continued)} already answers"
      )
    end
  end

  defp refuse_repeats!(module, what, taken, added) do
    case Enum.find(added, &(&1 in taken)) || List.first(added -- Enum.uniq(added)) do
      nil ->
        :ok

      repeated ->
        refuse!(module, "declares the #{what} #{inspect(repeated)}, which is already there")
    end
  end

  @doc """
  Raises when a route of this application already serves the path or the LiveView of one of
  the `extensions`' surfaces (`AshEnterprise.Surfaces.extensions/0`). `routes` is the
  router's whole table (`Phoenix.Router.routes/1`).
  """
  @spec refuse_served!([{module(), [Surface.t()]}], [map()]) :: :ok
  def refuse_served!(extensions, routes) do
    modules = Enum.map(extensions, &elem(&1, 0))
    # The extensions' own routes sit in live sessions named after them.
    built_in =
      for route <- routes,
          {live, session} = live_view(route),
          session not in modules,
          do: {route, live}

    for {module, surfaces} <- extensions, surface <- surfaces, {route, live} <- built_in do
      refuse_if(
        serves?(route, surface.path),
        module,
        "the surface #{inspect(surface.key)} is at #{surface.path}, which the route #{route.path} serves"
      )

      refuse_if(
        live == surface.live,
        module,
        "the surface #{inspect(surface.key)} is #{inspect(live)}, which the route #{route.path} serves"
      )
    end

    :ok
  end

  defp live_view(%{metadata: %{phoenix_live_view: {live, _action, _opts, %{name: session}}}}),
    do: {live, session}

  defp live_view(_route), do: {nil, nil}

  # A page is fetched with GET; `:*` is a forward (a whole subtree) or `match :*`.
  defp serves?(%{verb: :*, path: path}, address),
    do: covers?(segments(path) ++ ["*rest"], segments(address))

  defp serves?(%{verb: :get, path: path}, address), do: covers?(segments(path), segments(address))
  defp serves?(_route, _address), do: false

  defp covers?(["*" <> _name], _rest), do: true
  defp covers?([":" <> _name | route], [_segment | address]), do: covers?(route, address)
  defp covers?([segment | route], [segment | address]), do: covers?(route, address)
  defp covers?([], []), do: true
  defp covers?(_route, _address), do: false

  defp segments(path), do: String.split(path, "/", trim: true)

  defp format({callback, arity}), do: "#{callback}/#{arity}"
  defp or_list(words), do: Enum.map_join(words, " or ", &inspect/1)

  defp refuse_if(true, module, problem), do: refuse!(module, problem)
  defp refuse_if(false, _module, _problem), do: :ok

  @spec refuse!(module(), String.t()) :: no_return()
  defp refuse!(module, problem),
    do: raise(ArgumentError, "the surface extension #{inspect(module)}: #{problem}")
end

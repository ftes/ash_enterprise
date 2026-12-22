defmodule AshEnterprise.Surfaces.ActionName do
  @moduledoc """
  What a person calls an action, in their language: one place, so that every page names the
  same act the same way.

    1. A page of this application that offers the action declares its words (an `action`
       entity's `label` in its `a2ui` block, such as *Ask to activate*). Those win, in the
       translation every page of `ash_a2ui` uses (`a2ui_metadata`).
    2. Otherwise the action is named by what it declares it does (`effects`, ADR 0057), and
       what it does it to: *Proposal: Licence document*, with the type in the words the
       Explore pages use (`AshEnterprise.Explore.Labels`).
    3. An action that declares neither is a *Step: <type>*.

  An agent is named by the label its version declares (`AshAgent.Agent`'s `label`), in the
  translation of the `agents` domain, or by its key when it has none (`agent/3`).

  An agent asks for an action by its tool's name (`AshAgent.Run.Toolset.tool_name/2`), and a
  run's trace names it by its target (`"Resource.action"`). Both lead back to the action here.
  Only the actions that declare their effects can be asked for, so only those are looked up by
  tool name.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshAgent.Effects.Info, as: Effects
  alias AshAgent.Run.Toolset
  alias AshEnterprise.Explore.Labels
  alias AshEnterprise.Surfaces

  @doc "What a person calls `action` of `resource`, in `locale`."
  @spec say(module(), atom(), String.t()) :: String.t()
  def say(resource, action, locale) do
    Gettext.with_locale(AshEnterpriseWeb.Gettext, locale, fn ->
      case declared(resource, action) do
        nil -> derived(resource, action, locale)
        label -> Gettext.dgettext(AshEnterpriseWeb.Gettext, "a2ui_metadata", label)
      end
    end)
  end

  @doc """
  What a person calls an agent, in `locale`: `label`, its version's (`AshAgent.Agent`'s
  `label`), translated in the `agents` domain, or `key` when there is no label to show (the
  version declares none, or the reader may not read it).
  """
  @spec agent(String.t() | nil, String.t(), String.t()) :: String.t()
  def agent(label, key, locale)

  def agent(label, _key, locale) when is_binary(label) and label != "" do
    Gettext.with_locale(AshEnterpriseWeb.Gettext, locale, fn ->
      Gettext.dgettext(AshEnterpriseWeb.Gettext, "agents", label)
    end)
  end

  def agent(_no_label, key, _locale), do: key

  @doc """
  The action a target names (`"AshEnterprise.Credentialing.LicenceDocument.read_text"`, with or
  without `@digest`), or nil.
  """
  @spec of_target(String.t() | nil) :: {module(), atom()} | nil
  def of_target(target) when is_binary(target) do
    name = target |> String.split("@") |> hd()

    case AshAgent.Invocation.Target.resolve(name) do
      {:ok, %{resource: resource, action: action}} -> {resource, action.name}
      _error -> nil
    end
  end

  def of_target(_none), do: nil

  @doc "The action an agent asks for by the tool name `name`, or nil."
  @spec of_tool(String.t() | nil) :: {module(), atom()} | nil
  def of_tool(name) when is_binary(name), do: Map.get(tools(), name)
  def of_tool(_none), do: nil

  # --- the words a page declares ---------------------------------------------------------------

  defp declared(resource, action) do
    Enum.find_value(Surfaces.all(), fn surface ->
      with ui when not is_nil(ui) <- surface.ui,
           true <- Code.ensure_loaded?(ui) and function_exported?(ui, :spark_dsl_config, 0),
           ^resource <- AshA2ui.Info.resource!(ui) do
        ui
        |> AshA2ui.Info.action_settings()
        |> Enum.find_value(&((&1.name == action and is_binary(&1.label)) && &1.label))
      else
        _other -> nil
      end
    end)
  end

  # --- what it declares it does ----------------------------------------------------------------

  defp derived(resource, action, locale) do
    type = Labels.type(resource, locale)

    case Effects.effect(resource, action) do
      %{intent: intent} when not is_nil(intent) -> intent(intent, type)
      %{kind: kind} -> kind(kind, type)
      nil -> gettext("Step: %{type}", type: type)
    end
  end

  defp intent(:inspect, type), do: gettext("Reading: %{type}", type: type)
  defp intent(:propose, type), do: gettext("Proposal: %{type}", type: type)
  defp intent(:approve, type), do: gettext("Approval: %{type}", type: type)
  defp intent(:test, type), do: gettext("Test: %{type}", type: type)
  defp intent(:execute, type), do: gettext("Change: %{type}", type: type)
  defp intent(_other, type), do: gettext("Step: %{type}", type: type)

  defp kind(:read, type), do: gettext("Reading: %{type}", type: type)
  defp kind(:search, type), do: gettext("Search: %{type}", type: type)
  defp kind(:fetch, type), do: gettext("Reading: %{type}", type: type)
  defp kind(:delete, type), do: gettext("Removal: %{type}", type: type)

  defp kind(kind, type) when kind in [:edit, :move, :execute],
    do: gettext("Change: %{type}", type: type)

  defp kind(_other, type), do: gettext("Step: %{type}", type: type)

  # --- tool names ------------------------------------------------------------------------------

  # Every action that declares its effects, by the name an agent asks for it by. The resources
  # are compiled, so this is the same until the next build.
  defp tools do
    key = {__MODULE__, :tools}

    with nil <- :persistent_term.get(key, nil) do
      tools =
        for domain <- Application.get_env(:ash_enterprise, :ash_domains, []),
            resource <- Ash.Domain.Info.resources(domain),
            Effects.uses_effects?(resource),
            effect <- Effects.effects(resource),
            into: %{},
            do: {Toolset.tool_name(resource, effect.name), {resource, effect.name}}

      :persistent_term.put(key, tools)
      tools
    end
  end
end

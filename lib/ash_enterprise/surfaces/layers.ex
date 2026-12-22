defmodule AshEnterprise.Surfaces.Layers do
  @moduledoc """
  The launcher's groups: the surfaces by the layer of the application they work on.

  A layer is a plane of the domain map (`docs/DOMAIN-MAP.md`, "The planes"): the records
  everything starts from, what is observed about them, the rules that decide, the processes
  that carry it out, the agents, and the platform under all of it. A surface is in the
  plane of the domain its resource belongs to, so a new surface needs no entry here. One
  with no resource, or whose resource belongs to another part than its page is about, names
  its `layer` in the registry.

  Two groups are not layers. "My day" comes first: what a person does each day cuts across
  every plane, and sorting it by plane would scatter it. The guides come last.

  An extension's surfaces (`AshEnterprise.Surfaces.Extensions`) stay in the groups it
  declares, after the layers.

  The menus and ACP's list keep the registry's own groups (`AshEnterprise.Surfaces.groups/0`).
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.Surface

  # `plane` is the plane's id in docs/domain-map.json, whose contexts name the domains:
  # `test/ash_enterprise/surfaces/layers_test.exs` holds the two together.
  @layers [
    %{
      key: :canonical,
      label: dgettext_noop("default", "Records and sources"),
      blurb:
        dgettext_noop(
          "default",
          "What the organization knows and where it came from: accounts and syncs, imports, golden records, lineage."
        ),
      domains: [
        AshEnterprise.Reference,
        AshEnterprise.Ingestion,
        AshEnterprise.Integration,
        AshEnterprise.Legacy,
        AshEnterprise.Legacy.Twins,
        AshEnterprise.Canonical,
        AshEnterprise.BusinessEvents,
        AshEnterprise.Mdm,
        AshEnterprise.Lineage,
        AshEnterprise.Exports
      ]
    },
    %{
      key: :knowledge,
      label: dgettext_noop("default", "Evidence and judgments"),
      blurb:
        dgettext_noop(
          "default",
          "What was observed about a record, how sure that is, and what a person said of it."
        ),
      domains: [
        AshEnterprise.Provenance,
        AshEnterprise.SystemOne,
        AshEnterprise.Credentialing,
        AshEnterprise.Licences,
        AshEnterprise.Signatures
      ]
    },
    %{
      key: :decision,
      label: dgettext_noop("default", "Rules and decisions"),
      blurb:
        dgettext_noop(
          "default",
          "What decides: rule sets, decision tables, and the findings and evaluations they give."
        ),
      domains: [AshEnterprise.Compliance, AshEnterprise.Decisions, AshEnterprise.Planning]
    },
    %{
      key: :process,
      label: dgettext_noop("default", "Processes"),
      blurb:
        dgettext_noop(
          "default",
          "What is under way: tasks, process runs, what starts them, and the requests they make."
        ),
      domains: [
        AshEnterprise.Bpmn,
        AshEnterprise.Process,
        AshEnterprise.Automation,
        AshEnterprise.Execution,
        AshEnterprise.Forecast
      ]
    },
    %{
      key: :agency,
      label: dgettext_noop("default", "Agents and models"),
      blurb:
        dgettext_noop(
          "default",
          "The models agents run on, how agent versions did, and their releases."
        ),
      domains: [
        AshEnterprise.Agents,
        AshEnterprise.AI,
        AshEnterprise.Assistant,
        AshEnterprise.LegacyAgent,
        AshEnterprise.Quality
      ]
    },
    %{
      key: :experience,
      label: dgettext_noop("default", "Documents and definitions"),
      blurb:
        dgettext_noop(
          "default",
          "What is written and shown here: document wording, artifacts and their versions, and the types themselves."
        ),
      domains: [AshEnterprise.Attention, AshEnterprise.Explore, AshEnterprise.Documents]
    },
    %{
      key: :platform,
      label: dgettext_noop("default", "Platform"),
      blurb:
        dgettext_noop(
          "default",
          "Who may do what, and the record of what was done: people, teams, roles, the audit trail, erasure."
        ),
      domains: [
        AshEnterprise.Accounts,
        AshEnterprise.Security,
        AshEnterprise.Flags,
        AshEnterprise.Audit,
        AshEnterprise.Erasure
      ]
    }
  ]

  @layer_of for %{key: key, domains: domains} <- @layers,
                domain <- domains,
                into: %{},
                do: {domain, key}

  # The registry's groups that stay as they are, before and after the layers.
  @first :day
  @last :guides

  @doc "The layers, from the records up, each with the domains it holds."
  @spec all() :: [%{key: atom(), label: String.t(), blurb: String.t(), domains: [module()]}]
  def all, do: @layers

  @doc "The group of `surface` in the launcher: a layer, or the registry's own group."
  @spec of(Surface.t()) :: atom()
  def of(%Surface{group: group}) when group in [@first, @last], do: group
  def of(%Surface{layer: layer}) when not is_nil(layer), do: layer
  def of(%Surface{resource: nil, group: group}), do: group

  def of(%Surface{resource: resource, group: group} = surface) do
    if Surfaces.extension(surface),
      do: group,
      else: Map.get(@layer_of, Ash.Resource.Info.domain(resource), group)
  end

  @doc """
  `surfaces` in the launcher's groups, empty ones dropped, in the order they are drawn:
  `[%{key, label, blurb, surfaces}]`.
  """
  @spec group([Surface.t()]) :: [map()]
  def group(surfaces) do
    by_group = Enum.group_by(surfaces, &of/1)
    {[first], rest} = Enum.split_with(Surfaces.groups(), &(&1.key == @first))
    {[last], others} = Enum.split_with(rest, &(&1.key == @last))

    for %{key: key} = group <- [first] ++ @layers ++ others ++ [last],
        surfaces = by_group[key],
        do: group |> Map.take([:key, :label, :blurb]) |> Map.put(:surfaces, surfaces)
  end
end

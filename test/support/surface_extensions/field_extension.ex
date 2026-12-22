defmodule AshEnterprise.Test.FieldExtension do
  @moduledoc """
  The extension the suite's registry is built with (`config/test.exs`): what an
  application built on this one writes, with each kind of entry
  (`AshEnterprise.Surfaces.Extension`).

  Its door opens for a "field lead": a person whose email starts with `field-`. No other
  fixture uses that prefix, so nobody else in the suite sees any of it.
  """

  @behaviour AshEnterprise.Surfaces.Extension

  alias AshEnterprise.Surfaces.Surface
  alias AshEnterpriseWeb.Test.FieldLive

  @impl true
  def surfaces do
    [
      %Surface{
        key: :field_board,
        audience: [:member],
        label: "Field board",
        blurb: "Who is where this week.",
        group: :field,
        order: 10,
        path: "/field/board",
        live: FieldLive,
        live_action: :board,
        door: :field_lead,
        acp: %{command: "field board"}
      },
      # Generated: a UI and no LiveView, over a resource this application shows everyone.
      %Surface{
        key: :field_teams,
        audience: [:member],
        label: "Field teams",
        blurb: "The teams that go out.",
        group: :field,
        order: 20,
        path: "/field/teams",
        ui: AshEnterpriseWeb.A2ui.TeamUI,
        resource: AshEnterprise.Accounts.Team,
        context: :team,
        record_match: [is_default: true],
        door: :field_lead,
        acp: %{command: "field teams"}
      },
      %Surface{
        key: :field_trial,
        audience: [:member],
        label: "Field trial",
        blurb: "Tried out by a few people.",
        group: :field,
        order: 30,
        path: "/field/trial",
        live: FieldLive,
        live_action: :trial,
        door: :field_lead,
        flag: "test.alpha",
        acp: %{command: "field trial"}
      },
      # Over a resource this application keeps behind its compliance door.
      %Surface{
        key: :field_findings,
        audience: [:member],
        label: "Field findings",
        blurb: "Findings about field work.",
        group: :field,
        order: 40,
        path: "/field/findings",
        live: FieldLive,
        live_action: :findings,
        resource: AshCompliance.Resources.Finding,
        door: :field_lead,
        acp: %{command: "field findings"}
      },
      # Over a resource no page of this application shows.
      %Surface{
        key: :field_vault,
        audience: [:operator],
        label: "Field vault",
        blurb: "Not advertised to anyone.",
        group: :field,
        order: 50,
        path: "/field/vault",
        live: FieldLive,
        live_action: :vault,
        resource: AshEnterprise.Accounts.Position,
        door: :field_vault,
        acp: %{command: "field vault"}
      }
    ]
  end

  @impl true
  def groups,
    do: [%{key: :field, label: "Field work", menu: :field_menu, blurb: "Out of office."}]

  @impl true
  def menus, do: [field_menu: "Field"]

  @impl true
  def doors, do: [:field_lead, :field_vault]

  @impl true
  def open?(:field_lead, actor), do: String.starts_with?(to_string(actor.email), "field-")
  def open?(:field_vault, _actor), do: false

  @impl true
  def audience(:field_lead), do: "field leads"
  def audience(:field_vault), do: "nobody yet"

  @impl true
  def closed(:field_vault), do: :no_route
  def closed(_door), do: :redirect

  @impl true
  def skin, do: {"field", "light"}
end

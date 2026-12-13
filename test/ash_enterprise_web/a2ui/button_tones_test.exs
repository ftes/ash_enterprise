defmodule AshEnterpriseWeb.A2ui.ButtonTonesTest do
  @moduledoc """
  Which buttons are red. `tone :danger` is for an act that refuses, removes, revokes or
  stops something. It only paints: what asks first is `confirm :destructive` or a prompt.
  """
  use ExUnit.Case, async: true

  alias AshEnterpriseWeb.A2ui

  # Dismiss and Drop cancel the item: it leaves the board, and Reopen is offered on Done only.
  @red [
    {A2ui.AccountsUI, :deactivate},
    {A2ui.AcknowledgementUI, :decline},
    {A2ui.ActionItemsUI, :dismiss_mine},
    {A2ui.ActionItemsUI, :drop_mine},
    {A2ui.ApprovalsUI, :cancel_request},
    {A2ui.ApprovalsUI, :reject},
    {A2ui.CertificationReviewUI, :reject},
    {A2ui.ErasureUI, :shred},
    {A2ui.MdmMatchRuleProposalUI, :reject},
    {A2ui.MdmStewardUI, :reject},
    {A2ui.PlanningUI, :reject},
    {A2ui.TodayUI, :reject},
    {A2ui.WebhookEndpointsUI, :disable}
  ]

  # Red already, because it asks first.
  @asks [{A2ui.UserUI, :deactivate}]

  # Declared by a package, without a tone yet (lukegalea/ash_judgments#67).
  @package [{A2ui.Judgments.CertificationsUI, :revoke_now}]

  @refusing ~w(reject revoke cancel deactivate disable shred withdraw stop remove delete suspend
               decline dismiss drop)

  test "the acts that refuse, withdraw, stop or destroy are red, and no other is" do
    assert Enum.sort(for {ui, action} <- actions(), action.tone == :danger, do: {ui, action.name}) ==
             Enum.sort(@red)
  end

  test "an act named for a refusal is red, or is listed here with the reason" do
    plain =
      for {ui, action} <- actions(),
          hd(String.split(to_string(action.name), "_")) in @refusing,
          action.tone != :danger,
          do: {ui, action.name}

    assert Enum.sort(plain) == Enum.sort(@asks ++ @package)
  end

  test "the act that cannot be undone still asks for a typed confirmation" do
    shred =
      Enum.find(actions(), fn {ui, action} -> {ui, action.name} == {A2ui.ErasureUI, :shred} end)

    assert :confirm in elem(shred, 1).prompt_fields
  end

  defp actions do
    {:ok, modules} = :application.get_key(:ash_enterprise, :modules)

    for module <- modules,
        Code.ensure_loaded?(module),
        function_exported?(module, :spark_dsl_config, 0),
        AshA2ui in Spark.extensions(module),
        %AshA2ui.Action{} = action <- Spark.Dsl.Extension.get_entities(module, [:a2ui]),
        do: {module, action}
  end
end

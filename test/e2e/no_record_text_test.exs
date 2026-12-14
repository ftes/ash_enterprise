defmodule AshEnterpriseWeb.E2E.NoRecordTextTest do
  @moduledoc """
  The list-and-card pages that come from the packages (`ash_operations`' deliveries and
  `ash_judgments`' verdicts) say in one line what the card beside the list is for while
  nothing is chosen, and the line goes when a row is: the card then draws the record's fields.
  """

  use AshBrowserTests.Case, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 1]

  alias AshEnterprise.Integration
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Platform.StarterRoles
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security
  alias AshEnterprise.SystemOne.Banding
  alias AshEnterpriseWeb.E2E.Login

  require Ash.Query

  @none ~s([data-a2ui-chosen-record="none"])
  @shown ~s([data-a2ui-chosen-record="shown"])

  test "the deliveries card asks for a choice, until one is made", %{conn: conn} do
    ctx = tenant!(operator?: true)

    delivery =
      Integration.receive_provider_delivery!(
        %{
          provider: "credential-registry",
          dedup_key: "d-#{System.unique_integer([:positive])}",
          subject_id: "act-chosen",
          event_type: "activation.updated"
        },
        actor: SystemActor.oban()
      )

    conn
    |> Login.as(ctx)
    |> visit("/app/deliveries")
    |> assert_connected()
    |> assert_deep(~s([data-a2ui-row-id="#{delivery.id}"]), text: "act-chosen", timeout: 15_000)
    |> assert_deep(@none, text: "Choose a delivery to see it here.", timeout: 15_000)
    |> deep_click(~s([data-a2ui-row-id="#{delivery.id}"]))
    |> assert_deep(@shown, timeout: 15_000)
    |> refute_deep(@none)
    |> refute_deep("*", text: "Choose a delivery to see it here.")
  end

  test "the verdicts card asks for a choice, until one is made", %{conn: conn} do
    ctx = certifier!()
    judgment = AshEnterprise.SystemOne.Support.record!(tenant: ctx.org)
    banding = review_banding!(judgment, ctx.org)

    conn
    |> Login.as(ctx)
    |> visit("/app/judgments")
    |> assert_connected()
    |> assert_deep(~s([data-a2ui-row-id="#{banding.id}"]), timeout: 15_000)
    |> assert_deep(@none, text: "Choose a judgment to see it here.", timeout: 15_000)
    |> deep_click(~s([data-a2ui-row-id="#{banding.id}"]))
    |> assert_deep(@shown, timeout: 15_000)
    |> refute_deep(@none)
    |> refute_deep("*", text: "Choose a judgment to see it here.")
  end

  # An administrator who is also the tenant's Judgment certifier, as a person would be.
  defp certifier! do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    n = System.unique_integer([:positive])

    %{organization: organization, user: admin} =
      Seeder.seed_tenant(name: "Verdicts #{n}", unique_name: "verdicts-#{n}")

    seed = SystemActor.seed()
    role_name = StarterRoles.fetch!(:judgment_certifier).name

    role =
      Security.Role
      |> Ash.Query.filter(name == ^role_name)
      |> Ash.read_one!(actor: seed, tenant: organization.id)

    Security.UserRole
    |> Ash.Changeset.for_create(
      :assign,
      %{
        user_id: admin.id,
        role_id: role.id,
        scoping_business_unit_id: admin.owning_business_unit_id
      },
      actor: seed,
      tenant: organization.id
    )
    |> Ash.create!()

    %{org: organization.id, user: admin}
  end

  defp review_banding!(judgment, org) do
    Banding
    |> Ash.Changeset.for_create(
      :record,
      %{
        observation_ids: [judgment.id],
        band: :review,
        reason_code: "below_conformal_threshold",
        matched_rule_ids: ["rule_review"],
        band_table: %{
          "definition_key" => "judgments_band_system_one_notes",
          "definition_version" => "1"
        },
        decision_evaluation_id: Ash.UUID.generate(),
        inputs: %{
          "family" => "system_one_notes",
          "notes_follow_up__present" => "true",
          "notes_follow_up__p_true" => "0.9"
        },
        mode: :live
      },
      actor: SystemActor.process(),
      tenant: org
    )
    |> Ash.create!()
  end
end

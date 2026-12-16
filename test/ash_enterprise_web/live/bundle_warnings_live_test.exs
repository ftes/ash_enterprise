defmodule AshEnterpriseWeb.BundleWarningsLiveTest do
  @moduledoc """
  The bundle page names what the rule sets of each bundle left to their order
  (`AshCompliance.Compiler.Warnings`): a rule that two active rule sets of one layer declare
  differently. The page's own words are translated; the rule and the rule sets are names,
  the same in every language.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Test.RuleTrialFixtures
  import Phoenix.LiveViewTest

  alias AshCompliance.Domain
  alias AshCompliance.Resources.PolicyBundle

  defp page(conn, user, accept_language) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{})
      |> Plug.Conn.put_session("user_token", token)
      |> put_req_header("accept-language", accept_language)
      |> live("/app/compliance/bundles")

    # The first build of a surface in a run can take longer than the default wait.
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
    JSON.encode!(messages)
  end

  setup do
    ctx = world!()

    # A second rule set of the layer of "trial-rules", which declares "trial.contact"
    # differently and "trial.identity" alike. "other-rules" comes first by name.
    other = "1" |> draft!(ctx.org, rules(:contact), name: "other-rules") |> activate!()

    # The compile now refuses the pair, so the page can only meet it in a bundle compiled
    # before the refusal: the bundle in force, its manifest naming both rule sets.
    bundle = Domain.active_policy_bundle!(ctx.org, authorize?: false)

    Ash.Seed.seed!(PolicyBundle, %{
      organization_id: ctx.org,
      rules_json: bundle.rules_json,
      content_hash: "compiled-before-the-refusal",
      manifest_revision:
        String.replace(bundle.manifest_revision, ~r/rs:([^;]*)/, "rs:\\1,#{other.id}"),
      compiler_version: bundle.compiler_version,
      status: :retired
    })

    ctx
  end

  test "names the rule and the rule sets, with the page's words in English", ctx do
    english = page(build_conn(), ctx.user, "en")

    assert english =~ "Decided by the order of the rule sets"
    assert english =~ "The first one named applies, but nobody chose it."
    assert english =~ ~s("term":"trial.contact")
    assert english =~ ~s("value":"other-rules 1, trial-rules 1")
    refute english =~ ~s("term":"trial.identity")
  end

  test "and in French, with the same names", ctx do
    french = page(build_conn(), ctx.user, "fr")

    assert french =~ "Décidé par l’ordre des ensembles de règles"
    assert french =~ "Le premier nommé s’applique, mais personne ne l’a choisi."
    refute french =~ "Decided by the order of the rule sets"
    assert french =~ ~s("term":"trial.contact")
    assert french =~ ~s("value":"other-rules 1, trial-rules 1")
  end
end

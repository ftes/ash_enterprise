defmodule AshEnterpriseWeb.CertificationReviewLiveTest do
  @moduledoc """
  Release review (`/app/certification/review`, `CertificationReviewUI`) through the real
  LiveView, and the route that serves a review item's figure (JRN-91).

  Phrased first as what must not happen: an item listed to, or decided by, someone who
  does not hold the QA role or works in another tenant; a figure served to them, or one
  the item does not cite. Then the QA person's own path: the item with the claim, the
  model's verdict and reason and its cited evidence, the same row id on every render, a
  decision recorded, in English and in French.

  SYNTHETIC data only: the candidate is `ash_acceptance`'s own test world.
  """

  use AshEnterpriseWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import AshEnterprise.Test.CertificationFixtures

  alias AshEnterprise.Quality.CertificationReviewItem

  # The figure route reads the evidence store's repo.
  @moduletag evidence: true

  @path "/app/certification/review"
  @png <<137, 80, 78, 71, 13, 10, 26, 10, "synthetic figure">>

  setup do
    ctx = tenant!()
    ctx = Map.merge(ctx, %{qa: qa!(ctx), author: qa!(ctx)})
    {json, sha} = with_figure(candidate("reviewable"), @png)
    candidate = ingest!(ctx, json, ctx.author)
    [item] = items(candidate)
    Map.merge(ctx, %{candidate: candidate, item: item, figure: sha})
  end

  describe "refused" do
    test "a person without the QA role or any grant is shown no item and cannot decide one",
         ctx do
      nobody = person!(ctx, [])
      {:ok, view, _html} = live(sign_in(build_conn(), nobody), @path)

      assert view |> pushed() |> rows("items") == []
      assert %{"kind" => "error"} = feedback(invoke(view, "admit", ctx.item))
      assert is_nil(reload_item(ctx.item).decision)
    end

    test "an administrator sees the item but cannot decide it", ctx do
      {:ok, view, _html} = live(sign_in(build_conn(), ctx.admin), @path)

      assert [row] = view |> pushed() |> rows("items")
      assert row["id"] == ctx.item.id
      assert %{"kind" => "error"} = feedback(invoke(view, "admit", ctx.item))
      assert is_nil(reload_item(ctx.item).decision)
    end

    test "a QA person of another tenant is shown nothing and decides nothing here", ctx do
      other = tenant!()
      stranger = qa!(other)
      {:ok, view, _html} = live(sign_in(build_conn(), stranger), @path)

      assert view |> pushed() |> rows("items") == []
      assert %{"kind" => "error"} = feedback(invoke(view, "admit", ctx.item))
      assert is_nil(reload_item(ctx.item).decision)
    end

    test "a figure is not served to another tenant, nor one the item does not cite, nor signed out",
         ctx do
      other = tenant!()
      stranger = qa!(other)
      url = figure_url(ctx)

      assert build_conn() |> sign_in(stranger) |> get(url) |> response(404)

      other_sha = String.duplicate("0", 64)

      assert build_conn()
             |> sign_in(ctx.qa)
             |> get("/app/certification/figures/#{ctx.item.id}/#{other_sha}")
             |> response(404)

      assert redirected_to(get(build_conn(), url)) =~ "/sign-in"
    end
  end

  describe "a QA person" do
    test "sees each item with its claim, the model's verdict and reason, and its cited evidence, under the same row id",
         ctx do
      {:ok, view, _html} = live(sign_in(build_conn(), ctx.qa), @path)
      assert [row] = view |> pushed() |> rows("items")

      assert row["id"] == ctx.item.id
      assert row["claim"] == ctx.item.claim
      assert row["model_verdict"] == "supports"
      assert row["model_reason"] == ctx.item.model_reason
      assert row["criterion"] == "OFF-1/AC-3"
      assert [cited | _] = row["cited_evidence"]
      assert cited["key"] == hd(ctx.item.cited_atoms)["id"]
      assert row["_review_observation"]["href"] == figure_url(ctx)
      assert row["_review_observation"]["state"] == "pending"

      # The row id is the record's id: the same on the next render, and in another session.
      {:ok, again, _html} = live(sign_in(build_conn(), ctx.qa), @path)
      assert [%{"id" => id}] = again |> pushed() |> rows("items")
      assert id == ctx.item.id
    end

    test "admits an item with a reason; the decision is recorded and the buttons go", ctx do
      {:ok, view, _html} = live(sign_in(build_conn(), ctx.qa), @path)
      _ = pushed(view)

      messages = invoke(view, "admit", ctx.item, %{"reason" => "the figure shows it"})
      assert %{"kind" => "success"} = feedback(messages)

      decided = reload_item(ctx.item)
      assert decided.decision == "supports"
      assert decided.decision_reason == "the figure shows it"
      assert decided.decided_by_id == ctx.qa.id

      # Decided, the item offers no decision any more, whatever a stale page sends.
      assert %{"kind" => "error"} = feedback(invoke(view, "reject", ctx.item))
      assert reload_item(ctx.item).decision == "supports"
    end

    test "opens the figure the item cites", ctx do
      {:ok, _version} =
        AshEvidence.Domain.ingest_document(
          AshEnterprise.Journeys.FigureStore.kind(),
          @png,
          ctx.figure
        )

      conn = build_conn() |> sign_in(ctx.qa) |> get(figure_url(ctx))
      assert response(conn, 200) == @png
      assert response_content_type(conn, :png)
    end
  end

  describe "in French" do
    test "the title, the buttons and the labels are French; English is unchanged", ctx do
      english = surface_text(ctx, "en")
      assert english =~ "Release review"
      assert english =~ "Cannot tell"
      refute english =~ "Revue de version"

      Gettext.put_locale(AshEnterpriseWeb.Locale.backend(), "fr")
      on_exit(fn -> Gettext.put_locale(AshEnterpriseWeb.Locale.backend(), "en") end)

      french = surface_text(ctx, "fr")
      assert french =~ "Revue de version"
      assert french =~ "Admettre"
      assert french =~ "Rejeter"
      assert french =~ "Impossible de dire"
      assert french =~ "Preuves citées"
      assert french =~ "Verdict du modèle"
      refute french =~ "Cannot tell"
    end
  end

  test "the surface is registered at its path, for reviewers" do
    surface = AshEnterprise.Surfaces.all() |> Enum.find(&(&1.key == :certification_review))

    assert surface.path == @path
    assert surface.ui == AshEnterpriseWeb.A2ui.CertificationReviewUI
    assert :reviewer in surface.audience
  end

  # --- helpers -------------------------------------------------------------------------

  defp figure_url(ctx), do: "/app/certification/figures/#{ctx.item.id}/#{ctx.figure}"

  defp reload_item(item),
    do:
      Ash.get!(CertificationReviewItem, item.id, authorize?: false, tenant: item.organization_id)

  defp sign_in(conn, user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    conn
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  defp pushed(view) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
    messages
  end

  defp invoke(view, action, item, values \\ nil) do
    context = %{"action" => action, "recordId" => item.id, "component" => "items"}
    context = if values, do: Map.put(context, "values", values), else: context

    render_hook(
      view,
      "a2ui:message",
      AshEnterprise.A2uiMessage.ash_action("certification_review", "invoke", context,
        source: "certification_review"
      )
    )

    pushed(view)
  end

  defp rows(messages, table) do
    Enum.reduce(messages, [], fn
      %{"createSurface" => %{"dataModel" => %{"records" => records}}}, _acc ->
        table_rows(records, table)

      %{"updateDataModel" => %{"path" => "/records/" <> ^table, "value" => rows}}, _acc
      when is_list(rows) ->
        rows

      %{"updateDataModel" => %{"path" => "/records", "value" => records}}, _acc ->
        table_rows(records, table)

      _other, acc ->
        acc
    end)
  end

  defp table_rows(records, _table) when is_list(records), do: records
  defp table_rows(%{} = records, table), do: Map.get(records, table, [])

  defp feedback(messages) do
    Enum.find_value(messages, fn
      %{"updateDataModel" => %{"path" => "/ui/feedback", "value" => value}} -> value
      _other -> nil
    end)
  end

  defp surface_text(ctx, locale) do
    AshA2ui.Info.build_surface(AshEnterpriseWeb.A2ui.CertificationReviewUI,
      actor: ctx.qa,
      tenant: ctx.org,
      locale: locale,
      gettext_backend: {AshEnterpriseWeb.Gettext, "ash_a2ui"}
    )
    |> Jason.encode!()
  end
end

defmodule AshEnterpriseWeb.CertificationFigureController do
  @moduledoc """
  `/app/certification/figures/:item_id/:sha256`: a figure a certification review item
  cites (`AshEnterprise.Quality.CertificationReviewItem`), from the evidence store
  (`AshEnterprise.Journeys.FigureStore`), for a person who can read that item.

  The item is read as the signed-in person in their tenant, so a person who cannot read it
  (no grant, another tenant) gets a `404`, as does a digest the item does not cite. A
  signed-out visitor is sent to sign in. The name is the content, so a figure is cached
  for good, privately.
  """

  use AshEnterpriseWeb, :controller

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused (see Audit.Export).
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  alias AshEnterprise.Journeys.FigureStore
  alias AshEnterprise.Quality
  alias AshEnterprise.Security.ActorContext

  def show(conn, %{"item_id" => item_id, "sha256" => sha256}) do
    case conn.assigns[:current_user] do
      nil -> redirect(conn, to: ~p"/sign-in")
      actor -> serve(conn, actor, item_id, sha256)
    end
  end

  # The body is a PNG the evidence store keeps under the digest the item cites; the type
  # is fixed.
  @sobelow_skip ["XSS.SendResp", "XSS.ContentType"]
  defp serve(conn, actor, item_id, sha256) do
    with true <- sha256 =~ ~r/\A[0-9a-f]{64}\z/,
         {:ok, item_id} <- Ecto.UUID.cast(item_id),
         [item] <-
           Quality.list_certification_review_items!(
             actor: actor,
             tenant: ActorContext.tenant(actor),
             query: [filter: [id: item_id]]
           ),
         true <- cites?(item, sha256),
         {:ok, png} <- FigureStore.fetch(sha256) do
      conn
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cache-control", "private, max-age=31536000, immutable")
      |> put_resp_content_type("image/png", nil)
      |> send_resp(200, png)
    else
      _ -> conn |> put_status(:not_found) |> text("Not found")
    end
  end

  defp cites?(item, sha256),
    do:
      item.figure_sha256 == sha256 or
        Enum.any?(item.cited_atoms, &(&1["figure_sha256"] == sha256))
end

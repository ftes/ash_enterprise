defmodule AshEnterpriseWeb.OperatedRunControllerTest do
  @moduledoc """
  The operated runner's two calls (`AshEnterpriseWeb.OperatedRunController`) through the
  real router and pipeline, with real API keys: the door, the key that `prepare` writes,
  another tenant's key, and a refusal's answer. What a run proves is in
  `AshEnterprise.Journeys.OperatedRunTest`.

  Not async: begin reads the deployment commit from config.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  alias AshEnterprise.Accounts.ApiKey
  alias AshEnterprise.Journeys.OperatedTenant
  alias AshEnterprise.Test.DailyFixtures
  alias AshJourneys.Ir

  @moduletag :tmp_dir
  @commit String.duplicate("ab", 20)

  setup %{tmp_dir: dir} do
    previous = Application.get_env(:ash_enterprise, :deployment_commit)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:ash_enterprise, :deployment_commit, previous),
        else: Application.delete_env(:ash_enterprise, :deployment_commit)
    end)

    Application.put_env(:ash_enterprise, :deployment_commit, @commit)

    path = Path.join(dir, "credentials.json")
    %{organization: organization} = OperatedTenant.prepare!(path)
    %{"key" => key} = path |> File.read!() |> Jason.decode!()
    ir = OperatedTenant.journeys()["revoke_a_leavers_access"].ir

    %{key: key, tenant: organization.id, ir: ir}
  end

  defp post_json(path, body, key) do
    conn = put_req_header(build_conn(), "content-type", "application/json")
    conn = if key, do: put_req_header(conn, "authorization", "Bearer " <> key), else: conn
    post(conn, path, Jason.encode!(body))
  end

  defp begin_body(ir),
    do: %{
      journey: ir["id"],
      locale: "en",
      version: ir["version"],
      declaration_hash: Ir.hash(ir)
    }

  test "no key is refused at the door", ctx do
    assert %{"error" => "unauthenticated"} =
             json_response(post_json("/api/journeys/operated/runs", begin_body(ctx.ir), nil), 401)
  end

  test "the administrator persona's key begins and finishes a run", ctx do
    conn = post_json("/api/journeys/operated/runs", begin_body(ctx.ir), ctx.key)

    assert %{"id" => id, "commit" => @commit, "begun_at" => _, "bindings" => bindings} =
             json_response(conn, 201)

    assert Map.keys(bindings) == ["admin", "leaver"]

    # A manifest that does not read is a run refused, kept on the run.
    conn = post_json("/api/journeys/operated/runs/#{id}/finish", %{manifest: %{}}, ctx.key)
    assert %{"outcome" => "refused", "reasons" => [_ | _]} = json_response(conn, 200)

    # And a run is finished once.
    conn = post_json("/api/journeys/operated/runs/#{id}/finish", %{manifest: %{}}, ctx.key)
    assert %{"error" => "refused", "message" => message} = json_response(conn, 422)
    assert message =~ "already finished"
  end

  test "another tenant's administrator begins nothing, and reaches no run here", ctx do
    %{user: other} = DailyFixtures.tenant!()

    other_key =
      ApiKey
      |> Ash.Changeset.for_create(
        :issue,
        %{user_id: other.id, name: "other", expires_at: DateTime.add(DateTime.utc_now(), 3600)},
        authorize?: false
      )
      |> Ash.create!()
      |> then(& &1.__metadata__.plaintext_api_key)

    conn = post_json("/api/journeys/operated/runs", begin_body(ctx.ir), other_key)
    assert %{"message" => message} = json_response(conn, 422)
    assert message =~ "begun only in the operated tenant"

    %{"id" => id} =
      json_response(post_json("/api/journeys/operated/runs", begin_body(ctx.ir), ctx.key), 201)

    conn = post_json("/api/journeys/operated/runs/#{id}/finish", %{manifest: %{}}, other_key)
    assert json_response(conn, 404)
  end

  test "a body without the journey's fields is refused", ctx do
    conn =
      post_json("/api/journeys/operated/runs", %{journey: "revoke_a_leavers_access"}, ctx.key)

    assert %{"error" => "invalid", "message" => "locale is required, as a string"} =
             json_response(conn, 422)
  end
end

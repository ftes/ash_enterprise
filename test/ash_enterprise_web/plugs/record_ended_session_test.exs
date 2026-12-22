defmodule AshEnterpriseWeb.Plugs.RecordEndedSessionTest do
  @moduledoc """
  A browser request whose session no longer signs its user in is turned away as before,
  and the session door records it once (`AshEnterprise.Security.AuthenticationEvent`, door
  `:session`): `:inactive` for a deactivated person, `:session_ended` for a token revoked
  or expired. A session that still signs its user in, or carries no token, records nothing.
  """

  use AshEnterpriseWeb.ConnCase, async: true

  require Ash.Query

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Security.AuthenticationEvent

  setup do
    n = System.unique_integer([:positive])
    %{user: user} = Seeder.seed_tenant(name: "Ended #{n}", unique_name: "ended-#{n}")
    %{user: user}
  end

  defp signed_in(conn, user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)
    conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session("user_token", token)
  end

  defp session_events(user) do
    AuthenticationEvent
    |> Ash.Query.filter(user_id == ^user.id and door == :session)
    |> Ash.read!(authorize?: false)
  end

  defp update!(user, action),
    do: user |> Ash.Changeset.for_update(action, %{}, authorize?: false) |> Ash.update!()

  test "a deactivated person's next request is recorded once, as inactive", %{
    conn: conn,
    user: user
  } do
    conn = signed_in(conn, user)
    update!(user, :deactivate)

    first = get(conn, ~p"/app")
    assert redirected_to(first) == ~p"/sign-in"
    assert [event] = session_events(user)
    assert {event.outcome, event.reason} == {:refused, :inactive}
    assert Plug.Conn.get_session(first, "user_token") == nil

    # The audit chain holds it, under the request's correlation id.
    assert [%{correlation_id: correlation_id}] =
             EventLog
             |> Ash.Query.filter(resource == ^AuthenticationEvent and record_id == ^event.id)
             |> Ash.read!(authorize?: false)

    assert is_binary(correlation_id)

    # The session no longer carries the token, so the next request records nothing more.
    second = first |> recycle() |> get(~p"/app")
    assert redirected_to(second) == ~p"/sign-in"
    assert [_once] = session_events(user)
  end

  test "a revoked session of an active person is recorded as ended", %{conn: conn, user: user} do
    conn = signed_in(conn, user)
    # Deactivating revokes every stored token; activating again does not bring them back.
    user |> update!(:deactivate) |> update!(:activate)

    assert redirected_to(get(conn, ~p"/app")) == ~p"/sign-in"
    assert [%{outcome: :refused, reason: :session_ended}] = session_events(user)
  end

  test "a session that signs its user in, or no session, records nothing", %{
    conn: conn,
    user: user
  } do
    assert html_response(get(signed_in(conn, user), ~p"/app"), 200)
    assert get(conn, ~p"/app") |> redirected_to() == ~p"/sign-in"
    assert session_events(user) == []
  end
end

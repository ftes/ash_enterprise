defmodule AshEnterpriseWeb.Plugs.LoadFromBearer do
  @moduledoc """
  Authenticates a `Authorization: Bearer <credential>` header.

  Two credentials travel in that header and this plug tells them apart by what
  they look like:

    * a key issued by `AshEnterprise.Accounts.ApiKey` (it starts with `aek_`) is
      checked by the API key strategy. A key that does not check out -- unknown,
      expired, revoked, malformed or owned by a deactivated user -- is answered
      with 401 and the request stops; it is never passed on as anonymous. Each such
      refusal is recorded in the audit chain (`AshEnterprise.Security.AuthenticationAudit`,
      door `:api_key`); a request a key admits is not, or the chain would hold a row per
      API call. A key that could not be *checked*, because the lookup itself failed (the
      database is unreachable, the pool is exhausted, the query raised), is answered with
      503 and the failure is logged: the request stops all the same, but an outage does not
      read as "your key is wrong", to the client or in the audit chain.
    * anything else is a session token, handled by
      `AshAuthentication.Plug.Helpers.retrieve_from_bearer/3`, which authenticates
      nobody when the token is unusable and leaves the policies to refuse. A token that
      could not be checked ends the request with 503 too (`AshEnterpriseWeb.SessionToken`).

  No header at all is an anonymous request, as before.
  """

  @behaviour Plug

  import Plug.Conn

  require Logger

  alias AshAuthentication.Errors.AuthenticationFailed
  alias AshEnterprise.Security.AuthenticationAudit
  alias AshEnterpriseWeb.SessionToken
  alias AshPlatform.Security.ActorContext.Unavailable

  @key_prefix "aek_"

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, opts) do
    case bearer(conn) do
      @key_prefix <> _ ->
        api_key_plug().call(conn, api_key_config())

      nil ->
        conn

      token ->
        conn
        |> AshAuthentication.Plug.Helpers.retrieve_from_bearer(:ash_enterprise, opts)
        |> checked!(token)
    end
  end

  defp checked!(%{assigns: %{current_user: %{}}} = conn, _token), do: conn

  defp checked!(conn, token) do
    SessionToken.ended!(token)
    conn
  rescue
    error in Unavailable -> Plug.Conn.WrapperError.reraise(conn, :error, error, __STACKTRACE__)
  end

  defp bearer(conn) do
    conn
    |> get_req_header("authorization")
    |> Enum.find_value(fn
      "Bearer " <> credential -> credential
      _ -> nil
    end)
  end

  defp api_key_plug, do: AshAuthentication.Strategy.ApiKey.Plug

  defp api_key_config do
    api_key_plug().init(
      resource: AshEnterprise.Accounts.User,
      required?: false,
      on_error: &__MODULE__.refuse/2
    )
  end

  # The API key strategy's error callback. Both answers halt, so which callers are admitted
  # does not depend on the split below: a key the lookup refused is recorded and answered the
  # way the strategy does (401); a lookup that failed is logged and answered 503.
  @doc false
  def refuse(conn, error) do
    case lookup_failure(error) do
      nil ->
        AuthenticationAudit.refused(:api_key, :api_key_rejected)
        api_key_plug().on_error(conn, error)

      failure ->
        Logger.error("API key not checked, the lookup failed: " <> describe(failure))
        unavailable(conn)
    end
  end

  # The strategy reports every outcome but success as `AuthenticationFailed`. A key that is
  # unknown, expired, revoked, malformed or whose owner is deactivated is a query that found
  # nobody, so its cause is a plain map, an atom or a forbidden or invalid error. An error of
  # the unknown or framework class, or any exception that is not an Ash error at all (a
  # `DBConnection.ConnectionError`, an ownership error, a `Postgrex.Error`), means the lookup
  # never reached an answer. Returns that error, or `nil` for a refusal.
  defp lookup_failure(%AuthenticationFailed{caused_by: cause}), do: lookup_failure(cause)

  defp lookup_failure(%{__exception__: true, errors: [_ | _] = errors}),
    do: Enum.find_value(errors, &lookup_failure/1)

  defp lookup_failure(%{__exception__: true, class: class}) when class in [:forbidden, :invalid],
    do: nil

  defp lookup_failure(%{__exception__: true} = error), do: error
  defp lookup_failure(_refusal), do: nil

  # One line naming what failed: the line of the message that names the underlying exception
  # (Ash's unknown error carries it as formatted text, after its bread crumbs), else the
  # message's first line. Never the key: the strategy's action takes it as a sensitive
  # argument, and no error here carries the header.
  defp describe(%{__exception__: true, error: %{__exception__: true} = inner}),
    do: describe(inner)

  defp describe(%{__exception__: true} = error) do
    lines =
      error
      |> Exception.message()
      |> String.split("\n", trim: true)
      |> Enum.map(&String.trim/1)

    line = Enum.find(lines, &String.contains?(&1, "** (")) || List.first(lines, "")
    inspect(error.__struct__) <> ": " <> String.trim_leading(line, "* ")
  end

  defp unavailable(conn) do
    if conn |> get_req_header("accept") |> Enum.any?(&String.contains?(&1, "json")) do
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(503, ~s({"error":"Service Unavailable"}))
      |> halt()
    else
      conn |> send_resp(503, "Service Unavailable") |> halt()
    end
  end
end

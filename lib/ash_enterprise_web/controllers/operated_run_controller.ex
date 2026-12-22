defmodule AshEnterpriseWeb.OperatedRunController do
  @moduledoc """
  The two calls an operated journey runner makes against this deployment
  (`AshEnterprise.Journeys.OperatedRun`, docs/runbooks/operated-journey-runs.md):

    * `POST /api/journeys/operated/runs` with `journey`, `locale`, `version` and
      `declaration_hash` begins a run: 201 and `{"id", "begun_at", "commit", "bindings"}`,
      where `bindings` is the id of the record each binding of the journey's world names;
    * `POST /api/journeys/operated/runs/:id/finish` with `manifest` (the manifest as
      `AshJourneys.Manifest.to_json/1` writes it) finishes it: 200 and
      `{"id", "outcome", "reasons", "finished_at"}`.

  Behind the bearer pipeline (`:api_operated` in the router), so the caller is the person
  whose API key it is, in that person's tenant: no key, or one that does not check out, is
  401 before anything is read. A refusal of either call is 422 with the reason; a run that
  is not this tenant's, or not readable by the caller, is 404.
  """

  use AshEnterpriseWeb, :controller

  alias AshEnterprise.Compliance

  def create(conn, params) do
    opts = opts(conn)

    with {:ok, journey} <- string(params, "journey"),
         {:ok, locale} <- string(params, "locale"),
         {:ok, version} <- integer(params, "version"),
         {:ok, hash} <- string(params, "declaration_hash"),
         {:ok, run} <- Compliance.begin_operated_run(journey, locale, version, hash, opts) do
      conn
      |> put_status(201)
      |> json(%{
        id: run.id,
        begun_at: DateTime.to_iso8601(run.begun_at),
        commit: run.commit,
        bindings: run.bindings
      })
    else
      error -> refuse(conn, error)
    end
  end

  def finish(conn, %{"id" => id} = params) do
    opts = opts(conn)

    with {:ok, manifest} <- object(params, "manifest"),
         {:ok, run} <- Compliance.get_operated_run(id, opts),
         {:ok, run} <- Compliance.finish_operated_run(run, manifest, opts) do
      json(conn, %{
        id: run.id,
        outcome: run.outcome,
        reasons: run.reasons,
        finished_at: DateTime.to_iso8601(run.finished_at)
      })
    else
      error -> refuse(conn, error)
    end
  end

  defp opts(conn),
    do: [actor: conn.assigns.current_user, tenant: Ash.PlugHelpers.get_tenant(conn)]

  defp string(params, key) do
    case params[key] do
      value when is_binary(value) and value != "" -> {:ok, value}
      _other -> {:invalid, "#{key} is required, as a string"}
    end
  end

  defp integer(params, key) do
    case params[key] do
      value when is_integer(value) and value > 0 -> {:ok, value}
      _other -> {:invalid, "#{key} is required, as a positive integer"}
    end
  end

  defp object(params, key) do
    case params[key] do
      value when is_map(value) -> {:ok, value}
      _other -> {:invalid, "#{key} is required, as a JSON object"}
    end
  end

  defp refuse(conn, {:invalid, message}), do: send_refusal(conn, 422, "invalid", message)

  defp refuse(conn, {:error, %Ash.Error.Invalid{errors: errors}}) do
    if Enum.any?(errors, &match?(%Ash.Error.Query.NotFound{}, &1)),
      do: send_refusal(conn, 404, "not_found", "No such run."),
      else: send_refusal(conn, 422, "refused", messages(errors))
  end

  defp refuse(conn, {:error, %Ash.Error.Forbidden{}}),
    do: send_refusal(conn, 403, "forbidden", "Operated runs need the operated runs grant.")

  defp refuse(conn, {:error, %Ash.Error.Query.NotFound{}}),
    do: send_refusal(conn, 404, "not_found", "No such run.")

  defp refuse(conn, {:error, error}),
    do: send_refusal(conn, 422, "refused", Exception.message(Ash.Error.to_error_class(error)))

  defp messages(errors), do: Enum.map_join(errors, "; ", &Exception.message/1)

  defp send_refusal(conn, status, error, message) do
    conn
    |> put_status(status)
    |> json(%{error: error, message: message})
  end
end

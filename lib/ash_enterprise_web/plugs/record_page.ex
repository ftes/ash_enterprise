defmodule AshEnterpriseWeb.Plugs.RecordPage do
  @moduledoc """
  Who gets the record page at `/app/r/:surface/:id`
  (`AshEnterpriseWeb.RecordLive`, flag `ont_record_page`), and who the redirect the address
  has always been (`AshEnterpriseWeb.RecordController`): everybody without the flag, and
  anyone signed out. They get the controller's own answer, and the page is never reached.
  """

  @behaviour Plug

  alias AshEnterprise.RecordPage
  alias AshEnterpriseWeb.RecordController

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    if RecordPage.on?(conn.assigns[:current_user]) do
      conn
    else
      conn |> RecordController.call(RecordController.init(:show)) |> Plug.Conn.halt()
    end
  end
end

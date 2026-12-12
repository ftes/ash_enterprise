defmodule AshEnterpriseWeb.Test.FieldLive do
  @moduledoc "A page of `AshEnterprise.Test.FieldExtension`, written by hand."

  use AshEnterpriseWeb, :live_view

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} page={@page}>
      <p id="field-page">{@surface.label}</p>
      <p><.link id="field-teams" navigate="/field/teams">Field teams</.link></p>
      <p><.link id="field-leave" navigate={~p"/app"}>All apps</.link></p>
    </Layouts.app>
    """
  end
end

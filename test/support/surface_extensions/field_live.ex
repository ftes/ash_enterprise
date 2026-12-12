defmodule AshEnterpriseWeb.Test.FieldLive do
  @moduledoc "A page of `AshEnterprise.Test.FieldExtension`, written by hand."

  use AshEnterpriseWeb, :live_view

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} page={@page}>
      <:rail>
        <ul class="space-y-2">
          <li><.link id="field-teams" navigate="/field/teams">Field teams</.link></li>
          <li><.link id="field-leave" navigate={~p"/app"}>All apps</.link></li>
        </ul>
      </:rail>
      <p id="field-page">{@surface.label}</p>
    </Layouts.app>
    """
  end
end

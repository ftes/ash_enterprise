defmodule AshEnterpriseWeb.Test.FaultyLive do
  @moduledoc "A page of `AshEnterprise.Test.FaultyExtension`, written by hand."

  use AshEnterpriseWeb, :live_view

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} page={@page}>
      <p id="faulty-page">{@surface.label}</p>
    </Layouts.app>
    """
  end
end

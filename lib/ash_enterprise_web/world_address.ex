defmodule AshEnterpriseWeb.WorldAddress do
  @moduledoc """
  The page a person gets when an address names a world (`?world=<ref>`, `AshEnterprise.Worlds`)
  that its page cannot show: that it only shows the live records, and none of them.

  `AshA2ui.World.Plug` decides which addresses get it, for every address of the browser
  pipeline and for every live navigation. A surface page that reads worlds (`worlds: true`,
  the registry's `worlds`) opens the world itself.
  """

  use AshEnterpriseWeb, :html

  attr :flash, :map, required: true
  attr :address, :string, required: true, doc: "the same address without the world"

  def refused(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div id="world-refused" class="space-y-4">
        <h1 class="font-display text-2xl">{gettext("No records are shown")}</h1>
        <p>
          {gettext(
            "This page only shows the live records, and its address asks for those of a scenario."
          )}
        </p>
        <.button href={@address} id="world-refused-live" variant="primary">
          {gettext("Show the live records")}
        </.button>
      </div>
    </Layouts.app>
    """
  end
end

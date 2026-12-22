defmodule AshEnterpriseWeb.Tour do
  @moduledoc """
  "Show me": a guide's tour of the surface the person is on, played on the page.

  A tour is the main persona's steps of a proven journey on one surface, each with the
  element it acts on (`AshEnterprise.Guides.tour/4`). The page plays it with
  ash_a2ui's tour player (`AshA2uiTour`, mounted once by the app layout), which stops
  and says so when an element is missing rather than pointing at something else.

  There are two ways in, and both read the tour as the signed-in person, for the
  surface they are on, never from anything the browser sent:

    * the command palette's "How do I…" group offers "Show me" beside each guide
      (`AshEnterpriseWeb.Shell`), and `play/3` pushes the tour onto the open page;
    * a guide's own "Show me" button opens the surface its main persona starts on
      with `?tour=<journey>`. As an `on_mount` hook of the surface pages, this module
      waits until the page has drawn its surface, then plays that tour, once.

  A journey that has no proven tour of the surface, or that the person may not read,
  plays nothing.
  """

  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1, push_event: 3]

  alias AshEnterprise.Guides
  alias AshEnterprise.Surfaces

  @event "a2ui:tour"

  @doc "The journey of the guide whose id is `id` (a string), as `Surfaces.guides/0` names it."
  @spec journey(String.t()) :: Guides.journey() | nil
  def journey(id) when is_binary(id) do
    Enum.find_value(Surfaces.guides(), fn %{journey: {_module, name} = journey} ->
      if Atom.to_string(name) == id, do: journey
    end)
  end

  @doc """
  Where a guide's "Show me" goes: the surface its main persona starts on, asking for
  its tour (`Guides.tour_surface/1`), or `nil` when it has none.
  """
  @spec show_me_path(Guides.journey()) :: String.t() | nil
  def show_me_path({_module, id} = journey) do
    with surface when surface != nil <- Guides.tour_surface(journey),
         %{path: path} <- Surfaces.fetch(surface) do
      path <> "?" <> URI.encode_query(%{"tour" => Atom.to_string(id)})
    else
      _no_surface -> nil
    end
  end

  @doc """
  Pushes the tour of the guide `id` for `surface` (a registry key), as `actor`, in the
  locale of the process, onto `socket`. A tour that cannot be shown leaves `socket` as it was.
  """
  @spec play(Phoenix.LiveView.Socket.t(), String.t(), atom() | String.t(), term()) ::
          Phoenix.LiveView.Socket.t()
  def play(socket, id, surface, actor) do
    locale = Gettext.get_locale(AshEnterpriseWeb.Gettext)

    with journey when journey != nil <- journey(id),
         {:ok, tour} <- Guides.tour(journey, surface, locale, actor) do
      push_event(socket, @event, %{tour: tour, options: %{}})
    else
      _no_tour -> socket
    end
  end

  def on_mount(:default, _params, _session, socket) do
    {:cont,
     socket
     |> attach_hook(:tour_param, :handle_params, &param/3)
     |> attach_hook(:tour_drawn, :handle_async, &drawn/3)
     |> attach_hook(:tour_play, :handle_info, &play_pending/2)}
  end

  # `?tour=<journey>` asks for a tour once the surface is drawn.
  defp param(%{"tour" => id}, _uri, socket) when is_binary(id),
    do: {:cont, Phoenix.Component.assign(socket, :tour_journey, id)}

  defp param(_params, _uri, socket), do: {:cont, socket}

  # The surface's messages are pushed by the renderer's own handle_async, which runs
  # after this hook; the message sent here arrives after they are on the wire.
  defp drawn(:ash_a2ui_surface, {:ok, _messages}, socket) do
    case socket.assigns[:tour_journey] do
      id when is_binary(id) and is_map_key(socket.assigns, :surface) ->
        if connected?(socket), do: send(self(), {:play_tour, id})
        {:cont, Phoenix.Component.assign(socket, :tour_journey, nil)}

      _none ->
        {:cont, socket}
    end
  end

  defp drawn(_name, _result, socket), do: {:cont, socket}

  defp play_pending({:play_tour, id}, socket) do
    case socket.assigns[:surface] do
      %{key: key} -> {:halt, play(socket, id, key, socket.assigns[:current_user])}
      _not_a_surface -> {:halt, socket}
    end
  end

  defp play_pending(_message, socket), do: {:cont, socket}
end

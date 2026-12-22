defmodule AshEnterpriseWeb.GuideLive do
  @moduledoc """
  The guide pages, one per guide in the registry (`AshEnterprise.Surfaces.guides/0`).

  Each is an `AshA2ui.LiveRenderer` with no UI module: its `ui` is the journey the
  guide shows, and its messages come from `AshEnterprise.Guides`, read in the
  request's locale. Its one action is "Show me", which opens the surface the journey's
  main persona starts on and asks for its tour (`AshEnterpriseWeb.Tour`). The module is named after the journey
  (`:revoke_a_leavers_access` is `AshEnterpriseWeb.GuideLive.RevokeALeaversAccess`),
  and the router routes it at the entry's `path`, `/app/guide/<journey>`, from the
  same list, so the Shell, the launcher and ACP find a guide as they find any
  surface.
  """

  for guide <- AshEnterprise.Surfaces.guides() do
    doc = "The guide at `#{guide.path}`, generated from its registry entry."

    body =
      quote do
        @moduledoc unquote(doc)

        use AshA2ui.LiveRenderer,
          ui: unquote(guide.journey),
          surface_fn: &AshEnterprise.Guides.surface/2,
          action_fn: &AshEnterpriseWeb.A2ui.Host.act/3,
          locale_fn: &AshEnterpriseWeb.Locale.live_locale/1,
          actor_fn: &AshEnterpriseWeb.SurfaceLive.actor/1,
          tenant_fn: &AshEnterpriseWeb.SurfaceLive.tenant/1

        @impl true
        def render(assigns), do: AshEnterpriseWeb.A2uiLive.Chrome.page(assigns)

        # The article's "Show me" button: which tour is this guide's, never the client's.
        @impl true
        def handle_event(
              "a2ui:message",
              %{"callAgentFunction" => %{"callFunction" => %{"args" => %{"name" => name}}}} =
                message,
              socket
            ) do
          with true <- name == AshEnterprise.Guides.show_me_action(),
               path when is_binary(path) <-
                 AshEnterpriseWeb.Tour.show_me_path(unquote(guide.journey)) do
            {:noreply, Phoenix.LiveView.push_navigate(socket, to: path)}
          else
            _not_show_me -> super("a2ui:message", message, socket)
          end
        end

        def handle_event(event, params, socket), do: super(event, params, socket)
      end

    Module.create(guide.live, body, Macro.Env.location(__ENV__))
  end
end

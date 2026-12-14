defmodule AshEnterpriseWeb.ErrorHTML do
  @moduledoc """
  This module is invoked by your endpoint in case of errors on HTML requests.

  See config/config.exs.

  A 503 is a page: what the request needed could not be read
  (`AshPlatform.Security.ActorContext.Unavailable`). It says, in the person's language, that
  the trouble is on our side and to try again. What failed is in the log and never here.
  Drawing it reads nothing, for the database may be what does not answer. Every other status
  is its plain text.
  """
  use AshEnterpriseWeb, :html

  alias AshEnterpriseWeb.Locale

  def render("503.html", assigns) do
    locale = locale(assigns[:conn])
    Gettext.put_locale(Locale.backend(), locale)

    Layouts.root(%{
      __changed__: nil,
      locale: locale,
      page_title: gettext("A problem on our side"),
      inner_content: unavailable(%{__changed__: nil})
    })
  end

  # The default is to render a plain text page based on
  # the template name. For example, "404.html" becomes
  # "Not Found".
  def render(template, _assigns) do
    Phoenix.Controller.status_message_from_template(template)
  end

  defp unavailable(assigns) do
    ~H"""
    <main id="unavailable" class="mx-auto max-w-xl space-y-4 px-4 py-24">
      <h1 class="font-display text-2xl">{gettext("This is a problem on our side")}</h1>
      <p>
        {gettext(
          "We could not open this page just now. It is not something you did. Wait a moment, then try again."
        )}
      </p>
      <%!-- An empty address is this page's own. --%>
      <.button href="" id="unavailable-retry" variant="primary">{gettext("Try again")}</.button>
    </main>
    """
  end

  # The request may have ended before `AshEnterpriseWeb.Plugs.PutLocale` ran: then the one
  # its session remembers, else what the browser asks for.
  defp locale(%Plug.Conn{assigns: %{locale: locale}}) when is_binary(locale), do: locale

  defp locale(%Plug.Conn{} = conn) do
    Locale.known(conn.private[:plug_session]["locale"]) ||
      Locale.resolve(
        accept_language: conn |> Plug.Conn.get_req_header("accept-language") |> List.first()
      )
  end

  defp locale(_no_request), do: Locale.default()
end

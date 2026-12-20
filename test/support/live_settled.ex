defmodule AshEnterpriseWeb.LiveSettled do
  @moduledoc """
  `Phoenix.LiveViewTest` whose interactions wait for the view's tasks.

  A LiveView hands its loads and its actions to tasks (ash_a2ui ADR 0058), so what a mount or
  an event starts has not happened when the call returns. A test that reads the database, or
  the page, straight after it wants the settled state; these wrappers wait for it
  (`render_async/2`) and return the page as it then is. A navigation (`{:error, ...}`) is
  returned as it came.

      use AshEnterpriseWeb.LiveSettled

  in place of `import Phoenix.LiveViewTest`. A test that is about the unsettled state (the
  skeleton before the load lands) imports `Phoenix.LiveViewTest` whole instead.
  """

  defmacro __using__(_opts) do
    quote do
      import Phoenix.LiveViewTest,
        except: [
          live: 2,
          render_click: 1,
          render_click: 2,
          render_click: 3,
          render_hook: 2,
          render_hook: 3,
          render_submit: 1,
          render_submit: 2,
          render_submit: 3,
          render_change: 1,
          render_change: 2,
          render_change: 3
        ]

      import AshEnterpriseWeb.LiveSettled
    end
  end

  @timeout 30_000

  # `Phoenix.LiveViewTest.live/2` is a macro that reads the calling test's `@endpoint`, so this
  # is one too, expanded in the test module.
  defmacro live(conn, path) do
    quote do
      AshEnterpriseWeb.LiveSettled.settled_mount(
        Phoenix.LiveViewTest.live(unquote(conn), unquote(path))
      )
    end
  end

  @doc false
  def settled_mount({:ok, view, _html}) do
    case settle(view) do
      {:error, _redirect} = navigation -> navigation
      html -> {:ok, view, html}
    end
  end

  def settled_mount(other), do: other

  def render_click(element, value \\ %{}),
    do: settled(element, Phoenix.LiveViewTest.render_click(element, value))

  def render_click(view, event, value),
    do: settled(view, Phoenix.LiveViewTest.render_click(view, event, value))

  def render_hook(view_or_element, event, value \\ %{}),
    do: settled(view_or_element, Phoenix.LiveViewTest.render_hook(view_or_element, event, value))

  def render_submit(element, value \\ %{}),
    do: settled(element, Phoenix.LiveViewTest.render_submit(element, value))

  def render_submit(view, event, value),
    do: settled(view, Phoenix.LiveViewTest.render_submit(view, event, value))

  def render_change(element, value \\ %{}),
    do: settled(element, Phoenix.LiveViewTest.render_change(element, value))

  def render_change(view, event, value),
    do: settled(view, Phoenix.LiveViewTest.render_change(view, event, value))

  defp settled(target, html) when is_binary(html), do: settle(target)
  defp settled(_target, navigation), do: navigation

  # The work an event or a mount starts may itself start more (a facts task whose handler starts
  # the count), and `render_async/2` waits for what is pending when it is called, so twice.
  # An element is waited on through its view: the event may have removed the element itself (the
  # link back to "now" is gone once it is followed), and `render_async/2` on an element looks its
  # selector up again.
  # A task's result may navigate away (a person who cannot open the page is sent back): the view
  # then ends with the redirect, which is returned the way a redirect made in the callback is.
  defp settle(%Phoenix.LiveViewTest.Element{proxy: proxy}),
    do: settle(%Phoenix.LiveViewTest.View{proxy: proxy})

  defp settle(target) do
    Phoenix.LiveViewTest.render_async(target, @timeout)
    Phoenix.LiveViewTest.render_async(target, @timeout)
  catch
    :exit, {{:shutdown, {kind, _opts} = redirect}, _call}
    when kind in [:live_redirect, :redirect] ->
      {:error, redirect}
  end
end

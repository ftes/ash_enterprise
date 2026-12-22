defmodule AshEnterpriseWeb.AttentionBadge do
  @moduledoc """
  The attention badge in the context band: the worst severity that is still active, how many
  items there are, and whether that is all that could be read (ADR 0092,
  `AshEnterprise.Attention.summary/1`).

  ## When it is read

  Once per page, beside it: `follow/2` starts the read when the page is connected, so no page
  waits for it, and the answer arrives on its own. Until then the badge says it is checking. A
  read that never answers leaves it saying so, and one that fails makes it say the answer is
  not known. Neither is ever drawn as nothing waiting.

  The answer is as old as the page, and the badge says when it was read. It does not follow
  what happens afterwards.

  ## What it says to whom

  It is counted as the person, and only from what they may read. Someone a source's door
  refuses sees the same badge as if that source were not there.

  The severity is a word first. Its colour and its icon repeat the word, and belong to
  severity alone: nothing here says anything about evidence.
  """

  use AshEnterpriseWeb, :html

  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1, start_async: 3]

  alias AshEnterprise.Attention
  alias AshEnterprise.Platform.LocalTime
  alias AshEnterprise.Security.ActorContext

  @async :attention_badge

  @type t :: :checking | :unknown | map()

  @doc "Puts the badge in the page chrome, and starts reading it when the page is connected."
  @spec follow(Phoenix.LiveView.Socket.t(), term()) :: Phoenix.LiveView.Socket.t()
  def follow(socket, nil), do: socket

  def follow(socket, actor) do
    socket = put(socket, :checking)

    if connected?(socket) do
      socket
      |> attach_hook(@async, :handle_async, &answered/3)
      |> start_async(@async, fn -> read(actor) end)
    else
      socket
    end
  end

  defp read(actor) do
    case Attention.summary(actor: actor, tenant: ActorContext.tenant(actor)) do
      {:ok, summary} -> summary
      {:error, _unreadable} -> :unknown
    end
  end

  # Public for the test of a read that dies.
  @doc false
  def answered(@async, {:ok, attention}, socket), do: {:halt, put(socket, attention)}
  def answered(@async, {:exit, _reason}, socket), do: {:halt, put(socket, :unknown)}
  def answered(_other, _result, socket), do: {:cont, socket}

  defp put(socket, attention),
    do: update(socket, :page, &Map.put(&1, :attention, attention))

  attr :attention, :any,
    required: true,
    doc: "`:checking`, `:unknown`, or `AshEnterprise.Attention.summary/1`'s answer"

  def badge(assigns) do
    assigns = assign(assigns, :state, state(assigns.attention))

    ~H"""
    <div id="context-attention" data-attention={@state} class="flex items-center gap-1.5">
      <dt class="opacity-70">{gettext("Attention")}</dt>
      <dd class="flex flex-wrap items-center gap-x-1.5">
        <.link
          id="context-attention-link"
          href={~p"/app/attention"}
          class={[
            "inline-flex items-center gap-1 rounded-full border-2 border-border px-2 font-heading focus-visible:outline-hidden focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background",
            colour(@state)
          ]}
        >
          <.icon name={icon_name(@state)} class="size-3.5" />
          {label(@attention)}
        </.link>
        <span :if={is_map(@attention) and @attention.unread?} id="context-attention-unread">
          {gettext("Not everything could be read.")}
        </span>
        <span :if={is_map(@attention)} class="opacity-70">
          {gettext("read at %{time}", time: LocalTime.time(@attention.read_at))}
        </span>
      </dd>
    </div>
    """
  end

  defp state(state) when state in [:checking, :unknown], do: state
  # Nothing was read but what could not be: there is no number to give, and no severity.
  defp state(%{count: 0, unread?: true}), do: :unknown
  defp state(%{worst: nil}), do: :none
  defp state(%{worst: severity}), do: severity

  defp label(:checking), do: gettext("checking")
  defp label(:unknown), do: gettext("not known")
  defp label(%{count: 0, unread?: true}), do: gettext("not known")
  defp label(%{worst: nil}), do: gettext("nothing waiting")

  # Some of it could not be read, so the count is a floor.
  defp label(%{worst: worst, count: count, unread?: true}),
    do: gettext("%{severity}, at least %{count}", severity: severity(worst), count: count)

  defp label(%{worst: worst, count: count, more?: true}),
    do: gettext("%{severity}, more than %{count}", severity: severity(worst), count: count)

  defp label(%{worst: worst, count: count}),
    do: gettext("%{severity}, %{count} in all", severity: severity(worst), count: count)

  defp severity(:critical), do: gettext("Critical")
  defp severity(:warning), do: gettext("Warning")
  defp severity(:caution), do: gettext("Caution")

  # Static strings so Tailwind's scanner sees every class.
  defp colour(:critical), do: "bg-red text-on-vivid"
  defp colour(:unknown), do: "bg-red text-on-vivid"
  defp colour(:warning), do: "bg-orange text-on-vivid"
  defp colour(:caution), do: "bg-yellow text-on-vivid"
  defp colour(_nothing_or_not_yet), do: "bg-secondary-background text-foreground"

  defp icon_name(:critical), do: "hero-exclamation-circle-micro"
  defp icon_name(:warning), do: "hero-exclamation-triangle-micro"
  defp icon_name(:caution), do: "hero-information-circle-micro"
  defp icon_name(:unknown), do: "hero-question-mark-circle-micro"
  defp icon_name(:checking), do: "hero-ellipsis-horizontal-micro"
  defp icon_name(:none), do: "hero-check-micro"
end

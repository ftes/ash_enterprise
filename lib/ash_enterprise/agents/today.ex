defmodule AshEnterprise.Agents.Today do
  @moduledoc """
  The operator's day at a glance — what the Today surface's reports and the
  ACP `today` prompt are made of. Every number is an ordinary read as the
  calling actor, under their policies; nothing here holds data of its own.

    * `agenda/1` — today's events (time, title, where, status);
    * `pulse/1` — approvals waiting, action items for today and still to
      sort, people who may be the same person (MDM's steward queue, when
      any), the next event, sync health per linked account, and whether the
      inbox and Slack are flowing;
    * `today_items/1` — the actor's own open action items for today;
    * `digest/1` — all of it, plus the latest morning brief and today's
      action items, as text.

  A read that fails (a missing grant, say) reports `unavailable` for its line
  rather than failing the whole day: a person opening Today wants the rest of
  their day even when one source is down.
  """

  require Ash.Query

  alias AshEnterprise.Agents.MorningBrief
  alias AshEnterprise.Bpmn.Actions.QueueDigest
  alias AshEnterprise.Canonical.Actions.AgendaDigest
  alias AshEnterprise.Canonical.{Admission, CalendarEvent, Conversation, Task}
  alias AshEnterprise.Integration.LinkedAccount
  alias AshEnterprise.Platform.LocalTime

  @no_brief "No morning brief yet today — say `compose brief` to compose one."

  @doc "Today's events as report rows."
  @spec agenda(keyword()) :: {:ok, [map()]} | {:error, term()}
  def agenda(opts) do
    with {:ok, events} <- AgendaDigest.events(:today, opts) do
      {:ok,
       Enum.map(events, fn event ->
         %{
           time: event.time_range,
           title: to_string(event.title),
           where: event.location && to_string(event.location),
           status: status(event.status)
         }
       end)}
    end
  end

  @doc "The day's signals as report rows: `%{signal:, value:}`."
  @spec pulse(keyword()) :: {:ok, [map()]}
  def pulse(opts) do
    rows =
      [approvals_row(opts), action_items_row(opts)] ++
        people_rows(opts) ++
        [next_event_row(opts)] ++
        account_rows(opts) ++ [inbox_row(:gmail, opts), inbox_row(:slack, opts)]

    {:ok, rows}
  end

  @doc "The whole day as text: brief, agenda, signals."
  @spec digest(keyword()) :: {:ok, String.t()}
  def digest(opts) do
    brief =
      case latest_brief(opts) do
        {:ok, %MorningBrief{} = brief} ->
          "#{brief.draft_text || "Morning brief for #{brief.brief_date} — not composed yet."}\n" <>
            "Status: #{brief_status(brief.status)}" <>
            if(brief.status == :pending_approval,
              do: " — say `approve brief` or `reject brief`.",
              else: ""
            ) <> if(brief.brief_date == LocalTime.today(), do: "", else: "\n" <> @no_brief)

        _none ->
          @no_brief
      end

    agenda =
      case AgendaDigest.events(:today, opts) do
        {:ok, events} -> AgendaDigest.render(:today, events)
        {:error, _} -> "Today — agenda unavailable."
      end

    {:ok, pulse} = pulse(opts)
    signals = Enum.map(pulse, &"  #{&1.signal}: #{&1.value}")

    {:ok, Enum.join([agenda, "", brief, "", today_items_text(opts), "", "Pulse" | signals], "\n")}
  end

  @doc """
  The actor's own open action items for today — planned for today, or due
  by tonight (`Task.due_today`), soonest due first.
  """
  def today_items(opts),
    do: Task.due_today(Keyword.merge(opts, authorize?: true, load: [:label]))

  defp today_items_text(opts) do
    case today_items(opts) do
      {:ok, []} ->
        "Today's action items — none. Say `todo` for the whole list."

      {:ok, tasks} ->
        Enum.join(
          ["Today's action items — #{length(tasks)}." | Enum.map(tasks, &item_line/1)],
          "\n"
        )

      {:error, _} ->
        "Today's action items — unavailable."
    end
  end

  defp item_line(%{due_at: nil} = task), do: "  - #{task.label}"
  defp item_line(task), do: "  - #{task.label}  · due #{LocalTime.stamp(task.due_at)}"

  # PROD-18: how much is on today's list, and how much is still unsorted.
  defp action_items_row(opts) do
    value =
      with {:ok, today} <- today_items(opts),
           {:ok, inbox} <-
             Task.mine(
               Keyword.merge(opts,
                 authorize?: true,
                 query: [filter: [status: :open, plan: :inbox]]
               )
             ) do
        # An unsorted item already due by tonight is counted once, as today's.
        today_ids = MapSet.new(today, & &1.id)
        inbox = Enum.reject(inbox, &MapSet.member?(today_ids, &1.id))

        case {length(today), length(inbox)} do
          {0, 0} -> {"nothing open", 0}
          {t, 0} -> {"#{t} for today", t}
          {0, i} -> {"#{i} in your inbox to sort", i}
          {t, i} -> {"#{t} for today · #{i} in your inbox", t + i}
        end
      else
        {:error, _} -> {"unavailable", 0}
      end

    %{signal: "Action items", value: elem(value, 0), count: elem(value, 1)}
  end

  @doc "The actor's most recent morning brief, with its draft rendered."
  def latest_brief(opts) do
    MorningBrief
    |> Ash.Query.for_read(:latest, %{}, opts)
    |> Ash.Query.load(:draft_text)
    |> Ash.Query.limit(1)
    |> Ash.read_one(opts)
  end

  @doc "How a brief's status reads."
  def brief_status(:pending_approval), do: "waiting for your approval"
  def brief_status(:approved), do: "approved"
  def brief_status(:rejected), do: "rejected"

  defp approvals_row(opts) do
    {value, count} =
      case QueueDigest.awaiting(opts) do
        {:ok, []} -> {"none waiting", 0}
        {:ok, [_] = tasks} -> {"1 waiting", length(tasks)}
        {:ok, tasks} -> {"#{length(tasks)} waiting", length(tasks)}
        {:error, _} -> {"unavailable", 0}
      end

    %{signal: "Approvals", value: value, count: count}
  end

  # PROD-9: people the MDM sweep thinks are one human, waiting for this
  # reader's verdict in the steward queue. Counts only; no line when there is
  # nothing to review (or nothing the reader may decide).
  defp people_rows(opts) do
    case AshEnterprise.Mdm.People.review_count(opts) do
      {:ok, 1} ->
        [
          %{
            signal: "People",
            value: "1 pair may be the same person — review",
            count: 1
          }
        ]

      {:ok, n} when n > 1 ->
        [
          %{
            signal: "People",
            value: "#{n} pairs may be the same person — review",
            count: n
          }
        ]

      _none_or_unavailable ->
        []
    end
  end

  defp next_event_row(opts) do
    value =
      CalendarEvent
      |> Ash.Query.for_read(:upcoming, %{}, opts)
      |> Ash.Query.filter(status != :cancelled)
      |> Ash.Query.load([:title, :when])
      |> Ash.Query.limit(1)
      |> Ash.read(opts)
      |> case do
        # `when` is text, so there is nothing to count: the row carries 0 and
        # the pulse chart leaves it out of the plot (it stays in the table).
        {:ok, [event]} -> {"#{event.when} — #{event.title}", 0}
        {:ok, []} -> {"nothing in the next two weeks", 0}
        {:error, _} -> {"unavailable", 0}
      end

    %{signal: "Next up", value: elem(value, 0), count: elem(value, 1)}
  end

  defp account_rows(opts) do
    LinkedAccount
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.load([:provider, :health, :last_sync])
    |> Ash.Query.sort(:provider_config_key)
    |> Ash.read(opts)
    |> case do
      {:ok, []} ->
        [%{signal: "Syncs", value: "no linked accounts", count: 0}]

      {:ok, accounts} ->
        Enum.map(accounts, fn account ->
          %{
            signal: "#{account.provider} sync",
            value: "#{account.health} · #{account.last_sync}",
            count: 1
          }
        end)

      {:error, _} ->
        [%{signal: "Syncs", value: "unavailable", count: 0}]
    end
  end

  defp inbox_row(system, opts) do
    label = if system == :gmail, do: "Inbox", else: "Slack"

    {value, conversation_count} = conversation_text(system, opts)

    %{signal: label, value: value, count: conversation_count}
  end

  defp conversation_text(system, opts) do
    Conversation
    |> Ash.Query.for_read(system, %{}, opts)
    |> Ash.count(opts)
    |> case do
      {:ok, count} -> {conversation_label(system, count), count}
      {:error, _} -> {"unavailable", 0}
    end
  end

  defp conversation_label(_system, 1), do: "1 conversation"

  defp conversation_label(system, 0) do
    if Admission.held?(system),
      do: "held back until zone admission (ADR 0042)",
      else: "no conversations yet"
  end

  defp conversation_label(_system, n), do: "#{n} conversations"

  defp status(:confirmed), do: ""
  defp status(other), do: to_string(other)

  @doc false
  def today_label, do: LocalTime.day(LocalTime.today())
end

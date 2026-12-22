defmodule AshEnterprise.Agents.Actions.ComposeToday do
  @moduledoc """
  `MorningBrief.compose_today`: open the actor's brief for a day and start the
  `morning.brief` process with it as subject. The process does the rest —
  composes the draft, opens the approval task on the owner, and records the
  decision (`priv/bpmn/morning_brief.bpmn`).

  Everything runs as the calling actor, under their policies: the brief is
  created with `start_for_date` (the owner is the actor, never an input) and
  the instance is started with the actor as `started_by`. The action is
  `transaction? true`, so a brief never exists without its process: if the
  start fails, the brief rolls back with it.

  No grant is needed for any of it: the action, the existing-brief read and
  `start_for_date` are self-service on `MorningBrief` (ADR 0052), bounded to
  the actor's own rows, so every active member can compose their own brief.

  ## Which definition

  `AshEnterprise.Process.Resolver.resolve/3` — the host's answer to "which
  `morning.brief` does this tenant run": its own bound copy if it has
  diverged, otherwise the platform baseline (`mix ash_enterprise.bpmn.publish`).
  `AshBpmn.start_instance/2` starts it by key, and
  `AshEnterprise.Process.DefinitionLoader` resolves the key and finds the
  definition in the platform organization while the instance runs. A tenant
  therefore needs nothing provisioned to run the baseline. (The
  event-triggered lane cannot do this yet — see `AshEnterprise.Process` — which is why this is an explicit start
  and not a subscription.)

  ## Idempotent

  One brief per owner per day (`one_per_owner_per_day`). A day that already
  has the actor's brief is reported, not recomposed: the process has no path
  from its approval task back to its compose step, and a second process on
  the same subject would open a second approval task.

  ## One brief waiting at a time

  A day's brief is a new subject, so the per-day rule above does not stop
  yesterday's undecided brief from waiting forever beside today's. The
  process declares `ash:recurrence` keyed on the brief's owner
  (`priv/bpmn/morning_brief.bpmn`), so the engine supersedes the owner's
  earlier run still waiting for approval when today's starts: its task
  closes and the instance records the run that replaced it. A task the owner
  has claimed is left with them (`AshBpmn.Runtime.Recurrence`).
  """

  use Ash.Resource.Actions.Implementation

  require Ash.Query

  alias AshEnterprise.Agents.{MorningBrief, Today}
  alias AshEnterprise.Platform.LocalTime

  @process "morning.brief"

  @impl true
  def run(input, _opts, context) do
    opts = Ash.Context.to_opts(context)
    date = input.arguments[:brief_date] || LocalTime.today()

    case existing(date, context.actor, opts) do
      {:ok, nil} -> compose(date, context, opts)
      {:ok, brief} -> {:ok, already(brief)}
      {:error, error} -> {:error, error}
    end
  end

  @doc "The actor's brief for `date`, or nil. Read as the actor."
  @spec existing(Date.t(), term(), keyword()) :: {:ok, struct() | nil} | {:error, term()}
  def existing(date, %{id: owner_id}, opts) do
    MorningBrief
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(owner_id == ^owner_id and brief_date == ^date)
    |> Ash.read_one(opts)
  end

  def existing(_date, _no_actor, _opts), do: {:ok, nil}

  defp compose(date, context, opts) do
    with :ok <- tenant(context.tenant),
         {:ok, brief} <- MorningBrief.start_for_date(date, opts),
         {:ok, _instance} <-
           AshBpmn.start_instance(AshEnterprise.Bpmn,
             process: @process,
             subject: brief,
             actor: context.actor,
             execution_context: :live,
             tenant: context.tenant
           ) do
      {:ok,
       "Composing your morning brief for #{LocalTime.day(date)}. " <>
         "It will wait for your approval — say `today` to read it."}
    end
  end

  defp tenant(nil), do: {:error, "a morning brief needs a tenant"}
  defp tenant(_tenant), do: :ok

  defp already(brief) do
    "You already have a morning brief for #{LocalTime.day(brief.brief_date)} " <>
      "(#{Today.brief_status(brief.status)}) — there is one per day. Say `today` to read it."
  end
end

defmodule AshEnterprise.Test.FootprintGate do
  @moduledoc """
  Fails the suite when a governed target writes outside its declared write footprint (ADR 0082).

  The invocation executor runs every target under `AshAgent.Effects.Footprint.watch/4`, which
  emits `[:ash_agent, :footprint, :undeclared]` for a write the target's footprint does not
  cover. The suite runs governed targets in many tests, so this gate collects every such event
  and, when the suite ends, prints each distinct one and turns the exit status into a failure.
  A write that is part of this application's machinery goes in the invocation resource's
  `footprint_machinery`; one that belongs to a target goes in that action's `edits`.
  """

  @event [:ash_agent, :footprint, :undeclared]
  @handler {__MODULE__, :collect}

  @doc "Starts collecting and registers the end-of-suite check."
  @spec start() :: :ok
  def start do
    {:ok, _pid} = Agent.start(fn -> MapSet.new() end, name: __MODULE__)

    :ok = :telemetry.attach(@handler, @event, &__MODULE__.record_undeclared/4, nil)
    ExUnit.after_suite(fn _result -> report() end)
  end

  @doc false
  def record_undeclared(_event, _measurements, metadata, _config) do
    Agent.update(
      __MODULE__,
      &MapSet.put(&1, {metadata.target, metadata.resource, metadata.action_type})
    )
  end

  @doc "The distinct undeclared writes seen so far, as `{target, resource, action_type}`."
  @spec seen() :: [{String.t(), module(), atom()}]
  def seen, do: __MODULE__ |> Agent.get(& &1) |> Enum.sort()

  defp report do
    case seen() do
      [] ->
        :ok

      writes ->
        lines =
          Enum.map_join(writes, "\n", fn {target, resource, type} ->
            "  #{target} wrote (#{type}) #{inspect(resource)}"
          end)

        IO.puts(
          :stderr,
          "\nGoverned targets wrote outside their footprint (ADR 0082). Declare the write in the " <>
            "action's `edits`, or list a machinery resource in the invocation's `footprint_machinery`:\n" <>
            lines
        )

        System.at_exit(fn _ -> exit({:shutdown, 1}) end)
    end
  end
end

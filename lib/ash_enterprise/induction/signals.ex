defmodule AshEnterprise.Induction.Signals do
  @moduledoc """
  The durable research run's signals (the synthesis plan's S4 harness):
  small envelopes — space, run reference, generation, stop reason, result
  digest — announced by the harness as its walks checkpoint and complete.
  Delivery carries references only: never a frontier, never a corpus line,
  never a record's value.

  Listeners are durability and observability work; the harness's own truth
  stays in the checkpoint rows (`AshEnterprise.SystemOne.InductionCheckpoint`).
  A signal never authorizes anything: the proposal a completed run feeds is
  filed through the ordinary ADR 0079 machinery, and its activation stays a
  person's act.
  """

  use Ash.Signals

  signals do
    signal :run_checkpointed do
      argument :space, :string, allow_nil?: false
      argument :run_ref, :string, allow_nil?: false
      argument :generation, :integer, allow_nil?: false
    end

    signal :run_completed do
      argument :space, :string, allow_nil?: false
      argument :run_ref, :string, allow_nil?: false
      argument :stop_reason, :string, allow_nil?: false
      argument :result_digest, :string, allow_nil?: false
    end
  end
end

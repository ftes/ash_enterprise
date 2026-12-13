defmodule AshEnterprise.Induction.RederiveWorker do
  @moduledoc """
  Runs the search of one `AshEnterprise.Induction.Rederivation`.

  A retry finds the walk's checkpoint and resumes it. One that finds it finished walks no
  second time, and files what it found unless that is filed already.
  """

  use Oban.Worker, queue: :induction, max_attempts: 3, unique: [period: :infinity, keys: [:id]]

  require Logger

  alias AshEnterprise.Induction.SleepWorker
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.SystemOne

  @impl true
  def perform(%Oban.Job{args: %{"id" => id, "tenant" => tenant}}) do
    opts = [actor: SystemActor.process(), tenant: tenant]

    with {:ok, row} <- SystemOne.get_induction_rederivation(id, [load: :run_ref] ++ opts),
         {:ok, reviewed} <-
           SystemOne.induction_checkpoint_for_ref(row.space, row.reviewed_run_ref, opts) do
      with {:ok, outcome} <- SleepWorker.rederive(row, reviewed, tenant) do
        Logger.info("rederive #{row.id}: #{outcome}")
        :ok
      end
    end
  end
end

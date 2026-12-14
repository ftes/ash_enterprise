defmodule AshEnterprise.Compliance.RuleTrial.Calculations.Refusal do
  @moduledoc """
  Why a draft cannot be put into force on its report, or nil: what
  `AshEnterprise.Compliance.RuleTrial.put_into_force` would answer, for a page that shows the
  act as unavailable and says why, in the reader's language. It answers for the actor it is
  loaded with, because the draft's authors get another answer than everybody else. The act
  asks again for itself.
  """

  use Ash.Resource.Calculation

  alias AshEnterprise.Compliance.RuleTrial.Gate

  @impl true
  def load(_query, _opts, _context) do
    [
      :organization_id,
      :rule_set_revision_id,
      :candidate_hash,
      :effective_hash,
      :error,
      :counts,
      :flips_digest
    ]
  end

  @impl true
  def calculate(trials, _opts, context), do: Enum.map(trials, &refusal(&1, context.actor))

  defp refusal(trial, actor) do
    with {:ok, revision} <- Gate.check(trial),
         :ok <- Gate.other_hands(revision, actor),
         0 <- Gate.missing(trial) do
      nil
    else
      {:error, refusal} -> Gate.message(refusal)
      n -> Gate.message({:unacknowledged, n})
    end
  end
end

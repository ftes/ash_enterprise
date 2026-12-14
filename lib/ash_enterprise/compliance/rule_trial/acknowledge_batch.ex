defmodule AshEnterprise.Compliance.RuleTrial.AcknowledgeBatch do
  @moduledoc """
  Several acknowledgements at once, all or none. Each one is
  `RuleTrialAcknowledgement.acknowledge` as the person asking, so each is checked as it would
  be alone, and a flip of high severity refuses the batch. A call from inside an agent's work
  says so in its context, which is handed on, or the batch would pass for the person's own.
  """

  use Ash.Resource.Actions.Implementation

  alias AshEnterprise.Compliance.{RuleTrialAcknowledgement, RuleTrialFlip}

  require Ash.Query

  @impl true
  def run(input, _opts, context) do
    ids = Enum.uniq(input.arguments.rule_trial_flip_ids)
    opts = Ash.Context.to_opts(context)

    with :ok <- one_report(ids, opts) do
      ids
      |> Enum.map(&%{rule_trial_flip_id: &1})
      |> Ash.bulk_create(
        RuleTrialAcknowledgement,
        :acknowledge,
        Keyword.merge(opts,
          context: Map.merge(opts[:context] || %{}, Map.take(input.context, [:ash_agent])),
          stop_on_error?: true,
          return_errors?: true
        )
      )
      |> case do
        %{status: :success} -> {:ok, length(ids)}
        %{errors: errors} -> {:error, errors}
      end
    end
  end

  defp one_report(ids, opts) do
    trials =
      RuleTrialFlip
      |> Ash.Query.filter(id in ^ids)
      |> Ash.read!(opts)
      |> Enum.uniq_by(& &1.rule_trial_id)

    if length(trials) > 1,
      do: {:error, "the flips are of #{length(trials)} rule trials; acknowledge one at a time"},
      else: :ok
  end
end

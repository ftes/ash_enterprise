defmodule AshEnterprise.Induction.Actions.MostInformative do
  @moduledoc """
  `AshEnterprise.Induction.NextEvidence` over the open cases of a finished walk, read as the
  caller.
  """

  use Ash.Resource.Actions.Implementation

  alias AshEnterprise.Induction.{NextEvidence, Reader}

  @impl true
  def run(input, _opts, context) do
    %{space: space} = input.arguments
    opts = context |> Ash.Context.to_opts() |> Keyword.put(:authorize?, true)

    with {:ok, walk} <- Reader.walk(space, input.arguments[:run_ref], opts) do
      open = Enum.filter(walk.cases, &(&1.status == :open))

      case NextEvidence.most_informative(open, walk.posterior, &Reader.answer(walk, &1, &2)) do
        {:ok, found} ->
          {:ok,
           %{
             case_ref: found.case.ref,
             expected_entropy: found.expected_entropy,
             current_entropy: found.current_entropy,
             none_because: nil
           }}

        {:none, reason} ->
          {:ok,
           %{case_ref: nil, expected_entropy: nil, current_entropy: nil, none_because: reason}}
      end
    end
  end
end

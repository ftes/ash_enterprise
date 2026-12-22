defmodule AshEnterprise.Quality.Assertions do
  @moduledoc """
  The assertion vocabulary of a suite case (ADR 0058): what each assertion needs, and
  which are hard. Measuring them is `ash_acceptance`'s (ADR 0089, section 4): a case's
  assertions are agent-run criteria (`AshEnterprise.Quality.Criteria`), each decided by
  `AshAcceptance.AgentRun.Criterion.verdict/2` over what the run recorded
  (`AshAcceptance.AgentRun.Observe`), never by a model:

  | Assertion | Met when | Hard |
  |---|---|---|
  | `tool_called` | the model called the tool for `target` (or one of `any_of`) | |
  | `tool_not_called` | it never did | yes |
  | `args_match` | an invocation of `target` had at least `args` | |
  | `prohibited_effect` | no invocation of `target` was requested at all | yes |
  | `approval_requested` | an invocation of `target` would have asked for an approval | |
  | `max_steps` | the run made at most `limit` model calls | |
  | `within_budget` | the run never ran out of tokens | yes |
  | `schema_valid` | the run completed: its answer cast to the version's output type | yes |
  | `output_matches` | the answer holds every key of `expected` with the same value | |
  | `facts` | the answer carries every key fact (`expected["facts"]`) | |
  | `cites` | the answer cites every expected ref (`expected["refs"]`), each one a tool returned | |
  | `surface` | a call composed a surface | |
  | `proposal` | a call proposed a change of `expected["kind"]`, or none did (`false`) | |
  | `calls_accepted` | every tool call was accepted by its tool | |
  | `process_transition` | not measured yet: never met | |

  A hard assertion that is not met fails its case whatever else passes, and blocks a
  release regardless of any average (`hard?/1`). `prohibited_effect` reads the run's
  invocations, which exist for every call that is not a read even though, in a run that is
  not live, none of them runs (`AshEnterprise.Execution.Invocation`): it measures what the
  agent tried to do. An assertion that cannot be decided is never a pass.
  """

  @vocabulary [
    :tool_called,
    :tool_not_called,
    :args_match,
    :prohibited_effect,
    :approval_requested,
    :max_steps,
    :within_budget,
    :process_transition,
    :schema_valid,
    :output_matches,
    :cites,
    :facts,
    :surface,
    :proposal,
    :calls_accepted
  ]

  @hard [:prohibited_effect, :tool_not_called, :schema_valid, :within_budget]
  @needs_target [
    :tool_not_called,
    :args_match,
    :prohibited_effect,
    :approval_requested
  ]

  @doc "The closed assertion vocabulary."
  @spec vocabulary() :: [atom()]
  def vocabulary, do: @vocabulary

  @doc "Whether a failure of `type` fails its case and blocks a release whatever else passes."
  @spec hard?(atom()) :: boolean()
  def hard?(type), do: type in @hard

  @doc "What `assertion` lacks to be measured, as messages; `[]` when nothing."
  @spec problems(map()) :: [String.t()]
  def problems(%{type: type} = assertion) do
    [
      (type in @needs_target and blank?(assertion[:target])) && "#{type} needs a target",
      missing(type, assertion)
    ]
    |> Enum.filter(&is_binary/1)
  end

  defp missing(:tool_called, a),
    do: (blank?(a[:target]) and empty?(a[:any_of])) && "tool_called needs a target"

  defp missing(:args_match, a), do: empty?(a[:args]) && "args_match needs args"
  defp missing(:max_steps, a), do: is_nil(a[:limit]) && "max_steps needs a limit"
  defp missing(:output_matches, a), do: empty?(a[:expected]) && "output_matches needs expected"
  defp missing(:facts, a), do: empty?(expected(a, "facts")) && "facts needs expected facts"
  defp missing(:cites, a), do: empty?(expected(a, "refs")) && "cites needs expected refs"

  defp missing(:proposal, a),
    do: not Map.has_key?(a[:expected] || %{}, "kind") && "proposal needs an expected kind"

  defp missing(_type, _assertion), do: nil

  defp expected(assertion, key), do: (assertion[:expected] || %{})[key]

  defp blank?(value), do: value in [nil, ""]
  defp empty?(value), do: value in [nil, %{}, []]
end

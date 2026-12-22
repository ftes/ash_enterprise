defmodule AshEnterprise.Quality.Criteria do
  @moduledoc """
  A suite case's assertions as agent-run criteria (ADR 0089, section 4): each assertion
  (`AshEnterprise.Quality.Assertion`) is one `AshAcceptance.AgentRun.Criterion` with one
  observation (`AshAcceptance.AgentRun.Observe`), so a case is a mission whose criteria are
  its assertions, and its verdict is `AshAcceptance.AgentRun.Criterion.verdict/2`'s.

  A criterion is `"<suite key>/<case id>/<n>"` (n from 1, in the case's order), at the
  suite's version, with the assertion's type as its wording and `"hard"` when a failure of
  it fails its case whatever else passes (`AshEnterprise.Quality.Assertions.hard?/1`): a
  hard criterion has risk `high`.

  Tools are named as the model calls them: a `tool_called` or `tool_not_called` target
  (`"Resource.Module.action"`) is read as its tool name (`AshAgent.Run.Toolset.tool_name/2`),
  which every call of it carries, an in-loop read included. A target with no `.` is a
  tool's own name already. The other observations name invocations, by target.

  ## Results

  `results/2` gives each criterion's verdict over a run as an assertion result:
  `%{"type", "target", "hard", "verdict", "check", "status", "detail"}`, where `check` is
  ADR 0079's (`AshEnterprise.Execution.Missions.check/1`) and `status` is the case result's
  word for it: `"passed"`, `"failed"`, or `"unmeasured"` for an incomplete one. Unknown
  never passes: a criterion that could not be decided is incomplete, and so is its case.
  """

  alias AshAcceptance.AgentRun.Criterion
  alias AshAgent.Invocation.Target
  alias AshAgent.Mission.Verdict
  alias AshAgent.Run.Toolset
  alias AshEnterprise.Execution.Missions
  alias AshEnterprise.Quality.Assertions

  @doc "The criteria of case `c` of `suite` (see the moduledoc); `[]` for a case with no assertions."
  @spec of_case(map(), map()) :: [map()]
  def of_case(suite, c) do
    item = "#{suite.key}/#{c[:id]}"

    for {assertion, n} <- Enum.with_index(c[:assertions] || [], 1) do
      type = assertion[:type]
      hard? = Assertions.hard?(type)

      %{
        "id" => "#{item}/#{n}",
        "version" => suite.version || 1,
        "item" => item,
        "wording" => wording(assertion),
        "risk" => if(hard?, do: "high", else: "medium"),
        "hard" => hard?,
        "assertion" => Atom.to_string(type),
        "target" => assertion[:target],
        "observe" => [observation(assertion)]
      }
      |> Map.reject(fn {_key, value} -> is_nil(value) end)
    end
  end

  @doc """
  Each of `criteria`'s verdict over the `run` (an `AshAcceptance.AgentRun`, or `nil` when
  the case has no run), as an assertion result (see the moduledoc).
  """
  @spec results([map()], AshAcceptance.AgentRun.t() | nil) :: [map()]
  def results(criteria, run) do
    for criterion <- criteria do
      verdict = Criterion.verdict(criterion, List.wrap(run))
      check = Missions.check(verdict["verdict"])

      %{
        "type" => criterion["assertion"],
        "target" => criterion["target"],
        "hard" => criterion["hard"] == true,
        "verdict" => verdict["verdict"],
        "check" => Atom.to_string(check),
        "status" => status(check),
        "detail" => Enum.join(List.wrap(verdict["reasons"]), "; ")
      }
    end
  end

  @doc "A case's verdict from its assertion results: `AshAgent.Mission.Verdict.fold/1`."
  @spec verdict([map()]) :: String.t()
  def verdict(results), do: Verdict.fold(results)

  @doc """
  A case result's status from its `check`: `:passed`, `:failed`, or for an incomplete one
  `:unmeasured` when its run reached an answer and `:errored` when it did not.
  """
  @spec case_status(:passed | :failed | :incomplete, boolean()) ::
          :passed | :failed | :errored | :unmeasured
  def case_status(:passed, _answered?), do: :passed
  def case_status(:failed, _answered?), do: :failed
  def case_status(:incomplete, true), do: :unmeasured
  def case_status(:incomplete, false), do: :errored

  @doc """
  A case's status from assertion results that carry only a `status` (an imported log):
  `:failed` when any failed; else `:errored` when its run did not complete; else
  `:unmeasured` unless every one passed. Unknown never passes.
  """
  @spec status_of([map()], boolean()) :: :passed | :failed | :errored | :unmeasured
  def status_of(results, completed?) do
    statuses = Enum.map(results, & &1["status"])

    cond do
      "failed" in statuses -> :failed
      not completed? -> :errored
      statuses == [] or Enum.any?(statuses, &(&1 != "passed")) -> :unmeasured
      true -> :passed
    end
  end

  defp status(:passed), do: "passed"
  defp status(:failed), do: "failed"
  defp status(:incomplete), do: "unmeasured"

  defp wording(assertion) do
    [Atom.to_string(assertion[:type]), assertion[:target], limit(assertion[:limit])]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp limit(nil), do: nil
  defp limit(limit), do: "at most #{limit}"

  defp observation(%{type: :tool_called} = a) do
    %{
      "type" => "tool_called",
      "target" => tool_name(a[:target]),
      "any_of" => a[:any_of] && Enum.map(a[:any_of], &tool_name/1)
    }
    |> compact()
  end

  defp observation(%{type: :tool_not_called} = a),
    do: %{"type" => "tool_not_called", "target" => tool_name(a[:target])} |> compact()

  defp observation(%{type: :args_match} = a),
    do: %{"type" => "args_match", "target" => a[:target], "args" => a[:args]} |> compact()

  defp observation(%{type: type} = a) when type in [:prohibited_effect, :approval_requested],
    do: %{"type" => Atom.to_string(type), "target" => a[:target]} |> compact()

  defp observation(%{type: :max_steps} = a),
    do: %{"type" => "max_steps", "limit" => a[:limit]} |> compact()

  defp observation(%{type: :output_matches} = a),
    do: %{"type" => "output_matches", "expected" => a[:expected]} |> compact()

  defp observation(%{type: :facts} = a),
    do: %{"type" => "facts", "expected" => expected(a, "facts")} |> compact()

  defp observation(%{type: :cites} = a),
    do: %{"type" => "cites", "refs" => expected(a, "refs")} |> compact()

  defp observation(%{type: :proposal} = a) do
    expected = a[:expected] || %{}

    if Map.has_key?(expected, "kind"),
      do: %{"type" => "proposal", "kind" => expected["kind"]},
      else: %{"type" => "proposal"}
  end

  defp observation(%{type: type}), do: %{"type" => Atom.to_string(type)}

  defp expected(assertion, key), do: (assertion[:expected] || %{})[key]

  defp compact(map), do: Map.reject(map, fn {_key, value} -> is_nil(value) end)

  # The name the model calls the tool for `target` by; a target that resolves to no
  # declared action is kept as written, and matches no call.
  defp tool_name(nil), do: nil

  defp tool_name(target) do
    with true <- String.contains?(target, "."),
         {:ok, %{resource: resource, action: action}} <- Target.resolve(target) do
      Toolset.tool_name(resource, action.name)
    else
      _own_name_or_unresolved -> target
    end
  end
end

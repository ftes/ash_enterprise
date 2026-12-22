defmodule AshEnterprise.Acceptance.ChecksGateTest do
  @moduledoc """
  The certify workflow's gate in (JRN-93), against a stubbed GitHub checks API: a commit
  is certified only when main holds it and every required check, and the Journeys job,
  completed with success on it. Everything else is refused, each case on its own: a
  check missing, queued, in progress, failed, cancelled, skipped, neutral, timed out or
  answered with an unknown conclusion; a ruleset that requires nothing; a commit main
  does not hold; an API that errors or answers another shape; a short SHA; no token.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Acceptance.ChecksGate

  @repo "owner/app"
  @commit String.duplicate("a", 40)
  @tree String.duplicate("b", 40)
  @journeys "Journeys (advisory)"
  @required ["Test suite (all shards)", "Compile, test, and check generated code"]

  defp run(name, status, conclusion, opts \\ []) do
    %{
      "id" => Keyword.get(opts, :id, :erlang.phash2({name, status, conclusion})),
      "name" => name,
      "status" => status,
      "conclusion" => conclusion,
      "started_at" => Keyword.get(opts, :started_at, "2026-12-03T10:00:00Z"),
      "details_url" =>
        Keyword.get(
          opts,
          :details_url,
          "https://github.com/#{@repo}/actions/runs/4242/job/9#{:erlang.phash2(name)}"
        )
    }
  end

  defp green, do: Enum.map(@required ++ [@journeys], &run(&1, "completed", "success"))

  defp rules(names) do
    [
      %{"type" => "deletion", "parameters" => %{}},
      %{
        "type" => "required_status_checks",
        "parameters" => %{
          "required_status_checks" => Enum.map(names, &%{"context" => &1}),
          "strict_required_status_checks_policy" => false
        }
      }
    ]
  end

  # A stub of the four endpoints the gate reads. `overrides` replaces one by path suffix.
  defp stub(runs, overrides) do
    name = :"gate_#{System.unique_integer([:positive])}"

    Req.Test.stub(name, fn conn ->
      path = conn.request_path
      answer = override(overrides, path) || default(path, conn, runs)
      respond(conn, answer)
    end)

    [token: "t", journeys_job: @journeys, req: [plug: {Req.Test, name}]]
  end

  defp override(overrides, path) do
    Enum.find_value(overrides, fn {suffix, answer} ->
      if String.contains?(path, suffix), do: answer
    end)
  end

  defp respond(conn, {status, body}),
    do: conn |> Plug.Conn.put_status(status) |> Req.Test.json(body)

  defp respond(conn, :transport_error), do: Req.Test.transport_error(conn, :econnrefused)

  defp default(path, conn, runs) do
    cond do
      String.contains?(path, "/compare/") ->
        {200, %{"status" => "ahead"}}

      String.ends_with?(path, "/rules/branches/main") ->
        {200, rules(@required)}

      String.ends_with?(path, "/check-runs") ->
        page = conn |> Plug.Conn.fetch_query_params() |> Map.get(:query_params) |> Map.get("page")
        page = String.to_integer(page || "1")
        slice = runs |> Enum.drop((page - 1) * 100) |> Enum.take(100)
        {200, %{"total_count" => length(runs), "check_runs" => slice}}

      String.contains?(path, "/git/commits/") ->
        {200, %{"sha" => @commit, "tree" => %{"sha" => @tree}}}
    end
  end

  defp check(runs, overrides \\ %{}, commit \\ @commit),
    do: ChecksGate.check(@repo, commit, stub(runs, overrides))

  defp refused!(result, says) do
    assert {:error, problems} = result

    assert Enum.any?(problems, &(&1 =~ says)),
           "no problem says #{inspect(says)}: #{inspect(problems)}"

    problems
  end

  test "a commit of main whose every required check and the Journeys job passed may be certified" do
    assert {:ok, passed} = check(green())
    assert passed.journeys_run_id == "4242"
    assert passed.tree_id == @tree
    assert passed.checks == Enum.sort(@required ++ [@journeys])
  end

  test "the Journeys job is wanted even though the rules do not require it" do
    runs = Enum.reject(green(), &(&1["name"] == @journeys))
    refused!(check(runs), "#{@journeys}: no check run of this name")
  end

  describe "a required check that did not pass refuses the commit" do
    for {status, conclusion, says} <- [
          {"queued", nil, ~s("queued", not completed)},
          {"in_progress", nil, ~s("in_progress", not completed)},
          {"pending", nil, ~s("pending", not completed)},
          {"completed", "failure", ~s(conclusion "failure")},
          {"completed", "cancelled", ~s(conclusion "cancelled")},
          {"completed", "skipped", ~s(conclusion "skipped")},
          {"completed", "neutral", ~s(conclusion "neutral")},
          {"completed", "timed_out", ~s(conclusion "timed_out")},
          {"completed", "action_required", ~s(conclusion "action_required")},
          {"completed", "stale", ~s(conclusion "stale")},
          {"completed", "something_new", ~s(conclusion "something_new")},
          {"completed", nil, "conclusion nil"}
        ] do
      test "#{status} #{inspect(conclusion)}" do
        name = hd(@required)

        runs =
          Enum.map(green(), fn r ->
            if r["name"] == name, do: run(name, unquote(status), unquote(conclusion)), else: r
          end)

        refused!(check(runs), "#{name}: ")
        refused!(check(runs), unquote(says))
      end
    end

    test "a missing required check" do
      runs = Enum.reject(green(), &(&1["name"] == hd(@required)))
      refused!(check(runs), "#{hd(@required)}: no check run of this name on the commit")
    end

    test "a check run with no status" do
      runs = [%{"name" => hd(@required), "id" => 1} | tl(green())]
      refused!(check(runs), "did not read")
    end

    test "the Journeys job failing" do
      runs =
        Enum.map(green(), fn r ->
          if r["name"] == @journeys, do: run(@journeys, "completed", "failure"), else: r
        end)

      refused!(check(runs), "#{@journeys}: completed with conclusion \"failure\"")
    end

    test "every problem is named, not only the first" do
      runs = [
        run(hd(@required), "in_progress", nil),
        run(Enum.at(@required, 1), "completed", "failure"),
        run(@journeys, "completed", "success")
      ]

      problems = refused!(check(runs), "in_progress")
      assert length(problems) == 2
    end
  end

  describe "the newest run of a check decides" do
    test "a check re-run to success after a failure passes" do
      name = hd(@required)

      runs = [
        run(name, "completed", "failure", id: 1, started_at: "2026-12-03T10:00:00Z"),
        run(name, "completed", "success", id: 2, started_at: "2026-12-03T11:00:00Z")
        | tl(green())
      ]

      assert {:ok, _} = check(runs)
    end

    test "a check re-run that is still going refuses, even after a pass" do
      name = hd(@required)

      runs = [
        run(name, "completed", "success", id: 1, started_at: "2026-12-03T10:00:00Z"),
        run(name, "in_progress", nil, id: 2, started_at: "2026-12-03T11:00:00Z")
        | tl(green())
      ]

      refused!(check(runs), "#{name}: \"in_progress\"")
    end
  end

  describe "the rules and the API" do
    test "a ruleset that requires nothing refuses: an empty list is not a pass" do
      refused!(check(green(), %{"/rules/branches/main" => {200, []}}), "require no check")
      refused!(check(green(), %{"/rules/branches/main" => {200, rules([])}}), "require no check")
      assert {:error, ["no check is required" <> _]} = ChecksGate.decide([], green())
    end

    test "the rules not read as a list refuse" do
      refused!(check(green(), %{"/rules/branches/main" => {200, %{"x" => 1}}}), "did not read")
    end

    test "check runs over several pages are all read" do
      filler = for i <- 1..150, do: run("other #{i}", "completed", "success", id: i)
      assert {:ok, _} = check(filler ++ green())
    end

    test "an API error refuses" do
      for {suffix, says} <- [
            {"/rules/branches/main", "rules of main: HTTP 500"},
            {"/check-runs", "check runs: HTTP 500"},
            {"/compare/", "compare the commit with main: HTTP 500"},
            {"/git/commits/", "tree: HTTP 500"}
          ] do
        refused!(check(green(), %{suffix => {500, %{"message" => "boom"}}}), says)
      end
    end

    test "an API that cannot be reached refuses" do
      refused!(check(green(), %{"/check-runs" => :transport_error}), "check runs")
    end

    test "check runs in another shape refuse" do
      refused!(check(green(), %{"/check-runs" => {200, %{"runs" => []}}}), "did not read")
    end

    test "a Journeys check run that names no workflow run refuses" do
      runs =
        Enum.map(green(), fn r ->
          if r["name"] == @journeys,
            do: run(@journeys, "completed", "success", details_url: "https://example.invalid/x"),
            else: r
        end)

      refused!(check(runs), "names no workflow run")
    end
  end

  describe "the commit" do
    test "a commit main does not hold is refused" do
      for status <- ["behind", "diverged"] do
        refused!(check(green(), %{"/compare/" => {200, %{"status" => status}}}), "not on main")
      end
    end

    test "a short or missing SHA is refused before anything is asked" do
      for commit <- ["abc123", nil, String.duplicate("A", 40)] do
        refused!(check(green(), %{}, commit), "full 40-hex SHA")
      end
    end

    test "no token is refused" do
      assert {:error, [problem]} =
               ChecksGate.check(@repo, @commit, journeys_job: @journeys, token: nil)

      assert problem =~ "no GitHub token"
    end
  end
end

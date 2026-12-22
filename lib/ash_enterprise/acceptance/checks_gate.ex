defmodule AshEnterprise.Acceptance.ChecksGate do
  @moduledoc """
  The certify workflow's first step: whether a commit may be certified at all. A
  certifying run is expensive and its evidence is the Journeys job's runs, so it starts
  only on a commit of `main` whose every required check, and the Journeys job, passed.

  `check/3` asks GitHub's REST API, with the workflow's own read-only token:

    * the commit is a full 40-hex SHA, and `main` contains it (`compare`);
    * the checks `main`'s rules require (`rules/branches/main`, every
      `required_status_checks` rule), plus the Journeys job
      (`config :ash_journeys, ci_job:`), whose first-attempt runs are the evidence;
    * every check run of the commit (`commits/<sha>/check-runs`, every page).

  `decide/2` is the rule, pure: for each wanted name, the newest check run of that name
  must be `completed` with conclusion `success`. Anything else refuses the commit, each
  problem named: a check that is missing, queued or in progress, failed, cancelled,
  skipped, neutral, timed out, or answered with a conclusion this code does not know.
  A ruleset that requires nothing is refused too: an empty list read from the API is not
  a pass. So is any API answer that is not a 200 with the expected shape.

  On success it answers the Journeys job's workflow run id (whose `journey-runs`
  artifact holds the evidence) and the commit's tree SHA.
  """

  # GAP: a certify gate-in shared by hosts (lukegalea/ash_acceptance#6). A downstream
  # host's certify workflow needs the same rule; it moves upstream at its second use.

  @sha ~r/\A[0-9a-f]{40}\z/
  @run_id ~r{/actions/runs/(\d+)(?:/|$)}

  @typedoc "What a certifiable commit is: the Journeys run that recorded its evidence, and its tree."
  @type passed :: %{journeys_run_id: String.t(), tree_id: String.t(), checks: [String.t()]}

  @doc """
  Whether `commit` of `repo` (`"owner/name"`) may be certified (see the moduledoc).
  `opts`: `token` (required), `journeys_job` (default: `config :ash_journeys, ci_job:`),
  `branch` (`"main"`), `req` (extra `Req` options, e.g. a `Req.Test` plug).
  """
  @spec check(String.t(), String.t(), keyword()) :: {:ok, passed()} | {:error, [String.t()]}
  def check(repo, commit, opts) do
    branch = Keyword.get(opts, :branch, "main")
    journeys = Keyword.get_lazy(opts, :journeys_job, &journeys_job/0)

    with :ok <- sha(commit),
         {:ok, req} <- client(repo, opts),
         :ok <- on_branch(req, commit, branch),
         {:ok, required} <- required(req, branch),
         {:ok, runs} <- check_runs(req, commit),
         {:ok, passed} <- decide(Enum.uniq(required ++ [journeys]), runs),
         {:ok, run_id} <- journeys_run_id(passed, journeys),
         {:ok, tree} <- tree(req, commit) do
      {:ok, %{journeys_run_id: run_id, tree_id: tree, checks: Map.keys(passed) |> Enum.sort()}}
    end
  end

  @doc "The Journeys job's check name (`config :ash_journeys, ci_job:`)."
  @spec journeys_job() :: String.t()
  def journeys_job, do: Application.fetch_env!(:ash_journeys, :ci_job)

  @doc """
  The rule (see the moduledoc): `wanted` check names against the commit's check runs (the
  API's JSON objects). `{:ok, %{name => run}}`, the newest run of each name, or `{:error,
  problems}`.
  """
  @spec decide([String.t()], [map()]) :: {:ok, %{String.t() => map()}} | {:error, [String.t()]}
  def decide([], _runs),
    do: {:error, ["no check is required, so nothing shows the commit is green"]}

  def decide(wanted, runs) when is_list(wanted) and is_list(runs) do
    newest =
      runs
      |> Enum.filter(&is_binary(&1["name"]))
      |> Enum.group_by(& &1["name"])
      |> Map.new(fn {name, rs} -> {name, Enum.max_by(rs, &order/1)} end)

    problems =
      for name <- wanted,
          problem = problem(name, newest[name]),
          problem != nil,
          do: problem

    if problems == [],
      do: {:ok, Map.take(newest, wanted)},
      else: {:error, problems}
  end

  # The newest run of a name: started last, then the highest id (a re-run's).
  defp order(run), do: {run["started_at"] || "", run["id"] || 0}

  defp problem(name, nil), do: "#{name}: no check run of this name on the commit"

  defp problem(name, %{"status" => "completed", "conclusion" => "success"}) when is_binary(name),
    do: nil

  defp problem(name, %{"status" => "completed", "conclusion" => conclusion}),
    do: "#{name}: completed with conclusion #{inspect(conclusion)}, not success"

  defp problem(name, %{"status" => status}) when is_binary(status),
    do: "#{name}: #{inspect(status)}, not completed"

  defp problem(name, _run), do: "#{name}: its check run did not read"

  defp journeys_run_id(passed, journeys) do
    url = get_in(passed, [journeys, "details_url"]) || ""

    case Regex.run(@run_id, url) do
      [_, id] -> {:ok, id}
      _ -> {:error, ["#{journeys}: its check run names no workflow run (#{inspect(url)})"]}
    end
  end

  defp sha(commit) when is_binary(commit) do
    if Regex.match?(@sha, commit),
      do: :ok,
      else: {:error, ["the commit is not a full 40-hex SHA: #{inspect(commit)}"]}
  end

  defp sha(other), do: {:error, ["the commit is not a full 40-hex SHA: #{inspect(other)}"]}

  defp client(repo, opts) do
    case opts[:token] do
      token when is_binary(token) and token != "" ->
        {:ok,
         Req.new(
           [
             base_url: "https://api.github.com/repos/#{repo}",
             auth: {:bearer, token},
             headers: [
               {"accept", "application/vnd.github+json"},
               {"x-github-api-version", "2022-11-28"}
             ],
             retry: false,
             receive_timeout: 30_000
           ] ++ Keyword.get(opts, :req, [])
         )}

      _ ->
        {:error, ["no GitHub token was given to read the commit's checks"]}
    end
  end

  defp on_branch(req, commit, branch) do
    case get(req, "/compare/#{commit}...#{branch}") do
      {:ok, %{"status" => status}} when status in ["identical", "ahead"] ->
        :ok

      {:ok, %{"status" => status}} ->
        {:error, ["the commit is not on #{branch} (#{branch} is #{status} of it)"]}

      {:ok, _other} ->
        {:error, ["the compare answer has no status"]}

      {:error, problem} ->
        {:error, ["could not compare the commit with #{branch}: #{problem}"]}
    end
  end

  defp required(req, branch) do
    case get(req, "/rules/branches/#{branch}") do
      {:ok, rules} when is_list(rules) ->
        names =
          for %{"type" => "required_status_checks", "parameters" => params} <- rules,
              %{"context" => name} <- params["required_status_checks"] || [],
              is_binary(name),
              uniq: true,
              do: name

        if names == [],
          do:
            {:error,
             ["the rules of #{branch} require no check, so nothing shows the commit is green"]},
          else: {:ok, names}

      {:ok, _other} ->
        {:error, ["the rules of #{branch} did not read as a list"]}

      {:error, problem} ->
        {:error, ["could not read the rules of #{branch}: #{problem}"]}
    end
  end

  defp check_runs(req, commit, page \\ 1, acc \\ []) do
    case get(req, "/commits/#{commit}/check-runs", params: [per_page: 100, page: page]) do
      {:ok, %{"check_runs" => runs, "total_count" => total}}
      when is_list(runs) and is_integer(total) ->
        acc = acc ++ runs

        if runs != [] and length(acc) < total,
          do: check_runs(req, commit, page + 1, acc),
          else: {:ok, acc}

      {:ok, _other} ->
        {:error, ["the commit's check runs did not read"]}

      {:error, problem} ->
        {:error, ["could not read the commit's check runs: #{problem}"]}
    end
  end

  defp tree(req, commit) do
    case get(req, "/git/commits/#{commit}") do
      {:ok, %{"tree" => %{"sha" => tree}}} when is_binary(tree) ->
        if Regex.match?(@sha, tree),
          do: {:ok, tree},
          else: {:error, ["the commit's tree is not a full SHA"]}

      {:ok, _other} ->
        {:error, ["the commit names no tree"]}

      {:error, problem} ->
        {:error, ["could not read the commit's tree: #{problem}"]}
    end
  end

  defp get(req, path, opts \\ []) do
    case Req.get(req, [url: path] ++ opts) do
      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) or is_list(body) ->
        {:ok, body}

      {:ok, %Req.Response{status: status}} ->
        {:error, "HTTP #{status} from #{path}"}

      {:error, exception} ->
        {:error, Exception.message(exception)}
    end
  end
end

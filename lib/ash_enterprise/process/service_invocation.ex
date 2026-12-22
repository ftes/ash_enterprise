defmodule AshEnterprise.Process.ServiceInvocation do
  @moduledoc """
  A service task whose action is a declared target, run through its invocation (ADR 0055).

  `AshEnterprise.Process.ActionInvoker` hands an entry that names a target here. The task
  does not call the action: it asks for it with `AshEnterprise.Execution.invoke/4`, so the
  act has one `AshEnterprise.Execution.Invocation` row like any other caller's, with the
  same identity, sealing, typed failure and record of what it answered.

  ## The key, and what a redelivery gets

  The engine gives every execution of a node a key, `{instance_id, token_id, node_id}`,
  the same for each redelivery of that execution (an Oban retry, a claim taken back from a
  worker that died, `AshBpmn.retry_instance/2`) and new for the next one (a loop back to
  the node, another instance of a multi-instance task). The invocation key is that key
  written out, `bpmn:<instance>:<token>:<node>`, and the instance and node are its parent.
  A redelivery asks again under the same key, gets the same row back, and returns what the
  row recorded: the target runs once.

  ## Who it runs as

  The person who started the instance (`started_by_id`), never the platform's `process`
  actor (D5 of ADR 0055). They are rebuilt from their grant rows when the task asks, and
  again when the invocation is claimed, so a person who has lost their role or their
  account since starting the process stops it here. An instance with no starter has no
  one to run as, and the task fails.

  A process a standing-grant recipe started is the exception (ADR 0069): its steps run as
  the `recipe_runner` automation principal acting for the person who published that
  version of the recipe, never for whoever caused the event or started the instance
  (`AshEnterprise.Process.RecipeAuthority` decides, from the dispatch row, and hands this
  the requester). The invocation records that principal, and every claim rebuilds it as the
  intersection of the two (`AshEnterprise.Execution.Identity`), in the instance's tenant.

  ## What may be named, and how it runs

  Only a target that needs no approval and writes only to this application
  (`approval: :none`, `open_world?: false`): it runs inline, in the advance job that
  reached the node, and the token moves on with its answer. A target that needs an
  approval is a user task in the diagram, not a service task; one that reaches outside
  is a send task and a receive task. `runnable/1` says which, and the registry is
  checked against it when a diagram is published.

  ## What the engine sees

  | The invocation | The engine |
  |---|---|
  | `succeeded` | `{:ok, outputs}`: a generic target's map, or the record it wrote (`resource`, `id`), for the diagram to promote from |
  | `failed`, `failure_class: :business` | `{:error, {:bpmn_error, code, %{"invocation_id" => id}}}`, which an error boundary with that `errorCode` catches |
  | any other final outcome | an error: the node is retried and its instance fails, each retry getting the same answer |
  | still not final (a backoff, or another worker past the wait) | an error, so the node is retried until it is |

  ## When another worker runs it

  The request enqueues a job for the row in its own transaction, so that an invocation whose
  requester dies still runs. That job can claim the row before the step that asked does, and
  then the step waits for it here, as long as it would have spent running the target itself.
  It claims nothing while the other worker's lease holds, so the target still runs once, and
  answers with what the row recorded. A lease that runs out while it waits is a worker that
  is gone: the step claims the row then, by the same rule as any other worker.

  The wait ends a minute before the engine would take the step's own claim for abandoned
  (`AshBpmn.Config.claim_timeout/0`). A row still held then is an error like the others, and
  costs the node one of its attempts.
  """

  import Ash.Expr, only: [expr: 1]

  require Ash.Query

  alias AshAgent.Invocation.{Changes.Claim, Failure, Target}
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Identity
  alias AshEnterprise.Faults
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.EngineContext

  # How often a step reads again a row another worker holds. Read, not waited for on the row's
  # topic: the caller may be a process with a mailbox and subscriptions of its own.
  @reread_ms 250

  @doc """
  Runs the target `{resource, action}` for the service task `ctx` describes, with the
  task's subject as its `"id"` and its declared inputs as the rest of its arguments.
  """
  @spec run({Ash.Resource.t(), atom()}, map(), :starter | map()) ::
          {:ok, map()} | {:error, {:bpmn_error, String.t(), map()}} | {:error, term()}
  def run({resource, action}, ctx, authority \\ :starter) do
    name = Target.name(resource, action)
    tenant = tenant(ctx, authority)

    with :ok <- runnable(name),
         {:ok, base, parent} <- position(ctx),
         key = round_key(base, ctx, tenant),
         {:ok, starter} <- requester(ctx[:instance], tenant, authority),
         {:ok, row} <-
           Execution.invoke(name, args(ctx), %{key: key, parent: parent},
             actor: starter,
             tenant: tenant
           ),
         {:ok, row} <- settle(row, tenant) do
      # The invocation is final and the engine has not yet recorded the advance: a worker
      # dying here leaves a redelivery to find the recorded answer.
      Faults.point(:process_invocation_settled, instance_id(ctx))
      answer(row)
    end
  end

  @doc """
  Whether a process may run `target` (`"Resource.action"`) as a service task: it needs no
  approval and reaches nothing outside this application.
  """
  @spec runnable(String.t()) :: :ok | {:error, {:not_a_service_task_target, String.t(), atom()}}
  def runnable(target) do
    case Target.resolve(target) do
      {:ok, %{effect: %{approval: approval}}} when approval != :none ->
        {:error, {:not_a_service_task_target, target, :needs_approval}}

      {:ok, %{effect: %{open_world?: true}}} ->
        {:error, {:not_a_service_task_target, target, :open_world}}

      {:ok, _target} ->
        :ok

      {:error, _message} ->
        {:error, {:not_a_service_task_target, target, :undeclared}}
    end
  end

  @doc "The invocation key of the service task the engine key names: `bpmn:<instance>:<token>:<node>`."
  @spec key({Ash.UUID.t(), Ash.UUID.t(), String.t()}) :: String.t()
  def key({instance_id, token_id, node_id}), do: "bpmn:#{instance_id}:#{token_id}:#{node_id}"

  @doc false
  def position(%{invocation_key: {instance_id, _token_id, node_id} = engine_key}),
    do:
      {:ok, key(engine_key),
       %{"process_instance_id" => instance_id, "process_node_id" => node_id}}

  def position(_ctx), do: {:error, :no_invocation_key}

  @doc """
  The trigger depth of the instance a `bpmn:<instance>:<token>:<node>` invocation key
  names, or nil when the key names no instance this tenant can read.

  For a target executed after the service task's job has moved on (by another worker),
  where the process scope `ActionInvoker` opened is gone: the audit row of what it writes
  still names the hop. One read of the instance, by id.
  """
  @spec trigger_depth(String.t(), term()) :: non_neg_integer() | nil
  def trigger_depth("bpmn:" <> rest, tenant) do
    with [instance_id | _] <- String.split(rest, ":"),
         {:ok, _} <- Ecto.UUID.cast(instance_id),
         {:ok, %{trigger_depth: depth}} <-
           AshEnterprise.Bpmn.Instance
           |> Ash.Query.for_read(:read, %{}, actor: SystemActor.process(), tenant: tenant)
           |> Ash.Query.filter(id == ^instance_id)
           |> Ash.read_one() do
      depth
    else
      _ -> nil
    end
  end

  def trigger_depth(_key, _tenant), do: nil

  # An operator's `AshBpmn.retry_instance/2` reactivates the same token, so the engine's key
  # is the key of the attempt that failed, and asking under it again would be answered with
  # the failure it recorded. A failure is final, so such an answer could never change. The
  # retry is told apart from a redelivery by the token's attempts: the engine's budget is
  # kept across a redelivery and reset by a retry, so a token on its first claim whose key
  # already holds a failed answer has been retried. It asks under the key's next round
  # (`<key>:r1`, `:r2`, ...), and the earlier refusals stay on record.
  defp round_key(base, ctx, tenant) do
    retried? = (ctx.token.attempts || 0) <= 1

    case latest_round(base, tenant) do
      {nil, _row} -> base
      {round, %{status: :failed}} when retried? -> round_name(base, round + 1)
      {round, _row} -> round_name(base, round)
    end
  end

  defp round_name(base, 0), do: base
  defp round_name(base, round), do: "#{base}:r#{round}"

  defp latest_round(base, tenant) do
    [query: [filter: expr(contains(invocation_key, ^base))], authorize?: false, tenant: tenant]
    |> Execution.list_invocations!()
    |> Enum.map(&{round_of(&1.invocation_key, base), &1})
    |> Enum.max_by(&elem(&1, 0), fn -> {nil, nil} end)
  end

  defp round_of(key, base) do
    case String.replace_prefix(key, base, "") do
      "" -> 0
      ":r" <> round -> String.to_integer(round)
    end
  end

  # Under a standing grant the requester is the one `RecipeAuthority` rebuilt for this step,
  # in the instance's tenant; otherwise it is the instance's starter.
  defp tenant(_ctx, %{authority: :standing_grant, tenant: tenant}), do: tenant
  defp tenant(ctx, _authority), do: EngineContext.tenant(ctx)

  defp instance_id(%{instance: %{id: id}}), do: id
  defp instance_id(_ctx), do: nil

  defp requester(_instance, _tenant, %{authority: :standing_grant, requester: requester}),
    do: {:ok, requester}

  defp requester(instance, tenant, :starter), do: starter(instance, tenant)

  @doc false
  def starter(%{started_by_id: id}, tenant) when is_binary(id) do
    case Identity.person_actor(id, tenant) do
      {:ok, actor} -> {:ok, actor}
      {:error, reason} -> {:error, {:starter_has_no_authority, reason}}
    end
  end

  def starter(_instance, _tenant), do: {:error, {:starter_has_no_authority, :no_starter}}

  defp args(ctx) do
    inputs = if is_map(ctx[:inputs]), do: ctx[:inputs], else: %{}

    case ctx[:subject] do
      %{id: id} -> Map.put(inputs, "id", id)
      _none -> inputs
    end
  end

  # A ready row runs here and now, in this job, as the job runner runs it. One another worker
  # holds is read again until that worker is done with it; any other row is as far as it will
  # get from here.
  defp settle(row, tenant) do
    wait_ms = :timer.seconds(max(AshBpmn.Config.claim_timeout() - 60, 0))

    settle_by(
      row,
      [actor: SystemActor.oban(), tenant: tenant],
      System.monotonic_time(:millisecond) + wait_ms
    )
  end

  defp settle_by(row, opts, deadline) do
    with {:ok, _outcome} <- execute(row, opts),
         {:ok, row} <- Execution.get_invocation(row.id, Keyword.put(opts, :load, [:result])) do
      if unsettled?(row) and System.monotonic_time(:millisecond) < deadline do
        Process.sleep(@reread_ms)
        settle_by(row, opts, deadline)
      else
        {:ok, row}
      end
    end
  end

  # Held by another worker, or made ready again because that worker was gone. A row ready
  # after a backoff is not claimable until then, and is the engine's to retry.
  defp unsettled?(%{status: :executing}), do: true
  defp unsettled?(%{status: :ready} = row), do: Claim.claimable?(row, DateTime.utc_now())
  defp unsettled?(_row), do: false

  defp execute(%{status: :ready, id: id}, opts),
    do: Execution.execute_invocation(%{"id" => id}, opts)

  # Claimable only once the lease of the worker holding it has run out.
  defp execute(%{status: :executing, id: id} = row, opts) do
    if Claim.claimable?(row, DateTime.utc_now()),
      do: Execution.execute_invocation(%{"id" => id}, opts),
      else: {:ok, :executing}
  end

  defp execute(row, _opts), do: {:ok, row.status}

  defp answer(row) do
    case Failure.bpmn(row) do
      :completed ->
        {:ok, outputs(row.result)}

      {:error, {:bpmn_error, code, _}} ->
        {:error, {:bpmn_error, code, %{"invocation_id" => row.id}}}

      {:error, {:incident, class, code}} ->
        {:error, {:invocation_failed, row.id, class, code}}

      :waiting ->
        {:error, {:invocation_not_final, row.id, row.status}}
    end
  end

  defp outputs(%{"value" => value}) when is_map(value), do: value
  defp outputs(result) when is_map(result), do: result
  defp outputs(_none), do: %{}
end

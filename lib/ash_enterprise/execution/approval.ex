defmodule AshEnterprise.Execution.Approval do
  @moduledoc """
  Who approves an invocation, and whether they still may (ADR 0055, "Approval binding").

  What an approval binds is the fragment's: `request` records the request's
  `authorization_details` (RFC 9396), their `approval_digest` and `approval_expires_at`,
  and `apply_decision` and every `claim` find the row `stale` when the digest recomputed
  from the row, the target as declared now and the subject as it stands now no longer
  matches, or the approval has expired (`AshAgent.Invocation.Approval`). This module
  answers the rest, from the target's effects declaration as it was snapshotted on the
  row:

    * **The task.** One standalone `HumanTask` per invocation, under the static key
      `"invocation.approval"` (one invocation has one approval, and the engine allows one
      live task per subject and key), opened by `request` through
      `AshEnterprise.Execution.Changes.RequestApproval`, decided through the existing
      `HumanTask.approve` and `reject` doors, and applied by the `:apply_decision`
      trigger (`AshEnterprise.Execution.Changes.ReadApproval`). Never `on_complete`.
      An approver may instead ask the requester for more information
      (`HumanTask.request_info`, `AshEnterprise.Execution.InfoRequest`); the row's
      next approval task opens when they have answered.
    * **The rule.** Who may decide is the package's
      (`AshAgent.Approval.Posture`, through `AshAgent.Invocation.Approval.rule/2`):
      under `:standard` four eyes — another holder of the declaration's
      `approver_role`, the requester excluded; under `:small_team` the requester
      may decide their own request when they hold that role, and any
      administrator (the requester included) when nobody holds it; under
      `:implementation` the requester confirms, until the posture's end date
      passes. An effect declared `posture_floor?: true` keeps `:standard`
      behaviour under every posture, and agents and automation principals are
      never candidates. The posture in force, the role's holders and the
      administrators are facts this host answers through
      `AshEnterprise.Execution.Authority`. A `:confirm` target is the same under
      every posture: a holder of its `approver_role` confirms it when it names one,
      otherwise the person who asked. Candidates are people: an
      automation principal holds no person's role, so it never approves.
    * **Authority now.** `approver_holds?/2`: the approver is still an active member of
      the invocation's tenant and, from a freshly built `ActorContext`, still a
      candidate under the rule in force now (directly or through a team), and not
      excluded from it. Asked when the decision is applied and again at every claim;
      claim logic, not a policy check, so it reads.
  """

  require Ash.Query

  alias AshEnterprise.Execution.{Identity, Invocation}
  alias AshEnterprise.Process.AssignmentResolver
  alias AshEnterprise.Security.ActorContext

  @key "invocation.approval"

  @doc "The standalone task key an approval is opened under."
  @spec key() :: String.t()
  def key, do: @key

  @doc """
  The approval rule for `invocation` under the posture in force in its tenant:
  `AshAgent.Invocation.Approval.rule/2`, which asks
  `AshEnterprise.Execution.Authority` for the posture and the facts.
  """
  @spec rule(Ash.Resource.record()) :: AshAgent.Approval.Posture.rule()
  def rule(invocation),
    do: AshAgent.Invocation.Approval.rule(invocation, tenant: invocation.organization_id)

  @doc """
  The options `AshBpmn.Changes.RequireApproval` opens the approval task with,
  for a request as it will be written (`row`: its target, the effects
  declaration as the fragment snapshotted it, the mode, the executing
  principal, the owner and the tenant), under the posture in force
  (`rule/1`).
  """
  @spec task_options(Invocation.t()) :: keyword()
  def task_options(row) do
    rule = rule(row)

    [
      key: @key,
      name: "Approve #{short_name(row.target)}",
      outcomes: [:approved, :rejected, :request_info],
      candidates: candidates(row, rule),
      excluding: excluding(rule),
      expire_in: expire_in(row.effects)
    ]
  end

  @doc """
  Whether `approver_id` may still approve `invocation`: an active member of its tenant,
  still a candidate for its approval under the rule in force (`rule/1`) — their user or
  one of their teams — and not excluded from it.
  """
  @spec approver_holds?(Ash.Resource.record(), Ash.UUID.t() | nil) :: boolean()
  def approver_holds?(_invocation, nil), do: false

  def approver_holds?(invocation, approver_id) do
    tenant = invocation.organization_id
    ctx = %{subject: invocation, actor: nil, tenant: tenant}
    rule = rule(invocation)

    with {:ok, approver} <-
           Identity.actor_for(%{
             executing_principal: %{type: :person, id: approver_id},
             organization_id: tenant
           }),
         {:ok, candidates} <- AssignmentResolver.candidates(candidates(invocation, rule), ctx),
         {:ok, excluded} <- AssignmentResolver.exclusions(excluding(rule), ctx) do
      principal_ids = ActorContext.for_actor(approver).principal_ids

      approver_id not in excluded and Enum.any?(candidates, &(&1.id in principal_ids))
    else
      _no_authority -> false
    end
  end

  @typedoc """
  Where one person stands on an invocation's approval task (`standing/3`):

    * `decide?`: they may decide it and their decision would hold — the task
      names them (the engine's candidacy, `AshBpmn.Candidacy`) and
      `approver_holds?/2` is true for them now;
    * `reason`: why not, when they may not (`nil` when they may, or the task is
      no longer waiting):
      * `:requester` — they asked for it, and the rule in force excludes the
        requester (four eyes);
      * `:posture_changed` — the rule in force names them, but the task does
        not: it keeps the candidates it was opened with;
      * `:would_not_hold` — the task names them, but under the rule in force
        their decision would not hold;
      * `:not_candidate` — the rule in force does not name them (they do not
        hold the approver role, or the requester alone confirms);
    * `nobody?`: the task is waiting and nobody it names may decide it now —
      no candidate left;
    * `invocation_id`: the invocation it decides;
    * `requester?`: they asked for it;
    * `posture`, `floor?`, `pool` and `role`: the posture in force, whether the
      declaration keeps four eyes under every posture, the pool the rule names
      (`AshAgent.Approval.Posture.rule/3`) and the role it is drawn from, for
      the words.
  """
  @type standing :: %{
          decide?: boolean(),
          reason: :requester | :posture_changed | :would_not_hold | :not_candidate | nil,
          nobody?: boolean(),
          invocation_id: Ash.UUID.t(),
          requester?: boolean(),
          posture: AshAgent.Approval.Posture.posture(),
          floor?: boolean(),
          pool: :approver_role | :administrators | :requester | nil,
          role: String.t() | nil
        }

  @doc """
  Where `person_id` stands on `task`, `invocation`'s approval task: whether they
  may decide it, and if not, why, and whether anyone may.

  The same rule the decision uses, asked the same way: the engine's candidacy for
  the task (who it names, who it excludes, who holds it), and `approver_holds?/2`,
  which `ReadApproval` and every claim ask, under the rule in force (`rule/1`).
  It explains and decides nothing: the doors (`HumanTask.approve`, `reject`) and
  the decision's application check again. Reads as the engine, in the
  invocation's tenant; never from a policy check.

  A candidate row naming a team counts as someone who may decide: whether one of
  its members still may is left to the claim.
  """
  @spec standing(Ash.Resource.record(), Ash.Resource.record(), Ash.UUID.t() | nil) ::
          standing()
  def standing(invocation, task, person_id) do
    rule = rule(invocation)
    holds? = approver_holds?(invocation, person_id)
    named? = task_names?(task, person_id)
    requester? = not is_nil(person_id) and person_id == invocation.owner_id
    waiting? = task.status in [:open, :claimed]

    %{
      decide?: waiting? and named? and holds?,
      reason: if(waiting?, do: reason(rule, requester?, named?, holds?)),
      nobody?: waiting? and not anyone_may?(invocation, task),
      invocation_id: invocation.id,
      requester?: requester?,
      posture: posture_in_force(invocation),
      floor?: floor?(invocation.effects),
      pool: pool(rule),
      role: pool_role(invocation, rule)
    }
  end

  defp reason(_rule, _requester?, true, true), do: nil
  defp reason(%{exclude_requester?: true}, true, _named?, _holds?), do: :requester
  defp reason(_rule, _requester?, false, true), do: :posture_changed
  defp reason(_rule, _requester?, true, false), do: :would_not_hold
  defp reason(_rule, _requester?, false, false), do: :not_candidate

  # The rule names nobody for `:confirm` (the host picks the person who asked, or
  # the approver role's holders); otherwise its pool.
  defp pool(%{basis: :confirm}), do: nil
  defp pool(%{candidates: candidates}), do: candidates

  defp pool_role(_invocation, %{candidates: :administrators}),
    do: role_name(AshEnterprise.Execution.Authority.administrator_role())

  defp pool_role(_invocation, %{candidates: :requester}), do: nil

  defp pool_role(invocation, _rule) do
    case invocation.effects do
      %{"approver_role" => role} when is_binary(role) -> role_name(role)
      %{approver_role: role} when is_atom(role) and not is_nil(role) -> role_name(role)
      _no_role -> nil
    end
  end

  defp floor?(%{"posture_floor" => true}), do: true
  defp floor?(%{posture_floor?: true}), do: true
  defp floor?(_effects), do: false

  # The posture `rule/1` read: the tenant's, made effective now.
  defp posture_in_force(invocation) do
    {posture, ends_at} = AshEnterprise.Execution.Authority.posture(invocation.organization_id)
    AshAgent.Approval.Posture.effective(posture, ends_at, DateTime.utc_now())
  end

  # The engine's candidacy for the task: a candidate row names the person (or one
  # of their teams), or they hold it, and the task does not exclude them.
  defp task_names?(_task, nil), do: false

  defp task_names?(task, person_id) do
    scope = engine_scope(task)
    principals = AshBpmn.Candidacy.for_actor(%{id: person_id}, scope)

    AshBpmn.Candidacy.holds?(task, principals) or
      (task.status == :open and
         AshBpmn.Candidacy.candidate?(bpmn_resources(), task, principals, scope))
  end

  # Someone the task names may still decide it: the person holding it, or a
  # candidate row's person, for whom `approver_holds?/2` is true; a team row
  # counts as someone.
  defp anyone_may?(invocation, %{status: :claimed, assignee_type: :user, assignee_id: id}),
    do: approver_holds?(invocation, id)

  defp anyone_may?(_invocation, %{status: :claimed}), do: true

  defp anyone_may?(invocation, task) do
    excluded = task.excluded_principal_ids || []

    bpmn_resources().task_candidate
    |> Ash.Query.filter(task_id == ^task.id)
    |> Ash.read!(authorize?: false, tenant: task.organization_id)
    |> Enum.reject(&(&1.principal_id in excluded))
    |> Enum.any?(fn
      %{principal_type: :user, principal_id: id} -> approver_holds?(invocation, id)
      _team -> true
    end)
  end

  defp engine_scope(task),
    do: %AshBpmn.Scope{actor: nil, tenant: task.organization_id, domain: AshEnterprise.Bpmn}

  defp bpmn_resources do
    {:ok, resources} = AshBpmn.Resources.for_domain(AshEnterprise.Bpmn)
    resources
  end

  @doc """
  The role `approver_role` names: `:credentialing_committee` is "Credentialing
  committee", `:administrator` is "Administrator".
  """
  @spec role_name(atom() | String.t()) :: String.t()
  def role_name(approver_role),
    do: approver_role |> to_string() |> String.replace("_", " ") |> String.capitalize()

  # The pool the rule names, as candidate specs for the resolver. A `:confirm`
  # target leaves the pool to the host (the rule's candidates are nil): the holders
  # of its `approver_role` when it names one, otherwise the person who asked, as
  # before the postures.
  defp candidates(row, %{basis: :confirm}), do: approver_role_candidates(row)
  defp candidates(row, %{candidates: :approver_role}), do: approver_role_candidates(row)

  defp candidates(_row, %{candidates: :administrators}),
    do: role_candidates(AshEnterprise.Execution.Authority.administrator_role())

  defp candidates(_row, %{candidates: :requester}),
    do: [%{"kind" => "user", "of" => "subject.owner_id"}]

  defp candidates(_row, %{candidates: nil}), do: []

  # The rule excludes the requester, so four eyes: the BPMN engine's maker-checker
  # exclusion, resolved against the subject's `owner_id`.
  defp excluding(%{exclude_requester?: true}), do: ["subject.owner_id"]
  defp excluding(_rule), do: []

  defp approver_role_candidates(row) do
    case row.effects do
      %{"approver_role" => role} when is_binary(role) -> role_candidates(role)
      %{approver_role: role} when is_atom(role) and not is_nil(role) -> role_candidates(role)
      _no_role -> [%{"kind" => "user", "of" => "subject.owner_id"}]
    end
  end

  defp role_candidates(role), do: [%{"kind" => "role", "of" => role_name(role)}]

  defp short_name(target), do: target |> String.split(".") |> Enum.take(-2) |> Enum.join(".")

  @units %{"days" => :days, "hours" => :hours, "minutes" => :minutes}

  defp expire_in(%{"approval_expires_in" => duration}) when is_map(duration),
    do: Enum.map(duration, fn {unit, n} -> {Map.fetch!(@units, unit), n} end)

  defp expire_in(_effects), do: nil
end

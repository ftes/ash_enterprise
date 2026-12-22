defmodule AshEnterprise.Bpmn.Calculations.StandingWords do
  @moduledoc """
  The words the approval surface shows for the reader's standing on an invocation's
  approval task (`AshEnterprise.Bpmn.Calculations.ApprovalStanding`, which is
  `AshEnterprise.Execution.Approval.standing/3`), in the locale they read it in.
  `field:` names what:

    * `:note` — why the reader may not decide it ("You asked for this. Under the
      standard posture another holder of the Administrator role decides it."),
      and, when nobody may, what would unblock it; nil when they may;
    * `:status` — whom it waits on, as the requester's list shows it;
    * `:blocked` — whether the reader may not decide this waiting approval (the
      note's `visible` key);
    * `:link` and `:link_label` — when nobody may decide it, the first way out
      the reader may take: where a reader who may assign roles gives the role to
      someone else (the Roles surface), else, for the person who asked, where
      they cancel the request to ask again (its recovery page); nil otherwise.

  Nil (false for `:blocked`) on every other task. Words only: nothing here decides
  who may act.
  """

  use Ash.Resource.Calculation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Surfaces

  @fields [:note, :status, :blocked, :link, :link_label]

  @impl true
  def init(opts) do
    if opts[:field] in @fields,
      do: {:ok, opts},
      else: {:error, "field must be one of #{Enum.map_join(@fields, ", ", &inspect/1)}"}
  end

  @impl true
  def load(_query, _opts, _context), do: [:approval_standing]

  @impl true
  def calculate(tasks, opts, context) do
    field = opts[:field]
    {:ok, Enum.map(tasks, &words(field, &1.approval_standing, context.actor, context.tenant))}
  end

  @doc false
  @spec words(atom(), map() | nil, term(), term()) :: String.t() | boolean() | nil
  def words(:blocked, standing, _actor, _tenant), do: blocked?(standing)

  def words(_field, nil, _actor, _tenant), do: nil

  def words(:note, standing, _actor, _tenant) do
    if blocked?(standing) do
      [reason(standing), unblock(standing)]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")
    end
  end

  def words(:status, standing, _actor, _tenant), do: status(standing)

  def words(:link, standing, actor, tenant) do
    case way_out(standing, actor, tenant) do
      {path, _label} -> path
      nil -> nil
    end
  end

  def words(:link_label, standing, actor, tenant) do
    case way_out(standing, actor, tenant) do
      {_path, label} -> label
      nil -> nil
    end
  end

  defp blocked?(%{decide?: false, reason: reason}) when not is_nil(reason), do: true
  defp blocked?(_standing), do: false

  # -- why the reader may not decide it -----------------------------------------

  defp reason(%{reason: :requester, floor?: true, role: role}),
    do:
      dgettext(
        "default",
        "You asked for this. Another holder of the %{role} role always decides it, whatever the approval posture.",
        role: role
      )

  defp reason(%{reason: :requester, posture: :standard, role: role}),
    do:
      dgettext(
        "default",
        "You asked for this. Under the standard posture another holder of the %{role} role decides it.",
        role: role
      )

  defp reason(%{reason: :requester, role: role}),
    do:
      dgettext(
        "default",
        "You asked for this, and you do not hold the %{role} role, so another holder decides it.",
        role: role
      )

  defp reason(%{reason: :posture_changed}),
    do:
      dgettext(
        "default",
        "The approval posture changed after this was asked for. A request keeps the approvers it was opened with, and you are not one of them."
      )

  defp reason(%{reason: :would_not_hold}),
    do:
      dgettext(
        "default",
        "Your decision would not hold: since this was asked for, the approval posture or your roles changed, and the rule in force no longer lets you decide it."
      )

  defp reason(%{reason: :not_candidate, pool: :requester}),
    do:
      dgettext(
        "default",
        "Under the implementation posture the person who asked confirms it themselves."
      )

  defp reason(%{reason: :not_candidate, role: nil}),
    do: dgettext("default", "The person who asked confirms it.")

  defp reason(%{reason: :not_candidate, role: role}),
    do: dgettext("default", "You do not hold the %{role} role, which decides this.", role: role)

  # -- what would unblock it, when nobody may decide it -------------------------

  defp unblock(%{nobody?: false}), do: nil

  defp unblock(%{role: nil}),
    do: dgettext("default", "Nobody can decide it now. Cancel this request and ask again.")

  defp unblock(%{floor?: true, role: role}),
    do:
      dgettext(
        "default",
        "Nobody can decide it now. Once another person holds the %{role} role, cancel this request and ask again: a request keeps the approvers it was opened with.",
        role: role
      )

  defp unblock(%{role: role}),
    do:
      dgettext(
        "default",
        "Nobody can decide it now. Once another person holds the %{role} role, or the small-team posture lets the person who asked decide it, cancel this request and ask again: a request keeps the approvers it was opened with.",
        role: role
      )

  # -- the requester's list -----------------------------------------------------

  defp status(%{decide?: true}), do: dgettext("default", "You may decide it")
  defp status(%{reason: nil}), do: nil
  defp status(%{nobody?: true}), do: dgettext("default", "Waiting: nobody can decide it")

  defp status(%{role: nil}), do: dgettext("default", "Waiting for the person who asked")

  defp status(%{role: role}),
    do: dgettext("default", "Waiting for a holder of the %{role} role", role: role)

  # When nobody may decide it, the first step out the reader may take: give the
  # role to someone else (the Roles surface), for a reader who may assign roles;
  # else, for the person who asked, cancel the request to ask again (its page on
  # the recovery surface). Offered only where the surface opens to them and the
  # act's policy would let them; the act checks them again.
  defp way_out(%{nobody?: true} = standing, actor, tenant) do
    if blocked?(standing) do
      Enum.find_value(ways_out(standing), &takes(&1, actor, tenant))
    end
  end

  defp way_out(_standing, _actor, _tenant), do: nil

  defp takes({surface, may?, path, label}, actor, tenant) do
    if Surfaces.open?(surface, actor) and may?.(actor, tenant), do: {path, label}
  end

  defp ways_out(standing) do
    roles = Surfaces.fetch(:roles)
    recovery = Surfaces.fetch(:recovery)

    give =
      if standing.role,
        do: [
          {roles, &assigns_roles?/2, roles.path,
           dgettext("default", "Give the %{role} role to someone else", role: standing.role)}
        ],
        else: []

    cancel =
      if standing.requester?,
        do: [
          {recovery, &cancels?/2, "#{recovery.path}/#{standing.invocation_id}",
           dgettext("default", "Cancel this request")}
        ],
        else: []

    give ++ cancel
  end

  defp assigns_roles?(actor, tenant),
    do: Ash.can?({AshEnterprise.Security.UserRole, :assign}, actor, tenant: tenant)

  defp cancels?(actor, tenant),
    do: Ash.can?({AshEnterprise.Execution.Intervention, :cancel}, actor, tenant: tenant)
end

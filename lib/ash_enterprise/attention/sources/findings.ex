defmodule AshEnterprise.Attention.Sources.Findings do
  @moduledoc """
  The compliance findings of the reader's tenant (`AshCompliance.Resources.Finding`), behind
  the compliance door.

  The resource is the package's, so it does not carry this application's grants (ADR 0035):
  the door (`AshEnterprise.Surfaces.Doors`, `:compliance`) says who may look. Whose findings
  a reader gets is the resource's own read policy (`AshEnterprise.Compliance.ReadScope`),
  and this read names the tenant as well. The door comes first. Someone it
  refuses is told nothing, not that findings exist, nor that there was something they may not
  see, nor that a read failed.

  A noncompliant finding is open. One whose status is not known, or whose evaluation failed,
  is blocked. One that became compliant in the last `rectified_days/0` days is resolved, and
  is listed as rectified. A finding's `low` and `medium` are a caution, `high` a warning,
  `critical` critical, and one with no severity is critical: it is not known to be less.
  """

  @behaviour AshEnterprise.Attention.Source

  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Ash.Query
  import Ash.Expr

  alias AshCompliance.Resources.Finding
  alias AshEnterprise.Attention.{Item, Scale}
  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.Doors

  @rectified_days 7

  @doc "How many days a resolved finding stays listed."
  @spec rectified_days() :: pos_integer()
  def rectified_days, do: @rectified_days

  @impl true
  def name, do: :finding

  @impl true
  def modes, do: [:unacked, :all, :blocked, :rectified]

  @impl true
  def admits?(actor), do: Doors.open?(:compliance, actor)

  @impl true
  def labels, do: []

  @impl true
  def query(mode, opts) do
    Finding
    |> Ash.Query.for_read(:for_organization, %{organization_id: opts[:tenant]}, opts)
    |> in_mode(mode)
    |> Ash.Query.calculate(:attention_rank, :integer, rank())
    |> Ash.Query.sort([
      {calc(^rank(), type: :integer), :asc},
      {calc(if(status == :compliant, do: 1, else: 0), type: :integer), :asc},
      {calc(^at(), type: :utc_datetime_usec), :desc},
      {:id, :asc}
    ])
  end

  defp in_mode(query, :unacked), do: Ash.Query.filter(query, status != :compliant)

  defp in_mode(query, :blocked),
    do: Ash.Query.filter(query, status not in [:compliant, :noncompliant])

  defp in_mode(query, :rectified), do: Ash.Query.filter(query, ^rectified())
  defp in_mode(query, :all), do: Ash.Query.filter(query, status != :compliant or ^rectified())

  defp rectified,
    do: expr(status == :compliant and resolved_at >= ago(^@rectified_days, :day))

  defp rank do
    expr(
      cond do
        severity == :high -> 1
        severity in [:medium, :low] -> 2
        true -> 0
      end
    )
  end

  # When it came to the state it is in: when it was resolved, else when it was last seen.
  defp at do
    expr(
      if status == :compliant do
        resolved_at
      else
        last_seen_at || inserted_at
      end
    )
  end

  @impl true
  def item(finding, actor, labelled?) do
    %Item{
      id: "finding:#{finding.id}",
      source: :finding,
      severity: Scale.severity(finding.calculations[:attention_rank]),
      state: state(finding.status),
      title: if(labelled?, do: title(finding)),
      href: if(labelled?, do: href(actor)),
      at: at(finding)
    }
  end

  defp at(%{status: :compliant, resolved_at: at}), do: at
  defp at(%{last_seen_at: nil, inserted_at: at}), do: at
  defp at(%{last_seen_at: at}), do: at

  defp state(:noncompliant), do: :open
  defp state(:compliant), do: :resolved
  defp state(_not_known), do: :blocked

  defp title(%{status: :noncompliant} = finding),
    do: gettext("Control %{control} is not met", control: finding.control_id)

  defp title(%{status: :compliant} = finding),
    do: gettext("Control %{control} is met again", control: finding.control_id)

  defp title(finding),
    do: gettext("Whether control %{control} is met is not known", control: finding.control_id)

  @impl true
  def href(_actor), do: Surfaces.fetch!(:findings).path

  @impl true
  def unread_title,
    do: gettext("Compliance findings could not be read. Whether a control is met is not known.")

  @impl true
  def more_title(bound),
    do: gettext("More compliance findings are open than the %{count} listed.", count: bound)
end

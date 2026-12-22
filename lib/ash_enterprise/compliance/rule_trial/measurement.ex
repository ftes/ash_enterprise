defmodule AshEnterprise.Compliance.RuleTrial.Measurement do
  @moduledoc """
  What a rule trial reads, and how much of it.

    * **The candidate** is the organization's bundle compiled as if the draft were active
      (`AshCompliance.Compiler.compile/1`, `:candidate`), profile refinements and waivers
      included, because that is what would decide.
    * **The evaluations** are the organization's newest, up to a stated cap, that a
      `PolicyBundle` of the default scheme decided. Others record evaluations too, under rules
      of their own (a policy acknowledgement, a data-quality check, a declared scheme). A
      rule-set revision says nothing about those, so they are counted as `outside` and not
      replayed. One that says it came from this organization's bundle is never outside, even
      when that bundle is gone: it is unreproducible.
    * **The facts** are the source events', from `AshEnterprise.Compliance.EventLog`.
    * **The warnings** are what the rule sets would leave to their order with the draft in
      force (`AshCompliance.Compiler.warnings/1`): two of one layer that declare one rule
      differently, or two active revisions of one shared set. They are kept with the report,
      errored or not, so that its page can say which rule and which sets.

  Evaluations, events and bundles are read as the person measuring, through the read
  policies. Where that person can read fewer than there are, nothing is reported: a smaller
  sample would look like a cleaner one.
  """

  alias AshCompliance.Compiler
  alias AshCompliance.Resources.{ComplianceEvaluation, PolicyBundle}
  alias AshCompliance.RuleSet.Trial
  alias AshEnterprise.Compliance.EventLog
  alias AshRules.Ir

  require Ash.Query

  @default_cap 500
  @max_cap 2000

  @doc "How many evaluations a measurement reads unless asked for another number."
  def default_cap, do: @default_cap

  @doc "The most evaluations one measurement reads."
  def max_cap, do: @max_cap

  @type report :: %{
          candidate_hash: String.t() | nil,
          effective_hash: String.t() | nil,
          error: String.t() | nil,
          counts: %{atom() => non_neg_integer()},
          sample: map(),
          flips: [Trial.trial_case()],
          warnings: [map()]
        }

  @doc "Measures `revision` in `tenant` as `actor`. Never raises: what stops it is the `error`."
  @spec run(struct(), Ash.UUID.t(), term(), pos_integer()) :: report()
  def run(revision, tenant, actor, cap) do
    report =
      case measured(revision, tenant, actor, cap) do
        {:ok, report} -> report
        {:error, reason} -> errored(revision, cap, reason)
      end

    Map.put(report, :warnings, warnings(revision, tenant))
  rescue
    error ->
      errored(revision, cap, Exception.message(error)) |> Map.put(:warnings, [])
  end

  @doc """
  What the organization's rule sets would leave to their order with `revision` in force, in
  the form a report stores: string keys, the rule sets by id, name and revision.
  """
  @spec warnings(struct(), Ash.UUID.t()) :: [map()]
  def warnings(revision, tenant) do
    case Compiler.warnings(organization_id: tenant, candidate: revision) do
      {:ok, warnings} -> Enum.map(warnings, &stored/1)
      {:error, _reason} -> []
    end
  end

  defp stored(warning) do
    %{
      "kind" => to_string(warning.kind),
      "layer" => to_string(warning.layer),
      "term" => warning.term,
      "value" => warning.value,
      "message" => warning.message,
      "rule_sets" =>
        Enum.map(
          warning.rule_sets,
          &%{"id" => &1.id, "name" => &1.name, "revision" => &1.revision}
        )
    }
  end

  @doc """
  The two hashes a report is current by: of the draft's own rules, and of what the
  organization would decide by with it in force.
  """
  @spec hashes(struct(), Ash.UUID.t()) ::
          {:ok, %{candidate_hash: String.t(), effective_hash: String.t()}} | {:error, String.t()}
  def hashes(revision, tenant) do
    with {:ok, hashes, _bundle} <- compiled(revision, tenant), do: {:ok, hashes}
  end

  defp compiled(revision, tenant) do
    with {:ok, own} <- Ir.decode(revision.rules_json),
         {:ok, bundle, _lineage} <-
           Compiler.compile(organization_id: tenant, candidate: revision) do
      {:ok, %{candidate_hash: own.content_hash, effective_hash: Trial.rules_hash(bundle)}, bundle}
    else
      {:error, reason} -> {:error, text(reason)}
    end
  end

  defp measured(revision, tenant, actor, cap) do
    as = [actor: actor, authorize?: true]

    with {:ok, hashes, candidate} <- compiled(revision, tenant),
         query = evaluations(tenant, as),
         total = Ash.count!(query, authorize?: false),
         :ok <- all_read(Ash.count!(query, as), total, "recorded evaluation"),
         taken = query |> Ash.Query.limit(cap) |> Ash.read!(as),
         {:ok, events} <- events(taken, tenant, as),
         {:ok, bundles} <- bundles(taken, tenant, as),
         {:ok, report} <- Trial.run(candidate, taken, events: events, bundles: bundles) do
      {:ok,
       Map.merge(hashes, %{
         error: nil,
         counts: report.counts,
         sample: %{
           taken: length(taken),
           cap: cap,
           truncated: total > cap,
           outside: held(tenant) - total
         },
         flips: Enum.filter(report.cases, &(&1.kind in Trial.flips()))
       })}
    end
  end

  # The newest first. An evaluation is this rule set's when one of the organization's bundles
  # decided it, or when it says that one did.
  defp evaluations(tenant, as) do
    {schemed, default} =
      PolicyBundle
      |> Ash.Query.filter(organization_id == ^tenant)
      |> Ash.Query.select([:content_hash, :scheme])
      |> Ash.read!(as)
      |> Enum.split_with(& &1.scheme)

    schemed = Enum.map(schemed, & &1.content_hash)
    default = Enum.map(default, & &1.content_hash)

    ComplianceEvaluation
    |> Ash.Query.filter(
      organization_id == ^tenant and bundle_hash not in ^schemed and
        (bundle_hash in ^default or is_nil(bundle_revision) or
           contains(bundle_revision, ^"org:#{tenant};"))
    )
    |> Ash.Query.sort(inserted_at: :desc, id: :desc)
  end

  defp held(tenant) do
    ComplianceEvaluation
    |> Ash.Query.filter(organization_id == ^tenant)
    |> Ash.count!(authorize?: false)
  end

  defp events(evaluations, tenant, as) do
    ids = for %{source_event_id: id} <- evaluations, {id, ""} <- [parse(id)], uniq: true, do: id
    query = Ash.Query.filter(EventLog, id in ^ids and organization_id == ^tenant)
    events = Ash.read!(query, as)

    with :ok <- all_read(length(events), Ash.count!(query, authorize?: false), "source event"),
         do: {:ok, Map.new(events, &{to_string(&1.id), &1})}
  end

  defp parse(nil), do: :error
  defp parse(id), do: Integer.parse(id)

  # One that no longer decodes is left out, and its evaluations are then unreproducible.
  defp bundles(evaluations, tenant, as) do
    hashes = evaluations |> Enum.map(& &1.bundle_hash) |> Enum.uniq()

    decoded =
      PolicyBundle
      |> Ash.Query.filter(organization_id == ^tenant and content_hash in ^hashes)
      |> Ash.Query.select([:rules_json])
      |> Ash.read!(as)
      |> Enum.map(&Ir.decode(&1.rules_json))

    {:ok, for({:ok, bundle} <- decoded, do: bundle)}
  end

  defp all_read(read, held, _what) when read >= held, do: :ok

  defp all_read(_read, _held, what),
    do: {:error, "you may not read every #{what} this would be measured against"}

  defp errored(revision, cap, reason) do
    candidate_hash =
      case Ir.decode(revision.rules_json) do
        {:ok, own} -> own.content_hash
        {:error, _} -> nil
      end

    %{
      candidate_hash: candidate_hash,
      effective_hash: nil,
      error: text(reason),
      counts: Map.new(Trial.kinds(), &{&1, 0}),
      sample: %{taken: 0, cap: cap, truncated: false, outside: 0},
      flips: []
    }
  end

  defp text(reason) when is_binary(reason), do: reason
  defp text(reasons) when is_list(reasons), do: Enum.map_join(reasons, "; ", &text/1)
  defp text(reason), do: inspect(reason)
end

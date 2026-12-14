defmodule AshEnterprise.Attention.Proposals.Places do
  @moduledoc """
  The places that hold proposals, and what one line says of each
  (`AshEnterprise.Attention.Proposals`).

  | Kind | The record | Out of date when |
  |---|---|---|
  | `:task` | a process task that waits on the reader | an approval says so when it is decided |
  | `:question` | `SystemOne.QuestionProposal` | it rests on nothing that moves |
  | `:band_table` | a calibration run's proposed table, not certified yet | the same |
  | `:match` | a match under steward review | the verdict checks |
  | `:detector` | `SystemOne.LawProposal` | it rests on nothing that moves |
  | `:gate_change` | `SystemOne.GateProposal` | the agent gate's table is another one now |
  | `:decision_table` | `SystemOne.DmnTableProposal` | the key has a newer published definition |
  | `:filter` | `SystemOne.FilterProposal` | the fields a search may use have changed |
  | `:match_rules` | `Mdm.MatchRuleProposal` | the rules it was replayed against are not the active ones |
  | `:plan` | `Planning.Candidate` | a source the plan read has changed |

  What waits is each place's own answer: `AshEnterprise.SystemOne.ReviewQueue` for those it
  holds, and the engine's candidacy read for tasks.

  A place is read in a fixed number of queries, whatever it holds. So what a decision would
  do, which takes a read per record, is on the page that decides it.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Ash.Query

  alias AshAgent.Approval.Posture
  alias AshBpmn.Scope
  alias AshDecisions.Induction.Space
  alias AshEnterprise.Attention.Proposal
  alias AshEnterprise.Bpmn.{HumanTask, Instance}
  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.Execution.{Approval, Authority}
  alias AshEnterprise.Induction.GateOutcomes
  alias AshEnterprise.Mdm.{MatchCandidate, MatchRuleProposal, MatchRuleSet}
  alias AshEnterprise.Planning.Candidate
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces
  alias AshEnterprise.SystemOne.Filter.Queryables
  alias AshPlatform.Security.ActorContext, as: PlatformContext
  alias AshPlatform.Security.ActorContext.Grant

  alias AshEnterprise.SystemOne.{
    BandTableCertification,
    DmnTableProposal,
    FilterProposal,
    GateProposal,
    LawProposal,
    QuestionProposal,
    ReviewQueue
  }

  @approval Approval.key()

  # The kind, and the record a person decides it by.
  @records [
    task: HumanTask,
    question: QuestionProposal,
    band_table: BandTableCertification,
    match: MatchCandidate,
    detector: LawProposal,
    gate_change: GateProposal,
    decision_table: DmnTableProposal,
    filter: FilterProposal,
    match_rules: MatchRuleProposal,
    plan: Candidate
  ]

  @places [:tasks, :questions, :band_tables, :matches, :mined, :filters, :match_rules, :plans]

  @doc "The places, each read on its own."
  @spec all() :: [atom()]
  def all, do: @places

  @doc "At most `limit` rows of `place`, its oldest, read with `opts`. Raises when it cannot be read."
  @spec rows(atom(), pos_integer(), keyword()) :: [Proposal.t()]
  def rows(:tasks, limit, opts) do
    tasks =
      HumanTask
      |> Ash.Query.for_read(:awaiting_me, %{}, opts)
      |> Ash.Query.load(:subject_label)
      |> Ash.Query.limit(limit)
      |> Ash.read!(opts)

    posture = if Enum.any?(tasks, &approval?/1), do: posture(opts[:tenant])
    processes = processes(tasks)

    Enum.map(tasks, fn task ->
      extra = if approval?(task), do: %{standing: :on_decision, posture: posture}, else: %{}

      :task
      |> row(task, task.inserted_at, opts)
      # The engine's own read answers only to whoever may act.
      |> Map.merge(Map.merge(%{title: title(task), decide: :you}, extra))
      |> Ash.Resource.put_metadata(:subject, subject(processes[task.instance_id] || task))
    end)
  end

  def rows(:questions, limit, opts) do
    for %{record: record, queued_since: at} <- queued(:question_proposal, limit, opts) do
      count = length(record.proposals)

      %{
        row(:question, record, at, opts)
        | title:
            ngettext(
              "A question drafted from %{source}",
              "%{count} questions drafted from %{source}",
              count,
              source: record.source
            )
      }
    end
  end

  def rows(:band_tables, limit, opts) do
    for %{record: run, queued_since: at} <- queued(:band_table_proposal, limit, opts) do
      %{
        row(:band_table, run, at, opts)
        | title: gettext("Band table for %{family}", family: run.family),
          basis: ngettext("Fitted on one verdict", "Fitted on %{count} verdicts", run.n || 0)
      }
    end
  end

  def rows(:matches, limit, opts) do
    items = queued(:mdm_match, limit, opts)
    labels = [:staged_label, :golden_label]

    for {record, %{queued_since: at}} <-
          items |> Enum.map(& &1.record) |> Ash.load!(labels, opts) |> Enum.zip(items) do
      %{
        row(:match, record, at, opts)
        | title:
            gettext("%{staged} may be %{golden}",
              staged: record.staged_label,
              golden: record.golden_label
            ),
          standing: :on_decision,
          basis: gettext("Score %{score}", score: score(record.score))
      }
    end
  end

  def rows(:mined, limit, opts) do
    items = queued(:induction_proposal, limit, opts)
    records = Enum.map(items, & &1.record)
    facts = %{gate: gate_digest(records), definitions: definitions(records, opts)}

    for %{record: record, queued_since: at, refutations: refutations} <- items do
      {kind, words} = mined(record, facts)
      basis = record |> measured() |> refuted(refutations)
      kind |> row(record, at, opts) |> Map.merge(words) |> Map.put(:basis, basis)
    end
  end

  def rows(:filters, limit, opts) do
    now = Queryables.digest()

    for record <- proposed(FilterProposal, :proposed_at, limit, opts) do
      %{
        row(:filter, record, record.proposed_at, opts)
        | title: gettext("A search written as a filter"),
          standing: same(record.queryables_hash, now),
          basis: gettext("Asked in %{place}", place: record.source)
      }
    end
  end

  def rows(:match_rules, limit, opts) do
    records = proposed(MatchRuleProposal, :created_on, limit, opts)

    statuses =
      by_id(MatchRuleSet, Enum.map(records, & &1.base_rule_set_id), opts, &{&1.id, &1.status})

    for record <- records do
      %{
        row(:match_rules, record, record.created_on, opts)
        | title: gettext("Match rules for %{type}", type: short(record.golden_resource)),
          standing: standing(statuses[record.base_rule_set_id], :active),
          basis:
            ngettext(
              "One reviewed pair would move, %{flips} against its verdict",
              "%{count} reviewed pairs would move, %{flips} against their verdict",
              length(record.changed_pairs),
              flips: record.flips
            )
      }
    end
  end

  def rows(:plans, limit, opts) do
    records =
      Candidate
      |> Ash.Query.filter(disposition == :proposed and world == :operational)
      |> oldest(:created_on, limit)
      |> Ash.read!(opts)

    for record <- records do
      %{
        row(:plan, record, record.created_on, opts)
        | title: gettext("A plan for your week, option %{number}", number: record.index + 1),
          standing: record.freshness,
          basis: left_out(length(record.unresolved_obligations))
      }
    end
  end

  # --- reading ----------------------------------------------------------------------------

  defp queued(kind, limit, opts) do
    {:ok, %{items: items}} =
      ReviewQueue.pending(Keyword.take(opts, [:actor, :tenant]) ++ [kinds: [kind], limit: limit])

    items
  end

  defp proposed(resource, at, limit, opts) do
    resource
    |> Ash.Query.filter(status == :proposed)
    |> oldest(at, limit)
    |> Ash.read!(opts)
  end

  defp oldest(query, at, limit),
    do: query |> Ash.Query.sort([{at, :asc}, {:id, :asc}]) |> Ash.Query.limit(limit)

  defp by_id(_resource, [], _opts, _pair), do: %{}

  defp by_id(resource, ids, opts, pair) do
    resource
    |> Ash.Query.filter(id in ^Enum.uniq(ids))
    |> Ash.read!(opts)
    |> Map.new(pair)
  end

  # The newest published definition of each key a proposal amends, as the reader may read it:
  # one they may not read is not known to them, and neither is whether it moved. A draft is
  # nobody's base, however new.
  defp definitions(records, opts) do
    case for(%DmnTableProposal{decision_key: key} <- records, do: key) do
      [] ->
        %{}

      keys ->
        Definition
        |> Ash.Query.filter(key in ^Enum.uniq(keys) and status == :published)
        |> Ash.Query.sort(version: :asc)
        |> Ash.Query.select([:key, :version, :content_hash])
        |> Ash.read!(opts)
        |> Map.new(&{&1.key, &1.content_hash})
    end
  end

  defp gate_digest(records) do
    with true <- Enum.any?(records, &is_struct(&1, GateProposal)),
         {:ok, root} <- GateOutcomes.root_model() do
      Space.canonical_key(root)
    else
      _none_or_unreadable -> nil
    end
  end

  # --- tasks ------------------------------------------------------------------------------

  defp approval?(task), do: task.node_id == @approval and is_nil(task.instance_id)

  defp title(task) do
    [task.name, task.subject_label]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq()
    |> Enum.join(" · ")
  end

  # The process runs these tasks belong to: a step's subject is its run's. Read with the
  # engine's authority, as `AshEnterprise.Mdm.StewardTask` does: which run a task belongs to
  # is a fact about the task, and it only ever joins two rows the reader has already.
  defp processes(tasks) do
    case for(%{instance_id: id} = task when id != nil <- tasks, do: task) do
      [] ->
        %{}

      [task | _] = steps ->
        by_id(Instance, Enum.map(steps, & &1.instance_id), engine(task), &{&1.id, &1})
    end
  end

  defp engine(task), do: task |> Scope.from_record() |> Scope.engine()

  # The id of the row a task's subject has in the list, when it is a proposal itself.
  defp subject(%{subject_type: type, subject_id: id}) do
    Enum.find_value(@records, fn {kind, resource} ->
      if type == Atom.to_string(resource), do: "#{kind}:#{id}"
    end)
  end

  defp posture(tenant) do
    {posture, ends_at} = Authority.posture(tenant)
    Posture.effective(posture, ends_at, DateTime.utc_now())
  end

  # --- what the search mined --------------------------------------------------------------

  defp mined(%LawProposal{law_id: law}, _facts),
    do: {:detector, %{title: gettext("A detector for rule %{rule}", rule: law)}}

  defp mined(%GateProposal{base_digest: base}, %{gate: now}),
    do: {:gate_change, %{title: gettext("A change to the agent gate"), standing: same(base, now)}}

  defp mined(%DmnTableProposal{decision_key: key} = proposal, %{definitions: newest}) do
    # Drafted when the key had no definition, so any there is now is newer.
    then = proposal.baseline_content_hash || (newest[key] && :none)
    standing = same(then, newest[key])

    {:decision_table,
     %{title: gettext("Decision table %{name}", name: proposal.name), standing: standing}}
  end

  # How often it was right on the examples it was not shown.
  defp measured(%{held_out: %{"precision" => share}}) when is_number(share),
    do: gettext("Right on %{share} % of held-out examples", share: round(share * 100))

  defp measured(_no_measure), do: nil

  defp refuted(basis, []), do: basis

  defp refuted(basis, refutations) do
    count = refutations |> Enum.map(& &1.count) |> Enum.sum()

    against =
      ngettext("one counterexample recorded", "%{count} counterexamples recorded", count)

    if basis, do: basis <> " · " <> against, else: against
  end

  defp left_out(0), do: gettext("Everything asked for is placed")

  defp left_out(count),
    do: ngettext("One thing could not be placed", "%{count} things could not be placed", count)

  defp score(score), do: score |> Decimal.round(2) |> Decimal.to_string(:normal)

  defp short(resource), do: resource |> String.split(".") |> List.last()

  # --- one row ----------------------------------------------------------------------------

  defp row(kind, record, at, opts) do
    %Proposal{
      id: "#{kind}:#{record.id}",
      kind: kind,
      at: at,
      decide: decide(@records[kind], opts[:actor]),
      href: href(record, opts[:actor])
    }
  end

  # From the grants the reader came with, so it asks nothing of the database. A grant that
  # reaches every record answers for this one; a narrower one depends on whose it is.
  defp decide(Candidate, _owner), do: :you

  defp decide(resource, actor) do
    context = ActorContext.for_actor(actor)
    verb = if resource == BandTableCertification, do: :create, else: :write

    shared = PlatformContext.shared_record_ids(context, resource, verb)

    case PlatformContext.grant(context, resource, verb) do
      %Grant{global?: true} -> :you
      grant -> if grant == %Grant{} and shared == [], do: :others, else: :depends_on_record
    end
  end

  # The record on its page, else the page that lists it.
  defp href(%resource{id: id} = record, actor) do
    if surface = Surfaces.record_surface(resource, record) do
      if Surfaces.open?(surface, actor), do: "/app/r/#{surface.key}/#{id}"
    else
      page = Enum.find(Surfaces.all(), &(&1.resource == resource and Surfaces.open?(&1, actor)))
      if page, do: page.path
    end
  end

  defp same(nil, _now), do: nil
  defp same(_then, nil), do: :unknown
  defp same(then, then), do: :current
  defp same(_then, _now), do: :stale

  defp standing(nil, _expected), do: :unknown
  defp standing(expected, expected), do: :current
  defp standing(_status, _expected), do: :stale
end

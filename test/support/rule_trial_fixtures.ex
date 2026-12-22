defmodule AshEnterprise.Test.RuleTrialFixtures do
  @moduledoc """
  SYNTHETIC data for rule trials: an organization with one small rule set in force, subjects
  evaluated under it through the real event log and projector, and drafts that change one
  thing each. Every subject and value is made up.
  """

  require Ash.Query

  alias AshCompliance.Domain
  alias AshCompliance.Resources.{ComplianceEvaluation, PolicyBundle, RuleSetRevision}
  alias AshEnterprise.Compliance
  alias AshEnterprise.Compliance.{EventLog, Kyc, Projector}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Test.DailyFixtures
  alias AshRules.Ir.Bundle

  defmodule Rules do
    @moduledoc false
    use AshRules

    combining(:deny_overrides)

    fact_schema do
      fact(:status, :atom, one_of: [:active, :suspended])
      fact(:identity_confirmed, :boolean, missing: :unknown)
      fact(:email_domain, :string)
    end

    rule "identity",
      id: "trial.identity",
      severity: :high do
      when_requires(has(:customer, :status, :active))
      fails_when(neg(:customer, :identity_confirmed, true))
      outcome(:noncompliant, gap: "trial.identity")
    end

    rule "contact",
      id: "trial.contact",
      severity: :low do
      when_requires(has(:customer, :status, :active))
      fails_when(neg(:customer, :email_domain, "example.com"))
      outcome(:noncompliant, gap: "trial.contact")
    end
  end

  @doc """
  A tenant whose person may do everything, with `"trial-rules"` revision 1 in force and one
  evaluation per control for each of three subjects:

  | subject | identity | contact |
  | --- | --- | --- |
  | 1 | compliant | compliant (`example.com`) |
  | 2 | noncompliant | noncompliant (`example.org`) |
  | 3 | unknown (never confirmed) | compliant (`example.com`) |
  """
  def world! do
    admin = DailyFixtures.tenant!()
    org = admin.tenant

    "1" |> draft!(org, Rules.__bundle__()) |> activate!()

    %{organization_id: org}
    |> Domain.compile_policy_bundle!(authorize?: false)
    |> Domain.activate_policy_bundle!(authorize?: false)

    ctx = Map.merge(admin, %{org: org, opts: [actor: admin.actor, tenant: org]})

    review!(ctx, 1, [["identity_confirmed", true], ["email_domain", "example.com"]])
    review!(ctx, 2, [["identity_confirmed", false], ["email_domain", "example.org"]])
    review!(ctx, 3, [["email_domain", "example.com"]])
    ctx
  end

  @doc "Records one review of `subject` and folds it into evaluations, as the projector does."
  def review!(ctx, subject, facts) do
    before = last_event_id()
    facts = for [name, value] <- [["status", "active"] | facts], do: ["customer", name, value]
    :ok = Kyc.record_review(ctx.org, subject, facts, actor: ctx.actor)

    events =
      EventLog
      |> Ash.Query.filter(id > ^before and organization_id == ^ctx.org)
      |> Ash.Query.sort(id: :asc)
      |> Ash.read!(authorize?: false)
      |> Enum.map(&Map.from_struct/1)

    :ok = AshCompliance.Testing.drain_sync(Projector, events)
  end

  defp last_event_id do
    EventLog
    |> Ash.Query.sort(id: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read!(authorize?: false)
    |> case do
      [event] -> event.id
      [] -> 0
    end
  end

  @doc "Takes `draft` through the package's lifecycle as the seed does, with no trial."
  def activate!(draft) do
    as = [actor: SystemActor.seed(), authorize?: false]

    draft
    |> Domain.validate_rule_set_revision!(as)
    |> Domain.approve_rule_set_revision!(as)
    |> Domain.activate_rule_set_revision!(as)
  end

  @doc """
  A draft revision of `"trial-rules"` (or `:name`) holding `bundle`. The seed drafts it, so
  that anybody may put it into force, unless `:author` names an actor; `nil` is a draft that
  nobody is on record for.
  """
  def draft!(revision, org, %Bundle{} = bundle, opts \\ []) do
    Ash.create!(
      RuleSetRevision,
      %{
        organization_id: org,
        name: Keyword.get(opts, :name, "trial-rules"),
        revision: revision,
        layer: :global_mandatory,
        combining: :deny_overrides,
        rules_json: AshRules.Ir.encode!(bundle),
        content_hash: bundle.content_hash,
        based_on_id: opts[:based_on_id]
      },
      actor: Keyword.get(opts, :author, SystemActor.seed()),
      authorize?: false
    )
  end

  @doc """
  The rules in force with one change:

    * `:same` - none;
    * `:contact` - `example.org` is the domain wanted, so two subjects would fail and one
      would pass, all `:low`;
    * `:identity` - nobody is asked to confirm their identity: one passes and one gets an
      answer, all `:high`;
    * `:both`;
    * `:extra` - another control, so three get an answer, all `:low`;
    * `:another` - as `:extra`, under another id, so a set with it and a set with `:extra`
      declare no rule differently;
    * `:refuses` - the e-mail domain is a number, so no recorded fact can be read.
  """
  def rules(:same), do: Rules.__bundle__()
  def rules(:contact), do: change(%{"trial.contact" => &wants(&1, "example.org")})
  def rules(:identity), do: change(%{"trial.identity" => &suspended_only/1})

  def rules(:both) do
    change(%{"trial.contact" => &wants(&1, "example.org"), "trial.identity" => &suspended_only/1})
  end

  def rules(:extra), do: added("trial.extra")
  def rules(:another), do: added("trial.another")

  def rules(:refuses) do
    bundle = change(%{"trial.contact" => &wants(&1, 1)})

    facts =
      Enum.map(bundle.fact_schema.facts, fn fact ->
        if fact.name == "email_domain", do: %{fact | type: :integer}, else: fact
      end)

    Bundle.new(bundle.rules, AshRules.Ir.FactSchema.new(facts), combining: bundle.combining)
  end

  # The rules in force and one more control, `id`, made like "trial.contact".
  defp added(id) do
    bundle = Rules.__bundle__()
    contact = Enum.find(bundle.rules, &(&1.id == "trial.contact"))
    added = %{contact | id: id, outcome: %{contact.outcome | gap: id}}
    Bundle.new(bundle.rules ++ [added], bundle.fact_schema, combining: bundle.combining)
  end

  defp change(changes) do
    bundle = Rules.__bundle__()
    rules = Enum.map(bundle.rules, &Map.get(changes, &1.id, fn rule -> rule end).(&1))
    Bundle.new(rules, bundle.fact_schema, combining: bundle.combining)
  end

  defp wants(rule, value),
    do: %{rule | failure_conditions: Enum.map(rule.failure_conditions, &%{&1 | value: value})}

  defp suspended_only(rule),
    do: %{rule | applicability: Enum.map(rule.applicability, &%{&1 | value: :suspended})}

  @doc "A draft with `rules(change)`, measured by the tenant's person: `{draft, trial}`."
  def measured!(ctx, change, opts \\ []) do
    draft = draft!(Keyword.get(opts, :revision, "2"), ctx.org, rules(change), opts)
    {draft, Compliance.measure_rule_set!(draft.id, %{}, ctx.opts)}
  end

  @doc "The trial's flips, as `actor` reads them."
  def flips(trial, ctx) do
    Ash.load!(trial, [flips: [:high_severity, :acknowledged, acknowledgement: []]], ctx.opts).flips
  end

  @doc "Acknowledges every flip, each on its own."
  def acknowledge_all!(trial, ctx) do
    for flip <- flips(trial, ctx), do: Compliance.acknowledge_flip!(flip.id, %{}, ctx.opts)
    :ok
  end

  def revision!(id), do: Ash.get!(RuleSetRevision, id, authorize?: false)

  def active_bundles(org) do
    PolicyBundle
    |> Ash.Query.filter(organization_id == ^org and status == :active)
    |> Ash.read!(authorize?: false)
  end

  def evaluations(org) do
    ComplianceEvaluation
    |> Ash.Query.filter(organization_id == ^org)
    |> Ash.read!(authorize?: false)
  end
end

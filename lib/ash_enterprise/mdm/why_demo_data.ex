defmodule AshEnterprise.Mdm.WhyDemoData do
  @moduledoc """
  The demo tenant's data for asking where an MDM value came from (ADR 0078, section 4): the
  golden people whose `name` and `email` are folds of statements, a merge, and a match
  candidate waiting for a steward. Every row is made by the application's own path. A
  statement is what a projector's upsert writes (`Canonical.Person`'s `:upsert_from_source`),
  a merge is the `:mdm_merge_into` write, and the candidate is scored by the batch worker over
  a landed, staged import (`AshEnterprise.Mdm.DemoData.import_rows!/3`). SYNTHETIC people only,
  at the reserved `.example` domain.

  Three people ask, each with only what the role grants:

    * `steward_email/0` reads the rule sets, the audit log and the match queue at `:global`
      depth, and owns the golden people (Person is owner-only), so every hop of every answer
      is theirs to see;
    * `analyst_email/0` owns a golden person of their own but holds no grant that reads the
      rule sets, so the answer for it stops at one `:unreadable` gap that names nothing;
    * `outsider_email/0` holds no grant at all, so every address below is not found for them.

  Like the rest of the demo it writes only to the tenant it is given, which
  `AshEnterprise.Platform.DemoTenant` guards. `populate/2` finds each row before it makes it, so
  running it again changes nothing, and returns the handles the scripted check asks about
  (`scripts/mdm-why-demo.sh`):

    * `:golden`: a name with a competing statement from a second source, and the address it
      holds (demo steps 1 and 2);
    * `:analyst_golden`: the same shape, owned by the person without the grant;
    * `:merged`: a name that came from a person merged into the survivor (step 3);
    * `:candidate`: a match candidate in the review band (step 4).
  """

  require Ash.Query

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Erasure.BlindIndex

  alias AshEnterprise.Mdm.{
    AttributeAssertion,
    ImportBatch,
    MatchCandidate,
    MatchRuleSet,
    StagedRecord
  }

  alias AshEnterprise.Mdm.DemoData, as: MdmData
  alias AshEnterprise.Platform.{DemoData, Seeder, SystemActor}
  alias AshEnterprise.Provenance.DemoData, as: ProvenanceData

  @steward "mdm-why-steward@example.com"
  @analyst "mdm-why-analyst@example.com"
  @outsider "mdm-why-outsider@example.com"

  @projector "AshEnterprise.Mdm.WhyDemoData"
  @first_seen ~U[2026-01-05 09:00:00.000000Z]
  @later ~U[2026-02-10 09:00:00.000000Z]

  @queue_rights [
    {MatchRuleSet, :read},
    {EventLog, :read},
    {MatchCandidate, :read},
    {StagedRecord, :read},
    {ImportBatch, :read}
  ]

  @doc "The people this seed adds besides the ones the rest of the demo makes."
  @spec emails() :: [String.t()]
  def emails, do: [@steward, @analyst, @outsider]

  @doc "The person who reads every hop of every answer."
  @spec steward_email() :: String.t()
  def steward_email, do: @steward

  @doc "The person who owns a golden record but holds no grant that reads the rule sets."
  @spec analyst_email() :: String.t()
  def analyst_email, do: @analyst

  @doc "The person who holds no grant at all."
  @spec outsider_email() :: String.t()
  def outsider_email, do: @outsider

  @doc "The address the golden person holds, as the steward's step 2 asks about it."
  @spec golden_address() :: String.t()
  def golden_address, do: "mira.okafor@mdm-why.example"

  @doc """
  Fills `tenant` and returns the handles (each the row's id):
  `%{golden:, analyst_golden:, merged:, absorbed:, candidate:}`.

  `admin` is the tenant's administrator, who opens the import a steward reviews.
  `opts` takes `:password`, the one the new people get.
  """
  @spec populate(Ash.UUID.t(), User.t(), keyword()) :: map()
  def populate(tenant, admin, opts \\ []) do
    password = Keyword.get_lazy(opts, :password, &Seeder.default_password!/0)
    people = people!(tenant, password)

    MdmData.seed_baselines!()
    MdmData.seed_rule_set!(tenant, admin)

    golden =
      two_sources!(tenant, people.steward, golden_address(), "M. Okafor", "Mira Okafor")

    analyst_golden =
      two_sources!(
        tenant,
        people.analyst,
        "tomas.reyes@mdm-why.example",
        "Tomas Reyes",
        "T. Reyes"
      )

    {merged, absorbed} = merged!(tenant, people.steward)

    %{
      golden: golden.id,
      analyst_golden: analyst_golden.id,
      merged: merged.id,
      absorbed: absorbed.id,
      candidate: candidate!(tenant, admin, people.steward)
    }
  end

  # -- people ---------------------------------------------------------------

  defp people!(tenant, password) do
    actor = SystemActor.seed()
    root = DemoData.root_business_unit!(tenant, actor)

    queue_role =
      role!("Reads where people values came from", @queue_rights, :global, root, tenant, actor)

    own_role = role!("Own people", [{Person, :read}], :basic, root, tenant, actor)

    steward = user!(@steward, [queue_role, own_role], root, tenant, password, actor)
    analyst = user!(@analyst, [own_role], root, tenant, password, actor)
    user!(@outsider, [], root, tenant, password, actor)

    %{steward: steward, analyst: analyst}
  end

  defp role!(name, rights, depth, root, tenant, actor) do
    DemoData.ensure_role!(
      name,
      "Reads where a person's values came from: the grants the explanations draw on.",
      DemoData.privileges_for(rights),
      depth,
      root,
      tenant,
      actor
    )
  end

  defp user!(email, roles, root, tenant, password, actor) do
    user = DemoData.ensure_user!(email, root, tenant, password)
    for role <- roles, do: DemoData.ensure_user_role!(user, role, root, tenant, actor)
    # Rebuilt, so the context carries the grants just made.
    ProvenanceData.actor!(email, tenant)
  end

  # -- statements -----------------------------------------------------------

  # A person two sources spoke of: a mail correspondent's name, then the CRM's, which the
  # demo's rule set ranks first, so the mail one competes. Each is the projector's own
  # upsert; a replay is the same statement.
  defp two_sources!(tenant, owner, address, mail_name, crm_name) do
    with_statements!(tenant, owner, address, [
      {"gmail", @first_seen, mail_name},
      {"crm", @later, crm_name}
    ])
  end

  defp with_statements!(tenant, owner, address, statements) do
    existing = find(tenant, address)

    if existing && statement_count(tenant, existing) >= length(statements) do
      existing
    else
      Enum.reduce(statements, nil, fn {source, observed_at, name}, _last ->
        project!(tenant, owner, address, name, source, observed_at)
      end)
    end
  end

  defp project!(tenant, owner, address, name, source, observed_at) do
    Person.upsert_from_source!(
      %{
        email: address,
        name: name,
        statement_source: source,
        statement_observed_at: observed_at,
        statement_projector: @projector,
        owner_id: owner.id,
        owning_business_unit_id: owner.owning_business_unit_id
      },
      tenant: tenant,
      authorize?: false
    )
  end

  defp find(tenant, address) do
    Person
    |> Ash.Query.filter(email_bidx == ^BlindIndex.of(tenant, address))
    |> Ash.read_one!(tenant: tenant, authorize?: false)
  end

  defp statement_count(tenant, person) do
    AttributeAssertion
    |> Ash.Query.filter(golden_id == ^person.id)
    |> Ash.count!(tenant: tenant, authorize?: false)
  end

  # -- a merge --------------------------------------------------------------

  # A survivor with no name of its own and an absorbed person who had one: after the merge the
  # survivor's name is the absorbed person's, and says so in the absorbed row's `merge_provenance`.
  defp merged!(tenant, owner) do
    survivor_address = "priya.nair@mdm-why.example"
    absorbed_address = "p.nair@mdm-why.example"

    survivor = with_statements!(tenant, owner, survivor_address, [{"gmail", @first_seen, nil}])
    absorbed = with_statements!(tenant, owner, absorbed_address, [{"crm", @later, "Priya Nair"}])

    absorbed =
      if absorbed.merged do
        absorbed
      else
        absorbed
        |> Ash.Changeset.for_update(:mdm_merge_into, %{survivor_id: survivor.id},
          tenant: tenant,
          authorize?: false
        )
        |> Ash.update!(tenant: tenant, authorize?: false)
      end

    {Ash.get!(Person, survivor.id, tenant: tenant, authorize?: false), absorbed}
  end

  # -- a match candidate ----------------------------------------------------

  # A golden person and an import row at the same address under a name that differs: the batch
  # worker scores them into the review band and opens a candidate for a steward.
  defp candidate!(tenant, admin, owner) do
    address = "leon.baptiste@mdm-why.example"
    golden = with_statements!(tenant, owner, address, [{"gmail", @first_seen, "Leon Baptiste"}])

    existing = candidate_for(tenant, golden)

    if is_nil(existing) do
      MdmData.import_rows!(tenant, admin, [
        {"mdm-why-leon", %{"Email" => address, "Full Name" => "Leonard Baptiste-Rousseau"}}
      ])
    end

    (existing || candidate_for(tenant, golden) || raise("the import opened no candidate")).id
  end

  defp candidate_for(tenant, golden) do
    MatchCandidate
    |> Ash.Query.filter(golden_id == ^golden.id)
    |> Ash.read_first!(tenant: tenant, authorize?: false)
  end
end

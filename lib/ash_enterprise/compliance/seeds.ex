defmodule AshEnterprise.Compliance.Seeds do
  @moduledoc """
  Seeds the KYC compliance vertical slice (ADR 0035) for one organization:
  the whole control plane the projector needs before it may evaluate.

    * a catalog and controls for the KYC gaps,
    * the global mandatory rule set revision (from
      `AshEnterprise.Compliance.KycRules`), validated → approved → **active**,
    * the non-waivable floor revision (from
      `AshEnterprise.Compliance.KycNonWaivableRules`), active,
    * a tenant strengthening revision (from
      `AshEnterprise.Compliance.KycStrengtheningRules`), active,
    * a tailoring profile whose revision refines the MFA rule,
    * a tenant policy set carrying the profile,
    * one bounded waiver of the periodic-review rule,
    * revision "2" of the baseline (`AshEnterprise.Compliance.KycRulesV2`),
      seeded as a **draft** — activating it is the replay test's job,
    * the compiled, activated `PolicyBundle`.

  Idempotent where it matters: rule set revisions, catalog versions and
  profile revisions are keyed by content hash and unique constraint, so
  re-running compiles a fresh bundle only when the layers changed. The waiver
  is skipped when one is already in force for the rule. Each step looks for its
  row first and raises when it cannot write one that is missing, so a write that
  is refused is never taken for a row that was there before.

  No person is behind a seed, so every write says `authorize?: false`: the
  organization is the argument, and `AshCompliance.WriteScope` holds the rest.
  The rule sets are written as `SystemActor.seed/0` as well, because who wrote a
  rule set decides who may put it into force and a write that names nobody has
  no author (`AshEnterprise.Compliance.Authorship`).

  Called by `mix ash_enterprise.compliance.seed` and by the compliance test
  suite's setup; that dual use is why the logic lives in the domain rather
  than in the Mix task.
  """

  require Logger
  require Ash.Query

  alias AshCompliance.Resources.{
    Catalog,
    CatalogVersion,
    Control,
    ControlMapping,
    ControlRevision,
    PolicyBundle,
    PolicyOverride,
    Profile,
    ProfileRevision,
    RuleSetRevision,
    TenantPolicySet
  }

  alias AshEnterprise.Platform.SystemActor

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  @doc "Seeds the program for one organization. Returns the active bundle."
  def seed(organization_id) do
    catalog = seed_catalog(organization_id)
    seed_controls(organization_id, catalog)
    seed_rule_set(organization_id)
    seed_non_waivable_rule_set(organization_id)
    seed_strengthening_rule_set(organization_id)
    seed_profile(organization_id)
    seed_waiver(organization_id)
    seed_v2_rule_set(organization_id)

    bundle = active_bundle(organization_id) || seed_bundle(organization_id)

    Logger.info("Compliance program seeded; bundle #{bundle.content_hash} is active.")

    {:ok, bundle}
  end

  # The active bundle, if it is what the layers compile to now: one bundle per content.
  defp active_bundle(organization_id) do
    {:ok, %{content_hash: hash}, _lineage} =
      AshCompliance.Compiler.compile(organization_id: organization_id)

    PolicyBundle
    |> Ash.Query.filter(
      organization_id == ^organization_id and content_hash == ^hash and status == :active
    )
    |> Ash.read_one!(authorize?: false)
  end

  defp seed_bundle(organization_id) do
    %{organization_id: organization_id}
    |> AshCompliance.Domain.compile_policy_bundle!(authorize?: false)
    |> AshCompliance.Domain.activate_policy_bundle!(authorize?: false)
  end

  # --- the pieces ---------------------------------------------------------------

  defp seed_catalog(organization_id) do
    catalog =
      case Catalog
           |> Ash.Query.filter(organization_id == ^organization_id and name == "KYC Baseline")
           |> Ash.read_one!(authorize?: false) do
        nil ->
          Ash.create!(
            Catalog,
            %{
              organization_id: organization_id,
              name: "KYC Baseline",
              description: "The KYC control baseline for the compliance slice.",
              oscal_uuid: "00000000-0000-0000-0000-00000000c7c7"
            },
            authorize?: false
          )

        catalog ->
          catalog
      end

    seed_catalog_version(catalog)
    catalog
  end

  defp seed_catalog_version(catalog) do
    hash = content_hash("catalog-v1")

    unless exists?(CatalogVersion, catalog_id: catalog.id, content_hash: hash) do
      Ash.create!(
        CatalogVersion,
        %{
          catalog_id: catalog.id,
          version: "1",
          source: "seeded from AshEnterprise.Compliance.KycRules",
          content_hash: hash,
          published_at: now()
        },
        authorize?: false
      )
    end
  end

  defp exists?(resource, filter),
    do: resource |> Ash.Query.filter_input(filter) |> Ash.exists?(authorize?: false)

  @gaps [
    {"kyc.identity", "Identity confirmation"},
    {"kyc.contact", "Reachable contact"},
    {"kyc.jurisdiction", "Supported jurisdiction"},
    {"kyc.sanctions", "Sanctions screening"},
    {"kyc.sanctions_floor", "Sanctions screening (non-waivable floor)"},
    {"kyc.enhanced_review", "Enhanced review"},
    {"kyc.welcome", "Onboarding review"},
    {"kyc.review", "Periodic review"},
    {"kyc.remediations", "Remediation closure"},
    {"kyc.accounts", "Account balance freeze"},
    {"kyc.tier", "Risk-level review"},
    {"kyc.migration", "E-mail domain migration"},
    {"kyc.mfa", "MFA enrolment"}
  ]

  defp seed_controls(organization_id, catalog) do
    for {gap, title} <- @gaps,
        not exists?(Control, organization_id: organization_id, control_id: gap),
        do: seed_control(organization_id, catalog, gap, title)
  end

  defp seed_control(organization_id, catalog, gap, title) do
    control =
      Ash.create!(
        Control,
        %{
          organization_id: organization_id,
          catalog_id: catalog.id,
          control_id: gap,
          title: title
        },
        authorize?: false
      )

    Ash.create!(
      ControlRevision,
      %{control_id: control.id, version: "1", statement: title, status: :active},
      authorize?: false
    )

    Ash.create!(
      ControlMapping,
      %{organization_id: organization_id, gap: gap, control_id: gap},
      authorize?: false
    )
  end

  defp seed_rule_set(organization_id) do
    seed_revision(organization_id,
      name: "kyc-baseline",
      revision: "1",
      layer: :global_mandatory,
      source_module: AshEnterprise.Compliance.KycRules,
      activate?: true
    )
  end

  defp seed_non_waivable_rule_set(organization_id) do
    seed_revision(organization_id,
      name: "kyc-non-waivable",
      revision: "1",
      layer: :global_non_waivable,
      source_module: AshEnterprise.Compliance.KycNonWaivableRules,
      activate?: true
    )
  end

  defp seed_strengthening_rule_set(organization_id) do
    seed_revision(organization_id,
      name: "kyc-strengthening",
      revision: "1",
      layer: :tenant_strengthening,
      source_module: AshEnterprise.Compliance.KycStrengtheningRules,
      activate?: true
    )
  end

  # The replay-testable rule change, seeded but NOT activated: revision 2 of
  # the baseline (`kyc.email_domain_migrated` at `:high`) enters the lifecycle
  # as a draft, and driving validate -> approve -> activate -> retire(1) is
  # the replay test's job, not a seed's. The draft is still visible on the
  # rule-sets surface, which is the point of seeding it.
  defp seed_v2_rule_set(organization_id) do
    seed_revision(organization_id,
      name: "kyc-baseline",
      revision: "2",
      layer: :global_mandatory,
      source_module: AshEnterprise.Compliance.KycRulesV2,
      activate?: false
    )
  end

  # One (organization, name, revision) key, content-hashed and immutable: a
  # re-seed finds the row and moves on. `source_module` compiles to the bundle
  # here, at seed time -- the revision stores the JSON, not a reference, so
  # editing the module later changes nothing already seeded.
  defp seed_revision(organization_id, opts) do
    name = Keyword.fetch!(opts, :name)
    revision_number = Keyword.fetch!(opts, :revision)
    layer = Keyword.fetch!(opts, :layer)
    module = Keyword.fetch!(opts, :source_module)
    bundle = module.__bundle__()

    revision =
      case RuleSetRevision
           |> Ash.Query.filter(
             organization_id == ^organization_id and name == ^name and
               revision == ^revision_number
           )
           |> Ash.read_one!(authorize?: false) do
        nil ->
          Ash.create!(
            RuleSetRevision,
            %{
              organization_id: organization_id,
              name: name,
              revision: revision_number,
              layer: layer,
              combining: :deny_overrides,
              source_module: inspect(module),
              rules_json: AshRules.Ir.encode!(bundle),
              content_hash: bundle.content_hash
            },
            actor: SystemActor.seed(),
            authorize?: false
          )

        revision ->
          revision
      end

    # Only one that is still a draft: a revision a later one has replaced stays retired.
    if opts[:activate?] && revision.status == :draft do
      activate(revision)
    end

    revision
  end

  # Split into three find-or-creates rather than one function holding all of
  # them. Each is the same shape -- read one, create it when absent, reconcile
  # it when present -- and stacking three of those in a row was what put this
  # over the complexity bound. The seeding order is the only thing the caller
  # needs to read here.
  defp seed_profile(organization_id) do
    profile = seed_profile_row(organization_id)
    revision = seed_profile_revision(profile)
    attach_to_policy_set(organization_id, revision)

    revision
  end

  defp seed_profile_row(organization_id) do
    Profile
    |> Ash.Query.filter(organization_id == ^organization_id and name == "kyc-tailoring")
    |> Ash.read_one!(authorize?: false)
    |> case do
      nil ->
        Ash.create!(Profile, %{organization_id: organization_id, name: "kyc-tailoring"},
          authorize?: false
        )

      profile ->
        profile
    end
  end

  # Refines the STRENGTHENING rule -- refining a mandatory rule is refused by
  # the compiler, which is exactly the check to exercise.
  defp profile_operations do
    [%{"op" => "refine", "target" => "kyc.mfa_required", "severity" => "high"}]
  end

  defp seed_profile_revision(profile) do
    operations = profile_operations()

    ProfileRevision
    |> Ash.Query.filter(profile_id == ^profile.id and version == "1")
    |> Ash.read_one!(authorize?: false)
    |> case do
      nil ->
        Ash.create!(
          ProfileRevision,
          %{
            profile_id: profile.id,
            version: "1",
            source: "seeded tailoring",
            operations: operations,
            content_hash: content_hash("profile-v1")
          },
          authorize?: false
        )

      revision ->
        reconcile_revision(revision, operations)
    end
  end

  # Revisions are immutable by design; when the seeded operations move on (they
  # did once, mid-development), the correction is a corrected row behind the
  # same version key. Direct repo write: the package ships no update action for
  # revisions, deliberately.
  defp reconcile_revision(revision, operations) do
    if revision.operations != operations do
      AshEnterprise.Repo.update!(Ecto.Changeset.change(revision, operations: operations))
    end

    revision
  end

  # Attach to the tenant's policy set -- creating it here when the compile flow
  # has not made one yet, and updating the ids when it has.
  defp attach_to_policy_set(organization_id, revision) do
    TenantPolicySet
    |> Ash.Query.filter(organization_id == ^organization_id)
    |> Ash.read_one!(authorize?: false)
    |> case do
      nil ->
        Ash.create!(
          TenantPolicySet,
          %{
            organization_id: organization_id,
            name: "compliance-program",
            profile_revision_ids: [revision.id]
          },
          authorize?: false
        )

        :ok

      policy_set ->
        AshEnterprise.Repo.update!(
          Ecto.Changeset.change(policy_set, profile_revision_ids: [revision.id])
        )

        :ok
    end
  end

  defp seed_waiver(organization_id) do
    existing =
      AshCompliance.Resources.PolicyOverride
      |> Ash.Query.filter(
        organization_id == ^organization_id and kind == :waive and
          rule_id == "kyc.review_required"
      )
      |> Ash.Query.filter(is_nil(expires_at) or expires_at > ^now())
      |> Ash.read_one!(authorize?: false)

    if existing do
      Logger.info("Waiver for kyc.review_required already in force; skipping.")
      :ok
    else
      # An override names its own approver, so ash_compliance refuses one from any actor;
      # seeding is trusted code and writes it unauthorized.
      {:ok, _} =
        Ash.create(
          PolicyOverride,
          %{
            organization_id: organization_id,
            kind: :waive,
            rule_id: "kyc.review_required",
            reason:
              "Legacy estate onboarding window: periodic review waived while the " <>
                "e-mail domain migration completes",
            requested_by: "kyc-onboarding",
            approver: "compliance-office",
            approved_at: now(),
            starts_at: now(),
            expires_at: DateTime.add(now(), 30 * 86_400, :second),
            compensating_controls: ["manual-review-queue"]
          },
          authorize?: false
        )

      :ok
    end
  end

  defp activate(revision) do
    as = [actor: SystemActor.seed(), authorize?: false]

    revision
    |> AshCompliance.Domain.validate_rule_set_revision!(as)
    |> AshCompliance.Domain.approve_rule_set_revision!(as)
    |> AshCompliance.Domain.activate_rule_set_revision!(as)
  end

  defp content_hash(term) do
    :crypto.hash(:sha256, inspect(term)) |> Base.encode16(case: :lower)
  end
end

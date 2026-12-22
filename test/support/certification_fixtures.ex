defmodule AshEnterprise.Test.CertificationFixtures do
  @moduledoc """
  Release certification fixtures (JRN-91): candidates `ash_acceptance` compiled from its own
  synthetic test world (`test/fixtures/certification/*.json`), a tenant, and its people.

    * `reviewable`: AC-1 and AC-2 met, AC-3 `review` (one judged item, in French), AC-4
      attested.
    * `unattested`: the same, with AC-4 `insufficient`.
    * `contradicted`: AC-3 `not_met`, AC-1 and AC-2 `insufficient`.

  `with_tree/2` and `with_figure/2` rewrite a candidate and hash it again, as a
  certifying run of another tree, or one whose evidence cites a figure, would leave it.
  """

  import ExUnit.Assertions

  require Ash.Query

  alias AshAcceptance.Evidence.Atom, as: EvAtom
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Quality
  alias AshEnterprise.Security
  alias AshEnterprise.Security.ActorContext

  @dir Path.expand("../fixtures/certification", __DIR__)

  @doc "The candidate JSON named `name`."
  def candidate(name), do: @dir |> Path.join("#{name}.json") |> File.read!() |> Jason.decode!()

  @doc "`json` as a certifying run of the tree `commit` would compile it."
  def with_tree(json, commit) do
    json
    |> Map.put("tree", %{"commit" => commit, "id" => String.reverse(commit)})
    |> rehash()
  end

  @doc """
  `json` with the first atom its review item cites showing a figure whose bytes are `png`.
  Returns `{json, sha256}`.
  """
  def with_figure(json, png) do
    sha = EvAtom.sha256(png)
    [item | _] = AshAcceptance.Review.items(json)
    id = hd(item["cited"])

    atom =
      json["atoms"][id]
      |> Map.put("figure", %{"file" => "#{sha}.png", "file_sha256" => sha})

    atom = Map.put(atom, "digest", EvAtom.json_digest(atom))

    criteria =
      Enum.map(json["criteria"], fn c ->
        case c["evidence"] do
          %{^id => _} = evidence -> %{c | "evidence" => Map.put(evidence, id, atom["digest"])}
          _other -> c
        end
      end)

    json =
      json
      |> put_in(["atoms", id], atom)
      |> Map.put("criteria", criteria)
      |> rehash()

    {json, sha}
  end

  @doc "`json` with its digest computed again, as someone who rewrote it would leave it."
  def rehash(json) do
    digest =
      json
      |> Map.delete("digest")
      |> Jason.encode!()
      |> Jason.decode!()
      |> AshJourneys.Ir.canonical_json()
      |> EvAtom.sha256()

    Map.put(json, "digest", digest)
  end

  @doc "A fresh tenant: `%{org:, admin:}`, the administrator as a person."
  def tenant! do
    n = System.unique_integer([:positive])

    %{organization: organization, user: admin} =
      Seeder.seed_tenant(name: "Certification #{n}", unique_name: "certification-#{n}")

    %{org: organization.id, admin: as_actor(admin, organization.id)}
  end

  @doc "A person in the tenant who holds the QA role and nothing else."
  def qa!(ctx), do: person!(ctx, [Quality.Certification.qa_role()])

  @doc "A person in the tenant who holds the roles named `roles` (none: no grant at all)."
  def person!(ctx, roles) do
    member =
      AshEnterprise.Test.DailyFixtures.member!(
        %{tenant: ctx.org, user: ctx.admin},
        "Staff #{System.unique_integer([:positive])}",
        []
      )

    Enum.each(roles, &assign_role!(ctx.org, member.user, &1))
    as_actor(member.user, ctx.org)
  end

  @doc "`user` with their actor context built now, in `org`."
  def as_actor(user, org), do: ActorContext.attach(user, ActorContext.build(user, tenant: org))

  defp assign_role!(org, user, role_name) do
    seed = SystemActor.seed()

    role =
      Security.Role
      |> Ash.Query.filter(name == ^role_name)
      |> Ash.read_one!(actor: seed, tenant: org)

    assert role, "no role #{role_name} in the tenant"

    Security.UserRole
    |> Ash.Changeset.for_create(
      :assign,
      %{
        user_id: user.id,
        role_id: role.id,
        scoping_business_unit_id: user.owning_business_unit_id
      },
      actor: seed,
      tenant: org
    )
    |> Ash.create!()
  end

  @doc """
  Keeps a `AshEnterprise.Quality.JourneyRun` for each run `json` names, under the manifest
  digest it names, as the run store would have when the runs were recorded. Runs are
  untenanted, so a run already kept by another test is left as it is.
  """
  def keep_runs!(json) do
    for run <- json["runs"] do
      kept? =
        Quality.JourneyRun
        |> Ash.Query.filter(
          run_id == ^run["run_id"] and journey == ^run["journey"] and locale == ^run["locale"] and
            attempt == ^run["attempt"]
        )
        |> Ash.exists?(authorize?: false)

      unless kept? do
        Quality.JourneyRun
        |> Ash.Changeset.for_create(
          :record,
          %{
            run_id: run["run_id"],
            journey: run["journey"],
            locale: run["locale"],
            attempt: run["attempt"],
            commit: json["tree"]["commit"],
            tree_id: json["tree"]["id"],
            clean: true,
            environment: :test,
            status: :passed,
            evidence: true,
            manifest_sha256: run["manifest_sha256"]
          },
          actor: SystemActor.oban()
        )
        |> Ash.create!()
      end
    end

    json
  end

  @doc "Ingests `json` as the certifying run's job would, authored by `author`."
  def ingest!(ctx, json, author, opts \\ []) do
    Quality.ingest_certification_candidate!(
      json,
      author.id,
      Keyword.merge([actor: SystemActor.oban(), tenant: ctx.org], opts)
    )
  end

  @doc "The review items of `candidate`, read without authorization."
  def items(candidate) do
    Quality.CertificationReviewItem
    |> Ash.Query.filter(candidate_id == ^candidate.id)
    |> Ash.Query.sort(item_key: :asc)
    |> Ash.read!(authorize?: false, tenant: candidate.organization_id)
  end

  @doc "`candidate` as stored now."
  def reload(candidate),
    do:
      Ash.get!(Quality.CertificationCandidate, candidate.id,
        authorize?: false,
        tenant: candidate.organization_id
      )
end

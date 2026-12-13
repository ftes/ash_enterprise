defmodule AshEnterprise.Quality.Certification do
  @moduledoc """
  Certifying a release (JRN-91): this host's rows for the rules `ash_acceptance` holds
  (`AshAcceptance.Review`, `AshAcceptance.Certification`).

  A certifying run compiles a candidate (`AshAcceptance.Candidate`) for one source tree.
  It is ingested as a `AshEnterprise.Quality.CertificationCandidate`, whose review items
  (`AshEnterprise.Quality.CertificationReviewItem`) are the model answers no certified
  band admitted. A person who holds the **QA** role decides each (the item's `admit`,
  `reject` or `cannot_tell`, which records the decision on it), may waive an insufficient criterion
  with a written reason (`AshEnterprise.Quality.CertificationWaiver`), and two of them
  sign (`AshEnterprise.Quality.CertificationSignature`). The second signature writes the
  statement. A deploy of a tree asks `release_gate/3`.

  ## The QA role

  Deciding, waiving and signing need the role as well as the grant: the `QA` role
  (`qa_role/0`), held now, directly or through a team, as
  `AshEnterprise.Security.PrivilegedRoles.holder_ids/2` counts it. An Administrator holds
  every grant, so without this an Administrator could sign; the role is the certifying
  act, as the approver role is for a four-eyes approval (`AshEnterprise.Execution.Approval`).
  It is asked in the actions' own changes, never in a policy check: it reads.
  """

  require Ash.Query

  alias AshEnterprise.Audit.LockOrder

  alias AshEnterprise.Quality.{
    CertificationCandidate,
    CertificationReviewItem,
    CertificationSignature,
    CertificationWaiver
  }

  alias AshEnterprise.Security.{ActorContext, PrivilegedRoles, Role}

  @qa_role "QA"

  @doc "The name of the role that decides, waives and signs."
  @spec qa_role() :: String.t()
  def qa_role, do: @qa_role

  @doc """
  Whether `actor` is a person who holds the QA role in `tenant` now. A system actor and
  an automation principal are not.
  """
  @spec qa?(map() | nil, Ash.UUID.t() | nil) :: boolean()
  def qa?(nil, _tenant), do: false
  def qa?(_actor, nil), do: false

  def qa?(actor, tenant) do
    context = ActorContext.for_actor(actor)

    with false <- context.system?,
         nil <- context.automation,
         user_id when is_binary(user_id) <- context.user_id,
         %Role{id: role_id} <- qa_role_row(tenant) do
      user_id in PrivilegedRoles.holder_ids(role_id, authorize?: false, tenant: tenant)
    else
      _not_a_qa_person -> false
    end
  end

  defp qa_role_row(tenant) do
    Role
    |> Ash.Query.filter(name == ^@qa_role)
    |> Ash.read_one!(authorize?: false, tenant: tenant)
  end

  @doc "How long a signed certification lets a deploy through, in days."
  @spec ttl_days() :: pos_integer()
  def ttl_days, do: config(:ttl_days, 30)

  @doc "The options `AshAcceptance.Certification.statement/2` is called with for `candidate`."
  @spec statement_opts(map()) :: keyword()
  def statement_opts(candidate) do
    [
      verifier: config(:verifier, "https://github.com/lukegalea/ash_enterprise/certification"),
      resource_uri:
        "#{config(:repository, "git+https://github.com/lukegalea/ash_enterprise")}@#{candidate.tree_commit}",
      version: %{"ash_enterprise" => to_string(Application.spec(:ash_enterprise, :vsn))}
    ]
  end

  defp config(key, default),
    do: :ash_enterprise |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)

  @doc """
  The certification `AshAcceptance.Certification` reads, built from `candidate`'s rows in
  its tenant. Read without authorization: it is called on an action's own write path,
  after the action's policies admitted the caller.
  """
  @spec certification(map()) :: AshAcceptance.Certification.certification()
  def certification(candidate) do
    opts = [authorize?: false, tenant: candidate.organization_id]
    of = fn resource -> rows(resource, candidate.id, opts) end

    %{
      candidate: candidate.content,
      decisions:
        CertificationReviewItem
        |> of.()
        |> Enum.reject(&is_nil(&1.decision))
        |> Enum.sort_by(&{&1.item_key, &1.id})
        |> Enum.map(&CertificationReviewItem.as_rule/1),
      waivers: Enum.map(of.(CertificationWaiver), &CertificationWaiver.as_rule/1),
      signatures: Enum.map(of.(CertificationSignature), &CertificationSignature.as_rule/1),
      author: candidate.author_id,
      statement: candidate.statement,
      revoked:
        candidate.revoked_at &&
          %{
            "by" => candidate.revoked_by_id,
            "reason" => candidate.revoke_reason,
            "at" => DateTime.to_iso8601(candidate.revoked_at)
          },
      expires_at: candidate.expires_at
    }
  end

  defp rows(resource, candidate_id, opts) do
    resource
    |> Ash.Query.filter(candidate_id == ^candidate_id)
    |> Ash.Query.sort(created_on: :asc, id: :asc)
    |> Ash.read!(opts)
  end

  @doc """
  The candidate `id` in `tenant`, read inside the caller's transaction with its row
  locked: deciding, waiving and signing one candidate are taken one at a time, so a
  decision cannot land between a signature's check and its write. The tenant's audit lock
  is taken before it, as the candidate's own writes do.
  """
  @spec lock_candidate!(Ash.UUID.t(), Ash.UUID.t()) :: map() | nil
  def lock_candidate!(id, tenant) do
    CertificationCandidate
    |> Ash.Query.filter(id == ^id)
    |> LockOrder.lock_rows(:for_update, tenant)
    |> Ash.read_one!(authorize?: false, tenant: tenant)
  end

  @doc """
  `changeset` with the refusal `reason` added as an error on `field`, or the changeset
  itself on `:ok`.
  """
  @spec refuse(Ash.Changeset.t(), :ok | {:refused, String.t()}, atom()) :: Ash.Changeset.t()
  def refuse(changeset, :ok, _field), do: changeset

  def refuse(changeset, {:refused, reason}, field),
    do: Ash.Changeset.add_error(changeset, field: field, message: reason)

  @doc """
  The release gate for a deploy of the tree `tree_commit` (a full SHA; `tree_id`, the git
  tree's SHA, when the deploy knows it) in `tenant`: `{:ok, summary}` or
  `{:refused, reasons}` (`AshAcceptance.Certification.gate/3`). Of the candidates of
  exactly that tree, the newest signed one is asked; with none signed, the newest of any
  state, so the refusal says why; with none at all, the gate fails closed. The run
  manifests the statement names are checked against the evidence store. It reads only.
  """
  @spec release_gate(String.t() | nil, String.t() | nil, Ash.UUID.t()) ::
          {:ok, map()} | {:refused, [String.t()]}
  def release_gate(tree_commit, tree_id, tenant) do
    tree = %{"commit" => tree_commit, "id" => tree_id}

    candidates =
      CertificationCandidate
      |> Ash.Query.filter(tree_commit == ^(tree_commit || ""))
      |> Ash.Query.sort(created_on: :desc, id: :desc)
      |> Ash.read!(authorize?: false, tenant: tenant)

    case Enum.find(candidates, &(&1.status == :signed)) || List.first(candidates) do
      nil ->
        AshAcceptance.Certification.gate(nil, tree)

      candidate ->
        cert = certification(candidate)

        AshAcceptance.Certification.gate(cert, tree, manifests: manifests(candidate.content))
    end
  end

  # The SHA-256 of each run manifest the evidence store keeps, under the uri a statement
  # names it by.
  defp manifests(content) do
    runs = content["runs"] || []
    shas = Enum.map(runs, & &1["manifest_sha256"])

    kept =
      AshEnterprise.Quality.JourneyRun
      |> Ash.Query.filter(manifest_sha256 in ^shas)
      |> Ash.Query.select([:manifest_sha256])
      |> Ash.read!(authorize?: false)
      |> MapSet.new(& &1.manifest_sha256)

    for run <- runs, into: %{} do
      uri = "ash_journeys:run/#{run["run_id"]}/#{run["journey"]}/#{run["locale"]}"
      {uri, if(MapSet.member?(kept, run["manifest_sha256"]), do: run["manifest_sha256"])}
    end
  end
end

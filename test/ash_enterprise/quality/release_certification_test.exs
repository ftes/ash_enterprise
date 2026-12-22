defmodule AshEnterprise.Quality.ReleaseCertificationTest do
  @moduledoc """
  Certifying a release (JRN-91): a candidate ingested, its review items decided by people
  who hold the QA role, an insufficient criterion waived, two QA signatures, the in-toto
  statement, and the release gate a deploy of a tree asks.

  Phrased first as what must not happen, one test per refusal: the same person twice, the
  author, a person without the QA role (an administrator among them), another tenant, a
  half-signed or unsigned candidate at the gate, `not_met` signed, `insufficient` signed
  without a waiver, a waiver of `not_met`, a stale decision, anything changed after
  signing started, a tampered statement, another tree, an expired or revoked
  certification. The candidates are `ash_acceptance`'s synthetic test world.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.CertificationFixtures

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Quality
  alias AshEnterprise.Repo

  @tree "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  @other_tree "cccccccccccccccccccccccccccccccccccccccc"

  setup do
    ctx = tenant!()
    ctx = Map.merge(ctx, %{qa1: qa!(ctx), qa2: qa!(ctx), author: qa!(ctx)})
    {:ok, ctx}
  end

  defp opts(ctx, who), do: [actor: Map.fetch!(ctx, who), tenant: ctx.org]

  defp decide(ctx, item, who, action \\ :admit, input \\ %{reason: "read the figure"}) do
    item
    |> Ash.Changeset.for_update(action, input, opts(ctx, who))
    |> Ash.update()
  end

  defp decide_all!(ctx, candidate, action \\ :admit) do
    for item <- items(candidate), do: {:ok, _} = decide(ctx, item, :qa1, action)
    candidate
  end

  defp sign(ctx, candidate, who),
    do: Quality.sign_certification(candidate.id, opts(ctx, who))

  defp waive(ctx, candidate, criterion, reason, who \\ :qa1),
    do: Quality.waive_criterion(candidate.id, criterion, reason, opts(ctx, who))

  defp gate(ctx, tree \\ @tree, who \\ :admin),
    do: Quality.release_gate!(tree, opts(ctx, who))

  defp signed!(ctx, json \\ candidate("reviewable")) do
    candidate = ingest!(ctx, keep_runs!(json), ctx.author)
    decide_all!(ctx, candidate)
    {:ok, _} = sign(ctx, candidate, :qa1)
    {:ok, _} = sign(ctx, candidate, :qa2)
    reload(candidate)
  end

  defp message(error), do: Exception.message(error)

  # --- ingesting ---------------------------------------------------------------------------

  describe "ingesting a candidate" do
    test "keeps a candidate that verifies, with its review items, in review", ctx do
      candidate = ingest!(ctx, candidate("reviewable"), ctx.author)

      assert candidate.status == :in_review
      assert candidate.tree_commit == @tree
      assert candidate.author_id == ctx.author.id
      assert [item] = items(candidate)
      assert item.criterion == "OFF-1/AC-3"
      assert item.kind == "judged"
      assert item.locale == "fr"
      assert item.model_verdict == "supports"
      assert is_nil(item.decision)
      assert item.cited_atoms != []
    end

    test "a person cannot ingest a candidate; only the certifying run's job does", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               Quality.ingest_certification_candidate(
                 candidate("reviewable"),
                 ctx.author.id,
                 opts(ctx, :admin)
               )
    end

    test "a candidate that does not verify is refused: tampered, format 1, or a short SHA",
         ctx do
      json = candidate("reviewable")
      tampered = put_in(json, ["summary", "met"], 4)
      format1 = json |> Map.put("format", 1) |> rehash()
      short = with_tree(json, "abc123")

      for {bad, says} <- [
            {tampered, "does not hash to its digest"},
            {format1, "format 2"},
            {short, "full commit SHA"}
          ] do
        assert {:error, error} =
                 Quality.ingest_certification_candidate(bad, ctx.author.id,
                   actor: SystemActor.oban(),
                   tenant: ctx.org
                 )

        assert message(error) =~ says
      end
    end

    test "an atom that does not hash to its digest is refused", ctx do
      json = candidate("reviewable")
      [id | _] = Map.keys(json["atoms"])
      json = json |> put_in(["atoms", id, "text"], "something else") |> rehash()

      assert {:error, error} =
               Quality.ingest_certification_candidate(json, ctx.author.id,
                 actor: SystemActor.oban(),
                 tenant: ctx.org
               )

      assert message(error) =~ "does not hash to its digest"
    end

    test "a newer candidate of the same line supersedes one still in review", ctx do
      older = ingest!(ctx, candidate("reviewable"), ctx.author)
      _newer = ingest!(ctx, with_tree(candidate("reviewable"), @other_tree), ctx.author)

      assert reload(older).status == :superseded
    end
  end

  # --- deciding ----------------------------------------------------------------------------

  describe "deciding a review item" do
    setup ctx do
      candidate = ingest!(ctx, candidate("reviewable"), ctx.author)
      [item] = items(candidate)
      %{candidate: candidate, item: item}
    end

    test "a QA person's decision is recorded with the item's evidence digest", ctx do
      assert {:ok, decided} = decide(ctx, ctx.item, :qa1)
      assert decided.decision == "supports"
      assert decided.decided_by_id == ctx.qa1.id
      assert decided.decision_reason == "read the figure"
      assert decided.item_digest == ctx.item.item_digest
    end

    test "an administrator without the QA role is refused", ctx do
      assert {:error, error} = decide(ctx, ctx.item, :admin)
      assert message(error) =~ "only a person who holds the QA role"
    end

    test "a person with no grant cannot reach the item at all", ctx do
      nobody = person!(ctx, [])
      ctx = Map.put(ctx, :nobody, nobody)
      assert {:error, %Ash.Error.Forbidden{}} = decide(ctx, ctx.item, :nobody)

      assert [] ==
               Quality.list_certification_review_items!(opts(ctx, :nobody))
    end

    test "a QA person of another tenant can neither read nor decide the item", ctx do
      other = tenant!()
      stranger = qa!(other)

      assert [] ==
               Quality.list_certification_review_items!(actor: stranger, tenant: other.org)

      assert {:error, _} =
               ctx.item
               |> Ash.Changeset.for_update(:admit, %{}, actor: stranger, tenant: ctx.org)
               |> Ash.update()

      assert {:error, _} =
               ctx.item
               |> Ash.Changeset.for_update(:admit, %{}, actor: stranger, tenant: other.org)
               |> Ash.update()

      assert is_nil(Ash.reload!(ctx.item, authorize?: false).decision)
    end

    test "an item is decided once", ctx do
      assert {:ok, _} = decide(ctx, ctx.item, :qa1)
      item = Ash.reload!(ctx.item, authorize?: false)
      assert {:error, error} = decide(ctx, item, :qa2, :reject)
      assert message(error) =~ "already decided"
    end

    test "a decision made on other evidence is refused", ctx do
      assert {:error, error} =
               decide(ctx, ctx.item, :qa1, :admit, %{item_digest: String.duplicate("0", 64)})

      assert message(error) =~ "not the evidence the decision was made on"
    end

    test "a decision made on another candidate or tree is stale", ctx do
      assert {:error, error} =
               decide(ctx, ctx.item, :qa1, :admit, %{tree_id: String.duplicate("d", 40)})

      assert message(error) =~ "stale"

      assert {:error, error} =
               decide(ctx, ctx.item, :qa1, :admit, %{candidate_digest: String.duplicate("e", 64)})

      assert message(error) =~ "stale"
    end

    test "an item of a candidate a newer tree superseded is stale", ctx do
      _newer = ingest!(ctx, with_tree(candidate("reviewable"), @other_tree), ctx.author)

      assert {:error, error} = decide(ctx, ctx.item, :qa1)
      assert message(error) =~ "stale"
    end

    test "a model's supports is never met without a decision: undecided, nothing can be signed",
         ctx do
      assert {:error, error} = sign(ctx, ctx.candidate, :qa1)
      assert message(error) =~ "is not decided"
      assert gate(ctx)["passed"] == false
    end

    test "a QA person's contradicts makes the criterion not met, and nothing can be signed",
         ctx do
      assert {:ok, _} = decide(ctx, ctx.item, :qa1, :reject)
      assert {:error, error} = sign(ctx, ctx.candidate, :qa1)
      assert message(error) =~ "OFF-1/AC-3 is not_met"
    end
  end

  # --- waivers -----------------------------------------------------------------------------

  describe "waiving a criterion" do
    test "an insufficient criterion is waived with a written reason by a QA person", ctx do
      candidate = ingest!(ctx, candidate("unattested"), ctx.author)

      assert {:ok, waiver} = waive(ctx, candidate, "OFF-1/AC-4", "attested on paper")
      assert waiver.waived_by_id == ctx.qa1.id
      assert {:error, error} = waive(ctx, candidate, "OFF-1/AC-4", "again", :qa2)
      assert message(error) =~ "already waived"
    end

    test "a waiver without a reason is refused", ctx do
      candidate = ingest!(ctx, candidate("unattested"), ctx.author)
      assert {:error, %Ash.Error.Invalid{}} = waive(ctx, candidate, "OFF-1/AC-4", "   ")
    end

    test "a waiver cannot be applied to not met", ctx do
      candidate = ingest!(ctx, candidate("contradicted"), ctx.author)
      assert {:error, error} = waive(ctx, candidate, "OFF-1/AC-3", "we will fix it later")
      assert message(error) =~ "a waiver cannot be applied to not met"
    end

    test "a met criterion cannot be waived", ctx do
      candidate = ingest!(ctx, candidate("unattested"), ctx.author)
      assert {:error, error} = waive(ctx, candidate, "OFF-1/AC-1", "no need")
      assert message(error) =~ "only an insufficient criterion can be waived"
    end

    test "a waiver does not stand in for a review decision: an undecided item still blocks signing",
         ctx do
      candidate = ingest!(ctx, keep_runs!(candidate("reviewable")), ctx.author)

      # Undecided, AC-3's review counts as insufficient, so it can be waived; signing still
      # needs every item decided.
      assert {:ok, _} = waive(ctx, candidate, "OFF-1/AC-3", "cannot tell from the figure")
      assert {:error, error} = sign(ctx, candidate, :qa1)
      assert message(error) =~ "is not decided"
    end

    test "an administrator without the QA role cannot waive", ctx do
      candidate = ingest!(ctx, candidate("unattested"), ctx.author)
      assert {:error, error} = waive(ctx, candidate, "OFF-1/AC-4", "attested", :admin)
      assert message(error) =~ "only a person who holds the QA role"
    end
  end

  # --- signing -----------------------------------------------------------------------------

  describe "signing" do
    test "two distinct QA people sign; the second writes the statement", ctx do
      candidate = ingest!(ctx, candidate("reviewable"), ctx.author)
      decide_all!(ctx, candidate)

      assert {:ok, first} = sign(ctx, candidate, :qa1)
      assert first.signer_id == ctx.qa1.id
      assert reload(candidate).status == :signing
      assert gate(ctx)["passed"] == false
      assert hd(gate(ctx)["problems"]) =~ "signing (1 of 2 signatures)"

      assert {:ok, _second} = sign(ctx, candidate, :qa2)
      signed = reload(candidate)
      assert signed.status == :signed
      assert signed.statement["_type"] == "https://in-toto.io/Statement/v1"

      assert signed.statement_digest ==
               AshAcceptance.Certification.statement_digest(signed.statement)

      assert DateTime.compare(signed.expires_at, DateTime.utc_now()) == :gt
    end

    test "the same person cannot sign twice", ctx do
      candidate = ingest!(ctx, candidate("reviewable"), ctx.author)
      decide_all!(ctx, candidate)
      assert {:ok, _} = sign(ctx, candidate, :qa1)
      assert {:error, error} = sign(ctx, candidate, :qa1)
      assert message(error) =~ "one person signs once"
    end

    test "the person who triggered the certifying run cannot sign it", ctx do
      candidate = ingest!(ctx, candidate("reviewable"), ctx.author)
      decide_all!(ctx, candidate)
      assert {:error, error} = sign(ctx, candidate, :author)
      assert message(error) =~ "triggered the certifying run cannot sign"
    end

    test "an administrator without the QA role cannot sign", ctx do
      candidate = ingest!(ctx, candidate("reviewable"), ctx.author)
      decide_all!(ctx, candidate)
      assert {:error, error} = sign(ctx, candidate, :admin)
      assert message(error) =~ "only a person who holds the QA role may sign"
    end

    test "a person with no grant, and a QA person of another tenant, cannot sign", ctx do
      candidate = ingest!(ctx, candidate("reviewable"), ctx.author)
      decide_all!(ctx, candidate)
      nobody = person!(ctx, [])

      assert {:error, %Ash.Error.Forbidden{}} =
               sign(Map.put(ctx, :nobody, nobody), candidate, :nobody)

      other = tenant!()
      stranger = qa!(other)

      assert {:error, _} =
               Quality.sign_certification(candidate.id, actor: stranger, tenant: other.org)

      assert {:error, _} =
               Quality.sign_certification(candidate.id, actor: stranger, tenant: ctx.org)

      assert reload(candidate).status == :in_review
    end

    test "any not met blocks signing", ctx do
      candidate = ingest!(ctx, candidate("contradicted"), ctx.author)
      assert {:error, error} = sign(ctx, candidate, :qa1)
      assert message(error) =~ "OFF-1/AC-3 is not_met"
    end

    test "an insufficient criterion blocks signing unless it is waived, and the statement names the waiver",
         ctx do
      candidate = ingest!(ctx, keep_runs!(candidate("unattested")), ctx.author)
      decide_all!(ctx, candidate)
      assert {:error, error} = sign(ctx, candidate, :qa1)
      assert message(error) =~ "OFF-1/AC-4 is insufficient"

      assert {:ok, _} = waive(ctx, candidate, "OFF-1/AC-4", "attested on paper by the owner")
      assert {:ok, _} = sign(ctx, candidate, :qa1)
      assert {:ok, _} = sign(ctx, candidate, :qa2)

      statement = reload(candidate).statement
      cert = statement["predicate"]["certification"]

      assert [
               %{
                 "criterion" => "OFF-1/AC-4",
                 "reason" => "attested on paper by the owner",
                 "by" => by
               }
             ] =
               cert["waivers"]

      assert by == ctx.qa1.id
      assert gate(ctx)["waived"] == ["OFF-1/AC-4"]
    end

    test "once signing starts, no decision or waiver is taken", ctx do
      candidate = ingest!(ctx, candidate("unattested"), ctx.author)
      decide_all!(ctx, candidate)
      {:ok, _} = waive(ctx, candidate, "OFF-1/AC-4", "attested on paper")
      {:ok, _} = sign(ctx, candidate, :qa1)

      assert {:error, error} = waive(ctx, candidate, "OFF-1/AC-4", "again", :qa2)
      assert message(error) =~ "signing has started"
    end

    test "a candidate changed after the first signature cannot be signed again", ctx do
      candidate = ingest!(ctx, candidate("reviewable"), ctx.author)
      decide_all!(ctx, candidate)
      {:ok, _} = sign(ctx, candidate, :qa1)

      tamper!(candidate, ["criteria", "2", "verdict"], ~s("met"))

      assert {:error, error} = sign(ctx, candidate, :qa2)
      assert message(error) =~ ~r/changed after signing started|does not verify|does not hash/
    end
  end

  # --- the statement -----------------------------------------------------------------------

  describe "the statement" do
    test "names the approvers, decisions, evidence digests and the model, prompt and band-table versions",
         ctx do
      signed = signed!(ctx)
      statement = signed.statement
      predicate = statement["predicate"]
      cert = predicate["certification"]

      assert [%{"digest" => %{"gitCommit" => @tree}}] = statement["subject"]
      assert statement["predicateType"] == "https://slsa.dev/verification_summary/v1"
      assert predicate["verificationResult"] == "PASSED"
      assert cert["author"] == ctx.author.id

      assert Enum.sort(Enum.map(cert["approvers"], & &1["id"])) ==
               Enum.sort([ctx.qa1.id, ctx.qa2.id])

      assert [%{"decision" => "supports", "by" => by}] = cert["decisions"]
      assert by == ctx.qa1.id

      # Every evidence digest the statement names is the digest the candidate stored.
      stored = AshAcceptance.Candidate.evidence(signed.content)
      assert cert["evidence"] == stored
      assert Map.has_key?(cert["versions"], "models")
      assert Map.has_key?(cert["versions"], "prompts")
      assert Map.has_key?(cert["versions"], "bandTable")

      assert {:ok, ^statement} =
               Quality.export_certification_statement(signed.id, opts(ctx, :qa1))
    end

    test "an unsigned candidate has no statement to export", ctx do
      candidate = ingest!(ctx, candidate("reviewable"), ctx.author)

      assert {:error, error} =
               Quality.export_certification_statement(candidate.id, opts(ctx, :qa1))

      assert message(error) =~ "in_review"
    end
  end

  # --- the release gate --------------------------------------------------------------------

  describe "the release gate" do
    test "passes a deploy of exactly the signed tree", ctx do
      signed = signed!(ctx)
      result = gate(ctx)

      assert result["passed"] == true, inspect(result)
      assert result["candidate"] == signed.digest
      assert result["statement"] == signed.statement_digest
      assert result["approvers"] == Enum.sort([ctx.qa1.id, ctx.qa2.id])
    end

    test "refuses a certification whose run manifests the evidence store does not hold",
         ctx do
      candidate = ingest!(ctx, candidate("reviewable"), ctx.author)
      decide_all!(ctx, candidate)
      {:ok, _} = sign(ctx, candidate, :qa1)
      {:ok, _} = sign(ctx, candidate, :qa2)

      # No run of the candidate was kept (`keep_runs!/1` was not called).
      assert %{"passed" => false, "problems" => problems} = gate(ctx)
      assert Enum.all?(problems, &(&1 =~ "is not the one the evidence store holds"))
    end

    test "with no certification, fails closed", ctx do
      assert %{"passed" => false, "problems" => [problem]} = gate(ctx)
      assert problem =~ "no certification is recorded for tree #{@tree}"
    end

    test "refuses another tree, and a tree id that does not match", ctx do
      _signed = signed!(ctx)

      assert %{"passed" => false, "problems" => [problem]} = gate(ctx, @other_tree)
      assert problem =~ "no certification is recorded"

      assert %{"passed" => false} =
               Quality.release_gate!(
                 @tree,
                 %{tree_id: String.duplicate("f", 40)},
                 opts(ctx, :admin)
               )
    end

    test "refuses an unsigned and a half-signed candidate", ctx do
      candidate = ingest!(ctx, candidate("reviewable"), ctx.author)
      assert %{"passed" => false, "problems" => [p1]} = gate(ctx)
      assert p1 =~ "in_review"

      decide_all!(ctx, candidate)
      {:ok, _} = sign(ctx, candidate, :qa1)
      assert %{"passed" => false, "problems" => [p2]} = gate(ctx)
      assert p2 =~ "signing"
    end

    test "refuses an expired certification", ctx do
      signed = signed!(ctx)

      Repo.query!(
        "UPDATE quality_certification_candidates SET expires_at = now() - interval '1 day' WHERE id = $1",
        [Ecto.UUID.dump!(signed.id)]
      )

      assert %{"passed" => false, "problems" => [problem]} = gate(ctx)
      assert problem =~ "expired"
    end

    test "refuses a revoked certification; revoking needs the write grant QA does not hold",
         ctx do
      signed = signed!(ctx)

      assert {:error, %Ash.Error.Forbidden{}} =
               Quality.revoke_certification(signed, "a defect was found", opts(ctx, :qa1))

      assert {:ok, revoked} =
               Quality.revoke_certification(signed, "a defect was found", opts(ctx, :admin))

      assert revoked.status == :revoked
      assert %{"passed" => false, "problems" => [problem]} = gate(ctx)
      assert problem =~ "revoked: a defect was found"
    end

    test "refuses a certification whose verdict changed after it was signed", ctx do
      signed = signed!(ctx)
      tamper!(signed, ["criteria", "0", "verdict"], ~s("insufficient"))

      assert %{"passed" => false, "problems" => [problem]} = gate(ctx)
      assert problem =~ "invalidated"
    end

    test "refuses a certification whose evidence digest, model, prompt or band-table version changed",
         _ctx do
      changes = [
        {["atoms", "A28804ce8d588", "digest"], ~s("#{String.duplicate("0", 64)}")},
        {["versions", "judge", "components", "verdicter", "model"], ~s("another-model")},
        {["versions", "judge", "prompts", "verdict"], ~s("#{String.duplicate("1", 64)}")},
        {["versions", "judge", "band_table"], ~s("another-table")}
      ]

      for {path, value} <- changes do
        ctx = tenant!()
        ctx = Map.merge(ctx, %{qa1: qa!(ctx), qa2: qa!(ctx), author: qa!(ctx)})
        signed = signed!(ctx)
        assert gate(ctx)["passed"] == true

        tamper!(signed, path, value)

        assert %{"passed" => false, "problems" => problems} = gate(ctx), path
        assert Enum.join(problems) =~ ~r/invalidated|does not|no longer/, path
      end
    end

    test "refuses a tampered statement", ctx do
      signed = signed!(ctx)

      tamper_statement!(
        signed,
        ["predicate", "certification", "evidence"],
        Jason.encode!(%{"A000000000000" => String.duplicate("0", 64)})
      )

      assert %{"passed" => false, "problems" => problems} = gate(ctx)
      assert problems != []
    end

    test "a person with no grant, or of another tenant, gets no answer for this tenant", ctx do
      _signed = signed!(ctx)
      nobody = person!(ctx, [])

      assert {:error, %Ash.Error.Forbidden{}} =
               Quality.release_gate(@tree, actor: nobody, tenant: ctx.org)

      other = tenant!()

      assert %{"passed" => false} =
               Quality.release_gate!(@tree, actor: other.admin, tenant: other.org)
    end
  end

  # --- the QA role -------------------------------------------------------------------------

  test "the QA role is seeded with every tenant, held by nobody, never implied by Administrator",
       ctx do
    refute Quality.Certification.qa?(ctx.admin, ctx.org)
    assert Quality.Certification.qa?(ctx.qa1, ctx.org)
    refute Quality.Certification.qa?(SystemActor.oban(), ctx.org)
    refute Quality.Certification.qa?(ctx.qa1, tenant!().org)
  end

  # --- helpers -------------------------------------------------------------------------------

  # Changes the stored candidate's content behind the actions' back, as a direct write to
  # the database would.
  defp tamper!(candidate, path, value) do
    Repo.query!(
      "UPDATE quality_certification_candidates SET content = jsonb_set(content, $1::text[], $2::jsonb) WHERE id = $3",
      [path, value, Ecto.UUID.dump!(candidate.id)]
    )
  end

  defp tamper_statement!(candidate, path, value) do
    Repo.query!(
      "UPDATE quality_certification_candidates SET statement = jsonb_set(statement, $1::text[], $2::jsonb) WHERE id = $3",
      [path, value, Ecto.UUID.dump!(candidate.id)]
    )
  end
end

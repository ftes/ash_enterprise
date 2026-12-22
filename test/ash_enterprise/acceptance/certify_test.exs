defmodule AshEnterprise.Acceptance.CertifyTest do
  @moduledoc """
  The certify compile and its ingest (JRN-93), end to end on this host with a stub judge
  standing in for the homelab one:

    * recorded runs of the offboarding acceptance journey, in English and French, compile
      into one candidate for `OFF-1`; runs of another tree, retried runs and a
      pseudo-locale run are excluded with their reasons and never read; every judged
      result is `review`; the ledger holds every model answer;
    * compiled on the deployment (given a tenant), every decision and verdict is a row of
      the tenant's judgment ledger, read back as its administrator;
    * a tenant that is not an active organization of the deployment (unknown, not an id,
      deactivated, archived) is refused by the compile and the ingest before anything is
      written;
    * the ingest records the file ledger's entries in the tenant's judgment ledger, and an
      ingest repeated adds nothing; it refuses, writing nothing, a ledger missing an entry,
      a line of another candidate, a changed line (an answer, a hash), a line naming a
      tenant, no ledger at all, and a candidate whose entries are in another tenant's
      judgment ledger;
    * the candidate is ingested with its runs on the deployment, the release gate refuses
      the tree, two people who hold the QA role decide the review items and sign, and the
      gate admits the tree;
    * a judge that is unavailable (an endpoint that does not answer, a wrong canary, a
      ledger that cannot write, no judge at all) stops the compile: no candidate, no other
      model tried, and the task exits 10;
    * a manifest that does not read, no runs, an output directory already used, and a
      commit or tree that is not a full SHA are refused.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.CertificationFixtures, only: [tenant!: 0, qa!: 1, items: 1, reload: 1]

  alias AshEnterprise.Acceptance.{Certify, LedgerImport}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Quality
  alias AshEnterprise.Test.Acceptance.{LeaverRuns, StubJudge}

  @moduletag :tmp_dir
  # Ingesting keeps run manifests in the evidence store (`AshEvidence.Repo`).
  @moduletag evidence: true

  defp runs!(dir, opts \\ []) do
    run_id = Keyword.get(opts, :run_id, "ci-#{System.unique_integer([:positive])}")

    for locale <- ["en", "fr"],
        do: LeaverRuns.write!(dir, locale, Keyword.put(opts, :run_id, run_id))

    run_id
  end

  defp compile(runs, out, opts \\ []) do
    tree = LeaverRuns.tree()

    Certify.compile(
      runs,
      Keyword.merge(
        [commit: tree.commit, tree_id: tree.id, out: out, judge: StubJudge.config(pid: self())],
        opts
      )
    )
  end

  defp verdicts(candidate), do: Map.new(candidate.criteria, &{&1["id"], &1["verdict"]})

  defp candidate_tree,
    do: %{"commit" => LeaverRuns.tree().commit, "id" => LeaverRuns.tree().id}

  defp organization!(id), do: AshEnterprise.Accounts.get_organization!(id, authorize?: false)

  defp flush_judge_calls do
    receive do
      {:judge_called, _, _} -> flush_judge_calls()
    after
      0 -> :ok
    end
  end

  defp nothing_written!(out) do
    refute File.exists?(Path.join(out, "candidate.json"))
    refute File.exists?(Path.join(out, "runs"))
  end

  describe "compiling" do
    test "first-attempt runs of the tree compile into one candidate for the offboarding criteria",
         %{tmp_dir: tmp} do
      runs = Path.join(tmp, "runs")
      run_id = runs!(runs)

      other =
        runs!(runs, tree: %{commit: String.duplicate("c", 40), id: String.duplicate("d", 40)})

      retried = runs!(runs, retries: 1)
      flaky = runs!(runs, attempts: 2)
      LeaverRuns.pseudo!(runs, "pseudo-#{run_id}")
      out = Path.join(tmp, "out")

      # The compile is scoped to the offboarding criteria, as its name says: the
      # host declares MDM-1 too, and this run records no steward journey.
      assert {:ok, %{candidate: candidate, used: used, excluded: excluded}} =
               compile(runs, out, specs: [AshEnterprise.Acceptance.Offboarding])

      assert candidate.tree == %{
               "commit" => LeaverRuns.tree().commit,
               "id" => LeaverRuns.tree().id
             }

      assert %{"met" => 2, "review" => 1, "not_met" => 0, "insufficient" => 0} = candidate.summary

      assert Enum.map(used, &{&1["run_id"], &1["locale"]}) |> Enum.sort() ==
               [{run_id, "en"}, {run_id, "fr"}]

      # Each excluded run, in each locale, with why.
      codes =
        excluded
        |> Enum.group_by(& &1["run_id"], fn e -> Enum.map(e["reasons"], & &1["code"]) end)
        |> Map.new(fn {id, per_locale} -> {id, per_locale |> List.flatten() |> Enum.uniq()} end)

      assert codes == %{
               other => ["other_tree"],
               retried => ["retried"],
               flaky => ["flaky"],
               "pseudo-#{run_id}" => ["not_captured", "unknown_tree", "other_tree"]
             }

      # Nothing excluded was copied out.
      assert File.ls!(Path.join(out, "runs")) == [run_id]

      assert verdicts(candidate) |> Map.keys() |> Enum.sort() ==
               ["OFF-1/AC-1", "OFF-1/AC-2", "OFF-1/AC-3"]

      # What a model says is never admitted on its own: every judged result is review.
      assert verdicts(candidate) == %{
               "OFF-1/AC-1" => "met",
               "OFF-1/AC-2" => "met",
               "OFF-1/AC-3" => "review"
             }

      # The candidate verifies as written, and carries the runs it used byte for byte.
      json = out |> Path.join("candidate.json") |> File.read!() |> Jason.decode!()
      assert :ok = AshAcceptance.Candidate.verify(json)

      # The judged observation is a review item, one per locale it was asked in, for a person.
      review = AshAcceptance.Review.items(json)
      assert review != []

      assert Enum.all?(
               review,
               &(&1["criterion"] == "OFF-1/AC-3" and &1["criterion_verdict"] == "review")
             )

      for run <- json["runs"] do
        bytes = File.read!(Path.join(Certify.run_dir(out, run), "manifest.json"))
        assert AshAcceptance.Evidence.Atom.sha256(bytes) == run["manifest_sha256"]
      end

      # Every model answer was recorded before it was used.
      ledger = out |> Path.join("ledger.jsonl") |> File.read!() |> String.split("\n", trim: true)
      assert ledger != []
      assert Enum.all?(ledger, &match?({:ok, %{}}, Jason.decode(&1)))
    end

    test "a French screen that shows English is not met", %{tmp_dir: tmp} do
      runs = Path.join(tmp, "runs")
      runs!(runs, english_on_french: true)
      assert {:ok, %{candidate: candidate}} = compile(runs, Path.join(tmp, "out"))
      assert verdicts(candidate)["OFF-1/AC-3"] == "not_met"
    end
  end

  describe "a judge that is unavailable stops the compile, and nothing else is tried" do
    test "an endpoint that does not answer", %{tmp_dir: tmp} do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")

      System.put_env("AE_TEST_JUDGE_URL", "http://127.0.0.1:1/splash/v1")
      System.put_env("AE_TEST_JUDGE_MODEL", "judge")
      System.put_env("AE_TEST_JUDGE_TOKEN", "t")

      on_exit(fn ->
        Enum.each(
          ~w(AE_TEST_JUDGE_URL AE_TEST_JUDGE_MODEL AE_TEST_JUDGE_TOKEN),
          &System.delete_env/1
        )
      end)

      splash =
        {AshAcceptance.Adapters.Splash,
         base_url_env: "AE_TEST_JUDGE_URL",
         model_env: "AE_TEST_JUDGE_MODEL",
         api_key_env: "AE_TEST_JUDGE_TOKEN"}

      judge =
        StubJudge.config(pid: self())
        |> Keyword.merge(decider: splash, verdicter: splash)

      assert {:error, {:judge_unavailable, stop} = refusal} = compile(runs, out, judge: judge)
      assert Certify.describe(refusal) =~ ~r/^JUDGE_UNAVAILABLE stage=\S+ reason=\S+/
      assert %AshAcceptance.Judge.Stop{} = stop
      nothing_written!(out)
    end

    test "a wrong canary", %{tmp_dir: tmp} do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")

      assert {:error, {:judge_unavailable, stop}} =
               compile(runs, out, judge: StubJudge.config(pid: self(), wrong_canary: true))

      assert stop.stage == :canary
      nothing_written!(out)
    end

    test "a component that fails stops at its first failure; no other component answers for it",
         %{tmp_dir: tmp} do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")

      judge = StubJudge.config(pid: self(), fail: {:decide, {:unreachable, "down"}})
      assert {:error, {:judge_unavailable, _stop}} = compile(runs, out, judge: judge)
      nothing_written!(out)

      # Only the configured stub was ever called, and the verdicter never got a request.
      refute_received {:judge_called, :verdicter, :verdict}
    end

    test "a ledger that cannot write", %{tmp_dir: tmp} do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")
      File.mkdir_p!(out)
      File.chmod!(out, 0o555)
      on_exit(fn -> File.chmod(out, 0o755) end)

      assert {:error, {:judge_unavailable, stop}} = compile(runs, out)
      assert stop.stage == :ledger
      nothing_written!(out)
    end

    test "no judge configured", %{tmp_dir: tmp} do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")
      before = Application.get_env(:ash_acceptance, :judge)
      Application.delete_env(:ash_acceptance, :judge)
      on_exit(fn -> if before, do: Application.put_env(:ash_acceptance, :judge, before) end)

      assert {:error, {:judge_unavailable, stop}} =
               Certify.compile(runs,
                 commit: LeaverRuns.tree().commit,
                 tree_id: LeaverRuns.tree().id,
                 out: out
               )

      assert stop.reason == :not_configured
      nothing_written!(out)
    end

    test "the task exits 10 and says JUDGE_UNAVAILABLE", %{tmp_dir: tmp} do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      before = Application.get_env(:ash_acceptance, :judge)
      Application.put_env(:ash_acceptance, :judge, StubJudge.config(wrong_canary: true))
      on_exit(fn -> Application.put_env(:ash_acceptance, :judge, before) end)
      Mix.shell(Mix.Shell.Process)
      on_exit(fn -> Mix.shell(Mix.Shell.IO) end)

      tree = LeaverRuns.tree()

      assert catch_exit(
               Mix.Tasks.AshEnterprise.Certify.Compile.run(
                 ~w(--runs #{runs} --commit #{tree.commit} --tree #{tree.id} --out #{Path.join(tmp, "out")})
               )
             ) == {:shutdown, 10}

      assert_received {:mix_shell, :error, ["JUDGE_UNAVAILABLE stage=canary" <> _]}
    end
  end

  describe "refusals before any judge is asked" do
    test "a manifest that does not read refuses the whole compile", %{tmp_dir: tmp} do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      bad = Path.join([runs, "ci-broken", LeaverRuns.journey(), "en"])
      File.mkdir_p!(bad)
      File.write!(Path.join(bad, "manifest.json"), "{not json")

      assert {:error, message} = compile(runs, Path.join(tmp, "out"))
      assert message =~ "run manifests that do not read"
      assert message =~ "ci-broken"
      refute_received {:judge_called, _, _}
    end

    test "no runs at all", %{tmp_dir: tmp} do
      File.mkdir_p!(Path.join(tmp, "runs"))

      assert {:error, "no run manifest under " <> _} =
               compile(Path.join(tmp, "runs"), Path.join(tmp, "out"))
    end

    test "an output directory that already holds a candidate or a ledger", %{tmp_dir: tmp} do
      runs = Path.join(tmp, "runs")
      runs!(runs)

      for file <- ["candidate.json", "ledger.jsonl"] do
        out = Path.join(tmp, "used-#{file}")
        File.mkdir_p!(out)
        File.write!(Path.join(out, file), "")
        assert {:error, message} = compile(runs, out)
        assert message =~ "already holds"
      end
    end

    test "a commit or tree that is not a full SHA", %{tmp_dir: tmp} do
      runs = Path.join(tmp, "runs")
      runs!(runs)

      for {commit, tree} <- [{"abc123", LeaverRuns.tree().id}, {LeaverRuns.tree().commit, nil}] do
        assert {:error, "the commit and its tree must both be full 40-hex SHAs"} =
                 compile(runs, Path.join(tmp, "out"), commit: commit, tree_id: tree)
      end
    end
  end

  describe "on the deployment" do
    setup do
      ctx = tenant!()
      {:ok, Map.merge(ctx, %{qa1: qa!(ctx), qa2: qa!(ctx), author: qa!(ctx)})}
    end

    defp opts(ctx, who), do: [actor: Map.fetch!(ctx, who), tenant: ctx.org]

    defp ledger_rows(ctx) do
      AshEnterprise.SystemOne.list_judgments!(
        actor: ctx.admin,
        tenant: ctx.org,
        query: [filter: [family: "ash_acceptance"]]
      )
    end

    test "the candidate is kept with its runs, refused at the gate until two QA people sign, then admitted",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")

      # Offboarding's criteria only: this run records no steward journey, and the
      # host's MDM-1 criteria would otherwise hold the candidate insufficient.
      assert {:ok, _} = compile(runs, out, specs: [AshEnterprise.Acceptance.Offboarding])

      assert {:ok, candidate} = Certify.ingest(out, tenant: ctx.org, author_id: ctx.author.id)
      commit = LeaverRuns.tree().commit

      # Before signing, the gate refuses the tree.
      assert %{"passed" => false} = Quality.release_gate!(commit, opts(ctx, :admin))

      review = items(candidate)
      assert review != []

      for item <- review do
        assert {:ok, _} =
                 item
                 |> Ash.Changeset.for_update(
                   :admit,
                   %{reason: "read the screen"},
                   opts(ctx, :qa1)
                 )
                 |> Ash.update()
      end

      assert {:ok, _} = Quality.sign_certification(candidate.id, opts(ctx, :qa1))
      assert %{"passed" => false} = Quality.release_gate!(commit, opts(ctx, :admin))
      assert {:ok, _} = Quality.sign_certification(candidate.id, opts(ctx, :qa2))

      assert %{"passed" => true} = Quality.release_gate!(commit, opts(ctx, :admin))
      assert reload(candidate)
    end

    test "ingesting the same output again keeps the same runs; another manifest under a kept key is refused",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      run_id = runs!(runs)
      out = Path.join(tmp, "out")
      assert {:ok, _} = compile(runs, out)
      assert {:ok, _} = Certify.ingest(out, tenant: ctx.org, author_id: ctx.author.id)

      # Its runs are found kept under the same bytes; the candidate itself is kept once.
      assert {:error, again} = Certify.ingest(out, tenant: ctx.org, author_id: ctx.author.id)
      assert again =~ "digest"
      refute again =~ "another manifest"

      # The same run key, recorded again with other bytes, compiled into another candidate.
      runs2 = Path.join(tmp, "runs2")
      LeaverRuns.write!(runs2, "en", run_id: run_id, english_on_french: false, retries: 0)
      LeaverRuns.write!(runs2, "fr", run_id: run_id, english_on_french: true)
      out2 = Path.join(tmp, "out2")
      assert {:ok, _} = compile(runs2, out2)

      assert {:error, message} = Certify.ingest(out2, tenant: ctx.org, author_id: ctx.author.id)
      assert message =~ "already kept with another manifest"
    end

    test "compiled on the deployment, every decision and verdict is a row of the tenant's judgment ledger",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      run_id = runs!(runs)
      out = Path.join(tmp, "out")

      assert {:ok, %{candidate: candidate}} = compile(runs, out, tenant: ctx.org)
      assert verdicts(candidate)["OFF-1/AC-3"] == "review"
      assert candidate.versions["judge"]["ledger"] == "AshJudgments.Acceptance.Ledger"
      refute File.exists?(Path.join(out, "ledger.jsonl"))

      # Read back through Ash, as the tenant's administrator, in the tenant.
      rows = ledger_rows(ctx)

      assert rows |> Enum.map(& &1.answer_kind) |> Enum.uniq() |> Enum.sort() == [
               :choice,
               :evidence
             ]

      assert Enum.all?(rows, &(&1.organization_id == ctx.org))
      assert Enum.all?(rows, &(&1.family == "ash_acceptance"))
      assert Enum.all?(rows, &String.starts_with?(&1.question_id, "ash_acceptance:OFF-1/AC-"))
      assert Enum.all?(rows, &(&1.run_id == run_id))

      # The same compile with the file ledger records exactly as many entries.
      file_out = Path.join(tmp, "file-out")
      assert {:ok, _} = compile(runs, file_out)

      assert file_out
             |> Path.join("ledger.jsonl")
             |> File.read!()
             |> String.split("\n", trim: true)
             |> length() ==
               length(rows)

      verdict = Enum.find(rows, &(&1.answer_kind == :evidence))
      assert verdict.question_id =~ "ash_acceptance:OFF-1/AC-3#"
      assert verdict.value == "supports"
      assert verdict.state_ref["band"] == "review"
      assert verdict.state_ref["tree"]["commit"] == LeaverRuns.tree().commit

      # Another tenant's administrator reads none of them.
      assert ledger_rows(tenant!()) == []
    end

    defp ingest(out, ctx), do: Certify.ingest(out, tenant: ctx.org, author_id: ctx.author.id)

    defp lines(out),
      do:
        out
        |> Path.join("ledger.jsonl")
        |> File.read!()
        |> String.split("\n", trim: true)
        |> Enum.map(&Jason.decode!/1)

    defp write_lines!(out, entries),
      do:
        File.write!(
          Path.join(out, "ledger.jsonl"),
          Enum.map_join(entries, "", &(Jason.encode!(&1) <> "\n"))
        )

    # Changes the first line `pick` selects with `fun`.
    defp tamper!(out, pick, fun) do
      entries = lines(out)
      i = Enum.find_index(entries, pick)
      write_lines!(out, List.update_at(entries, i, fun))
    end

    defp verdict?(entry), do: entry["answer_kind"] == "verdict"

    defp candidates(ctx),
      do: Quality.list_certification_candidates!(actor: SystemActor.oban(), tenant: ctx.org)

    defp nothing_ingested!(ctx) do
      assert ledger_rows(ctx) == []
      assert candidates(ctx) == []
    end

    test "the ingest records every line of the file ledger in the tenant's judgment ledger, once",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      run_id = runs!(runs)
      out = Path.join(tmp, "out")
      assert {:ok, _} = compile(runs, out)
      entries = lines(out)

      assert {:ok, candidate} = ingest(out, ctx)
      assert candidate.__metadata__.ledger == %{imported: length(entries), held: 0}

      rows = ledger_rows(ctx)
      assert length(rows) == length(entries)
      assert Enum.all?(rows, &(&1.organization_id == ctx.org and &1.run_id == run_id))

      assert rows |> Enum.map(& &1.answer_kind) |> Enum.frequencies() ==
               entries
               |> Enum.map(&if(verdict?(&1), do: :evidence, else: :choice))
               |> Enum.frequencies()

      verdict = Enum.find(rows, &(&1.answer_kind == :evidence))
      line = Enum.find(entries, &(verdict?(&1) and &1["question_id"] == verdict.question_id))
      assert verdict.state_digest == line["state_digest"]
      assert verdict.question_hash == line["question_hash"]
      assert verdict.state_ref["tree"] == candidate_tree()

      # Ingested again: the candidate is refused as kept, and the ledger gains nothing.
      assert {:error, _} = ingest(out, ctx)
      assert length(ledger_rows(ctx)) == length(entries)
    end

    test "entries the tenant's ledger already holds are not recorded again",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      runs!(runs)

      # The same runs, compiled into the tenant's ledger and into a file.
      assert {:ok, _} = compile(runs, Path.join(tmp, "held"), tenant: ctx.org)
      held = length(ledger_rows(ctx))
      out = Path.join(tmp, "out")
      assert {:ok, _} = compile(runs, out)

      assert {:ok, candidate} = ingest(out, ctx)
      assert candidate.__metadata__.ledger == %{imported: 0, held: held}
      assert length(ledger_rows(ctx)) == held
    end

    test "a candidate compiled into the tenant's judgment ledger is ingested there, and only there",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")
      assert {:ok, _} = compile(runs, out, tenant: ctx.org)
      rows = length(ledger_rows(ctx))

      other = Map.merge(tenant!(), %{author: ctx.author})
      assert {:error, message} = ingest(out, other)
      assert message =~ "another tenant's judgment ledger"
      nothing_ingested!(other)

      assert {:ok, candidate} = ingest(out, ctx)
      assert candidate.__metadata__.ledger == %{imported: 0, held: 0}
      assert length(ledger_rows(ctx)) == rows

      # A ledger file put beside it is not its ledger.
      write_lines!(out, [%{"question_id" => "x"}])
      assert {:error, message} = ingest(out, ctx)
      assert message =~ "not its"
    end

    test "a ledger line changed after it was recorded refuses the ingest, and nothing is written",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")
      assert {:ok, _} = compile(runs, out)
      original = lines(out)

      for {pick, field, value} <- [
            {&verdict?/1, "value", "contradicts"},
            {&verdict?/1, "state_digest", String.duplicate("0", 64)},
            {&verdict?/1, "question_hash", String.duplicate("1", 64)},
            {&verdict?/1, "band", "admitted"},
            {&(not verdict?(&1)), "probabilities", %{"supports" => 1.0}},
            {&(not verdict?(&1)), "model_digest", "sha256:another"},
            {&(not verdict?(&1)), "run_ids", ["another-run"]}
          ] do
        write_lines!(out, original)
        tamper!(out, pick, &Map.put(&1, field, value))

        assert {:error, message} = ingest(out, ctx)
        assert message =~ "differs from the candidate in #{field}"
        nothing_ingested!(ctx)
      end

      write_lines!(out, original)
      assert {:ok, _} = ingest(out, ctx)
    end

    test "a decision on an atom no criterion cited is checked against the candidate, not for shape",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")
      assert {:ok, _} = compile(runs, out)
      json = out |> Path.join("candidate.json") |> File.read!() |> Jason.decode!()
      entries = lines(out)

      cited =
        json["criteria"]
        |> Enum.flat_map(&Map.keys(&1["evidence"] || %{}))
        |> MapSet.new()

      # The judged observation decides up to 20 atoms and shortlists 6: the ledger
      # holds a decision on an atom no criterion cites.
      decision =
        Enum.find(entries, fn entry ->
          entry["answer_kind"] == "decision" and
            Enum.all?(entry["atom_ids"], &(not MapSet.member?(cited, &1)))
        end)

      assert decision

      # Changed after the compile: refused. A shape-only check would accept any
      # 64-hex digest here, and the tenant ledger would record a digest that matches
      # no judged state.
      tampered = String.duplicate("0", 64)
      refute tampered == decision["state_digest"]

      write_lines!(
        out,
        Enum.map(entries, fn entry ->
          if entry == decision, do: Map.put(entry, "state_digest", tampered), else: entry
        end)
      )

      assert {:error, message} = ingest(out, ctx)
      assert message =~ "differs from the candidate in state_digest"
      nothing_ingested!(ctx)

      # The same line unchanged ingests; ingesting again adds nothing.
      write_lines!(out, entries)
      assert {:ok, _} = ingest(out, ctx)
      assert length(ledger_rows(ctx)) == length(entries)
      assert {:error, _} = ingest(out, ctx)
      assert length(ledger_rows(ctx)) == length(entries)
    end

    test "a ledger that is not the candidate's refuses the ingest, and nothing is written",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")
      assert {:ok, _} = compile(runs, out)
      original = lines(out)

      # Another candidate's line: the same criteria over another run.
      other_runs = Path.join(tmp, "other-runs")
      runs!(other_runs)
      other_out = Path.join(tmp, "other-out")
      assert {:ok, _} = compile(other_runs, other_out)
      foreign = other_out |> lines() |> Enum.find(&verdict?/1)

      cases = [
        {original ++ [foreign], "is not one of this candidate's judge entries"},
        {tl(original), "lacks 1 judge entries"},
        {original ++ [List.last(original)], "is not one of this candidate's judge entries"},
        {List.update_at(original, 0, &Map.put(&1, "organization_id", tenant!().org)),
         "names a tenant"},
        {List.update_at(original, 0, &Map.put(&1, "extra", true)), "unknown fields"},
        {List.update_at(original, 0, &Map.put(&1, "tree", %{"commit" => "c", "id" => "d"})),
         "is not one of this candidate's judge entries"}
      ]

      for {entries, expected} <- cases do
        write_lines!(out, entries)
        assert {:error, message} = ingest(out, ctx)
        assert message =~ expected
        nothing_ingested!(ctx)
      end

      File.write!(Path.join(out, "ledger.jsonl"), "{not json\n")
      assert {:error, "ledger line 1 is not a JSON object"} = ingest(out, ctx)

      # A file cut short in its last line: the cut line is not an entry.
      whole = Enum.map_join(original, "", &(Jason.encode!(&1) <> "\n"))
      File.write!(Path.join(out, "ledger.jsonl"), binary_part(whole, 0, byte_size(whole) - 40))
      assert {:error, message} = ingest(out, ctx)
      assert message =~ "is not a JSON object"
      nothing_ingested!(ctx)

      File.write!(Path.join(out, "ledger.jsonl"), "")
      assert {:error, message} = ingest(out, ctx)
      assert message =~ "lacks"
      nothing_ingested!(ctx)

      File.rm!(Path.join(out, "ledger.jsonl"))
      assert {:error, message} = ingest(out, ctx)
      assert message =~ "the ledger file is missing"
      nothing_ingested!(ctx)

      write_lines!(out, original)
      assert {:ok, _} = ingest(out, ctx)
      assert length(ledger_rows(ctx)) == length(original)
    end

    test "a write that fails leaves no entry imported, and the ingest does not report success",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")
      assert {:ok, _} = compile(runs, out)
      entries = lines(out)
      json = out |> Path.join("candidate.json") |> File.read!() |> Jason.decode!()

      # The candidate is already kept in the tenant, so the ingest fails after the ledger
      # entries were recorded: the whole ingest is undone.
      assert {:ok, _} =
               Quality.ingest_certification_candidate(json, ctx.author.id, %{},
                 actor: SystemActor.oban(),
                 tenant: ctx.org
               )

      assert ledger_rows(ctx) == []
      assert {:error, message} = ingest(out, ctx)
      assert is_binary(message)
      assert ledger_rows(ctx) == []

      # An entry the ledger refuses, after valid ones were recorded in the same transaction.
      assert {:ok, {:import, planned}} = LedgerImport.plan(out, json, ctx.org)
      bad = Map.put(List.last(entries), "answer_kind", "not-a-kind")

      assert {:error, _} =
               AshEnterprise.Repo.transaction(fn ->
                 case LedgerImport.record({:import, planned ++ [{0, bad}]}, ctx.org) do
                   {:ok, _} -> :recorded
                   {:error, message} -> AshEnterprise.Repo.rollback(message)
                 end
               end)

      assert ledger_rows(ctx) == []
    end

    test "a tenant that is not an active organization is refused before anything is written",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")
      assert {:ok, _} = compile(runs, out)
      flush_judge_calls()

      deactivated = tenant!()

      deactivated.org
      |> organization!()
      |> Ash.update!(%{}, action: :deactivate, authorize?: false)

      archived = tenant!()
      archived.org |> organization!() |> Ash.destroy!(authorize?: false)

      for {tenant, refusal} <- [
            {Ecto.UUID.generate(), "no organization"},
            {"not-an-organization", "no organization"},
            {deactivated.org, "is inactive"},
            {archived.org, "no organization"}
          ] do
        compiled = Path.join(tmp, "out-#{System.unique_integer([:positive])}")
        assert {:error, message} = compile(runs, compiled, tenant: tenant)
        assert message =~ refusal
        refute File.exists?(compiled)
        refute_received {:judge_called, _, _}

        assert {:error, message} = Certify.ingest(out, tenant: tenant, author_id: ctx.author.id)
        assert message =~ refusal
      end

      for tenant <- [deactivated.org, archived.org] do
        assert AshEnterprise.SystemOne.list_judgments!(authorize?: false, tenant: tenant) == []
      end

      # The task says so and exits 1.
      Mix.shell(Mix.Shell.Process)
      on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
      tree = LeaverRuns.tree()
      task_out = Path.join(tmp, "task-out")

      assert catch_exit(
               Mix.Tasks.AshEnterprise.Certify.Compile.run(
                 ~w(--runs #{runs} --commit #{tree.commit} --tree #{tree.id} --out #{task_out} --tenant #{Ecto.UUID.generate()})
               )
             ) == {:shutdown, 1}

      assert_received {:mix_shell, :error, ["CERTIFY_COMPILE_REFUSED no organization" <> _]}
      refute File.exists?(task_out)
    end

    test "a candidate that does not verify is refused, and nothing is kept",
         %{tmp_dir: tmp} = ctx do
      runs = Path.join(tmp, "runs")
      runs!(runs)
      out = Path.join(tmp, "out")
      assert {:ok, _} = compile(runs, out)
      path = Path.join(out, "candidate.json")
      json = path |> File.read!() |> Jason.decode!()
      File.write!(path, Jason.encode!(Map.put(json, "tree", %{"commit" => "x", "id" => "y"})))

      assert {:error, "the candidate does not verify" <> _} =
               Certify.ingest(out, tenant: ctx.org, author_id: ctx.author.id)
    end
  end
end

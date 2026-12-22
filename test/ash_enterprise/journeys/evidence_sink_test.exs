defmodule AshEnterprise.Journeys.EvidenceSinkTest do
  @moduledoc """
  A journey run as compliance evidence (`AshEnterprise.Journeys.EvidenceSink`).

  The runs are the offboarding journey's approved CI run (`priv/journeys/en/`) and runs
  derived from it: the same manifest failed at a step, retried, errored, of an older
  declaration, from another browser build, or operated. Everything a run is refused for
  writes nothing at all: no artifact and no finding.

  Not async: tests set the deployment class and commit, which the sink reads from config.
  """

  use AshEnterprise.DataCase, async: false

  alias AshBrowserTests.Journeys.Candidates
  alias AshCompliance.Domain
  alias AshEnterprise.Compliance.FreshnessSweepWorker
  alias AshEnterprise.Journeys.{EvidenceSink, Offboarding}
  alias AshJourneys.{Info, Ir, Manifest, Run}

  @id "revoke_a_leavers_access"
  @producer "journey:revoke_a_leavers_access"
  @now ~U[2026-11-27 12:00:00.000000Z]

  setup do
    {:ok, approved} =
      Manifest.read(
        Path.join(Application.app_dir(:ash_enterprise), "priv/journeys/en/#{@id}/manifest.json")
      )

    for key <- [:deployment_class, :deployment_commit] do
      previous = Application.get_env(:ash_enterprise, key)
      on_exit(fn -> restore_env(key, previous) end)
    end

    %{
      org: Ash.UUID.generate(),
      ir: Ir.build(Info.journey!(Offboarding, :revoke_a_leavers_access)),
      approved: approved
    }
  end

  defp record(manifest, ctx), do: record(manifest, ctx, @now)

  defp record(manifest, ctx, now),
    do:
      EvidenceSink.record(
        manifest,
        ctx.ir,
        [organization_id: ctx.org, now: now] ++ proof(manifest)
      )

  # What the deployment an operated run ran against proves of a pass
  # (`AshEnterprise.Journeys.OperatedRun`): the step that acts, by its own correlation id.
  defp proof(%Manifest{environment: :operated, status: :passed} = manifest),
    do: [
      proof:
        for(%{name: "deactivate"} = step <- manifest.steps, do: {step.name, step.correlation_id})
    ]

  defp proof(_manifest), do: []

  defp artifacts(org, control),
    do: Domain.evidence_for_control!(org, control, authorize?: false)

  defp journey_findings(org) do
    org
    |> Domain.findings_for_organization!(authorize?: false)
    |> Enum.filter(&(&1.subject_type == EvidenceSink.subject_type()))
  end

  defp nothing_written!(org) do
    assert artifacts(org, "CC6.2") == []
    assert artifacts(org, "CC6.3") == []
    assert journey_findings(org) == []
  end

  # The approved run, failed at `deactivate`: the step that acts on the leaver's row.
  defp failed(manifest) do
    steps =
      Enum.map(manifest.steps, fn
        %{name: "deactivate"} = step ->
          %{step | status: :failed, figures: [], error: "the leaver's row still shows Active"}

        %{name: "their_next_action_signs_them_out"} = step ->
          %{step | status: :skipped, figures: [], cursor: nil, span_ids: [], correlation_id: nil}

        step ->
          step
      end)

    %{manifest | status: :failed, steps: steps}
  end

  # The run as its deployment finishes it: its own run id, no figures, no cursor
  # windows and no captured evidence (snapshots come only from a seeded world), dated
  # by the deployment's clock.
  defp operated(manifest) do
    %{
      manifest
      | environment: :operated,
        run_id: "operated-#{System.unique_integer([:positive])}",
        capture: nil,
        tree: nil,
        stack: nil,
        started_at: DateTime.add(@now, -300),
        finished_at: @now,
        steps: Enum.map(manifest.steps, &%{uncaptured(&1) | figures: [], cursor: nil})
    }
  end

  # A step as an operated run records it: no snapshot, interactions, expectations or audit.
  defp uncaptured(step),
    do: %{step | snapshot: nil, interactions: nil, expectations: nil, audit: nil}

  # An audited deployment that runs the commit the approved run was made at.
  defp audited!(ctx) do
    Application.put_env(:ash_enterprise, :deployment_class, :audited)
    Application.put_env(:ash_enterprise, :deployment_commit, ctx.approved.commit)
  end

  describe "exit: what a run files" do
    test "a failing offboarding run files a :noncompliant finding for CC6.2 (and CC6.3)", ctx do
      assert :ok = record(failed(ctx.approved), ctx)

      for control <- ["CC6.2", "CC6.3"] do
        assert [finding] = Enum.filter(journey_findings(ctx.org), &(&1.control_id == control))

        assert %{
                 status: :noncompliant,
                 severity: :high,
                 gap: "journey_failed",
                 subject_id: "revoke_a_leavers_access/en/non_production",
                 resolved_at: nil
               } = finding

        assert finding.explanation =~ "failed at step deactivate"
        assert finding.explanation =~ ctx.approved.run_id
      end

      # A failure is not evidence.
      assert artifacts(ctx.org, "CC6.2") == []
    end

    test "a passing CC6.2 run recorded as :test exists and is not counted toward freshness",
         ctx do
      assert ctx.approved.environment == :test
      assert :ok = record(ctx.approved, ctx)

      assert [artifact] = artifacts(ctx.org, "CC6.2")

      assert %{
               collector: @producer,
               method: :test,
               media_type: "application/json",
               environment_class: :non_production,
               subject_type: "journey",
               subject_id: "revoke_a_leavers_access/en"
             } = artifact

      # The artifact is the manifest, byte for byte, and no figure.
      assert artifact.content == Manifest.encode(ctx.approved)
      assert {:ok, _manifest} = Manifest.decode(artifact.content)

      assert {:ok, results} =
               FreshnessSweepWorker.sweep(ctx.org, now: @now)

      assert %{state: :unknown, reason: :non_production} =
               Enum.find(results, &(&1.criterion == "CC6.2"))
    end

    test "only an :operated run in an audited deployment counts, and it records no figures",
         ctx do
      # Operated, but not in an audited deployment: recorded, not counted.
      assert :ok = record(operated(ctx.approved), ctx)
      assert [%{environment_class: :non_production}] = artifacts(ctx.org, "CC6.2")
      assert {:ok, results} = sweep(ctx.org)
      assert %{state: :unknown, reason: :non_production} = cc62(results)

      audited!(ctx)

      # A test run in an audited deployment is still not production.
      other = Ash.UUID.generate()
      assert :ok = EvidenceSink.record(ctx.approved, ctx.ir, organization_id: other, now: @now)
      assert [%{environment_class: :non_production}] = artifacts(other, "CC6.2")

      assert :ok = record(operated(ctx.approved), ctx)

      production =
        Enum.filter(artifacts(ctx.org, "CC6.2"), &(&1.environment_class == :production))

      assert [artifact] = production

      assert {:ok, %Manifest{environment: :operated, steps: steps}} =
               Manifest.decode(artifact.content)

      assert Enum.all?(steps, &(&1.figures == []))

      assert {:ok, results} = sweep(ctx.org)
      assert %{state: :evidenced, sources: [@producer]} = cc62(results)
    end

    test "a pass closes the failure of its own class of environment, never another's", ctx do
      audited!(ctx)

      assert :ok = record(operated(failed(ctx.approved)), ctx)
      assert :ok = record(ctx.approved, ctx)

      assert [%{subject_id: "revoke_a_leavers_access/en/production", resolved_at: nil}] =
               Enum.filter(journey_findings(ctx.org), &(&1.control_id == "CC6.2"))

      assert :ok = record(operated(ctx.approved), ctx)

      assert [%{status: :noncompliant, resolved_at: %DateTime{}}] =
               Enum.filter(journey_findings(ctx.org), &(&1.control_id == "CC6.2"))
    end
  end

  describe "a run that is not evidence writes nothing" do
    test "a retried run, passed or failed", ctx do
      for manifest <- [%{ctx.approved | retries: 1}, %{failed(ctx.approved) | retries: 2}] do
        assert {:error, {:not_evidence, [reason]}} = record(manifest, ctx)
        assert reason =~ "only a first attempt is evidence"
      end

      nothing_written!(ctx.org)
    end

    test "a run whose step took a second attempt (flaky)", ctx do
      steps =
        Enum.map(
          ctx.approved.steps,
          &if(&1.name == "deactivate", do: %{&1 | attempts: 2}, else: &1)
        )

      assert {:error, {:not_evidence, [reason]}} = record(%{ctx.approved | steps: steps}, ctx)
      assert reason =~ "deactivate took more than one attempt (flaky)"
      nothing_written!(ctx.org)
    end

    test "an errored run, and one that says passed over a step that did not", ctx do
      errored = %{failed(ctx.approved) | status: :errored}
      assert {:error, {:not_evidence, ["the run errored" <> _]}} = record(errored, ctx)

      lying = %{failed(ctx.approved) | status: :passed}
      assert {:error, {:not_evidence, [reason]}} = record(lying, ctx)
      assert reason =~ "did not pass"

      nothing_written!(ctx.org)
    end

    test "a stale run: of an older declaration, or of a declaration newer than its approval",
         ctx do
      older = %{ctx.approved | declaration_hash: String.duplicate("0", 64)}
      assert {:error, {:not_evidence, [reason]}} = record(older, ctx)
      assert reason =~ "the run is stale"

      # The journey changed since its run was approved: `Lock.verify/6` refuses it.
      changed = Map.put(ctx.ir, "title", "Revoke someone's access")

      assert {:error, {:not_evidence, ["the approved run: stale" <> _]}} =
               EvidenceSink.record(ctx.approved, changed, organization_id: ctx.org, now: @now)

      newer = ctx.approved.version + 1
      newer_version = %{ctx.approved | version: newer}
      assert {:error, {:not_evidence, [reason]}} = record(newer_version, ctx)
      assert reason =~ "version #{newer}"

      nothing_written!(ctx.org)
    end

    test "a run from another browser build than the lock pins", ctx do
      other = %{ctx.approved | browser: %{ctx.approved.browser | version: "151.0.0.0"}}

      assert {:error, {:not_evidence, [reason]}} = record(other, ctx)
      assert reason =~ "chromium 151.0.0.0, but the lock pins chromium"
      assert {:error, {:not_evidence, _}} = record(failed(other), ctx)
      nothing_written!(ctx.org)
    end

    test "an :operated run that recorded figures", ctx do
      # Dated by its deployment, so its figures are the one reason it is refused.
      with_figures = %{
        ctx.approved
        | environment: :operated,
          capture: nil,
          started_at: DateTime.add(@now, -300),
          finished_at: @now,
          steps: Enum.map(ctx.approved.steps, &uncaptured/1)
      }

      assert {:error, {:not_evidence, [reason]}} = record(with_figures, ctx)
      assert reason =~ "an :operated run records no figures"
      nothing_written!(ctx.org)
    end

    test "an :operated run its deployment did not date", ctx do
      undated = %{operated(ctx.approved) | started_at: nil, finished_at: nil}

      assert {:error, {:not_evidence, [reason]}} = record(undated, ctx)
      assert reason =~ "an :operated run records started_at and finished_at"
      nothing_written!(ctx.org)
    end

    test "a run of another journey or locale, and a journey that names no controls", ctx do
      assert {:error, {:not_evidence, _}} =
               record(%{ctx.approved | journey: "something_else"}, ctx)

      assert {:error, {:not_evidence, _}} = record(%{ctx.approved | locale: "de"}, ctx)

      bare = Map.put(ctx.ir, "metadata", %{})

      assert {:error, {:not_evidence, ["the journey names no controls in its metadata"]}} =
               EvidenceSink.record(ctx.approved, bare, organization_id: ctx.org, now: @now)

      nothing_written!(ctx.org)
    end
  end

  describe "a passed run that did not measure the journey writes nothing" do
    test "no steps recorded, or a declared step missing", ctx do
      assert {:error, {:not_evidence, [reason]}} = record(%{ctx.approved | steps: []}, ctx)
      assert reason =~ "did not measure the journey as declared"
      assert reason =~ "step deactivate was not recorded"

      missing = %{
        ctx.approved
        | steps: Enum.reject(ctx.approved.steps, &(&1.name == "deactivate"))
      }

      assert {:error, {:not_evidence, [reason]}} = record(missing, ctx)
      assert reason =~ "step deactivate was not recorded"

      nothing_written!(ctx.org)
    end

    test "a step with no cursor window, no trace, or run as another persona", ctx do
      for {edit, expected} <- [
            {&%{&1 | cursor: nil}, "recorded no cursor window"},
            {&%{&1 | correlation_id: nil}, "expects a trace but recorded no correlation id"},
            {&%{&1 | span_ids: []}, "expects a trace but recorded no correlation id"},
            {&%{&1 | actor: "leaver"}, "ran as leaver"}
          ] do
        steps =
          Enum.map(ctx.approved.steps, &if(&1.name == "deactivate", do: edit.(&1), else: &1))

        assert {:error, {:not_evidence, [reason]}} = record(%{ctx.approved | steps: steps}, ctx)
        assert reason =~ "step deactivate " <> expected
      end

      nothing_written!(ctx.org)
    end

    test "every step unmeasured: no cursor, no trace, no figures", ctx do
      unmeasured =
        Enum.map(
          ctx.approved.steps,
          &%{&1 | cursor: nil, correlation_id: nil, span_ids: [], figures: []}
        )

      assert {:error, {:not_evidence, [reason]}} =
               record(%{ctx.approved | steps: unmeasured}, ctx)

      assert reason =~ "did not capture figure"

      # Operated, it records no figures and no cursor windows, but the step that acts
      # must still be proven by its deployment.
      audited!(ctx)
      operated = %{operated(ctx.approved) | steps: Enum.map(unmeasured, &uncaptured/1)}

      assert {:error, {:not_evidence, [reason]}} =
               EvidenceSink.record(operated, ctx.ir, organization_id: ctx.org, now: @now)

      assert reason =~ "carries no proof"
      refute reason =~ "figure"

      assert {:error, {:not_evidence, [reason]}} =
               EvidenceSink.record(operated, ctx.ir,
                 organization_id: ctx.org,
                 now: @now,
                 proof: []
               )

      assert reason =~ "step deactivate expects a trace"
      refute reason =~ "cursor"

      nothing_written!(ctx.org)
    end

    test "a proof is taken only for an operated run", ctx do
      assert {:error, {:not_evidence, [reason]}} =
               EvidenceSink.record(ctx.approved, ctx.ir,
                 organization_id: ctx.org,
                 now: @now,
                 proof: [{"deactivate", Ash.UUID.generate()}]
               )

      assert reason =~ "a proof is taken only for an operated run"
      nothing_written!(ctx.org)
    end

    test "a figure the run declares but did not capture, or captured unsettled", ctx do
      no_figures = Enum.map(ctx.approved.steps, &%{&1 | figures: []})

      assert {:error, {:not_evidence, [reason]}} =
               record(%{ctx.approved | steps: no_figures}, ctx)

      assert reason =~ "did not capture figure"

      unsettled =
        Enum.map(ctx.approved.steps, fn step ->
          %{step | figures: Enum.map(step.figures, &%{&1 | settled: false})}
        end)

      assert {:error, {:not_evidence, [reason]}} = record(%{ctx.approved | steps: unsettled}, ctx)
      assert reason =~ "captured before the page settled"
      nothing_written!(ctx.org)
    end
  end

  describe "a run counts once" do
    test "recording a pass again, later, writes nothing and freshens nothing",
         ctx do
      audited!(ctx)
      run = operated(ctx.approved)
      long_ago = DateTime.add(@now, -200 * 86_400)

      assert :ok = record(run, ctx, long_ago)
      assert {:ok, results} = sweep(ctx.org)
      assert %{state: :unknown, reason: :stale} = cc62(results)

      assert {:error, {:not_evidence, reasons}} = record(run, ctx)
      assert "run #{run.run_id} is already recorded for CC6.2; a run counts once" in reasons
      assert "run #{run.run_id} is already recorded for CC6.3; a run counts once" in reasons

      assert [_once] = artifacts(ctx.org, "CC6.2")
      assert [_once] = artifacts(ctx.org, "CC6.3")
      assert {:ok, results} = sweep(ctx.org)
      assert %{state: :unknown, reason: :stale} = cc62(results)
    end

    test "the same run id in another locale or of another organization is another run", ctx do
      assert :ok = record(ctx.approved, ctx)
      assert {:error, {:not_evidence, _}} = record(ctx.approved, ctx)

      other = Ash.UUID.generate()
      assert :ok = EvidenceSink.record(ctx.approved, ctx.ir, organization_id: other, now: @now)
      assert [_one] = artifacts(other, "CC6.2")
    end

    test "a failure of an already recorded run still files its finding", ctx do
      assert :ok = record(ctx.approved, ctx)
      assert :ok = record(failed(ctx.approved), ctx)
      assert [_, _] = journey_findings(ctx.org)
    end
  end

  describe "an operated run is production evidence only when tied to this deployment" do
    test "the approved sandbox run relabelled :operated is refused", ctx do
      audited!(ctx)
      relabelled = %{operated(ctx.approved) | run_id: ctx.approved.run_id}

      assert {:error, {:not_evidence, [reason]}} = record(relabelled, ctx)
      assert reason =~ "is a run the lock approved, in the seeded world"
      nothing_written!(ctx.org)
    end

    test "a run at another commit, or in a deployment that names no commit", ctx do
      audited!(ctx)
      other = %{operated(ctx.approved) | commit: String.duplicate("a", 40)}
      assert {:error, {:not_evidence, [reason]}} = record(other, ctx)
      assert reason =~ "but this deployment runs"

      for unnamed <- [nil, ""] do
        Application.put_env(:ash_enterprise, :deployment_commit, unnamed)
        assert {:error, {:not_evidence, [reason]}} = record(operated(ctx.approved), ctx)
        assert reason =~ "this deployment names no commit"
      end

      nothing_written!(ctx.org)
    end

    test "outside an audited deployment the commit is not asked for: never production", ctx do
      Application.delete_env(:ash_enterprise, :deployment_commit)
      assert :ok = record(operated(ctx.approved), ctx)
      assert [%{environment_class: :non_production}] = artifacts(ctx.org, "CC6.2")
    end
  end

  describe "an open failure stops freshness" do
    test "a newer operated failure stops an earlier pass counting, until a pass resolves it",
         ctx do
      audited!(ctx)
      yesterday = DateTime.add(@now, -86_400)

      assert :ok = record(operated(ctx.approved), ctx, yesterday)

      assert {:ok, results} = sweep(ctx.org)
      assert %{state: :evidenced} = cc62(results)

      assert :ok = record(operated(failed(ctx.approved)), ctx)

      assert [%{producer: @producer, resolved_at: nil}] =
               Enum.filter(journey_findings(ctx.org), &(&1.control_id == "CC6.2"))

      assert {:ok, results} = sweep(ctx.org)
      assert %{state: :unknown, reason: :open_failure} = cc62(results)

      later = DateTime.add(@now, 60)

      assert :ok = record(operated(ctx.approved), ctx, later)

      assert {:ok, results} = FreshnessSweepWorker.sweep(ctx.org, now: later)
      assert %{state: :evidenced} = cc62(results)
    end

    test "a test-run failure names the producer too, and stops freshness while open", ctx do
      audited!(ctx)
      assert :ok = record(operated(ctx.approved), ctx)
      assert :ok = record(%{failed(ctx.approved) | run_id: "test-run-failed"}, ctx)

      assert [%{producer: @producer, subject_id: "revoke_a_leavers_access/en/non_production"}] =
               Enum.filter(journey_findings(ctx.org), &(&1.control_id == "CC6.2"))

      assert {:ok, results} = sweep(ctx.org)
      assert %{state: :unknown, reason: :open_failure} = cc62(results)
    end
  end

  describe "the findings are those the sink wrote before it used AshCompliance.Evidence.Failure" do
    # The sink's own open-and-resolve, as it was before `Failure.open/2` and `resolve/2`
    # replaced it, kept here as the reference the findings are compared with.
    defp reference_fail(org, control, subject_id, explanation, now) do
      grain = %{
        organization_id: org,
        control_id: control,
        subject_type: "journey",
        subject_id: subject_id
      }

      row = Domain.upsert_finding_grain!(grain, authorize?: false)
      first_seen = if row.first_seen_at, do: [], else: [{:set, :first_seen_at, now}]

      Domain.apply_finding_ops!(
        row,
        first_seen ++
          [
            {:set, :status, :noncompliant},
            {:set, :severity, :high},
            {:set, :gap, "journey_failed"},
            {:set, :producer, @producer},
            {:set, :last_seen_at, now},
            {:set, :resolved_at, nil},
            {:set, :explanation, String.slice(explanation, 0, 1_000)}
          ],
        authorize?: false
      )
    end

    defp reference_resolve(org, control, subject_id, run_id, now) do
      org
      |> Domain.findings_for_organization!(authorize?: false)
      |> Enum.filter(
        &(&1.control_id == control and &1.subject_type == "journey" and
            &1.subject_id == subject_id and is_nil(&1.resolved_at))
      )
      |> Enum.each(
        &Domain.apply_finding_ops!(
          &1,
          [
            {:set, :resolved_at, now},
            {:set, :last_seen_at, now},
            {:set, :explanation, "The journey passed again (run #{run_id})."}
          ],
          authorize?: false
        )
      )
    end

    defp reference_explanation(manifest) do
      step = Enum.find(manifest.steps, &(&1.status == :failed))

      "Journey #{manifest.journey} (#{manifest.locale}) failed at step #{step.name}: " <>
        "#{step.error} (run #{manifest.run_id}, commit #{manifest.commit}, " <>
        "#{manifest.environment} environment, production)."
    end

    @compared [
      :control_id,
      :subject_type,
      :subject_id,
      :status,
      :severity,
      :gap,
      :producer,
      :first_seen_at,
      :last_seen_at,
      :resolved_at,
      :explanation
    ]

    defp snapshot(org) do
      org
      |> journey_findings()
      |> Enum.map(&Map.take(&1, @compared))
      |> Enum.sort_by(& &1.control_id)
    end

    test "a failing run, failing again, then recovering", ctx do
      audited!(ctx)
      reference = Ash.UUID.generate()
      subject_id = "revoke_a_leavers_access/en/production"
      first = DateTime.add(@now, -3_600)
      second = DateTime.add(@now, -60)

      runs = [
        {first, operated(failed(ctx.approved))},
        {second, operated(failed(ctx.approved))},
        {@now, operated(ctx.approved)}
      ]

      for {at, manifest} <- runs do
        assert :ok = record(manifest, ctx, at)

        for control <- ["CC6.2", "CC6.3"] do
          if manifest.status == :failed,
            do:
              reference_fail(reference, control, subject_id, reference_explanation(manifest), at),
            else: reference_resolve(reference, control, subject_id, manifest.run_id, at)
        end

        assert [_cc62, _cc63] = snapshot(ctx.org)
        assert snapshot(ctx.org) == snapshot(reference)
      end

      assert [%{first_seen_at: ^first, last_seen_at: @now, resolved_at: @now}, _cc63] =
               snapshot(ctx.org)
    end
  end

  describe "retries as the runner records them" do
    setup do
      root = Path.join(System.tmp_dir!(), "evidence_sink_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(root) end)
      %{root: root}
    end

    test "a second run at the same commit is a retry, and writes nothing", ctx do
      run_id = Candidates.local_run_id()
      first = %{ctx.approved | run_id: run_id}

      # The first run, by another test VM at this commit: its claim and its manifest.
      dir = Run.candidate_dir(ctx.root, run_id, @id, "en")
      Manifest.write!(first, dir)
      File.write!(Path.join(dir, ".claim"), "an earlier VM")

      claim = Candidates.claim!(ctx.root, run_id, @id, "en", 1)
      assert claim.run_id == run_id
      assert %Manifest{retries: 0} = claim.prior

      # The runner counts the earlier run as a retry of this one
      # (AshBrowserTests.Journeys: earlier attempts plus the prior run's retries, plus one).
      second = %{first | retries: claim.earlier_attempts + claim.prior.retries + 1}

      assert :ok = record(first, ctx)
      assert [_first_artifact] = artifacts(ctx.org, "CC6.2")

      assert {:error, {:not_evidence, [reason]}} = record(second, ctx)
      assert reason =~ "needed 1 retry"
      assert length(artifacts(ctx.org, "CC6.2")) == 1
    end

    test "a CI re-run (JOURNEYS_RUN_ATTEMPT 2) is a retry, and writes nothing", ctx do
      claim = Candidates.claim!(ctx.root, "ci-1", @id, "en", 2)
      assert claim.earlier_attempts == 1

      assert {:error, {:not_evidence, _}} =
               record(
                 %{ctx.approved | run_id: claim.run_id, retries: claim.earlier_attempts},
                 ctx
               )

      nothing_written!(ctx.org)
    end

    test "two claims of one journey in the same VM are independent first attempts", ctx do
      first = Candidates.claim!(ctx.root, "ci-2", @id, "en", 1)
      second = Candidates.claim!(ctx.root, "ci-2", @id, "en", 1)

      assert {first.run_id, second.run_id} == {"ci-2", "ci-2-2"}
      assert {first.prior, second.prior, second.earlier_attempts} == {nil, nil, 0}

      for claim <- [first, second],
          do: assert(:ok = record(%{ctx.approved | run_id: claim.run_id}, ctx))

      assert length(artifacts(ctx.org, "CC6.2")) == 2
    end
  end

  test "environment_class/2: only an operated run in an audited deployment is production" do
    for environment <- [:test, :staging, :operated], class <- [nil, :audited] do
      expected =
        if {environment, class} == {:operated, :audited}, do: :production, else: :non_production

      assert EvidenceSink.environment_class(environment, class) == expected
    end
  end

  defp restore_env(key, nil), do: Application.delete_env(:ash_enterprise, key)
  defp restore_env(key, value), do: Application.put_env(:ash_enterprise, key, value)

  defp sweep(org), do: FreshnessSweepWorker.sweep(org, now: @now)

  defp cc62(results), do: Enum.find(results, &(&1.criterion == "CC6.2"))
end

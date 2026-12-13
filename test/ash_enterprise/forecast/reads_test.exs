defmodule AshEnterprise.Forecast.ReadsTest do
  @moduledoc """
  Reading an issued run as a person (ADR 0098, amendment of 2026-12-13): which cases they
  are told about, what the run's own fields give them, and the track record of a model.

  Two people read here. The administrator may read every team. The partial reader may read
  every process instance, and the teams of the root business unit only. SYNTHETIC data.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  require Ash.Query

  alias AshEnterprise.Accounts.{BusinessUnit, Team}
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Bpmn.{Instance, ProcessEvent}

  alias AshEnterprise.Forecast

  alias AshEnterprise.Forecast.{
    CaseForecast,
    Claim,
    ForecastReview,
    ForecastRun,
    ForecastSpec,
    Runner,
    TrackRecord
  }

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Test.AttentionFixtures

  @cutoff ~U[2026-01-10 00:00:00.000000Z]
  @spec_key "teams.open_case.success_7d"
  @model "induced_rules"

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    admin = tenant!()
    root = admin.user.owning_business_unit_id

    partial =
      member!(admin, "Root teams only", [{Instance, :read, :global}, {Team, :read, :local}])

    child =
      BusinessUnit
      |> Ash.Changeset.for_create(:create, %{name: "Child", parent_business_unit_id: root})
      |> Ash.create!(tenant: admin.tenant, authorize?: false)

    ctx = %{
      admin: admin,
      partial: partial,
      tenant: admin.tenant,
      definition: definition!(admin.tenant)
    }

    Map.merge(ctx, %{shown: case!(ctx, root), hidden: case!(ctx, child.id)})
  end

  describe "the cases of a run" do
    test "one row per open case, as the run stored it", ctx do
      run = run!(ctx, result([answer(ctx.shown, 0.8), abstained(ctx.hidden)]))

      assert [first, second] = cases!(run, ctx.admin)
      rows = Map.new([first, second], &{&1.instance_id, &1})

      assert %{
               probability: 0.8,
               abstention: nil,
               age_days: 6.5,
               settled: %{completed: 16, errored: 1, failed: 1, cancelled: 1, still_open: 1},
               settled_cases: 20,
               unknown: 2,
               observed: nil,
               subject_type: "Elixir.AshEnterprise.Accounts.Team"
             } = rows[ctx.shown.id]

      assert rows[ctx.shown.id].subject_id == ctx.shown.subject_id
      assert rows[ctx.shown.id].id == "#{run.id}:#{ctx.shown.id}"

      assert %{probability: nil, abstention: :insufficient_history, settled_cases: 3} =
               rows[ctx.hidden.id]
    end

    test "a run the runner issued reads back, with what its review saw", ctx do
      for day <- 1..2 do
        settled = case!(ctx, ctx.admin.user.owning_business_unit_id)
        event!(ctx, settled, :instance_started, DateTime.add(@cutoff, -30, :day))
        event!(ctx, settled, :instance_completed, DateTime.add(@cutoff, -22 + day, :day))
      end

      event!(ctx, ctx.shown, :instance_started, DateTime.add(@cutoff, -6, :day))
      spec = spec!(ctx)
      run = Runner.issue(spec, @cutoff, tenant: ctx.tenant)

      assert [%{probability: 1.0, settled_cases: 2, age_days: 6.0, observed: nil}] =
               cases!(run, ctx.partial)

      event!(ctx, ctx.shown, :instance_cancelled, DateTime.add(@cutoff, 2, :day))
      {:ok, _review} = Runner.review(run, tenant: ctx.tenant)

      assert [%{probability: 1.0, observed: :cancelled}] = cases!(run, ctx.partial)
    end

    test "a case the reader may not read is not disclosed, and the run says there is one", ctx do
      run = run!(ctx, result([answer(ctx.shown, 0.8), answer(ctx.hidden, 0.2)]))

      assert [%{probability: 0.8} = row] = cases!(run, ctx.partial)
      assert row.instance_id == ctx.shown.id
      refute inspect(row) =~ ctx.hidden.id

      assert %{cases_withheld: true} =
               Ash.load!(read!(run, ctx.partial), :cases_withheld, opts(ctx.partial))

      assert %{cases_withheld: false} =
               Ash.load!(read!(run, ctx.admin), :cases_withheld, opts(ctx.admin))
    end

    test "what the case is about is asked for even where its process can be read", ctx do
      run = run!(ctx, result([answer(ctx.hidden, 0.2)]))
      assert Ash.get!(Instance, ctx.hidden.id, opts(ctx.partial))
      assert cases!(run, ctx.partial) == []
    end

    test "the process is asked for even where what it is about can be read", ctx do
      teams_only = member!(ctx.admin, "Teams only", [{Team, :read, :global}])
      run = run!(ctx, result([answer(ctx.shown, 0.8)]))
      assert Ash.get!(Team, ctx.shown.subject_id, opts(teams_only))
      assert cases!(run, teams_only) == []
    end

    test "a record that only a closed door keeps from the reader is not disclosed", ctx do
      finding = AttentionFixtures.finding!(ctx.tenant, :noncompliant, :critical)
      finding_case = instance!(ctx, to_string(AshCompliance.Resources.Finding), finding.id)
      run = run!(ctx, result([answer(finding_case, 0.2)]))

      # A finding has no policy of its own; its pages ask for the grant.
      assert Ash.get!(AshCompliance.Resources.Finding, finding.id, opts(ctx.partial))
      assert cases!(run, ctx.partial) == []
      assert [%{probability: 0.2}] = cases!(run, ctx.admin)
    end

    test "a case that is gone, or about nothing this application knows, is withheld", ctx do
      unknown = instance!(ctx, "Elixir.No.Such.Kind", Ash.UUID.generate())
      gone = %{id: Ash.UUID.generate()}
      run = run!(ctx, result([answer(unknown, 0.8), answer(gone, 0.2)]))

      assert cases!(run, ctx.admin) == []

      assert %{cases_withheld: true} =
               Ash.load!(read!(run, ctx.admin), :cases_withheld, opts(ctx.admin))
    end

    test "another organization's run is not found, whichever tenant the call names", ctx do
      run = run!(ctx, result([answer(ctx.shown, 0.8)]))
      other = tenant!()

      assert_not_found(Forecast.list_case_forecasts(run.id, opts(other)))

      assert_not_found(
        Forecast.list_case_forecasts(run.id, actor: other.actor, tenant: ctx.tenant)
      )

      assert_not_found(Forecast.list_case_forecasts(Ash.UUID.generate(), opts(ctx.admin)))

      assert {:error, %Ash.Error.Forbidden{}} =
               Forecast.list_case_forecasts(run.id, tenant: ctx.tenant)
    end

    test "an answer that does not hold together is an error, never a shorter list", ctx do
      good = answer(ctx.shown, 0.8)

      for broken <- [
            %{"probability" => 0.5},
            %{"per_subject" => []},
            %{"per_subject" => "none"},
            result([good, Map.delete(good, "outcomes")]),
            result([good, Map.delete(good, "probability")]),
            result([good, Map.put(good, "abstention", "insufficient_history")]),
            result([Map.put(good, "probability", "0.8")]),
            result([Map.put(good, "probability", 1.2)]),
            result([Map.put(good, "sample_size", 21)]),
            result([Map.put(good, "instance_id", "x")]),
            result([put_in(good, ["outcomes", "failed"], -1)]),
            result([good |> Map.delete("probability") |> Map.put("abstention", "because")])
          ] do
        run = run!(ctx, broken)

        assert {:error, error} = Forecast.list_case_forecasts(run.id, opts(ctx.admin)),
               inspect(broken)

        assert Exception.message(error) =~ "stored answer cannot be read"

        assert %{cases_withheld: nil} =
                 Ash.load!(read!(run, ctx.admin), :cases_withheld, opts(ctx.admin))
      end
    end

    test "a run that abstained has no rows, and gives its reason itself", ctx do
      run = abstain!(ctx, @cutoff, 3)
      assert cases!(run, ctx.partial) == []

      read = read!(run, ctx.partial)
      assert read.abstention == :insufficient_history
      assert read.population["open"] == 3
      assert Ash.load!(read, :cases_withheld, opts(ctx.partial)).cases_withheld == false
    end

    test "a run issued again is still read as it was issued", ctx do
      first = run!(ctx, result([answer(ctx.shown, 0.8)]))
      second = run!(ctx, result([answer(ctx.shown, 0.4)]))

      assert [%{probability: 0.8}] = cases!(first, ctx.partial)
      assert [%{probability: 0.4}] = cases!(second, ctx.partial)
    end

    test "a review of another answer is not taken for this run's", ctx do
      run = run!(ctx, result([answer(ctx.shown, 0.8)]))
      review!(ctx, run, %{"completed" => [ctx.shown.id]}, run_digest: "sha256:another")
      assert [%{observed: nil}] = cases!(run, ctx.admin)
    end
  end

  describe "the run and its review" do
    test "a person reads which run it is, and not the answer that names every case", ctx do
      run = run!(ctx, result([answer(ctx.shown, 0.8), answer(ctx.hidden, 0.2)]))
      review = review!(ctx, run, %{"completed" => [ctx.hidden.id], "failed" => [ctx.shown.id]})

      # The administrator too: no grant opens the whole answer to a person.
      for reader <- [ctx.partial, ctx.admin] do
        read = read!(run, reader)
        assert %{spec_key: @spec_key, as_known_at: @cutoff, horizon_days: 7} = read
        assert %Ash.ForbiddenField{} = read.result
        assert %Ash.ForbiddenField{} = read.population

        seen = Ash.get!(ForecastReview, review.id, opts(reader))
        assert seen.run_id == run.id
        assert %Ash.ForbiddenField{} = seen.outcomes
        assert %Ash.ForbiddenField{} = seen.counts
      end

      refute inspect(read!(run, ctx.partial)) =~ ctx.hidden.id

      system = [actor: SystemActor.process(), tenant: ctx.tenant]
      assert Ash.get!(ForecastRun, run.id, system).result["per_subject"]
      assert Ash.get!(ForecastReview, review.id, system).outcomes["completed"] == [ctx.hidden.id]
    end

    test "the answer cannot be filtered or sorted on, which would tell what is in it", ctx do
      run!(ctx, result([answer(ctx.hidden, 0.2)]))

      for {resource, field} <- [
            {ForecastRun, :result},
            {ForecastRun, :population},
            {ForecastReview, :outcomes},
            {ForecastReview, :counts}
          ] do
        assert {:error, _refused} =
                 resource
                 |> Ash.Query.filter_input(%{field => %{is_nil: false}})
                 |> Ash.read(opts(ctx.partial))

        assert {:error, _refused} =
                 resource |> Ash.Query.sort([{field, :asc}]) |> Ash.read(opts(ctx.partial))
      end
    end

    test "where the answer came from names no case either", ctx do
      run = run!(ctx, result([answer(ctx.hidden, 0.2)]))
      address = AshEnterprise.Provenance.base() <> "/forecast_run/#{run.id}#result"

      for reader <- [ctx.partial, ctx.admin] do
        refute inspect(AshEnterprise.Provenance.explain(address, opts(reader)), limit: :infinity) =~
                 ctx.hidden.id
      end
    end

    test "the audit log's copy of the answer asks for the audit log's own grant", ctx do
      run = run!(ctx, result([answer(ctx.hidden, 0.2)]))
      entries = Ash.Query.filter(EventLog, record_id == ^run.id)

      assert [_issued] = Ash.read!(entries, authorize?: false)
      assert [] = Ash.read!(entries, opts(ctx.partial))
    end

    test "nothing else serves a run: no API, no tool, no export, no page", _ctx do
      for resource <- [ForecastRun, ForecastReview, CaseForecast, TrackRecord] do
        extensions = Ash.Resource.Info.extensions(resource)
        refute AshJsonApi.Resource in extensions
        refute AshGraphql.Resource in extensions
        refute AshAi in extensions
        refute Enum.any?(AshEnterprise.Surfaces.all(), &(&1.resource == resource))
      end

      domain = Spark.extensions(Forecast)

      refute Enum.any?(
               [AshJsonApi.Domain, AshGraphql.Domain, AshAi, AshAdmin.Domain],
               &(&1 in domain)
             )
    end
  end

  describe "the track record" do
    test "every run is in one number, and only a scored one says how good the model is", ctx do
      week = fn n -> DateTime.add(@cutoff, 7 * n, :day) end
      shown = ctx.shown.id

      # Right once and wrong once.
      right = run!(ctx, result([answer(ctx.shown, 0.8)]), cutoff: week.(0))
      review!(ctx, right, %{"completed" => [shown]})
      wrong = run!(ctx, result([answer(ctx.shown, 0.6)]), cutoff: week.(1))
      review!(ctx, wrong, %{"errored" => [shown]})

      unobserved = run!(ctx, result([answer(ctx.shown, 0.9)]), cutoff: week.(2))
      review!(ctx, unobserved, %{"not_observed" => [shown]})

      run!(ctx, result([answer(ctx.shown, 0.9)]), cutoff: week.(3))
      run!(ctx, result([answer(ctx.shown, 0.9)]), cutoff: DateTime.utc_now())
      abstain!(ctx, week.(4), 3)
      run!(ctx, %{"per_subject" => "none"}, cutoff: week.(5))

      mismatched = run!(ctx, result([answer(ctx.shown, 0.9)]), cutoff: week.(6))
      review!(ctx, mismatched, %{"completed" => [shown]}, run_digest: "sha256:another")

      garbled = run!(ctx, result([answer(ctx.shown, 0.9)]), cutoff: week.(7))
      review!(ctx, garbled, %{"finished" => [shown]})

      hidden =
        run!(ctx, result([answer(ctx.shown, 0.9), answer(ctx.hidden, 0.1)]), cutoff: week.(8))

      review!(ctx, hidden, %{"completed" => [shown], "failed" => [ctx.hidden.id]})

      assert [record] = record!(ctx.partial)

      assert %{
               runs: 10,
               scored: 2,
               unobserved: 1,
               unreviewed: 1,
               not_due: 1,
               abstained: 1,
               unreadable: 3,
               withheld: 1,
               superseded: 0,
               answered_cases: 5,
               unanswered_cases: 3,
               unobserved_cases: 1,
               scored_cases: 2
             } = record

      assert_in_delta record.predicted, 0.7, 1.0e-9
      assert record.observed_rate == 0.5
      assert_in_delta record.error, (0.04 + 0.36) / 2, 1.0e-9

      # Issued today for windows that closed long ago.
      assert record.issued_late == 2

      states = Map.new(record.cutoffs, &{&1.as_known_at, &1})
      assert %{state: :scored, predicted: 0.8, observed_rate: 1.0} = states[week.(0)]
      assert %{state: :withheld, predicted: nil, scored_cases: nil} = states[week.(8)]

      # The administrator reads that last run in full, so it counts for them.
      assert [%{withheld: 0, scored: 3, scored_cases: 4, observed_rate: 0.5, runs: 10}] =
               record!(ctx.admin)
    end

    test "a run issued again for a cutoff counts once, and the newest one does", ctx do
      first = run!(ctx, result([answer(ctx.shown, 0.8)]))
      review!(ctx, first, %{"completed" => [ctx.shown.id]})
      second = run!(ctx, result([answer(ctx.shown, 0.4)]))

      assert [%{runs: 1, superseded: 1, scored: 0, unreviewed: 1, predicted: nil}] =
               record!(ctx.admin)

      review!(ctx, second, %{"completed" => [ctx.shown.id]})

      assert [%{runs: 1, superseded: 1, scored: 1, predicted: 0.4}] = record!(ctx.admin)
    end

    test "the baseline's runs at the same cutoffs are beside each model", ctx do
      baseline = Runner.baseline_model()
      next = DateTime.add(@cutoff, 7, :day)
      done = %{"completed" => [ctx.shown.id]}

      for {model, cutoff, probability} <- [
            {@model, @cutoff, 0.9},
            {@model, next, 0.7},
            {baseline, @cutoff, 0.6},
            # A week the model did not answer for is not in the comparison.
            {baseline, DateTime.add(@cutoff, 14, :day), 0.1}
          ] do
        run = run!(ctx, result([answer(ctx.shown, probability)]), model: model, cutoff: cutoff)
        review!(ctx, run, done)
      end

      assert [induced, plain] = record!(ctx.admin)
      assert %{model: @model, baseline?: false, runs: 2, scored: 2} = induced
      assert %{runs: 1, scored: 1, missing: 1, predicted: 0.6} = induced.baseline

      assert [
               %{as_known_at: @cutoff, predicted: 0.9, baseline: %{predicted: 0.6}},
               %{as_known_at: ^next, predicted: 0.7, baseline: nil}
             ] = induced.cutoffs

      assert %{model: ^baseline, baseline?: true, baseline: nil, runs: 2} = plain
    end

    test "a range has its percentage only once enough scored runs have earned it", ctx do
      minimum = Claim.minimum_runs()

      # What was observed (one of one) is inside the range of 19 in 20, every time.
      issue = fn n ->
        run =
          run!(ctx, result([answer(ctx.shown, 1.0, %{"completed" => 20})]),
            cutoff: DateTime.add(@cutoff, -7 * n, :day)
          )

        review!(ctx, run, %{"completed" => [ctx.shown.id]})
      end

      Enum.each(2..minimum, issue)
      # One more that nobody has reviewed earns nothing.
      run!(ctx, result([answer(ctx.shown, 1.0, %{"completed" => 20})]))

      assert [%{claim_label: nil, runs_missing: 1, claim: claim}] = record!(ctx.admin)
      assert %{earned?: false, reason: :n_below_minimum, observed_coverage: nil} = claim

      issue.(1)
      assert [%{claim_label: "95%", runs_missing: 0, claim: claim}] = record!(ctx.admin)
      assert %{earned?: true, n: ^minimum, observed_coverage: 1.0} = claim
    end

    test "a model nobody has issued has no record, and another organization's is not read", ctx do
      run!(ctx, result([answer(ctx.shown, 0.8)]))
      other = tenant!()

      assert record!(other) == []

      assert {:ok, []} =
               Forecast.list_track_records(@spec_key, actor: other.actor, tenant: ctx.tenant)

      assert {:ok, []} = Forecast.list_track_records("no.such.question", opts(ctx.admin))

      assert {:error, %Ash.Error.Forbidden{}} =
               Forecast.list_track_records(@spec_key, tenant: ctx.tenant)
    end
  end

  # --- reading --------------------------------------------------------------

  defp opts(reader), do: [actor: reader.actor, tenant: reader.tenant]
  defp cases!(run, reader), do: Forecast.list_case_forecasts!(run.id, opts(reader))
  defp record!(reader), do: Forecast.list_track_records!(@spec_key, opts(reader))
  defp read!(run, reader), do: Ash.get!(ForecastRun, run.id, opts(reader))

  defp assert_not_found(result) do
    assert {:error, error} = result
    assert Exception.message(error) =~ "not found"
  end

  # --- fixtures -------------------------------------------------------------

  defp answer(instance, probability, outcomes \\ nil) do
    outcomes =
      Map.merge(
        %{"completed" => 0, "errored" => 0, "failed" => 0, "cancelled" => 0, "still_open" => 0},
        outcomes ||
          %{"completed" => 16, "errored" => 1, "failed" => 1, "cancelled" => 1, "still_open" => 1}
      )

    %{
      "instance_id" => instance.id,
      "age_days" => 6.5,
      "sample_size" => outcomes |> Map.values() |> Enum.sum(),
      "outcomes" => outcomes,
      "unknown" => 2,
      "probability" => probability
    }
  end

  defp abstained(instance) do
    instance
    |> answer(nil, %{"completed" => 3})
    |> Map.delete("probability")
    |> Map.put("abstention", "insufficient_history")
  end

  defp result(per_subject),
    do: %{"per_subject" => per_subject, "probability" => 0.5, "baseline" => "recent_history"}

  defp run!(ctx, result, opts \\ []), do: issue!(ctx, %{result: result}, opts)

  defp abstain!(ctx, cutoff, open) do
    issue!(
      ctx,
      %{
        abstention: :insufficient_history,
        abstention_reason: "too few",
        population: %{"open" => open, "answered" => 0, "horizon_days" => 7}
      },
      cutoff: cutoff
    )
  end

  defp issue!(ctx, attrs, opts) do
    ForecastRun
    |> Ash.Changeset.for_create(
      :issue,
      Map.merge(
        %{
          spec_id: Ash.UUID.generate(),
          spec_key: @spec_key,
          as_known_at: Keyword.get(opts, :cutoff, @cutoff),
          horizon_days: 7,
          model: Keyword.get(opts, :model, @model),
          runner_version: "test",
          population: %{"open" => 2, "answered" => 2, "horizon_days" => 7},
          subject_scope_digest: "sha256:scope",
          run_digest: "sha256:#{System.unique_integer([:positive])}"
        },
        attrs
      )
    )
    |> Ash.create!(actor: SystemActor.process(), tenant: ctx.tenant)
  end

  defp review!(ctx, run, outcomes, opts \\ []) do
    window_end = Runner.window_end(run)

    ForecastReview
    |> Ash.Changeset.for_create(:record, %{
      run_id: run.id,
      run_digest: Keyword.get(opts, :run_digest, run.run_digest),
      observed_at: window_end,
      window_end: window_end,
      outcomes: outcomes,
      counts: Map.new(outcomes, fn {part, ids} -> {part, length(ids)} end),
      review_digest: "sha256:review-#{System.unique_integer([:positive])}"
    })
    |> Ash.create!(actor: SystemActor.process(), tenant: ctx.tenant)
  end

  defp spec!(ctx) do
    ForecastSpec
    |> Ash.Changeset.for_create(:declare, %{
      key: @spec_key,
      question: "Will an open case reach terminal success within 7 days?",
      subject_type: "AshEnterprise.Accounts.Team",
      minimum_cases: 2
    })
    |> Ash.create!(tenant: ctx.tenant, authorize?: false)
  end

  # A process instance about a new team of that business unit.
  defp case!(ctx, unit_id) do
    team =
      Team
      |> Ash.Changeset.for_create(:create, %{
        name: "Team #{System.unique_integer([:positive])}",
        owning_business_unit_id: unit_id
      })
      |> Ash.create!(tenant: ctx.tenant, actor: SystemActor.seed(), authorize?: false)

    instance!(ctx, to_string(Team), team.id)
  end

  defp instance!(ctx, type, id) do
    Instance
    |> Ash.Changeset.for_create(:create, %{
      subject_type: type,
      subject_id: id,
      execution_context: :live,
      definition_id: ctx.definition.id
    })
    |> Ash.create!(tenant: ctx.tenant, authorize?: false)
  end

  defp definition!(tenant) do
    AshEnterprise.Bpmn.Definition
    |> Ash.Changeset.for_create(:create, %{
      key: "forecast_reads_#{System.unique_integer([:positive])}",
      name: "Forecast reads",
      xml:
        ~S(<?xml version="1.0" encoding="UTF-8"?>) <>
          ~S(<definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL" targetNamespace="urn:forecast-reads">) <>
          ~S(<process id="forecast_reads" isExecutable="true">) <>
          ~S(<startEvent id="start"/><endEvent id="end"/>) <>
          ~S(<sequenceFlow id="flow" sourceRef="start" targetRef="end"/>) <>
          ~S(</process></definitions>)
    })
    |> Ash.create!(tenant: tenant, authorize?: false)
  end

  defp event!(ctx, instance, kind, at) do
    ProcessEvent
    |> Ash.Changeset.for_create(:create, %{instance_id: instance.id, kind: kind})
    |> Ash.Changeset.force_change_attribute(:recorded_at, at)
    |> Ash.create!(tenant: ctx.tenant, authorize?: false)
  end
end

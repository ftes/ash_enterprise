defmodule AshEnterprise.Journeys.OperatedRunTest do
  @moduledoc """
  An operated run of a journey (`AshEnterprise.Journeys.OperatedRun`): begun and finished
  by the operated tenant's administrator persona, proven from this deployment's own audit
  rows and process tasks (`AshEnterprise.Journeys.OperatedProof`), dated by its clock and
  recorded by the evidence sink.

  The persona's acts are done here through the application's actions, as the browser would
  do them through the surface, each under a correlation id of its own, as a LiveView event
  carries one. The manifest is the approved offboarding run's, as an operated runner
  records it: no figures, no cursor windows, no trace and no tasks.

  Not async: tests set the deployment commit, which begin and the sink read from config.
  """

  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  require Ash.Query

  alias AshBpmn.Runtime.AdvanceWorker
  alias AshCompliance.Domain
  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Bpmn.{HumanTask, Instance, ProcessEvent}
  alias AshEnterprise.Compliance

  alias AshEnterprise.Journeys.{
    EvidenceSink,
    OperatedProof,
    OperatedRun,
    OperatedTenant,
    ProcessTasks,
    World
  }

  alias AshEnterprise.Platform.{Correlation, DemoData, Seeder, SystemActor}
  alias AshEnterprise.Security.AuthenticationAudit
  alias AshEnterprise.Test.DailyFixtures
  alias AshJourneys.{Ir, Manifest}

  @moduletag :tmp_dir

  @id "revoke_a_leavers_access"
  @commit String.duplicate("c0ffee", 6) <> "beef"

  setup %{tmp_dir: dir} do
    for key <- [:deployment_class, :deployment_commit] do
      previous = Application.get_env(:ash_enterprise, key)
      on_exit(fn -> restore_env(key, previous) end)
    end

    Application.put_env(:ash_enterprise, :deployment_commit, @commit)
    Application.delete_env(:ash_enterprise, :deployment_class)

    path = Path.join(dir, "credentials.json")
    %{organization: organization} = OperatedTenant.prepare!(path)
    journey = OperatedTenant.journeys()[@id]
    {:ok, bound} = OperatedTenant.bound(journey.ir, organization.id)

    %{
      path: path,
      tenant: organization.id,
      journey: journey,
      ir: journey.ir,
      admin: bound["admin"],
      leaver: bound["leaver"]
    }
  end

  defp restore_env(key, nil), do: Application.delete_env(:ash_enterprise, key)
  defp restore_env(key, value), do: Application.put_env(:ash_enterprise, key, value)

  defp opts(ctx, actor \\ nil), do: [actor: actor || ctx.admin, tenant: ctx.tenant]

  defp begin(ctx, opts \\ []) do
    ir = Keyword.get(opts, :ir, ctx.ir)

    Compliance.begin_operated_run(
      ir["id"],
      Keyword.get(opts, :locale, "en"),
      ir["version"],
      Keyword.get(opts, :hash, Ir.hash(ir)),
      Keyword.get(opts, :opts, opts(ctx))
    )
  end

  defp begin!(ctx) do
    {:ok, run} = begin(ctx)
    run
  end

  defp finish(run, manifest, ctx, actor \\ nil),
    do: Compliance.finish_operated_run(run, manifest, opts(ctx, actor))

  defp publish!(ctx), do: :ok = World.publish_drafts!("offboarding", ctx.admin, ctx.tenant)

  # The approved run as an operated runner records it, as JSON.
  defp manifest(run, edit \\ & &1) do
    {:ok, approved} =
      Manifest.read(
        Path.join(Application.app_dir(:ash_enterprise), "priv/journeys/en/#{@id}/manifest.json")
      )

    steps =
      Enum.map(
        approved.steps,
        &%{
          &1
          | figures: [],
            cursor: nil,
            correlation_id: nil,
            span_ids: [],
            tasks: [],
            snapshot: nil,
            interactions: nil,
            expectations: nil,
            audit: nil
        }
      )

    %{
      approved
      | environment: :operated,
        run_id: "operated-#{System.unique_integer([:positive])}",
        commit: run.commit,
        capture: nil,
        tree: nil,
        stack: nil,
        started_at: DateTime.utc_now(),
        finished_at: DateTime.utc_now(),
        steps: steps
    }
    |> edit.()
    |> Manifest.encode()
    |> Jason.decode!()
  end

  # A persona's act, as one operation with a correlation id of its own.
  defp act!(user, action, actor, correlation \\ Ash.UUID.generate()) do
    Correlation.with_correlation(correlation, fn ->
      user
      |> Ash.Changeset.for_update(action, %{}, actor: actor)
      |> Ash.update!()
    end)
  end

  defp reload(user), do: Ash.get!(User, user.id, authorize?: false)

  # What a full walk leaves on the deployment, each request under a correlation id of its
  # own: the leaver signs in, the administrator signs in and deactivates them, and the
  # leaver's next request is turned away (`AshEnterpriseWeb.Plugs.RecordEndedSession`).
  # As the runner walks it: every persona signs in before the first step, in the order the
  # journey declares its personas (admin, then leaver), not the order of their steps.
  defp walk!(ctx, opts \\ []) do
    door!(fn -> AuthenticationAudit.admitted(:password, ctx.admin.id) end)

    unless opts[:leaver_signed_in] == false,
      do: door!(fn -> AuthenticationAudit.admitted(:password, ctx.leaver.id) end)

    act!(ctx.leaver, :deactivate, ctx.admin)

    unless opts[:signed_out] == false,
      do: door!(fn -> AuthenticationAudit.session_ended(ctx.leaver.id) end)
  end

  defp door!(fun), do: :ok = Correlation.with_correlation(Ash.UUID.generate(), fun)

  defp failed(manifest) do
    steps =
      Enum.map(manifest.steps, fn
        %{name: "deactivate"} = step ->
          %{step | status: :failed, error: "the leaver's row still shows Active"}

        %{name: "their_next_action_signs_them_out"} = step ->
          %{step | status: :skipped}

        step ->
          step
      end)

    %{manifest | status: :failed, steps: steps}
  end

  defp errored(run) do
    manifest(run, fn manifest ->
      failed = failed(manifest)
      %{failed | status: :errored, steps: Enum.map(failed.steps, &errored_step/1)}
    end)
  end

  defp errored_step(%{status: :failed} = step), do: %{step | status: :errored}
  defp errored_step(step), do: step

  defp audit_rows(tenant),
    do:
      EventLog
      |> Ash.Query.filter(organization_id == ^tenant)
      |> Ash.count!(authorize?: false)

  defp all_audit_rows, do: Ash.count!(EventLog, authorize?: false)

  defp written!(tenant) do
    {Domain.evidence_for_control!(tenant, "CC6.2", authorize?: false),
     Domain.evidence_for_control!(tenant, "CC6.3", authorize?: false),
     tenant
     |> Domain.findings_for_organization!(authorize?: false)
     |> Enum.filter(&(&1.subject_type == EvidenceSink.subject_type()))}
  end

  describe "a run the deployment proves" do
    test "is recorded with the deployment's dates and the class of where it ran", ctx do
      publish!(ctx)
      run = begin!(ctx)

      assert run.commit == @commit
      assert run.personas == %{"admin" => ctx.admin.id, "leaver" => ctx.leaver.id}
      assert run.bindings == %{"admin" => ctx.admin.id, "leaver" => ctx.leaver.id}
      assert run.finished_at == nil

      walk!(ctx)

      assert {:ok, finished} = finish(run, manifest(run), ctx)
      assert finished.outcome == :passed, inspect(finished.reasons)
      assert DateTime.compare(finished.finished_at, run.begun_at) == :gt

      # Every step is proven by a request of its own: two sign-ins, the deactivation and
      # the leaver's next request, turned away.
      assert finished.proof |> Map.keys() |> Enum.sort() ==
               Enum.sort(Enum.map(ctx.ir["steps"], & &1["name"]))

      correlation = finished.proof["deactivate"]
      assert finished.proof |> Map.values() |> Enum.uniq() |> length() == 4

      {cc62, cc63, findings} = written!(ctx.tenant)
      assert [artifact] = cc62
      assert [_artifact] = cc63
      assert findings == []

      # Not an audited deployment, so the class `environment_class/2` gives is not production.
      assert artifact.environment_class == EvidenceSink.environment_class(:operated, nil)
      assert artifact.environment_class == :non_production
      assert DateTime.compare(artifact.collected_at, finished.finished_at) == :eq

      assert {:ok, recorded} = Manifest.decode(artifact.content)
      assert recorded.started_at == run.begun_at
      assert recorded.finished_at == finished.finished_at

      assert %{correlation_id: ^correlation, tasks: [task]} =
               Enum.find(recorded.steps, &(&1.name == "deactivate"))

      assert %{process: "accounts.offboard_leaver", task: "Review", state: :waiting} = task
    end

    test "begin activates the leaver a previous run deactivated", ctx do
      act!(ctx.leaver, :deactivate, ctx.admin)
      assert reload(ctx.leaver).lifecycle_status == :inactive

      begin!(ctx)
      assert reload(ctx.leaver).lifecycle_status == :active
    end
  end

  describe "each refusal names its reason" do
    test "a manifest of another commit than the run began on", ctx do
      run = begin!(ctx)
      other = manifest(run, &%{&1 | commit: String.duplicate("a", 40)})

      assert {:ok, %{outcome: :refused, reasons: reasons}} = finish(run, other, ctx)
      assert Enum.any?(reasons, &(&1 =~ "the manifest is of commit aaaaaaaaaaaa"))
      assert written!(ctx.tenant) == {[], [], []}
    end

    test "a deployment that now runs another commit than the run began on", ctx do
      run = begin!(ctx)
      Application.put_env(:ash_enterprise, :deployment_commit, String.duplicate("b", 40))

      assert {:ok, %{outcome: :refused, reasons: reasons}} = finish(run, manifest(run), ctx)
      assert Enum.any?(reasons, &(&1 =~ "this deployment now runs bbbbbbbbbbbb"))
    end

    test "a replayed finish writes nothing", ctx do
      run = begin!(ctx)
      assert {:ok, finished} = finish(run, manifest(run), ctx)
      before = {all_audit_rows(), written!(ctx.tenant)}

      assert {:error, error} = finish(finished, manifest(run), ctx)
      assert Exception.message(error) =~ "was already finished"
      assert {all_audit_rows(), written!(ctx.tenant)} == before
    end

    test "a pass the runner claims with no audit row fails, and files its finding", ctx do
      publish!(ctx)
      run = begin!(ctx)

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, manifest(run), ctx)
      assert Enum.any?(reasons, &(&1 =~ "step deactivate has no audit row of"))
      assert {[], [], [_cc62, _cc63]} = written!(ctx.tenant)
    end

    test "an audit row written by another actor", ctx do
      publish!(ctx)
      run = begin!(ctx)
      # Someone else deactivates the leaver; the administrator brings them back and
      # deactivates them again.
      %{user: someone} = DailyFixtures.tenant!()

      Correlation.with_correlation(Ash.UUID.generate(), fn ->
        ctx.leaver
        |> Ash.Changeset.for_update(:deactivate, %{}, actor: someone, authorize?: false)
        |> Ash.update!()
      end)

      act!(reload(ctx.leaver), :activate, ctx.admin)
      act!(reload(ctx.leaver), :deactivate, ctx.admin)

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, manifest(run), ctx)

      assert Enum.any?(
               reasons,
               &(&1 =~ "was also written by #{someone.id}" and
                   &1 =~ "not only by its persona admin")
             )
    end

    test "two correlation ids in one step", ctx do
      publish!(ctx)
      run = begin!(ctx)
      act!(ctx.leaver, :deactivate, ctx.admin)
      act!(reload(ctx.leaver), :activate, ctx.admin)
      act!(reload(ctx.leaver), :deactivate, ctx.admin)

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, manifest(run), ctx)

      assert Enum.any?(
               reasons,
               &(&1 =~ "step deactivate: its audit rows carry 2 correlation ids")
             )
    end

    test "rows out of the declared order", ctx do
      # A journey whose first step brings the leaver back and whose second deactivates
      # them, walked the other way round.
      [signed_in, find, deactivate, signs_out] = ctx.ir["steps"]

      reinstate = %{
        deactivate
        | "name" => "reinstate",
          "body" => [
            %{
              "type" => "row_action",
              "id" => "table.activate",
              "on" => "leaver",
              "surface" => "users",
              "confirm" => true
            }
          ]
      }

      deactivate = %{
        deactivate
        | "body" => Enum.filter(deactivate["body"], &(&1["type"] == "row_action"))
      }

      ir = %{ctx.ir | "steps" => [signed_in, find, reinstate, deactivate, signs_out]}

      run = begin!(ctx)
      act!(ctx.leaver, :deactivate, ctx.admin)
      act!(reload(ctx.leaver), :activate, ctx.admin)

      assert {:error, :contradicted, problems} =
               OperatedProof.prove(%{module: ctx.journey.module, ir: ir}, %{
                 tenant: ctx.tenant,
                 begun_at: run.begun_at,
                 finished_at: DateTime.utc_now(),
                 bindings: %{"admin" => ctx.admin, "leaver" => reload(ctx.leaver)},
                 personas: run.personas
               })

      assert Enum.any?(problems, &(&1.reason =~ "out of the declared order"))
    end

    test "a finish after the window", ctx do
      run = begin!(ctx)
      late = DateTime.add(run.begun_at, -(OperatedRun.window_minutes() * 60 + 60), :second)
      run = Ash.Seed.update!(run, %{begun_at: late})

      assert {:ok, %{outcome: :refused, reasons: [reason]}} = finish(run, manifest(run), ctx)
      assert reason =~ "outside its #{OperatedRun.window_minutes()}-minute window"
    end

    test "a begin from a persona outside the tenant, or not its administrator", ctx do
      %{user: outsider, organization: elsewhere} = DailyFixtures.tenant!()

      # With their own key: their own tenant, which is not the operated one.
      assert {:error, error} = begin(ctx, opts: [actor: outsider, tenant: elsewhere.id])
      assert Exception.message(error) =~ "begun only in the operated tenant"

      # In the operated tenant, as someone who is not of it.
      assert {:error, _error} = begin(ctx, opts: [actor: outsider, tenant: ctx.tenant])

      # As the leaver, who is of it but not its administrator.
      assert {:error, _error} = begin(ctx, opts: [actor: ctx.leaver, tenant: ctx.tenant])

      assert OperatedRun |> Ash.read!(tenant: ctx.tenant, authorize?: false) == []
    end

    test "a begin of another declaration, or while a run is open", ctx do
      assert {:error, error} = begin(ctx, hash: String.duplicate("0", 64))
      assert Exception.message(error) =~ "different declarations"

      begin!(ctx)
      assert {:error, error} = begin(ctx)
      assert Exception.message(error) =~ "is still open"
    end
  end

  describe "what a run that is not a pass records" do
    test "a failing run files a :noncompliant finding for CC6.2 and CC6.3", ctx do
      run = begin!(ctx)

      failed =
        manifest(run, fn manifest ->
          steps =
            Enum.map(manifest.steps, fn
              %{name: "deactivate"} = step ->
                %{step | status: :failed, error: "the leaver's row still shows Active"}

              %{name: "their_next_action_signs_them_out"} = step ->
                %{step | status: :skipped}

              step ->
                step
            end)

          %{manifest | status: :failed, steps: steps}
        end)

      assert {:ok, %{outcome: :failed}} = finish(run, failed, ctx)
      {[], [], findings} = written!(ctx.tenant)

      assert ["CC6.2", "CC6.3"] == findings |> Enum.map(& &1.control_id) |> Enum.sort()
      assert Enum.all?(findings, &(&1.status == :noncompliant))
    end

    test "an errored run records nothing", ctx do
      run = begin!(ctx)

      errored =
        manifest(run, fn manifest ->
          steps =
            Enum.map(manifest.steps, fn
              %{name: "deactivate"} = step ->
                %{step | status: :errored, error: "the page did not load"}

              %{name: "their_next_action_signs_them_out"} = step ->
                %{step | status: :skipped}

              step ->
                step
            end)

          %{manifest | status: :errored, steps: steps}
        end)

      assert {:ok, %{outcome: :errored, reasons: [first | _]}} = finish(run, errored, ctx)
      assert first =~ "errored"
      assert written!(ctx.tenant) == {[], [], []}
    end
  end

  describe "one walk proves one run" do
    test "a run in another locale is refused while one is open", ctx do
      begin!(ctx)
      assert {:error, error} = begin(ctx, locale: "fr")
      assert Exception.message(error) =~ "is still open"
    end

    test "the database keeps one open run per tenant, so racing begins cannot both open", ctx do
      seed = fn locale ->
        Ash.Seed.seed!(
          OperatedRun,
          %{
            journey: @id,
            locale: locale,
            version: ctx.ir["version"],
            declaration_hash: Ir.hash(ctx.ir),
            begun_at: DateTime.utc_now()
          },
          tenant: ctx.tenant
        )
      end

      seed.("en")
      assert_raise Ash.Error.Invalid, fn -> seed.("fr") end
    end
  end

  describe "the deployment's verdict, not the runner's" do
    test "a deactivation it sees with no review task fails the run and files a finding", ctx do
      # The offboarding pack is not published: deactivating opens no review task.
      run = begin!(ctx)
      walk!(ctx)

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, manifest(run), ctx)
      assert Enum.any?(reasons, &(&1 =~ "expects task Review"))
      {[], [], findings} = written!(ctx.tenant)
      assert ["CC6.2", "CC6.3"] == findings |> Enum.map(& &1.control_id) |> Enum.sort()
      assert Enum.all?(findings, &(&1.status == :noncompliant))
    end

    test "a pass after an earlier run the same day is a retry, and is not evidence", ctx do
      publish!(ctx)
      first = begin!(ctx)
      assert {:ok, %{outcome: :errored}} = finish(first, errored(first), ctx)

      run = begin!(ctx)
      walk!(ctx)

      assert {:ok, %{outcome: :refused, reasons: reasons}} = finish(run, manifest(run), ctx)
      assert Enum.any?(reasons, &(&1 =~ "only a first attempt is evidence"))
      assert written!(ctx.tenant) == {[], [], []}
    end

    test "a failure files its finding whatever attempt the runner says it was", ctx do
      run = begin!(ctx)
      failed = manifest(run, &%{failed(&1) | retries: 1})

      assert {:ok, %{outcome: :failed}} = finish(run, failed, ctx)
      {[], [], findings} = written!(ctx.tenant)
      assert length(findings) == 2
    end

    test "the leaver's next action is proven by the deployment turning them away", ctx do
      publish!(ctx)
      run = begin!(ctx)
      walk!(ctx, signed_out: false)

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, manifest(run), ctx)

      assert Enum.any?(
               reasons,
               &(&1 =~ "step their_next_action_signs_them_out" and
                   &1 =~ "was refused for an ended session")
             )

      assert {[], [], [_cc62, _cc63]} = written!(ctx.tenant)
    end

    test "a persona's first step is proven by its sign-in at a door", ctx do
      publish!(ctx)
      run = begin!(ctx)
      walk!(ctx, leaver_signed_in: false)

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, manifest(run), ctx)

      assert Enum.any?(
               reasons,
               &(&1 =~ "step leaver_is_signed_in" and &1 =~ "admitted at no sign-in door")
             )
    end

    test "a sign-in written after a later step's rows is out of the declared order", ctx do
      publish!(ctx)
      run = begin!(ctx)
      door!(fn -> AuthenticationAudit.admitted(:password, ctx.leaver.id) end)
      act!(ctx.leaver, :deactivate, ctx.admin)
      door!(fn -> AuthenticationAudit.admitted(:password, ctx.admin.id) end)
      door!(fn -> AuthenticationAudit.session_ended(ctx.leaver.id) end)

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, manifest(run), ctx)

      assert Enum.any?(
               reasons,
               &(&1 =~ "step find_the_person" and &1 =~ "out of the declared order")
             )
    end

    test "a walk that stopped, as the runner says, is errored and records nothing", ctx do
      publish!(ctx)
      run = begin!(ctx)
      door!(fn -> AuthenticationAudit.admitted(:password, ctx.leaver.id) end)

      assert {:ok, %{outcome: :errored}} = finish(run, errored(run), ctx)
      assert written!(ctx.tenant) == {[], [], []}
    end

    test "an errored run whose deactivation opened no review task is a failure", ctx do
      # The offboarding pack is not published, and the runner says it errored after the
      # deactivation: what the deployment recorded contradicts the journey all the same.
      run = begin!(ctx)
      walk!(ctx, signed_out: false)

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, errored(run), ctx)
      assert Enum.any?(reasons, &(&1 =~ "expects task Review"))
      assert {[], [], [_cc62, _cc63]} = written!(ctx.tenant)
    end

    test "a run left open past its window is closed by the next begin", ctx do
      run = begin!(ctx)
      late = DateTime.add(run.begun_at, -(OperatedRun.window_minutes() * 60 + 60), :second)
      Ash.Seed.update!(run, %{begun_at: late})

      assert {:ok, _next} = begin(ctx, locale: "fr")

      assert %{outcome: :errored, finished_at: %DateTime{}, reasons: [reason]} =
               Ash.get!(OperatedRun, run.id, tenant: ctx.tenant, authorize?: false)

      assert reason =~ "not finished inside its window"
    end
  end

  # A deployment runs its processes through Oban, as production does: the trigger sweep
  # starts the offboarding instance, and the job that advances it to its Review task runs
  # only once the start has committed. The suite runs the engine inline, so these tests put
  # it back on Oban (`oban_testing: nil`), where its jobs wait in the queue until a test
  # runs them.
  describe "a process the deployment advances asynchronously" do
    setup do
      inline = Application.get_env(:ash_bpmn, :oban_testing)
      settle = Application.get_env(:ash_enterprise, :operated_run_settle_ms)
      Application.put_env(:ash_bpmn, :oban_testing, nil)

      on_exit(fn ->
        Application.put_env(:ash_bpmn, :oban_testing, inline)
        restore_env(:operated_run_settle_ms, settle)
      end)

      waits = start_supervised!({Agent, fn -> [] end})
      handler = "operated-run-test-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler,
        [:ash_enterprise, :journeys, :process_task, :wait],
        fn _event, _measurements, metadata, _config ->
          Agent.update(waits, &[metadata | &1])
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      %{waits: waits}
    end

    defp settle_within!(ms), do: Application.put_env(:ash_enterprise, :operated_run_settle_ms, ms)

    defp waits(ctx), do: Agent.get(ctx.waits, &Enum.reverse/1)

    # The process engine's queued jobs not yet run, run as Oban would once their start
    # committed. Running one can queue the next.
    defp advance!(done) do
      for job <- all_enqueued(worker: AdvanceWorker),
          not MapSet.member?(Agent.get(done, & &1), job.id) do
        Agent.update(done, &MapSet.put(&1, job.id))
        perform_job(AdvanceWorker, job.args)
      end

      :ok
    end

    # The only process the tenant runs; its subject is the occurrence the recipe matched.
    defp offboarding_instance!(ctx) do
      [instance] = Ash.read!(Instance, authorize?: false, tenant: ctx.tenant)
      instance
    end

    test "the verdict waits for the review task to open, and the run passes", ctx do
      settle_within!(10_000)
      publish!(ctx)
      run = begin!(ctx)
      walk!(ctx)

      # While the deployment waits, its queue runs the advance, as Oban would.
      done = start_supervised!({Agent, fn -> MapSet.new() end}, id: :advanced)
      handler = "#{inspect(ctx.waits)}-advance"
      on_exit(fn -> :telemetry.detach(handler) end)

      :telemetry.attach(
        handler,
        [:ash_enterprise, :journeys, :process_task, :wait],
        fn _event, _measurements, _metadata, _config -> advance!(done) end,
        nil
      )

      assert {:ok, finished} = finish(run, manifest(run), ctx)
      assert finished.outcome == :passed, inspect(finished.reasons)

      assert [%{process: "accounts.offboard_leaver", task: "Review", reason: reason} | _rest] =
               waits(ctx)

      assert reason =~ "has not reached task Review"
      assert {[_cc62], [_cc63], []} = written!(ctx.tenant)
    end

    test "a task still not reached at the deadline fails the run, with its reason", ctx do
      settle_within!(300)
      publish!(ctx)
      run = begin!(ctx)
      walk!(ctx)

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, manifest(run), ctx)

      assert Enum.any?(
               reasons,
               &(&1 =~ "expects task Review of accounts.offboard_leaver" and
                   &1 =~ "is running and has not reached task Review")
             )

      assert waits(ctx) != []
      assert {[], [], [_cc62, _cc63]} = written!(ctx.tenant)
    end

    test "an instance that failed before the task fails the run without waiting", ctx do
      settle_within!(60_000)
      publish!(ctx)
      run = begin!(ctx)
      walk!(ctx)

      # The engine started the instance and then gave up on it: nothing will advance it.
      ProcessTasks.sweep!(ctx.tenant)
      Ash.Seed.update!(offboarding_instance!(ctx), %{status: :failed})

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, manifest(run), ctx)
      assert Enum.any?(reasons, &(&1 =~ "is failed and has not reached task Review"))
      assert waits(ctx) == []
    end

    test "no instance at the deadline is never a pass", ctx do
      # The offboarding pack is not published, so no instance ever starts.
      settle_within!(300)
      run = begin!(ctx)
      walk!(ctx)

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, manifest(run), ctx)
      assert Enum.any?(reasons, &(&1 =~ "no accounts.offboard_leaver instance is about"))
      assert waits(ctx) != []
    end
  end

  # A run's walk starts an offboarding instance, which opens a review task nobody is meant
  # to do (`AshEnterprise.Journeys.OperatedRun.Changes.CloseWalk`).
  describe "closing what the walk opened" do
    defp instances(tenant),
      do:
        Instance
        |> Ash.Query.sort(inserted_at: :asc)
        |> Ash.read!(authorize?: false, tenant: tenant)

    defp status_of(instance),
      do:
        Ash.get!(Instance, instance.id, authorize?: false, tenant: instance.organization_id).status

    defp cancelled_event(instance) do
      ProcessEvent
      |> Ash.Query.filter(instance_id == ^instance.id and kind == :instance_cancelled)
      |> Ash.read_one!(authorize?: false, tenant: instance.organization_id)
    end

    defp review_statuses(instance) do
      HumanTask
      |> Ash.Query.filter(instance_id == ^instance.id)
      |> Ash.read!(authorize?: false, tenant: instance.organization_id)
      |> Enum.map(& &1.status)
    end

    # The leaver as begin left them: a run activates the leaver a previous one deactivated.
    defp fresh(ctx), do: %{ctx | leaver: reload(ctx.leaver)}

    # Another person in the operated tenant's root business unit.
    defp member!(ctx) do
      root = DemoData.root_business_unit!(ctx.tenant, SystemActor.seed())

      "journeys-other-#{System.unique_integer([:positive])}@example.com"
      |> Seeder.provision_user!(Base.encode64(:crypto.strong_rand_bytes(18)))
      |> Ash.Changeset.for_update(
        :assign_to_business_unit,
        %{owning_business_unit_id: root.id},
        authorize?: false
      )
      |> Ash.update!()
    end

    test "a passed run cancels the instance its walk started, and stays a pass", ctx do
      publish!(ctx)
      run = begin!(ctx)
      walk!(ctx)

      assert {:ok, finished} = finish(run, manifest(run), ctx)
      assert finished.outcome == :passed, inspect(finished.reasons)
      assert finished.reasons == []
      assert {[_cc62], [_cc63], []} = written!(ctx.tenant)

      assert [instance] = instances(ctx.tenant)
      assert instance.status == :cancelled
      assert review_statuses(instance) == [:cancelled]

      admin = ctx.admin.id

      assert %{data: %{"cancelled_by_id" => ^admin, "reason" => reason}} =
               cancelled_event(instance)

      assert reason =~ run.id
    end

    test "a refused run and a failed run close their walks too", ctx do
      publish!(ctx)

      # Refused: finished after its window. The cron's sweep started the instance.
      refused = begin!(ctx)
      walk!(ctx)
      ProcessTasks.sweep!(ctx.tenant)
      late = DateTime.add(refused.begun_at, -(OperatedRun.window_minutes() * 60 + 60), :second)
      refused = Ash.Seed.update!(refused, %{begun_at: late})

      assert {:ok, %{outcome: :refused}} = finish(refused, manifest(refused), ctx)
      assert [first] = instances(ctx.tenant)
      assert first.status == :cancelled
      assert cancelled_event(first).data["reason"] =~ refused.id

      # Failed: the leaver's next request was never turned away.
      failed = begin!(ctx)
      walk!(fresh(ctx), signed_out: false)
      assert {:ok, %{outcome: :failed}} = finish(failed, manifest(failed), ctx)
      assert [again, second] = instances(ctx.tenant)
      assert again.id == first.id
      assert second.status == :cancelled
      assert cancelled_event(second).data["reason"] =~ failed.id
    end

    test "never cancels an instance its walk did not start", ctx do
      publish!(ctx)

      # Before the run: the same leaver's instance, as an earlier run leaves it.
      act!(ctx.leaver, :deactivate, ctx.admin)
      ProcessTasks.sweep!(ctx.tenant)
      assert [earlier] = instances(ctx.tenant)

      # In another tenant: an instance of the same process about the same account id.
      %{user: other_admin, organization: elsewhere} = DailyFixtures.tenant!()
      World.install_drafts!("offboarding", other_admin, elsewhere.id)

      [definition] =
        AshEnterprise.Bpmn.Definition
        |> Ash.Query.filter(key == "accounts.offboard_leaver")
        |> Ash.read!(authorize?: false, tenant: elsewhere.id)

      foreign =
        Ash.Seed.seed!(
          Instance,
          %{
            definition_id: definition.id,
            subject_type: "AshEnterprise.Accounts.User",
            subject_id: ctx.leaver.id,
            status: :running,
            organization_id: elsewhere.id
          },
          tenant: elsewhere.id
        )

      run = begin!(ctx)
      walk!(fresh(ctx))

      # During the run: another leaver, deactivated by the same administrator.
      other = member!(ctx)
      act!(other, :deactivate, ctx.admin)

      assert {:ok, finished} = finish(run, manifest(run), ctx)
      assert finished.outcome == :passed, inspect(finished.reasons)

      by_status = ctx.tenant |> instances() |> Enum.group_by(& &1.status, & &1.id)
      assert [walked] = by_status[:cancelled]
      assert cancelled_event(Ash.get!(Instance, walked, authorize?: false, tenant: ctx.tenant))

      assert walked != earlier.id
      assert status_of(earlier) == :running
      assert length(by_status[:running]) == 2
      assert status_of(foreign) == :running
    end

    test "a cancel refused leaves a passed run passed, with a reason, and is not evidence",
         ctx do
      publish!(ctx)
      run = begin!(ctx)
      walk!(ctx)

      # The administrator persona no longer holds the grant a cancel needs.
      AshEnterprise.Security.RolePrivilege
      |> Ash.Query.filter(
        role.name == "Administrator" and privilege.resource_name == ^inspect(Instance) and
          privilege.access_right == :write
      )
      |> Ash.read!(authorize?: false, tenant: ctx.tenant)
      |> Enum.each(&Ash.destroy!(&1, authorize?: false, tenant: ctx.tenant))

      assert {:ok, finished} = finish(run, manifest(run), ctx)
      assert finished.outcome == :passed
      assert [reason] = finished.reasons
      assert reason =~ "closing the walk" and reason =~ "was left running"
      assert reason =~ "may not cancel it"

      assert [instance] = instances(ctx.tenant)
      assert instance.status == :running

      # The evidence is the finish's, recorded before any cancel ran.
      assert {[cc62], [_cc63], []} = written!(ctx.tenant)
      refute cc62.content =~ "closing the walk"

      stored = Ash.get!(OperatedRun, run.id, tenant: ctx.tenant, authorize?: false)
      assert stored.outcome == :passed
      assert stored.reasons == [reason]
      assert stored.proof == finished.proof
    end

    test "missing or unknown bindings, or an unknown journey, cancel nothing", ctx do
      publish!(ctx)
      run = begin!(ctx)
      walk!(ctx)
      ProcessTasks.sweep!(ctx.tenant)
      assert [instance] = instances(ctx.tenant)

      finished = fn changes ->
        OperatedRun
        |> Ash.get!(run.id, tenant: ctx.tenant, authorize?: false)
        |> Ash.Seed.update!(
          Map.merge(%{finished_at: DateTime.utc_now(), outcome: :errored, reasons: []}, changes)
        )
      end

      for bindings <- [
            Map.delete(run.bindings, "leaver"),
            Map.put(run.bindings, "leaver", Ash.UUID.generate()),
            Map.put(run.bindings, "leaver", nil)
          ] do
        assert {:ok, closed} =
                 Compliance.close_operated_run_walk(finished.(%{bindings: bindings}), opts(ctx))

        assert [reason] = closed.reasons
        assert reason =~ "no accounts.offboard_leaver instance was cancelled"
        assert reason =~ "bound leaver to no account"
        assert status_of(instance) == :running
      end

      # A journey this deployment no longer runs: no administrator persona to close it as.
      assert {:error, error} =
               Compliance.close_operated_run_walk(
                 finished.(%{journey: "no_such_journey"}),
                 opts(ctx)
               )

      assert Exception.message(error) =~ "closed by the administrator persona"
      assert status_of(instance) == :running
    end

    test "an open run, or anyone but its administrator, closes nothing", ctx do
      publish!(ctx)
      run = begin!(ctx)
      walk!(ctx)
      ProcessTasks.sweep!(ctx.tenant)
      assert [instance] = instances(ctx.tenant)

      assert {:error, error} = Compliance.close_operated_run_walk(run, opts(ctx))
      assert Exception.message(error) =~ "is still open"

      run = Ash.Seed.update!(run, %{finished_at: DateTime.utc_now(), outcome: :errored})
      assert {:error, _error} = Compliance.close_operated_run_walk(run, opts(ctx, ctx.leaver))
      assert status_of(instance) == :running

      assert {:ok, %{reasons: []}} = Compliance.close_operated_run_walk(run, opts(ctx))
      assert status_of(instance) == :cancelled
    end

    test "a later run's instance is not an earlier run's", ctx do
      publish!(ctx)
      earlier = begin!(ctx)
      walk!(ctx)
      ProcessTasks.sweep!(ctx.tenant)
      earlier = Ash.Seed.update!(earlier, %{finished_at: DateTime.utc_now(), outcome: :errored})

      _later = begin!(ctx)
      walk!(fresh(ctx))
      ProcessTasks.sweep!(ctx.tenant)
      assert [first, second] = instances(ctx.tenant)

      assert {:ok, %{reasons: []}} = Compliance.close_operated_run_walk(earlier, opts(ctx))
      assert status_of(first) == :cancelled
      assert status_of(second) == :running
    end

    test "closing a finished run's walk again never cancels an instance started after it finished",
         ctx do
      publish!(ctx)
      run = begin!(ctx)
      walk!(ctx)
      assert {:ok, %{outcome: :passed} = finished} = finish(run, manifest(run), ctx)
      assert [walked] = instances(ctx.tenant)
      assert walked.status == :cancelled

      # After the finish, and with no later run begun, the same leaver is offboarded again:
      # not by this run's walk.
      act!(reload(ctx.leaver), :activate, ctx.admin)
      act!(reload(ctx.leaver), :deactivate, ctx.admin)
      ProcessTasks.sweep!(ctx.tenant)
      assert [_walked, afterwards] = instances(ctx.tenant)
      assert afterwards.status == :running

      assert {:ok, _closed} = Compliance.close_operated_run_walk(finished, opts(ctx))
      assert status_of(afterwards) == :running
    end
  end

  # The P5 exit review's evidence lens: each is an attempt to record what this deployment
  # did not see, and each must be refused.
  describe "attempts to record what the deployment did not see" do
    defp sandbox_manifest! do
      Path.join(Application.app_dir(:ash_enterprise), "priv/journeys/en/#{@id}/manifest.json")
      |> File.read!()
      |> Jason.decode!()
    end

    defp artifacts(ctx) do
      {cc62, cc63, _findings} = written!(ctx.tenant)
      {length(cc62), length(cc63)}
    end

    test "a sandbox run's manifest relabelled operated is never a pass", ctx do
      publish!(ctx)

      # As recorded: a test run.
      run = begin!(ctx)
      walk!(ctx)
      sandbox = sandbox_manifest!()

      assert {:ok, %{outcome: :refused, reasons: reasons}} =
               finish(run, Map.put(sandbox, "commit", run.commit), ctx)

      assert Enum.any?(reasons, &(&1 =~ "not an operated one"))

      # Relabelled operated, figures and all.
      run = begin!(ctx)
      walk!(fresh(ctx))

      relabelled =
        sandbox
        |> Map.merge(%{"environment" => "operated", "commit" => run.commit})

      assert {:ok, %{outcome: :refused, reasons: reasons}} = finish(run, relabelled, ctx)
      assert Enum.any?(reasons, &(&1 =~ "the manifest does not read"))

      # Relabelled and made to read as an operated run, its own correlation ids and span ids
      # kept, and not walked here.
      run = begin!(ctx)
      {:ok, approved} = Manifest.from_json(sandbox)
      now = DateTime.utc_now()

      kept =
        %{
          approved
          | environment: :operated,
            run_id: "operated-#{System.unique_integer([:positive])}",
            commit: run.commit,
            capture: nil,
            tree: nil,
            stack: nil,
            started_at: now,
            finished_at: now,
            steps:
              Enum.map(
                approved.steps,
                &%{
                  &1
                  | figures: [],
                    cursor: nil,
                    snapshot: nil,
                    interactions: nil,
                    expectations: nil,
                    audit: nil
                }
              )
        }
        |> Manifest.encode()
        |> Jason.decode!()

      assert {:ok, read} = Manifest.from_json(kept)
      assert Enum.any?(read.steps, &(&1.correlation_id != nil))

      assert {:ok, %{outcome: :failed}} = finish(run, kept, ctx)
      assert artifacts(ctx) == {0, 0}

      # Straight to the sink, with no deployment's proof.
      assert {:error, {:not_evidence, reasons}} =
               EvidenceSink.record(read, ctx.ir, organization_id: ctx.tenant)

      assert Enum.any?(reasons, &(&1 =~ "proof" or &1 =~ "deployment"))
      assert artifacts(ctx) == {0, 0}
    end

    test "a finish replayed into a later run proves nothing there", ctx do
      publish!(ctx)
      first = begin!(ctx)
      walk!(ctx)
      replayed = manifest(first)
      assert {:ok, %{outcome: :passed} = finished} = finish(first, replayed, ctx)
      assert artifacts(ctx) == {1, 1}

      # Yesterday's run, so the later one is a first attempt.
      yesterday = DateTime.add(finished.begun_at, -1, :day)
      Ash.Seed.update!(finished, %{begun_at: yesterday, finished_at: yesterday})

      # Not walked again: the first run's rows are outside the later run's window.
      later = begin!(ctx)
      assert {:ok, %{outcome: outcome}} = finish(later, replayed, ctx)
      refute outcome == :passed
      assert artifacts(ctx) == {1, 1}

      # Walked again, with the same manifest: a run counts once.
      Ash.Seed.update!(
        Ash.get!(OperatedRun, later.id, tenant: ctx.tenant, authorize?: false),
        %{begun_at: yesterday, finished_at: yesterday}
      )

      again = begin!(ctx)
      walk!(fresh(ctx))

      assert {:ok, %{outcome: :refused, reasons: reasons}} =
               finish(again, %{replayed | "commit" => again.commit}, ctx)

      assert Enum.any?(reasons, &(&1 =~ "already recorded"))
      assert artifacts(ctx) == {1, 1}
    end

    test "the operated persona reaches no run through another tenant", ctx do
      %{organization: elsewhere} = DailyFixtures.tenant!()
      publish!(ctx)
      run = begin!(ctx)
      walk!(ctx)

      through_elsewhere = [actor: ctx.admin, tenant: elsewhere.id]

      assert {:error, _error} =
               Compliance.finish_operated_run(run, manifest(run), through_elsewhere)

      assert {:error, _error} = Compliance.close_operated_run_walk(run, through_elsewhere)

      stored = Ash.get!(OperatedRun, run.id, tenant: ctx.tenant, authorize?: false)
      assert stored.finished_at == nil
      assert artifacts(ctx) == {0, 0}
    end

    test "a step proven by a row written before the step it follows is out of order", ctx do
      publish!(ctx)
      run = begin!(ctx)

      # The leaver is turned away before the administrator deactivates them: the row that
      # proves the last step comes before the row of the step it follows.
      door!(fn -> AuthenticationAudit.admitted(:password, ctx.admin.id) end)
      door!(fn -> AuthenticationAudit.admitted(:password, ctx.leaver.id) end)
      door!(fn -> AuthenticationAudit.session_ended(ctx.leaver.id) end)
      act!(ctx.leaver, :deactivate, ctx.admin)

      assert {:ok, %{outcome: :failed, reasons: reasons}} = finish(run, manifest(run), ctx)
      assert Enum.any?(reasons, &(&1 =~ "out of the declared order"))
      assert artifacts(ctx) == {0, 0}
    end
  end

  describe "who may" do
    test "the administrator persona acts in its own tenant only", ctx do
      %{user: other_admin, organization: elsewhere} = DailyFixtures.tenant!()
      run = begin!(ctx)

      # Its own runs, in its own tenant.
      assert [%{id: id}] = Ash.read!(OperatedRun, actor: ctx.admin, tenant: ctx.tenant)
      assert id == run.id

      # Nothing in another tenant, and no run of this one reached through it.
      assert Ash.read!(OperatedRun, actor: ctx.admin, tenant: elsewhere.id) == []

      assert {:error, _error} =
               Compliance.get_operated_run(run.id, actor: ctx.admin, tenant: elsewhere.id)

      # Another tenant's administrator reaches no run here, and finishes none.
      assert {:error, _error} =
               Compliance.get_operated_run(run.id, actor: other_admin, tenant: ctx.tenant)

      assert {:error, _error} = finish(run, manifest(run), ctx, other_admin)
      assert {:error, _error} = finish(run, manifest(run), ctx, ctx.leaver)

      assert Ash.get!(OperatedRun, run.id, tenant: ctx.tenant, authorize?: false).finished_at ==
               nil
    end
  end

  describe "preparing the tenant" do
    test "twice changes nothing the second time, and touches no other tenant", ctx do
      %{organization: elsewhere} = DailyFixtures.tenant!()

      other = fn ->
        {audit_rows(elsewhere.id),
         User
         |> Ash.Query.sort(:id)
         |> Ash.read!(authorize?: false)
         |> Enum.reject(&(&1.id in [ctx.admin.id, ctx.leaver.id]))
         |> Enum.map(&{&1.id, &1.lifecycle_status, &1.owning_business_unit_id})}
      end

      before = {other.(), all_audit_rows(), File.read!(ctx.path), File.stat!(ctx.path)}

      assert %{changed: []} = OperatedTenant.prepare!(ctx.path)

      # No row written anywhere, no person changed, the file not rewritten.
      assert {other.(), all_audit_rows(), File.read!(ctx.path), File.stat!(ctx.path)} == before

      assert File.stat!(ctx.path).mode |> Bitwise.band(0o777) == 0o600

      # Nor once the tenant's administrator has published the drafts.
      publish!(ctx)
      published = all_audit_rows()
      assert %{changed: []} = OperatedTenant.prepare!(ctx.path)
      assert all_audit_rows() == published
    end

    test "the credentials file holds the key and every persona, and the key signs in", ctx do
      credentials = ctx.path |> File.read!() |> Jason.decode!()

      assert %{"key" => key, "personas" => %{"admin" => admin, "leaver" => leaver}} = credentials
      assert admin["email"] == OperatedTenant.email("admin")
      assert leaver["email"] == OperatedTenant.email("dana")

      assert {:ok, [%{id: id}]} =
               User
               |> Ash.Query.for_read(:sign_in_with_api_key, %{api_key: key})
               |> Ash.read(authorize?: false)

      assert id == ctx.admin.id
    end

    test "a tenant that exists without its file is refused", %{tmp_dir: dir} do
      assert_raise ArgumentError, ~r/restore it/, fn ->
        OperatedTenant.prepare!(Path.join(dir, "elsewhere.json"))
      end
    end
  end
end

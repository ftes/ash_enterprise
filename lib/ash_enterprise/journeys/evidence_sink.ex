defmodule AshEnterprise.Journeys.EvidenceSink do
  @moduledoc """
  Records a journey run as compliance evidence (`AshJourneys.EvidenceSink`), on the
  `AshEnterprise.Audit.ChainVerifyWorker` template: evidence for each control the
  journey's `metadata` names when the run passed, a `:noncompliant` finding for each when
  it failed.

      EvidenceSink.record(manifest, ir, organization_id: org)

  ## What a run must be to count

  Only a run that proves the journey as it is declared and approved writes anything. A
  run writes nothing, and `record/3` returns `{:error, {:not_evidence, reasons}}`, when

    * it was retried: its `retries` is 1 or more, or a step took more than one attempt
      (flaky). The runner counts a CI re-run (`JOURNEYS_RUN_ATTEMPT`) and a second run at
      the same commit as retries (`AshBrowserTests.Journeys.Candidates`); a second claim
      of one journey in the same VM is an independent first attempt, and counts. An
      `:operated` run's deployment counts its retries itself
      (`AshEnterprise.Journeys.OperatedRun`), and an `:operated` failure files its finding
      whatever attempt it was: it is the deployment's verdict;
    * it errored: it never reached a verdict;
    * it says passed but did not measure the journey as declared
      (`AshJourneys.Approval.steps_problems/4`): a declared step not recorded, or out
      of order, run as another persona, with no cursor window, or with no correlation
      id and span ids where it expects a trace; for a run that is not `:operated`, a
      declared figure not captured, unsettled or unmeasured, from what the manifest
      records (the sink reads no files);
    * it says it was `:operated` and passed, and carries no `:proof`: an operated run is
      proven by the deployment it ran against, from what that deployment recorded
      (`AshEnterprise.Journeys.OperatedRun`), never by what its runner reports. With a
      proof, a step that expects a trace is measured by the proof's entry for it, no step
      is asked for a cursor window, and the run must carry the deployment's clock. A proof
      for a run that is not `:operated` is refused;
    * it passed, and is already recorded: a run counts once. Its run id, journey and
      locale are those of an artifact this producer already recorded for one of the
      journey's controls, hot or archived, so recording it again (later, or relabelled)
      never makes a control fresh;
    * it is stale or from another build: `AshJourneys.Lock.verify/6` refuses the journey's
      approved run (none approved, a newer declaration than the approved one, a lock whose
      pin moved), or the run itself proves another declaration or version than the
      approved one, or ran on another browser build than the lock pins;
    * its manifest does not read back (`AshJourneys.Manifest.decode/1`), including an
      `:operated` run that recorded figures: an operated run records the manifest and
      never figures;
    * it says it was `:operated` in an audited deployment, but it is a run the lock
      approved (a sandbox run), or it ran at another commit than this deployment
      names with `DEPLOYMENT_COMMIT` (`config :ash_enterprise, :deployment_commit`),
      or this deployment names none: the claim is not tied to where it ran;
    * the journey names no controls.

  ## What it writes

  A pass writes one artifact per control with `AshCompliance.Ownership.Evidence.record/4`:
  the manifest's own bytes (JSON, never a figure), method `:test`, producer
  `"journey:<id>"` (`producer/1`), subject `{"journey", "<id>/<locale>"}`, and the class of
  the environment it ran in (`environment_class/2`). It also resolves the finding an
  earlier failure in that class of environment filed.

  A failure files a finding for each control, status `:noncompliant` and severity `:high`,
  at the grain `{organization, control, "journey", "<id>/<locale>/<class>"}`, naming the
  step that failed, with `producer` `"journey:<id>"`, and a pass resolves it, both through
  `AshCompliance.Evidence.Failure` (`open/2`, `resolve/2`). Production and non-production
  failures are separate findings, so a test run that passes never closes what a
  production run found. While any such finding is open, the freshness sweep counts none
  of the journey's evidence for the control (`AshCompliance.Ownership.Freshness`): an
  earlier pass never outlives a newer failure.

  An artifact is dated when it is recorded (`:now`). An operated run is recorded by its
  deployment when the run finishes, so its evidence is dated at the deployment's finish
  time, and its manifest carries the deployment's begin and finish times.

  ## The environment class

  The manifest's environment (`:test`, `:staging` or `:operated`) is the run's; the
  evidence records it in `AshCompliance.Boundary`'s classes, which the freshness sweep
  reads. Only an `:operated` run in an audited deployment
  (`AshEnterprise.Security.AuditedDeployment`) is `:production`; every other run is
  `:non_production`, recorded and never counted toward freshness. A run in the seeded
  world proves the code, not that the control operates. An `:operated` run in an audited
  deployment must also be tied to it (see above), or it is refused.

  Options: `:organization_id` (required: the tenant the run ran in, which the manifest
  does not record), `:now`, and `:proof` (an operated run's `[{step, correlation_id}]`, as
  `AshEnterprise.Journeys.OperatedProof` finds it).
  """

  @behaviour AshJourneys.EvidenceSink

  require Logger

  alias AshCompliance.Evidence.Failure
  alias AshCompliance.Ownership.Evidence
  alias AshJourneys.{Approval, Ir, Lock, Manifest}

  @subject_type "journey"
  @failed_gap "journey_failed"

  @doc "The producer name a journey's artifacts carry, as `docs/controls.json` spells it."
  @spec producer(String.t()) :: String.t()
  def producer(journey_id), do: "journey:" <> journey_id

  @doc "The subject type of a journey's artifacts and findings."
  def subject_type, do: @subject_type

  @doc """
  The `AshCompliance.Boundary` class of the environment a run with manifest environment
  `environment` ran in, in a deployment of `deployment_class`
  (`config :ash_enterprise, :deployment_class`).
  """
  @spec environment_class(Manifest.environment(), :audited | nil) ::
          :production | :non_production
  def environment_class(:operated, :audited), do: :production
  def environment_class(_environment, _deployment_class), do: :non_production

  @impl AshJourneys.EvidenceSink
  def record(manifest, ir, opts) do
    organization_id = Keyword.fetch!(opts, :organization_id)
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    with {:ok, manifest, bytes} <- read_back(manifest),
         {:ok, controls} <- controls(ir),
         deployment = Application.get_env(:ash_enterprise, :deployment_class),
         class = environment_class(manifest.environment, deployment),
         [] <- refusals(manifest, ir, class, Keyword.fetch(opts, :proof)),
         [] <- recorded(manifest, organization_id, controls) do
      run = %{
        org: organization_id,
        manifest: manifest,
        bytes: bytes,
        class: class,
        controls: controls,
        now: now
      }

      case manifest.status do
        :passed -> each_control(run, &pass/2)
        :failed -> each_control(run, &fail/2)
      end
    else
      {:error, _reason} = error -> error
      reasons when is_list(reasons) -> not_evidence(reasons)
    end
  end

  # The manifest as it reads back from its own bytes: the bytes are what is recorded, and
  # reading them applies every check of the format (an operated run with figures, an
  # unknown field, a malformed step).
  defp read_back(%Manifest{} = manifest) do
    bytes = Manifest.encode(manifest)

    case Manifest.decode(bytes) do
      {:ok, read} -> {:ok, read, bytes}
      {:error, problems} -> not_evidence(problems)
    end
  end

  defp read_back(other),
    do: not_evidence(["expected an AshJourneys.Manifest, got #{inspect(other)}"])

  defp not_evidence(reasons) do
    Logger.info("A journey run was not recorded as evidence: #{Enum.join(reasons, "; ")}")
    {:error, {:not_evidence, reasons}}
  end

  defp refusals(manifest, ir, class, proof) do
    case identity(manifest, ir) do
      [] ->
        # Measurement is asked of a run that passed on its first attempt; anything else is
        # already refused, for that.
        case attempts(manifest) ++ verdict(manifest) do
          [] -> measured(manifest, ir, proof) ++ current(manifest, ir, class)
          refused -> refused ++ current(manifest, ir, class)
        end

      mismatched ->
        mismatched
    end
  end

  defp identity(manifest, ir) do
    [
      manifest.journey != ir["id"] &&
        "the run is of journey #{manifest.journey}, not #{ir["id"]}",
      manifest.locale not in ir["locales"] &&
        "the journey is not declared in locale #{manifest.locale}"
    ]
    |> Enum.filter(&is_binary/1)
  end

  # An operated run's failure is its deployment's verdict (`OperatedRun`), and files its
  # finding whatever attempt it was.
  defp attempts(%Manifest{environment: :operated, status: :failed}), do: []

  defp attempts(manifest) do
    flaky = for step <- manifest.steps, step.attempts > 1, do: step.name

    [
      manifest.retries > 0 &&
        "the run needed #{manifest.retries} retr#{if manifest.retries == 1, do: "y", else: "ies"}; " <>
          "only a first attempt is evidence",
      flaky != [] &&
        "step(s) #{Enum.join(flaky, ", ")} took more than one attempt (flaky); " <>
          "only a first attempt is evidence"
    ]
    |> Enum.filter(&is_binary/1)
  end

  defp verdict(%Manifest{status: :errored}),
    do: ["the run errored, so it reached no verdict"]

  defp verdict(%Manifest{status: :passed, steps: steps}) do
    case for step <- steps, step.status != :passed, do: step.name do
      [] -> []
      steps -> ["the run says passed, but step(s) #{Enum.join(steps, ", ")} did not pass"]
    end
  end

  defp verdict(%Manifest{status: :failed}), do: []

  # A pass must have measured every declared step, as approval requires. An operated run
  # records no figures, so its figures are not asked for, and its steps are proven by the
  # deployment it ran against (`AshEnterprise.Journeys.OperatedRun`), never by what the
  # runner reported. A failure files its finding whatever it measured.
  defp measured(%Manifest{status: :passed, environment: :operated} = manifest, ir, {:ok, proof}),
    do: problems(Approval.steps_problems(manifest, ir, :none, proof: proof))

  defp measured(%Manifest{status: :passed, environment: :operated}, _ir, :error),
    do: [
      "an operated run is proven by the deployment it ran against, from what that " <>
        "deployment recorded, and this one carries no proof"
    ]

  defp measured(%Manifest{status: :passed} = manifest, ir, :error),
    do: problems(Approval.steps_problems(manifest, ir, :recorded))

  defp measured(%Manifest{status: :passed}, _ir, {:ok, _proof}),
    do: ["a proof is taken only for an operated run"]

  defp measured(_manifest, _ir, _proof), do: []

  defp problems([]), do: []

  defp problems(problems),
    do: ["the run did not measure the journey as declared: " <> Enum.join(problems, "; ")]

  # A pass counts once: its run id, journey and locale must not be those of an artifact
  # this producer already recorded for any of the journey's controls, hot or archived.
  defp recorded(%Manifest{status: :passed} = manifest, org, controls) do
    collector = producer(manifest.journey)

    Enum.flat_map(controls, fn control ->
      case Evidence.for_control(org, control, authorize?: false) do
        {:ok, artifacts} ->
          recorded_for(control, artifacts, collector, manifest)

        {:error, error} ->
          ["the evidence recorded for #{control} could not be read: #{inspect(error)}"]
      end
    end)
  end

  defp recorded(_manifest, _org, _controls), do: []

  defp recorded_for(control, artifacts, collector, manifest) do
    if Enum.any?(artifacts, &(&1.collector == collector and same_run?(&1, manifest))),
      do: ["run #{manifest.run_id} is already recorded for #{control}; a run counts once"],
      else: []
  end

  defp same_run?(artifact, manifest) do
    case Jason.decode(artifact.content || "") do
      {:ok, %{"run_id" => run, "journey" => journey, "locale" => locale}} ->
        {run, journey, locale} == {manifest.run_id, manifest.journey, manifest.locale}

      _other ->
        false
    end
  end

  # The journey's approved run must still prove it (`Lock.verify/6`), and this run must be
  # of the declaration and the browser build that approval is of. A production claim must
  # be tied to this deployment.
  defp current(manifest, ir, class) do
    root = Application.app_dir(:ash_enterprise)
    journey = %{ir: ir, hash: Ir.hash(ir)}

    with {:ok, lock} <- Lock.read(root),
         {:ok, entry, _approved} <-
           Lock.verify(root, lock, ir["id"], journey, manifest.locale, texts: false) do
      [
        manifest.declaration_hash != entry.hash &&
          "the run proves declaration #{short(manifest.declaration_hash)}, but the approved " <>
            "one is #{short(entry.hash)}: the run is stale",
        manifest.version != ir["version"] &&
          "the run is of version #{manifest.version}, but the journey is at #{ir["version"]}",
        Approval.build(manifest) != entry.browser &&
          "the run is from #{Approval.describe(Approval.build(manifest))}, but the lock pins " <>
            "#{Approval.describe(entry.browser)}"
      ]
      |> Enum.filter(&is_binary/1)
      |> Kernel.++(if class == :production, do: deployed(manifest, lock), else: [])
    else
      {:error, _refusal, reasons} -> Enum.map(reasons, &("the approved run: " <> &1))
      {:error, problems} -> Enum.map(problems, &("the lock: " <> &1))
    end
  end

  # An operated run is production evidence only when it ran here: not a run the lock
  # approved (those ran in the seeded world), and at the commit this deployment runs.
  defp deployed(manifest, lock) do
    approved = for {_id, locales} <- lock.journeys, {_locale, entry} <- locales, do: entry.run

    [
      manifest.run_id in approved &&
        "run #{manifest.run_id} is a run the lock approved, in the seeded world; it is not an " <>
          "operated run",
      deployed_problem(manifest.commit, Application.get_env(:ash_enterprise, :deployment_commit))
    ]
    |> Enum.filter(&is_binary/1)
  end

  defp deployed_problem(_commit, deployed) when deployed in [nil, ""],
    do:
      "this deployment names no commit (DEPLOYMENT_COMMIT), so an operated run cannot be " <>
        "tied to it"

  defp deployed_problem(commit, commit), do: nil

  defp deployed_problem(commit, deployed),
    do: "the run is of commit #{short(commit)}, but this deployment runs #{short(deployed)}"

  defp controls(ir) do
    case get_in(ir, ["metadata", "controls"]) do
      [_ | _] = controls ->
        if Enum.all?(controls, &(is_binary(&1) and String.trim(&1) != "")),
          do: {:ok, controls},
          else: not_evidence(["the journey's controls are not all ids: #{inspect(controls)}"])

      _none ->
        not_evidence(["the journey names no controls in its metadata"])
    end
  end

  defp each_control(run, fun), do: all_ok(run.controls, &fun.(run, &1))

  # Applies `fun` to each item until one returns an error, which is returned.
  defp all_ok(items, fun) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case fun.(item) do
        :ok -> {:cont, :ok}
        {:error, _error} = error -> {:halt, error}
      end
    end)
  end

  defp pass(run, control) do
    with {:ok, _artifact} <-
           Evidence.record(run.org, control, run.bytes,
             producer: producer(run.manifest.journey),
             media_type: "application/json",
             method: :test,
             subject_type: @subject_type,
             subject_id: "#{run.manifest.journey}/#{run.manifest.locale}",
             environment_class: run.class,
             now: run.now,
             # Trusted machinery: the run's own verdict, recorded as ChainVerifyWorker does.
             authorize?: false
           ) do
      resolve(run, control)
    end
  end

  # Trusted machinery, as ChainVerifyWorker files its finding: the run's own verdict.
  defp fail(run, control) do
    run
    |> grain(control)
    |> Failure.open(
      producer: producer(run.manifest.journey),
      gap: @failed_gap,
      explanation: failure(run),
      now: run.now
    )
    |> ok()
  end

  defp failure(%{manifest: manifest, class: class}) do
    step = Enum.find(manifest.steps, &(&1.status == :failed))
    where = if step, do: " at step #{step.name}#{if step.error, do: ": " <> step.error}", else: ""

    "Journey #{manifest.journey} (#{manifest.locale}) failed#{where} " <>
      "(run #{manifest.run_id}, commit #{manifest.commit}, #{manifest.environment} " <>
      "environment, #{class})."
  end

  # A pass closes the finding a failure in the same class of environment filed. The
  # finding keeps its status; resolved_at says when the journey passed again.
  defp resolve(run, control) do
    run
    |> grain(control)
    |> Failure.resolve(
      explanation: "The journey passed again (run #{run.manifest.run_id}).",
      now: run.now
    )
    |> ok()
  end

  defp grain(run, control) do
    %{
      organization_id: run.org,
      control_id: control,
      subject_type: @subject_type,
      subject_id: "#{run.manifest.journey}/#{run.manifest.locale}/#{run.class}"
    }
  end

  defp ok({:ok, _finding}), do: :ok
  defp ok({:error, _error} = error), do: error

  defp short(hash) when is_binary(hash), do: binary_part(hash, 0, min(12, byte_size(hash)))
end

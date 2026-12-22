defmodule AshEnterprise.Journeys.OperatedRun do
  @moduledoc """
  One operated run of a journey: a runner walking it against this deployment, begun and
  finished here, and proven and dated by this deployment, never by what the runner reports
  (ADR 0086, amendment of 2026-12-02).

  ## Begin

  `begin` (`journey`, `locale`, `version`, `declaration_hash`) opens a run in the operated
  tenant (`AshEnterprise.Journeys.OperatedTenant`), as that tenant's administrator persona
  (the runner's API key). It records this deployment's clock (`begun_at`), the commit it runs
  (`DEPLOYMENT_COMMIT`), and the account of each persona and binding of the journey's world.
  It is refused, naming why, when

    * this deployment names no commit;
    * the tenant is not the operated tenant, or the actor is not its administrator persona;
    * the journey is not one this deployment runs operated (configured, and naming
      controls), is not declared in the locale, or is another version or declaration than the
      one this deployment runs;
    * a binding has no prepared account;
    * any run is still open in the tenant (begun inside the window, not finished), in
      whatever journey or locale: every run acts on the tenant's same accounts, so two
      open runs could both be proven by one walk. The table keeps at most one open run per
      tenant (identity `one_open_run`), so two begins racing each other cannot both open.

  A run left open after its window is closed first (`expire`: outcome `:errored`, finished
  at that begin). A member bound by the world who is inactive (the leaver a previous run
  deactivated) is activated again, as the administrator persona, so every run starts from
  the same people. `begun_at` is taken after that.

  ## Finish

  `finish` (`manifest`, as `AshJourneys.Manifest.to_json/1` writes it) closes the run once
  and records its `outcome`. The verdict is this deployment's: it proves every step from
  what it recorded (`AshEnterprise.Journeys.OperatedProof`), and the runner's own verdict
  only ever adds a failure.

    * `:refused`, with `reasons`, when the run is not evidence: finished after the window
      (`window_minutes/0` from begin), a manifest that does not read or is not of this run's
      journey, locale, version and declaration, not `:operated`, or of another commit than
      this deployment runs; a journey this deployment cannot prove (`:unprovable`); or a
      run the evidence sink refuses, such as a pass that is not the run's first attempt;
    * `:failed`, with a `:noncompliant` finding for each control the journey names, when
      what this deployment recorded contradicts the journey (another actor's rows, a task
      or record not as expected after the step that should cause it), whatever the runner
      says; when it misses part of the journey and the runner does not say it errored; or
      when the runner says it failed;
    * `:errored`, when the runner says the run errored and nothing this deployment
      recorded contradicts the journey: the walk stopped, and nothing is recorded;
    * `:passed`, when this deployment proves every step and the runner says it passed:
      evidence for each control, recorded by `AshEnterprise.Journeys.EvidenceSink`.

  A deployment advances its processes through Oban, after their start commits, so before
  proving anything the finish lets them get where they are going, outside its transaction:
  it runs the tenant's trigger sweep and waits, at most `settle_ms/0`, while a process task
  the journey expects is still on its way (no instance yet, or a running one that has not
  reached the task; `AshEnterprise.Journeys.ProcessTasks.await/4`). It waits for nothing
  else: a task found, or an instance that stopped before it, is judged at once. What is
  still not there at the deadline fails the run as it would have without the wait.

  A run is a first attempt only when no other run of the same journey and locale began
  earlier the same day (UTC) on this deployment's clock: the manifest's `retries` is at
  least that count, whatever the runner says, so a pass after an errored or failed run the
  same day is not evidence. A failure files its finding whatever attempt it was.

  The manifest the sink records is the runner's, with what this deployment found in place of
  what a runner cannot know: `started_at` and `finished_at` are `begun_at` and this
  deployment's clock at finish; each step that acts carries the correlation id of its audit
  rows, and each step that expects a task carries the task as found. The evidence is dated at
  finish. A second finish is refused and writes nothing, as is a finish by anyone but the
  administrator persona.

  ## Closing what the walk opened

  A walk starts real work here: deactivating the leaver starts an offboarding process, which
  opens a review task for an administrator. Nobody is meant to do that review, and each run
  starts its own, so a finish that closes the run then closes what its walk opened
  (`close_walk`, `AshEnterprise.Journeys.OperatedRun.Changes.CloseWalk`), whatever the
  outcome: a passed, failed, errored or refused run alike. It runs after the finish has
  committed, as the same administrator persona, and cancels only the running instances of a
  process the journey expects a task of, about the record the run bound as that task's
  subject, started inside the run. A cancel that fails adds a reason to the run and changes
  nothing else: the outcome, the proof and the evidence are the finish's, recorded before
  any cancel ran.

  The cleanup is the runner's, not a declared step of the journey. The journey says what a
  person does to offboard someone; an administrator who cancelled the review they had just
  caused would not be offboarding anyone. A declared step would also change the journey's IR
  and so its approved hash, and could not be proven the way the other steps are (a cancel
  is engine work, not a row action of a surface). See the change's moduledoc.

  ## Who may

  `begin`, `finish` and `close_walk` are a person's acts (`human_only`), on the ordinary grants of this
  resource, which the operated tenant's Administrator role holds; and the checks above keep
  them to the operated tenant's administrator persona. Organization-owned, with no lifecycle:
  a run is begun and finished, never deactivated. `optimistic_lock?` so two finishes of one
  run cannot both write.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Compliance,
    ownership: :organization_owned,
    lifecycle?: false,
    optimistic_lock?: true,
    human_only: [:begin, :finish, :close_walk]

  @window_minutes 30

  @doc "How long after its begin a run may be finished, in minutes."
  @spec window_minutes() :: pos_integer()
  def window_minutes, do: @window_minutes

  @doc """
  How long a finish waits, at most, for the process tasks its journey expects to get where
  they are going, in milliseconds: `config :ash_enterprise, :operated_run_settle_ms`,
  30 seconds by default.
  """
  @spec settle_ms() :: non_neg_integer()
  def settle_ms, do: Application.get_env(:ash_enterprise, :operated_run_settle_ms, 30_000)

  @doc """
  The account id of `run`'s administrator persona: the binding the journey's world binds as
  `:tenant_admin`. `nil` when the journey is no longer one this deployment runs operated.
  """
  @spec administrator(map()) :: Ash.UUID.t() | nil
  def administrator(run) do
    case Map.fetch(AshEnterprise.Journeys.OperatedTenant.journeys(), run.journey) do
      {:ok, %{ir: ir}} ->
        Map.get(run.bindings || %{}, AshEnterprise.Journeys.OperatedTenant.admin_binding(ir))

      :error ->
        nil
    end
  end

  postgres do
    table "journey_operated_runs"
    repo AshEnterprise.Repo

    identity_wheres_to_sql one_open_run: "finished_at IS NULL"
  end

  attributes do
    uuid_primary_key :id

    attribute :journey, :string do
      allow_nil? false
      public? true
    end

    attribute :locale, :string do
      allow_nil? false
      public? true
    end

    attribute :version, :integer do
      allow_nil? false
      public? true
    end

    attribute :declaration_hash, :string do
      allow_nil? false
      public? true
    end

    attribute :commit, :string do
      public? true
      description "The commit this deployment ran when the run began (DEPLOYMENT_COMMIT)."
    end

    attribute :begun_at, :utc_datetime_usec do
      public? true
      description "This deployment's clock when the run began."
    end

    attribute :finished_at, :utc_datetime_usec do
      public? true
      description "This deployment's clock when the run finished. Nil while it is open."
    end

    attribute :personas, :map do
      public? true
      default %{}
      description "The account of each persona of the journey, by persona name."
    end

    attribute :bindings, :map do
      public? true
      default %{}
      description "The record each binding of the journey's world names, by binding."
    end

    attribute :run_id, :string do
      public? true
      description "The run id the finished manifest records."
    end

    attribute :outcome, :atom do
      public? true
      constraints one_of: [:passed, :failed, :errored, :refused]
      description "How the run finished. Nil while it is open."
    end

    attribute :reasons, {:array, :string} do
      public? true
      default []
      description "Why a run was refused or failed, or how it errored."
    end

    attribute :proof, :map do
      public? true
      default %{}
      description "The correlation id of each step's audit rows, by step."
    end
  end

  identities do
    # One walk proves one run: the tenant's accounts are shared by every run, so a second
    # open run could be finished with the first one's rows. Racing begins both pass the
    # begin's own check; this index refuses the second.
    identity :one_open_run, [:organization_id],
      where: expr(is_nil(finished_at)),
      all_tenants?: true,
      message: "a run is already open in this tenant; one walk proves one run"
  end

  actions do
    defaults [:read]

    create :begin do
      description "Begins an operated run of a journey, on this deployment's clock."
      accept [:journey, :locale, :version, :declaration_hash]
      change AshEnterprise.Journeys.OperatedRun.Changes.Begin
    end

    update :expire do
      description "Closes a run its window passed without a finish, as the next begin finds it."
      accept []

      change set_attribute(:finished_at, &DateTime.utc_now/0)
      change set_attribute(:outcome, :errored)

      change set_attribute(:reasons, [
               "the run was not finished inside its window; it was closed when the next run began"
             ])
    end

    update :finish do
      description "Finishes an operated run with its manifest; proves, dates and records it."
      accept []
      require_atomic? false
      argument :manifest, :map, allow_nil?: false
      change AshEnterprise.Journeys.OperatedRun.Changes.Finish
    end

    update :close_walk do
      description "Cancels what a finished run's walk started; a cancel that fails adds a reason."
      accept []
      require_atomic? false
      change AshEnterprise.Journeys.OperatedRun.Changes.CloseWalk
    end
  end
end

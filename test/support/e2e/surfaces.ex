defmodule AshEnterpriseWeb.E2E.Surfaces do
  @moduledoc """
  The surfaces this application's browser tier drives, for
  `AshBrowserTests.Surfaces`.

  ## What this declares, and what it does not

  `AshEnterprise.Surfaces.all/0` holds every surface of the application. This
  host declares **the subset adopted so far**, not all of them, and that
  distinction is the whole reason to read this moduledoc.

  The ledger's contract is "nothing *declared* is silently skipped": it fails if
  a declared surface is neither exercised nor waived. It cannot fail for a
  registry surface this module never mentions. So the number below is a measure
  of how far adoption has got, and growing it is the work — not a thing that
  happens by itself.

  Deliberately not solved by returning the whole registry with a generated
  waiver per surface: a waiver is meant to be a decision someone made with a
  reason, and fifty generated ones would say nothing while making the ledger
  look complete. A new surface would also be auto-waived, which is precisely
  the silence the ledger exists to break.

  ## Documented by a journey

  The same surfaces, their row actions, and the forms and primary actions of
  their A2UI manifests have a second account
  (`AshBrowserTests.Journeys.assert_documented!/3`, run by
  `AshEnterprise.JourneyLedgerTest`): each is walked by a journey whose approved
  run the lock still holds current, or carries an `:undocumented` waiver below
  that says why not. The waivers are written here by hand, one reason each; the
  ledger refuses a reason shared by two of them, so they cannot be stamped out
  from the registry. How much of the whole registry the journeys walk is
  reported by that test, and waivers do not count toward it.

  ## Transitions and user tasks

  Two more accounts (`AshBrowserTests.Journeys.assert_processes_documented!/3`,
  run by the same test) hold what people do beyond a surface's controls: each
  state-machine transition a row action or form of these surfaces runs, and each
  user task of the processes this application ships in `priv/packs` for a person
  to publish (`user_tasks/0`). A journey documents a transition by performing it
  and a task by expecting it (`expect task:`); the rest carry `:transition` and
  `:task` waivers below, written the same way.

  ## The actor

  One seeded tenant admin (`AshEnterprise.Test.DailyFixtures.tenant!/1`), signed in
  through the session cookie rather than the form —
  `AshEnterpriseWeb.E2E.Login`. Surfaces whose door is closed to a plain admin
  need their own actor and are not in the adopted set yet. A row-action test signs
  in as the admin `row_for/3` seeded its row for, since the row must be in that
  admin's organization.

  ## Row actions and their audit rows

  The A2UI row actions of the surfaces in `@manifests_adopted` are generated tests
  too, and the ledger holds them. Each asserts the chain from the server's `handle_event` to the
  Ash action (there is no browser span to root it at), then `assert_audit/2`: an
  `audit_events` row for the record the action changed, with the action's name,
  carrying that `handle_event` span's correlation id. The span shows the request
  arrived; only the audit row shows the action wrote.
  """

  @behaviour AshBrowserTests.Surfaces.Host
  @behaviour AshBrowserTests.A2uiManifest

  import ExUnit.Assertions

  require Ash.Query

  alias AshA2ui.Manifest
  alias AshBrowserTests.Surface
  alias AshBrowserTests.Trace
  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Bpmn.Packs
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.E2E.Login

  # The adopted set, by registry key: the surfaces a seeded tenant admin can
  # open with no further fixtures, because `DailyFixtures` already furnishes
  # them (the day surfaces), or because they list the organization's own setup
  # (teams, roles, business units).
  #
  # `/app` (the launcher) is deliberately absent: it is a plain route, not a
  # registry surface, so there is no key to name it by.
  @adopted [:today, :calendar, :inbox, :users, :teams, :roles, :business_units, :steward]

  # The adopted surfaces whose A2UI manifests are adopted too: their row actions
  # are generated tests, and their row actions, forms and primary actions are in
  # the documentation account. Today's and the inbox's approvals are not yet:
  # adopting them needs a seeded approval per action, so their row actions are
  # left out of the manifest rather than generated and failing.
  @manifests_adopted %{
    "users" => AshEnterpriseWeb.A2ui.UserUI,
    "teams" => AshEnterpriseWeb.A2ui.TeamUI,
    "roles" => AshEnterpriseWeb.A2ui.RoleUI,
    "business_units" => AshEnterpriseWeb.A2ui.BusinessUnitUI,
    # Looked up by `manifest(surface.id)` — the id from the registry key
    # `:steward` — not by the manifest's declared surface_id.
    "steward" => AshEnterpriseWeb.A2ui.MdmStewardUI
  }

  # The generator's default surface chain is `[browser_connect(), live_mount()]`
  # — rooted at a span the *browser* emits. This application has no browser
  # tracing: no `otel-browser` meta tag, no tracer in `app.js`, no span ingest
  # route. That chain can therefore never match here, and every generated test
  # would fail on an absent span rather than on anything being wrong.
  #
  # What this host can assert is the server half: the LiveView mounted, and the
  # SQL underneath belongs to that mount's trace. Browser-rooted chains become
  # possible if this application adopts browser tracing, and `chain:` is the
  # seam for it.
  #
  # Two spans rather than one because `assert_chain/3` asserts *links* — it
  # takes two matchers at minimum, and one span is not a chain. Asserting the
  # link is the point: a mount span and a query span can both exist while
  # belonging to different traces, which is the failure a surface test is for.
  @server_chain [AshBrowserTests.Trace.live_mount(), AshBrowserTests.Trace.query()]

  @impl true
  def surfaces do
    registry = AshEnterprise.Surfaces.all()

    # An adopted key that names nothing is a typo or a renamed surface, and
    # without this it is *silent*: the filter below simply yields one surface
    # fewer, the ledger has nothing to miss, and coverage shrinks with every
    # test still green. `:launcher` was exactly that until it was caught by
    # counting the generated tests by hand.
    case Enum.reject(@adopted, fn key -> Enum.any?(registry, &(&1.key == key)) end) do
      [] ->
        :ok

      unknown ->
        raise "adopted surfaces not in AshEnterprise.Surfaces: #{inspect(unknown)}"
    end

    registry
    |> Enum.filter(&(&1.key in @adopted and is_binary(&1.path)))
    |> Enum.map(
      &%Surface{id: to_string(&1.key), path: &1.path, actor: :admin, chain: @server_chain}
    )
  end

  # Each is a decision about one surface or row action, with its reason: why no
  # journey walks it yet. Delete a waiver when a journey that walks its target is
  # approved; the ledger fails until then.
  @impl true
  def waivers do
    [
      {:undocumented, :surface, "today",
       "Today is the person's morning brief and agenda, both built from their " <>
         "calendar events. The journey world seeds an organization and its people " <>
         "but no events, so a journey here could only show an empty day."},
      {:undocumented, :surface, "calendar",
       "The calendar shows events projected from a calendar feed (the fixture tap " <>
         "in development, a linked calendar account in ADR 0011). The journey world " <>
         "runs no tap and seeds no events, so every figure of the grid would be empty."},
      {:undocumented, :surface, "inbox",
       "The inbox lists threads synced from a Gmail account linked through Nango. " <>
         "Linking one goes through Google's consent screen, outside the app, and the " <>
         "journey world links no account and seeds no threads."},
      {:undocumented, :action, {"users", "row:table.activate"},
       "Activating brings back someone who was deactivated, such as a returning " <>
         "contractor. The offboarding journey ends once access is revoked; bringing " <>
         "a person back is a goal of its own, and no journey is written for it yet."},
      {:undocumented, :surface, "roles",
       "A role is a named bundle of privileges, and what a new one allows only shows " <>
         "once someone holds it and opens what it grants. Setting one up is a goal " <>
         "that spans roles and people, and no journey is written for it yet."},
      {:undocumented, :action, {"roles", "form:form.create"},
       "Creating a role belongs to that access-setup goal: a role nobody holds " <>
         "changes nothing a reader could see in a figure."},
      {:undocumented, :action, {"roles", "form:form.update"},
       "Renaming or redescribing a role changes it for everyone who holds it, which " <>
         "a guide should show from a holder's side; the world seeds no holder of a " <>
         "custom role."},
      {:undocumented, :surface, "business_units",
       "Business units are the hierarchy that authorization depth expands over. " <>
         "What a new unit changes is who sees whose records, which needs people " <>
         "placed in it; the journey world places everyone in the root unit."},
      {:undocumented, :action, {"business_units", "form:form.create"},
       "Adding a unit under the root only matters once people and records move into " <>
         "it, and no journey moves anyone between units yet."},
      {:undocumented, :action, {"business_units", "form:form.update"},
       "Editing a unit's division name or cost center is bookkeeping with no visible " <>
         "effect elsewhere in the app, so a guide for it would only repeat the form."},

      # Transitions people can trigger from these surfaces. Deactivating is
      # documented by the offboarding journey.
      {:undocumented, :transition, {User, :activate},
       "Activating is the way back from a deactivation, the users row action waived " <>
         "above for the same reason: no journey brings a person back yet."},

      # User tasks of the processes the packs ship. A journey documents one by
      # expecting it, which needs the process running in the journey world; the
      # offboarding journey documents the offboarding review.
      {:undocumented, :task, {"access.review_role_change", "Review"},
       "Confirming or challenging a role change follows an assignment made by " <>
         "someone else; the journey world assigns no roles after it is seeded."},
      {:undocumented, :task, {"incident.triage", "Triage"},
       "An incident opens from a firing alert, and the journey world has no alert " <>
         "source and no on-call rota to route the triage to."},
      {:undocumented, :task, {"incident.triage", "TakeOver"},
       "Taking over is the escalation path when triage is not done in time, which " <>
         "a run could only reach by letting a timer fire."},
      {:undocumented, :task, {"security.review_alert", "Review"},
       "A security alert is raised by events such as a privileged grant or repeated " <>
         "sign-in refusals; the world produces none, and a guide would need one staged."},
      {:undocumented, :task, {"soc2.effective_access_review", "Review"},
       "The quarterly access review starts when a compliance review falls due, on a " <>
         "calendar the journey world does not advance."},
      {:undocumented, :task, {"soc2.log_alert_review", "Review"},
       "The weekly look at the audit log and alerts reads a week of history, and the " <>
         "world holds only the minutes of its own seeding."},
      {:undocumented, :task, {"soc2.policy_review_acknowledgement", "Review"},
       "Reviewing who acknowledged the policies needs published policies and people " <>
         "who signed them, neither of which the world seeds."},
      {:undocumented, :task, {"soc2.restore_test_attestation", "Review"},
       "Attesting a restore means restoring a real backup first, an operator's job " <>
         "outside the app's pages."},
      {:undocumented, :task, {"soc2.risk_register_review", "Review"},
       "The risk register review records what changed in a register the world " <>
         "leaves empty, so the task would have nothing to review."},
      {:undocumented, :task, {"soc2.training_attestation", "Review"},
       "Training records come from outside the app, and attesting them is a yearly " <>
         "act no seeded person has a record for."},
      {:undocumented, :task, {"soc2.vendor_review", "Review"},
       "Vendor reports arrive as documents from each vendor; the world has no " <>
         "vendors and no reports to review."},
      {:undocumented, :task, {"soc2.vulnerability_triage", "Review"},
       "A vulnerability reaches triage from a scanner's alert, and no scanner feeds " <>
         "the journey world."}
    ]
  end

  # Every user task of every process a pack ships, as {process key, task id}. A
  # pack installs its processes as drafts for a person to publish, so these are
  # the tasks a published process can put in front of someone. A pack that does
  # not load, or a process that does not compile, raises: leaving its tasks out
  # would shrink the account instead of failing it.
  @impl true
  def user_tasks do
    for name <- Packs.names(),
        pack = loaded_pack!(name),
        process <- pack.processes,
        {id, %{"type" => "userTask"}} <- AshBpmn.Compiler.compile!(process.xml)["nodes"],
        do: {process.key, id}
  end

  defp loaded_pack!(name) do
    case Packs.load(name) do
      {:ok, pack} ->
        pack

      {:error, reason} ->
        raise "pack #{name} does not load, so its user tasks are unknown: #{reason}"
    end
  end

  # The host seeds its own actor rather than taking one from the ExUnit context:
  # the tier runs inside the SQL sandbox, so a tenant seeded in one test's
  # connection is invisible to another's and there is nothing to share.
  @impl true
  def sign_in(conn, :admin, context) do
    Login.as(conn, get_in(context, [:row, :admin]) || DailyFixtures.tenant!())
  end

  @impl AshBrowserTests.Surfaces.Host
  def a2ui_manifest, do: __MODULE__

  # The labels are the ones an English reader sees, which is the locale the
  # admin signs in with.
  @impl AshBrowserTests.A2uiManifest
  def manifest(surface_id) do
    case Map.fetch(@manifests_adopted, surface_id) do
      {:ok, ui} -> Manifest.for_surface(ui, AshEnterpriseWeb.Locale.a2ui_opts("en"))
      :error -> nil
    end
  end

  # A member of a fresh admin's organization, in the state the action applies to
  # (`visible_when`): active to be deactivated, inactive to be activated.
  @impl true
  def row_for(%Surface{id: "users"}, %{ash_action: action}, _context) do
    admin = DailyFixtures.tenant!()
    %{user: user} = DailyFixtures.member!(admin, "Row #{System.unique_integer([:positive])}", [])

    user =
      if action == :activate,
        do:
          user |> Ash.Changeset.for_update(:deactivate, %{}, authorize?: false) |> Ash.update!(),
        else: user

    # :id finds the row in the browser; :record_id is the record its audit row names.
    %{text: to_string(user.email), id: user.id, record_id: user.id, action: action, admin: admin}
  end

  # A review-banded match candidate in the fresh admin's tenant. The three
  # verdict actions are person-gated (the Data Steward role), so the seeded
  # admin holds the role: the role is created for the tenant and assigned
  # through the idempotent `UserRole.assign`.
  @impl true
  def row_for(%Surface{id: "steward"}, %{ash_action: action}, _context) do
    admin = DailyFixtures.tenant!()
    org = admin.tenant
    person = admin.user

    AshEnterprise.Platform.Seeder.ensure_role(org, :data_steward, dry_run?: false)

    role =
      AshEnterprise.Security.Role
      |> Ash.Query.filter(name == ^AshEnterprise.Platform.StarterRoles.fetch!(:data_steward).name)
      |> Ash.read_one!(tenant: org, authorize?: false)

    AshEnterprise.Security.UserRole
    |> Ash.Changeset.for_create(:assign, %{user_id: person.id, role_id: role.id},
      tenant: org,
      authorize?: false
    )
    |> Ash.create!(tenant: org, authorize?: false)

    {candidate, _staged, _golden} =
      AshEnterprise.Mdm.TestSupport.staged_candidate!(
        org,
        person,
        "Cand #{System.unique_integer([:positive])}",
        "cand-#{System.unique_integer([:positive])}@example.test"
      )

    # The row's text is the staged label, a calculation the fixture does
    # not load; the helper stringifies it server-side.
    candidate = Ash.load!(candidate, :staged_label, tenant: org, actor: person)

    %{
      text: to_string(candidate.staged_label),
      id: candidate.id,
      record_id: candidate.id,
      action: action,
      admin: admin,
      inputs: %{}
    }
  end

  @impl true
  def row_action_chain(%{ash_action: action}),
    do: [Trace.handle_event(), Trace.ash_action(action: action)]

  @impl true
  def assert_audit(correlation_id, %{row: %{record_id: record_id, action: action}} = _ctx)
      when action in [:confirm, :reject, :escalate] do
    assert is_binary(correlation_id), "the handle_event span carries no ash.correlation_id"

    events =
      EventLog
      |> Ash.Query.filter(correlation_id == ^correlation_id and record_id == ^record_id)
      |> Ash.read!(authorize?: false)

    assert Enum.any?(
             events,
             &(&1.resource == AshEnterprise.Mdm.MatchCandidate and &1.action == action)
           ),
           "no audit row for #{action} on #{record_id} with correlation id #{correlation_id}; " <>
             "rows with that correlation and record: #{inspect(Enum.map(events, & &1.action))}"
  end

  @impl true
  def assert_audit(correlation_id, %{row: %{record_id: record_id, action: action}}) do
    assert is_binary(correlation_id), "the handle_event span carries no ash.correlation_id"

    events =
      EventLog
      |> Ash.Query.filter(correlation_id == ^correlation_id and record_id == ^record_id)
      |> Ash.read!(authorize?: false)

    assert Enum.any?(events, &(&1.resource == User and &1.action == action)),
           "no audit row for #{action} on #{record_id} with correlation id #{correlation_id}; " <>
             "rows with that correlation and record: #{inspect(Enum.map(events, & &1.action))}"
  end
end

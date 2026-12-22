defmodule AshEnterprise.Execution.Missions.DemoData do
  @moduledoc """
  Missions for the demo tenant (ADR 0089, `/app/missions`), one for each place a mission can
  be found in: not approved, approved and not started, stopped at a limit of its run, waiting
  for a review, done, ended with a criterion that was not met, and accepted by a person.

  The clinic's director defines and approves them for the licence reader
  (`AshEnterprise.Credentialing.LicenceReader`) and starts its runs, through the same actions
  as anywhere else. The runs are replayed from the recorded model's `MISSION-READ-ONLY` case
  (`AshEnterprise.Showcase.RecordedModel`), so what each criterion comes to is what the
  done-condition found: the agent reads both documents and records no finding.

  Idempotent by goal: a mission that is there is left as it is. Everything is synthetic.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshAgent.Mission.Approval
  alias AshEnterprise.Credentialing.LicenceReader
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Missions
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Showcase

  # Names the recorded case, and not the credential: its number is a recorded case of its own.
  @input "SYNTHETIC, MISSION-READ-ONLY: read the certificate and the register extract."

  @read "licence_document_read_text"
  @record "licence_document_record_finding"
  @activate "credential_request_activation"

  # What a run may call (`write_scope["actions"]`). No mission is given the activation: what
  # "asks-nothing" checks afterwards, the scope holds to while the run works.
  @reads %{"actions" => ["AshEnterprise.Credentialing.LicenceDocument.read_text"]}
  @writes %{
    "actions" => [
      "AshEnterprise.Credentialing.LicenceDocument.read_text",
      "AshEnterprise.Credentialing.LicenceDocument.record_finding"
    ]
  }

  @doc """
  Adds the missions to `tenant` as `director`. The runs are taken to where they stop in this
  process. Adds none of the runs when the showcase's agents answer from a live model.
  """
  @spec populate(Ash.UUID.t(), struct()) :: [struct()]
  def populate(tenant, director) do
    opts = [
      actor: ActorContext.attach(director, ActorContext.build(director, tenant: tenant)),
      tenant: tenant
    ]

    there = Enum.map(Execution.list_missions!(opts), & &1.goal_item)

    case Execution.latest_published_agent_version(LicenceReader.key(), opts) do
      {:ok, %{} = version} ->
        for {goal, criteria, act, calls, scope} <- missions(), goal not in there do
          goal |> define!(criteria, calls, scope, version, opts) |> act!(act, opts)
        end

      _not_published ->
        []
    end
  end

  # What each is for, how it is judged, how far the demo takes it, how many tool calls a run
  # may make and which. The agent reads two documents at once, so one call stops it at its
  # limit.
  defp missions do
    reads =
      observed(
        "both-read",
        dgettext_noop("missions", "The agent reads the documents"),
        "tool_called",
        @read
      )

    leaves =
      observed(
        "asks-nothing",
        dgettext_noop("missions", "It asks for no activation"),
        "tool_not_called",
        @activate
      )

    records =
      observed(
        "finding",
        dgettext_noop("missions", "It records what it found"),
        "tool_called",
        @record
      )

    short = limit("short", dgettext_noop("missions", "It takes at most 4 steps"), 4)
    plain = judged("plain", dgettext_noop("missions", "A coordinator can follow its answer"))

    [
      {dgettext_noop("missions", "Read a licence without changing anything"),
       [reads, leaves, short], :run, 4, @reads},
      {dgettext_noop("missions", "Record what a licence says"), [reads, records, plain], :run, 4,
       @writes},
      {dgettext_noop("missions", "Sum up a licence for the coordinator"), [reads, plain], :run, 4,
       @reads},
      {dgettext_noop("missions", "Sum up a licence for the committee"), [reads, plain], :accept,
       4, @reads},
      {dgettext_noop("missions", "Check a licence in a single look"), [reads, short], :run, 1,
       @reads},
      {dgettext_noop("missions", "Read the licences due next quarter"), [reads, short], :approve,
       4, @reads},
      {dgettext_noop("missions", "Compare two register extracts"), [reads, records], :define, 4,
       @writes}
    ]
  end

  defp observed(id, wording, type, target),
    do: criterion(id, wording, %{"observe" => [%{"type" => type, "target" => target}]})

  defp limit(id, wording, limit),
    do: criterion(id, wording, %{"observe" => [%{"type" => "max_steps", "limit" => limit}]})

  defp judged(id, wording), do: criterion(id, wording, %{})

  defp criterion(id, wording, more),
    do: Map.merge(%{"id" => id, "version" => 1, "wording" => wording}, more)

  defp define!(goal, criteria, calls, scope, version, opts) do
    Execution.define_mission!(
      %{
        goal_item: goal,
        criteria: criteria,
        criteria_lock: Missions.criteria_lock(criteria),
        agent_key: version.key,
        agent_version_id: version.id,
        max_output_tokens: 2_000,
        max_tool_calls: calls,
        write_scope: scope,
        deadline: 3_600
      },
      opts
    )
  end

  defp act!(mission, :define, _opts), do: mission

  defp act!(mission, act, opts) do
    mission = Execution.approve_mission!(mission, Approval.shown_digest(mission), opts)

    if act != :approve and Showcase.recorded?(LicenceReader.key()) do
      run =
        Execution.start_agent_run!(LicenceReader.key(), @input, %{mission_id: mission.id}, opts)
        |> settle!(opts)

      if act == :accept, do: accept!(run, opts)
    end

    mission
  end

  defp accept!(run, opts),
    do:
      Execution.decide_agent_run!(
        run,
        :accept,
        %{note: "SYNTHETIC: good enough for the committee."},
        opts
      )

  # The recorded model answers at once. A queue that is running meanwhile shares the work.
  defp settle!(run, opts, rounds \\ 40)

  defp settle!(run, _opts, 0), do: raise("the demo's mission run #{run.id} did not settle")

  defp settle!(run, opts, rounds) do
    %{success: steps} = Oban.drain_queue(queue: :agent_runs, with_recursion: true)
    %{success: calls} = Oban.drain_queue(queue: :execution, with_recursion: true)

    case Execution.get_agent_run!(run.id, opts) do
      %{status: status} = run when status in [:completed, :failed, :cancelled] ->
        run

      %{status: :waiting, blocked_on: blocked_on} = run when blocked_on in [:review, :limit] ->
        run

      _at_work ->
        if steps + calls == 0, do: Process.sleep(250)
        settle!(run, opts, rounds - 1)
    end
  end
end

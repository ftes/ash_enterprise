defmodule AshEnterprise.Test.Execution.Missions do
  @moduledoc """
  Missions for the tests of what a person reads of them: defined and approved by a clinic's
  administrator for the note-taking agent, and runs started under them whose outcome a test
  writes down as the machinery would have. SYNTHETIC data only.
  """

  alias AshAgent.Mission.Approval
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Missions
  alias AshEnterprise.Test.Execution.Runs

  @doc "A criterion checked by rule."
  def criterion(id, more \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "version" => 1,
        "wording" => "SYNTHETIC: #{id}",
        "observe" => [%{"type" => "max_steps", "limit" => 4}]
      },
      more
    )
  end

  @doc "A criterion nothing observes: a judge or a person decides it."
  def judged(id), do: id |> criterion() |> Map.delete("observe")

  # The note-taking agent's one write: what its missions are approved to call.
  @may_record %{"actions" => ["AshEnterprise.Test.Execution.ClinicNote.record"]}

  @doc """
  `admin` defines a mission for `version`, and approves it unless `approve?: false`. Its runs
  may record notes, unless `scope:` says otherwise.
  """
  def mission!(admin, version, criteria, opts \\ []) do
    as = [actor: admin.actor, tenant: admin.tenant]

    mission =
      Execution.define_mission!(
        %{
          goal_item: Keyword.get(opts, :goal, "SYNTHETIC: record a note"),
          criteria: criteria,
          criteria_lock: Missions.criteria_lock(criteria),
          agent_key: version.key,
          agent_version_id: version.id,
          write_scope: Keyword.get(opts, :scope, @may_record)
        },
        as
      )

    if Keyword.get(opts, :approve?, true),
      do: Execution.approve_mission!(mission, Approval.shown_digest(mission), as),
      else: mission
  end

  @doc "`admin` starts a run under `mission`."
  def start!(admin, mission) do
    Execution.start_agent_run!(
      Runs.agent(),
      "SYNTHETIC: record the panel.",
      %{mission_id: mission.id},
      actor: admin.actor,
      tenant: admin.tenant
    )
  end

  @doc """
  Writes down how `run` ended: `fields` on the row, and a verdict over `mission`'s criteria
  with each verdict of `said` (`%{id => verdict}` or `%{id => {verdict, reasons}}`).
  """
  def ended!(run, mission, said, fields \\ %{}) do
    entries =
      for criterion <- mission.criteria, {:ok, word} <- [Map.fetch(said, criterion["id"])] do
        {verdict, reasons} = with word when is_binary(word) <- word, do: {word, []}

        %{
          "id" => criterion["id"],
          "version" => criterion["version"],
          "verdict" => verdict,
          "reasons" => reasons
        }
      end

    verdict = %{
      "verdict" => "recorded",
      "criteria_lock" => mission.criteria_lock,
      "criteria" => entries
    }

    Ash.Seed.update!(run, Map.merge(%{status: :completed, verdict: verdict}, Map.new(fields)))
  end
end

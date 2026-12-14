defmodule AshEnterprise.Test.AttentionFixtures do
  @moduledoc """
  SYNTHETIC records that need someone, written past the actions that would make them, so a
  test of the read (`AshEnterprise.Attention`) can have any state a source can be in. Their
  own tests cover how each comes to be.
  """

  alias AshCompliance.Resources.Finding
  alias AshEnterprise.Bpmn.{HumanTask, TaskCandidate}
  alias AshEnterprise.Execution.{AgentVersion, Run}

  @doc "A task under the key `node_id` that waits on `who` (`%{user:, tenant:}`)."
  def task!(who, node_id, attrs \\ %{}) do
    task =
      Ash.Seed.seed!(
        HumanTask,
        Map.merge(
          %{
            organization_id: who.tenant,
            node_id: node_id,
            name: "Decide #{System.unique_integer([:positive])}",
            status: :open
          },
          Map.new(attrs)
        )
      )

    Ash.Seed.seed!(TaskCandidate, %{
      organization_id: who.tenant,
      task_id: task.id,
      principal_type: :user,
      principal_id: who.user.id
    })

    task
  end

  @doc "A finding in `tenant` with `status` and `severity`."
  def finding!(tenant, status, severity, attrs \\ %{}) do
    Ash.Seed.seed!(
      Finding,
      Map.merge(
        %{
          organization_id: tenant,
          control_id: "C-#{System.unique_integer([:positive])}",
          subject_type: "customer",
          subject_id: "synthetic",
          status: status,
          severity: severity,
          last_seen_at: DateTime.utc_now()
        },
        Map.new(attrs)
      )
    )
  end

  @doc "A run `who` started that waits on `blocked_on`."
  def waiting_run!(who, blocked_on, attrs \\ %{}) do
    n = System.unique_integer([:positive])

    version =
      Ash.Seed.seed!(AgentVersion, %{
        organization_id: who.tenant,
        key: "attention.synthetic",
        version: n,
        source: :code,
        instructions: "SYNTHETIC: nothing to do.",
        model_profile: "in_zone",
        toolset: [],
        limits: %{max_steps: 1},
        output_type: "string",
        content_hash: "h",
        status: :published
      })

    Ash.Seed.seed!(
      Run,
      Map.merge(
        %{
          organization_id: who.tenant,
          owner_type: :user,
          owner_id: who.user.id,
          agent_key: version.key,
          agent_version_id: version.id,
          run_key: "attention-#{n}",
          mode: :live,
          status: :waiting,
          blocked_on: blocked_on
        },
        Map.new(attrs)
      )
    )
  end

  @doc """
  Makes every read of `table` fail for the rest of the test, as it does when a source is
  down: the table is renamed inside the test's transaction.
  """
  def break!(table) do
    Ecto.Adapters.SQL.query!(
      AshEnterprise.Repo,
      ~s|ALTER TABLE "#{table}" RENAME TO "#{table}_gone"|
    )

    :ok
  end

  @doc "Makes `table` readable again after `break!/1`, as it is when the source is back."
  def repair!(table) do
    Ecto.Adapters.SQL.query!(
      AshEnterprise.Repo,
      ~s|ALTER TABLE "#{table}_gone" RENAME TO "#{table}"|
    )

    :ok
  end
end

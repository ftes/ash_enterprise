defmodule AshEnterprise.Execution.UnreadablePersonTest do
  @moduledoc """
  Background work for a person who cannot be read waits for them: the job fails and is
  tried again. It does not run with less than they hold, and it is not refused or dropped,
  which is for a person who is gone or no longer may.
  """

  # Serial: `AttentionFixtures.break!/1` renames a shared table (ALTER TABLE) inside the
  # test's transaction, which locks it against every other test until this one ends.
  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.AttentionFixtures, only: [break!: 1, repair!: 1]
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]
  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog

  alias AshEnterprise.Execution
  alias AshEnterprise.Integration.{Calendar, Gmail, Slack}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Repo
  alias AshEnterprise.Test.Execution, as: Notes
  alias AshPlatform.Security.ActorContext.Unavailable

  # What the person holds, the person, and the unit that says whose tenant they are in.
  @sources ~w(user_roles users business_units)

  setup do
    admin = tenant!()
    %{person: member!(admin, "Nurse #{System.unique_integer([:positive])}", [])}
  end

  for source <- @sources do
    test "#{source} cannot be read: a requested act waits, and is done once after", %{
      person: person
    } do
      title = "Call the lab #{System.unique_integer([:positive])}"
      oban = [actor: SystemActor.oban(), tenant: person.tenant]

      row =
        Execution.invoke!(
          "AshEnterprise.Test.Execution.ClinicNote.record",
          %{"title" => title},
          %{key: title},
          actor: person.actor,
          tenant: person.tenant
        )

      break!(unquote(source))

      capture_log(fn ->
        assert %{failure: 1, success: 0} = Oban.drain_queue(queue: :execution)
      end)

      repair!(unquote(source))

      # Oban tries the job again, and the row is neither failed nor refused: the worker that
      # took it holds its lease, as one that died would.
      assert [%{state: "retryable"}] = jobs("execution")
      held = Execution.get_invocation!(row.id, oban)
      assert {held.status, held.error_code} == {:executing, nil}
      assert notes(person.tenant, title) == []

      # The lease runs out, the row is made ready again, and the act is done as the person.
      Repo.query!("UPDATE #{table(held)} SET lease_expires_at = now() - interval '1 minute'")
      Execution.reconcile_invocation!(%{"id" => row.id}, oban)
      Execution.execute_invocation!(%{"id" => row.id}, oban)

      assert Execution.get_invocation!(row.id, oban).status == :succeeded
      assert [note] = notes(person.tenant, title)
      assert note.owner_id == person.user.id
    end
  end

  defp jobs(queue), do: Repo.all(from(job in Oban.Job, where: job.queue == ^queue))
  defp table(%resource{}), do: AshPostgres.DataLayer.Info.table(resource)

  defp notes(tenant, title),
    do: Notes.list_notes!(query: [filter: [title: title]], tenant: tenant, authorize?: false)

  describe "a sync of a person's account" do
    defp args(person),
      do: %{
        "user_id" => person.user.id,
        "linked_account_id" => Ash.UUID.generate(),
        "organization_id" => person.tenant
      }

    for worker <- [Calendar.SyncWorker, Gmail.SyncWorker, Slack.SyncWorker],
        source <- ~w(user_roles users) do
      test "#{inspect(worker)} with #{source} unreadable fails, and is not cancelled", %{
        person: person
      } do
        break!(unquote(source))

        assert_raise Unavailable, fn ->
          perform_job(unquote(worker), args(person))
        end
      end
    end

    test "for a person who is gone is still cancelled", %{person: person} do
      gone = %{args(person) | "user_id" => Ash.UUID.generate()}

      for worker <- [Calendar.SyncWorker, Gmail.SyncWorker, Slack.SyncWorker],
          do: assert({:cancel, _reason} = perform_job(worker, gone))
    end
  end
end

defmodule AshEnterprise.Provenance.AuditEvidenceTest do
  @moduledoc """
  The audit explainer's evidence rules over the hot log (ADR 0078): a
  value-granularity answer is one only when the newest recorded write shows the
  value the reader reads now — a write outside the recorded actions answers at
  `:record` granularity with no value and a `:not_recorded` gap — and an
  audited attribute with no recorded write at all says so, while the record
  columns still answer after it. A value the reader may not see is never
  compared, so its step vouches only for the event. Whether "no recorded
  write" is evidence is the log's own read policy, asked with `Ash.can/3`.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 1, member!: 3]

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.Explainers.Audit, as: AuditExplainer
  alias AshEnterprise.Provenance.{Registry, Walk}
  alias AshEnterprise.Repo
  alias AshProvenance.Address

  @value_gap_summary "The newest recorded write of this attribute does not show its current value."
  @no_write_gap_summary "No recorded write of this attribute: its history was purged, or it was written outside the recorded actions."
  @never_set_gap_summary "No value has been recorded for this attribute."

  setup do
    # The planted event enters the tenant's chain before any bootstrap write,
    # as the archive tests plant theirs.
    org = Ash.UUID.generate()
    unique = System.unique_integer([:positive])

    admin = tenant!(organization_id: org)

    reader =
      member!(admin, "Auditor #{unique}", [
        {Task, :read, :basic},
        {EventLog, :read, :global},
        {User, :read, :global}
      ])

    # Action items are owner-only: the auditor explains their own.
    task = task!(org, reader.user.id, "Task #{unique}")

    %{admin: admin, org: org, reader: reader, task: task, unique: unique}
  end

  test "a recorded write that does not show the current value says so", %{
    org: org,
    reader: reader,
    task: task,
    unique: unique
  } do
    # A write outside the recorded actions left today's value: the newest
    # event that changed `title` recorded a different one.
    planted = plant_title_event!(org, task, "Old #{unique}", 1)

    {:ok, %{explanation: explanation}} = explain(reader, "task", task.id, "title")

    # The event is named, but at record granularity: nothing in the answer
    # says it wrote the value the reader reads.
    generated = step(explanation, :was_generated_by)
    assert generated.activity == "audit_event:" <> to_string(planted)
    assert generated.granularity == :record
    assert generated.value == nil

    assert [gap] =
             Enum.filter(
               explanation.gaps,
               &(&1.kind == :not_recorded and &1.summary == @value_gap_summary)
             )

    assert Address.to_iri(gap.of) ==
             "#{Provenance.base()}/task/#{task.id}#title"

    # The summary never carries either value.
    refute inspect(explanation) =~ "Old #{unique}"
  end

  test "a recorded write that shows the current value answers at value granularity", %{
    org: org,
    reader: reader,
    task: task
  } do
    plant_title_event!(org, task, task.title, 1)

    {:ok, %{explanation: explanation}} = explain(reader, "task", task.id, "title")

    generated = step(explanation, :was_generated_by)
    assert generated.granularity == :value
    assert generated.value == {:value, task.title}

    refute Enum.any?(explanation.gaps, &(&1.summary == @value_gap_summary))
  end

  test "an audited attribute with no recorded write says so, and the record columns still answer",
       %{
         reader: reader,
         task: task
       } do
    {:ok, %{explanation: explanation}} = explain(reader, "task", task.id, "title")

    # The gap-only audit answer does not end the dispatch: who created and last
    # modified the row survives (ADR 0023).
    assert Enum.map(explanation.steps, & &1.relation) == [
             :was_attributed_to,
             :was_attributed_to
           ]

    assert [gap] = explanation.gaps
    assert gap.kind == :not_recorded
    assert gap.summary == @no_write_gap_summary
  end

  test "a reader without the audit grant gets no such gap", %{
    admin: admin,
    org: org,
    unique: unique
  } do
    reader = member!(admin, "No audit #{unique}", [{Task, :read, :basic}])
    task = task!(org, reader.user.id, "Task #{unique}")

    {:ok, %{explanation: explanation}} = explain(reader, "task", task.id, "title")

    assert Enum.any?(explanation.steps, &(&1.relation == :was_attributed_to))
    refute Enum.any?(explanation.gaps, &(&1.summary == @no_write_gap_summary))
  end

  test "the system actor's reads reach the log, so it is told too", %{admin: admin, task: task} do
    {:ok, %{explanation: explanation}} =
      Provenance.explain("#{Provenance.base()}/task/#{task.id}#title",
        actor: SystemActor.seed(),
        tenant: admin.tenant
      )

    assert [gap] = Enum.filter(explanation.gaps, &(&1.summary == @no_write_gap_summary))
    assert gap.kind == :not_recorded
  end

  describe "a value nobody ever set" do
    test "is one gap saying no value has been recorded, not a purged history", %{reader: reader} do
      # A recorded create that left `due_at` unset: the create's event is in
      # the log, no event wrote the attribute, and nothing modified the row.
      task = Task.capture!("Never due #{System.unique_integer([:positive])}", as(reader))

      {:ok, %{explanation: explanation}} = explain(reader, "task", task.id, "due_at")

      assert [gap] = explanation.gaps
      assert gap.kind == :not_recorded
      assert gap.summary == @never_set_gap_summary
      assert Address.to_iri(gap.of) == "#{Provenance.base()}/task/#{task.id}#due_at"

      # Who created the row still answers; no update means no modifier to name.
      assert [%{summary: "created"}] = explanation.steps
    end

    test "a value that is there with no recorded write keeps the purged-history wording", %{
      reader: reader,
      task: task
    } do
      {:ok, %{explanation: explanation}} = explain(reader, "task", task.id, "title")

      assert [%{summary: @no_write_gap_summary}] = explanation.gaps
      refute Enum.any?(explanation.gaps, &(&1.summary == @never_set_gap_summary))
    end
  end

  describe "a value the reader may not see" do
    # No platform resource reaches the audit explainer with a hidden value — a
    # secured column passes before it is read — so the subject the walk read
    # is given a hidden value, as a field policy would leave it.
    test "is not checked against its event, and the step says so", %{
      org: org,
      reader: reader,
      task: task,
      unique: unique
    } do
      planted = plant_title_event!(org, task, "Old #{unique}", 1)

      {:ok, subject} = read_subject(reader, task)
      hidden = %{subject | value: %Ash.ForbiddenField{field: :title, type: :attribute}}

      assert {:ok, answer} = AuditExplainer.explain(hidden, ctx(reader))

      generated = step(%{steps: answer.steps}, :was_generated_by)
      assert generated.activity == "audit_event:" <> to_string(planted)

      # Event-level, never value: nothing compared the value with the event.
      assert generated.granularity == :record
      assert generated.value == :masked

      assert generated.summary ==
               "update update; the value is hidden from you, so it was not checked against this event"

      assert Enum.all?(answer.steps, &(&1.granularity == :record))

      # Not a mismatch either: no value gap, and neither value is named.
      refute Enum.any?(answer.gaps, &(&1.summary == @value_gap_summary))
      refute inspect(answer) =~ "Old #{unique}"
      refute inspect(answer) =~ task.title
    end

    test "a readable value the event shows still answers at value granularity", %{
      org: org,
      reader: reader,
      task: task
    } do
      plant_title_event!(org, task, task.title, 1)

      {:ok, subject} = read_subject(reader, task)
      assert {:ok, answer} = AuditExplainer.explain(subject, ctx(reader))

      generated = step(%{steps: answer.steps}, :was_generated_by)
      assert generated.granularity == :value
      assert generated.summary == "update update"
    end
  end

  # -- Helpers -------------------------------------------------------------

  defp as(ctx), do: [actor: ctx.actor, tenant: ctx.tenant]

  defp ctx(reader) do
    %{
      actor: reader.actor,
      tenant: reader.tenant,
      base: Provenance.base(),
      registry: Registry,
      names?: true,
      cache: %{}
    }
  end

  defp read_subject(reader, task) do
    {:ok, address} =
      Address.parse("#{Provenance.base()}/task/#{task.id}#title", base: Provenance.base())

    Walk.read_subject(address, Task, ctx(reader))
  end

  defp explain(ctx, type, id, attribute) do
    Provenance.explain("#{Provenance.base()}/#{type}/#{id}##{attribute}",
      actor: ctx.actor,
      tenant: ctx.tenant
    )
  end

  defp step(explanation, relation), do: Enum.find(explanation.steps, &(&1.relation == relation))

  # A real task row owned by `owner_id`, written directly: no audit event of its
  # own, so the one this test plants is the newest that changed `title`.
  defp task!(org, owner_id, title) do
    owner = Ecto.UUID.dump!(owner_id)

    [[id]] =
      Repo.query!(
        "INSERT INTO canonical_tasks " <>
          "(organization_id, owner_id, owner_type, title, source, created_by_id, modified_by_id) " <>
          "VALUES ($1, $2, 'user', $3, 'capture', $2, $2) RETURNING id",
        [Ecto.UUID.dump!(org), owner, title]
      ).rows

    struct!(Task, id: Ecto.UUID.load!(id), title: title)
  end

  # An event for the task's `title`, `days` old, inserted raw so the chain
  # trigger hashes and links it.
  defp plant_title_event!(org, task, title, days) do
    [[id]] =
      Repo.query!(
        "INSERT INTO audit_events (resource, record_id, changed_attributes, metadata, occurred_at, action, action_type) " <>
          "VALUES ($1, $2, $3::jsonb, $4::jsonb, now() - make_interval(days => $5), 'update', 'update') " <>
          "RETURNING id",
        [
          to_string(Task),
          Ecto.UUID.dump!(task.id),
          %{"title" => title},
          %{"organization_id" => org},
          days
        ]
      ).rows

    Ecto.UUID.cast!(id)
  end
end

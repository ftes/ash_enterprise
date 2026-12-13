defmodule AshEnterprise.Platform.TriggerLocksTest do
  @moduledoc """
  An audited write takes the tenant's audit lock and then its row
  (`AshEnterprise.Audit.EventLog`, "Lock order"). AshOban's `lock_for_update?` takes the row
  first, so a trigger whose action writes an audited row in a transaction turns it off, and
  relies on the resource's optimistic lock instead.

  `AshEnterprise.Durability.TriggerLockOrderTest` shows the two writers meeting.
  """

  use ExUnit.Case, async: true

  alias Ash.Query.Operator.Eq
  alias Ash.Query.Ref

  @domains Application.compile_env!(:ash_enterprise, :ash_domains)

  defp triggers do
    for domain <- @domains,
        resource <- Ash.Domain.Info.resources(domain),
        AshOban in Spark.extensions(resource),
        AshEvents.Events in Spark.extensions(resource),
        trigger <- AshOban.Info.oban_triggers(resource),
        name <- [trigger.action, trigger.on_error],
        action = name && Ash.Resource.Info.action(resource, name),
        action.type in [:update, :destroy] and action.transaction?,
        do: {resource, trigger, action}
  end

  test "no trigger locks an audited row before the tenant's audit lock" do
    assert triggers() != []

    assert [] ==
             for(
               {resource, trigger, _action} <- triggers(),
               trigger.lock_for_update?,
               do: {resource, trigger.name}
             )
  end

  test "the row each one writes is guarded by its optimistic lock" do
    for {resource, trigger, action} <- triggers() do
      changeset =
        resource
        |> struct!(version_number: 7, id: Ash.UUID.generate())
        |> Ash.Changeset.new()
        |> Ash.Changeset.for_update(action.name, %{}, authorize?: false, actor: nil)

      assert Ash.Filter.find(changeset.filter, &version_seven?/1),
             "#{inspect(resource)}.#{action.name} (trigger #{trigger.name})"
    end
  end

  defp version_seven?(%Eq{left: %Ref{attribute: %{name: :version_number}}, right: 7}), do: true
  defp version_seven?(_other), do: false
end

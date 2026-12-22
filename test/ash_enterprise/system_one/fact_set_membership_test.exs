defmodule AshEnterprise.SystemOne.FactSetMembershipTest do
  @moduledoc """
  The set evaluator over this host's facts table (ash_judgments#42): a
  fact's value is stored as jsonb and a probe literal is cast to the same
  JSON value, so `AshRules.Evaluator.Set.membership/4` finds a Choice fact
  by its option, and a subject without the fact stays unknown.
  """

  use AshEnterprise.DataCase, async: false

  alias AshEnterprise.SystemOne.Fact
  alias AshJudgments.Facts.Materialiser
  alias AshRules.Ir

  defp materialise!(subject, predicate, value) do
    {:ok, :materialised} =
      Materialiser.materialise(%{
        result: :admitted,
        subject: subject,
        predicate: predicate,
        value: value,
        holds: value != false,
        grade: :grant,
        admission_id: Ash.UUID.generate()
      })
  end

  defp membership(schema, name, value) do
    predicate = Ir.Predicate.new(:has, Ir.Var.new("subject"), name, value)

    {:ok, membership} =
      AshRules.Evaluator.Set.membership(schema, [predicate], Fact, authorize?: false)

    membership
  end

  test "a Choice fact is in for its option, out for another, unknown where it is absent" do
    n = System.unique_integer([:positive])
    choice = "triage_urgency_#{n}"
    flag = "triage_flag_#{n}"
    urgent = %{"type" => "ticket", "id" => "ticket-#{n}-a"}
    other = %{"type" => "ticket", "id" => "ticket-#{n}-b"}

    materialise!(urgent, choice, "urgent")
    # `other` has a fact, just not the Choice: it is in the universe, unknown.
    materialise!(other, flag, true)

    schema =
      Ir.FactSchema.new([
        Ir.Fact.new(choice, :string, missing: :unknown, one_of: ["urgent", "routine"]),
        Ir.Fact.new(flag, :boolean, missing: :unknown)
      ])

    m = membership(schema, choice, "urgent")
    assert urgent in m.in
    assert other in m.unknown
    refute urgent in m.out

    m = membership(schema, choice, "routine")
    assert urgent in m.out
    assert other in m.unknown

    assert other in membership(schema, flag, true).in
  end
end

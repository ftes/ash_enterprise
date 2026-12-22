defmodule AshEnterprise.Execution.EditSetRenderTest do
  @moduledoc """
  How the review packet's edits section reads (`AshEnterprise.Bpmn.Calculations.ReviewPacket`):
  a set that could not be read whole says `Incomplete` and why, and never reads as empty.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Bpmn.Calculations.ReviewPacket

  @set %{
    edits: [],
    records: [],
    files: :none,
    footprint: %{declared: %{}, undeclared: []},
    coverage: :complete,
    digest: nil
  }

  defp render(overrides), do: ReviewPacket.render(:edits, Map.merge(@set, overrides))

  test "every reason a set is incomplete is said, and 'no edits' is never said" do
    reasons = [
      :not_run,
      :no_correlation,
      :unreadable,
      :no_events,
      :more_events,
      :unknown_resource,
      :file_edits_not_recorded,
      :files_unreadable,
      :records_omitted
    ]

    for reason <- reasons do
      text = render(%{coverage: {:incomplete, [reason]}})

      assert text =~ "Incomplete: "
      refute String.downcase(text) =~ "no edits"
      refute text =~ "Edit-set digest"
    end
  end

  test "an unreadable log reads as unreadable, not as none" do
    text = render(%{edits: :unreadable, coverage: {:incomplete, [:unreadable]}})

    assert text =~ "Edits: could not be read."
    assert text =~ "Incomplete: the audit log could not be read."
  end

  test "a complete set shows its digest, the records and a flagged undeclared write" do
    text =
      render(%{
        edits: [
          %{
            act: "Created",
            resource: "Elixir.AshEnterprise.Accounts.BusinessUnit",
            record_id: "r1",
            change: "",
            by: "Ana",
            op: :create,
            sequence: 1
          }
        ],
        records: [
          %{
            resource: "Elixir.AshEnterprise.Accounts.BusinessUnit",
            id: "r1",
            state: :present,
            fields: %{name: "Cardiology"}
          },
          %{
            resource: "Elixir.AshEnterprise.Canonical.Task",
            id: "t1",
            state: :destroyed,
            fields: %{}
          },
          %{
            resource: "Elixir.AshEnterprise.Canonical.Task",
            id: "t2",
            state: :hidden,
            fields: %{}
          }
        ],
        footprint: %{
          declared: %{AshEnterprise.Accounts.BusinessUnit => [:create]},
          undeclared: [
            %{resource: "Elixir.AshEnterprise.Canonical.Task", type: :update, action: nil}
          ]
        },
        digest: "abc"
      })

    assert text =~ "Created BusinessUnit r1"
    assert text =~ "BusinessUnit r1: name: Cardiology"
    assert text =~ "Task t1: destroyed"
    assert text =~ "Task t2: you may not read it"
    assert text =~ "Undeclared writes (flagged, not blocked): update Task"
    assert text =~ "Coverage: complete."
    assert text =~ "Edit-set digest: abc"
  end
end

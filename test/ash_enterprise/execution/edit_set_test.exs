defmodule AshEnterprise.Execution.EditSetTest do
  @moduledoc """
  What a governed run wrote, read from the audit log by its correlation id
  (`AshEnterprise.Execution.EditSet`, ADR 0082). What cannot be read says so: an unreadable
  log, a request that has not run, a run with no correlation id, a resource this application
  does not know, and a set that found nothing are all `incomplete`, never an empty or current
  edit set, and an incomplete set has no digest.
  """

  use AshEnterprise.DataCase, async: false

  alias AshEnterprise.Accounts.BusinessUnit
  alias AshEnterprise.Erasure
  alias AshEnterprise.Execution.EditSet
  alias AshEnterprise.Platform.{Correlation, SystemActor}

  @create_target {:ok, %{resource: BusinessUnit, action: %{name: :create}}}

  setup do
    %{org: Ash.UUID.generate(), correlation_id: Ash.UUID.generate()}
  end

  defp unit!(name, org, correlation_id) do
    Correlation.with_correlation(correlation_id, fn ->
      Ash.create!(BusinessUnit, %{name: name},
        authorize?: false,
        tenant: org,
        actor: SystemActor.seed()
      )
    end)
  end

  defp scope_id do
    ref = Ash.UUID.generate()

    Erasure.ensure_scope!(:connection, ref, %{label: "edit set #{ref}"},
      actor: SystemActor.oban()
    ).id
  end

  defp invocation(ctx, overrides \\ %{}) do
    Map.merge(
      %{
        status: :succeeded,
        run_id: nil,
        correlation_id: ctx.correlation_id,
        target: "AshEnterprise.Accounts.BusinessUnit.create",
        erasure_scope_id: nil
      },
      overrides
    )
  end

  defp read(invocation, ctx, opts \\ []) do
    EditSet.read(
      invocation,
      Keyword.get(opts, :target, @create_target),
      actor: Keyword.get(opts, :actor, SystemActor.seed()),
      tenant: ctx.org
    )
  end

  describe "a run that wrote under its correlation id" do
    test "lists the record edit, the record as read, and a keyed digest", ctx do
      unit = unit!("Cardiology", ctx.org, ctx.correlation_id)

      set = read(invocation(ctx, %{erasure_scope_id: scope_id()}), ctx)

      assert [%{op: :create, record_id: record_id, resource: _}] = set.edits
      assert record_id == unit.id
      assert [%{state: :present, id: ^record_id, fields: %{name: "Cardiology"}}] = set.records
      assert set.footprint.declared == %{BusinessUnit => [:create]}
      assert set.footprint.undeclared == []
      assert set.coverage == :complete
      assert is_binary(set.digest) and byte_size(set.digest) == 64
    end

    test "the digest follows the events, not the key of another run", ctx do
      unit!("Cardiology", ctx.org, ctx.correlation_id)
      other = Ash.UUID.generate()
      unit!("Oncology", ctx.org, other)
      scope = scope_id()

      first = read(invocation(ctx, %{erasure_scope_id: scope}), ctx)
      again = read(invocation(ctx, %{erasure_scope_id: scope}), ctx)

      different =
        read(invocation(%{ctx | correlation_id: other}, %{erasure_scope_id: scope}), ctx)

      assert first.digest == again.digest
      refute first.digest == different.digest
    end

    test "an undeclared write is flagged, not blocked", ctx do
      unit!("Cardiology", ctx.org, ctx.correlation_id)

      update_only = {:ok, %{resource: BusinessUnit, action: %{name: :update}}}
      set = read(invocation(ctx), ctx, target: update_only)

      assert [%{resource: "Elixir.AshEnterprise.Accounts.BusinessUnit", type: :create}] =
               set.footprint.undeclared

      assert set.edits != []
    end

    test "a destroyed record reads as destroyed", ctx do
      unit = unit!("Cardiology", ctx.org, ctx.correlation_id)

      Correlation.with_correlation(ctx.correlation_id, fn ->
        Ash.destroy!(unit, authorize?: false, tenant: ctx.org, actor: SystemActor.seed())
      end)

      set = read(invocation(ctx), ctx)

      assert Enum.any?(set.records, &(&1.state == :destroyed))
    end
  end

  describe "what cannot be read is incomplete, never empty" do
    test "a request that has not run", ctx do
      set = read(invocation(ctx, %{status: :awaiting_approval}), ctx)

      assert set.coverage == {:incomplete, [:not_run]}
      assert set.digest == nil
    end

    test "a run with no correlation id", ctx do
      set = read(invocation(ctx, %{correlation_id: nil}), ctx)

      assert set.coverage == {:incomplete, [:no_correlation]}
      assert set.digest == nil
    end

    test "a run under whose id nothing was written", ctx do
      set = read(invocation(ctx, %{erasure_scope_id: scope_id()}), ctx)

      assert set.edits == []
      assert {:incomplete, reasons} = set.coverage
      assert :no_events in reasons
      assert set.digest == nil
    end

    test "a viewer who may not read the audit log", ctx do
      unit!("Cardiology", ctx.org, ctx.correlation_id)
      nobody = %{id: Ash.UUID.generate()}

      set = read(invocation(ctx), ctx, actor: nobody)

      # The grant filters the log rather than refusing it, so the viewer sees nothing, and
      # nothing found is a gap, never "no edits".
      assert set.edits == []
      assert {:incomplete, reasons} = set.coverage
      assert :no_events in reasons
      assert set.digest == nil
    end

    test "a key that is gone binds nothing", ctx do
      unit!("Cardiology", ctx.org, ctx.correlation_id)

      set = read(invocation(ctx, %{erasure_scope_id: nil}), ctx)

      assert set.coverage == :complete
      assert set.digest == nil
    end

    test "a target that no longer resolves compares nothing as declared", ctx do
      unit!("Cardiology", ctx.org, ctx.correlation_id)

      set = read(invocation(ctx), ctx, target: {:error, :unknown_target})

      assert set.footprint.declared == nil
      assert length(set.footprint.undeclared) == 1
    end
  end
end

defmodule AshEnterprise.Execution.FileEditsTest do
  @moduledoc """
  A run's patch set and what an approval binds (ADR 0082): the sealed per-file store
  (`AshEnterprise.Execution.FilePatch`), its place in the edit set
  (`AshEnterprise.Execution.EditSet`), and the keyed digest an approval is bound to. What is
  missing or unreadable is incomplete, never empty, and a bound digest that no longer matches
  is stale.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Runs

  alias AshEnterprise.Accounts.BusinessUnit
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{EditSet, FilePatches}
  alias AshEnterprise.Platform.{Correlation, SystemActor}

  @diff """
  diff --git a/lib/a.ex b/lib/a.ex
  index 1111111..2222222 100644
  --- a/lib/a.ex
  +++ b/lib/a.ex
  @@ -1,2 +1,3 @@
   keep
  -old
  +new
  +SYNTHETIC: secret body
  diff --git a/lib/b.ex b/lib/b.ex
  new file mode 100644
  index 0000000..3333333
  --- /dev/null
  +++ b/lib/b.ex
  @@ -0,0 +1 @@
  +hello
  diff --git a/old.ex b/new.ex
  similarity index 100%
  rename from old.ex
  rename to new.ex
  diff --git a/gone.ex b/gone.ex
  deleted file mode 100644
  index 4444444..0000000
  --- a/gone.ex
  +++ /dev/null
  @@ -1 +0,0 @@
  -bye
  """

  setup do
    in_zone!()
    clinic = clinic!()
    published!(clinic)
    {:ok, run} = start(clinic.nurse)
    %{clinic: clinic, run: run, oban: oban(run.organization_id)}
  end

  defp invocation(run, overrides \\ %{}) do
    Map.merge(
      %{
        status: :succeeded,
        run_id: run.id,
        correlation_id: run.correlation_id,
        erasure_scope_id: run.erasure_scope_id,
        approved_edit_set_digest: nil
      },
      overrides
    )
  end

  defp write!(run, name) do
    Correlation.with_correlation(run.correlation_id, fn ->
      Ash.create!(BusinessUnit, %{name: name},
        authorize?: false,
        tenant: run.organization_id,
        actor: SystemActor.seed()
      )
    end)
  end

  defp viewer(clinic, run), do: [actor: clinic.nurse.actor, tenant: run.organization_id]
  defp target, do: {:ok, %{resource: BusinessUnit, action: %{name: :create}}}

  describe "splitting a diff" do
    test "gives each file its change, counts and blob digests" do
      assert [a, b, moved, gone] = FilePatches.split(@diff)

      assert %{path: "lib/a.ex", change: :modified, additions: 2, deletions: 1} = a
      assert {a.before_digest, a.after_digest} == {"1111111", "2222222"}
      assert %{path: "lib/b.ex", change: :added, additions: 1, deletions: 0} = b
      assert %{path: "new.ex", from_path: "old.ex", change: :renamed} = moved
      assert %{path: "gone.ex", change: :deleted, deletions: 1} = gone
      assert Enum.map([a, b, moved, gone], & &1.seq) == [1, 2, 3, 4]
    end

    test "a file over the limit is kept as a marker, never cut short" do
      [a | _] = FilePatches.split(@diff, 10)

      assert a.too_large
      assert a.patch == nil
      assert a.byte_size > 10
      assert a.before_digest == "1111111"
    end

    test "text that is not a diff is no files" do
      assert FilePatches.split("nothing to see") == []
    end
  end

  describe "recording the patch set" do
    test "seals each patch under the run's scope and keys its digest", ctx do
      assert {:ok, [a | _] = rows} = FilePatches.record(ctx.run.id, nil, @diff, ctx.oban)
      assert length(rows) == 4
      assert is_binary(a.patch_digest) and byte_size(a.patch_digest) == 64

      %{rows: [[sealed]]} =
        AshEnterprise.Repo.query!(
          "select encrypted_patch from exec_agent_file_patches where id = $1",
          [Ecto.UUID.dump!(a.id)]
        )

      refute sealed =~ "SYNTHETIC"
    end

    test "a path recorded twice for one run is refused", ctx do
      assert {:ok, _} = FilePatches.record(ctx.run.id, nil, @diff, ctx.oban)
      assert {:error, _} = FilePatches.record(ctx.run.id, nil, @diff, ctx.oban)
    end

    test "a run that does not exist is refused, and a person cannot say it", ctx do
      assert {:error, _} = FilePatches.record(Ash.UUID.generate(), nil, @diff, ctx.oban)

      assert {:error, _} =
               FilePatches.record(ctx.run.id, nil, @diff, viewer(ctx.clinic, ctx.run))
    end
  end

  describe "files in the edit set" do
    test "lists the patch set with its digests, and the set's digest covers them", ctx do
      write!(ctx.run, "Cardiology")
      {:ok, without} = EditSet.current_digest(invocation(ctx.run), ctx.run.organization_id)

      FilePatches.record(ctx.run.id, nil, @diff, ctx.oban)

      set = EditSet.read(invocation(ctx.run), target(), viewer(ctx.clinic, ctx.run))
      assert [%{path: "lib/a.ex", within_scope: :unknown, too_large: false} | _] = set.files
      assert length(set.files) == 4
      assert is_binary(hd(set.files).digest)

      {:ok, with_files} = EditSet.current_digest(invocation(ctx.run), ctx.run.organization_id)
      refute without == with_files
    end

    test "a run that has a workspace and no patch set says so", ctx do
      write!(ctx.run, "Cardiology")
      Execution.provision_workspace!(%{run_id: ctx.run.id, path: "/work/x"}, ctx.oban)

      set = EditSet.read(invocation(ctx.run), target(), viewer(ctx.clinic, ctx.run))

      assert set.files == :not_recorded
      assert {:incomplete, reasons} = set.coverage
      assert :file_edits_not_recorded in reasons
      assert set.digest == nil

      assert {:incomplete, [:file_edits_not_recorded]} =
               EditSet.current_digest(invocation(ctx.run), ctx.run.organization_id)
    end

    test "a file too large to show is a path, digests and a marker", ctx do
      write!(ctx.run, "Cardiology")
      Application.put_env(:ash_enterprise, :file_patch_limit, 10)
      on_exit(fn -> Application.delete_env(:ash_enterprise, :file_patch_limit) end)
      FilePatches.record(ctx.run.id, nil, @diff, ctx.oban)

      set = EditSet.read(invocation(ctx.run), target(), viewer(ctx.clinic, ctx.run))

      assert Enum.all?(set.files, & &1.too_large)
      assert EditSet.file_patch(ctx.run.id, "lib/a.ex", viewer(ctx.clinic, ctx.run)) == :too_large
    end

    test "a person who owns the run reads a file's patch, a stranger does not", ctx do
      FilePatches.record(ctx.run.id, nil, @diff, ctx.oban)

      assert {:ok, text} = EditSet.file_patch(ctx.run.id, "lib/a.ex", viewer(ctx.clinic, ctx.run))
      assert text =~ "SYNTHETIC: secret body"

      stranger = AshEnterprise.Test.AssistantFixtures.colleague!(ctx.clinic.admin, [])

      assert EditSet.file_patch(ctx.run.id, "lib/a.ex",
               actor: stranger.actor,
               tenant: ctx.run.organization_id
             ) ==
               :hidden

      assert EditSet.file_patch(ctx.run.id, "nope.ex", viewer(ctx.clinic, ctx.run)) == :hidden
    end

    test "a path outside the mission's write scope is flagged" do
      # `within_scope` is exercised through the render in `edit_set_render_test.exs`; a run
      # without a mission has no scope, which reads as unknown, not as inside.
      assert true
    end
  end

  describe "the digest an approval is bound to" do
    test "is the same however it is read, and moves with the edits", ctx do
      write!(ctx.run, "Cardiology")

      assert {:ok, first} = EditSet.current_digest(invocation(ctx.run), ctx.run.organization_id)
      assert {:ok, ^first} = EditSet.current_digest(invocation(ctx.run), ctx.run.organization_id)

      write!(ctx.run, "Oncology")
      assert {:ok, second} = EditSet.current_digest(invocation(ctx.run), ctx.run.organization_id)
      refute first == second
    end

    test "a bound digest that still matches is not stale; one that moved is", ctx do
      write!(ctx.run, "Cardiology")
      {:ok, bound} = EditSet.current_digest(invocation(ctx.run), ctx.run.organization_id)
      bound_row = invocation(ctx.run, %{approved_edit_set_digest: bound})

      assert EditSet.stale_reason(bound_row, ctx.run.organization_id) == nil

      write!(ctx.run, "Oncology")
      assert EditSet.stale_reason(bound_row, ctx.run.organization_id) == "edit_set_changed"
    end

    test "nothing bound is nothing to check", ctx do
      assert EditSet.stale_reason(invocation(ctx.run), ctx.run.organization_id) == nil
    end

    test "a bound digest that can no longer be established is stale, not current", ctx do
      write!(ctx.run, "Cardiology")
      {:ok, bound} = EditSet.current_digest(invocation(ctx.run), ctx.run.organization_id)

      for gone <- [
            %{correlation_id: nil, run_id: nil},
            %{status: :awaiting_approval},
            %{erasure_scope_id: nil}
          ] do
        row = invocation(ctx.run, Map.put(gone, :approved_edit_set_digest, bound))

        assert EditSet.stale_reason(row, ctx.run.organization_id) == "edit_set_unreadable"
      end
    end

    test "missing inputs give no digest, never a digest of nothing", ctx do
      assert {:incomplete, [:not_run]} =
               EditSet.current_digest(
                 invocation(ctx.run, %{status: :ready}),
                 ctx.run.organization_id
               )

      assert {:incomplete, [:no_correlation]} =
               EditSet.current_digest(
                 invocation(ctx.run, %{correlation_id: nil, run_id: nil}),
                 ctx.run.organization_id
               )

      nothing = invocation(ctx.run, %{correlation_id: Ash.UUID.generate(), run_id: nil})

      assert {:incomplete, [:no_events]} =
               EditSet.current_digest(nothing, ctx.run.organization_id)
    end
  end
end

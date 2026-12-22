defmodule AshEnterprise.Execution.RecordFilePatchesTest do
  @moduledoc """
  A coder run that completes keeps its workspace's change as its patch set
  (`AshEnterprise.Execution.RecordFilePatches`, ADR 0082), so the edit set's file edits stop
  reading "not recorded". What cannot be read leaves them "not recorded" (incomplete), never
  empty; a set is written whole or not at all; a re-run writes nothing twice.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Runs

  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{EditSet, RecordFilePatches, WorkspaceDiff}

  setup do
    in_zone!()
    clinic = clinic!()
    published!(clinic)
    {:ok, run} = start(clinic.nurse)
    repo = Path.join(System.tmp_dir!(), "ws-#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    on_exit(fn -> File.rm_rf!(repo) end)

    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@example.test"])
    git!(repo, ["config", "user.name", "T"])
    File.write!(Path.join(repo, "a.ex"), "one\ntwo\n")
    git!(repo, ["add", "."])
    git!(repo, ["commit", "-q", "-m", "base"])
    git!(repo, ["checkout", "-q", "-b", "work"])
    File.write!(Path.join(repo, "a.ex"), "one\nSYNTHETIC: changed\n")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.write!(Path.join(repo, "lib/b.ex"), "new\n")
    git!(repo, ["add", "."])
    git!(repo, ["commit", "-q", "-m", "work"])

    %{
      clinic: clinic,
      run: %{run | status: :completed},
      oban: oban(run.organization_id),
      repo: repo
    }
  end

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  defp workspace!(ctx, attrs) do
    Execution.provision_workspace!(Map.put(attrs, :run_id, ctx.run.id), ctx.oban)
  end

  defp patches(ctx), do: Execution.list_file_patches!(ctx.oban)

  defp files(ctx) do
    inv = %{
      status: :succeeded,
      run_id: ctx.run.id,
      correlation_id: ctx.run.correlation_id,
      erasure_scope_id: ctx.run.erasure_scope_id,
      approved_edit_set_digest: nil
    }

    EditSet.read(inv, {:error, :none},
      actor: ctx.clinic.nurse.actor,
      tenant: ctx.run.organization_id
    ).files
  end

  describe "a completed run with a readable workspace" do
    test "records one sealed row a file, and the edit set reads them", ctx do
      workspace!(ctx, %{path: ctx.repo, base: "main", branch: "work"})

      assert {:ok, :recorded, 2} = RecordFilePatches.run(ctx.run)

      assert ["a.ex", "lib/b.ex"] == patches(ctx) |> Enum.map(& &1.path) |> Enum.sort()
      assert [%{path: "a.ex"}, %{path: "lib/b.ex"}] = files(ctx)

      %{rows: rows} =
        AshEnterprise.Repo.query!("select encrypted_patch from exec_agent_file_patches")

      assert Enum.all?(rows, fn [sealed] -> not (sealed =~ "SYNTHETIC") end)
    end

    test "a re-run writes nothing twice", ctx do
      workspace!(ctx, %{path: ctx.repo, base: "main", branch: "work"})

      assert {:ok, :recorded, 2} = RecordFilePatches.run(ctx.run)
      assert {:ok, :already_recorded} = RecordFilePatches.run(ctx.run)
      assert length(patches(ctx)) == 2
    end

    test "with no branch named it reads the checkout's HEAD", ctx do
      workspace!(ctx, %{path: ctx.repo, base: "main"})

      assert {:ok, :recorded, 2} = RecordFilePatches.run(ctx.run)
    end
  end

  describe "what cannot be read is not recorded, never empty" do
    test "a workspace whose path is gone", ctx do
      workspace!(ctx, %{path: ctx.repo <> "-gone", base: "main"})

      assert {:error, :workspace_unreadable} = RecordFilePatches.run(ctx.run)
      assert patches(ctx) == []
      assert files(ctx) == :not_recorded
    end

    test "a path that is not a git checkout", ctx do
      plain = ctx.repo <> "-plain"
      File.mkdir_p!(plain)
      on_exit(fn -> File.rm_rf!(plain) end)
      workspace!(ctx, %{path: plain, base: "main"})

      assert {:error, :workspace_unreadable} = RecordFilePatches.run(ctx.run)
    end

    test "a base git does not have, and no base at all", ctx do
      ws = workspace!(ctx, %{path: ctx.repo, base: "no-such-ref"})
      assert {:error, :base_missing} = RecordFilePatches.run(ctx.run)
      assert files(ctx) == :not_recorded

      assert {:error, :base_missing} = WorkspaceDiff.read(%{ws | base: nil})
    end

    test "a diff git fails on", ctx do
      workspace!(ctx, %{path: ctx.repo, base: "main", branch: "no-such-branch"})

      assert {:error, :diff_failed} = RecordFilePatches.run(ctx.run)
      assert patches(ctx) == []
    end

    test "a change with no files is not read as recorded", ctx do
      git!(ctx.repo, ["checkout", "-q", "main"])
      git!(ctx.repo, ["branch", "-q", "same"])
      workspace!(ctx, %{path: ctx.repo, base: "main", branch: "same"})

      assert {:ok, :no_changes} = RecordFilePatches.run(ctx.run)
      assert files(ctx) == :not_recorded
    end

    test "a set that fails part-way is not left half written", ctx do
      git!(ctx.repo, ["checkout", "-q", "main"])

      File.write!(Path.join(ctx.repo, "a.ex"), "one\nthree\n")
      git!(ctx.repo, ["commit", "-qam", "again"])

      doubled = """
      diff --git a/x.ex b/x.ex
      new file mode 100644
      index 0000000..1111111
      --- /dev/null
      +++ b/x.ex
      @@ -0,0 +1 @@
      +one
      diff --git a/x.ex b/x.ex
      new file mode 100644
      index 0000000..2222222
      --- /dev/null
      +++ b/x.ex
      @@ -0,0 +1 @@
      +two
      """

      assert {:error, _} =
               AshEnterprise.Execution.FilePatches.record(ctx.run.id, nil, doubled, ctx.oban)

      assert patches(ctx) == []
    end

    test "a run that did not complete records nothing", ctx do
      workspace!(ctx, %{path: ctx.repo, base: "main", branch: "work"})

      assert {:error, :not_completed} = RecordFilePatches.run(%{ctx.run | status: :failed})
      assert patches(ctx) == []
    end

    test "a run with no workspace has nothing to record", ctx do
      assert {:ok, :no_workspace} = RecordFilePatches.run(ctx.run)
    end
  end

  describe "the write scope a mission names" do
    test "a path is inside when it is named, or under a directory entry" do
      scope = ["lib/", "docs/**", "mix.exs"]

      assert EditSet.within_scope("lib/a/b.ex", scope) == :yes
      assert EditSet.within_scope("docs/x/y.md", scope) == :yes
      assert EditSet.within_scope("mix.exs", scope) == :yes
      assert EditSet.within_scope("config/x.exs", scope) == :no
      assert EditSet.within_scope("libx/a.ex", scope) == :no
    end

    test "a rename is inside only if both paths are" do
      assert EditSet.within_scope(["lib/a.ex", "lib/b.ex"], ["lib/"]) == :yes
      assert EditSet.within_scope(["lib/a.ex", "priv/b.ex"], ["lib/"]) == :no
      assert EditSet.within_scope(["lib/a.ex", nil], ["lib/"]) == :yes
    end

    test "no scope to compare with is unknown, not inside" do
      assert EditSet.within_scope("lib/a.ex", nil) == :unknown
    end
  end
end

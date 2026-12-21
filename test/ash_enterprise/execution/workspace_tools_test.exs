defmodule AshEnterprise.Execution.WorkspaceToolsTest do
  @moduledoc """
  A coder run's workspace and tools (ADR 0056, ADR 0082): a git checkout made for the run,
  list, read and edit tools that stay inside it, and a sealed journal row for each call with
  the keyed digests of what an edit changed.
  """

  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Runs

  require Ash.Query

  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{ToolCall, ToolJournal, Workspaces, WorkspaceTools}

  setup do
    in_zone!()
    clinic = clinic!()
    published!(clinic)
    {:ok, run} = start(clinic.nurse)

    base = Path.join(System.tmp_dir!(), "ws-#{System.unique_integer([:positive])}")
    source = Path.join(base, "source")
    File.mkdir_p!(source)
    git!(source, ["init", "--quiet", "-b", "main"])
    File.write!(Path.join(source, "a.txt"), "one\ntwo\n")
    File.mkdir_p!(Path.join(source, "lib"))
    File.write!(Path.join(source, "lib/b.ex"), "defmodule B, do: nil\n")
    git!(source, ["add", "."])

    git!(source, [
      "-c",
      "user.name=t",
      "-c",
      "user.email=t@example.com",
      "commit",
      "--quiet",
      "-m",
      "init"
    ])

    on_exit(fn -> File.rm_rf(base) end)

    {:ok, workspace} = Workspaces.provision(run, source: source, root: Path.join(base, "work"))
    %{clinic: clinic, run: run, workspace: workspace, base: base, source: source}
  end

  defp git!(dir, args), do: {_, 0} = System.cmd("git", ["-C", dir | args], stderr_to_stdout: true)

  defp call(%{clinic: clinic, run: run}, action, args) do
    WorkspaceTools
    |> Ash.ActionInput.for_action(action, args,
      actor: clinic.nurse.actor,
      tenant: run.organization_id,
      context: %{ash_agent: %{run_id: run.id}}
    )
    |> Ash.run_action()
  end

  defp rows_of(run) do
    ToolCall
    |> Ash.Query.filter(run_id == ^run.id)
    |> Ash.Query.sort(seq: :asc)
    |> Ash.read!(authorize?: false, tenant: run.organization_id)
  end

  test "provisioning clones the source onto the run's branch and records it ready", ctx do
    ws = ctx.workspace
    assert {ws.status, ws.branch} == {:ready, "run/" <> ctx.run.id}
    assert File.read!(Path.join(ws.path, "a.txt")) == "one\ntwo\n"
    assert ws.base =~ ~r/^[0-9a-f]{40}$/
  end

  test "a source that is no repository leaves a failed row and no directory", ctx do
    {:ok, run2} = start(ctx.clinic.nurse)

    assert {:error, _} =
             Workspaces.provision(run2, source: Path.join(ctx.base, "nope"), root: ctx.base)

    refute File.exists?(Path.join(ctx.base, run2.id))
  end

  test "list and read answer, and each call is journaled in order", ctx do
    assert {:ok, %{"files" => ["a.txt", "lib/b.ex"]}} = call(ctx, :list_files, %{})
    assert {:ok, %{"files" => ["lib/b.ex"]}} = call(ctx, :list_files, %{path: "lib"})

    assert {:ok, %{"content" => "one\ntwo\n", "digest" => digest}} =
             call(ctx, :read_file, %{path: "a.txt"})

    assert is_binary(digest)
    rows = rows_of(ctx.run)

    assert Enum.map(rows, &{&1.seq, &1.tool, &1.status}) ==
             [{1, "list_files", :ok}, {2, "list_files", :ok}, {3, "read_file", :ok}]

    assert Enum.at(rows, 2).paths == ["a.txt"]
    assert Enum.at(rows, 2).workspace_id == ctx.workspace.id
  end

  test "an edit changes the file once, journals the keyed digests and refuses a stale one", ctx do
    {:ok, %{"digest" => read}} = call(ctx, :read_file, %{path: "a.txt"})

    assert {:ok, %{"digest" => after_digest}} =
             call(ctx, :edit_file, %{path: "a.txt", old: "two", new: "2", digest: read})

    assert File.read!(Path.join(ctx.workspace.path, "a.txt")) == "one\n2\n"
    assert after_digest != read

    edit = rows_of(ctx.run) |> List.last()
    assert {edit.tool, edit.status} == {"edit_file", :ok}
    assert {edit.digest_before, edit.digest_after} == {read, after_digest}

    # the same digest again: the file has moved on
    assert {:ok, %{"status" => "refused", "reason" => reason}} =
             call(ctx, :edit_file, %{path: "a.txt", old: "one", new: "1", digest: read})

    assert reason =~ "changed since"
    assert File.read!(Path.join(ctx.workspace.path, "a.txt")) == "one\n2\n"
    assert rows_of(ctx.run) |> List.last() |> Map.get(:status) == :refused
  end

  test "the digests are keyed, never the bare hash of the content", ctx do
    {:ok, %{"digest" => digest}} = call(ctx, :read_file, %{path: "a.txt"})
    bare = :crypto.hash(:sha256, "one\ntwo\n") |> Base.encode16(case: :lower)
    assert digest != bare
    assert {:ok, ^digest} = ToolJournal.digest(ctx.run, "one\ntwo\n")
  end

  test "edits that match nothing or twice, and create over an existing file, change nothing",
       ctx do
    assert {:ok, %{"reason" => "the text to replace is not in the file"}} =
             call(ctx, :edit_file, %{path: "a.txt", old: "zzz", new: "x"})

    File.write!(Path.join(ctx.workspace.path, "a.txt"), "x x\n")

    assert {:ok, %{"reason" => "the text to replace is in the file more than once"}} =
             call(ctx, :edit_file, %{path: "a.txt", old: "x", new: "y"})

    assert {:ok, %{"status" => "refused"}} =
             call(ctx, :edit_file, %{path: "a.txt", old: "", new: "new"})

    assert File.read!(Path.join(ctx.workspace.path, "a.txt")) == "x x\n"
  end

  test "an empty old creates a file that does not exist", ctx do
    assert {:ok, %{"bytes" => 6}} =
             call(ctx, :edit_file, %{path: "n/c.txt", old: "", new: "fresh\n"})

    assert File.read!(Path.join(ctx.workspace.path, "n/c.txt")) == "fresh\n"
    created = rows_of(ctx.run) |> List.last()
    assert {created.digest_before, is_binary(created.digest_after)} == {nil, true}
  end

  test "paths outside the checkout are refused and write nothing", ctx do
    for path <- ["../x", "/etc/passwd", ".git/config", "lib/../../x"] do
      assert {:ok, %{"status" => "refused"}} =
               call(ctx, :edit_file, %{path: path, old: "", new: "x"})

      assert {:ok, %{"status" => "refused"}} = call(ctx, :read_file, %{path: path})
    end

    refute File.exists?(Path.join(Path.dirname(ctx.workspace.path), "x"))
  end

  test "a link that leaves the checkout is not followed", ctx do
    outside = Path.join(ctx.base, "secret.txt")
    File.write!(outside, "secret")
    File.ln_s!(outside, Path.join(ctx.workspace.path, "link.txt"))
    File.ln_s!(ctx.base, Path.join(ctx.workspace.path, "dir"))

    assert {:ok, %{"status" => "refused"}} = call(ctx, :read_file, %{path: "link.txt"})
    assert {:ok, %{"status" => "refused"}} = call(ctx, :read_file, %{path: "dir/secret.txt"})
    assert {:ok, %{"files" => files}} = call(ctx, :list_files, %{})
    refute "link.txt" in files
  end

  test "the journal's arguments and result are sealed", ctx do
    call(ctx, :edit_file, %{path: "a.txt", old: "two", new: "SECRET-TEXT"})
    [%{id: id} | _] = rows_of(ctx.run) |> Enum.reverse()

    {:ok, %{rows: [[args, result]]}} =
      AshEnterprise.Repo.query(
        "select encrypted_args::text, encrypted_result::text from exec_agent_tool_calls where id = $1",
        [Ecto.UUID.dump!(id)]
      )

    refute args =~ "SECRET-TEXT"
    refute result =~ "SECRET-TEXT"
  end

  test "a call that names no run does nothing", ctx do
    assert {:error, _} =
             WorkspaceTools
             |> Ash.ActionInput.for_action(:list_files, %{},
               actor: ctx.clinic.nurse.actor,
               tenant: ctx.run.organization_id
             )
             |> Ash.run_action()

    assert rows_of(ctx.run) == []
  end

  test "a run with no ready workspace is told so", ctx do
    {:ok, other} = start(ctx.clinic.nurse)

    assert {:error, _} =
             call(%{ctx | run: other}, :list_files, %{})
  end

  test "tearing down removes the directory and records it", ctx do
    {:ok, torn} = Workspaces.tear_down(ctx.workspace, root: Path.join(ctx.base, "work"))
    assert torn.status == :torn_down
    refute File.exists?(ctx.workspace.path)

    assert {:error, :outside_root} =
             Workspaces.tear_down(%{ctx.workspace | path: "/tmp"},
               root: Path.join(ctx.base, "work")
             )

    assert Execution.list_workspaces!(authorize?: false, tenant: ctx.run.organization_id) != []
  end
end

defmodule AshEnterprise.Execution.WorkspaceTools do
  @moduledoc """
  The tools a coder run works in its workspace with (ADR 0056, ADR 0082): `list_files`,
  `read_file` and `edit_file`, on paths relative to the checkout
  (`AshEnterprise.Execution.Workspaces`). A resource with no table, as
  `AshEnterprise.Agents.ToolCall` is: its actions are the targets an agent version lists in its
  `tools`.

  Each call is made for the run named by the invocation it runs as, in that run's ready
  workspace, and journaled to `AshEnterprise.Execution.ToolCall` when it ends, with the keyed
  digests of the file before and after an edit (`AshEnterprise.Execution.ToolJournal`). The
  journal's arguments and result are sealed under the run's erasure scope. The checkout itself
  is not: it is the host's disk, removed with the workspace.

  `edit_file` replaces one occurrence of `old` with `new` (`old` empty creates a file), and
  refuses a stale `digest`: the one `read_file` gave. The write footprint is the journal row;
  the file is outside every record. `AshEnterprise.Execution.WorkspaceDiff` reads what the run
  changed when it completes, and it is kept as the run's patch set
  (`AshEnterprise.Execution.RecordFilePatches`).

  The role agents hold none of these yet; an agent that needs them lists them in its `tools`.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Execution,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    self_service: [:list_files, :read_file, :edit_file],
    extra_extensions: [AshAgent.Effects]

  resource do
    require_primary_key? false
  end

  effects do
    action :list_files,
      kind: :read,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :inspect,
      edits: [{AshEnterprise.Execution.ToolCall, [:create]}]

    action :read_file,
      kind: :read,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :inspect,
      edits: [{AshEnterprise.Execution.ToolCall, [:create]}]

    action :edit_file,
      kind: :edit,
      destructive?: false,
      idempotent?: false,
      open_world?: false,
      intent: :execute,
      edits: [{AshEnterprise.Execution.ToolCall, [:create]}]
  end

  actions do
    action :list_files, :map do
      description "The files of your workspace, relative to its root, optionally under one directory."

      argument :path, :string do
        public? true
        constraints max_length: 1024
        description "A directory of the workspace; leave out for all of it."
      end

      run AshEnterprise.Execution.Actions.WorkspaceCall
    end

    action :read_file, :map do
      description "The text of one file of your workspace, and its digest."

      argument :path, :string, allow_nil?: false, public?: true, constraints: [max_length: 1024]

      run AshEnterprise.Execution.Actions.WorkspaceCall
    end

    action :edit_file, :map do
      description """
      Replace one occurrence of `old` with `new` in a file of your workspace. `old` must match
      exactly once; leave it empty to create a file that does not exist. Pass the `digest` read_file
      gave you and the edit is refused if the file changed since.
      """

      argument :path, :string, allow_nil?: false, public?: true, constraints: [max_length: 1024]
      argument :old, :string, public?: true, constraints: [allow_empty?: true, trim?: false]
      argument :new, :string, public?: true, constraints: [allow_empty?: true, trim?: false]
      argument :digest, :string, public?: true, constraints: [max_length: 128]

      run AshEnterprise.Execution.Actions.WorkspaceCall
    end
  end
end

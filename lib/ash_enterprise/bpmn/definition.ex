defmodule AshEnterprise.Bpmn.Definition do
  @moduledoc """
  A published BPMN document, compiled into an immutable versioned graph.

  Audited, because publishing one is a governance act: it changes how a business process
  behaves for everyone it applies to, without a deploy, and "who changed the approval chain
  and when" is a question an auditor asks first.
  """

  use AshBpmn.Resources.Definition,
    domain: AshEnterprise.Bpmn,
    repo: AshEnterprise.Repo,
    table: "bpmn_definitions",
    # Without its own engine bypass: the platform's, narrowed by `EngineReach`, is the
    # engines' only one, so nothing they mark reaches a human_only action (ADR 0059).
    policies?: false,
    base: AshEnterprise.Platform.Resource,
    base_opts: [
      ownership: :organization_owned,
      # A definition has its own `draft -> published -> retired` lifecycle, and
      # `ash_state_machine` allows exactly one state attribute per resource. The platform's
      # `lifecycle_status` would be a second one.
      lifecycle?: false,
      audit?: true,
      # Immutable once published, so there is nothing for soft delete to mean: `retire` is the
      # deliberate end of a definition's life and it keeps the row, because instances pinned
      # to it are still running.
      archival?: false
    ]

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  calculations do
    calculate :status_mark, :atom, AshEnterprise.Artifacts.StatusMark do
      public? true
      constraints one_of: [:proposed, :admitted, :stale]

      description "Whether this version is in force: proposed, admitted (in force) or stale (out of force)."
    end
  end

  greenmask do
    keep(:xml,
      because:
        "a tenant's process design, not personal data; sensitive? keeps it out of log lines, and a copy without it runs no process"
    )
  end
end

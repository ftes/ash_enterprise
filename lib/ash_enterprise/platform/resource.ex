defmodule AshEnterprise.Platform.Resource do
  @moduledoc """
  The base resource. **Every resource in this application uses it.**

  This is where "batteries included" actually lives. Audit, telemetry,
  ownership, tenancy, soft delete and authorization are consequences of using
  this module — not per-resource chores that decay under deadline. See
  `docs/manifesto/04-batteries-are-inherited.md` for the argument.

      defmodule AshEnterprise.Accounts.Team do
        use AshEnterprise.Platform.Resource,
          domain: AshEnterprise.Accounts,
          cdm_entity: "Team"

        attributes do
          attribute :name, :string, allow_nil?: false, public?: true
        end
      end

  The machinery and every per-resource option (`:ownership`, `:human_only`,
  `:secured_fields`, `:facade?` and the rest) are `AshPlatform.Resource`'s (ADR 0087).
  This module is the application's declaration of its base:

  | Base option | Here |
  |---|---|
  | `:event_log` | `AshEnterprise.Audit.EventLog`, the one central log (ADR 0002) |
  | `:audit_changes` | `AshEnterprise.Platform.Changes.StampCorrelation`: the request's correlation id on every audit event; `AshEnterprise.Worlds.Changes.KeepToWorld`: a write asked for in a scenario stays in it (ADR 0080); `AshEnterprise.Audit.Changes.AuditLockBeforeCreate`: a create takes the audit lock before its row |
  | `:extensions` | `AshAdmin.Resource`; `AshOpenLineage.Extension` (ADR 0012); `AshGreenmask.Resource` (ADR 0032) |
  | `:tenant_references` | `AshEnterprise.Platform.TenantReferences`: a person refers only to rows of their own tenant |
  | `:lineage` | `AshEnterprise.Lineage.Transport`, a silent no-op until `:http_base_url` is configured |
  | `:engines` | the `ash_bpmn` and `ash_decisions` interaction checks (ADR 0009) |
  """

  use AshPlatform.Resource,
    event_log: AshEnterprise.Audit.EventLog,
    audit_changes: [
      AshEnterprise.Platform.Changes.StampCorrelation,
      AshEnterprise.Worlds.Changes.KeepToWorld,
      # After the stamp, which gives the lock its key.
      AshEnterprise.Audit.Changes.AuditLockBeforeCreate
    ],
    extensions: [
      AshAdmin.Resource,
      AshOpenLineage.Extension,
      AshGreenmask.Resource
    ],
    tenant_references: AshEnterprise.Platform.TenantReferences,
    lineage: AshEnterprise.Lineage.Transport,
    engines: [AshBpmn.Checks.AshBpmnInteraction, AshDecisions.Checks.AshDecisionsInteraction]
end

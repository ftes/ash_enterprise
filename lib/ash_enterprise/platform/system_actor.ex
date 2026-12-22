defmodule AshEnterprise.Platform.SystemActor do
  @moduledoc """
  This application's system actors: the named non-human actors, for work with no user
  behind it (`AshPlatform.SystemActor`).

  Every write in this system is attributed. When there is no human (an Oban trigger
  firing a scheduled action, an event replay, a data migration, an embedding refresh)
  the actor is one of these, and the audit log records *which* one in `system_actor`
  rather than leaving `user_id` null.

  ## Usage

      Ash.create!(changeset, actor: AshEnterprise.Platform.SystemActor.oban())

  Each function returns `%AshPlatform.SystemActor{}`. `oban` is the one actor a
  `machinery_only` action admits (ADR 0059), and `ai` is an attribution label with no
  authority (ADR 0043).
  """

  use AshPlatform.SystemActor,
    actors: [
      oban: "Background job runner (AshOban triggers and scheduled actions).",
      replay: "Event replay rebuilding resource state from the audit log.",
      migration: "A data migration or backfill.",
      seed: "Database seeding, including the initial tenant bootstrap.",
      ai:
        "An attribution label for model-driven work with no human actor. No authority of its " <>
          "own (ADR 0043): it never bypasses grants and resolves to an empty actor context. " <>
          "Model-driven work runs as the person whose request it serves, or as an automation " <>
          "principal holding grant rows; it is never the actor of an admission.",
      process:
        "The business process engine, resolving who may act on a task or advancing a token " <>
          "long after the request that started the process. A human decision inside a process " <>
          "is still attributed to the human.",
      projection:
        "The strangler projector, copying a write made in the legacy application into a table " <>
          "this one owns. Deliberately not a person: the change was really made by a process " <>
          "this application cannot see, and the audit trail should say so rather than borrow a " <>
          "name from whoever happened to be signed in.",
      proposer:
        "A proposer writing proposal rows (ADR 0047): the commitment sweep's action-item " <>
          "proposals and its scan records (`AshEnterprise.Canonical.Commitments`). It proposes " <>
          "and never decides: accepting or dismissing a proposal is the owner's own act, and " <>
          "those updates refuse every actor that is not a person.",
      lineage:
        "The lineage store, recording the OpenLineage run events every write and sync emits " <>
          "(`AshEnterprise.Lineage.Store`). It writes the lineage tables and nothing else.",
      sign_in:
        "The sign-in doors (password, password reset, confirmation, API key), recording who " <>
          "was admitted or refused (`AshEnterprise.Security.AuthenticationAudit`). It writes " <>
          "authentication events and nothing else.",
      system: "Generic fallback. Prefer a specific actor above; this one tells an auditor little."
    ],
    machinery: :oban,
    unprivileged: [:ai]

  @type t :: AshPlatform.SystemActor.t()
end

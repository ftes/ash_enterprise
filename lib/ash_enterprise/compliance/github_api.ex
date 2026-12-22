defmodule AshEnterprise.Compliance.GithubApi do
  @moduledoc """
  GitHub's declared operations (`AshOperations`, ADR 0063) for the repository-settings
  producer: one generic action and one code interface per operation, against the REST
  API's OpenAPI document vendored and pinned by sha-256 in the `ash_operations_github`
  pack (`AshOperationsGithub.Api`), with `AshOperationsGithub.Transport` as GitHub's
  only HTTP client — its token is a runtime secret read on every call
  (`config/runtime.exs`).

  | Operation | What it reads |
  |---|---|
  | `get_repository` | One repository, for its default branch |
  | `list_branch_rules` | The rules every ruleset applies to one branch |
  | `get_repository_ruleset` | One repository ruleset, for its bypass actors |
  | `get_organization_ruleset` | One organisation ruleset, for its bypass actors |
  | `get_branch_protection` | A branch's classic branch protection (`404`: none) |

  Reads only. Every operation is a `get` and so idempotent: a 5xx or a timeout retries
  inside the transport, and a `429` honours `Retry-After` (`AshOperations.Retry`). No
  parameter carries a credential: the token belongs to the transport, a runtime secret
  read on every call. Errors come back typed (`AshOperations.Error`): the caller branches
  on `reason` — `:not_found` on `get_branch_protection` means no classic protection — and
  never on a status it parsed out of a body.

  A gateway, not a store: `Ash.DataLayer.Simple` with the platform's machinery off
  (`policies?: false`), like the ontology overlay. The evidence sweep is trusted
  machinery; what it records, the runner authorizes.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Compliance,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    lineage?: false,
    policies?: false,
    extensions: [AshOperations]

  # Generic actions only and no rows, but the platform's system attributes are still
  # fields, which trips Ash's primary-key check for stored resources.
  resource do
    require_primary_key? false
  end

  use AshOperationsGithub.Api, transport: AshOperationsGithub.Transport
end

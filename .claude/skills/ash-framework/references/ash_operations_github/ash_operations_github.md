# Rules for working with AshOperationsGithub

## Understanding AshOperationsGithub

AshOperationsGithub declares GitHub's read operations for [`AshOperations`](https://github.com/lukegalea/ash_operations)
resources: the REST API's OpenAPI document vendored under `priv/vendor/github/`, one HTTP
transport, and a resource macro that injects the `operations` block. Read the module docs of
`AshOperationsGithub.Api` before declaring anything.

## Declaring the operations

- A host resource adds `extensions: [AshOperations]` to its `use Ash.Resource`, then
  `use AshOperationsGithub.Api, transport: AshOperationsGithub.Transport`. The macro injects
  the `operations do ... end` block; the host declares the resource, its data layer, its
  domain and its policies.
- Never edit `priv/vendor/github/openapi.json` by hand. Re-pin the vendored spec by replacing
  the file, re-checking the declarations, and moving `spec_sha256` in the same change.
- The transport's token is the host's runtime secret, read on every call from
  `config :ash_operations_github, :transport`. It is never a parameter of an operation.
- The package ships read operations only. A write needs its own review of the spec's
  endpoint before it is declared.

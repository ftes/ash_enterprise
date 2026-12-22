# Rules for working with AshOperations

## Understanding AshOperations

AshOperations is a Spark extension for Ash resources. An `operations do ... end` section declares
a provider's HTTP operations; each becomes one generic action (returning the decoded body as a map)
and a code interface function of the same name. Read the module docs of `AshOperations` before
declaring anything.

## Declaring operations

- Every operation needs a method, a path and its params. `{placeholder}` path segments need an
  `in: :path` param, and the reverse.
- `in: :body` params need `request :json`; `in: :part` params need `request :multipart`; a `get`
  sends no body.
- Declare `param :x, :type, as: "providerName"` when the wire name differs from the argument name.
- A list-valued query param repeats its key (`?ids=a&ids=b`). When the provider's spec says
  `style: form, explode: false`, declare `param :ids, {:array, :string}, explode: false` to send
  one comma-joined value (`?ids=a,b`). The param must be a list type; never join the list
  yourself. A call whose list has an element containing a comma is refused (reason
  `:bad_request`, `provider_code` `invalid_query_param:<name>`) and nothing is sent.
- An `in: :context` param never goes on the wire: the transport reads it from
  `meta.call.context_params` (to choose a per-call URL or credential).
- Use `response :binary` for downloads and `response :none` when the body is not wanted.
- Do not declare a param named like a credential (key, token, secret, authorization, bearer).
  The compiler refuses it. The transport owns the credential.

## Spec pinning

- Vendor the provider's OpenAPI 3.x JSON, set `spec` and `spec_sha256`. `spec` is a path, or a
  `{:priv, :otp_app, "path"}` tuple when the spec is vendored inside a package (resolved against
  that application's `priv` directory). After a provider change,
  review the diff, re-check the declarations, then update the pin. Never update the pin alone.
- With a `spec`, a list query param the spec lists as an array must match it: the spec's `style`
  must be `form`, and `explode` must be what the spec says (`true` unless it states `false`).
  Compilation fails otherwise. A param the spec lists as a scalar, or not at all, is not checked.
- Without a published spec, give every operation `documented_at` with the documentation URL.

## Execution context

- Every call states its execution context in the action's context:
  `Provider.Api.list_files(%{}, actor: actor, context: %{execution_context: :live})`. The values
  are `:live`, `:scenario`, `:eval` and `:shadow` (or their names as strings, for job args).
- Set it where the work starts, from what started it (a live request or job, a scenario run, an
  evaluation), and pass it on to every call that work makes. Never take it from user input.
- Only `:live` reaches the provider. In any other context the section's `stub` answers, or the
  call fails with reason `:effect_refused` (`provider_code` `"not_live"`).
- A missing, unknown or unreadable context is refused with `:effect_refused` (`provider_code`
  `"execution_context_missing"`, `"execution_context_unknown"` or
  `"execution_context_unreadable"`), even with a stub declared. Never default it to `:live`; fix
  the caller.
- A `stub` implements `AshOperations.Transport`, answers from the request and `meta` alone, and
  never makes a network call (never `use AshOperations.Http` for it). The disclosure gate is still
  asked before it.

## Idempotency and ambiguity

- `get`, `put` and `delete` default to idempotent; `post` and `patch` do not.
- A non-idempotent operation must set `reconcile_with :some_list_read` or `reconcile_with :none`.
- On `{:error, %AshOperations.Error{reason: :ambiguous}}`, never re-send. Wait for the provider's
  settle window, then call `AshOperations.Reconcile.find/5` with the same execution context.
- On `:rate_limited`, use `retry_after_ms` to schedule a later attempt instead of sleeping.
- A `:bad_request` with no `status` was never sent: an argument could not go on the wire, and
  `provider_code` names it (`invalid_path_param:<name>`, `invalid_query_param:<name>`,
  `invalid_part:<name>`). Fix the caller; do not retry.

## Transports

- Write one transport per provider with `use AshOperations.Http`. Implement `config/0`, or
  `config/1` when the destination or credential depends on the call (`meta.call` holds the actor,
  tenant and `in: :context` params); override `classify/1` to read the provider's error code and
  request id. Never copy a message or body into the classification, and never copy `meta.call`
  into telemetry or an error. Correlate a call by `meta.correlation_id` (a UUID, on telemetry and
  on every error), never by anything in `meta.call`.
- Implement `sign/3` to sign a request: it receives the exact body bytes sent and returns headers.
- Set `redirect: false` in the config when sending to an address you vetted yourself.
- In tests, pass `req_options: [plug: {Req.Test, MyTransport}]` and a `sleep:` function.

## Signed links

- A link a provider answers with (a presigned S3 or signed GCS URL) is storage, not an operation:
  never declare it and never fetch it through a transport, which would send the provider's
  credential. Fetch it with `AshOperations.SignedLink.fetch/2`.
- Pass an `allowed?` that names the provider's host and bucket, not just any `https` host.
- Never log, store or return the link: whoever holds it reads the file.
- It retries nothing. Retry in the caller's job; on `:expired`, ask the provider for a new link.

## Disclosure

- Mark operations that send classified data `discloses? true` and set `disclosure_gate`. The action
  then requires `disclosure_ref`; the gate decides from your own records, never from the payload.

## Webhooks

- A webhook is a nudge. Implement `AshOperations.Webhook.Provider`: verify the exact signed bytes,
  return a redelivery-stable dedup key, enqueue ids only. Never act on payload values.
- A provider that posts a batch of events as one JSON array declares `payload_shape/0` as `:array`;
  its `dedup_key/2` and `enqueue/2` then receive the list. Dedup each event on its own id as well,
  since a batch can be redelivered with other events in it.
- Verify with `AshOperations.Webhook.Signature`: `valid_hex?/3` for an HMAC-SHA256 under a shared
  secret, `valid_ecdsa_sha256?/3` for an ECDSA signature under the provider's public key, and
  `fresh?/3` for the timestamp. Read secrets and keys from the environment on every request.

## Operator surfaces

- Instantiate the delivery record with `use AshOperations.Resources.Delivery` on the host's own
  resource, then `mix ash.codegen`. Never store a webhook body or headers on it; no action accepts
  them.
- Record deliveries with the `record` action; it is idempotent on `(provider, dedup_key)`.
- Bind the surface in the web layer with `use AshOperations.A2ui.Deliveries, resource: ...`, never
  inside a resource. ash_a2ui is optional; `reconcile_action:` names the host's own action, which
  must take a `:reason` argument and reads the provider rather than replaying anything.

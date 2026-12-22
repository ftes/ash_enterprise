# ADR 0046 — The declaration is the output contract

- **Status:** accepted, not built (2026-09-28)
- **Date:** 2026-09-28
- **Amended 2026-09-28 (operator answers):** related work cited neutrally; the generative instruments are in-zone
  runtimes only
- **Status 2026-12-04:** item 4 built for the helper console's classifier, and item 1's MCP `outputSchema` published
  for the first typed tool, on `ash_ai` 1.5.6 (S1-110). See [Status notes](#status-notes); the rest is not built

## Context

[ADR 0039](0039-judgments-are-declared-questions.md) made the Ash declaration the source of every System One
question: options come from constraints, so a model cannot choose an option the schema does not have. The generative
rung ([ADR 0038](0038-models-observe-declarations-decide.md)'s ladder) was left without the same discipline. Its
output — an extracted limit, a proposed citation, a composed surface — has a shape, and something has to say what that
shape is, where it is enforced, and what enforcing it does and does not prove.

A proposal in circulation answers "derive the output schema from Dialyzer types and verify tool contracts at compile
time". This record exists to answer that premise in one place, because it collides with
[ADR 0007](0007-dialyzer-non-blocking.md), and because most of what it asks for already exists.

The facts, verified on 2026-09-28 by probing the locked dependencies (`ash_ai` 1.1.0, `req_llm` 1.24.0, Elixir 1.20):

- **`ash_ai` already derives the output schema from the declaration.** A prompt action's return type and constraints
  are turned into a JSON Schema, sent through `ReqLLM.generate_object/4` as each provider's native structured-output
  mechanism, and the reply is re-cast with `Ash.Type.cast_input` and `apply_constraints`. A failed cast is an error,
  not a retry. The same type-to-schema mapping builds tool *input* schemas.
- **Part of the contract reaches the wire; part is enforced only afterwards.** Enums, required fields, closed objects,
  numeric bounds and formats are on the wire, so a grammar-capable runtime enforces them during decoding. String
  length and pattern, array length, decimal bounds and per-item constraints are dropped from the wire schema and
  enforced only by the Ash re-cast. An extra key in a closed object is accepted and silently dropped.
- **Atom-keyed schemas bypass provider sanitisers.** `ash_ai` emits its inner schema with atom keys; `req_llm`'s
  per-provider sanitisers (which strip keywords a provider does not support) match string keys only, so they do not
  run. Whether the affected provider rejects or ignores the leftover keywords was not verified live.
- **There is no per-call narrowing.** The schema is built from static action constraints, so "`source_ids` must be one
  of this packet's atom ids" or "`surface` must be in the live catalogue" cannot be put on the wire. Today such
  constraints live in prompt prose.
- **MCP tools publish no `outputSchema`**, though MCP 2025-06-18 defines one (servers must conform, clients should
  validate) and `ash_ai`'s server already sends `structuredContent` and negotiates that version.
- **Ash does not cast hand-written generic-action returns.** A generic action declared to return an atom with
  `one_of: [:supports, :contradicts]` whose `run` returns `{:ok, :maybe}` returns `{:ok, :maybe}`; a map with a bounded
  field returned out of bounds passes unchanged. Only `prompt` and `evaluate` implementations cast.
- **Grammar-constrained decoding is available in the zone.** llama.cpp's server (`json_schema`, or a raw GBNF grammar),
  Ollama and vLLM compile a JSON Schema into decoding constraints, each with its own keyword coverage (llama.cpp, for
  example, supports string and array length and anchored patterns but bounds only on integers). `req_llm` reaches them.
  **Ollaya does not**: it is a decision-model runtime with no generative endpoint; its models are output-constrained by
  construction, as typed answers.
- **Neither Dialyzer nor Elixir 1.20 inference can be the source.** Dialyzer success typings lose every refinement
  (length, pattern, bounds, decimals) and are unreliable over Spark-generated code, which is why ADR 0007 makes them
  advisory. Elixir 1.20's inferred types are real and useful, but carry no refinements and are reachable only through
  an internal compiler chunk (`:elixir_checker_v8`) with no public API. A prompt action has no Elixir implementation to
  type in any case: the model is the producer.
- **Related work.** TypeChat (2023) validates model output against declared TypeScript types and feeds compiler
  diagnostics back as a repair prompt; type-constrained decoding (Mündler et al., PLDI 2025) constrains generation with
  a type system; BAML and schema-derived structured output are established practice. This record decides where the
  source lives in this platform and what a valid answer is allowed to mean.

## Decision

**The Ash declaration is the only source of every model output shape. The shape is enforced at decode time where the
runtime can, and by the Ash cast always. A schema-valid answer is a well-formed proposal, never a true one.**

1. **Ash types and constraints are the only source** of every model output shape: System One options
   ([ADR 0039](0039-judgments-are-declared-questions.md)), generative JSON Schema, tool input, and MCP `outputSchema`.
   Typespecs, Dialyzer PLTs and inferred types are never a source. A generated `@spec` is a derived artefact.
2. **One mapping.** Type → JSON Schema is generated once, from `Ash.Info.Manifest.Type`, string-keyed, and shared by
   every consumer — prompt output, tool input, MCP, and the agent tooling's `describe`.
3. **Decode-time where possible, cast always.** Whatever the runtime can enforce goes on the wire. The Ash cast is the
   validator of record for everything, refinements included. A failed cast is recorded as an observation of failure,
   never silently repaired.
4. **Per-call narrowing.** Where the admissible values depend on the call — a packet's atom ids, a live catalogue — the
   schema is narrowed per call from declared inputs. The constraint lives in decoding, not in prose.
5. **No self-reported confidence** on the generative rung. A model-emitted `confidence` number is not a calibrated
   probability, so the schema has no such field. Every enum carries an abstention value (`not_found`, `ambiguous`,
   `insufficient`), and every extracted field is nullable: forcing an enum with no way to abstain manufactures confident
   wrong answers.
6. **The wire schema is part of the instrument's identity**, and its hash is recorded on every generative observation
   ([ADR 0040](0040-record-dont-recompute.md)). Changing a constraint that reaches the wire is an instrument change.
7. **Schema-valid is not correct.** Constrained decoding fixes shape, not truth. A decoded answer is a proposal
   ([ADR 0038](0038-models-observe-declarations-decide.md)), verified by System One against the atom ids it cites
   ([ADR 0044](0044-documents-are-addressed-atoms-evidence-is-an-assertion.md)) and by deterministic checks. No
   surface may describe a constrained output as guaranteed true.
8. **Implementation ⊆ declared** for hand-written generic actions is checked in two ways:
   - by a runtime cast of generic-action returns on the platform base, in development and test;
   - by an advisory static check in the agent tooling (`mix ash_agent.contracts`) over the compiler's inferred types,
     reporting *proven*, *refuted* (with a witness value) or *unknown*.

   Neither gates until promoted by a versioned threshold ([ADR 0045](0045-system-one-in-tooling-is-advisory.md)).

**Upstream first.** The gaps above belong upstream, and are proposed there rather than patched here: a string-keyed,
refinement-complete output schema from one mapping in `ash_ai`; per-call output constraints for prompt actions; MCP
`outputSchema` for typed returns; and string-key normalisation before sanitising in `req_llm`. The agent tooling's
`describe` gains return constraints.

## Does it consume ActorContext?

**No, because a schema is derived from declarations, not from grants.** Per-call narrowing uses only data the requesting
actor has already loaded — the packet's atoms, for example, which were read under that actor's grants
([ADR 0044](0044-documents-are-addressed-atoms-evidence-is-an-assertion.md)) — so narrowing can shrink what a model may
cite but never widen what the actor may see. The return guard and the static check run in development, test and CI over
code, with no actor at all.

## Consequences

**What this makes easy.** One change to a constraint moves every contract at once: the attribute, the question, the
prompt output, the tool input and the MCP description. A fabricated citation becomes undecodable rather than merely
detectable. A hand-written action that returns a value its declaration forbids is caught in test instead of in
production.

**What it makes hard.** Runtimes differ in keyword coverage — one hosted provider strips numeric and length bounds, and
llama.cpp bounds only integers — so schemas have to be tested per provider request body, and the Ash cast can never be
skipped. The static check depends on an internal compiler chunk and must refuse, with a structured "unsupported
compiler" result, rather than guess when the chunk changes. Per-call narrowing needs an upstream hook that does not
exist yet.

**What it forecloses.** Output schemas derived from Dialyzer or `@spec`. Confidence fields on generative output.
Constraints written in prompt prose where decoding could hold them. Describing constrained decoding as a guarantee of
correctness.

## Reversal

The re-cast is upstream behaviour and stays whatever happens to this record. Reversing it means removing the per-call
narrowing hook, the platform's return guard and the advisory contracts task; output shapes then revert to whatever the
upstream mapping produces, with constraints enforced after the fact rather than during decoding. ADR 0007 is untouched
either way.

## Status notes

**2026-12-04 (S1-110).** `ash_ai` 1.5.3 and 1.5.4 added the per-call hook this record said was missing
(`response_schema:` and `cast_response:` on a prompt action), and 1.5.0 added opt-in MCP `outputSchema`
(`output_schema?`). Built on them:

- **Item 4, the live catalogue.** `AshEnterprise.AI.RequestClassifier.interpret_request` builds its result schema per
  call: the schema `ash_ai` derives from `AshEnterprise.AI.Intent`, with `surface` narrowed to the catalogue as it is at
  call time (`AshEnterprise.Surfaces.names/0`, narrowed to the surfaces whose door is open for the person asking), and
  `kind` without `show_surface` when that catalogue is empty. The constraint is on the wire and no longer only in the
  prompt's prose. `cast_response` checks the decoded answer against the same catalogue: a surface outside it, or
  `show_surface` with none, fails the cast (`AshEnterprise.AI.OutsideCatalogue`) and the request reads as not
  understood; no surface is chosen on the model's behalf.
- **Item 1, MCP `outputSchema`.** The `/mcp` `assign_role` tool sets `output_schema?`, its action now returning the
  declared `AshEnterprise.Execution.InvocationRequest` instead of a bare map. The other `/mcp` and `/legacy/mcp` tools
  are reads that return lists (or, for `get_journey`, one guide or none through a read with no `get_by`), which
  `ash_ai` does not describe with an output schema, so they publish none.
- **Not built:** the packet atom-id narrowing for citations (no generative action cites atoms yet), the shared
  string-keyed mapping of item 2 (the classifier reuses `ash_ai`'s own mapping), the wire-schema hash of item 6 and the
  checks of item 8. The model call record still records a call whose answer then fails the cast as answered; item 3's
  observation of the failed cast is not built either.

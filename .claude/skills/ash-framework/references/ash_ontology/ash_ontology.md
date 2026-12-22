<!-- SPDX-FileCopyrightText: 2026 Luke Galea -->
<!-- SPDX-License-Identifier: MIT -->

# Rules for working with AshOntology

## The generated file

1. **Never edit `docs/ontology.json` by hand.** It is a projection of the
   compiled declarations. Change the declarations or the generator's `Source`,
   then run `mix ash_ontology.overlay` and commit the result. `--check` gates
   drift in CI.
2. **Structural names only.** The overlay describes code, not a deployment: no
   entry may carry a host, port, database or dataset key. A hop carries its
   declared `relation` (`repo`, `schema`, `table`), never the repo's
   deployment-scoped dataset, and never a hash over compiled DSL state (it
   varies with the compiler that built the resource).
3. **Kind precedence is fixed**: `facade`, `strangled`, `union`, `derived`
   (read from `ash_strangler`'s declarations), then the host's `backing/1`
   kind, then `owned`. Do not reorder or special-case it per host.
4. **`backing/1` is only for kinds no package declares.** When a package
   starts declaring a kind, its host rows move there; do not keep both.
5. **Read through `AshOntology.Overlay`, never the raw file.** The reader
   checks the format tag, resolves paths in order and refuses to mint atoms
   from file content (`resource!/1` uses `Module.safe_concat/1`).

## The generator

6. **Determinism is the contract.** Resources sorted by module, actions and
   relationships by name, hops in the chain's order, every other key sorted.
   Two builds of the same code must render the same bytes on every machine;
   a test holds this.
7. **Empty edges add no keys.** An action with no effects, posture, edges or
   pack matches carries none of those keys in the file.
8. **A section the overlay does not name is a bug.** `section_map/1` says, for
   every Spark section the inventoried resources use, where the overlay carries
   it or why it does not; the test fails on a section the map does not name.
   A host's own sections come from `Source.sections/0`.

## The model map

9. **The map is derived, never stored.** `AshOntology.Type`'s rows are the
   overlay read at request time over a simple data layer; nothing about the
   map is persisted.
10. **No policy lives here.** The read is authorized for anyone who can open
    the surface; the host's door decides who opens it.
11. **Facets carry structural names only** — module, relation, action and
    signal names, phases, coverage counts. No actor, tenant or data value
    belongs in an overlay, a facet or a diagram label.

# Third-party content, which the MIT licence does not cover

The MIT licence in `LICENSE` applies to the code and documentation authored in this
repository. Two vendored corpora carry their own terms and are excluded:

- `priv/cdm/schemaDocuments/` — Microsoft Common Data Model schema documents,
  © Microsoft Corporation, licensed CC-BY-4.0. Attribution is required, and
  Ash resources generated from these documents are derivative works. See
  `priv/cdm/ATTRIBUTION.md` for the full notice, the pinned commit, and what
  is and is not vendored.

- `priv/cdm/resolved/dataverse_*.json` — derived from the Microsoft Dataverse
  table reference documentation, © Microsoft Corporation, under Microsoft's
  documentation terms. Also covered by `priv/cdm/ATTRIBUTION.md`.

Neither licence grants any right to Microsoft names, logos, or trademarks.
This project is not affiliated with, endorsed by, or a product of Microsoft.

## Tools run as separate programs

- MiniZinc 2.10.1 — the constraint modelling toolchain the planning backend runs as a separate
  process (`minizinc`, with its bundled Gecode, Chuffed and OR-Tools CP-SAT solvers), licensed
  MPL-2.0 (SPDX `MPL-2.0`; the bundled solvers carry their own permissive licences, listed in the
  release's own notices). It is not linked into the application and not modified here; devenv.nix,
  `.github/workflows/ci.yml` (job `integration`) and the Dockerfile fetch the unmodified upstream
  release, pinned by version and sha256. Source: <https://github.com/MiniZinc/libminizinc>.

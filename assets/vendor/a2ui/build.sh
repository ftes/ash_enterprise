#!/usr/bin/env bash
# Rebuilds the @a2ui tarballs in this directory (web_core, markdown-it, lit,
# react, agent) from a pinned commit of the zod 4 fork of a2ui
# (docs/BLEEDING-EDGE.md section 4).
#
# Why vendored: no @a2ui release runs on zod 4. The latest on npm (web_core
# 0.18.0) pins zod ^3.25.76, and every zod before 4.6.6 carries
# GHSA-mrhx-c7xc-m3w5, which is reachable through web_core's own validation of
# agent payloads. The fork (lukegalea/a2ui, branch zod4) is upstream main
# 6f588cb plus a port that runs web_core's internals on `zod/v4`, takes zod as a
# peer dependency (^3.25.76 || ^4.6.6) and accepts catalogs authored in zod 3 or
# zod 4 (a2ui-project/a2ui#2160). The pin is also what ash_a2ui's 1.0 spec
# vendoring is checked against.
# Path back: the first npm @a2ui release on zod >= 4.6.6. Then point
# assets/package.json at npm and delete this directory.
#
# Each package is built and turned into its publishable form by upstream's own
# steps (`yarn build`, then `scripts/prepare-publish.mjs`, which writes the
# package npm would publish into `dist/`). Then: the version names the commit
# (<version>-zod4.<sha>, so nothing mistakes it for a release), every @a2ui
# dependency and peer dependency is pinned to the build made here, a `files`
# list leaves tests and build state out, and a NOTICE names the commit.
#
# Needs git, Node 24 with corepack (Yarn 4) and npm. Dependency install scripts
# are off; the packages' own build scripts run.
#
#   assets/vendor/a2ui/build.sh [commit]    # default: the pinned one below

set -euo pipefail
umask 022 # the tarballs record file modes

COMMIT="${1:-6823f1c9b8d10d5396a9ea7410cdc8d9c5b08a5d}"
REPO="${A2UI_REPO:-https://github.com/lukegalea/a2ui.git}"
OUT="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

git init -q "$WORK/repo"
git -C "$WORK/repo" fetch -q --filter=blob:none "$REPO" "$COMMIT"
git -C "$WORK/repo" checkout -q FETCH_HEAD
A2UI_COMMIT="$(git -C "$WORK/repo" rev-parse HEAD)"
[ "$A2UI_COMMIT" = "$COMMIT" ] || [ "${COMMIT#"$A2UI_COMMIT"}" != "$COMMIT" ] || {
  echo "fetched $A2UI_COMMIT, not $COMMIT" >&2
  exit 1
}
SHA="$(git -C "$WORK/repo" rev-parse --short=7 HEAD)"
export A2UI_COMMIT SHA

export COREPACK_ENABLE_DOWNLOAD_PROMPT=0 YARN_ENABLE_SCRIPTS=false

cd "$WORK/repo"
corepack yarn workspaces focus @a2ui/web_core @a2ui/lit @a2ui/markdown-it @a2ui/react @a2ui/agent

# Dependency order: a package's @a2ui dependencies are built before it.
VERSIONS="$WORK/versions.json"
echo '{}' > "$VERSIONS"

for package in core/web_core renderers/markdown-it renderers/lit renderers/react agents/a2ui_agent; do
  dir="$WORK/repo/typescript/$package"
  (cd "$dir" && corepack yarn build && node ../../scripts/prepare-publish.mjs)

  node - "$dir/dist" "$VERSIONS" <<'JS'
const fs = require("node:fs")
const path = require("node:path")
const [dist, versionsFile] = process.argv.slice(2)
const versions = JSON.parse(fs.readFileSync(versionsFile, "utf8"))
const file = path.join(dist, "package.json")
const pkg = JSON.parse(fs.readFileSync(file, "utf8"))
pkg.version = `${pkg.version}-zod4.${process.env.SHA}`
versions[pkg.name] = pkg.version
fs.writeFileSync(versionsFile, JSON.stringify(versions))
for (const field of ["dependencies", "peerDependencies"]) {
  for (const name of Object.keys(pkg[field] ?? {})) {
    if (name.startsWith("@a2ui/")) {
      if (!versions[name]) throw new Error(`${pkg.name}: ${name} is not built before it`)
      pkg[field][name] = versions[name]
    }
  }
}
// web_core, lit, markdown-it and agent publish `src/`. react is bundled at
// the root of its dist (index.js, chunks, v0_*), so it keeps everything there.
pkg.files = fs.existsSync(path.join(dist, "src"))
  ? ["src", "README.md", "CHANGELOG.md", "LICENSE", "NOTICE",
    "!**/*.test.*", "!src/test", "!src/tests", "!**/.tsbuildinfo"]
  : ["*", "!**/*.test.*", "!**/.tsbuildinfo"]
fs.writeFileSync(file, JSON.stringify(pkg, null, 2) + "\n")
// Where this build came from, inside the package.
fs.writeFileSync(path.join(dist, "NOTICE"),
  "A2UI\nCopyright Google LLC\nLicensed under the Apache License, Version 2.0.\n" +
  `Built from https://github.com/lukegalea/a2ui at ${process.env.A2UI_COMMIT} ` +
  "(a2ui-project/a2ui main 6f588cb with the zod 4 port)\n")
// Upstream's tests ride in its dist; the published package leaves them out.
const walk = (dir) => {
  for (const entry of fs.readdirSync(dir, {withFileTypes: true})) {
    const full = path.join(dir, entry.name)
    if (entry.isDirectory()) entry.name === "tests" ? fs.rmSync(full, {recursive: true}) : walk(full)
    else if (/\.test\.(js|d\.ts|js\.map|d\.ts\.map)$/.test(entry.name)) fs.rmSync(full)
  }
}
walk(dist)
JS

  name="$(node -p "require('$dir/dist/package.json').name.replace('@a2ui/', 'a2ui-')")"
  version="$(node -p "require('$dir/dist/package.json').version")"
  tarball="$(cd "$dir/dist" && npm pack --silent --pack-destination "$WORK")"
  cp "$WORK/$tarball" "$OUT/$name-$version.tgz"
  echo "$OUT/$name-$version.tgz"
done

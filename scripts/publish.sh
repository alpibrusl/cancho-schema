#!/bin/bash
# Publish the module `schema` as a package: the `.cancho-vcs` store that consumers lock and fetch.
#
# The module is three files, to keep each under 2,000 lines (`src/schema.cho`, `src/pattern.cho` and
# `src/document.cho`), and `cancho vcs publish` takes one file: the store is published from the files joined
# (`src/schema.cho`, then the others without their `module schema;` line), which is one source, the module as
# a consumer gets it.
# A store refuses a changed body, so it is rebuilt, never appended to.
#
#   scripts/publish.sh           rebuild .cancho-vcs from src/*.cho (commit the result)
#   scripts/publish.sh --check   rebuild it in a temporary directory and fail if it is not the committed one
#
#   CANCHO   the compiler (default: cancho on PATH; the revision CI builds with)
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
CANCHO=${CANCHO:-cancho}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=$here/.cancho-vcs
[ "${1:-}" = --check ] && out=$work/store
[ "${1:-}" = --check ] || rm -rf "$out"
mkdir "$work/src"
{ cat "$here/src/schema.cho"; grep -vx 'module schema;' "$here/src/pattern.cho"; grep -vx 'module schema;' "$here/src/document.cho"; } > "$work/src/schema.cho"
(cd "$work" && "$CANCHO" vcs publish --std --store "$out" src/schema.cho >/dev/null)
if [ "${1:-}" = --check ]; then
  diff -r "$work/store" "$here/.cancho-vcs" >/dev/null || { echo "publish: .cancho-vcs is not what src/*.cho publishes; run scripts/publish.sh" >&2; exit 1; }
  echo "the committed store is what src/*.cho publishes"
fi

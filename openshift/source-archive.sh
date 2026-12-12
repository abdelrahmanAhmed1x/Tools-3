#!/usr/bin/env bash
set -euo pipefail

output=${1:?Usage: source-archive.sh /absolute/path/source.tar.gz}
[[ "$output" == /* ]] || { echo "Use an absolute output path." >&2; exit 1; }
cd "$(dirname "$0")/.."
# Include working-tree edits and the Phase 3 S2I files before they are committed.
# Explicit paths keep ignored .env files and other local credentials out.
{
  git ls-files -z backend frontend
  printf '%s\0' frontend/.s2i/bin/assemble frontend/.s2i/bin/run \
    frontend/.s2iignore frontend/openshift-server.mjs \
    backend/.s2i/bin/assemble backend/.s2i/bin/run backend/.s2iignore
} | sort -zu | tar --null -T - -czf "$output"

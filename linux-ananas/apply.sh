#!/bin/sh
# Apply the TETRA patch series onto a Linux tree checked out at UPSTREAM_BASE.
# Usage: ./apply.sh /path/to/linux
set -e
here=$(cd "$(dirname "$0")" && pwd)
tree=${1:?usage: apply.sh /path/to/linux}
base=$(cut -d' ' -f1 "$here/UPSTREAM_BASE")
cd "$tree"
[ "$(git rev-parse HEAD)" = "$base" ] || { echo "tree must be at $base (git checkout $base)" >&2; exit 1; }
git am --3way "$here"/patches/*.patch
echo "applied. config: $here/config/tetra-7.4.config ; build: $here/build.sh (edit paths first)"

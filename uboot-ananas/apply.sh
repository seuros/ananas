#!/usr/bin/env bash
# Apply the TETRA U-Boot patch onto a fresh upstream U-Boot checkout.
# Usage: ./apply.sh [path-to-u-boot-checkout]
# If no path given, clones upstream at the pinned base into ../u-boot.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE="$(cat "$HERE/UPSTREAM_BASE")"
UPSTREAM="https://github.com/u-boot/u-boot.git"
DEST="${1:-$HERE/../u-boot}"

if [ ! -d "$DEST/.git" ]; then
  echo ">> Cloning upstream U-Boot into $DEST"
  git clone "$UPSTREAM" "$DEST"
fi

cd "$DEST"
echo ">> Checking out pinned base $BASE"
git fetch origin
git checkout -B tetra "$BASE"

echo ">> Applying TETRA patch"
git apply --index "$HERE"/patches/0001-tetra-support.patch
git commit -q -m "tetra: WiFi Pineapple TETRA U-Boot support (squashed)"

echo ">> Done. Branch 'tetra' built on $BASE"
git log --oneline "$BASE"..tetra

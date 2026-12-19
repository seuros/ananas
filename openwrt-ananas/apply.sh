#!/usr/bin/env bash
# Apply the TETRA patch series onto a fresh upstream OpenWRT checkout.
# Usage: ./apply.sh [path-to-openwrt-checkout]
# If no path given, clones upstream at the pinned base into ./openwrt.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE="$(cat "$HERE/UPSTREAM_BASE")"
UPSTREAM="https://github.com/openwrt/openwrt.git"
DEST="${1:-$HERE/../openwrt}"

if [ ! -d "$DEST/.git" ]; then
  echo ">> Cloning upstream OpenWRT into $DEST"
  git clone "$UPSTREAM" "$DEST"
fi

cd "$DEST"
echo ">> Checking out pinned base $BASE"
git fetch origin
git checkout -B tetra "$BASE"

echo ">> Applying TETRA patch"
git apply --index "$HERE"/patches/0001-tetra-support.patch
git commit -q -m "ath79: WiFi Pineapple TETRA support (squashed)"

echo ">> Done. Branch 'tetra' built on $BASE"
git log --oneline "$BASE"..tetra

# Lab overlay: refbox tool, boot scenario, package seed (copy into the build tree)
echo ">> Installing refbox overlay (files/) and package seed"
mkdir -p "$DEST/files" && cp -a "$HERE/files/." "$DEST/files/"
echo ">> Append $HERE/config.seed to .config and run 'make defconfig'"

#!/bin/bash
# Apply the Plus patch stack to a clean target worktree.
set -uo pipefail
TARGET="${1:?usage: apply-plus.sh <target-worktree>}"
HERE="$(cd "$(dirname "$0")" && pwd)"
for patch in "$HERE"/patches/*.patch; do
  echo "applying $(basename "$patch")"
  git -C "$TARGET" apply "$patch" 2>/dev/null || git -C "$TARGET" apply --3way "$patch" || { echo "FAILED: $patch"; exit 1; }
done
echo "Plus layer applied to $TARGET"

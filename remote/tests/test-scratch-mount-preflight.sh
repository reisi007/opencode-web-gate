#!/usr/bin/env bash
# Extract and run only the pure preflight function, using fake findmnt/losetup.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/deploy.sh"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
sed -n '/^require_scratch_mount() {$/,/^}$/p' "$script" > "$tmp/preflight.sh"
source "$tmp/preflight.sh"
findmnt() {
  printf '%s\n' "${MOCK_MOUNT:-}"
  return "${MOCK_STATUS:-0}"
}
losetup() {
  printf '%s\n' "${MOCK_BACKING:-}"
  return "${MOCK_LOOP_STATUS:-0}"
}
export MOCK_MOUNT='/dev/loop9 ext4' MOCK_BACKING='/srv/dev-opencode-tmp.img'
require_scratch_mount
if MOCK_STATUS=1 MOCK_MOUNT='' require_scratch_mount; then exit 1; fi
if MOCK_MOUNT='/dev/sda1 ext4' require_scratch_mount; then exit 1; fi
if MOCK_BACKING='/srv/other.img' require_scratch_mount; then exit 1; fi
if MOCK_LOOP_STATUS=1 require_scratch_mount; then exit 1; fi
echo 'Scratch mount preflight tests passed'

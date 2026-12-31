#!/usr/bin/env bash
# Offline parser fixtures. Never use real mount/loop devices or Docker.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/entrypoint.sh"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
sed -n '/^require_scratch_filesystem() {$/,/^}$/p' "$script" > "$tmp/preflight.sh"
source "$tmp/preflight.sh"
mkdir -p "$tmp/sys/7:42/loop" "$tmp/sys/7:43/loop"
printf '/srv/dev-opencode-tmp.img\n' > "$tmp/sys/7:42/loop/backing_file"
printf '/srv/dev-100g.img\n' > "$tmp/sys/7:43/loop/backing_file"
printf '32 21 8:1 / / rw - ext4 /dev/vda4 rw\n' > "$tmp/root"
valid='33 32 7:42 / /tmp/opencode rw,relatime - ext4 /dev/loop42 rw'
fixture(){ cat "$tmp/root" > "$tmp/mountinfo"; printf '%s\n' "$@" >> "$tmp/mountinfo"; }
reject(){ if require_scratch_filesystem "$tmp/mountinfo" "$tmp/sys"; then echo 'FAIL: unsafe mount accepted' >&2; exit 1; fi; }
fixture "$valid"
require_scratch_filesystem "$tmp/mountinfo" "$tmp/sys"
fixture; reject
fixture '33 32 8:1 /srv/opencode-tmp /tmp/opencode rw - ext4 /dev/vda4 rw'; reject
fixture '33 32 7:42 /subdir /tmp/opencode rw - ext4 /dev/loop42 rw'; reject
fixture '33 32 7:42 / /tmp/opencode rw - xfs /dev/loop42 rw'; reject
fixture '33 32 7:43 / /tmp/opencode rw - ext4 /dev/loop43 rw'; reject
fixture '33 32 7:44 / /tmp/opencode rw - ext4 /dev/loop44 rw'; reject
fixture '33 32 7:42 / /tmp/other rw - ext4 /dev/loop42 rw'; reject
fixture "$valid" "$valid"; reject
fixture '33 32 malformed / /tmp/opencode rw - ext4 /dev/loop42 rw'; reject
echo 'Scratch namespace mount guard tests passed'

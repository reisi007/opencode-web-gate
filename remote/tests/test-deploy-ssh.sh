#!/usr/bin/env bash
# Exercises both deploy entry points, with ssh and rsync always stubbed.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/deploy.sh"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/remote" "$tmp/bin"
cp "$script" "$tmp/remote/deploy.sh"
printf 'services: {}\n' > "$tmp/remote/docker-compose.yml"
cat > "$tmp/bin/ssh" <<'STUB'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$@" >> "$SSH_TRACE"
case "$*" in *missing-dir*) printf ok;; *) cat >/dev/null;; esac
STUB
cat > "$tmp/bin/rsync" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >> "$RSYNC_TRACE"
STUB
chmod +x "$tmp/bin/ssh" "$tmp/bin/rsync"
export PATH="$tmp/bin:$PATH" RSYNC_BIN="$tmp/bin/rsync"
export HOME="$tmp/$(printf '%0120d' 0) very long home"
export SSH_TRACE="$tmp/ssh.log" RSYNC_TRACE="$tmp/rsync.log"
mkdir -p "$HOME"
for mode in dry normal; do
  : > "$SSH_TRACE"; : > "$RSYNC_TRACE"
  if [[ "$mode" == dry ]]; then bash "$tmp/remote/deploy.sh" --dry-run; else bash "$tmp/remote/deploy.sh"; fi
  grep -qx 'ControlMaster=no' "$SSH_TRACE"
  grep -qx 'ControlPath=none' "$SSH_TRACE"
  grep -qx 'ControlPersist=no' "$SSH_TRACE"
  grep -q 'ControlMaster=no' "$RSYNC_TRACE"
  grep -q 'ControlPath=none' "$RSYNC_TRACE"
  grep -q 'ControlPersist=no' "$RSYNC_TRACE"
  if grep -q 'ControlMaster=auto' "$SSH_TRACE" "$RSYNC_TRACE"; then exit 1; fi
  [[ ! -e "$HOME/.ssh/opencode-web-gate" ]]
done
echo 'Deploy SSH transport tests passed'

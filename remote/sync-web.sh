#!/usr/bin/env bash
# sync-web.sh — statische Offline-Seite (remote/web) via rsync/ssh auf den VPS.
#
# Ziel ist /srv/websites/code.all-the.rest (im caddy-Container als /srv/websites
# gemountet). Der VHost remote-code.all-the.rest liest daraus nur noch
# /tunnel-down.html (handle_errors); eine Login-Seite gibt es nicht mehr.
# Der Publish ist sofort live — Review vor dem Sync.
#
# Aufruf (aus dem Repo-Root oder von ueberall):
#   ./remote/sync-web.sh              echter Deploy
#   ./remote/sync-web.sh --dry-run    nur anzeigen, nichts aendern (zuerst)
set -euo pipefail
cd "$(dirname "$0")/.."
# Homebrew-Pfade, damit auch bei reduziertem PATH das GNU-rsync gefunden wird.
export PATH="$HOME/.opencode/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
if [ -f .env ]; then
  # shellcheck disable=SC1091
  source .env
else
  echo ".env fehlt -> .env.example nach .env kopieren und ausfuellen"; exit 1
fi

# --- GNU-rsync-Pflicht -------------------------------------------------------
# macOS liefert per Default /usr/bin/rsync = openrsync (Protokoll 29), das weder
# --chown noch --chmod im benoetigten Umfang unterstuetzt.
# WICHTIG: nicht per `rsync --version | grep -q ...` pruefen. Unter `set -o
# pipefail` beendet `grep -q` den Upstream vorzeitig per SIGPIPE, die Pipeline
# gilt dann als fehlgeschlagen und der Guard schlaegt IMMER an. Deshalb die
# Ausgabe zuerst in eine Variable ziehen.
RSYNC_BIN="${RSYNC_BIN:-$(command -v rsync || true)}"
_rsync_version="$("$RSYNC_BIN" --version 2>/dev/null | head -1 || true)"
if [[ "$_rsync_version" != "rsync  version"* ]]; then
  echo "FEHLER: GNU-rsync benoetigt (macOS-Default ist openrsync)." >&2
  echo "       Install:  brew install rsync" >&2
  echo "       Oder:     RSYNC_BIN=/opt/homebrew/bin/rsync ./remote/sync-web.sh" >&2
  exit 1
fi
unset _rsync_version

# --- Ziele ------------------------------------------------------------------
# Repo-relative Quelle; cd oben stellt sicher, dass der Pfad von ueberall gilt.
DIST="remote/web"
# Achtung: SYNC_SITE_DIR steht in .env, und `source .env` oben ueberschreibt
# einen von aussen exportierten Wert. Zum Ausprobieren die .env aendern.
# Es gibt keinen SFTP-Chroot: der Publish laeuft ueber root@<host> auf Port 22.
SITES_ROOT="${SYNC_SITES_ROOT:-/home/webadmin/websites}"
SITE_DIR="${SYNC_SITE_DIR:-code.all-the.rest}"
TARGET="${SSH_TARGET:?FEHLER: SSH_TARGET fehlt in .env}"
PORT="${SSH_PORT:-22}"
DEST="${TARGET}:${SITES_ROOT}/${SITE_DIR}/"

# Der Publish laeuft ohne TTY: BatchMode + UseKeychain, sonst haengt er an einer
# Passphrase-Prompt bzw. bricht ab, wenn kein Terminal da ist.
KEY_OPTS=()
if [ "${SSH_KEY_AUTH:-0}" = 1 ] && [ -n "${SSH_IDENTITY:-}" ] && [ -f "${SSH_IDENTITY}" ]; then
  KEY_OPTS=(-o IdentitiesOnly=yes -o UseKeychain=yes -i "$SSH_IDENTITY")
fi
# Eigener Socket, unabhaengig von allen anderen SSH-Verbindungen.
SSH_OPTS=(-o BatchMode=yes -o ControlMaster=auto -o ControlPath='/tmp/ssh-sync-%r@%h:%p' -o ControlPersist=60)
if [ "${#KEY_OPTS[@]}" -gt 0 ]; then
  SSH_OPTS+=("${KEY_OPTS[@]}")
fi
# --rsh ist ein einzelner String; %q haelt Pfade mit Leerzeichen intakt.
RSH="ssh -p $PORT $(printf '%q ' "${SSH_OPTS[@]}")"

# --delete-Sicherheitsnetz. Der Publish ist sofort live und die Login-Seite ist
# die Tuer des Gates — ein falsches SYNC_SITE_DIR darf nicht still woanders
# loeschen. Alles, was nicht `*.html` ist, stoppt den Deploy.
STRAY="$(ssh -p "$PORT" "${SSH_OPTS[@]}" "$TARGET" \
  "ls -A '$SITES_ROOT/$SITE_DIR' 2>/dev/null | grep -v '\.html\$' || true")"
if [ -n "$STRAY" ]; then
  echo "FEHLER: Im Ziel liegen Dateien, die nicht aus $DIST stammen — --delete wuerde sie loeschen:" >&2
  printf '  %s\n' "$STRAY" >&2
  exit 1
fi

# Rechte-Modell der Sites: 1002:webgroup, Dateien 666, Verzeichnisse 2777
# (setgid). Ein reines -a wuerde die LOKALEN Rechte (644/755) durchdruecken
# und das Modell zerstoeren.
echo "Sync $DIST/ -> $DEST ..."
"$RSYNC_BIN" "$DIST/" "$DEST" \
  --archive \
  --delete \
  --chown=1002:webgroup \
  --chmod=D2777,F666 \
  --info=progress2 \
  --rsh="$RSH" \
  "$@"
echo "Sync ok."

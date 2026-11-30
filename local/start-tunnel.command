#!/usr/bin/env bash
# start-tunnel.command – Doppelklick am Mac: richtet beim Start alles ein
# (autossh, SSH-Key, LaunchAgent com.code-tunnel), spiegelt die Login-Seite und
# startet den Tunnel. Das Terminal-Fenster kann danach geschlossen werden:
# der LaunchAgent startet beim Login neu und nach jedem Absturz wieder.
# Ohne launchd/Key-Auth (z. B. Fremd-Mac) Fallback: Tunnel im Vordergrund,
# dann Fenster offen lassen (Ctrl+C beendet).
set -euo pipefail
cd "$(dirname "$0")"
# Das Fenster schliesst sich am Ende sofort (Doppelklick bzw. `; exit;`), eine
# Fehlermeldung waere unsichtbar. Deshalb landet der ganze Lauf zusaetzlich in
# /tmp/code-tunnel-setup.log — auch die Ausgabe des Vordergrund-Fallbacks, die
# sonst nur im Terminal stuende. 600 wie /tmp/code-tunnel.log, weil
# `opencode service ...` Session-Inhalte ausgeben kann.
SETUP_LOG=/tmp/code-tunnel-setup.log
# /tmp ist world-writable: ein fremder Account koennte dort einen Symlink auf
# eine Datei dieses Nutzers ablegen, und touch/tee wuerden hindurchschreiben und
# den Modus auf 600 setzen. Ist der Pfad kein regulaeres Log, laeuft der Start
# ohne Datei weiter (die Meldung steht dann nur im Fenster), statt abzubrechen.
if [ -L "$SETUP_LOG" ] || { [ -e "$SETUP_LOG" ] && [ ! -f "$SETUP_LOG" ]; } \
   || ! touch "$SETUP_LOG" 2>/dev/null; then
  echo "WARN: $SETUP_LOG ist kein regulaeres Log (Symlink?) — Ausgabe nur im Fenster" >&2
else
  chmod 600 "$SETUP_LOG" 2>/dev/null || true
  exec > >(tee -a "$SETUP_LOG") 2>&1
  echo "== $(date '+%F %T') start-tunnel =="
fi
if ./bootstrap.sh; then
  exit 0
fi
echo
echo "Bootstrap nicht vollstaendig -> Fallback: Tunnel hier im Vordergrund."
echo "Terminal-Fenster offen lassen (Ctrl+C beendet den Tunnel)."
exec ./run.sh

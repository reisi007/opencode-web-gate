#!/usr/bin/env bash
# entrypoint.sh: sichtet Volumes (gh-Auth bleibt!), startet opencode als Service.
set -euo pipefail

# Before any chmod/chown, background GC or service startup: a Docker bind
# of the ordinary host directory can exist even if its loopback mount failed.
# Inspect the actual mount *inside this namespace*, not merely the pathname.
# The kernel backing_file record is read-only and must identify our exact image.
# No fallback to a plain directory; missing evidence is a startup failure.
require_scratch_filesystem() {
  local mountinfo="${1:-/proc/self/mountinfo}"
  local sysblock="${2:-/sys/dev/block}"
  local device backing record
  if ! record="$(awk '
    $5 == "/tmp/opencode" {
      count++
      for (i = 7; i <= NF; i++) {
        if ($i == "-") {
          if ($4 == "/" && $(i+1) == "ext4" &&
              $(i+2) ~ /^\/dev\/loop[0-9]+$/ &&
              $3 ~ /^[0-9]+:[0-9]+$/) {
            device = $3
            valid++
          }
          break
        }
      }
    }
    END {
      if (count != 1 || valid != 1) exit 1
      print device
    }
  ' "$mountinfo" 2>/dev/null)" || [[ -z "$record" ]]; then
    echo "FEHLER: /tmp/opencode ist nicht das erwartete gemountete ext4-Loopback." >&2
    return 1
  fi
  device="$record"
  if ! backing="$(cat "$sysblock/$device/loop/backing_file" 2>/dev/null)" ||
     [[ "$backing" != /srv/dev-opencode-tmp.img ]]; then
    echo "FEHLER: /tmp/opencode: Scratch-Backing-Datei nicht sicher nachweisbar." >&2
    return 1
  fi
}
require_scratch_filesystem || exit 1
# No silent owner/mode repair: verify the mounted root prepared by the host.
if [[ "$(stat -c '%u:%g:%a' /tmp/opencode)" != "$(id -u):$(id -g):1777" ]]; then
  echo "FEHLER: /tmp/opencode: falscher Eigentümer oder Modus (erwartet dev:dev 1777)." >&2
  exit 1
fi

# DOCKER_HOST kommt aus Compose (tcp://dind:2375). Lokal ohne Sidecar: unset lassen.
if [ -n "${DOCKER_HOST:-}" ]; then
  echo "DOCKER_HOST=$DOCKER_HOST"
fi

# Sicherstellen, dass gemountete Volumes dem dev-User gehoeren (Named Volumes = root bei Erststart)
for d in "$HOME/.config/gh" "$HOME/.ssh" "$HOME/.local/share/opencode" "$HOME/.config/opencode" "$HOME/.local/state/opencode" "$HOME/.local/share/tailscale" /projects; do
  if [ -e "$d" ] && [ ! -O "$d" ] 2>/dev/null; then
    sudo chown -R "$(id -u):$(id -g)" "$d" 2>/dev/null || true
  fi
done
chmod 700 "$HOME/.ssh" 2>/dev/null || true

# Git-Identitaet zusaetzlich in die globale Config schreiben.
#
# Das Dockerfile setzt GIT_AUTHOR_* / GIT_COMMITTER_* per ENV — das ueberlebt
# jeden Recreate und ist damit die eigentliche Absicherung. Dieser Block
# deckt den Rest ab: Werkzeuge, die die ENV-Variablen nicht auswerten (z. B.
# Editor-Git-Integrationen, `git var GIT_AUTHOR_IDENT` in manchen Skripten,
# Forks mit eigenem Aufrufkontext). Beide Wege nennen dieselbe Person, damit
# ein Commit je nach Werkzeug nicht zwei verschiedene Autoren zeigt.
#
# Wichtig: ~/.gitconfig liegt NICHT in einem Volume. Deshalb wird es hier bei
# JEDEM Start neu geschrieben statt einmalig. Fehlt der Wert im Image, wird
# nichts geraten und nichts Kuenstliches erfunden.
if [ -n "${GIT_AUTHOR_NAME:-}" ] && [ -n "${GIT_AUTHOR_EMAIL:-}" ]; then
  git config --global user.name  "$GIT_AUTHOR_NAME"
  git config --global user.email "$GIT_AUTHOR_EMAIL"
  echo "git: Identitaet global gesetzt ($GIT_AUTHOR_NAME <$GIT_AUTHOR_EMAIL>)"
else
  echo "WARN: GIT_AUTHOR_NAME/GIT_AUTHOR_EMAIL fehlen im Image -> Commits ohne Identitaet moeglich"
fi

# Git-Push ueber den gh-Token, ohne dass eine ~/.gitconfig vom Recreate
# abhaengt. `gh auth setup-git` schreibt seinen Credential-Helper in
# ~/.gitconfig — und die Datei ueberlebt hier keinen Neustart (siehe oben).
# Live beobachtet: Helper nach einem Container-Neustart weg, daraufhin
# `fatal: could not read Username for 'https://github.com'`, obwohl
# `gh auth status` weiterhin gueltig war. Deshalb wird er hier bei jedem
# Start neu gesetzt. Das Volume gh-config (mit hosts.yml und Token) ist
# persistent, der Helper damit auch wirklich nutzbar.
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  gh auth setup-git >/dev/null 2>&1 \
    && echo "git: push-Credentials via gh-Token (Helper in ~/.gitconfig)" \
    || echo "WARN: gh auth setup-git fehlgeschlagen -> git push bricht evtl. mit 'could not read Username' ab"
else
  echo "WARN: gh nicht angemeldet -> git push nicht moeglich (einmalig: gh auth login)"
fi

if ! command -v gh >/dev/null 2>&1; then
  echo "WARN: gh fehlt im Image"
else
  if gh auth status >/dev/null 2>&1; then
    echo "gh auth: ok ($(gh api user --jq .login 2>/dev/null || echo 'login ok'))"
  else
    echo "gh auth: NICHT angemeldet -> einmalig: docker exec -it code-dev gh auth login"
  fi
fi

BIN="$(command -v opencode || command -v opencode2 || command -v opencode-serve-bin || true)"
if [ -z "$BIN" ]; then
  echo "FEHLER: kein opencode-Binary gefunden"; exit 1
fi

# Self-Update beim Containerstart (Default an, Opt-out via OPENCODE_AUTOUPDATE=false).
# Hintergrund: OPENCODE_DISABLE_AUTOUPDATE=true (s. Dockerfile) verhindert das
# In-Process-Autoupdate des Servers — gut im Container. Dafuer holt dieser Block
# einmalig beim Start das neueste Binary (V2 releast teils mehrmals taeglich;
# neue Abo-Modelle erscheinen erst mit neuerem Binary im Katalog). Schlaegt das
# Update fehl (z.B. kein Netz), startet der Container trotzdem mit dem Image-Stand.
# Das installierte Binary liegt auf dem Image-Layer (/usr/local/bin), daher per sudo.
update_opencode_binary() {
  # Arg: Pfad zum Binary. Return 0 = neues Binary installiert, 1 = aktuell/Fehler.
  local bin="$1"
  local current latest_meta latest_version upd_home
  current="$("$bin" --version 2>/dev/null || true)"
  latest_meta="$(curl -fsSL --max-time 20 https://opencode.ai/update/api/latest/cli/npm 2>/dev/null || true)"
  latest_version="$(printf '%s' "$latest_meta" | sed -n 's/.*"version":"\([^"]*\)".*/\1/p')"
  if [ -z "$latest_version" ]; then
    echo "opencode update: latest-Version nicht ermittelbar (Netz?) — weiter mit ${current:-unbekannt}"
    return 1
  fi
  if printf '%s' "$current" | grep -qF "$latest_version"; then
    return 1 # aktuell — bewusst ohne Log (Watcher laeuft mehrmals pro Stunde)
  fi
  echo "opencode update: ${current:-unbekannt} -> $latest_version"
  upd_home="$(mktemp -d)"
  if HOME="$upd_home" curl -fsSL --max-time 60 https://opencode.ai/v2/install | HOME="$upd_home" bash -s -- --no-modify-path >/tmp/opencode-update.log 2>&1 \
    && [ -x "$upd_home/.opencode/bin/opencode" ] \
    && sudo install -m 0755 "$upd_home/.opencode/bin/opencode" /usr/local/bin/opencode >>/tmp/opencode-update.log 2>&1; then
    echo "opencode update: installiert ($("$bin" --version 2>/dev/null || echo ok))"
    rm -rf "$upd_home"
    return 0
  fi
  echo "WARN: opencode update fehlgeschlagen (s. /tmp/opencode-update.log) — weiter mit Image-Stand"
  rm -rf "$upd_home"
  return 1
}

in_update_window() {
  # Arg: "VON-BIS" in Stunden, z.B. "5-21", "" = rund um die Uhr.
  # Containerzeit (Image-Default UTC). Return 0 = jetzt im Fenster.
  local spec="${1:-}"
  if [ -z "$spec" ]; then return 0; fi
  local from="${spec%%-*}"
  local to="${spec##*-}"
  case "$from$to" in ''|*[!0-9]*) return 0;; esac # ungueltig → immer
  local h
  h="$(date +%H)"
  h="${h#0}"
  if [ -z "$h" ]; then h=0; fi
  if [ "$from" -le "$to" ]; then
    if [ "$h" -ge "$from" ] && [ "$h" -lt "$to" ]; then return 0; else return 1; fi
  else
    if [ "$h" -ge "$from" ] || [ "$h" -lt "$to" ]; then return 0; else return 1; fi
  fi
}

server_idle() {
  # Return 0 = keine aktive Session (Neustart ok), 1 = busy/unbekannt (vertagen).
  # Auth per Basic wie Caddy upstream (User opencode + Serverpasswort).
  local pw="${OPENCODE_SERVER_PASSWORD:-${OPENCODE_PASSWORD:-}}"
  local resp count
  resp="$(curl -fsSL --http1.1 --max-time 10 -u "opencode:$pw" "http://127.0.0.1:${PORT:-8080}/api/session/active" 2>/dev/null || true)"
  if [ -z "$resp" ]; then echo "idle-check: API nicht erreichbar → vertagt"; return 1; fi
  count="$(printf '%s' "$resp" | python3 -c '
import json,sys
try:
  d = json.load(sys.stdin)
except Exception:
  print("ERR"); sys.exit(0)
data = d.get("data", d) if isinstance(d, dict) else d
# V2 liefert eine Map Session-ID -> Status; aeltere Builds nutzen eine Liste.
print(len(data) if isinstance(data, (dict, list)) else "ERR")
' 2>/dev/null || true)"
  if [ -z "$count" ] || [ "$count" = "ERR" ]; then echo "idle-check: Antwort unverstaendlich → vertagt"; return 1; fi
  if [ "$count" -gt 0 ]; then echo "idle-check: $count aktive Session(s) → vertagt"; return 1; fi
  return 0
}

watch_opencode_updates() {
  # Hintergrund-Watcher: prueft alle OPENCODE_UPDATE_INTERVAL Sekunden
  # (Default 1200 = 3x/Stunde) im Fenster OPENCODE_UPDATE_HOURS (Default "5-21",
  # Containerzeit/UTC) auf neue Releases. Bei Update + idle Server: SIGTERM an
  # PID 1 (serve, per exec unten) → Container stoppt → Restart-Policy startet
  # frisch mit neuem Binary. Bei busy Server: Neustart wird vertagt (oder per
  # OPENCODE_UPDATE_RESTART=always erzwungen).
  local bin="$1"
  local interval="${OPENCODE_UPDATE_INTERVAL:-1200}"
  case "$interval" in ''|*[!0-9]*) interval=1200;; esac
  if [ "$interval" -lt 300 ]; then interval=300; fi # Untergrenze 5 Min (Tippfehlerschutz)
  local hours="${OPENCODE_UPDATE_HOURS:-5-21}"
  local mode="${OPENCODE_UPDATE_RESTART:-idle}"
  echo "opencode watcher: alle ${interval}s im Fenster '${hours:-immer}' (Containerzeit), Neustart-Modus: $mode"
  while true; do
    sleep "$interval" &
    wait "$!" 2>/dev/null || true
    if ! in_update_window "$hours"; then continue; fi
    if update_opencode_binary "$bin"; then
      if [ "$mode" = "always" ]; then
        echo "opencode watcher: neues Binary → Container-Neustart (Modus always)"
        kill -TERM 1 2>/dev/null || true
        return 0
      fi
      if server_idle; then
        echo "opencode watcher: idle → Container-Neustart fuer neues Binary"
        kill -TERM 1 2>/dev/null || true
        return 0 # Restart-Policy uebernimmt; Watcher stirbt mit dem Container
      else
        echo "opencode watcher: neues Binary bereit, Neustart vertagt (Server busy)"
      fi
    fi
  done
}

if [ "${OPENCODE_AUTOUPDATE:-true}" = "true" ]; then
  update_opencode_binary "$BIN" || true
else
  echo "opencode update: deaktiviert (OPENCODE_AUTOUPDATE=false)"
fi

# --- Tailscale: privater Zugang zu lokal gestarteten Dev-Servern -------------
# Zweck: ein in diesem Container gestarteter Dev-Server (`pnpm dev`, `next dev`,
# `vite` …) ist sonst von aussen unerreichbar — code-dev hat bewusst keine
# veroeffentlichten Ports und kein extra_hosts (AGENTS.md §3). Der
# Userspace-Modus loest das ohne Sonderrechte: tailscaled nimmt
# eingehende TCP-Verbindungen auf der Tailnet-IP an und leitet sie auf
# 127.0.0.1:<port> DIESES Containers weiter. Also jeder Port, auf dem hier
# etwas lauscht — ohne Port-Publishing, ohne /dev/net/tun, ohne NET_ADMIN.
#
# Das ist ein ZUSATZ-Weg, kein Ersatz: der oeffentliche Weg (Caddy ->
# forward_auth -> Authentik-Outpost -> code-dev:8080) bleibt unberuehrt. Ueber
# den Tailnet-Weg ist Caddy nicht beteiligt, die Authentik-Gate gilt also nur
# fuer remote-code.<domain>. Warum forward_auth NICHT abgeschaltet wird, steht
# in TAILSCALE-PLAN.md Abschnitt 6.
#
# dind haengt in einem anderen Netzraum und ist deshalb vom Tailnet aus NICHT
# erreichbar (AGENTS.md §7). Wer eine DB im DinD braucht,
# braucht einen Forwarder IN diesem Container.
#
# Grundsatz: Tailscale ist additiv. Fehlt der Key, ist das Netz kaputt, oder
# startet tailscaled nicht, laeuft der Container normal weiter — der Weg darf
# opencode serve nie blockieren.
TS_DIR="$HOME/.local/share/tailscale"
TS_SOCK="$TS_DIR/tailscaled.sock"
TS_STATE="$TS_DIR/state"

ts() { tailscale --socket="$TS_SOCK" "$@"; }

start_tailscale() {
  if [ -z "${TS_AUTHKEY:-}" ]; then
    echo "tailscale: kein TS_AUTHKEY gesetzt -> ueber Tailnet nicht erreichbar"
    return 0
  fi
  mkdir -p "$TS_STATE" || true

  # --accept-dns=false ist Pflicht: tailscaled will sonst /etc/resolv.conf
  # umschreiben und damit Docker-DNS (127.0.0.11) im ganzen Container zerlegen.
  # MagicDNS laeuft clientseitig, die Namensaufloesung auf Mac/PC/Handy
  # funktioniert also trotzdem.
  tailscaled --tun=userspace-networking --statedir="$TS_STATE" --socket="$TS_SOCK" &
  local i
  for i in $(seq 1 30); do
    [ -S "$TS_SOCK" ] && break
    sleep 1
  done
  if [ ! -S "$TS_SOCK" ]; then
    echo "WARN: tailscaled-Socket kam nicht (s. /tmp/tailscaled.log) -> Start geht weiter"
    return 0
  fi

  # Auth-Key nur beim Erstlauf. Danach reicht der persistierte State im Volume
  # (AGENTS.md §8: Named Volumes ueberleben Image-Upgrades und Recreates) —
  # sonst waere die Tailnet-IP nach jedem Redeploy eine neue.
  # needsLogin kommt aus dem Status, nicht aus einem Plattencheck: der State
  # kann auch nach einem Abbruch zurueckgesetzt sein.
  local needs_login
  needs_login="$(ts status --json 2>/dev/null | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print("yes"); raise SystemExit(0)
print("yes" if d.get("BackendState") in ("NeedsLogin", "NoState") else "no")
' 2>/dev/null || echo yes)"
  if [ "$needs_login" = "yes" ]; then
    echo "tailscale: erstmalige Anmeldung mit TS_AUTHKEY"
    if ts up --authkey="$TS_AUTHKEY" --accept-dns=false \
             --hostname="${TS_TAILSCALE_HOSTNAME:-code-dev}"; then
      echo "tailscale: angemeldet als ${TS_TAILSCALE_HOSTNAME:-code-dev}"
    else
      echo "WARN: tailscale up fehlgeschlagen (s. /tmp/tailscaled.log) -> Start geht weiter"
    fi
  else
    echo "tailscale: State aktiv, keine erneute Anmeldung noetig"
  fi
  echo "tailscale: IP $(ts ip -4 2>/dev/null | tr -d '[:space:]' || echo unbekannt)"
}

start_tailscale

# opencode serve erzwingt Serverpasswort (Pflichtwert der Host-.env).
# OPENCODE_PASSWORD ist der aktuelle Name; OPENCODE_SERVER_PASSWORD ist Legacy.
if [ -z "${OPENCODE_PASSWORD:-${OPENCODE_SERVER_PASSWORD:-}}" ]; then
  echo "FEHLER: OPENCODE_PASSWORD (oder OPENCODE_SERVER_PASSWORD) fehlt (Host-.env)"; exit 1
fi
export OPENCODE_PASSWORD="${OPENCODE_PASSWORD:-$OPENCODE_SERVER_PASSWORD}"
export OPENCODE_SERVER_PASSWORD="$OPENCODE_PASSWORD"

PORT="${PORT:-8080}"
# Watcher als Hintergrundprozess starten (ueberlebt das exec unten, da bereits
# geforkt). Er beendet bei Update+Idle PID 1 per SIGTERM → Restart-Policy startet
# den Container frisch mit neuem Binary. Ohne Autoupdate: direkt exec wie bisher.
if [ "${OPENCODE_AUTOUPDATE:-true}" = "true" ]; then
  watch_opencode_updates "$BIN" &
fi

# /tmp-Bereinigung (2026-12-26): woechentliche Hintergrundschleife, erster
# Lauf sofort beim Start. Das Skript loescht nur Top-Level-Scratch-Eintraege
# aelter als 7 Tage bzw. — als Notbremse — die aeltesten Eintraege von
# /tmp/opencode bis unter ~20 GB, nie juenger als 24 h und nie einen
# Eintrag, den ein laufender Prozess nutzt. Hintergrund und Messwerte:
# Dockerfile (Abschnitt vor dem COPY von tmp-gc.sh). Per TMP_GC_ENABLED=false
# abschaltbar; das Fehlen des Skripts ist wie beim RAM-Waechter kein
# Startfehler, sondern schaltet die Schleife schlicht nicht ein.
watch_tmp_gc() {
  local interval="${TMP_GC_INTERVAL:-604800}"
  case "$interval" in ''|*[!0-9]*) interval=604800;; esac
  if [ "$interval" -lt 3600 ]; then interval=3600; fi # Untergrenze 1 h (Tippfehlerschutz)
  echo "tmp-gc watcher: alle ${interval}s (erster Lauf jetzt)"
  while true; do
    if [ -x /usr/local/bin/tmp-gc.sh ]; then
      /usr/local/bin/tmp-gc.sh || echo "tmp-gc: Lauf fehlgeschlagen (siehe oben)"
    fi
    sleep "$interval" &
    wait "$!" 2>/dev/null || true
  done
}

if [ "${TMP_GC_ENABLED:-true}" = "true" ] && [ -x /usr/local/bin/tmp-gc.sh ]; then
  watch_tmp_gc &
fi

# RAM-Waechter (2026-10-02, am 2026-10-20 umgebaut; Default am 2026-10-21
# geaendert): per Default wirkt Trigger A (cgroup-anon ohne Page-Cache) und
# sendet bei 85 % SIGTERM an PID 1, damit opencode geordnet beendet und der
# cgroup-OOM-Killer PID 1 nicht abrupt killt. Die Host-Eskalation B2/B3 ist
# bei der Default-Schwelle von 100 MB MemAvailable praktisch aus; ein gesetzter
# RAM_WATCHDOG_HOST_AVAILABLE_MB-Wert schaerft sie, ist aber keine
# Voraussetzung. Host-Swap wird nur gewarnt/protokolliert und loest keine
# Eskalation aus. Wenn B scharf ist und MemAvailable unter die Schwelle faellt,
# werden erst Speicherfresser-Kinder beendet, erst als letzte Stufe PID 1.
# Siehe die Begruendung im Dockerfile.
#
# Bewusst per RAM_WATCHDOG_ENABLED abschaltbar (default true): wenn jemand die
# 2-GB-dind-Regel von Hand setzt und den Speicher selbst im Blick hat, ist ein
# automatischer Neustart unerwartet. Die Abbruchbedingung ist bewusst NUR das
# Fehlen des Skripts — kein Fehler beim Start, sonst blockiert der Waechter
# niemals den Container-Start.
if [ "${RAM_WATCHDOG_ENABLED:-true}" = "true" ] && [ -x /usr/local/bin/ram-watchdog.sh ]; then
  /usr/local/bin/ram-watchdog.sh &
fi

# CORS: Browser-Clients (z.B. PWA https://ocweb.all-the.rest) brauchen
# --cors, sonst blockt der Browser cross-origin Requests mit "Failed to fetch".
# Origin kommt aus der Host-.env CORS_ORIGIN (Default: PWA).
CORS_ARG=""
if [ -n "${CORS_ORIGIN:-}" ]; then
  CORS_ARG="--cors ${CORS_ORIGIN}"
  echo "CORS: erlaube Origin ${CORS_ORIGIN}"
fi

# --- OpenCode als gemeinsamer Service (2026-12-20) --------------------------
# Seit V2 ist OpenCode Client-Server: `serve --service` startet den einen
# Hintergrund-Dienst, an den sich TUI, CLI und Web-Clients haengen. Vorher lief
# hier ein normaler `serve` auf :8080 UND daneben ein zweiter Service (von
# Clients gestartet) auf einem zufaelligen Localhost-Port - zwei Server auf
# einer DB. Jetzt ist der oeffentliche Server selbst der Service.
#
# Vor dem ersten `service set` die Registrierung des alten PID-Namespace
# entfernen. Sonst wartet OpenCode auf PID 1 (jetzt dieses Startskript)
# und bricht ab, bevor der neue Server starten kann.
STATE_DIR="$("$BIN" debug paths state)"
if [ -n "$STATE_DIR" ] && [ -f "$STATE_DIR/service.json" ]; then
  rm -f "$STATE_DIR/service.json"
  echo "Service: stale service.json aus dem letzten Lauf entfernt"
fi

# Die Service-Konfiguration liegt in ~/.config/opencode/service.json (Volume)
# und wird hier bei JEDEM Start aus der Umgebung gesetzt:
#   hostname/port  ein client-seitiges `opencode service restart` landet
#                  wieder auf 0.0.0.0:$PORT statt auf einem Zufallsport und
#                  reisst das Web-Gate nicht ab.
#   password       der Service-Modus ignoriert OPENCODE_PASSWORD aus der Env
#                  und erzeugt sonst ein zufaelliges Passwort. Caddy injiziert
#                  aber base64("opencode:$OPENCODE_PASSWORD") upstream -> der
#                  Service-Passwort MUSS identisch sein (sonst 401 auf /api/*).
#   cors           ueberlebt ebenfalls einen client-seitigen Restart.
"$BIN" service set hostname 0.0.0.0
"$BIN" service set port "$PORT"
"$BIN" service set password "$OPENCODE_PASSWORD"
if [ -n "${CORS_ORIGIN:-}" ]; then
  "$BIN" service set cors "$CORS_ORIGIN"
else
  # Auch eine entfernte Origin im persistenten Service-Profil widerrufen.
  "$BIN" service unset cors
fi

echo "Starte: $BIN serve --service --hostname 0.0.0.0 --port $PORT $CORS_ARG (workdir /projects)"
exec "$BIN" serve --service --hostname 0.0.0.0 --port "$PORT" $CORS_ARG

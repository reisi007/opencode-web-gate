#!/bin/sh
# =============================================================================
# tmp-gc.sh — begrenztes Aufraeumen der Scratch-Verzeichnisse im Container
# =============================================================================
# WARUM: Der Host-Root (/dev/vda4) lief am 2026-12-26 auf 100 % voll
# (2 MB frei), obwohl /projects per 100-GB-Loopback gedeckelt ist. Die
# Begrenzung greift nur fuer /projects; die Agenten-Tools schreiben ihre
# Arbeitskopien und Build-Artefakte zusaetzlich nach /tmp/opencode und
# /tmp/<scratch> — im Writable Layer des Containers, also auf dem
# Host-Root. Gemessen: code-dev /tmp/opencode = 101 GB,
# /tmp/ideas-cargo = 4,1 GB, code-remote-dind /tmp/ideas-cargo = 9,7 GB.
# Kein Job raeumte das je auf (dind-image-gc.sh fasst nur den DinD-Daemon
# an, nicht das Container-/tmp).
#
# SCHUTZREGEL (Fail-Closed, endere seit dem Vorfall 2026-12-28):
# Alter, Groesse oder ein fehlendes Aktivitaetssignal sind NIE eine
# Freigabe. Ein Eintrag darf nur geloescht werden, wenn er positiv als
# regenerierbarer Scratch klassifiziert ist UND keine Schutzkriterien
# erfuellt. Bei unklarer Zuordnung (Prueffehler, leerer /proc-Snapshot,
# Session-DB nicht lesbar/abfragbar, Symlink) wird immer uebersprungen
# — auch unter akutem Speicherplatzmangel.
#   Geschuetzt sind immer: Git-Worktrees (`.git`-Marker oben oder
#   verschachtelt, registrierte Worktrees aus den Haupt-Repos unter
#   $TMP_GC_PROJECTS_DIR), Eintraege mit offener Session in der
#   opencode-DB, Eintraege in Benutzung durch laufende Prozesse
#   (frischer /proc-Snapshot, Re-Check unmittelbar vor dem Loeschen),
#   Symlinks und Session-Metadatendateien (sessions.json).
# Vorfall 2026-12-28 21:30: MIN_AGE=0 + Groessen-Notbremse loeschte
# 21 registrierte Worktrees / 11 Sessions aus /tmp/opencode (126 GiB).
# Seither: Mindestalter im Notfall bleibt 24 h (nie 0), Worktrees
# werden nie per `rm -rf` geloescht.
#
# DREISTUFIGES VORGEHEN in Phase 2, wenn die Scratch-Decke sonst
# nicht erreicht wird:
#   A. Sichere Scratch-Eintraege (s. o.) aelteste zuerst loeschen.
#   B. In geschuetzten Worktrees nur regenerierbare Temp-/Build-
#      Verzeichnisse reduzieren (node_modules, target, __pycache__,
#      .cache, .next, .turbo) — der Worktree selbst bleibt bestehen.
#   C. NUR im Notfall-Modus (TMP_GC_ALLOW_STALE_WORKTREE_REMOVE=1,
#      setzt der Host-Wrapper code-tmp-gc.sh) und nur wenn A+B nicht
#      reichen: nachweislich veraltete, SAUBERE Worktrees entfernen —
#      alle Kriterien muessen gelten: > TMP_GC_STALE_DAYS (Default 14)
#      Tage alt (Verzeichnis-mtime und letzter Commit), `git status
#      --porcelain` leer (keine uncommitted/untracked Daten), nicht
#      gelockt, keine offene Session, kein Prozess, keine ignorierten
#      ungesicherten Daten (nur regenerierbare Temp-Verzeichnisse sind
#      als ignorierte Eintraege erlaubt — .env/*.db o. ae. lehnen ab).
#      Entfernt wird per
#      `git worktree remove` (haelt die Repo-Registry konsistent),
#      nie per rm -rf. Dirty oder unklare Worktrees faellt diese
#      Stufe nie — sie brauchen einen Menschen.
#
# ZWEI PHASEN (beide nur fuer Top-Level-Eintraege):
#   1. Alter: Eintraege, die seit TMP_GC_RETENTION_DAYS (Default 7)
#      nicht mehr angefasst wurden UND die Schutzpruefung passieren.
#      Worktrees/Sessions/Symlinks werden hier uebersprungen.
#   2. Groesse (Notbremse): Bleibt $SCRATCH_DIR ueber TMP_GC_MAX_GB
#      (Default 20), wird gemaess Stufe A/B/C reduziert — nie juenger
#      als TMP_GC_MIN_AGE_HOURS (Default 24; Notfall setzt 24, nie 0).
#
# Parallelschutz: ein flock auf $TMP_GC_LOCK_FILE verhindert, dass
# Container-Watcher und Host-Wrapper gleichzeitig loeschen; der
# /proc-Snapshot wird zu Beginn jeder Phase und vor jeder Loeschung
# erneut aufgebaut (Re-Check statt Einmal-Snapshot). Bleibt ein
# Rest-Race (neuer Prozess zwischen Re-Check und rm im selben
# Moment), ist das dokumentiert — die Git-/Session-Guards decken
# aber auch den Fall ab, dass kein Prozess (mehr) im Worktree steht.
#
# POSIX-sh statt bash: das Skript muss in code-dev (Debian) UND im
# DinD-Container (Alpine, kein bash) laufen — so erlebt 2026-12-26 mit
# "env: can't execute 'bash'" beim ersten Wrapper-Lauf.
#
# KEIN Cron im Image: der Entrypoint startet dieses Skript woechentlich
# als Hintergrundschleife (siehe watch_tmp_gc in entrypoint.sh), der
# erste Lauf erfolgt sofort beim Containerstart. Bis zum naechsten
# Image-Deploy uebernimmt ein Host-Cron denselben Job per docker exec
# (/usr/local/bin/code-tmp-gc.sh auf dem VPS, woechentlich).
#
# Aufruf:
#   tmp-gc.sh             # echter Lauf
#   tmp-gc.sh --dry-run   # nur zeigen, was geloescht wuerde
# Env: TMP_GC_RETENTION_DAYS=7 TMP_GC_MAX_GB=20 TMP_GC_MIN_AGE_HOURS=24
#      TMP_GC_SCRATCH_DIR=/tmp/opencode TMP_GC_DIR=/tmp
#      TMP_GC_STALE_DAYS=14 TMP_GC_ALLOW_STALE_WORKTREE_REMOVE=0|1
#      TMP_GC_SESSION_DB=/home/dev/.local/share/opencode/opencode.db
#      TMP_GC_PROJECTS_DIR=/projects TMP_GC_PROC_ROOT=/proc
#      TMP_GC_LOCK_FILE=/tmp/.tmp-gc.lock
# =============================================================================

set -u

# Versionsmarker: code-tmp-gc.sh (Host-Wrapper) verweigert die
# Ausfuehrung von Host-Kopien ohne diesen Marker, damit ein
# veralteter Stand (vor dem Worktree-Guard vom 2026-12-29) per
# docker cp nie wieder in die Container zurueckgespielt wird.
# shellcheck disable=SC2034  # Marker für den Host-Wrapper (grep), nicht für dieses Skript
TMP_GC_GUARD_VERSION=2

RETENTION_DAYS="${TMP_GC_RETENTION_DAYS:-7}"
MAX_GB="${TMP_GC_MAX_GB:-20}"
MIN_AGE_HOURS="${TMP_GC_MIN_AGE_HOURS:-24}"
SCRATCH_DIR="${TMP_GC_SCRATCH_DIR:-/tmp/opencode}"
TMP_DIR="${TMP_GC_DIR:-/tmp}"
STALE_DAYS="${TMP_GC_STALE_DAYS:-14}"
ALLOW_STALE_REMOVE="${TMP_GC_ALLOW_STALE_WORKTREE_REMOVE:-0}"
SESSION_DB="${TMP_GC_SESSION_DB:-/home/dev/.local/share/opencode/opencode.db}"
PROJECTS_DIR="${TMP_GC_PROJECTS_DIR:-/projects}"
PROC_ROOT="${TMP_GC_PROC_ROOT:-/proc}"
LOCK_FILE="${TMP_GC_LOCK_FILE:-/tmp/.tmp-gc.lock}"
DRY_RUN=0

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,110p' "$0"; exit 0 ;;
    *) echo "Unbekanntes Argument: $arg" >&2; exit 2 ;;
  esac
done

case "$RETENTION_DAYS" in ''|*[!0-9]*) RETENTION_DAYS=7 ;; esac
case "$MAX_GB" in ''|*[!0-9]*) MAX_GB=20 ;; esac
case "$MIN_AGE_HOURS" in ''|*[!0-9]*) MIN_AGE_HOURS=24 ;; esac
case "$STALE_DAYS" in ''|*[!0-9]*) STALE_DAYS=14 ;; esac

log() { echo "[$(date '+%F %T')] tmp-gc: $*"; }

# Git-Aufrufe muessen auch als Container-root auf dev-eigenen
# Worktrees funktionieren (dubious ownership sonst fail-closed und
# Stufe C tot). safe.directory gilt nur fuer diesen einen Aufruf.
git_gc() { git -c safe.directory='*' "$@"; }

# --- Sperre gegen parallele Laeufe (Watcher vs. Host-Wrapper) ---------------
if [ "${TMP_GC_NO_LOCK:-0}" != "1" ] && command -v flock >/dev/null 2>&1; then
  # Probe in der Subshell: ein fehlschlagendes `exec`-Redirection in
  # der Hauptshell wuerde dash/sh sofort beenden (Sonder-Builtin).
  if ! ( exec 9>>"$LOCK_FILE" ) 2>/dev/null; then
    # Cross-User-Fall (live 2026-12-29 erlebt): ein von `dev`
    # angelegtes 0644-Lockfile laesst sich vom gemappten
    # Container-root nicht oeffnen (UserNS/SELinux) — der Lauf darf
    # daran nicht fail-closed sterben, sondern faellt auf ein
    # per-User-Lock zurueck (Parallelschutz dann nur pro User;
    # die Git-/Session-/Re-Check-Guards bleiben unberuehrt).
    FALLBACK_LOCK="/tmp/.tmp-gc.$(id -u 2>/dev/null || echo x).lock"
    log "WARNUNG: Lock-Datei $LOCK_FILE nicht oeffnbar (fremde Rechte?) — Fallback auf $FALLBACK_LOCK"
    LOCK_FILE="$FALLBACK_LOCK"
    # Ebenfalls per Subshell-Probe: ein `exec`-Fehler in der
    # Hauptshell beendet dash sonst still mit Exit 2 vor dem ||.
    if ! ( exec 9>>"$LOCK_FILE" ) 2>/dev/null; then
      log "FEHLER: auch Fallback-Lock $LOCK_FILE nicht oeffnbar — Abbruch ohne Loeschung"
      exit 1
    fi
    exec 9>>"$LOCK_FILE" 2>/dev/null || { log "FEHLER: auch Fallback-Lock $LOCK_FILE nicht oeffnbar — Abbruch ohne Loeschung"; exit 1; }
  else
    exec 9>>"$LOCK_FILE" 2>/dev/null || { log "FEHLER: Lock-Datei $LOCK_FILE nicht oeffnbar — Abbruch ohne Loeschung"; exit 1; }
  fi
  # Cross-User: ein Root-Lauf darf das Lockfile nicht fuer den
  # dev-Watcher unbeschreibbar hinterlassen (0644 root) — sonst ist
  # dessen GC bis zum Container-Recreate tot.
  chmod 666 "$LOCK_FILE" 2>/dev/null || true
  if ! flock -n 9 2>/dev/null; then
    log "uebersprungen: ein anderer tmp-gc-Lauf haelt die Sperre ($LOCK_FILE)"
    exit 0
  fi
else
  log "WARNUNG: kein flock verfuegbar — Parallelschutz DEAKTIVIERT (TMP_GC_NO_LOCK=1 oder flock fehlt); parallele Laeufe koennen sich ueberlappen"
fi

# --- In-Use-Snapshot ----------------------------------------------------------
# Alle cwd-/exe-/fd-Ziele und Kommandozeilen in eine Datei sammeln;
# in_use() ist dann ein grep darauf. Substring- statt exakt-Vergleich
# ist die sichere Seite: eher zu viel behalten. Der Snapshot wird vor
# jeder Phase und in remove_entry unmittelbar vor dem Loeschen neu
# aufgebaut. Ein leerer Snapshot (kaputtes/verstecktes /proc) ist
# Fail-Closed: dann wird gar nichts geloescht.
SNAPFILE="$(mktemp)"
WT_LIST="$(mktemp)"
LOCKED_LIST="$(mktemp)"
trap 'rm -f "$SNAPFILE" "$WT_LIST" "$LOCKED_LIST"' 0
SNAP_COUNT=0

build_inuse_snapshot() {
  p=""; f=""; t=""; SNAP_COUNT=0
  : > "$SNAPFILE"
  for p in "$PROC_ROOT"/[0-9]*; do
    [ -r "$p/cmdline" ] || continue
    SNAP_COUNT=$((SNAP_COUNT + 1))
    tr '\0' ' ' < "$p/cmdline" 2>/dev/null >> "$SNAPFILE"
    printf '\n' >> "$SNAPFILE"
    for f in "$p/cwd" "$p/exe" "$p"/fd/*; do
      [ -e "$f" ] || [ -L "$f" ] || continue
      t="$(readlink "$f" 2>/dev/null || true)"
      [ -n "$t" ] && printf '%s\n' "$t" >> "$SNAPFILE"
    done
  done
}

in_use() {
  grep -qF -- "$1" "$SNAPFILE" 2>/dev/null
}

# --- Registrierte Worktrees aus den Haupt-Repos einsammeln ------------------
# $PROJECTS_DIR/<repo>/.git/worktrees/<id>/gitdir zeigt auf den
# Worktree-Pfad; ein sibling `locked` markiert gelockte Worktrees.
# Auch ein Worktree ohne (mehr) vorhandenes .git im Eintrag selbst
# bleibt so geschuetzt.
build_worktree_lists() {
  : > "$WT_LIST"; : > "$LOCKED_LIST"
  for gd in "$PROJECTS_DIR"/*/.git/worktrees/*/gitdir \
            "$PROJECTS_DIR"/*/*/.git/worktrees/*/gitdir; do
    [ -r "$gd" ] || continue
    reg="$(cat "$gd" 2>/dev/null || true)"
    [ -n "$reg" ] || continue
    # gitdir-Inhalt ist "<worktree>/.git" — auf den Worktree-Pfad
    # selbst normalisieren, sonst matcht is_locked nie (Review F2).
    case "$reg" in */.git) reg="${reg%/.git}" ;; esac
    if [ -d "$reg" ]; then
      canon="$(cd "$reg" 2>/dev/null && pwd -P)"
      [ -n "$canon" ] && reg="$canon"
    fi
    printf '%s\n' "$reg" >> "$WT_LIST"
    if [ -e "$(dirname "$gd")/locked" ]; then
      printf '%s\n' "$reg" >> "$LOCKED_LIST"
    fi
  done
}

is_registered() {
  # $1 = Eintrag; 0 = Eintrag ist oder enthaelt einen registrierten Worktree
  while IFS= read -r reg; do
    [ -n "$reg" ] || continue
    case "$reg" in
      "$1"|"$1"/*) return 0 ;;
    esac
  done < "$WT_LIST"
  return 1
}

is_locked() {
  grep -qxF -- "$1" "$LOCKED_LIST" 2>/dev/null
}

has_git_marker() {
  # $1 = Eintrag; 0 = .git oben oder verschachtelt (Tiefe <= 3)
  [ -e "$1/.git" ] || [ -L "$1/.git" ] && return 0
  [ -d "$1" ] || return 1
  nested="$(find "$1" -maxdepth 3 -name .git -print -quit 2>/dev/null)"
  [ -n "$nested" ] && return 0
  return 1
}

# Session-Guard ueber die opencode-DB (read-only):
# Rueckgabe 0 = offene Session -> geschuetzt; 1 = keine offene Session;
# 2 = unbekannt (DB da, aber nicht abfragbar) -> Fail-Closed.
session_status() {
  entry="$1"
  [ -r "$SESSION_DB" ] || return 1
  command -v sqlite3 >/dev/null 2>&1 || return 2
  esc="$(printf '%s' "$entry" | sed "s/'/''/g")"
  out="$(sqlite3 -readonly "$SESSION_DB" \
    "SELECT COUNT(*) FROM session_v2 WHERE (time_archived IS NULL OR time_archived = 0) AND (directory = '$esc' OR directory LIKE '$esc/%');" \
    2>/dev/null)" || return 2
  case "$out" in ''|*[!0-9]*) return 2 ;; esac
  [ "$out" -gt 0 ] && return 0
  return 1
}

# Klassifikation fuer Stufe A (rm -rf auf Top-Level-Eintrag):
# Rueckgabe 0 = als regenerierbarer Scratch freigegeben;
# 1 = geschuetzt/unklar (REASON gesetzt). Setzt GUARD_REASON.
classify_scratch() {
  GUARD_REASON=""
  ce="$1"
  if [ -L "$ce" ]; then GUARD_REASON="Symlink (wird nie verfolgt)"; return 1; fi
  if [ ! -e "$ce" ]; then GUARD_REASON="nicht vorhanden (Race)"; return 1; fi
  case "$(basename "$ce")" in
    sessions.json) GUARD_REASON="Session-Metadatendatei"; return 1 ;;
  esac
  if is_registered "$ce"; then GUARD_REASON="registrierter Git-Worktree"; return 1; fi
  if has_git_marker "$ce"; then GUARD_REASON="Git-Worktree (.git-Marker)"; return 1; fi
  session_status "$ce"
  ss=$?
  if [ "$ss" -eq 0 ]; then GUARD_REASON="offene Session in opencode-DB"; return 1; fi
  if [ "$ss" -eq 2 ]; then GUARD_REASON="Session-DB nicht pruefbar (fail-closed)"; return 1; fi
  if in_use "$ce"; then GUARD_REASON="in Benutzung (laufender Prozess)"; return 1; fi
  return 0
}

remove_entry() {
  entry_path="$1"
  # Unmittelbarer Zustand vor der Loeschung: Snapshot frisch aufbauen
  # und Klassifikation komplett erneut pruefen (Race-Schutz).
  build_inuse_snapshot
  if [ "$SNAP_COUNT" -eq 0 ]; then
    log "FEHLER: /proc-Snapshot leer — behalte (fail-closed): $entry_path"
    return 0
  fi
  if ! classify_scratch "$entry_path"; then
    log "behalte (geschuetzt: $GUARD_REASON): $entry_path"
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    log "DRY-RUN wuerde loeschen: $entry_path"
    return 0
  fi
  if rm -rf -- "$entry_path" 2>/dev/null; then
    log "geloescht: $entry_path"
  else
    log "WARN: nicht loeschbar (fremde Rechte?): $entry_path"
  fi
}

dir_kb() { du -sk -- "$1" 2>/dev/null | cut -f1; }

# mtime als Epoch-Sekunden, portabel (GNU stat, BSD stat, date-Fallback).
entry_mtime() {
  # GNU: stat -c %Y; BSD/macOS: stat -f %m (mtime als Epoch-Sekunden).
  stat -c %Y -- "$1" 2>/dev/null || stat -f %m -- "$1" 2>/dev/null \
    || date -r "$1" +%s 2>/dev/null || echo 0
}

# --- Stufe B: regenerierbare Temp-Verzeichnisse in einem Worktree -----------
# A directory name is not proof of disposability. Protect tracked and
# nonignored untracked content (including nested repositories) and fail closed
# when the Git inventory cannot be obtained. Only ignored/empty build trees
# may be removed.
worktree_temp_safe() {
  wt_root="$1"
  temp_path="$2"
  case "$temp_path" in "$wt_root"/*) ;; *) return 1 ;; esac
  relative="${temp_path#"$wt_root"/}"
  top="$(git_gc -C "$wt_root" rev-parse --show-toplevel 2>/dev/null)" || return 1
  [ "$top" = "$wt_root" ] || return 1
  nested="$(find "$temp_path" -name .git -print -quit 2>/dev/null)" || return 1
  [ -z "$nested" ] || return 1
  files="$(git_gc -C "$wt_root" --literal-pathspecs ls-files --cached --others --exclude-standard -- "$relative" 2>/dev/null)" || return 1
  [ -z "$files" ]
}

prune_worktree_temps() {
  wt="$1"
  [ -d "$wt" ] && [ ! -L "$wt" ] || return 0
  if is_locked "$wt"; then
    log "behalte (Worktree gelockt, Stufe B): $wt"
    return 0
  fi
  session_status "$wt"
  ss=$?
  if [ "$ss" -eq 0 ]; then
    log "behalte (offene Session, Stufe B): $wt"
    return 0
  fi
  if [ "$ss" -eq 2 ]; then
    log "behalte (Session-DB nicht pruefbar, fail-closed, Stufe B): $wt"
    return 0
  fi
  build_inuse_snapshot
  [ "$SNAP_COUNT" -gt 0 ] || { log "behalte (leerer /proc-Snapshot, fail-closed): $wt"; return 0; }
  temp_cutoff_s=$(( $(date +%s) - MIN_AGE_HOURS * 3600 ))
  temp_list="$(mktemp)"
  find "$wt" -type d \( -name node_modules -o -name target -o -name __pycache__ \
       -o -name .cache -o -name .next -o -name .turbo \) -prune -print \
       2>/dev/null > "$temp_list"
  while IFS= read -r tdir; do
    [ -n "$tdir" ] || continue
    if [ -L "$tdir" ]; then
      log "behalte (Symlink, Stufe B): $tdir"
      continue
    fi
    # Re-Check unmittelbar vor jeder Loeschung: frischer Snapshot
    # und Mindestalter des Temp-Verzeichnisses selbst (Review F4).
    build_inuse_snapshot
    if [ "$SNAP_COUNT" -eq 0 ]; then
      log "behalte (leerer /proc-Snapshot, fail-closed, Stufe B): $tdir"
      continue
    fi
    tdir_mtime="$(entry_mtime "$tdir")"
    case "$tdir_mtime" in ''|*[!0-9-]*) tdir_mtime=0 ;; esac
    if [ "$tdir_mtime" -gt "$temp_cutoff_s" ]; then
      log "behalte (Temp-Verzeichnis juenger als ${MIN_AGE_HOURS}h, Stufe B): $tdir"
      continue
    fi
    if in_use "$tdir"; then
      log "behalte (in Benutzung, Stufe B): $tdir"
      continue
    fi
    if ! worktree_temp_safe "$wt" "$tdir"; then
      log "behalte (Git-Inhalt oder nicht sicher pruefbar, Stufe B): $tdir"
      continue
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
      log "DRY-RUN wuerde Temp-Verzeichnis loeschen (Stufe B): $tdir"
      continue
    fi
    if rm -rf -- "$tdir" 2>/dev/null; then
      log "Temp-Verzeichnis in Worktree geloescht (Stufe B): $tdir"
    else
      log "WARN: Temp-Verzeichnis nicht loeschbar (Stufe B): $tdir"
    fi
  done < "$temp_list"
  rm -f "$temp_list"
}

# --- Stufe C: nachweislich veralteter, sauberer Worktree ---------------------
# Rueckgabe 0 = alle Kriterien erfuellt; 1 = nicht erfuellt (REASON gesetzt).
stale_worktree_ok() {
  GUARD_REASON=""
  se="$1"
  if [ "$ALLOW_STALE_REMOVE" != "1" ]; then
    GUARD_REASON="Stufe C im Normalbetrieb gesperrt"; return 1
  fi
  if [ -L "$se" ] || [ ! -d "$se" ]; then
    GUARD_REASON="kein reales Verzeichnis"; return 1
  fi
  if ! has_git_marker "$se" && ! is_registered "$se"; then
    GUARD_REASON="kein Git-Worktree"; return 1
  fi
  command -v git >/dev/null 2>&1 || { GUARD_REASON="git nicht vorhanden"; return 1; }
  if is_locked "$se"; then GUARD_REASON="Worktree gelockt (git locked)"; return 1; fi
  now_s="$(date +%s)"
  mtime="$(entry_mtime "$se")"
  case "$mtime" in ''|*[!0-9-]*) GUARD_REASON="mtime nicht lesbar (fail-closed)"; return 1 ;; esac
  if [ $((now_s - mtime)) -le $((STALE_DAYS * 86400)) ]; then
    GUARD_REASON="zu frisch (Verzeichnis-mtime < ${STALE_DAYS}d)"; return 1
  fi
  last_commit="$(git_gc -C "$se" log -1 --format=%ct 2>/dev/null || true)"
  case "$last_commit" in
    ''|*[!0-9]*) GUARD_REASON="kein Commit lesbar (fail-closed)"; return 1 ;;
  esac
  if [ $((now_s - last_commit)) -le $((STALE_DAYS * 86400)) ]; then
    GUARD_REASON="letzter Commit < ${STALE_DAYS}d alt"; return 1
  fi
  dirty="$(git_gc -C "$se" status --porcelain --untracked-files=normal 2>/dev/null)" \
    || { GUARD_REASON="git status nicht ausfuehrbar (fail-closed)"; return 1; }
  if [ -n "$dirty" ]; then
    GUARD_REASON="ungesicherte Aenderungen (git status nicht leer)"; return 1
  fi
  # Ignorierte Dateien (z. B. .env, *.db) sind ungesicherte Daten und
  # wuerden von `git worktree remove` mitgeloescht (Review F1) — nur
  # regenerierbare Temp-Verzeichnisse (Stufe-B-Liste) sind erlaubt,
  # alles andere lehnt Stufe C fail-closed ab.
  ig_list="$(mktemp)"
  if ! git_gc -C "$se" status --porcelain --untracked-files=all --ignored=matching \
       > "$ig_list" 2>/dev/null; then
    rm -f "$ig_list"
    GUARD_REASON="git status --ignored nicht ausfuehrbar (fail-closed)"; return 1
  fi
  ig_bad=""
  while IFS= read -r ig_line; do
    case "$ig_line" in
      '!! '*) ig_rel="${ig_line#!! }" ;;
      *) continue ;;
    esac
    case "$ig_rel" in
      \"*) ig_bad="$ig_rel"; break ;;
    esac
    ig_rest="$ig_rel"; ig_ok=0
    while [ -n "$ig_rest" ]; do
      ig_comp="${ig_rest%%/*}"
      case "$ig_rest" in */*) ig_rest="${ig_rest#*/}" ;; *) ig_rest="" ;; esac
      case "$ig_comp" in
        node_modules|target|__pycache__|.cache|.next|.turbo) ig_ok=1; break ;;
      esac
    done
    if [ "$ig_ok" -eq 0 ]; then ig_bad="$ig_rel"; break; fi
  done < "$ig_list"
  rm -f "$ig_list"
  if [ -n "$ig_bad" ]; then
    GUARD_REASON="ignorierte ungesicherte Daten vorhanden: $ig_bad"; return 1
  fi
  session_status "$se"
  ss=$?
  if [ "$ss" -eq 0 ]; then GUARD_REASON="offene Session in opencode-DB"; return 1; fi
  if [ "$ss" -eq 2 ]; then GUARD_REASON="Session-DB nicht pruefbar (fail-closed)"; return 1; fi
  if in_use "$se"; then GUARD_REASON="in Benutzung (laufender Prozess)"; return 1; fi
  return 0
}

remove_stale_worktree() {
  se="$1"
  build_inuse_snapshot
  if [ "$SNAP_COUNT" -eq 0 ]; then
    log "behalte (leerer /proc-Snapshot, fail-closed, Stufe C): $se"
    return 0
  fi
  if ! stale_worktree_ok "$se"; then
    log "behalte (Stufe C nicht erfuellt: $GUARD_REASON): $se"
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    log "DRY-RUN wuerde Worktree entfernen (Stufe C, git worktree remove): $se"
    return 0
  fi
  # Entfernung ueber das Haupt-Repo, damit die Registry konsistent
  # bleibt; schlaegt das fehl (z. B. doch dirty/locked), wird nichts
  # per Hand geloescht — der Worktree bleibt und wird geloggt.
  common="$(git_gc -C "$se" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  main_repo="$(dirname "$common")"
  if [ -n "$common" ] && git_gc -C "$main_repo" worktree remove -- "$se" 2>/dev/null; then
    log "Worktree entfernt (Stufe C, git worktree remove): $se"
  else
    log "WARN: git worktree remove fehlgeschlagen — Worktree bleibt: $se"
  fi
}

build_inuse_snapshot
build_worktree_lists
log "Start: retention=${RETENTION_DAYS}d max=${MAX_GB}G min_age=${MIN_AGE_HOURS}h stale=${STALE_DAYS}d allow_stale_remove=$ALLOW_STALE_REMOVE scratch=$SCRATCH_DIR dry_run=$DRY_RUN"
if [ "$SNAP_COUNT" -eq 0 ]; then
  log "FEHLER: /proc-Snapshot leer ($PROC_ROOT) — Abbruch ohne jede Loeschung (fail-closed)"
  exit 1
fi
[ -d "$SCRATCH_DIR" ] && log "  vorher: $(du -sh -- "$SCRATCH_DIR" 2>/dev/null | cut -f1) in $SCRATCH_DIR"

# --- Phase 1: Alter ---------------------------------------------------------
# Top-Level-Eintraege in /tmp und im Scratch-Verzeichnis, die seit
# RETENTION_DAYS nicht mehr angefasst wurden UND die Schutzpruefung
# (remove_entry -> classify_scratch mit frischem Snapshot) passieren.
build_inuse_snapshot
for root in "$TMP_DIR" "$SCRATCH_DIR"; do
  [ -d "$root" ] || continue
  list_file="$(mktemp)"
  find "$root" -mindepth 1 -maxdepth 1 -mtime "+$RETENTION_DAYS" > "$list_file" 2>/dev/null
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    [ "$entry" = "$SCRATCH_DIR" ] && continue
    [ "$entry" = "$LOCK_FILE" ] && continue
    remove_entry "$entry"
  done < "$list_file"
  rm -f "$list_file"
done

# --- Phase 2: Groesse (dreistufig) ------------------------------------------
if [ -d "$SCRATCH_DIR" ]; then
  max_kb=$((MAX_GB * 1024 * 1024))
  cur_kb="$(dir_kb "$SCRATCH_DIR")"; cur_kb="${cur_kb:-0}"
  if [ "$cur_kb" -gt "$max_kb" ]; then
    log "  Groessen-Notbremse: $SCRATCH_DIR ist $(du -sh -- "$SCRATCH_DIR" 2>/dev/null | cut -f1), erlaubt ~${MAX_GB}G"
    cutoff_s=$(( $(date +%s) - MIN_AGE_HOURS * 3600 ))
    build_inuse_snapshot
    order_file="$(mktemp)"
    for entry in "$SCRATCH_DIR"/* "$SCRATCH_DIR"/.[!.]*; do
      [ -e "$entry" ] || [ -L "$entry" ] || continue
      mtime="$(entry_mtime "$entry")"
      printf '%s %s\n' "$mtime" "$entry" >> "$order_file"
    done
    sorted_file="$(mktemp)"
    sort -n "$order_file" 2>/dev/null | cut -d' ' -f2- > "$sorted_file"
    rm -f "$order_file"

    # Stufe A: nur freigegebene Scratch-Eintraege, aelteste zuerst.
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      [ "$cur_kb" -le "$max_kb" ] && break
      mtime="$(entry_mtime "$entry")"
      [ "$mtime" -gt "$cutoff_s" ] && continue
      kb="$(dir_kb "$entry")"; kb="${kb:-0}"
      before_exists=0; [ -e "$entry" ] || [ -L "$entry" ] && before_exists=1
      remove_entry "$entry"
      if [ "$DRY_RUN" -eq 0 ] && [ "$before_exists" -eq 1 ]; then
        [ -e "$entry" ] || [ -L "$entry" ] || cur_kb=$((cur_kb - kb))
      fi
    done < "$sorted_file"

    # Stufe B: Temp-Verzeichnisse in geschuetzten Worktrees reduzieren.
    if [ "$cur_kb" -gt "$max_kb" ]; then
      log "  Stufe B: Scratch weiter ueber der Decke — reduziere Temp-Verzeichnisse in Worktrees"
      while IFS= read -r entry; do
        [ "$cur_kb" -le "$max_kb" ] && break
        [ -d "$entry" ] && [ ! -L "$entry" ] || continue
        if has_git_marker "$entry" || is_registered "$entry"; then
          prune_worktree_temps "$entry"
          if [ "$DRY_RUN" -eq 0 ]; then
            cur_kb="$(dir_kb "$SCRATCH_DIR")"; cur_kb="${cur_kb:-0}"
          fi
        fi
      done < "$sorted_file"
    fi

    # Stufe C: nur Notfall + nachweislich veraltete, saubere Worktrees.
    if [ "$cur_kb" -gt "$max_kb" ] && [ "$ALLOW_STALE_REMOVE" = "1" ]; then
      log "  Stufe C: Scratch weiter ueber der Decke — pruefe veraltete, saubere Worktrees (>${STALE_DAYS}d)"
      while IFS= read -r entry; do
        [ "$cur_kb" -le "$max_kb" ] && break
        [ -d "$entry" ] && [ ! -L "$entry" ] || continue
        if has_git_marker "$entry" || is_registered "$entry"; then
          remove_stale_worktree "$entry"
          if [ "$DRY_RUN" -eq 0 ]; then
            cur_kb="$(dir_kb "$SCRATCH_DIR")"; cur_kb="${cur_kb:-0}"
          fi
        fi
      done < "$sorted_file"
    fi

    if [ "$cur_kb" -gt "$max_kb" ]; then
      log "  HINWEIS: Scratch-Decke nicht erreicht (noch $(du -sh -- "$SCRATCH_DIR" 2>/dev/null | cut -f1)) — restliche Eintraege sind geschuetzt/unklar und wurden fail-closed behalten; manuelles Eingreifen noetig"
    fi
    rm -f "$sorted_file"
  fi
fi

[ -d "$SCRATCH_DIR" ] && log "Ende: $(du -sh -- "$SCRATCH_DIR" 2>/dev/null | cut -f1) in $SCRATCH_DIR"
log "fertig."

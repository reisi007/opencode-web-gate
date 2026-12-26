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
# ZWEI PHASEN, beide nur fuer Top-Level-Eintraege (Loeschen ganzer
# Scratch-Verzeichnisse, nie einzelner Dateien in einem aktiven Baum):
#   1. Alter: Eintraege, die seit TMP_GC_RETENTION_DAYS (Default 7)
#      nicht mehr angefasst wurden, werden geloescht.
#   2. Groesse (Notbremse): Bleibt $SCRATCH_DIR danach ueber
#      TMP_GC_MAX_GB (Default 20), werden die aeltesten Top-Level-
#      Eintraege geloescht, bis die Grenze erreicht ist — aber nie
#      Eintraege, die in den letzten TMP_GC_MIN_AGE_HOURS (Default 24)
#      angefasst wurden. Das haelt auch eine einzelne wilde Woche
#      unter der Decke, ohne laufende Builds zu treffen.
#
# SCHUTZ: Ein Eintrag, den ein laufender Prozess als cwd, geoeffnete
# Datei, Binary oder in der Kommandozeile nutzt (Snapshot aus /proc,
# einmalig zu Beginn), wird nie geloescht. Zusaetzlich fasst das Skript
# unter dem Sticky-Bit von /tmp ohnehin nur eigene Dateien an.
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
# =============================================================================

set -u

RETENTION_DAYS="${TMP_GC_RETENTION_DAYS:-7}"
MAX_GB="${TMP_GC_MAX_GB:-20}"
MIN_AGE_HOURS="${TMP_GC_MIN_AGE_HOURS:-24}"
SCRATCH_DIR="${TMP_GC_SCRATCH_DIR:-/tmp/opencode}"
TMP_DIR="${TMP_GC_DIR:-/tmp}"
DRY_RUN=0

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,46p' "$0"; exit 0 ;;
    *) echo "Unbekanntes Argument: $arg" >&2; exit 2 ;;
  esac
done

case "$RETENTION_DAYS" in ''|*[!0-9]*) RETENTION_DAYS=7 ;; esac
case "$MAX_GB" in ''|*[!0-9]*) MAX_GB=20 ;; esac
case "$MIN_AGE_HOURS" in ''|*[!0-9]*) MIN_AGE_HOURS=24 ;; esac

log() { echo "[$(date '+%F %T')] tmp-gc: $*"; }

# --- In-Use-Snapshot ----------------------------------------------------------
# EINMALIG alle cwd-/exe-/fd-Ziele und Kommandozeilen in eine Datei
# sammeln; in_use() ist dann ein grep darauf. (Die naive Variante —
# /proc pro Kandidat komplett scannen — dauert bei zehntausenden
# Scratch-Einträgen Stunden; live so erlebt 2026-12-26.) Substring-
# statt exakt-Vergleich ist die sichere Seite: eher zu viel behalten.
SNAPFILE="$(mktemp)"
trap 'rm -f "$SNAPFILE"' 0

build_inuse_snapshot() {
  p=""; f=""; t=""
  : > "$SNAPFILE"
  for p in /proc/[0-9]*; do
    [ -r "$p/cmdline" ] || continue
    tr '\0' ' ' < "$p/cmdline" 2>/dev/null >> "$SNAPFILE"
    printf '\n' >> "$SNAPFILE"
    for f in "$p/cwd" "$p/exe" "$p"/fd/*; do
      [ -e "$f" ] || continue
      t="$(readlink "$f" 2>/dev/null || true)"
      [ -n "$t" ] && printf '%s\n' "$t" >> "$SNAPFILE"
    done
  done
}

in_use() {
  grep -qF -- "$1" "$SNAPFILE" 2>/dev/null
}

remove_entry() {
  entry_path="$1"
  if in_use "$entry_path"; then
    log "behalte (in Benutzung): $entry_path"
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

build_inuse_snapshot
log "Start: retention=${RETENTION_DAYS}d max=${MAX_GB}G min_age=${MIN_AGE_HOURS}h scratch=$SCRATCH_DIR dry_run=$DRY_RUN"
[ -d "$SCRATCH_DIR" ] && log "  vorher: $(du -sh -- "$SCRATCH_DIR" 2>/dev/null | cut -f1) in $SCRATCH_DIR"

# --- Phase 1: Alter ---------------------------------------------------------
# Top-Level-Eintraege in /tmp und im Scratch-Verzeichnis, die seit
# RETENTION_DAYS nicht mehr angefasst wurden.
for root in "$TMP_DIR" "$SCRATCH_DIR"; do
  [ -d "$root" ] || continue
  list_file="$(mktemp)"
  find "$root" -mindepth 1 -maxdepth 1 -mtime "+$RETENTION_DAYS" > "$list_file" 2>/dev/null
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    # Das Scratch-Verzeichnis selbst ist nie Ziel (nur seine Inhalte).
    [ "$entry" = "$SCRATCH_DIR" ] && continue
    remove_entry "$entry"
  done < "$list_file"
  rm -f "$list_file"
done

# --- Phase 2: Groesse -------------------------------------------------------
# Nur das Scratch-Verzeichnis hat eine harte Obergrenze. Aelteste
# zuerst, nie juenger als MIN_AGE_HOURS, nie in Benutzung befindliche.
if [ -d "$SCRATCH_DIR" ]; then
  max_kb=$((MAX_GB * 1024 * 1024))
  cur_kb="$(dir_kb "$SCRATCH_DIR")"; cur_kb="${cur_kb:-0}"
  if [ "$cur_kb" -gt "$max_kb" ]; then
    log "  Groessen-Notbremse: $SCRATCH_DIR ist $(du -sh -- "$SCRATCH_DIR" 2>/dev/null | cut -f1), erlaubt ~${MAX_GB}G"
    cutoff_s=$(( $(date +%s) - MIN_AGE_HOURS * 3600 ))
    order_file="$(mktemp)"
    for entry in "$SCRATCH_DIR"/* "$SCRATCH_DIR"/.[!.]*; do
      [ -e "$entry" ] || [ -L "$entry" ] || continue
      mtime="$(stat -c %Y -- "$entry" 2>/dev/null || date -r "$entry" +%s 2>/dev/null || echo 0)"
      printf '%s %s\n' "$mtime" "$entry" >> "$order_file"
    done
    sorted_file="$(mktemp)"
    sort -n "$order_file" 2>/dev/null | cut -d' ' -f2- > "$sorted_file"
    rm -f "$order_file"
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      [ "$cur_kb" -le "$max_kb" ] && break
      mtime="$(stat -c %Y -- "$entry" 2>/dev/null || date -r "$entry" +%s 2>/dev/null || echo 0)"
      [ "$mtime" -gt "$cutoff_s" ] && continue
      kb="$(dir_kb "$entry")"; kb="${kb:-0}"
      remove_entry "$entry"
      if [ "$DRY_RUN" -eq 0 ]; then cur_kb=$((cur_kb - kb)); fi
    done < "$sorted_file"
    rm -f "$sorted_file"
  fi
fi

[ -d "$SCRATCH_DIR" ] && log "Ende: $(du -sh -- "$SCRATCH_DIR" 2>/dev/null | cut -f1) in $SCRATCH_DIR"
log "fertig."

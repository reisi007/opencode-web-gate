#!/bin/sh
# Offline regression tests for remote/tmp-gc.sh — the three-stage,
# fail-closed scratch GC. Runs only in mktemp dirs with fake /proc,
# real local git worktrees and (optionally) a fake opencode session
# DB. No container, no host, no network.
#
# Context: 2026-12-28, TMP_GC_MIN_AGE_HOURS=0 deleted 21 registered
# git worktrees / 11 sessions from /tmp/opencode (~126 GiB). These
# tests pin: worktrees/sessions are never rm -rf'd, stage B only
# prunes regenerable temp dirs, stage C only removes provably stale
# (>=14d), clean, unlocked, session-free worktrees — and only when
# explicitly allowed.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/tmp-gc.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tmp-gc-test.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT INT TERM

die() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok: %s\n' "$*"; }

command -v git >/dev/null 2>&1 || die "git required for fixtures"
HAVE_SQLITE3=0
command -v sqlite3 >/dev/null 2>&1 && HAVE_SQLITE3=1

make_fake_proc() {
  # $1 = dir; one dummy process so the snapshot is non-empty.
  mkdir -p "$1/4242/fd"
  printf 'dummy-init\0' > "$1/4242/cmdline"
  ln -s / "$1/4242/cwd" 2>/dev/null || true
}

# Old mtime (2020-01-01) portable across GNU/BSD touch.
old_touch() { touch -t 202001010000 "$1" 2>/dev/null || touch -d '2020-01-01' "$1"; }

setup_case() {
  # Fresh per-case dirs; exported for run_gc.
  CASE="$WORK/$1"
  mkdir -p "$CASE/scratch" "$CASE/emptytmp" "$CASE/projects" "$CASE/proc"
  make_fake_proc "$CASE/proc"
  export CASE
}

make_repo() {
  # $1 = case dir; creates $CASE/projects/repo with one old commit.
  repo="$1/projects/repo"
  mkdir -p "$repo"
  (
    cd "$repo" || exit 1
    git init -q
    printf 'hello\n' > tracked.txt
    git add tracked.txt
    GIT_AUTHOR_DATE='2020-01-01T00:00:00' GIT_COMMITTER_DATE='2020-01-01T00:00:00' \
      git -c user.email=t@t -c user.name=t commit -q -m init
  ) || die "repo fixture failed"
}

run_gc() {
  # Extra env via environment; scratch/tmp/proc/projects pinned here.
  TMP_GC_DIR="$CASE/emptytmp" \
  TMP_GC_SCRATCH_DIR="$CASE/scratch" \
  TMP_GC_PROJECTS_DIR="$CASE/projects" \
  TMP_GC_PROC_ROOT="${GC_PROC_ROOT:-$CASE/proc}" \
  TMP_GC_LOCK_FILE="${GC_LOCK_FILE:-$CASE/.lock}" \
  TMP_GC_SESSION_DB="${GC_SESSION_DB:-$CASE/no-such.db}" \
  TMP_GC_MAX_GB="${GC_MAX_GB:-0}" \
  TMP_GC_MIN_AGE_HOURS="${GC_MIN_AGE:-0}" \
  TMP_GC_ALLOW_STALE_WORKTREE_REMOVE="${GC_ALLOW_STALE:-0}" \
  TMP_GC_NO_LOCK="${GC_NO_LOCK:-0}" \
  TMP_GC_STALE_DAYS="${GC_STALE_DAYS:-14}" \
  sh "$SCRIPT" ${GC_DRY:-} > "$CASE/out.log" 2>&1
  GC_EXIT=$?
}

reset_gc_env() {
  GC_PROC_ROOT=""; GC_SESSION_DB=""; GC_MAX_GB=0; GC_MIN_AGE=0
  GC_ALLOW_STALE=0; GC_STALE_DAYS=14; GC_DRY=""; GC_NO_LOCK=0; GC_LOCK_FILE=""
}

# --- 1. Active dirty worktree survives even MAX=0/MIN_AGE=0 (old emergency) --
setup_case c1; make_repo "$CASE"; reset_gc_env
git -C "$CASE/projects/repo" worktree add -q "$CASE/scratch/wt-active" -b b-active \
  || die "worktree fixture failed"
printf 'change\n' >> "$CASE/scratch/wt-active/tracked.txt"
printf 'untracked\n' > "$CASE/scratch/wt-active/newfile.txt"
old_touch "$CASE/scratch/wt-active"
run_gc
[ -f "$CASE/scratch/wt-active/tracked.txt" ] || die "1: active worktree was deleted"
grep -q 'geschuetzt' "$CASE/out.log" || die "1: skip not logged"
pass "1 active/dirty worktree protected (MAX=0, MIN_AGE=0)"

# --- 2. Clean old worktree survives when stage C is not allowed -------------
setup_case c2; make_repo "$CASE"; reset_gc_env
git -C "$CASE/projects/repo" worktree add -q "$CASE/scratch/wt-clean" -b b-clean \
  || die "worktree fixture failed"
old_touch "$CASE/scratch/wt-clean"
run_gc
[ -d "$CASE/scratch/wt-clean" ] || die "2: clean worktree deleted without ALLOW"
pass "2 clean worktree kept while stage C gated off"

# --- 3. Stage B: temps inside dirty worktree pruned, worktree kept ----------
setup_case c3; make_repo "$CASE"; reset_gc_env
git -C "$CASE/projects/repo" worktree add -q "$CASE/scratch/wt-dirty" -b b-dirty \
  || die "worktree fixture failed"
mkdir -p "$CASE/scratch/wt-dirty/node_modules/pkg" "$CASE/scratch/wt-dirty/target/debug" \
  "$CASE/scratch/wt-dirty/src/target" "$CASE/scratch/wt-dirty/.cache"
printf '/node_modules/\n/target/\n' > "$CASE/scratch/wt-dirty/.gitignore"
printf 'original\n' > "$CASE/scratch/wt-dirty/src/target/source.txt"
git -C "$CASE/scratch/wt-dirty" add .gitignore src/target/source.txt
git -C "$CASE/scratch/wt-dirty" -c user.email=t@t -c user.name=t commit -qm fixture
printf 'uncommitted\n' >> "$CASE/scratch/wt-dirty/src/target/source.txt"
printf 'untracked user data\n' > "$CASE/scratch/wt-dirty/.cache/note.txt"
old_touch "$CASE/scratch/wt-dirty/src/target"
old_touch "$CASE/scratch/wt-dirty/.cache"
printf 'x\n' > "$CASE/scratch/wt-dirty/node_modules/pkg/i.js"
printf 'dirty\n' >> "$CASE/scratch/wt-dirty/tracked.txt"
old_touch "$CASE/scratch/wt-dirty"
GC_ALLOW_STALE=1
run_gc
[ -d "$CASE/scratch/wt-dirty" ] || die "3: dirty worktree removed by stage C"
[ -f "$CASE/scratch/wt-dirty/tracked.txt" ] || die "3: tracked file lost"
[ ! -e "$CASE/scratch/wt-dirty/node_modules" ] || die "3: node_modules not pruned in stage B"
[ ! -e "$CASE/scratch/wt-dirty/target" ] || die "3: target not pruned in stage B"
grep -q 'dirty' "$CASE/scratch/wt-dirty/tracked.txt" || die "3: uncommitted change lost"
grep -q 'uncommitted' "$CASE/scratch/wt-dirty/src/target/source.txt" || die "3: tracked target source lost"
[ -f "$CASE/scratch/wt-dirty/.cache/note.txt" ] || die "3: nonignored untracked cache data lost"
pass "3 stage B prunes temps, dirty worktree itself kept"

# --- 4. Stage C: stale, clean, unlocked worktree removed via git ------------
setup_case c4; make_repo "$CASE"; reset_gc_env
git -C "$CASE/projects/repo" worktree add -q "$CASE/scratch/wt-stale" -b b-stale \
  || die "worktree fixture failed"
old_touch "$CASE/scratch/wt-stale"
GC_ALLOW_STALE=1
run_gc
[ ! -e "$CASE/scratch/wt-stale" ] || die "4: stale clean worktree not removed in stage C"
git -C "$CASE/projects/repo" worktree list --porcelain | grep -q 'wt-stale' \
  && die "4: worktree still registered after removal"
pass "4 stage C removes stale clean worktree (git worktree remove)"

# --- 5. Locked stale clean worktree survives stage C -------------------------
setup_case c5; make_repo "$CASE"; reset_gc_env
git -C "$CASE/projects/repo" worktree add -q "$CASE/scratch/wt-locked" -b b-locked \
  || die "worktree fixture failed"
mkdir -p "$CASE/scratch/wt-locked/node_modules/pkg"
printf 'x\n' > "$CASE/scratch/wt-locked/node_modules/pkg/i.js"
git -C "$CASE/projects/repo" worktree lock "$CASE/scratch/wt-locked" \
  || die "5: lock fixture failed"
old_touch "$CASE/scratch/wt-locked"
GC_ALLOW_STALE=1
run_gc
[ -d "$CASE/scratch/wt-locked" ] || die "5: locked worktree removed"
[ -e "$CASE/scratch/wt-locked/node_modules" ] \
  || die "5: stage B pruned temps inside LOCKED worktree (lock guard must fire)"
grep -q 'gelockt' "$CASE/out.log" || die "5: lock skip not logged (is_locked must match)"
pass "5 locked worktree protected in stages B and C"

# --- 6. Plain scratch: old deleted, fresh kept by MIN_AGE=24 -----------------
setup_case c6; reset_gc_env
mkdir -p "$CASE/scratch/plain-old" "$CASE/scratch/plain-fresh"
printf 'x\n' > "$CASE/scratch/plain-old/f"
printf 'x\n' > "$CASE/scratch/plain-fresh/f"
old_touch "$CASE/scratch/plain-old"
GC_MIN_AGE=24
run_gc
[ ! -e "$CASE/scratch/plain-old" ] || die "6: old plain scratch not deleted"
[ -e "$CASE/scratch/plain-fresh" ] || die "6: fresh plain scratch deleted despite MIN_AGE=24"
pass "6 plain scratch: old deleted, fresh kept (MIN_AGE)"

# --- 7. Symlinks: target and broken link never harmed ------------------------
setup_case c7; reset_gc_env
mkdir -p "$CASE/outside-real" "$CASE/scratch"
printf 'sentinel\n' > "$CASE/outside-real/keep.txt"
ln -s "$CASE/outside-real" "$CASE/scratch/link-dir"
ln -s "$CASE/missing-target" "$CASE/scratch/link-broken"
old_touch "$CASE/outside-real"
run_gc
[ -f "$CASE/outside-real/keep.txt" ] || die "7: symlink target harmed"
[ -L "$CASE/scratch/link-dir" ] || die "7: symlink entry deleted"
[ -L "$CASE/scratch/link-broken" ] || die "7: broken symlink deleted"
pass "7 symlinks (dir + broken) untouched"

# --- 8. Empty /proc: fail-closed, nothing deleted ----------------------------
setup_case c8; reset_gc_env
mkdir -p "$CASE/scratch/plain-old" "$CASE/emptyproc"
printf 'x\n' > "$CASE/scratch/plain-old/f"
old_touch "$CASE/scratch/plain-old"
GC_PROC_ROOT="$CASE/emptyproc"
run_gc
[ "$GC_EXIT" -ne 0 ] || die "8: empty /proc must exit non-zero"
[ -e "$CASE/scratch/plain-old" ] || die "8: entry deleted despite empty /proc"
grep -q 'fail-closed' "$CASE/out.log" || die "8: fail-closed not logged"
pass "8 empty /proc aborts fail-closed"

# --- 9. Session DB: open session protects plain dir; archived frees it -------
if [ "$HAVE_SQLITE3" -eq 1 ]; then
  setup_case c9; reset_gc_env
  mkdir -p "$CASE/scratch/session-dir"
  printf 'work\n' > "$CASE/scratch/session-dir/f.txt"
  old_touch "$CASE/scratch/session-dir"
  GC_SESSION_DB="$CASE/opencode.db"
  sqlite3 "$GC_SESSION_DB" \
    "CREATE TABLE session_v2(directory TEXT, time_archived INTEGER, time_updated INTEGER);
     INSERT INTO session_v2 VALUES('$CASE/scratch/session-dir', NULL, 0);" \
    || die "9: db fixture failed"
  run_gc
  [ -e "$CASE/scratch/session-dir" ] || die "9: open-session dir deleted"
  sqlite3 "$GC_SESSION_DB" \
    "UPDATE session_v2 SET time_archived=1 WHERE directory='$CASE/scratch/session-dir';"
  run_gc
  [ ! -e "$CASE/scratch/session-dir" ] || die "9: archived-session dir not deleted"
  pass "9 session DB guard (open protects, archived frees)"
else
  printf 'skip: 9 (no sqlite3)\n'
fi

# --- 10. Dry-run deletes nothing ---------------------------------------------
setup_case c10; reset_gc_env
mkdir -p "$CASE/scratch/plain-old"
printf 'x\n' > "$CASE/scratch/plain-old/f"
old_touch "$CASE/scratch/plain-old"
GC_DRY="--dry-run"
run_gc
[ -e "$CASE/scratch/plain-old" ] || die "10: dry-run deleted an entry"
grep -q 'DRY-RUN' "$CASE/out.log" || die "10: dry-run not logged"
pass "10 --dry-run deletes nothing"

# --- 11. Running process (fake /proc cwd) protects its entry ------------------
setup_case c11; reset_gc_env
mkdir -p "$CASE/scratch/busy" "$CASE/proc/7777/fd"
printf 'x\n' > "$CASE/scratch/busy/f"
old_touch "$CASE/scratch/busy"
printf 'worker %s/busy\0' "$CASE/scratch" > "$CASE/proc/7777/cmdline"
ln -s "$CASE/scratch/busy" "$CASE/proc/7777/cwd"
run_gc
[ -e "$CASE/scratch/busy" ] || die "11: in-use entry deleted"
pass "11 in-use (proc cwd) entry protected"

# --- 12. Ignored unsecured data blocks stage C (Review F1) --------------------
setup_case c12; make_repo "$CASE"; reset_gc_env
(
  cd "$CASE/projects/repo" || exit 1
  printf '*.db\n.env\n' > .gitignore
  git add .gitignore
  GIT_AUTHOR_DATE='2020-01-01T00:00:00' GIT_COMMITTER_DATE='2020-01-01T00:00:00' \
    git -c user.email=t@t -c user.name=t commit -q -m ignore
) || die "12: gitignore fixture failed"
git -C "$CASE/projects/repo" worktree add -q "$CASE/scratch/wt-ignored" -b b-ignored \
  || die "worktree fixture failed"
printf 'secret\n' > "$CASE/scratch/wt-ignored/user.db"
printf 'TOKEN=x\n' > "$CASE/scratch/wt-ignored/.env"
old_touch "$CASE/scratch/wt-ignored"
GC_ALLOW_STALE=1
run_gc
[ -d "$CASE/scratch/wt-ignored" ] || die "12: worktree with ignored data removed in stage C"
[ -f "$CASE/scratch/wt-ignored/user.db" ] || die "12: ignored user.db lost"
[ -f "$CASE/scratch/wt-ignored/.env" ] || die "12: ignored .env lost"
grep -q 'ignorierte' "$CASE/out.log" || die "12: ignored-data refusal not logged"
pass "12 ignored unsecured data blocks stage C"

# --- 13. Corrupt session DB: fail-closed (Review F6) ---------------------------
setup_case c13; reset_gc_env
mkdir -p "$CASE/scratch/plain-old"
printf 'x\n' > "$CASE/scratch/plain-old/f"
old_touch "$CASE/scratch/plain-old"
printf 'this is not a sqlite database' > "$CASE/corrupt.db"
GC_SESSION_DB="$CASE/corrupt.db"
run_gc
[ -e "$CASE/scratch/plain-old" ] || die "13: entry deleted despite unqueryable session DB"
grep -q 'Session-DB nicht pruefbar' "$CASE/out.log" \
  || die "13: fail-closed session guard not logged"
pass "13 corrupt session DB fails closed"

# --- 14. Held flock: second run skips (Review F5) ------------------------------
if command -v flock >/dev/null 2>&1; then
  setup_case c14; reset_gc_env
  mkdir -p "$CASE/scratch/plain-old"
  printf 'x\n' > "$CASE/scratch/plain-old/f"
  old_touch "$CASE/scratch/plain-old"
  ( flock -x 9; sleep 5 ) 9>"$CASE/.lock" &
  holder=$!
  sleep 1
  run_gc
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
  [ "$GC_EXIT" -eq 0 ] || die "14: lock-held run must exit 0 (skipped)"
  [ -e "$CASE/scratch/plain-old" ] || die "14: entry deleted while lock held"
  grep -q 'haelt die Sperre' "$CASE/out.log" || die "14: lock skip not logged"
  pass "14 held flock makes run skip"
else
  printf 'skip: 14 (no flock binary)\n'
fi

# --- 15. Missing flock: loud warning, run proceeds (Review F5) ----------------
setup_case c15; reset_gc_env
mkdir -p "$CASE/scratch/plain-old"
printf 'x\n' > "$CASE/scratch/plain-old/f"
old_touch "$CASE/scratch/plain-old"
GC_NO_LOCK=1
run_gc
grep -q 'WARNUNG: kein flock' "$CASE/out.log" || die "15: missing-flock warning not logged"
[ ! -e "$CASE/scratch/plain-old" ] || die "15: plain scratch not deleted in no-lock run"
pass "15 missing flock warns loudly"

# --- 16. Unopenable lock file (cross-user, live 2026-12-29): fallback ---------
if command -v flock >/dev/null 2>&1; then
setup_case c16; reset_gc_env
rm -f "/tmp/.tmp-gc.$(id -u).lock" 2>/dev/null
mkdir -p "$CASE/scratch/plain-old" "$CASE/.lock"
printf 'x\n' > "$CASE/scratch/plain-old/f"
old_touch "$CASE/scratch/plain-old"
GC_LOCK_FILE="$CASE/.lock"
run_gc
[ ! -e "$CASE/scratch/plain-old" ] || die "16: fallback lock run did not delete plain scratch"
grep -q 'Fallback auf' "$CASE/out.log" || die "16: lock fallback not logged"
rm -f "/tmp/.tmp-gc.$(id -u).lock" 2>/dev/null
pass "16 unopenable lock falls back to per-user lock"
else
  printf 'skip: 16 (no flock binary)\n'
fi

printf 'tmp-gc offline tests: PASS\n'

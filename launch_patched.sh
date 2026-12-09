#!/bin/bash
# Launch Roblox with the AppleParavirtGPUMetalIOGPUFamily endCurrentChunk swizzle.
# The former instruction patch is diagnostic only; see ROBLOX_PATCH.md, section 4.
# In-memory, per-process. Re-run after every Roblox restart.

set -euo pipefail

BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
APP="$BASE/Roblox.app/Contents/MacOS/RobloxPlayer"
DYLIB="$BASE/libparavirtfix.dylib"
LOG="$BASE/launcher.log"
INJECT_LOG="$BASE/inject.log"
WAIT_SECONDS="${ROBLOX_PATCH_WAIT_SECONDS:-300}"
POOL_BYTES="${ROBLOX_PATCH_POOL_BYTES:-1048576}"
SESSION="$$.$RANDOM.$RANDOM"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOG"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || fail "This launcher requires macOS."
[ -x "$APP" ] || fail "RobloxPlayer executable not found: $APP"
[ -f "$DYLIB" ] || fail "Build libparavirtfix.dylib first: $DYLIB"
case "$POOL_BYTES" in
  131072|1048576) ;;
  *) fail "ROBLOX_PATCH_POOL_BYTES must be 131072 (baseline) or 1048576." ;;
esac
case "$WAIT_SECONDS" in
  ''|*[!0-9]*) fail "ROBLOX_PATCH_WAIT_SECONDS must be an integer from 1 to 300." ;;
esac
[ "${#WAIT_SECONDS}" -le 3 ] && [ "$WAIT_SECONDS" -ge 1 ] && [ "$WAIT_SECONDS" -le 300 ] \
  || fail "ROBLOX_PATCH_WAIT_SECONDS must be an integer from 1 to 300."
touch "$INJECT_LOG"
log "launching $APP"
DYLD_INSERT_LIBRARIES="$DYLIB${DYLD_INSERT_LIBRARIES:+:$DYLD_INSERT_LIBRARIES}" \
  ROBLOX_PATCH_LOG="$INJECT_LOG" ROBLOX_PATCH_SESSION="$SESSION" ROBLOX_PATCH_POOL_BYTES="$POOL_BYTES" \
  "$APP" "$@" >> "$LOG" 2>&1 &
PID=$!
log "RobloxPlayer pid=$PID session=$SESSION"
PARENT_EXITED=0

# The Metal driver only loads when a render view exists: open the Roblox window.
for ((elapsed = 0; elapsed <= 10#$WAIT_SECONDS; elapsed++)); do
  # An update can replace the first process. Accept only this launch's live client.
  candidate=$(awk -v session="session=$SESSION" \
    '$2 == "swizzled" && $3 == "endCurrentChunk" && $4 == session {sub(/^pid=/, "", $1); pid = $1} END {print pid}' "$INJECT_LOG")
  case "$candidate" in
    ''|*[!0-9]*) ;;
    *)
      if kill -0 "$candidate" 2>/dev/null && \
         [ "$(ps -p "$candidate" -o comm= 2>/dev/null)" = "$APP" ] && \
         grep -Fq "pid=$candidate command_pool bytes=$POOL_BYTES original=131072 session=$SESSION initialized=1" "$INJECT_LOG"; then
        log "swizzle confirmed for pid=$candidate session=$SESSION"
        printf 'Swizzle installed for RobloxPlayer pid=%s, command pool=%s bytes. Log: %s\n' "$candidate" "$POOL_BYTES" "$INJECT_LOG"
        exit 0
      fi
      ;;
  esac
  if [ "$PARENT_EXITED" -eq 0 ] && ! kill -0 "$PID" 2>/dev/null; then
    status=0
    wait "$PID" || status=$?
    [ "$status" -eq 0 ] || fail "RobloxPlayer exited before swizzle confirmation (status $status). See $LOG"
    PARENT_EXITED=1
    log "first process exited with status 0; waiting for updater/relaunched client session=$SESSION"
  fi
  if ((elapsed < 10#$WAIT_SECONDS)); then sleep 1; fi
done
log "swizzle not confirmed for pid=$PID session=$SESSION"
fail "Swizzle not confirmed within ${WAIT_SECONDS}s. Open the Roblox window and inspect $INJECT_LOG. Any remaining client or updater was left running."

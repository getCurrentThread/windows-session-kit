#!/bin/bash
# Relaunches Claude Code after a restart and resumes the saved session.
#
# Opened once at login by a LaunchAgent, not from the plugin folder but from a frozen copy,
# <kit state>/runtime/resume.command, made by reboot-commit.sh: the plugin may be updated or
# moved before the next login, the copy cannot be. For that reason this file is
# SELF-CONTAINED and loads nothing from lib/.
#
# Reads state.json, opens a window for each other saved session, changes to the saved folder
# and runs `claude --resume <id> -- "<prompt>"` in this window, or a fresh `claude -- "<prompt>"`
# when no session id was recorded. It never re-decides which session to resume: that was
# settled, and shown to the user, before the restart.
#
# -DryRun logs what would run without launching anything; the LaunchAgent and the state stay.

set -uo pipefail
user_path=$PATH
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH

dry_run=
[ "${1:-}" != -DryRun ] || dry_run=1
here=$(cd "$(dirname "$0")" && pwd)
if [ -n "${CLAUDE_SESSION_KIT_HOME:-}" ]; then kit_root=$CLAUDE_SESSION_KIT_HOME
elif [ "$(basename "$here")" = runtime ]; then kit_root=$(dirname "$here")
else kit_root=$HOME/.claude/claude-session-kit; fi
state_file=$kit_root/state.json

# First of all: from here on the next login opens nothing.
[ -n "$dry_run" ] || rm -f "$HOME/Library/LaunchAgents/claude-session-kit.resume.plist"

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" | tee -a "$kit_root/kit.log"; }
# Keeps the window readable after a failure; skipped when nobody can press Enter.
wait_before_close() { [ -n "$dry_run" ] || [ ! -t 0 ] || read -r -p 'Press Enter to close'; }
stop() { log "$1"; wait_before_close; exit "$2"; }

log "resume-after-reboot started${dry_run:+ (dry run)}"
command -v jq >/dev/null || stop 'ERROR: jq was not found. macOS 15 and later include it.' 1
[ -f "$state_file" ] || stop "No state file at $state_file: nothing to resume." 1
state=$(jq -ce objects "$state_file" 2>/dev/null) || stop "ERROR: $state_file is not readable. Not launching." 1
field() { jq -r ".$1 // \"\"" <<<"$state"; }
workdir=$(field workdir) session=$(field session_id) prompt=$(field prompt) config_dir=$(field config_dir)
[ -z "$config_dir" ] || export CLAUDE_CONFIG_DIR=$config_dir

# The session is resumed in the folder RECORDED for it or not at all. An external disk can
# lag behind the login, so wait a little before giving up.
for ((i = 0; i < 10; i++)); do
    [ ! -d "$workdir" ] || break
    [ -z "$dry_run" ] || break
    sleep 3
done
if ! cd -- "$workdir" 2>/dev/null || [ -z "$workdir" ]; then
    log "ERROR: saved folder '$workdir' not found. Not launching; the state file is kept."
    stop "When the folder is back, open this file again: $here/$(basename "$0")  (reboot-cancel.sh discards the pending resume instead)." 1
fi

# An explicit override wins, then PATH, then the usual places (as claude_binary in lib/).
claude=
for file in "${CLAUDE_CODE_BIN:-}" "$(type -P claude)" "$HOME/.local/bin/claude" /opt/homebrew/bin/claude /usr/local/bin/claude "$HOME/.claude/local/claude" "$HOME/.bun/bin/claude"; do
    if [[ $file == /* && -x $file ]]; then claude=$file; break; fi
done
[ -n "$claude" ] || stop 'ERROR: claude was not found (PATH and known install locations).' 1

is_uuid() { [[ $1 =~ ^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$ ]]; }
# A rerun by hand must not open a session a second time. The CLI keeps
# <config>/sessions/<pid>.json for each live one (the same rule as running_sessions in lib/).
is_running() {
    local file pid started now
    for file in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/sessions/*.json; do
        pid=$(jq -r --arg id "$1" 'select(.sessionId == $id) | .pid // empty' "$file" 2>/dev/null)
        [ -n "$pid" ] || continue
        now=$(LC_ALL=C TZ=UTC ps -o lstart= -p "$pid" | xargs)
        started=$(jq -r '.procStart // ""' "$file" | xargs)
        [ -z "$now" ] || { [ -n "$started" ] && [ "$started" != "$now" ]; } || return 0
    done
    return 1
}

open_others() {
    local id dir file count=0 waited=0
    while IFS=$'\t' read -r id dir; do
        if ! is_uuid "$id" || [ "$id" = "$session" ] || [[ $dir != /* ]] || [ $count -ge 8 ]; then
            log 'Skipping invalid other session target.'
            continue
        fi
        count=$((count + 1))
        # one wait for all of them: the primary, which carries the hand-off, opens after this
        while [ ! -d "$dir" ] && [ -z "$dry_run" ] && [ $waited -lt 30 ]; do sleep 3; waited=$((waited + 3)); done
        if [ ! -d "$dir" ]; then log "Skipping session $id: saved folder '$dir' not found."; continue; fi
        if is_running "$id"; then log "Skipping session $id: already open in another terminal."; continue; fi
        log "Other session $id: new window in $dir (no prompt)."
        [ -z "$dry_run" ] || continue
        file=$here/launch-$id.command
        # shellcheck disable=SC2016
        {
            printf '#!/bin/bash\nrm -f -- "$0"\n'
            [ -z "${CLAUDE_CONFIG_DIR:-}" ] || printf 'export CLAUDE_CONFIG_DIR=%s\n' "$(jq -rn --arg v "$CLAUDE_CONFIG_DIR" '$v | @sh')"
            jq -rn --arg dir "$dir" --arg claude "$claude" --arg id "$id" '"cd -- \($dir | @sh) || exit\nexec \([$claude, "--resume", $id] | @sh)"'
        } >"$file"
        chmod 700 "$file"
        "${CLAUDE_SESSION_KIT_OPEN_BIN:-/usr/bin/open}" -g "$file" || log "Could not reopen other session $id."
    done < <(jq -r '.others[]? | [.session_id, .workdir] | @tsv' <<<"$state")
}

args=(-- "$prompt")
description='(no resumable session was identified: starting a fresh one)'
if is_uuid "$session"; then args=(--resume "$session" "${args[@]}") description=$session; fi
# The prompt is never logged, only its length.
log "folder  : $workdir"
log "session : $description"
log "claude  : $claude"
log "prompt  : ${#prompt} chars"

# Only a rerun by hand can find it open: right after a restart nothing is.
already_open=
if is_uuid "$session" && is_running "$session"; then
    already_open=1
    log "Session $session is already open in another terminal; it is not opened a second time."
fi

if [ -n "$dry_run" ]; then
    open_others
    log 'Dry run: not launching. State file left in place.'
    exit 0
fi

# Archive the state FIRST, so that a relaunch that crashes can never loop.
mv -f "$state_file" "$kit_root/state.last.json"
open_others
if [ -n "$already_open" ]; then wait_before_close; exit 0; fi
PATH=$user_path "$claude" "${args[@]}"
log "claude exited with code $?"
wait_before_close

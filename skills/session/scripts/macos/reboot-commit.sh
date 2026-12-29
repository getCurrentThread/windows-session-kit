#!/bin/bash
# Step 2 of 2: registers the resume and RESTARTS THE MAC, from a plan made by reboot-plan.sh.
#
#   reboot-commit.sh -Token <token> [-Simulate]
#
# THIS IS THE ONLY SCRIPT IN THE KIT THAT CAN RESTART THE MAC. Run it only after the user has
# said, in their own words and in the turn just before, to restart. Do not add it to a
# permission allowlist.
#
# It decides nothing: it replays the plan that was shown, only when -Token matches and the plan
# is under ten minutes old. It loads none of lib/ on purpose, so a fault in the shared code
# cannot change what gets registered. Nothing that will be executed is taken from plan.json: the
# script it freezes is the one next to this file, and its place and the LaunchAgent are fixed.
#
# In order: freeze a copy of the resume script, write state.json, write the LaunchAgent that
# opens it at the next login, check that macOS lets this app restart the Mac, and schedule the
# restart 30 seconds ahead. When macOS refuses, the resume stays registered.
# -Simulate does everything except the LaunchAgent and the restart. Used by the tests.
# Prints one JSON object.
# code: REBOOT_SCHEDULED | RESUME_REGISTERED | SIMULATED | NO_PLAN | TOKEN_MISMATCH |
#       PLAN_EXPIRED | PLAN_INVALID | SHUTDOWN_FAILED

set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH

here=$(cd "$(dirname "$0")" && pwd)
kit_root=${CLAUDE_SESSION_KIT_HOME:-$HOME/.claude/claude-session-kit}
plan_file=$kit_root/plan.json
state_file=$kit_root/state.json
runtime_script=$kit_root/runtime/resume.command
restart_file=$kit_root/restart-pending
label=claude-session-kit.resume
agent=$HOME/Library/LaunchAgents/$label.plist

printed=
trap '[ -n "$printed" ] || { printf "%s\n" "{\"ok\":false,\"code\":\"INTERNAL_ERROR\",\"message\":\"The script stopped before it had a result. Its error output says why.\"}"; exit 2; }' EXIT
finish() {
    printed=1
    printf '%s\n' "$1"
    case $1 in '{"ok":true'*) exit 0 ;; *) exit 1 ;; esac
}
refuse() { finish "$(jq -cn --arg c "$1" --arg m "$2" '{ok: false, code: $c, message: $m}')"; }
invalid() { refuse PLAN_INVALID "$1 Nothing was registered. Run reboot-plan.sh again."; }
log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >>"$kit_root/kit.log"; }

token='' simulate=
while [ $# -gt 0 ]; do
    case $1 in
    -Token) token=${2:-}; shift ;;
    -Token:*) token=${1#*:} ;;
    -Simulate) simulate=1 ;;
    *) refuse INTERNAL_ERROR 'Usage: reboot-commit.sh -Token <token> [-Simulate]' ;;
    esac
    shift || break
done

[ -f "$plan_file" ] || refuse NO_PLAN 'There is no plan. Run reboot-plan.sh first.'
plan=$(jq -ce objects "$plan_file" 2>/dev/null) || invalid 'The plan is not a JSON object.'
if [ -z "$token" ] || [ "$(jq -r '.token | strings' <<<"$plan")" != "$token" ]; then
    refuse TOKEN_MISMATCH 'The token does not match the current plan. Nothing was registered.'
fi
# a time in the future never expires, so it is refused too
if [ "$(jq -r '(now - (.created_at | fromdateiso8601)) | . <= 600 and . >= -60' <<<"$plan" 2>/dev/null)" != true ]; then
    rm -f "$plan_file"
    refuse PLAN_EXPIRED 'The plan is more than ten minutes old (or not dated now). Run reboot-plan.sh again.'
fi

# Refuse a malformed plan before freezing, writing state or registering anything.
why=$(jq -r '
    def uuid: type == "string" and test("\\A[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}\\z");
    def folder: type == "string" and test("\\A/(?!/)[^\\n]*\\z");
    if .workdir | folder | not then "The plan names no working directory."
    elif .prompt | (type == "string" and . != "") | not then "The plan has no prompt."
    elif .session_id | (. == "" or uuid) | not then "The session id in the plan is not a session id."
    elif .others | (type == "array" and length <= 8) | not then "The other sessions must be an array of at most eight targets."
    elif .others | all(.[]; type == "object" and (.session_id | uuid) and (.workdir | folder)) | not then "An other session has an invalid id or folder."
    elif [.session_id, .others[].session_id | ascii_downcase] | length != (unique | length) then "The other sessions contain a duplicate or the primary session."
    else "" end' <<<"$plan" 2>/dev/null) || why='The plan is malformed.'
[ -z "$why" ] || invalid "$why"
while IFS= read -r dir; do
    [ -d "$dir" ] || invalid 'A folder named by the plan does not exist.'
done < <(jq -r '.workdir, .others[].workdir' <<<"$plan")
[ -f "$here/resume-after-reboot.sh" ] || invalid 'resume-after-reboot.sh is missing next to reboot-commit.sh.'
[ "$(jq -r .runtime_script <<<"$plan")" = "$runtime_script" ] || invalid 'The plan does not point at the frozen resume script in the state folder.'
[ "$(jq -r .runonce <<<"$plan")" = "/usr/bin/open $runtime_script" ] || invalid 'The command in the plan is not the one this kit registers.'

# 1. frozen copy of the resume script; 2. its state (the prompt lives here, never in a log)
(
    umask 077
    mkdir -p "$kit_root/runtime" && cp -f "$here/resume-after-reboot.sh" "$runtime_script" && chmod 700 "$runtime_script" &&
        # the login session has the user's own environment, not this one's
        jq --arg config "${CLAUDE_CONFIG_DIR:-}" '{session_id, workdir, prompt, others: (.others | map({session_id, workdir})), config_dir: $config, created_at: (now | todate)}' \
            <<<"$plan" >"$state_file"
) || refuse INTERNAL_ERROR 'The resume script or its state could not be written. Nothing was registered.'

# The plan is single-use from here on, whatever happens next.
rm -f "$plan_file"
result() { # <ok> <code> <message> [seconds]
    jq -c --argjson ok "$1" --arg code "$2" --arg m "$3" --argjson delay "${4:-null}" --arg run "/usr/bin/open $runtime_script" --arg agent "$agent" --arg state "$state_file" \
        '{ok: $ok, code: $code, workdir, sessionId: .session_id, runOnce: $run, launchAgent: $agent, stateFile: $state, message: $m} + if $delay then {delaySeconds: $delay} else {} end' <<<"$plan"
}
[ -z "$simulate" ] || finish "$(result true SIMULATED 'Simulated: state and frozen script written; LaunchAgent and restart skipped.' 30)"

# 3. the LaunchAgent. launchd reads this folder at login, so writing the file is all it
# takes; the resume script deletes it first thing, which makes it run once.
if ! { mkdir -p "$HOME/Library/LaunchAgents" && jq -n --arg label "$label" --arg script "$runtime_script" \
    '{Label: $label, ProgramArguments: ["/usr/bin/open", $script], RunAtLoad: true, LimitLoadToSessionType: "Aqua"}' |
    plutil -convert xml1 -o "$agent" -; } >&2; then
    rm -f "$agent" "$state_file"
    refuse INTERNAL_ERROR 'The LaunchAgent could not be written, so nothing was registered.'
fi
log "reboot-commit registered session=$(jq -r .session_id <<<"$plan") cwd=$(jq -r .workdir <<<"$plan")"

if [ "$(jq -r .no_reboot <<<"$plan")" = true ]; then
    others=
    [ "$(jq '.others | length' <<<"$plan")" = 0 ] || others=' The other sessions listed at plan time reopen then too, even if they are closed in the meantime.'
    finish "$(result true RESUME_REGISTERED "Registered. No restart was scheduled; the session resumes at the next login after a manual restart.$others")"
fi

# 4. the restart, through System Events: without a password there is no other way. macOS asks
# the user once whether this app may control System Events (Automation). A harmless question
# first, so that a refusal is known now and not after this script has answered.
osascript=/usr/bin/osascript delay=30
if [ -n "${CLAUDE_SESSION_KIT_OSASCRIPT_BIN:-}" ]; then   # a stand-in, for the tests
    osascript=$CLAUDE_SESSION_KIT_OSASCRIPT_BIN delay=2
fi
if ! error=$(perl -e 'alarm 90; exec @ARGV' "$osascript" -e 'tell application "System Events" to count processes' 2>&1 >/dev/null); then
    log "reboot-commit restart refused: $error"
    why='macOS did not answer or refused the request to restart.'
    case $error in *-1743*) why='macOS does not allow this app to control System Events (System Settings > Privacy & Security > Automation).' ;; esac
    finish "$(result false SHUTDOWN_FAILED "$why The Mac was not restarted. The resume is still registered for the next login: restart from the Apple menu, or run reboot-cancel.sh to remove it.")"
fi

# reboot-cancel.sh deletes this file to call the restart off; whoever takes it away first wins.
printf '%s\n' "$token" >"$restart_file"
set -m   # a process group of its own, so that it outlives the command that started it
(
    trap '' HUP
    sleep "$delay"
    [ "$(cat "$restart_file")" = "$token" ] && mv "$restart_file" "$restart_file.$token" || exit
    rm -f "$restart_file.$token"
    log 'reboot-commit asking System Events to restart'
    error=$("$osascript" -e 'tell application "System Events" to restart' 2>&1) || log "reboot-commit restart failed: $error"
) </dev/null >/dev/null 2>&1 &
set +m
finish "$(result true REBOOT_SCHEDULED "Restarting in $delay seconds; reboot-cancel.sh calls it off. An app with unsaved or running work, this terminal included, may ask before it quits. If the Mac does not restart, restart it from the Apple menu: the resume stays registered." "$delay")"

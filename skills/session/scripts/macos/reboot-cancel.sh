#!/bin/bash
# Cancels a scheduled restart-and-resume, or (-Status) reports what is pending. Cannot restart anything.
#
#   reboot-cancel.sh [-Status]
#
# Loads none of lib/: cancelling has to keep working even when the shared code does not
# parse. It can call off the kit's own pending restart and delete this kit's own LaunchAgent,
# plan and state, nothing else. -Status never prints the prompt, only its length.
# Prints one JSON object. code: CANCELLED | NOTHING_PENDING | STATUS | RUNONCE_NOT_REMOVED
# (the resume may still open at the next login)

set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH

kit_root=${CLAUDE_SESSION_KIT_HOME:-$HOME/.claude/claude-session-kit}
plan_file=$kit_root/plan.json
state_file=$kit_root/state.json
restart_file=$kit_root/restart-pending
agent=$HOME/Library/LaunchAgents/claude-session-kit.resume.plist
exists() { if [ -e "$1" ]; then echo true; else echo false; fi; }

case ${1:-} in
'') ;;
-Status)
    summary=null
    if [ -e "$state_file" ]; then
        summary=$(jq -ce --arg f "$state_file" '{others: [.others[]? | {sessionId: .session_id, workdir}]} | .othersCount = (.others | length)' "$state_file" 2>/dev/null) &&
            summary=$(jq -c --arg f "$state_file" --argjson o "$summary" '$o + {file: $f, workdir, sessionId: .session_id, promptLength: (.prompt | length), createdAt: .created_at}' "$state_file" 2>/dev/null) ||
            summary=$(jq -cn --arg f "$state_file" '{file: $f, unreadable: true}')
    fi
    jq -cn --argjson agent "$(exists "$agent")" --arg path "$agent" --argjson restart "$(exists "$restart_file")" --argjson plan "$(exists "$plan_file")" --argjson state "$summary" \
        '{ok: true, code: "STATUS", runOnce: (if $agent then $path else null end), resumeRegistered: $agent, restartPending: $restart, state: $state, planPending: $plan}'
    exit
    ;;
*)
    echo '{"ok":false,"code":"INTERNAL_ERROR","message":"Usage: reboot-cancel.sh [-Status]"}'
    exit 2
    ;;
esac

aborted=false registered=$(exists "$agent") removed=()
# the scheduled restart checks for this file just before it asks macOS
rm "$restart_file" 2>/dev/null && aborted=true
rm -f "$agent" 2>/dev/null
for file in "$state_file" "$plan_file"; do
    [ ! -e "$file" ] || { rm -f "$file" && removed+=("$file"); }
done

if [ -e "$agent" ]; then
    jq -cn --argjson a "$aborted" --arg f "$agent" '{ok: false, code: "RUNONCE_NOT_REMOVED", rebootAborted: $a, runOnce: $f, message: "The LaunchAgent could not be removed; the resume may still open at the next login."}'
    exit 1
fi
jq -cn --argjson aborted "$aborted" --argjson agent "$registered" '
    ($aborted or $agent or ($ARGS.positional | length) > 0) as $any
    | {ok: true, code: (if $any then "CANCELLED" else "NOTHING_PENDING" end), rebootAborted: $aborted, runOnceRemoved: $agent, filesRemoved: $ARGS.positional,
       message: (if $any then "Cancelled." else "Nothing was pending: no scheduled restart, no LaunchAgent, no saved state." end)}' --args ${removed[@]+"${removed[@]}"}

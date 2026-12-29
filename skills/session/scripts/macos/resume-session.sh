#!/bin/bash
# Reopens an earlier Claude Code session in a new terminal window.
#
#   resume-session.sh [-Alias <name> | -Path <folder>] [-SessionId <uuid>] [-Days 30] [-TrustFolder]
#
# -SessionId reopens that session; an id is never guessed, and one that is open right now is
# refused with ALREADY_RUNNING. Without it: the newest closed session this kit opened, else the
# newest closed interactive one, of the last -Days days, in the -Alias or -Path folder when
# given. The window always opens in the folder RECORDED for the session. Scheduled and SDK
# transcripts are never candidates, and the CLI's own "continue the newest" is never used.
# Prints one JSON object.
# code: RESUMED | NO_RESUMABLE_SESSION | UNTRUSTED_WORKSPACE | TRUST_REFUSED | TRUST_WRITE_FAILED |
#       ALREADY_RUNNING | ALIAS_NOT_FOUND | PATH_NOT_FOUND | CLAUDE_NOT_FOUND | LAUNCH_NOT_SEEN

# shellcheck disable=SC2154  # core.sh sets arg_*, scope* and temp_*
# shellcheck source=lib/launch.sh
. "$(dirname "$0")/lib/launch.sh"
parse_args 'Alias Path SessionId Days' 'TrustFolder' "$@"
days=${arg_Days:-30} id=$arg_SessionId trust=$arg_TrustFolder
check_days "$days"
resolve_scope "$arg_Alias" "$arg_Path" ' Nothing was opened.'

nothing() {
    finish "$(jq -cn --arg p "$scope" --arg a "$scope_alias" --arg m "$1" '{ok: false, code: "NO_RESUMABLE_SESSION",
        path: (if $p == "" then null else $p end), alias: (if $a == "" then null else $a end), message: $m}')"
}

running=$(running_sessions)
if [ -n "$id" ]; then
    is_uuid "$id" || nothing "Not a session id: $id"
    target=$(session_record "$id") || nothing "No transcript exists for session $id."
    kind=$(jq -r .kind <<<"$target")
    [ "$kind" = interactive ] || nothing "Session $id is '$kind', not an interactive CLI session."
else
    # The asking session is open whatever the CLI could tell us.
    found=$(scan_sessions "$days" "$scope" | jq -c --argjson running "$running" --arg me "${CLAUDE_CODE_SESSION_ID:-}" --argjson kit "$(registered_ids)" '
        map(select(.kind == "interactive" and .cwd)) as $all
        | ($all | map(select(IN(.sessionId; $me, $running[].sessionId) | not))) as $closed
        | {target: (first($closed[] | select(IN(.sessionId; $kit[]))) // $closed[0]), open: (($all | length) - ($closed | length))}') ||
        die 'The transcripts could not be read.'
    target=$(jq -c .target <<<"$found")
    if [ "$target" = null ]; then
        open=$(jq -r .open <<<"$found")
        [ "$open" = 0 ] || nothing "No closed interactive session found in the last $days days; $open open right now (this one counts) were skipped."
        nothing "No resumable interactive session found in the last $days days."
    fi
    id=$(jq -r .sessionId <<<"$target")
fi

cwd=$(jq -r '.cwd // ""' <<<"$target")
[ -n "$cwd" ] || nothing "Session $id records no working directory."
dir=$(real_dir "$cwd") ||
    finish "$(jq -cn --arg p "$cwd" --arg id "$id" '{ok: false, code: "PATH_NOT_FOUND", path: $p, sessionId: $id, message: "The folder recorded for that session no longer exists. Nothing was opened."}')"

launch_session resume "$dir" "$scope_alias" "$id" '' '' '' '' "$trust" "$running"
finish "$(jq -c --argjson t "$target" 'if $t.title then .title = $t.title else . end' <<<"$result")"

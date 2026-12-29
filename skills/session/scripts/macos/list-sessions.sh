#!/bin/bash
# Lists sessions that resume-session.sh could reopen. Read-only.
#
#   list-sessions.sh [-Alias <name> | -Path <folder>] [-Days 30] [-Top 15]
#
# Interactive transcripts of the last -Days days, newest first. Scheduled and SDK transcripts
# never appear. Message text is never read out, with one exception: a session with no name and
# no summary of the CLI's own is titled by the start of its first prompt.
# Per row: sessionId, cwd, alias, title, lastWrite, source (registry: this kit opened it;
# scan: any other), cwdExists, running.
# Prints one JSON object. code: SESSIONS | ALIAS_NOT_FOUND | PATH_NOT_FOUND

# shellcheck disable=SC2154  # core.sh sets arg_*, scope* and temp_*
# shellcheck source=lib/core.sh
. "$(dirname "$0")/lib/core.sh"
parse_args 'Alias Path Days Top' '' "$@"
days=${arg_Days:-30} top=${arg_Top:-15}
check_days "$days"
check_days "$top"
resolve_scope "$arg_Alias" "$arg_Path" ''

# no recorded folder: nowhere to reopen it
all=$(scan_sessions "$days" "$scope" | jq -c 'map(select(.kind == "interactive" and .cwd))') || die 'The transcripts could not be read.'
rows=$(jq -c --argjson top "$top" '.[:$top]' <<<"$all")
exists=$(jq -r '.[].cwd' <<<"$rows" | while IFS= read -r dir; do
    if [ -d "$dir" ]; then echo true; else echo false; fi
done | jq -cs .)
# decoration only: a broken aliases.json still fails -Alias above, but not a plain list
aliases=$(alias_table) || aliases='[]'

finish "$(jq -c --argjson exists "$exists" --argjson aliases "$aliases" --argjson kit "$(registered_ids)" --argjson running "$(running_sessions)" \
    --argjson total "$(jq length <<<"$all")" --arg scope "$scope" --argjson days "$days" '
    (reduce $aliases[] as $a ({}; .[$a.path | rtrimstr("/") | ascii_downcase] = $a.name)) as $alias
    | {ok: true, code: "SESSIONS", scope: (if $scope == "" then null else $scope end), days: $days, total: $total,
       sessions: (to_entries | map(.key as $i | .value | {
           sessionId, cwd, alias: $alias[.cwd | ascii_downcase], title,
           lastWrite: (.mtime | strflocaltime("%Y-%m-%d %H:%M")),
           source: (if IN(.sessionId; $kit[]) then "registry" else "scan" end),
           cwdExists: $exists[$i], running: IN(.sessionId; $running[].sessionId)}))}' <<<"$rows")"

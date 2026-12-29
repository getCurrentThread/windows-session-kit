#!/bin/bash
# Prints the alias table (aliases.json) for the model to read. Read-only. No arguments.
# Prints one JSON object. code: ALIASES | NO_ALIASES | ALIASES_UNREADABLE

# shellcheck source=lib/core.sh
. "$(dirname "$0")/lib/core.sh"
parse_args '' '' "$@"

[ -f "$aliases_file" ] || finish "$(jq -cn --arg f "$aliases_file" '{ok: true, code: "NO_ALIASES", file: $f, aliases: [], message: "No alias file yet. Create it from examples/aliases.example.macos.json, or add the first alias."}')"
table=$(alias_table) || finish "$(jq -cn --arg f "$aliases_file" --arg m "$(broken_aliases)" '{ok: false, code: "ALIASES_UNREADABLE", file: $f, message: $m}')"

rows=$(jq -r '.[].path' <<<"$table" | while IFS= read -r path; do
    if [ -d "$path" ]; then echo true; else echo false; fi
done | jq -cs --argjson t "$table" '. as $e | $t | to_entries | map(.value + {exists: $e[.key]})')
temp_task_settings
finish "$(jq -c --arg f "$aliases_file" --arg root "$temp_root" --arg prefix "$temp_prefix" \
    '{ok: true, code: "ALIASES", file: $f, count: length, aliases: ., tempTask: {root: $root, prefix: $prefix}}' <<<"$rows")"

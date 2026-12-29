#!/bin/bash
# Opens a NEW Claude Code session in a registered alias folder or an explicit path.
#
#   open-workspace.sh -Alias <name> | -Path <folder> [-Name <name>] [-Model <model>]
#                     [-Effort <level>] [-Prompt:<text>] [-TrustFolder]
#
# An alias that is not in aliases.json is an error: no other folder is ever guessed. The
# prompt is never printed or logged; the result carries promptChars only. -TrustFolder marks
# the folder trusted in ~/.claude.json first, only when the user said so.
# Prints one JSON object.
# code: LAUNCHED | UNTRUSTED_WORKSPACE | TRUST_REFUSED | TRUST_WRITE_FAILED | ALIAS_NOT_FOUND | NO_ALIASES |
#       PATH_NOT_FOUND | CLAUDE_NOT_FOUND | INVALID_NAME | INVALID_MODEL | INVALID_EFFORT | INVALID_PROMPT |
#       LAUNCH_NOT_SEEN

# shellcheck disable=SC2154  # core.sh sets arg_*, scope* and temp_*
# shellcheck source=lib/launch.sh
. "$(dirname "$0")/lib/launch.sh"
parse_args 'Alias Path Name Model Effort Prompt' 'TrustFolder' "$@"
[ -n "$arg_Alias$arg_Path" ] || die 'Give either -Alias or -Path.'
[ -z "$arg_Alias" ] || [ -z "$arg_Path" ] || die 'Give either -Alias or -Path, not both.'
if [ -n "$arg_Alias" ] && [ "$(alias_table)" = '[]' ]; then
    finish "$(jq -cn --arg f "$aliases_file" '{ok: false, code: "NO_ALIASES", file: $f, message: "No aliases are registered yet."}')"
fi
resolve_scope "$arg_Alias" "$arg_Path" ' Nothing was opened.'
launch_session new "$scope" "$scope_alias" '' "$arg_Name" "$arg_Model" "$arg_Effort" "$arg_Prompt" "$arg_TrustFolder"
finish "$result"

#!/bin/bash
# Creates the next scratch folder (<root>/<prefix><N>) and opens a new Claude Code session in it.
#
#   new-temp-task.sh [-Name <name>] [-Model <model>] [-Effort <level>] [-Prompt:<text>] [-TrustFolder]
#
# Root and prefix default to ~/Downloads and "test"; "tempTask" in aliases.json overrides
# them. N is one more than the highest number on disk or in transcript history: a deleted
# folder still owns its project history, and reusing its number would drop the new session
# into it. -TrustFolder marks the NEW folder (not the root) trusted, only when the user said so.
# Prints one JSON object. The codes are those of open-workspace.sh, without the alias ones.

# shellcheck disable=SC2154  # core.sh sets arg_*, scope* and temp_*
# shellcheck source=lib/launch.sh
. "$(dirname "$0")/lib/launch.sh"
parse_args 'Name Model Effort Prompt' 'TrustFolder' "$@"

temp_task_settings
root=$(real_dir "$temp_root") ||
    finish "$(jq -cn --arg p "$temp_root" '{ok: false, code: "PATH_NOT_FOUND", path: $p, message: "The scratch root folder does not exist."}')"

# Every refusal that can be known now comes before the folder is made. A new folder is no
# repository, so its trust is what it inherits from the root.
if [ -z "$arg_TrustFolder" ] && ! is_trusted "$root"; then
    finish "$(untrusted_refusal "$root" 'The scratch root is not trusted in Claude Code. No folder was created and no session was started.')"
fi
refusal=$(launch_refusal "$arg_Name" "$arg_Model" "$arg_Effort" "$arg_Prompt")
[ -z "$refusal" ] || finish "$refusal"

next=0
history=$(project_dir "$root/$temp_prefix")
for taken in "$root/$temp_prefix"* "$history"*; do
    n=${taken#"$root/$temp_prefix"}
    n=${n#"$history"}
    # at most nine digits: a longer number is somebody's timestamp, not one of ours
    if [[ $n =~ ^[0-9]{1,9}$ ]] && ((10#$n > next)); then next=$((10#$n)); fi
done

# mkdir is the atomic step: if another launch took the name first, move on
dir=
for ((try = 0; try < 50; try++)); do
    next=$((next + 1))
    if mkdir "$root/$temp_prefix$next"; then dir=$root/$temp_prefix$next; break; fi 2>/dev/null
    [ -e "$root/$temp_prefix$next" ] || break
done
[ -n "$dir" ] || die "Could not create a scratch folder under $root."

launch_session new "$dir" '' '' "$arg_Name" "$arg_Model" "$arg_Effort" "$arg_Prompt" "$arg_TrustFolder"
# Nothing was opened, so the folder made for it goes too (rmdir refuses one that is not empty).
case $result in '{"ok":true'*) ;; *) rmdir "$dir" 2>/dev/null ;; esac
finish "$result"

#!/bin/bash
# Step 1 of 2: works out exactly what a restart-and-resume would do, and records it. Changes nothing else.
#
#   reboot-plan.sh [-WorkDir <folder>] [-PromptFile <file> | -Prompt:<text>] [-SessionId <uuid>] [-OnlyThis] [-NoReboot]
#
# Runs every check that can fail while a person is still looking at the terminal, then writes
# plan.json with a one-time token. Nothing is registered and no restart is asked for;
# reboot-commit.sh -Token <token> does that, and only from an unexpired plan.
#
# Which session is resumed:
#   1. -SessionId: refused unless its transcript exists, is an interactive CLI conversation and
#      was recorded in this folder
#   2. CLAUDE_CODE_SESSION_ID, the running session, under the same conditions
#   3. the newest interactive transcript in this folder, or this session's own sidecar while it
#      is under ten minutes old
#   4. none: a FRESH session carrying the prompt
# The other open interactive sessions come back too (at most eight, without a prompt), each in
# its own trusted recorded folder, unless -OnlyThis. One not written for 24 hours is IDLE.
# -NoReboot plans the registration only; the user restarts by hand.
# Prints one JSON object.
# code: REBOOT_PLANNED | PATH_NOT_FOUND | PROMPT_NOT_FOUND | UNTRUSTED_WORKSPACE | CLAUDE_NOT_FOUND |
#       SESSION_REJECTED | RESUME_PENDING | PROMPT_STALE

# State only: this script must stay unable to open a window, register anything or restart the
# Mac. tests/run-tests-macos.sh checks that it still is.
# shellcheck disable=SC2154  # core.sh sets arg_*, scope* and temp_*
# shellcheck source=lib/core.sh
. "$(dirname "$0")/lib/core.sh"
parse_args 'Prompt PromptFile SessionId WorkDir' 'NoReboot OnlyThis' "$@"
prompt=$arg_Prompt prompt_file=$arg_PromptFile id=$arg_SessionId dir=${arg_WorkDir:-$PWD} no_reboot=$arg_NoReboot only_this=$arg_OnlyThis

state=$kit_root/state.json
if [ -e "$state" ]; then
    # an empty or partial file is still a pending resume
    pending=$(jq -ce 'objects' "$state" 2>/dev/null) || pending=null
    finish "$(jq -c '{ok: false, code: "RESUME_PENDING", sessionId: (.session_id? // ""), workdir: (.workdir? // ""), createdAt: .created_at?, unreadable: (. == null),
        message: "A resume is already pending. Cancel it with reboot-cancel.sh, then plan again."}' <<<"$pending")"
fi

workdir=$(real_dir "$dir") ||
    finish "$(jq -cn --arg p "$dir" '{ok: false, code: "PATH_NOT_FOUND", path: $p, message: "The working directory does not exist. Nothing was planned."}')"

now=$(date +%s)
if [ -n "$prompt_file" ]; then
    [ -f "$prompt_file" ] ||
        finish "$(jq -cn --arg p "$prompt_file" '{ok: false, code: "PROMPT_NOT_FOUND", path: $p, message: "The prompt file does not exist. Nothing was planned."}')"
    # bounded on both sides: a file dated in the future would stay fresh until then
    age=$((now - $(stat -f %m "$prompt_file")))
    if ((age > 1800 || age < -300)); then
        finish "$(jq -cn --arg p "$prompt_file" '{ok: false, code: "PROMPT_STALE", path: $p, message: "The prompt file is more than 30 minutes old (or dated in the future). Rewrite the hand-off, then plan again."}')"
    fi
    prompt=$(jq -Rrs 'sub("\\A\\s+"; "") | sub("\\s+\\z"; "")' "$prompt_file")
fi
[ -n "$prompt" ] || prompt='The Mac has been restarted as planned. Read the notes left before the restart and continue the task from where we left off.'

is_trusted "$workdir" ||
    finish "$(untrusted_refusal "$workdir" 'This folder is not trusted in Claude Code, so a resumed session would stop on the trust prompt. Nothing was planned.')"
claude_binary >/dev/null ||
    finish '{"ok":false,"code":"CLAUDE_NOT_FOUND","message":"The claude executable was not found, so nothing could be resumed after the restart. Nothing was planned."}'

# --- which session ---------------------------------------------------------------
# A sidecar is the asking session, still buffering its first lines, but only while it is
# fresh: `--resume` on an old one finds nothing.
live=$((now - 600))
# Why an id cannot be planned, as JSON, or nothing when it can.
session_problem() {
    local record
    if ! record=$(session_record "$1"); then
        echo '{"message":"No transcript exists for that session id, so there would be nothing to resume after the restart."}'
        return
    fi
    jq -c --argjson live "$live" --arg dir "$workdir" --arg project "$(project_dir "$workdir")" '
        if (.kind == "interactive" or (.kind == "sidecar" and .mtime >= $live)) | not then
            {kind, message: "That session is not an interactive CLI session. Scheduled and SDK runs are never resumed."}
        elif (if .cwd then (.cwd | ascii_downcase) == ($dir | ascii_downcase) else (.path | startswith($project + "/")) end) | not then
            {recordedCwd: .cwd, message: "That session was recorded in another folder. Plan again with -WorkDir set to the folder it belongs to."}
        else empty end' <<<"$record"
}

source=
if [ -n "$id" ]; then
    if is_uuid "$id"; then problem=$(session_problem "$id"); else problem='{"message":"That is not a session id."}'; fi
    [ -z "$problem" ] ||
        finish "$(jq -c --arg id "$id" '{ok: false, code: "SESSION_REJECTED", sessionId: $id} + . | .message += " Nothing was planned."' <<<"$problem")"
    source=explicit
elif is_uuid "${CLAUDE_CODE_SESSION_ID:-}" && [ -z "$(session_problem "$CLAUDE_CODE_SESSION_ID")" ]; then
    id=$CLAUDE_CODE_SESSION_ID source=env
else
    newest=$(scan_sessions 30 "$workdir" | jq -c --argjson live "$live" 'first(.[] | select(.kind == "interactive" or (.kind == "sidecar" and .mtime >= $live))) // empty') ||
        die 'The transcripts could not be read.'
    [ -z "$newest" ] || { id=$(jq -r .sessionId <<<"$newest") source=scan:$(jq -r .kind <<<"$newest"); }
fi
if [ -n "$id" ]; then mode=resume; else mode=fresh; fi

# --- the other open sessions -------------------------------------------------------
others='[]' skipped='[]'
if [ -z "$only_this" ]; then
    count=0
    while IFS= read -r row; do
        other=$(jq -r .sessionId <<<"$row")
        cwd='' reason='' record=null
        if [ "$(jq -r .kind <<<"$row")" != interactive ]; then reason=NOT_INTERACTIVE
        elif ! record=$(session_record "$other"); then reason=TRANSCRIPT_NOT_FOUND record=null
        elif [ "$(jq -r .kind <<<"$record")" != interactive ]; then reason=NOT_INTERACTIVE
        elif ! cwd=$(real_dir "$(jq -r '.cwd // ""' <<<"$record")"); then reason=PATH_NOT_FOUND
        elif ! is_trusted "$cwd"; then reason=UNTRUSTED_WORKSPACE
        elif [ "$(jq -r .mtime <<<"$record")" -lt $((now - 86400)) ]; then reason=IDLE
        elif [ $count -ge 8 ]; then reason=LIMIT_REACHED
        fi
        if [ -n "$reason" ]; then
            skipped=$(jq -c --argjson row "$row" --argjson rec "$record" --arg why "$reason" '. + [{sessionId: $row.sessionId, workdir: $row.cwd, reason: $why}
                + if $why == "IDLE" then {lastWrite: ($rec.mtime | todate), title: $rec.title} else {} end]' <<<"$skipped")
        else
            count=$((count + 1))
            others=$(jq -c --argjson rec "$record" --arg cwd "$cwd" '. + [{sessionId: $rec.sessionId, workdir: $cwd, title: $rec.title}]' <<<"$others")
        fi
    done < <(running_sessions | jq -c --arg id "$id" 'reduce .[] as $row ([]; if any(.[]; .sessionId == $row.sessionId) then . else . + [$row] end)
        | .[] | select(.sessionId != $id)')
fi

# --- what runs at the next login ------------------------------------------------------
# A FROZEN COPY of the resume script under the kit's state folder, never the plugin: an
# installed plugin lives in a versioned cache folder that an update replaces.
# reboot-commit.sh renders the same command itself and refuses any other.
runtime_script=$kit_root/runtime/resume.command
run_once="/usr/bin/open $runtime_script"
token=$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')

(
    umask 077
    jq -n --arg token "$token" --arg dir "$workdir" --arg id "$id" --arg mode "$mode" --argjson others "$others" --arg prompt "$prompt" \
        --arg no "$no_reboot" --arg run "$run_once" --arg script "$runtime_script" '{
            token: $token, created_at: (now | todate), workdir: $dir, session_id: $id, session_mode: $mode,
            others: ($others | map({session_id: .sessionId, workdir})), prompt: $prompt, no_reboot: ($no != ""),
            runonce: $run, runtime_script: $script}' >"$kit_root/plan.json"
) || die 'The plan could not be written.'
kit_log "reboot-plan token=$token mode=$mode session=$id promptChars=${#prompt} cwd=$workdir"

finish "$(jq -cn --arg token "$token" --arg dir "$workdir" --arg mode "$mode" --arg id "$id" --arg source "$source" --argjson others "$others" \
    --argjson skipped "$skipped" --arg prompt "$prompt" --arg no "$no_reboot" --arg run "$run_once" '{
        ok: true, code: "REBOOT_PLANNED", token: $token, expiresInSeconds: 600, workdir: $dir, sessionMode: $mode, sessionId: $id,
        sessionSource: (if $source == "" then null else $source end), alsoResume: $others, skipped: $skipped,
        promptChars: ($prompt | length), willReboot: ($no == ""), runOnce: $run, promptDelivery: "argv",
        message: ("Planned. "
            + (if $mode == "fresh" then "No resumable interactive session was identified, so a FRESH session carrying the prompt will start after login. " else "" end)
            + "Nothing has been registered or scheduled yet."
            + (if $no == "" then " For the restart, macOS may ask once to let the app this session runs in control System Events." else "" end))}')"

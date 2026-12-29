# shellcheck shell=bash
# launch.sh -- the only file in lib/ that opens a terminal window. The macOS counterpart of
# ../../lib/Core.Effects.ps1.

# shellcheck source=core.sh
. "$(dirname "${BASH_SOURCE[0]}")/core.sh"

# Claude Code writes its own session's identity into the environment of every command it
# runs. A claude that inherits these takes itself for that session's child and saves no
# transcript of its own. The same list as in Core.Pure.ps1.
inherited_variables=(
    CLAUDECODE CLAUDE_CODE_CHILD_SESSION CLAUDE_CODE_SESSION_ID CLAUDE_CODE_SESSION_ATTENDED
    CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_EXECPATH CLAUDE_CODE_BRIDGE_SESSION_ID
    CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN
    CLAUDE_PID CLAUDE_EFFORT CLAUDE_JOB_DIR AI_AGENT TRACEPARENT
)
launch_seconds=20

sh_quote() { printf '%s\0' "$@" | jq -Rrs 'split("\u0000")[:-1] | map(@sh) | join(" ")'; }

# open_window <file name> <folder> <claude> [arguments]: writes a .command file and has the
# user's default terminal open it. `open` needs no Automation permission, which scripting
# Terminal would. The file deletes itself when it starts to run, and that is how the kit
# knows a window came up. 1 when none did.
open_window() {
    local file=$kit_root/runtime/$1.command dir=$2 i
    shift 2
    # private: the arguments can hold a prompt
    (
        umask 077
        mkdir -p "$kit_root/runtime" && {
            # shellcheck disable=SC2016
            printf '#!/bin/bash\nrm -f -- "$0"\n'
            printf 'unset %s\n' "${inherited_variables[*]}"
            # the window gets the login shell's environment, not this one's
            [ -z "${CLAUDE_CONFIG_DIR:-}" ] || printf 'export CLAUDE_CONFIG_DIR=%s\n' "$(sh_quote "$CLAUDE_CONFIG_DIR")"
            printf 'cd -- %s || exit\nexec %s\n' "$(sh_quote "$dir")" "$(sh_quote "$@")"
        } >"$file" && chmod 700 "$file"
    ) || return 1
    # A terminal that is not running yet inherits the environment of `open`.
    if (unset "${inherited_variables[@]}"; exec "${CLAUDE_SESSION_KIT_OPEN_BIN:-/usr/bin/open}" "$file") >&2; then
        for ((i = 0; i < launch_seconds * 4; i++)); do
            [ -e "$file" ] || return 0
            sleep 0.25
        done
    fi
    # already gone: the window came up just now
    ! rm "$file" 2>/dev/null
}

# launch_session new|resume <folder> <alias> <session id> <name> <model> <effort> <prompt>
#                <trust folder> [running sessions]
# The one entry point behind new-temp-task, open-workspace and resume-session: checks, then
# opens the window. Leaves the object to print in $result.
launch_session() {
    local mode=$1 dir=$2 alias=$3 id=$4 name=$5 model=$6 effort=$7 prompt=$8 trust=$9 running=${10:-[]}
    local claude trusted=1 trust_written='' args row
    result=$(launch_refusal "$name" "$model" "$effort" "$prompt")
    [ -z "$result" ] || return 0

    is_trusted "$dir" || trusted=
    if [ -z "$trusted$trust" ]; then
        result=$(untrusted_refusal "$dir" 'This folder is not trusted in Claude Code yet. No session was started.')
        return
    fi
    if ! claude=$(claude_binary); then
        result='{"ok":false,"code":"CLAUDE_NOT_FOUND","message":"The claude executable was not found on PATH or in the usual install locations."}'
        return
    fi

    if [ "$mode" = resume ]; then
        # two windows on one conversation interleave their writes into the same transcript
        row=$(jq -c --arg id "$id" 'first(.[] | select(.sessionId == $id)) // empty' <<<"$running")
        if [ -n "$row" ]; then
            result=$(jq -c --arg dir "$dir" '{ok: false, code: "ALREADY_RUNNING", sessionId, path: $dir, pid, kind, name, jobId,
                message: (if .kind != "background" then "That session is already open in another terminal. Nothing was opened; switch to that window."
                    elif .jobId then "That session is running in the background, not in a window. Nothing was opened; `claude attach \(.jobId)` opens it in a terminal."
                    else "That session is running in the background, not in a window. Nothing was opened; `claude agents` lists it and can open it." end)}' <<<"$row")
            return
        fi
        args=(--resume "$id")
    else
        id=$(uuidgen | tr '[:upper:]' '[:lower:]')
        args=()
        [ -z "$name" ] || args+=(--name "$name")
        [ -z "$model" ] || args+=(--model "$model")
        [ -z "$effort" ] || args+=(--effort "$effort")
        args+=(--session-id "$id")
        # '--' ends option parsing, so a prompt that starts with '-' stays a prompt
        [ -z "$prompt" ] || args+=(-- "$prompt")
    fi

    # Written only after every refusal above, so a refused launch never leaves trust behind.
    if [ -z "$trusted" ]; then
        if ! trust_folder "$dir"; then
            result=$(jq -c --arg p "$dir" '.path = $p' <<<"$refusal")
            return
        fi
        trust_written=$(trust_key "$dir")
    fi

    if open_window "launch-$id" "$dir" "$claude" "${args[@]}"; then
        # resume looks at these first
        register_session "$id" "$dir" || kit_log 'registry write failed'
        kit_log "launch mode=$mode launcher=terminal session=$id model=$model effort=$effort promptChars=${#prompt} cwd=$dir"
        result=$(jq -cn --arg mode "$mode" --arg dir "$dir" --arg alias "$alias" --arg id "$id" --arg trust "$trust_written" '{
            ok: true, code: (if $mode == "new" then "LAUNCHED" else "RESUMED" end), path: $dir,
            alias: (if $alias == "" then null else $alias end), sessionId: $id, launcher: "terminal",
            message: ((if $mode == "new" then "A new session was opened in a terminal window." else "The session was reopened in a terminal window." end)
                + (if $trust == "" then "" else " The folder was marked trusted in Claude Code first (-TrustFolder), so no trust prompt was shown." end))}')
    else
        kit_log "launch not seen mode=$mode session=$id cwd=$dir"
        result=$(jq -cn --arg dir "$dir" --arg id "$id" --argjson s "$launch_seconds" '{ok: false, code: "LAUNCH_NOT_SEEN", path: $dir, sessionId: $id,
            message: "The default terminal app was asked to open a window, but the session did not start in it within \($s) seconds. Check that this user is signed in at the screen and that .command files open in a terminal app, and look for a new window before trying again."}')
    fi
    result=$(jq -c --arg trust "$trust_written" --arg name "$name" --arg model "$model" --arg effort "$effort" --arg prompt "$prompt" '
        if $trust == "" then . else . + {trustWritten: true, trustKey: $trust} end
        | if .ok | not then . else
            (if $name == "" then . else .name = $name end)
            | (if $model == "" then . else .model = $model end)
            | (if $effort == "" then . else .effort = $effort end)
            | (if $prompt == "" then . else .promptChars = ($prompt | length) end)
          end' <<<"$result")
}

# The first of the name, model, effort and prompt refusals, or nothing.
launch_refusal() {
    kit_jq 'first(($n | name_refusal), ($m | model_refusal), ($e | effort_refusal), ($p | prompt_refusal) | select(.)) // empty' \
        -cn --arg n "$1" --arg m "$2" --arg e "$3" --arg p "$4"
}

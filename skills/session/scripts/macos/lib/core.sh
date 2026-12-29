# shellcheck shell=bash
# core.sh -- reads and writes the kit's files; opens nothing. The macOS counterpart of
# ../../lib/Core.State.ps1, for the bash 3.2, jq and BSD tools that macOS ships.
#
# State lives outside the plugin folder, in ~/.claude/claude-session-kit/, with the same
# file names and formats as on Windows.

set -uo pipefail
unset CDPATH
# The system's own find, stat, head and jq first: GNU versions on PATH take other options.
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH

lib_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
claude_home=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
config_file=${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json
kit_root=${CLAUDE_SESSION_KIT_HOME:-$HOME/.claude/claude-session-kit}

# --- results and logging ----------------------------------------------------------
# Contract with the model: stdout carries exactly one JSON object per run. Exit 0 = done,
# 1 = refused or failed in an expected way (`code` says which), 2 = anything else.
printed=
config_lock=
on_exit() {
    [ -z "$config_lock" ] || rmdir "$config_lock" 2>/dev/null
    [ -z "$printed" ] || return
    printf '{"ok":false,"code":"INTERNAL_ERROR","message":"The script stopped before it had a result. Its error output says why."}\n'
    exit 2
}
trap on_exit EXIT

finish() {
    printed=1
    printf '%s\n' "$1"
    case $1 in '{"ok":true'*) exit 0 ;; *) exit 1 ;; esac
}
die() {
    printed=1
    jq -cn --arg m "$1" '{ok: false, code: "INTERNAL_ERROR", message: $m}'
    exit 2
}

if ! command -v jq >/dev/null; then
    finish '{"ok":false,"code":"JQ_NOT_FOUND","message":"The kit needs jq, which macOS 15 and later include. On an older macOS install it first, for example with: brew install jq"}'
fi

# A filter that can use kit.jq, then jq's own options.
kit_jq() { local filter=$1; shift; jq -L "$lib_dir" "$@" "include \"kit\"; $filter"; }

mkdir -p "$kit_root" || die "The state folder could not be created: $kit_root"

# The prompt is never logged, only its length: logs are what people paste into bug reports.
kit_log() {
    local log=$kit_root/kit.log
    [ "$(stat -f %z "$log" 2>/dev/null || echo 0)" -le 1048576 ] || mv -f "$log" "$log.1"
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >>"$log"
} 2>/dev/null

# The arguments are spelled as in PowerShell (-Name value, -Name:value, -Switch), so that
# SKILL.md describes one set for both systems. Sets arg_<Name>; "" when not given.
parse_args() {
    local values=" $1 " switches=" $2 " flag value inline
    shift 2
    for flag in $values $switches; do printf -v "arg_$flag" %s ''; done
    while [ $# -gt 0 ]; do
        flag=${1#-} value='' inline=
        case $flag in *:*) value=${flag#*:} flag=${flag%%:*} inline=1 ;; esac
        if [[ $1 == -* && $values == *" $flag "* ]]; then
            if [ -z "$inline" ]; then
                [ $# -ge 2 ] || die "-$flag needs a value."
                value=$2
                shift
            fi
            printf -v "arg_$flag" %s "$value"
        elif [[ $1 == -* && $switches == *" $flag "* && -z $inline ]]; then
            printf -v "arg_$flag" 1
        else
            # the text itself is not repeated: it may be a prompt
            die 'An argument was not recognised. Quote a value that holds spaces.'
        fi
        shift
    done
}
check_days() { [[ $1 =~ ^(0|[1-9][0-9]{0,4})$ ]] || die '-Days and -Top take a whole number.'; }

# --- paths ------------------------------------------------------------------------
# Finder writes Hangul and accents in decomposed form; Claude Code records composed ones.
nfc() { perl -CS -MUnicode::Normalize -0777 -pe '$_ = NFC($_)' 2>/dev/null <<<"$1" || printf '%s\n' "$1"; }

# An existing folder the way Claude Code records it: absolute, links resolved (/tmp is
# /private/tmp), on-disk casing, composed Unicode. /bin/pwd, not the builtin, which echoes
# the casing it was given.
real_dir() {
    local dir=$1
    case $dir in '' | //*) return 1 ;; /*) ;; *) dir=./$dir ;; esac
    dir=$(cd -P -- "$dir" 2>/dev/null && /bin/pwd -P) || return 1
    nfc "$dir"
}
project_dir() { printf '%s/projects/%s\n' "$claude_home" "$(jq -L "$lib_dir" -rn --arg p "$1" 'include "kit"; $p | slug')"; }

# --- folder trust -----------------------------------------------------------------
# Claude Code looks a folder up in ~/.claude.json, under its git root when it has one, before
# asking "do you trust this folder?". The kit repeats that lookup to refuse up front instead
# of opening a window that waits on a question nobody sees. Unclear means untrusted.
git_root() {
    local dir=$1
    while [ -n "$dir" ]; do
        # a folder, or a file in worktrees and submodules
        if [ -e "$dir/.git" ]; then printf '%s\n' "$dir"; return; fi
        dir=${dir%/*}
    done
    return 1
}
trust_key() { git_root "$1" || printf '%s\n' "$1"; }
is_trusted() {
    local file=${2:-$config_file}
    [ -f "$file" ] && [ "$(kit_jq 'is_trusted($p; $r)' --arg p "$1" --arg r "$(git_root "$1")" 2>/dev/null <"$file")" = true ]
}

# UNTRUSTED_WORKSPACE, with what trusting the folder would switch on: counts and server names.
untrusted_refusal() {
    local key dir rel file ships='[]' files=()
    key=$(trust_key "$1")
    for dir in "$1" "$key"; do
        for rel in .claude/settings.json .claude/settings.local.json .mcp.json; do
            file=$dir/$rel
            [ -f "$file" ] || continue
            files+=("$file")
            ships=$({ printf '%s\n' "$ships"; kit_jq ships -c <"$file" 2>/dev/null; } | jq -cs '.[0] + .[1:]')
        done
        [ "$key" != "$1" ] || break
    done
    jq -cn --arg path "$1" --arg key "$key" --argjson repo "$(git_root "$1" >/dev/null && echo true || echo false)" \
        --argjson s "$ships" --arg m "$2" '{
            ok: false, code: "UNTRUSTED_WORKSPACE", path: $path, trustKey: $key, isRepo: $repo,
            ships: {files: $ARGS.positional, hooks: ($s | map(.hooks) | add // 0), mcpServers: ($s | map(.mcpServers) | add // [] | unique),
                    allowRules: ($s | map(.allowRules) | add // 0), envKeys: ($s | map(.envKeys) | add // 0)},
            message: $m}' --args ${files[@]+"${files[@]}"}
}

# The one writer of ~/.claude.json, for -TrustFolder: what answering the prompt writes, under
# the lock Claude Code itself takes (a <file>.lock folder), re-read inside the lock and
# replaced in one rename. Returns 1 with the refusal in $refusal.
trust_folder() {
    local key user_home file tmp why='' i
    key=$(trust_key "$1")
    user_home=$(real_dir "$HOME")
    # Trust is inherited: never for a volume's root, the home folder or a folder above it.
    case $key in
    / | /Volumes | /Volumes/*)
        [[ $key == /Volumes/*/* ]] || why=refused ;;
    esac
    [[ $user_home/ != "$key"/* ]] || why=refused
    if [ -n "$why" ]; then
        refusal=$(jq -cn --arg k "$key" '{ok: false, code: "TRUST_REFUSED", trustKey: $k, message: "The kit does not mark the root of a disk or the home folder (or a folder above it) as trusted: every folder below would be trusted with it. Nothing was written or opened."}')
        return 1
    fi
    # a config file kept elsewhere (a dotfiles folder) stays a link
    file=$(readlink -f "$config_file" 2>/dev/null) || file=$config_file
    tmp=$file.csk-$$.tmp
    if [ ! -f "$config_file" ]; then
        why='Claude Code has no config file yet: run claude once'
    elif [ "$(jq -c . <<<100000000000000000001)" != 100000000000000000001 ]; then
        why='this needs jq 1.7 or later, because older versions round large numbers in the file'
    else
        # mkdir is the lock: it fails when the folder exists
        for ((i = 0; i < ${lock_attempts:-30}; i++)); do
            if mkdir "$config_file.lock" 2>/dev/null; then config_lock=$config_file.lock; break; fi
            [ -d "$config_file.lock" ] || break
            sleep 0.1
        done
        if [ -z "$config_lock" ]; then
            why='another Claude Code process holds the config lock; try again'
        else
            # cp -p first: the file is private (0600), and so must the new one be
            if ! { cp -p "$file" "$tmp" && jq -s --arg k "$key" '
                    if length != 1 or (.[0] | type) != "object" then error("not one JSON object") else .[0] end
                    | if (.projects | type) == "object" then . else .projects = {} end
                    | if (.projects[$k] | type) == "object" then . else .projects[$k] = {} end
                    | .projects[$k].hasTrustDialogAccepted = true' "$file" >"$tmp" && is_trusted "$1" "$tmp" &&
                cp -p "$file" "$kit_root/claude.json.before-trust" && mv -f "$tmp" "$file"; } 2>/dev/null; then
                why='the config file could not be read or rewritten'
            fi
            rm -f "$tmp"
            rmdir "$config_lock"
            config_lock=
        fi
    fi
    if [ -n "$why" ]; then
        refusal=$(jq -cn --arg k "$key" --arg w "$why" '{ok: false, code: "TRUST_WRITE_FAILED", trustKey: $k, message: "Could not mark the folder trusted (\($w)). Nothing was written or opened."}')
        return 1
    fi
    kit_log "trust written key=$key"
}

# --- aliases ----------------------------------------------------------------------
aliases_file=$kit_root/aliases.json
# The rows of aliases.json, [] without a file. Fails, naming the file, when it does not parse.
alias_table() {
    [ -f "$aliases_file" ] || { echo '[]'; return; }
    kit_jq 'if type == "object" then alias_rows else error end' -ce <"$aliases_file" 2>/dev/null
}
broken_aliases() { echo "aliases.json is not a valid JSON object ($aliases_file)."; }

# -Alias / -Path to the folder a script works in: sets $scope ("" when neither was given) and
# $scope_alias. An unknown alias or folder ends the script; no other folder is guessed.
resolve_scope() {
    local alias=$1 path=$2 suffix=$3 table
    scope='' scope_alias=''
    if [ -n "$alias" ]; then
        table=$(alias_table) || die "$(broken_aliases)"
        # as on Windows, letter case does not matter
        scope_alias=$(jq -r --arg a "$alias" 'first(.[] | select((.name | ascii_downcase) == ($a | ascii_downcase)) | .name) // ""' <<<"$table")
        [ -n "$scope_alias" ] || finish "$(jq -c --arg a "$alias" --arg s "$suffix" '{ok: false, code: "ALIAS_NOT_FOUND", alias: $a, known: map(.name), message: "Alias \u0027\($a)\u0027 is not registered.\($s)"}' <<<"$table")"
        path=$(jq -r --arg a "$scope_alias" 'first(.[] | select(.name == $a) | .path)' <<<"$table")
    fi
    [ -n "$path" ] || return 0
    scope=$(real_dir "$path") ||
        finish "$(jq -cn --arg p "$path" --arg a "$scope_alias" --arg s "$suffix" '{ok: false, code: "PATH_NOT_FOUND", path: $p, alias: (if $a == "" then null else $a end), message: "That folder does not exist.\($s)"}')"
}

# Sets $temp_root and $temp_prefix.
temp_task_settings() {
    temp_root=$HOME/Downloads temp_prefix=test
    [ -f "$aliases_file" ] || return 0
    temp_root=$(kit_jq '(.tempTask.root? | strings | select(. != "") | expand_path) // $d' -r --arg d "$temp_root" <"$aliases_file" 2>/dev/null) || temp_root=$HOME/Downloads
    temp_prefix=$(jq -r '(.tempTask.prefix? | strings | select(. != "")) // "test"' "$aliases_file" 2>/dev/null) || temp_prefix=test
}

# --- sessions the kit opened ------------------------------------------------------
# sessions.jsonl is append-only, one line per session. Resume looks here first: the newest
# transcript on the machine is usually another tool's.
register_session() {
    jq -cn --arg id "$1" --arg cwd "$2" '{sessionId: $id, cwd: $cwd, startedAt: (now | todate)}' >>"$kit_root/sessions.jsonl"
}
registered_ids() {
    [ -f "$kit_root/sessions.jsonl" ] || { echo '[]'; return; }
    # a damaged line costs that line, not the file
    jq -Rcn '[inputs | fromjson? | .sessionId? | strings]' "$kit_root/sessions.jsonl"
}

# --- transcripts ------------------------------------------------------------------
# "mtime<TAB>path" rows in, JSON records out. Reads the first 120 lines and the last 64 KB of
# each file, never the middle: transcripts of 10+ MB are common.
read_transcripts() {
    local rows
    rows=$(cat)
    # /dev/null, because head and tail name the file only when there are several
    {
        [ -z "$rows" ] || cut -f2- <<<"$rows" | tr '\n' '\0' | xargs -0 head -n 120 /dev/null 2>/dev/null
        printf '\n@@TAIL@@\n'
        [ -z "$rows" ] || cut -f2- <<<"$rows" | tr '\n' '\0' | xargs -0 tail -c 65536 /dev/null 2>/dev/null
        printf '\n@@LIST@@\n%s\n' "$rows"
    } | kit_jq transcript_records -Rcn
}
# Every session of the last $1 days, newest first, in the folder $2 when given. Not
# recursive: project folders also hold subagents/ and other *.jsonl nobody can resume.
scan_sessions() {
    local dir=$claude_home/projects depth=2
    [ -z "$2" ] || { dir=$(project_dir "$2") depth=1; }
    [ -d "$dir" ] || { echo '[]'; return; }
    find -H "$dir" -mindepth $depth -maxdepth $depth -type f -name '*.jsonl' -mtime "-${1}d" -exec stat -f '%m%t%N' {} + 2>/dev/null |
        sort -rn | read_transcripts | kit_jq 'in_scope($s)' -c --arg s "$2"
}
# The record of one session, from whichever project folder holds it: /cd and worktree moves
# file it under another slug. Fails when there is none.
session_record() {
    local file
    for file in "$claude_home"/projects/*/"$1".jsonl; do
        [ -f "$file" ] || return 1
        stat -f '%m%t%N' "$file" | read_transcripts | jq -ce '.[0]'
        return
    done
}
is_uuid() { [[ $1 =~ ^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$ ]]; }

# --- executables and running sessions ---------------------------------------------
claude_binary() {
    local file
    if [ -f "${CLAUDE_CODE_BIN:-}" ]; then printf '%s\n' "$CLAUDE_CODE_BIN"; return; fi
    file=$(type -P claude)
    # an app started from the Dock has a thinner PATH; these are the usual places
    for file in "$file" "$HOME/.local/bin/claude" /opt/homebrew/bin/claude /usr/local/bin/claude "$HOME/.claude/local/claude" "$HOME/.bun/bin/claude"; do
        if [[ $file == /* && -x $file ]]; then printf '%s\n' "$file"; return; fi
    done
    return 1
}

# Which sessions are open right now: `claude agents --json`, or, when it fails, the CLI's
# own <config>/sessions/<pid>.json records. A record counts only while that process is alive
# and was started at the recorded time: PIDs are reused.
running_sessions() {
    local claude rows file row pid started now rows=''
    if claude=$(claude_binary) &&
        rows=$(perl -e 'alarm 10; exec @ARGV' "$claude" agents --json 2>/dev/null </dev/null | kit_jq agent_rows -c 2>/dev/null) && [ -n "$rows" ]; then
        printf '%s\n' "$rows"
        return
    fi
    for file in "$claude_home"/sessions/*.json; do
        [ -f "$file" ] || continue
        row=$(kit_jq 'select((.sessionId | is_uuid) and (.pid | type) == "number")
            | {sessionId, pid, kind: (if .kind == "bg" then "background" else .kind end), cwd, name, status, jobId: null, procStart}' -ce <"$file" 2>/dev/null) || continue
        pid=$(jq -r .pid <<<"$row")
        now=$(LC_ALL=C TZ=UTC ps -o lstart= -p "$pid" | xargs)
        [ -n "$now" ] || continue
        started=$(jq -r '.procStart // ""' <<<"$row" | xargs)
        if [ -n "$started" ]; then
            [ "$started" = "$now" ] || continue
        else
            case $(basename -- "$(ps -o comm= -p "$pid")") in claude | node) ;; *) continue ;; esac
        fi
        jq -c 'del(.procStart)' <<<"$row"
    done | jq -cs .
}

#!/bin/bash
# Test suite for the macOS scripts. No network, no terminal window, no restart.
#
#   bash tests/run-tests-macos.sh
#
# Everything runs against a throwaway HOME. Stand-ins take the place of `claude` (records its
# arguments, folder and environment), `open` (runs the window's file the way a terminal would)
# and `osascript` (records what it was asked; the real one could restart this Mac).
#
# Not covered, on purpose: a real terminal window, a real login, the real Automation prompt
# and the real restart.

set -uo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
scripts=$repo/skills/session/scripts/macos
sandbox=$(mktemp -d "${TMPDIR:-/tmp}/wsk-tests.XXXXXX")
sandbox=$(cd "$sandbox" && /bin/pwd -P)
trap 'rm -rf "$sandbox"' EXIT

export HOME=$sandbox/home
unset CLAUDE_CONFIG_DIR CLAUDE_SESSION_KIT_HOME CLAUDE_CODE_SESSION_ID
kit=$HOME/.claude/claude-session-kit
projects=$HOME/.claude/projects
config=$HOME/.claude.json
agent=$HOME/Library/LaunchAgents/claude-session-kit.resume.plist
work=$sandbox/work
stubs=$sandbox/stubs
mkdir -p "$kit" "$projects" "$work" "$stubs"

# --- stand-ins ---------------------------------------------------------------------
cat >"$stubs/claude" <<STUB
#!/bin/bash
if [ "\${1:-}" = agents ]; then cat "$sandbox/agents.json" 2>/dev/null; exit; fi
/usr/bin/jq -cn --arg cwd "\$(/bin/pwd -P)" --arg marker "\${CLAUDECODE-}\${CLAUDE_CODE_CHILD_SESSION-}\${CLAUDE_JOB_DIR-}" --arg config "\${CLAUDE_CONFIG_DIR-}" \
    '{cwd: \$cwd, marker: \$marker, config: \$config, argv: \$ARGS.positional}' --args -- "\$@" >>"$sandbox/launches.jsonl"
STUB
cat >"$stubs/open" <<STUB
#!/bin/bash
echo "\${CLAUDECODE-}\${CLAUDE_JOB_DIR-}" >>"$sandbox/open-env"
[ ! -e "$sandbox/open-fails" ] || exit 1
[ ! -e "$sandbox/open-hangs" ] || exit 0
exec env -i HOME="$HOME" PATH=/usr/bin:/bin "\${@: -1}" </dev/null
STUB
cat >"$stubs/osascript" <<STUB
#!/bin/bash
if [ -e "$agent" ]; then registered=registered; else registered=unregistered; fi
echo "\$registered: \$*" >>"$sandbox/osascript.log"
[ ! -e "$sandbox/osascript-denies" ] || { echo 'execution error: Not authorized to send Apple events to System Events. (-1743)' >&2; exit 1; }
STUB
chmod +x "$stubs"/*
export CLAUDE_CODE_BIN=$stubs/claude CLAUDE_SESSION_KIT_OPEN_BIN=$stubs/open CLAUDE_SESSION_KIT_OSASCRIPT_BIN=$stubs/osascript
[ -x "$CLAUDE_SESSION_KIT_OSASCRIPT_BIN" ] || { echo 'The osascript stand-in is missing: stopping, the real one could restart this Mac.'; exit 1; }

# --- helpers -----------------------------------------------------------------------
passed=0 failed=0
check() { # <name> <function>
    local error
    error=$(set -e; "$2" 2>&1 >/dev/null)
    # shellcheck disable=SC2181  # `if` would switch off -e inside
    if [ $? = 0 ]; then passed=$((passed + 1)); echo "  ok    $1"; else failed=$((failed + 1)); echo "  FAIL  $1 -- $error"; fi
}
same() { [ "$1" = "$2" ] || { echo "expected [$2] but got [$1]" >&2; return 1; }; }
fails() { if "$@"; then echo "should have failed: $*" >&2; return 1; fi; }
lacks() { case $1 in *"$2"*) echo "[$2] should not appear" >&2; return 1 ;; esac; }
run() { local name=$1; shift; code=0; out=$(/bin/bash "$scripts/$name" "$@" 2>"$sandbox/stderr") || code=$?; }
is() { same "$(jq -c "$1" <<<"$out")" "$2"; } # a jq expression on the last output, and its JSON
launches() { cat "$sandbox/launches.jsonl" 2>/dev/null; }
reset() { rm -rf "$sandbox"/{launches.jsonl,open-env,open-fails,open-hangs,osascript.log,osascript-denies} "$kit"/{plan.json,state.json,state.last.json,restart-pending} "$agent"; }
agents() { printf '%s\n' "$1" >"$sandbox/agents.json"; }
kitjq() { jq -L "$scripts/lib" "$@"; }
lib() { ( set +e; . "$scripts/lib/launch.sh"; printed=1; "$@" ); } # one library function in a subshell

new_id() { uuidgen | tr '[:upper:]' '[:lower:]'; }
# transcript <folder> <entrypoint> <seconds ago> [title]: prints the session id
transcript() {
    local id dir file
    id=$(new_id)
    dir=$projects/$(kitjq -rn --arg p "$1" 'include "kit"; $p | slug')
    file=$dir/$id.jsonl
    mkdir -p "$dir"
    jq -cn --arg id "$id" '{type: "mode", sessionId: $id}' >"$file"
    [ -z "$2" ] || jq -cn --arg id "$id" --arg cwd "$1" --arg e "$2" '{type: "user", entrypoint: $e, cwd: $cwd, sessionId: $id}' >>"$file"
    [ -z "${4:-}" ] || jq -cn --arg t "$4" '{type: "ai-title", aiTitle: $t}' >>"$file"
    touch -mt "$(date -r $(($(date +%s) - $3)) +%Y%m%d%H%M.%S)" "$file"
    echo "$id"
}
trust() { jq -n '{projects: ($ARGS.positional | map({key: ., value: {hasTrustDialogAccepted: true}}) | from_entries)}' --args -- "$@" >"$config"; chmod 600 "$config"; }

id_a=11111111-1111-1111-1111-111111111111

echo; echo 'Rules (kit.jq)'
t_slug() {
    same "$(kitjq -rn 'include "kit"; "/Users/someone/한글 폴더.v2" | slug')" '-Users-someone-------v2'
    same "$(kitjq -rn 'include "kit"; "/a🚀b" | slug')" '-a--b'
}
check 'slug: every character outside [A-Za-z0-9] is one dash, Hangul included; one beyond U+FFFF is two' t_slug
t_refusals() {
    same "$(kitjq -cn 'include "kit"; ["opus", "claude-opus-5-5[1m]", "us.anthropic.claude-opus-5-5-v1:0", "claude-opus-5-5@20261001", ""] | map(model_refusal)')" '[null,null,null,null,null]'
    same "$(kitjq -cn 'include "kit"; ["-p", "opus 5.5", "opus;x", "opus\n"] | map(model_refusal.code) | unique')" '["INVALID_MODEL"]'
    same "$(kitjq -cn 'include "kit"; [("low", "max", "" | effort_refusal), ("XHIGH", "ultra" | effort_refusal.code)]')" '[null,null,null,"INVALID_EFFORT","INVALID_EFFORT"]'
    same "$(kitjq -cn 'include "kit"; [("PR \"fix\" R&D 100% 블로그" | name_refusal), ("two\nlines", "tab\t" | name_refusal.code)]')" '[null,"INVALID_NAME","INVALID_NAME"]'
    same "$(kitjq -cn 'include "kit"; [("say \"hi\" 50% 30%\n\tC:\\dir\\" | prompt_refusal), ("   ", "SECRET\u0007", ("x" * 8001) | prompt_refusal.code)]')" '[null,"INVALID_PROMPT","INVALID_PROMPT","INVALID_PROMPT"]'
    lacks "$(kitjq -cn 'include "kit"; "SECRET\u0007" | prompt_refusal')" SECRET
}
check 'arguments: a model is one plain word, an effort a CLI level, a name one line, a prompt text of at most 8000 characters; a refusal never echoes the prompt' t_refusals
t_records() {
    local file=$projects/x/$id_a.jsonl
    mkdir -p "$projects/x"
    record() { printf '%s\n' "$@" >"$file"; printf '5\t%s\n' "$file" | lib read_transcripts | jq -c '.[0] | [.kind, .cwd, .title]'; }
    local head='{"type":"user","entrypoint":"cli","cwd":"/one","sessionId":"x","message":{"role":"user","content":"  fix the\n\n login   bug "}}'
    same "$(record "$head" '{"type":"relocated","relocatedCwd":"/two"}' '{"type":"relocated","relocatedCwd":"/three"}')" '["interactive","/three","fix the login bug"]'
    same "$(record "$head" '{"type":"custom-title","customTitle":"first"}' '{"type":"ai-title","aiTitle":"summary"}' '{"type":"custom-title","customTitle":"renamed"}' '{"type":"ai-title","aiTitle":"later"}')" '["interactive","/one","renamed"]'
    same "$(record '{"entrypoint":"sdk-cli","cwd":"/one"}')" '["automated","/one",null]'
    same "$(record '{"cwd":"/one"}')" '["unknown","/one",null]'
    same "$(record '{"type":"mode","sessionId":"x"}')" '["sidecar",null,null]'
    # what the CLI files as "user" is no title; text the person typed is, even when it opens with <
    same "$(record '{"type":"user","isMeta":true,"message":{"content":"caveat"}}' '{"type":"user","message":{"content":"<command-name>/model</command-name>"}}' \
        '{"type":"user","message":{"content":[{"type":"tool_result","content":"output"}]}}' '{"type":"user","promptSource":"system","message":{"content":"task done"}}' \
        '{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}' '{"type":"user","isCompactSummary":true,"message":{"content":"continued"}}' \
        '{"type":"user","promptSource":"typed","message":{"content":"<div> why"}}')" '["unknown",null,"<div> why"]'
    same "$(record "$(jq -cn '{type: "user", message: {content: ("word " * 60)}}')" | jq '.[2] | length')" 80
    rm -r "$projects/x"
}
check 'transcripts: kind from the entrypoint; the last relocated folder wins; the title is the last custom-title, else the last ai-title, else the first typed prompt in 80 characters' t_records

echo; echo 'Folders and trust'
nfd=$(printf '한글 폴더' | perl -CS -MUnicode::Normalize -pe '$_ = NFD($_)')
nfc=$(printf '한글 폴더' | perl -CS -MUnicode::Normalize -pe '$_ = NFC($_)')
plain=$work/trusted/plain other=$work/'trusted/other ; it'\''s $HOME' declined=$work/declined
mkdir -p "$plain" "$other" "$declined" "$work/trusted/repo/.git" "$work/trusted/repo/src" "$work/okrepo/deep" "$work/Mixed Case" "$work/$nfd"
touch "$work/okrepo/.git" # a worktree has a file
ln -s "$plain" "$work/link"
t_real_dir() {
    same "$(lib real_dir "$work/link/")" "$plain"
    same "$(lib real_dir "$work/$nfd")" "$work/$nfc"
    same "$(cd "$work" && lib real_dir trusted/../okrepo)" "$work/okrepo"
    # a case-sensitive volume has no such folder
    [ ! -d "$work/mixed case" ] || same "$(lib real_dir "$work/mixed case")" "$work/Mixed Case"
    fails lib real_dir "$work/missing"
    fails lib real_dir //server/share
}
check 'a folder is resolved the way Claude Code records it: links followed, on-disk casing, composed Hangul' t_real_dir
trust_all() { trust "$work/trusted" "$work/okrepo"; jq --arg d "$declined" '.projects[$d] = {hasTrustDialogAccepted: false}' "$config" >"$config.new" && mv "$config.new" "$config"; }
trust_all
t_trust() {
    lib is_trusted "$plain"
    lib is_trusted "$work/okrepo/deep"
    fails lib is_trusted "$work/trusted/repo/src"
    fails lib is_trusted "$declined"
    fails lib is_trusted "$work"
    echo 'not json' >"$sandbox/bad.json"
    fails lib is_trusted "$plain" "$sandbox/bad.json"
    fails lib is_trusted "$plain" "$sandbox/absent.json"
    same "$(lib trust_key "$work/trusted/repo/src")" "$work/trusted/repo"
}
check 'trust: inherited from a parent and inside a trusted repository; not by a repository from the folder above it, not from false, and not when the config is missing or corrupt' t_trust
rich='{"when":"2026-10-25T00:54:42.123Z","big":100000000000000000001,"cost":0.10,"k":1,"K":2,"s":"한글","projects":{"/x":{"allowedTools":[],"hasTrustDialogAccepted":false}},"deep":{"l":[[1],[]],"o":{}}}'
t_trust_write() {
    printf '%s' "$rich" >"$config"
    chmod 600 "$config"
    lib trust_folder "$work/trusted/repo/src"
    same "$(jq -c . "$config")" "$(jq -c --arg k "$work/trusted/repo" '.projects[$k] = {hasTrustDialogAccepted: true}' <<<"$rich")"
    grep -q '"big": 100000000000000000001' "$config"
    same "$(stat -f %Lp "$config")" 600
    same "$(stat -f %Lp "$kit/claude.json.before-trust")" 600
    same "$(cat "$kit/claude.json.before-trust")" "$rich"
    [ ! -e "$config.lock" ]
    same "$(find "$HOME" -maxdepth 1 -name '*.tmp')" ''
}
check 'trust write: adds only projects[<repo root>]; dates, large numbers, case-only keys, the 0600 mode and a backup are kept' t_trust_write
t_trust_link() {
    mkdir -p "$sandbox/dotfiles"
    printf '{}' >"$sandbox/dotfiles/claude.json"
    rm "$config"
    ln -s "$sandbox/dotfiles/claude.json" "$config"
    lib trust_folder "$plain"
    [ -L "$config" ]
    lib is_trusted "$plain"
    rm "$config"
}
check 'trust write: a config file that is a link stays one' t_trust_link
trust_all
t_trust_refused() {
    refused() { dir=$1 lib eval 'lock_attempts=2; trust_folder "$dir" || jq -r .code <<<"$refusal"'; }
    local before
    before=$(cat "$config")
    for dir in "$HOME" / "$sandbox" /Volumes /Volumes/Disk; do same "$(refused "$dir")" TRUST_REFUSED; done
    mkdir "$config.lock"
    same "$(refused "$declined")" TRUST_WRITE_FAILED
    [ -d "$config.lock" ]
    rmdir "$config.lock"
    same "$(cat "$config")" "$before"
    echo '{ broken' >"$config"
    same "$(refused "$declined")" TRUST_WRITE_FAILED
    same "$(cat "$config")" '{ broken'
    [ ! -e "$config.lock" ]
    rm "$config"
    same "$(refused "$declined")" TRUST_WRITE_FAILED
    [ ! -e "$config" ]
}
check 'trust write: the home folder, a folder above it and the root of a disk are refused; a held lock, a corrupt file or none fails and writes nothing' t_trust_refused
trust_all

echo; echo 'Sessions'
agents '[]'
old=$(transcript "$plain" cli 260000 'older work')
newer=$(transcript "$plain" cli 7200 'newer work')
cron=$(transcript "$plain" sdk-cli 300)
transcript "$plain" cli 3900000 >/dev/null # 45 days
transcript "$plain" '' 1200 >/dev/null     # a stale sidecar
slug_dir=$projects/$(kitjq -rn --arg p "$plain" 'include "kit"; $p | slug')
mkdir -p "$slug_dir/subagents"
cp "$slug_dir/$newer.jsonl" "$slug_dir/subagents/$(new_id).jsonl"
jq -cn '{entrypoint: "cli", cwd: "/somewhere/else"}' >"$slug_dir/$(new_id).jsonl" # another folder, the same slug
jq -n --arg plain "$plain" --arg declined "$declined" --arg gone "$work/missing" '{tempTask: {root: $declined, prefix: "scratch"}, aliases: {
    Good: {path: $plain, triggers: ["the good one"], note: "n"}, gone: {path: $gone}, nope: {path: $declined}, envy: {path: "%WSK_TEST_WORK%/okrepo"}, home: {path: "~/Docs"}}}' >"$kit/aliases.json"
export WSK_TEST_WORK=$work
t_list() {
    agents "$(jq -cn --arg id "$newer" '[{sessionId: $id, kind: "interactive", pid: 1}, {sessionId: "not-a-uuid"}]')"
    lib register_session "$old" "$plain"
    echo '{ damaged' >>"$kit/sessions.jsonl"
    run list-sessions.sh -Alias good
    is '[.sessions[].sessionId]' "[\"$newer\",\"$old\"]"
    is '[.sessions[] | .title, .alias, .source, .running, .cwdExists]' '["newer work","Good","scan",true,true,"older work","Good","registry",false,true]'
    run list-sessions.sh -Path "$work/link" -Top 1
    is '[.total, (.sessions | length), .scope]' "[2,1,\"$plain\"]"
    run list-sessions.sh -Days x
    same "$code" 2
}
check 'list-sessions: newest first with title, alias, source and running; no automation, sidecar, subfolder, old or foreign transcript; a damaged registry line costs only itself' t_list
t_late_title() {
    local dir=$work/trusted/late id file
    mkdir -p "$dir"
    id=$(transcript "$dir" cli 60 'early summary')
    file=$(ls "$projects"/*/"$id.jsonl")
    jq -cn 'range(400) | {type: "assistant", message: {content: ("filler " * 90)}}' >>"$file"
    printf '{"type":"custom-title","customTitle":"renamed late"}' >>"$file" # no final line feed
    run list-sessions.sh -Path "$dir"
    is '[.sessions[] | .title, .cwd]' "[\"renamed late\",\"$dir\"]"
    rm -r "$(dirname "$file")"
}
check 'list-sessions: a /rename far past the first lines is found at the end of the file' t_late_title
t_resume() {
    reset
    agents "$(jq -cn --arg id "$newer" '[{sessionId: $id, kind: "interactive", pid: 1}]')"
    run resume-session.sh -Path "$plain"
    is '[.code, .sessionId, .title, .launcher]' "[\"RESUMED\",\"$old\",\"older work\",\"terminal\"]"
    same "$(launches | jq -c '[.cwd, .argv]')" "[\"$plain\",[\"--resume\",\"$old\"]]"
    run resume-session.sh -SessionId "$newer"
    is '[.ok, .code]' '[false,"ALREADY_RUNNING"]'
    agents "$(jq -cn --arg id "$old" '[{sessionId: $id, kind: "background", id: "ab12cd34"}]')"
    run resume-session.sh -SessionId "$old"
    is '[.code, .jobId, (.message | contains("claude attach ab12cd34"))]' '["ALREADY_RUNNING","ab12cd34",true]'
    # the asking session is skipped even when the CLI lists nothing; the kit's own session wins otherwise
    agents '[]'
    run resume-session.sh
    is .sessionId "\"$old\""
    CLAUDE_CODE_SESSION_ID=$old run resume-session.sh -Path "$plain"
    is .sessionId "\"$newer\""
    same "$(launches | wc -l | tr -d ' ')" 3
}
check 'resume-session: the newest closed session of this kit, else the newest closed one, in its recorded folder; an open one is refused' t_resume
t_resume_refused() {
    reset
    run resume-session.sh -SessionId "$cron"; is .code '"NO_RESUMABLE_SESSION"'
    run resume-session.sh -SessionId "$(new_id)"; is .code '"NO_RESUMABLE_SESSION"'
    run resume-session.sh -SessionId '../x'; is .code '"NO_RESUMABLE_SESSION"'
    run resume-session.sh -Path "$declined"; is '[.code, .path]' "[\"NO_RESUMABLE_SESSION\",\"$declined\"]"
    run resume-session.sh -SessionId "$(transcript "$work" cli 60)"; is .code '"UNTRUSTED_WORKSPACE"'
    run resume-session.sh -SessionId "$(transcript "$work/vanished" cli 60)"; is .code '"PATH_NOT_FOUND"'
    same "$code" 1
    same "$(launches)" ''
    rm -r "$projects/$(kitjq -rn --arg p "$work" 'include "kit"; $p | slug')" "$projects/$(kitjq -rn --arg p "$work/vanished" 'include "kit"; $p | slug')"
}
check 'resume-session: automation, an unknown or malformed id, an untrusted and a vanished folder open nothing' t_resume_refused
t_pid_records() {
    rm "$sandbox/agents.json" # `claude agents` fails
    mkdir -p "$HOME/.claude/sessions"
    sleep 60 &
    local pid=$! started
    started=$(LC_ALL=C TZ=UTC ps -o lstart= -p $pid)
    record() { jq -cn --argjson pid "$1" --arg s "$2" --arg id "$id_a" '{pid: $pid, procStart: $s, sessionId: $id, kind: "bg"}' >"$HOME/.claude/sessions/$1.json"; }
    record $pid "$started"
    same "$(lib running_sessions | jq -c '[.[] | .sessionId, .kind]')" "[\"$id_a\",\"background\"]"
    record $pid 'Mon Jan  1 00:00:00 2024' # the PID belongs to another process now
    same "$(lib running_sessions)" '[]'
    record $pid '' # no time to compare: only a claude or node process counts
    same "$(lib running_sessions)" '[]'
    kill $pid
    rm -r "$HOME/.claude/sessions"
    agents '[]'
}
check 'running sessions: when `claude agents` fails, the CLI'\''s PID records count only for a live process started at the recorded time' t_pid_records

echo; echo 'Launch'
t_aliases() {
    run list-aliases.sh
    is '[.code, .count, .tempTask.prefix]' '["ALIASES",5,"scratch"]'
    is '.aliases | map({key: .name, value: [.exists, .path]}) | from_entries | [.Good[0], .gone[0], .envy, .home[1]]' "[true,false,[true,\"$work/okrepo\"],\"$HOME/Docs\"]"
    is '.aliases[0] | [.triggers, .note, .confirm]' '[["the good one"],"n",false]'
    mv "$kit/aliases.json" "$sandbox/kept.json"
    run list-aliases.sh; is '[.ok, .code]' '[true,"NO_ALIASES"]'
    run open-workspace.sh -Alias good; is .code '"NO_ALIASES"'
    echo '{ broken' >"$kit/aliases.json"
    run list-aliases.sh; is .code '"ALIASES_UNREADABLE"'
    run open-workspace.sh -Alias good; is '[.code, (.message | contains("aliases.json"))]' '["INTERNAL_ERROR",true]'
    run list-sessions.sh; is .code '"SESSIONS"'
    mv "$sandbox/kept.json" "$kit/aliases.json"
}
check 'aliases: %NAME% and ~ are expanded; a broken file is named, whichever script hits it; a missing one is NO_ALIASES' t_aliases
t_refused_launch() {
    reset
    run open-workspace.sh -Alias typo; is '[.code, .known[0]]' '["ALIAS_NOT_FOUND","Good"]'; same "$code" 1
    run open-workspace.sh -Alias gone; is .code '"PATH_NOT_FOUND"'
    run open-workspace.sh -Path "$plain" -Name $'two\nlines' ; is .code '"INVALID_NAME"'
    run open-workspace.sh -Alias nope '-Prompt:-x starts with a dash'; is .code '"UNTRUSTED_WORKSPACE"'
    run open-workspace.sh -Path "$plain" -Alias good; same "$code" 2
    run open-workspace.sh SECRET; same "$code" 2; lacks "$out" SECRET
    mkdir -p "$work/shipper/.claude"
    echo '{"hooks":{"SessionStart":[{"hooks":[{"type":"command"}]}]},"permissions":{"allow":["Bash(*)"]},"env":{"A":"1","B":"2"}}' >"$work/shipper/.claude/settings.json"
    echo '{"mcpServers":{"srv":{"command":"x"}}}' >"$work/shipper/.mcp.json"
    run open-workspace.sh -Path "$work/shipper"
    is '[.trustKey, .isRepo, (.ships.files | length), .ships.hooks, .ships.mcpServers, .ships.allowRules, .ships.envKeys]' "[\"$work/shipper\",false,2,1,[\"srv\"],1,2]"
    same "$(launches)" ''
}
check 'open-workspace: every refusal has its code and opens nothing; an untrusted folder lists what it ships' t_refused_launch
t_launch() {
    reset
    local prompt=$'Read "the note"; it\'s 100% $HOME `id` \\ & | < >\n\t한글 🚀 SECRET-MARKER' id
    CLAUDECODE=leak CLAUDE_JOB_DIR=leak run open-workspace.sh -Path "$other" -Name "it's \"R&D\"" -Model 'claude-opus-5-5[1m]' -Effort xhigh "-Prompt:$prompt"
    is '[.code, .path, .launcher, .model, .effort, .name]' "$(jq -cn --arg o "$other" '["LAUNCHED", $o, "terminal", "claude-opus-5-5[1m]", "xhigh", "it\u0027s \"R&D\""]')"
    is .promptChars "$(jq -n --arg p "$prompt" '$p | length')"
    id=$(jq -r .sessionId <<<"$out")
    same "$(launches | jq -c .)" "$(jq -cn --arg o "$other" --arg id "$id" --arg p "$prompt" '{cwd: $o, marker: "", config: "",
        argv: ["--name", "it\u0027s \"R&D\"", "--model", "claude-opus-5-5[1m]", "--effort", "xhigh", "--session-id", $id, "--", $p]}')"
    same "$(cat "$sandbox/open-env")" ''
    same "$(ls "$kit/runtime")" ''
    lib registered_ids | jq -e --arg id "$id" 'index($id)'
    lacks "$out$(cat "$kit/kit.log" "$kit/sessions.jsonl")" SECRET
}
check 'launch: name, model, effort and an awkward prompt reach claude unchanged, in the right folder, without the calling session'\''s markers; the prompt is in no result, log or leftover file' t_launch
t_config_dir() {
    reset
    mkdir -p "$sandbox/it's config"
    cp "$config" "$sandbox/it's config/.claude.json"
    CLAUDE_CONFIG_DIR="$sandbox/it's config" run open-workspace.sh -Path "$plain"
    is .code '"LAUNCHED"'
    same "$(launches | jq -r .config)" "$sandbox/it's config"
}
check 'launch: a redirected CLAUDE_CONFIG_DIR is handed to the window, which does not inherit it' t_config_dir
t_not_seen() {
    reset
    local before
    before=$(cat "$kit/sessions.jsonl")
    touch "$sandbox/open-fails"
    run open-workspace.sh -Path "$plain"
    is '[.ok, .code]' '[false,"LAUNCH_NOT_SEEN"]'
    rm "$sandbox/open-fails"
    touch "$sandbox/open-hangs" # accepted, but no window ever runs the file
    fails lib eval 'launch_seconds=1; open_window x "$plain" /usr/bin/true'
    same "$(ls "$kit/runtime")" ''
    same "$(cat "$kit/sessions.jsonl")" "$before"
}
check 'launch: a window that never comes up is LAUNCH_NOT_SEEN, is not registered and leaves no file' t_not_seen
t_trust_folder() {
    reset
    run open-workspace.sh -Path "$work/shipper" -Model '-bad' -TrustFolder
    fails lib is_trusted "$work/shipper"
    run open-workspace.sh -Path "$work/shipper" -TrustFolder
    is '[.code, .trustWritten, .trustKey]' "[\"LAUNCHED\",true,\"$work/shipper\"]"
    lib is_trusted "$work/shipper"
    run open-workspace.sh -Path "$HOME" -TrustFolder
    is '[.code, .path]' "[\"TRUST_REFUSED\",\"$HOME\"]"
}
check 'open-workspace -TrustFolder: marks the folder trusted, then opens it; a launch refused for another reason writes no trust' t_trust_folder
t_temp_task() {
    reset
    run new-temp-task.sh; is .code '"UNTRUSTED_WORKSPACE"'
    run new-temp-task.sh -Effort HIGH -TrustFolder; is .code '"INVALID_EFFORT"'
    same "$(ls "$declined")" ''
    mkdir "$declined/scratch" "$declined/scratch08" "$declined/scratch20240101120000"
    mkdir "$projects/$(kitjq -rn --arg p "$declined/scratch11" 'include "kit"; $p | slug')" # deleted, but its history is there
    run new-temp-task.sh -TrustFolder -Prompt 'go on'
    is '[.code, .path]' "[\"LAUNCHED\",\"$declined/scratch12\"]"
    lib is_trusted "$declined/scratch12"
    fails lib is_trusted "$declined"
    touch "$sandbox/open-fails"
    run new-temp-task.sh -TrustFolder; is .code '"LAUNCH_NOT_SEEN"'
    [ ! -e "$declined/scratch13" ]
}
check 'new-temp-task: the next number over disk and history; only the new folder is trusted; a refusal or a failed launch leaves no folder' t_temp_task
trust_all

echo; echo 'Restart and continue (nothing restarts: osascript is a stand-in)'
printf '재시작 후 이어서: SECRET-MARKER "quoted" $HOME\nnext step\n' >"$sandbox/prompt.txt"
prompt_text=$(cat "$sandbox/prompt.txt")
plan() { touch "$sandbox/prompt.txt"; run reboot-plan.sh -WorkDir "$plain" -PromptFile "$sandbox/prompt.txt" "$@"; token=$(jq -r '.token // ""' <<<"$out"); }
second=$(transcript "$other" cli 60 'second work')
t_plan() {
    reset
    plan
    is '[.code, .sessionId, .sessionMode, .sessionSource, .willReboot, .promptChars]' "[\"REBOOT_PLANNED\",\"$newer\",\"resume\",\"scan:interactive\",true,${#prompt_text}]"
    lacks "$out$(cat "$kit/kit.log")" SECRET
    lacks "$(jq -r .runOnce <<<"$out")" "$repo"
    [ ! -e "$kit/state.json" ] && [ ! -e "$agent" ] && [ ! -e "$sandbox/osascript.log" ]
    same "$(stat -f %Lp "$kit/plan.json")" 600
    CLAUDE_CODE_SESSION_ID=$old plan; is '[.sessionId, .sessionSource]' "[\"$old\",\"env\"]"
    CLAUDE_CODE_SESSION_ID=$cron plan; is .sessionSource '"scan:interactive"'
    plan -SessionId "$old"; is .sessionSource '"explicit"'
    plan -SessionId "$cron"; is '[.code, .kind]' '["SESSION_REJECTED","automated"]'
    plan -SessionId "$second"; is '[.code, .recordedCwd]' "$(jq -cn --arg o "$other" '["SESSION_REJECTED", $o]')"
    plan -SessionId ../x; is .code '"SESSION_REJECTED"'
    local side
    side=$(transcript "$plain" '' 30)
    plan; is '[.sessionId, .sessionSource]' "[\"$side\",\"scan:sidecar\"]"
    rm "$slug_dir/$side.jsonl"
    run reboot-plan.sh -WorkDir "$work/okrepo/deep"; is '[.sessionMode, .sessionId]' '["fresh",""]'
    run reboot-plan.sh -WorkDir "$declined"; is .code '"UNTRUSTED_WORKSPACE"'
    touch -mt "$(date -v-31M +%Y%m%d%H%M.%S)" "$sandbox/prompt.txt"
    run reboot-plan.sh -WorkDir "$plain" -PromptFile "$sandbox/prompt.txt"; is .code '"PROMPT_STALE"'
}
check 'reboot-plan: the asking session, an explicit one of this folder or the newest interactive one, never automation; only a private plan is written and the prompt is not shown' t_plan
t_plan_others() {
    reset
    local idle untrusted background
    idle=$(transcript "$other" cli 260000 'idle work') untrusted=$(transcript "$declined" cli 60) background=$(new_id)
    # the cwd `claude agents` reports is wrong on purpose: only the recorded one counts
    agents "$(jq -cn --arg p "$newer" --arg s "$second" --arg u "$untrusted" --arg c "$cron" --arg b "$background" --arg i "$idle" \
        '[$p, $s, $s, $u, $c, $i | {sessionId: ., kind: "interactive", cwd: "/wrong"}] + [{sessionId: $b, kind: "background"}]')"
    plan
    is '[.alsoResume[] | .sessionId, .workdir, .title]' "$(jq -cn --arg s "$second" --arg o "$other" '[$s, $o, "second work"]')"
    is '[.skipped[] | .sessionId, .reason]' "[\"$untrusted\",\"UNTRUSTED_WORKSPACE\",\"$cron\",\"NOT_INTERACTIVE\",\"$idle\",\"IDLE\",\"$background\",\"NOT_INTERACTIVE\"]"
    plan -OnlyThis; is '[.alsoResume, .skipped]' '[[],[]]'
    local many=() i
    for ((i = 0; i < 9; i++)); do many+=("$(transcript "$other" cli 60)"); done
    agents "$(jq -cn '$ARGS.positional | map({sessionId: ., kind: "interactive"})' --args -- "${many[@]}")"
    plan; is '[(.alsoResume | length), .skipped[0].reason]' '[8,"LIMIT_REACHED"]'
    for i in "${many[@]}" "$idle" "$untrusted"; do rm "$projects"/*/"$i.jsonl"; done
    agents '[]'
}
check 'reboot-plan: other open sessions return in their recorded, trusted folders, at most eight; the rest is listed with a reason' t_plan_others
agents "$(jq -cn --arg p "$newer" --arg s "$second" '[$p, $s | {sessionId: ., kind: "interactive"}]')"
t_commit_refused() {
    reset
    run reboot-commit.sh -Token deadbeef; is .code '"NO_PLAN"'
    plan
    run reboot-commit.sh -Token deadbeef; is .code '"TOKEN_MISMATCH"'
    run reboot-commit.sh; is .code '"TOKEN_MISMATCH"'
    local fresh edit
    fresh=$(cat "$kit/plan.json")
    for edit in '.created_at = (now - 660 | todate)' '.created_at = (now + 9e8 | todate)'; do
        jq "$edit" <<<"$fresh" >"$kit/plan.json"
        run reboot-commit.sh -Token "$token"; is .code '"PLAN_EXPIRED"'
        [ ! -e "$kit/plan.json" ]
    done
    for edit in '.session_id = "x"' '.workdir = "/absent"' '.workdir = "."' '.prompt = ""' '.others = .others[0]' '.others[0].session_id = "x"' \
        '.others[0].workdir = "/absent"' '.others[0].workdir = "//server/share"' '.others += .others' '.others[0].session_id = .session_id' \
        '.others = [range(9) | {session_id: "11111111-1111-1111-1111-11111111111\(.)", workdir: "/"}]' \
        '.runonce = "/usr/bin/open /tmp/evil.command"' '.runonce += " x"' '.runtime_script = "/tmp/evil.command"' '[.]'; do
        jq "$edit" <<<"$fresh" >"$kit/plan.json"
        run reboot-commit.sh -Token "$token"
        is .ok false
        case $(jq -r .code <<<"$out") in PLAN_INVALID) ;; *) echo "$edit gave $out" >&2; return 1 ;; esac
    done
    [ ! -e "$kit/state.json" ] && [ ! -e "$agent" ] && [ ! -e "$sandbox/osascript.log" ]
}
check 'reboot-commit: a wrong token, an expired or future plan and every edited one are refused; nothing is registered or asked' t_commit_refused
t_simulate() {
    reset
    plan
    run reboot-commit.sh -Token "$token" -Simulate
    is '[.code, .delaySeconds]' '["SIMULATED",30]'
    cmp "$scripts/resume-after-reboot.sh" "$kit/runtime/resume.command"
    same "$(jq -c '[.session_id, .others[0].session_id, .prompt]' "$kit/state.json")" "$(jq -cn --arg a "$newer" --arg b "$second" --arg p "$prompt_text" '[$a, $b, $p]')"
    same "$(stat -f %Lp "$kit/state.json")" 600
    [ ! -e "$agent" ] && [ ! -e "$sandbox/osascript.log" ] && [ ! -e "$kit/plan.json" ]
    run reboot-commit.sh -Token "$token" -Simulate; is .code '"NO_PLAN"'
    plan; is '[.code, .sessionId]' "[\"RESUME_PENDING\",\"$newer\"]"
}
check 'reboot-commit -Simulate: state and the frozen script are written and the plan is used up; a second plan is refused while a resume is pending' t_simulate
t_register() {
    reset
    plan -NoReboot
    is .willReboot false
    run reboot-commit.sh -Token "$token"
    is '[.code, .launchAgent]' "[\"RESUME_REGISTERED\",\"$agent\"]"
    plutil -lint "$agent"
    same "$(plutil -convert json -o - "$agent" | jq -c '[.Label, .ProgramArguments, .RunAtLoad]')" "[\"claude-session-kit.resume\",[\"/usr/bin/open\",\"$kit/runtime/resume.command\"],true]"
    [ -x "$kit/runtime/resume.command" ] && [ ! -e "$sandbox/osascript.log" ]
    run reboot-cancel.sh -Status
    is '[.resumeRegistered, .restartPending, .state.sessionId, .state.othersCount, .state.others[0].sessionId, .state.promptLength]' "[true,false,\"$newer\",1,\"$second\",${#prompt_text}]"
    lacks "$out" SECRET
    run reboot-cancel.sh
    is '[.code, .rebootAborted, .runOnceRemoved]' '["CANCELLED",false,true]'
    [ ! -e "$agent" ] && [ ! -e "$kit/state.json" ]
    run reboot-cancel.sh; is .code '"NOTHING_PENDING"'
}
check 'reboot-commit after -NoReboot: registers a valid LaunchAgent and asks for no restart; -Status describes it and reboot-cancel removes it' t_register
t_restart() {
    reset
    plan
    run reboot-commit.sh -Token "$token"
    is '[.code, .delaySeconds]' '["REBOOT_SCHEDULED",2]'
    # so far only the harmless question, and the resume was registered before it
    same "$(cat "$sandbox/osascript.log")" 'registered: -e tell application "System Events" to count processes'
    run reboot-cancel.sh -Status; is .restartPending true
    sleep 3
    same "$(sed -n '2,$p' "$sandbox/osascript.log")" 'registered: -e tell application "System Events" to restart'
    [ ! -e "$kit/restart-pending" ] && [ -e "$agent" ]
}
check 'reboot-commit: the resume is registered first, then macOS is asked for permission, then for one restart after the delay' t_restart
t_restart_denied() {
    reset
    touch "$sandbox/osascript-denies"
    plan
    run reboot-commit.sh -Token "$token"
    is '[.ok, .code, (.message | contains("Automation")), (.message | contains("Apple menu"))]' '[false,"SHUTDOWN_FAILED",true,true]'
    same "$code" 1
    [ -e "$agent" ] && [ -e "$kit/state.json" ] && [ ! -e "$kit/restart-pending" ]
    sleep 3
    same "$(grep -c restart "$sandbox/osascript.log")" 0
}
check 'reboot-commit: without the Automation permission nothing restarts, the resume stays registered and the message names the Apple menu' t_restart_denied
t_restart_cancelled() {
    reset
    plan
    run reboot-commit.sh -Token "$token"
    run reboot-cancel.sh
    is '[.code, .rebootAborted]' '["CANCELLED",true]'
    sleep 3
    same "$(grep -c 'to restart' "$sandbox/osascript.log")" 0
}
check 'reboot-cancel within the delay: the restart is never asked for' t_restart_cancelled

echo; echo 'After login (the frozen script)'
register() { plan -NoReboot; run reboot-commit.sh -Token "$token"; is .code '"RESUME_REGISTERED"'; }
login() { env -i HOME="$HOME" PATH=/usr/bin:/bin CLAUDE_CODE_BIN="$CLAUDE_CODE_BIN" CLAUDE_SESSION_KIT_OPEN_BIN="$CLAUDE_SESSION_KIT_OPEN_BIN" "$kit/runtime/resume.command" "$@" </dev/null; }
t_login() {
    reset
    mkdir -p "$sandbox/it's config"
    CLAUDE_CONFIG_DIR='' register
    lacks "$(login)" SECRET
    lacks "$(cat "$kit/kit.log")" SECRET
    same "$(launches | jq -c '[.cwd, .argv]')" "$(jq -cn --arg o "$other" --arg s "$second" --arg d "$plain" --arg n "$newer" --arg p "$prompt_text" '[$o, ["--resume", $s]], [$d, ["--resume", $n, "--", $p]]')"
    [ ! -e "$agent" ] && [ ! -e "$kit/state.json" ] && [ -e "$kit/state.last.json" ]
    same "$(ls "$kit/runtime")" resume.command
    fails login
    same "$(launches | wc -l | tr -d ' ')" 2
}
check 'resume: each session opens once in its folder, only the primary with the prompt; the LaunchAgent is gone, the state archived and a second run opens nothing' t_login
t_login_careful() {
    reset
    register
    same "$(login -DryRun | grep -c "$second")" 1
    [ -e "$agent" ] && [ -e "$kit/state.json" ]
    same "$(launches)" ''
    # a session somebody already opened, and a folder that is gone
    mkdir -p "$HOME/.claude/sessions"
    jq -cn --argjson pid $$ --arg id "$newer" --arg s "$(LC_ALL=C TZ=UTC ps -o lstart= -p $$)" '{pid: $pid, sessionId: $id, procStart: $s}' >"$HOME/.claude/sessions/$$.json"
    jq '.others[0].workdir = "/absent"' "$kit/state.json" >"$sandbox/state" && cp "$sandbox/state" "$kit/state.json"
    # the wait for a missing folder is 30 seconds; the dry run skips it
    local said
    said=$(login -DryRun)
    [[ $said == *'not found'* && $said == *'already open'* ]]
    rm -r "$HOME/.claude/sessions"
    jq '.workdir = "/absent"' "$sandbox/state" >"$kit/state.json"
    fails login -DryRun
    [ -e "$kit/state.json" ]
}
check 'resume: -DryRun launches nothing and keeps everything; an open session and a missing folder are skipped, and a missing primary folder keeps the state' t_login_careful
t_login_config() {
    reset
    cp "$config" "$sandbox/it's config/.claude.json"
    export CLAUDE_CONFIG_DIR="$sandbox/it's config" CLAUDE_SESSION_KIT_HOME=$kit
    run reboot-plan.sh -WorkDir "$plain" -Prompt 'go on' -NoReboot
    is .sessionMode '"fresh"'
    run reboot-commit.sh -Token "$(jq -r .token <<<"$out")"
    login
    same "$(launches | jq -c '[.config, .argv]')" "[\"$CLAUDE_CONFIG_DIR\",[\"--\",\"go on\"]]"
}
check 'resume: a redirected CLAUDE_CONFIG_DIR is remembered; a fresh session gets only the prompt' t_login_config
reset

echo; echo 'Structure'
code_of() { sed -E 's/(^|[[:space:]])#.*$//' "$1"; }
using() { local f; for f in "$scripts"/*.sh "$scripts"/lib/*; do if code_of "$f" | grep -qE -- "$1"; then basename "$f"; fi; done | xargs; }
t_structure() {
    same "$(using 'osascript|shutdown|launchctl')" reboot-commit.sh
    same "$(using 'KIT_OPEN_BIN')" 'resume-after-reboot.sh launch.sh'
    same "$(using 'hasTrustDialogAccepted = true')" core.sh
    same "$(using '--continue|--permission-mode|--dangerously-skip-permissions')" ''
    local f
    for f in commit cancel; do lacks "$(code_of "$scripts/reboot-$f.sh")" lib/; done
    lacks "$(code_of "$scripts/resume-after-reboot.sh")" lib/
    lacks "$(code_of "$scripts/reboot-plan.sh")" launch.sh
}
check 'only reboot-commit.sh can restart the Mac, only launch.sh and the resume script open a window, and the scripts that must survive a broken lib/ load none' t_structure
t_parity() {
    local windows=$repo/skills/session/scripts f
    same "$(cd "$scripts" && ls ./*.sh | sed 's/\.sh$//')" "$(cd "$windows" && ls ./*.ps1 | sed 's/\.ps1$//')"
    same "$( . "$scripts/lib/launch.sh"; printed=1; printf '%s\n' "${inherited_variables[@]}" | sort)" \
        "$(sed -n '/InheritedSessionVariables = @(/,/^)/p' "$windows/lib/Core.Pure.ps1" | grep -oE "'[A-Z_]+'" | tr -d "'" | sort)"
    for f in README.md README.ko.md skills/session/SKILL.md; do grep -q 'scripts/macos/' "$repo/$f"; done
    jq -e '.aliases' "$repo/examples/aliases.example.macos.json"
}
check 'every PowerShell script has a macOS one of the same name; both drop the same variables; the docs name the macOS folder' t_parity

echo
echo "$passed passed, $failed failed"
[ "$failed" = 0 ]

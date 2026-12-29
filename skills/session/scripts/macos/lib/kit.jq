# kit.jq -- values in, values out. The macOS counterpart of ../../lib/Core.Pure.ps1:
# the same rules, for the files Claude Code writes in the same format on both systems.

def is_uuid: type == "string" and test("\\A[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}\\z");

# The project folder of a path under ~/.claude/projects: every UTF-16 unit outside [A-Za-z0-9]
# is one dash, so a character beyond U+FFFF is two. One way only: never turn a slug back.
def slug:
  explode
  | map(if (. >= 48 and . <= 57) or (. >= 65 and . <= 90) or (. >= 97 and . <= 122) then .
        elif . > 65535 then 45, 45 else 45 end)
  | implode;

# --- folder trust -----------------------------------------------------------------
# Input: ~/.claude.json. True when the folder or a parent of it is marked trusted. $root is
# the folder's git root, or "" outside a repository: the walk stops there, because a
# repository does not inherit trust from the folder above it.
def is_trusted($path; $root):
  .projects as $projects
  | [($path | rtrimstr("/") | split("/")) as $parts
     | range($parts | length; 0; -1) | $parts[:.] | join("/")
     | select($root == "" or . == $root or startswith($root + "/"))]
  | any(.[]; $projects[if . == "" then "/" else . end].hasTrustDialogAccepted? == true);

# Input: a .claude/settings*.json or .mcp.json document. What trusting its folder switches on.
def ships:
  def count_of(f): [f] | length;
  {
    hooks: count_of(.hooks? | objects | .[] | arrays | .[] | objects | .hooks? | arrays | .[]),
    mcpServers: [.mcpServers? | objects | keys_unsorted[]],
    allowRules: count_of(.permissions? | objects | .allow? | arrays | .[]),
    envKeys: count_of(.env? | objects | keys_unsorted[])
  };

# --- what may be passed to claude -------------------------------------------------
# Each is null when the value is fine. The launch file quotes every argument, so the
# characters Windows Terminal would rewrite are no problem here.
def has_control($allowed): explode | any(.[]; (. < 32 or . == 127) and (. as $c | $allowed | index($c) | not));

def name_refusal:
  if has_control([]) then
    {ok: false, code: "INVALID_NAME", name: .,
     message: "A session name cannot hold tabs, line breaks or other control characters. Nothing was opened."}
  else null end;

def model_refusal:
  if . == "" or test("\\A[A-Za-z0-9][A-Za-z0-9._:@/\\[\\]-]*\\z") then null else
    {ok: false, code: "INVALID_MODEL", model: .,
     message: "A model is one word of letters, digits and . _ : @ / [ ] - that does not start with - (an alias such as opus, or a full model id). Nothing was opened."}
  end;

def effort_refusal:
  ["low", "medium", "high", "xhigh", "max"] as $levels
  | if . == "" or IN($levels[]) then null else
    {ok: false, code: "INVALID_EFFORT", effort: ., allowed: $levels,
     message: "An effort level is one of low, medium, high, xhigh, max, in lower case. Nothing was opened."}
  end;

# Never echoes the prompt back.
def prompt_refusal:
  (if . == "" then null
   elif test("\\S") | not then "is blank"
   elif length > 8000 then "is longer than 8000 characters"
   elif has_control([9, 10, 13]) then "holds a control character"
   else null end) as $why
  | if $why == null then null else
    {ok: false, code: "INVALID_PROMPT", promptChars: length,
     message: "The prompt \($why). Nothing was opened. Rephrase it, or put long instructions in a file and pass a short prompt that points at it."}
  end;

# --- aliases.json -----------------------------------------------------------------
# %NAME% as on Windows, and a leading ~, which is how a path is written on a Mac.
def expand_path: gsub("%(?<n>[^%]+)%"; env[.n] // "%\(.n)%") | sub("\\A~(?=/|\\z)"; env.HOME);

def alias_rows:
  [.aliases? | objects | to_entries[]
   | select((.value | type) == "object" and ((.value.path? | strings) // "" | test("\\S")))
   | {name: .key, path: (.value.path | expand_path),
      triggers: [.value.triggers? | if type == "array" then .[] else . end | select(.) | tostring],
      note: (.value.note? // null), confirm: ((.value.confirm? // false) != false)}];

# --- transcripts ------------------------------------------------------------------
# What the person typed in a "user" record; empty for tool output, injected meta messages
# and what the CLI itself files as "user" (compaction summaries, notifications, shell output).
def typed_text:
  select(.type == "user" and .isMeta != true and .isCompactSummary != true and .promptSource != "system")
  | .message.content?
  | if type == "array" then [.[] | objects | select(.type == "text") | .text | strings] | join("\n") else strings end
  | select(. != "" and (test("\\A\\s*<(bash-std|local-command-std|task-notification)") | not));

# '<' opens the CLI's own wrappers (<command-name>, ...), unless the record says it was typed.
def prompt_title:
  (.promptSource == "typed") as $typed
  | typed_text
  | select($typed or (test("\\A\\s*<") | not))
  | select(startswith("[Request interrupted by user") | not)
  | .[:4000] | gsub("\\s+"; " ") | ltrimstr(" ") | rtrimstr(" ")
  | select(. != "")
  | if length > 80 then .[:77] + "..." else . end;

# Only an interactive CLI conversation may be resumed. An allowlist: any entrypoint other
# than "cli" is automation, and a transcript that records none is not assumed safe.
def session_kind:
  if .entrypoint == "cli" then "interactive"
  elif .entrypoint then "automated"
  # a live session's first metadata lines, before its conversation is written
  elif .sessionId and (.cwd | not) then "sidecar"
  else "unknown" end;

# Raw lines in: `head` of every transcript, @@TAIL@@, `tail` of every transcript, @@LIST@@, then
# "mtime<TAB>path" rows. head and tail print "==> path <==" before each file's lines. Out: one
# record per row, in the same order. The title is the last custom-title, else the last
# ai-title, else the first typed prompt; the folder is the last relocated record's, else the
# first cwd. The CLI appends those records again as a session goes on, so the tail has them.
def transcript_records:
  reduce inputs as $line ({part: "head", file: null, seen: {}, rows: []};
    if $line == "" then .
    elif $line == "@@TAIL@@" then .part = "tail"
    elif $line == "@@LIST@@" then .part = "list"
    elif .part == "list" then .rows += [$line | split("\t") | {mtime: (.[0] | tonumber), path: (.[1:] | join("\t"))}]
    elif ($line | startswith("==> ") and endswith(" <==")) then .file = $line[4:-4]
    else
      ($line | test("\"(custom-title|ai-title|relocated)\"")) as $later
      | (.part == "head" and (.seen[.file] | (.entrypoint and .cwd and .prompt) | not)) as $first
      | if ($later or $first) | not then . else
          ($line | fromjson? | objects) as $r
          | .seen[.file] |= (
              (if $first then
                 .entrypoint = (.entrypoint // ($r.entrypoint | strings) // null)
                 | .cwd = (.cwd // ($r.cwd | strings) // null)
                 | .sessionId = (.sessionId // ($r.sessionId | strings) // null)
                 | .prompt = (.prompt // first($r | prompt_title) // null)
               else . end)
              | if $r.type == "custom-title" then .custom = $r.customTitle
                elif $r.type == "ai-title" then .ai = $r.aiTitle
                elif $r.type == "relocated" and $r.relocatedCwd then .relocated = $r.relocatedCwd
                else . end)
        end
    end)
  | .seen as $seen
  | [.rows[]
     | ($seen[.path] // {}) as $s
     | {sessionId: (.path | split("/") | last | rtrimstr(".jsonl")), kind: ($s | session_kind),
        cwd: ($s.relocated // $s.cwd), mtime, path,
        title: (first(($s.custom, $s.ai, $s.prompt) | strings | select(. != "")) // null)}
     | select(.sessionId | is_uuid)];

# Rows recorded for the folder $scope ("" = any). A slug is shared by different paths, so the
# recorded folder decides; a sidecar has none yet and rides on its project folder.
def in_scope($scope): map(select($scope == "" or .cwd == null or (.cwd | ascii_downcase) == ($scope | ascii_downcase)));

# --- running sessions ---------------------------------------------------------------
# Input: `claude agents --json`.
def agent_rows:
  map(select(.sessionId | is_uuid)
      | {sessionId, pid, kind, cwd, name, status: (.status // .state), jobId: (.id // null)});

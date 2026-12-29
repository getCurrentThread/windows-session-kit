# windows-session-kit

A [Claude Code](https://claude.com/claude-code) plugin for Windows and macOS. Its
`windows-session-kit:session` skill opens sessions, reopens earlier ones and carries them across a
restart, in Windows Terminal or in the Mac's default terminal app.

[한국어](README.ko.md)

![Launch opens a workspace in a new tab, resume reopens a closed session in its folder, and reboot and continue restores planned sessions at logon after an approved restart.](docs/overview.svg)

- **Launch**: opens a new session in a scratch folder or a workspace. You can give it a name, model,
  effort and first prompt for a hand-off.
- **Resume**: reopens a session in its recorded folder. Ask for the last one the kit opened, choose
  from a list, or ask it to reopen sessions that were open before a window closed.
- **Reboot and continue**: plans a restart and, once committed, continues the current session with
  a hand-off prompt after logon. Other open interactive sessions can return in tabs of their own.

## How it works

[`skills/session/SKILL.md`](skills/session/SKILL.md) holds the procedure and result codes. The
[hand-off](skills/session/references/handoff.md) and [reboot](skills/session/references/reboot.md)
references give the steps for those paths.

- **Session selection**: `sessions.jsonl` tells the kit which session it opened last, and
  `claude agents --json` tells it which sessions are open. The kit resumes closed interactive
  transcripts by ID. It leaves scheduled and SDK runs out of the list, refuses an already open
  session (`ALREADY_RUNNING`), and does not use `claude --continue`.
- **Workspace trust**: a folder that needs trust returns `UNTRUSTED_WORKSPACE` and lists the hooks,
  MCP servers and permission rules it ships. With `-TrustFolder` the kit sets one key in
  `~/.claude.json` under Claude Code's lock and keeps `claude.json.before-trust`. It refuses drive
  roots and the home folder. The skill uses `-TrustFolder` only with your explicit approval.
  This is the kit's only write to `~/.claude.json`. The Claude CLI itself
  may update that file during session discovery.
- **New sessions**: the kit passes the model and effort you ask for and leaves other choices,
  including permission mode, to Claude Code. It clears the calling session's environment markers
  so the new session saves its own transcript. From Windows session 0, a one-time interactive
  scheduled task opens the tab on the signed-in desktop. The task is deleted after use and the
  kit reports `LAUNCHED` once it sees `claude` there.
- **Prompt handling**: a launch prompt follows `--`, and only its length appears in results and
  logs. The kit refuses prompt text Windows Terminal would rewrite, including a double quote,
  a `%NAME%` pair, a tab or a trailing backslash. A Claude CLI reached through an npm `.cmd` shim
  cannot take a launch prompt through the kit. At reboot, the shim reads it from `resume-prompt.txt`.
- **Reboot confirmation**: `reboot-plan.ps1` writes a plan and issues a one-time token.
  `reboot-commit.ps1` alone registers RunOnce and restarts Windows. Keep it out of the permission
  allowlist so its confirmation stays in place. The skill requires explicit approval to restart.
  The script rebuilds the RunOnce command and refuses an edited plan, one more than ten minutes
  old or one dated in the future. RunOnce points to `runtime\resume.ps1`, a self-contained copy
  of `resume-after-reboot.ps1` outside the versioned plugin cache.

### On macOS

The macOS scripts in [`skills/session/scripts/macos/`](skills/session/scripts/macos/) are written in
bash and jq. They have the same names, arguments and result codes as the PowerShell ones and follow
the same rules. These parts differ:

- **Terminal window**: a session opens in a new window of your default terminal app. The kit writes a small
  `.command` file that deletes itself when it starts, and opens it with `open`. This needs no
  Automation permission. Every character of a prompt survives, so quotes, `%` and backslashes are allowed.
- **Folder paths**: Claude Code records a folder with links resolved, in its on-disk spelling and in
  composed Unicode. The kit does the same, so `/tmp` and Hangul folder names made in Finder match.
- **Resume after a restart**: the kit writes the LaunchAgent
  `~/Library/LaunchAgents/claude-session-kit.resume.plist`. It opens a frozen copy of the resume script at
  the next login, and that script deletes the LaunchAgent first, so it runs once. macOS may announce
  it as a background item. If you turn that item off in Login Items, the resume does not run.
- **Restart**: `reboot-commit.sh` asks System Events to restart the Mac 30 seconds later. macOS allows
  this only with the **Automation** permission, and there is no way around it without your password. The
  first time, macOS asks whether the app that Claude Code runs in may control System Events. You can
  change the answer under System Settings > Privacy & Security > Automation. The resume is
  registered before the question. If you refuse, nothing restarts: restart from the Apple menu and the
  session continues all the same. A plan made with `-NoReboot` never asks. An app with unsaved or running
  work, such as the terminal itself, may ask before it quits and hold up the restart.

## Requirements

**Windows**: Windows 10 or 11, PowerShell 7 on `PATH` as `pwsh`, and the Claude Code CLI. The kit needs
PowerShell 7.5 or later for `-TrustFolder` and the tests. It uses `claude agents --json` for session
discovery (Claude Code 2.1.145 or later). Windows Terminal is used when available, with a plain
console as the fallback.

**macOS**: the Claude Code CLI (the same version) and `jq` 1.7 or later, which macOS 15 and later
include. On an older macOS, install `jq` yourself, for example with `brew install jq`. Nothing else is
needed: the scripts use the bash that comes with macOS.

## Install

The commands are the same on Windows and macOS.

```text
claude plugin marketplace add getCurrentThread/windows-session-kit
claude plugin install windows-session-kit@claude-session-kit
```

Start a new Claude Code session afterwards, or run `/reload-plugins` in one that is open.

To work on the kit from a clone, put it under `~/.claude/skills/`. Claude Code loads changes at the
next session start. If you set `CLAUDE_CONFIG_DIR`, use its `skills` folder instead. If both ways
are installed, Claude Code uses the marketplace copy. See [Claude Code plugin loading](https://code.claude.com/docs/en/plugins/loading).

```powershell
git clone https://github.com/getCurrentThread/windows-session-kit "$env:USERPROFILE\.claude\skills\windows-session-kit"
```

On macOS:

```bash
git clone https://github.com/getCurrentThread/windows-session-kit ~/.claude/skills/windows-session-kit
```

### Update an existing install

The repository is now `getCurrentThread/windows-session-kit`. The marketplace name
`claude-session-kit` and state folder `%USERPROFILE%\.claude\claude-session-kit\` (on macOS
`~/.claude/claude-session-kit/`) stay the same
so existing installs, aliases and session records carry over.

If you already installed 0.5.0 from the marketplace, refresh and update it in place.

```text
claude plugin marketplace update claude-session-kit
claude plugin update windows-session-kit@claude-session-kit
```

If you added the marketplace using the GitHub shorthand, you can also change the registered
source to the new repository. Update only
`extraKnownMarketplaces.claude-session-kit.source.repo` to `getCurrentThread/windows-session-kit`
in the settings file that declares it. Then run `claude plugin marketplace add getCurrentThread/windows-session-kit`
at the same scope. [Claude Code marketplace settings](https://code.claude.com/docs/en/settings-reference#extraknownmarketplaces)
documents the source entry.

For an existing clone, run these commands from that clone. Its folder name can stay as it is.

```powershell
git remote set-url origin https://github.com/getCurrentThread/windows-session-kit.git
git pull --ff-only
```

### Upgrade from 0.4.0

In 0.5.0, the plugin name changes to `windows-session-kit` because `claude-` is reserved for
Anthropic. The marketplace name and kit state folder stay the same. Your aliases and session
records carry over.

For a marketplace install, refresh the listing, install the new ID, then uninstall the old ID.

```text
claude plugin marketplace update claude-session-kit
claude plugin install windows-session-kit@claude-session-kit
claude plugin uninstall claude-session-kit@claude-session-kit
```

These commands use user scope. For an existing project or local install, pass the same
`--scope project` or `--scope local` flag to the install and uninstall commands. For a clone,
run `git pull --ff-only` in place. Update any settings that explicitly refer to the old ID to
`windows-session-kit@claude-session-kit` for a marketplace install or
`windows-session-kit@skills-dir` for a clone. Update explicit skill calls to
`/windows-session-kit:session` and restart Claude Code.

## Use

Ask Claude to “open a new Claude session,” “reopen my last session,” or “reboot and continue.”
For a hand-off, name the workspace and settings in the request, for example “open the docs folder
on Opus xhigh and hand this off.” Ask to “check the scheduled resume” or “cancel the reboot” to
inspect or cancel pending work.

### Aliases

Copy [`examples/aliases.example.json`](examples/aliases.example.json) to
`%USERPROFILE%\.claude\claude-session-kit\aliases.json`. Set an absolute `path` (`%VAR%` is expanded),
add the phrases that identify it in `triggers`, and use `note` to explain ambiguous mentions. On macOS
copy [`examples/aliases.example.macos.json`](examples/aliases.example.macos.json) to
`~/.claude/claude-session-kit/aliases.json` instead; a leading `~` is expanded there as well.
`confirm: true` makes the skill ask before opening. `tempTask` sets the scratch root and folder
prefix. Ask Claude to “add an alias” to edit the local file.

The default scratch root on both systems is `Downloads`. macOS may ask once whether your terminal
app may open files in that folder. Set another `root` to avoid the question.

### Scripts

The scripts live under [`skills/session/scripts/`](skills/session/scripts/). Each prints a JSON
object with `ok`, `code` and `message`. It exits 0 on success, 1 when refused and 2 on an internal error.

| Script | What it does |
|---|---|
| `list-aliases.ps1` | Reads the alias table |
| `list-sessions.ps1 [-Alias\|-Path] [-Days] [-Top]` | Lists resumable sessions with their title, source and running status |
| `new-temp-task.ps1 [-Name] [-Model] [-Effort] [-Prompt:<text>]` | Creates a scratch folder and starts a session |
| `open-workspace.ps1 -Alias\|-Path [-Name] [-Model] [-Effort] [-Prompt:<text>]` | Starts a session in a workspace |
| `resume-session.ps1 [-Alias\|-Path] [-SessionId] [-Days]` | Reopens a session in its recorded folder |
| `reboot-plan.ps1 [-WorkDir] [-PromptFile] [-SessionId] [-OnlyThis] [-NoReboot]` | Writes the restart plan and issues its token |
| `reboot-commit.ps1 -Token <token>` | Registers RunOnce and restarts Windows, or just registers the resume if the plan used `-NoReboot` |
| `reboot-cancel.ps1 [-Status]` | Cancels a pending restart and resume, or reads their status with `-Status` |

The three scripts that open a tab accept `-TrustFolder`.

On macOS run the script of the same name in `scripts/macos/`, which ends in `.sh` and takes the same
arguments. `-NoReboot` and the rest work alike, with a LaunchAgent in place of RunOnce.

```bash
bash skills/session/scripts/macos/list-sessions.sh -Top 5
```

### State

Personal aliases and state live in `%USERPROFILE%\.claude\claude-session-kit\`. The hand-off note
lives in the asking session's scratchpad under `%TEMP%\claude\`. Keep that note until the receiving
session has read it. On macOS the folder is `~/.claude/claude-session-kit/` with the same files, and the
scratchpad is under `/private/tmp`, which a restart empties.

| File | What it holds |
|---|---|
| `aliases.json` | Your workspace aliases |
| `sessions.jsonl` | The ID, folder and time of sessions the kit opened |
| `plan.json`, `state.json`, `state.last.json` | The planned, pending and last reboot resume, including the hand-off prompt |
| `runtime\resume.ps1`, `resume-prompt.txt` | The frozen logon script and the prompt file used with a `.cmd` shim |
| `runtime/resume.command`, `restart-pending` | macOS only: the frozen login script, and a marker while a restart is counting down |
| `claude.json.before-trust` | The backup made by the last `-TrustFolder` write |
| `private-tokens.txt` | One personal string per line for the test suite to check against the repository and Git history |
| `kit.log`, `kit.log.1` | The log and its previous megabyte |

## Tests

```powershell
pwsh -NoProfile -File tests/run-tests.ps1
```

The suite uses PowerShell 7.5 or later and needs neither Pester nor the network. It redirects
`CLAUDE_SESSION_KIT_HOME` and `CLAUDE_CONFIG_DIR` to a temporary directory, uses stand-ins for
Claude Code and terminal launches, and runs the reboot commit only with `-Simulate`.

```bash
bash tests/run-tests-macos.sh
```

The macOS suite needs only what macOS includes. It runs in a temporary `HOME` with stand-ins for Claude
Code, `open` and `osascript`, so it opens no window and cannot restart the Mac. GitHub Actions runs each
suite on its own system.

The suite leaves the Windows PowerShell 5.1 and Legacy logon hosts, the plain console fallback, the
real session 0 scheduled task, the PID fallback when `claude agents --json` fails, and real reboot
cancellation for manual checks. Windows Terminal's own command-line parsing also needs a real tab.

Recorded manual checks from 2026-11-14 used Claude Code 2.1.323, Windows Terminal 1.24 and
PowerShell 7.7.0:

- **Launch**: the scratch session ran in its new folder with the requested name, saved the first
  prompt in its transcript, and appeared in `sessions.jsonl`. A workspace launch opened an
  existing folder the same way without a prompt.
- **Resume**: the closed session reopened in its original folder and returned `RESUMED`. An
  explicit resume while it was open returned `ALREADY_RUNNING`. A read-only check confirmed that
  the last session from the kit's list won over 33 newer transcripts from elsewhere.
- **Cancel**: after a `-NoReboot` commit and a manually scheduled restart, cancellation aborted
  the restart and removed RunOnce and `state.json`. A second call returned `NOTHING_PENDING`.
- **Reboot**: Windows came back after 82 seconds. RunOnce reopened the planned session with its
  2,374-character hand-off prompt intact, and the other interactive session opened in another tab.
  Three background sessions were skipped. RunOnce was cleared and `state.json` moved to
  `state.last.json`.

To release, set the same `version` in [`plugin.json`](.claude-plugin/plugin.json) and both entries
in [`marketplace.json`](.claude-plugin/marketplace.json). The suite checks that the versions match.

## Uninstall

Before removing the plugin, check for a pending reboot or resume and cancel it if needed.
Run `claude plugin list --json` and use the enabled kit entry's `installPath` as `$installPath` below.
For the default clone, that is `$env:USERPROFILE\.claude\skills\windows-session-kit` (on macOS
`~/.claude/skills/windows-session-kit`).

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "$installPath\skills\session\scripts\reboot-cancel.ps1" -Status
```

On macOS:

```bash
bash "$installPath/skills/session/scripts/macos/reboot-cancel.sh" -Status
```

Run the same command without `-Status` to cancel a pending reboot and remove the resume entry.
Then delete the clone or run `claude plugin uninstall windows-session-kit@claude-session-kit` for a
marketplace install. Delete the state folder if you want to remove your aliases and session records.
On macOS, cancelling also deletes the LaunchAgent. If you allowed the Automation permission, turn it off
under System Settings > Privacy & Security > Automation.

## License

MIT. See [LICENSE](LICENSE).

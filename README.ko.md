# windows-session-kit

Windows와 macOS용 [Claude Code](https://claude.com/claude-code) 플러그인입니다.
`windows-session-kit:session` 스킬은 Windows Terminal이나 Mac의 기본 터미널 앱에서 새
세션을 열고, 이전 세션을 다시 열거나, 컴퓨터를 재시작한 뒤 작업을 이어갈 수 있게 합니다.

[English](README.md)

![새 세션은 작업 폴더에서 새 탭으로 시작하고, 닫힌 세션은 원래 폴더에서 재개합니다. 재시작을 승인하면 다음 로그온 때 계획에 포함된 세션을 복원합니다.](docs/overview.ko.svg)

- **새 세션 시작**은 임시 폴더나 작업 폴더에서 새 세션을 엽니다. 이름, 모델,
  추론 강도와 함께 작업을 넘겨줄 첫 프롬프트를 지정할 수 있습니다.
- **세션 재개**는 세션을 기록된 폴더에서 다시 엽니다. 킷이 마지막으로 연 세션이나
  목록에서 고른 세션을 열 수 있고, 창이 닫히기 전에 열려 있던 세션들을 다시 열 수도 있습니다.
- **재부팅 후 계속**은 재시작을 계획합니다. 재시작을 확정하면 다음 로그온 후 현재
  세션에 인계 프롬프트를 전달해 작업을 이어갑니다. 열려 있던 다른 대화형 세션도
  각각 별도 탭에 다시 열 수 있습니다.

## 동작 방식

[`skills/session/SKILL.md`](skills/session/SKILL.md)에 실행 절차와 결과 코드가 있습니다.
[작업 인계](skills/session/references/handoff.md)와 [재부팅](skills/session/references/reboot.md)
문서에서 각 작업의 세부 단계를 확인할 수 있습니다.

- **세션 선택**은 `sessions.jsonl`에서 킷이 마지막으로 연 세션을 찾고
  `claude agents --json`으로 현재 열려 있는 세션을 확인합니다. 닫힌 대화형 세션의
  기록을 세션 ID로 재개합니다. 예약 실행과 SDK 실행은 목록에서 제외하며, 이미 열린
  세션은 `ALREADY_RUNNING`을 반환합니다. `claude --continue`는 사용하지 않습니다.
- **작업 폴더 신뢰**가 필요하면 `UNTRUSTED_WORKSPACE`와 함께 폴더에 포함된 훅, MCP
  서버, 권한 규칙을 알려 줍니다. `-TrustFolder`를 사용하면 Claude Code의 잠금 아래
  `~/.claude.json`에서 해당 키 하나를 설정하고 `claude.json.before-trust`를 남깁니다.
  드라이브 루트와 홈 폴더는 신뢰 대상으로 지정할 수 없습니다. 스킬은 사용자가
  명시적으로 승인할 때만 `-TrustFolder`를 사용합니다. 킷이 `~/.claude.json`에 쓰는
  경우는 이때뿐입니다. Claude CLI 자체는 세션 조회 중 이 파일을 갱신할 수 있습니다.
- **새 세션**에는 요청한 모델과 추론 강도를 전달합니다. 권한 모드 등 나머지 선택은
  Claude Code에 맡깁니다. 새 세션이 자체 기록을 저장할 수 있도록 호출한 세션을
  나타내는 환경 표식을 지웁니다. Windows 세션 0에서는 일회성 대화형 예약 작업이
  로그인된 사용자의 바탕 화면에 탭을 엽니다. 이 작업은 사용 후 삭제되며, 킷은
  해당 데스크톱에서 `claude`를 확인한 뒤 `LAUNCHED`를 반환합니다.
- **프롬프트 처리**에서 시작 프롬프트는 `--` 뒤에 오며 결과와 로그에는 길이만
  남습니다. 큰따옴표, `%NAME%` 형태, 탭, 끝의 역슬래시 등 Windows Terminal이 바꿔
  버리는 프롬프트는 거부합니다. npm `.cmd` 래퍼를 통해 실행하는 Claude CLI에는 킷이
  시작 프롬프트를 전달할 수 없습니다. 재부팅 후에는 래퍼가 `resume-prompt.txt`에서
  프롬프트를 읽습니다.
- **재부팅 확인**에서 `reboot-plan.ps1`은 계획을 쓰고 일회용 토큰을 발급합니다.
  RunOnce를 등록하고 Windows를 다시 시작하는 스크립트는 `reboot-commit.ps1`뿐입니다.
  실행 전에 확인 단계를 거치도록 이 스크립트는 권한 허용 목록에서 제외해 두세요.
  스킬은 재시작에 대한 명시적 승인을 요구합니다. 스크립트는 RunOnce 명령을 다시
  구성하고, 수정된 계획이나 10분이 지난 계획, 미래 시각으로 기록된 계획은 거부합니다.
  RunOnce는 `resume-after-reboot.ps1`의 독립 실행 사본인 `runtime\resume.ps1`을
  가리킵니다. 이 사본은 버전별 플러그인 캐시 밖에 있습니다.

### macOS에서 다른 점

macOS용 스크립트는 [`skills/session/scripts/macos/`](skills/session/scripts/macos/)에 있으며 bash와
jq로 작성했습니다. 이름, 인자, 결과 코드와 동작 규칙은 PowerShell 스크립트와 같고, 다음만 다릅니다.

- **창**: 세션은 기본 터미널 앱의 새 창에서 열립니다. 킷은 실행되자마자 스스로 지워지는 작은
  `.command` 파일을 만들어 `open`으로 엽니다. 자동화 권한은 필요하지 않습니다. 프롬프트의 모든
  문자가 그대로 전달되므로 따옴표, `%`, 역슬래시도 쓸 수 있습니다.
- **폴더 경로**: Claude Code는 링크를 푼 실제 경로를 디스크에 적힌 대소문자와 완성형 유니코드로
  기록합니다. 킷도 같은 방식으로 경로를 구하므로 `/tmp`나 Finder에서 만든 한글 폴더도 맞게 찾습니다.
- **재시작 후 복원**: 킷은 `~/Library/LaunchAgents/claude-session-kit.resume.plist`에 LaunchAgent를
  씁니다. 다음 로그인 때 고정해 둔 복원 스크립트를 열고, 이 스크립트가 LaunchAgent부터 지우므로 한
  번만 실행됩니다. macOS가 백그라운드 항목이 추가됐다고 알릴 수 있습니다. 로그인 항목 설정에서 이
  항목을 끄면 복원이 실행되지 않습니다.
- **재시작**: `reboot-commit.sh`는 30초 뒤 System Events에 Mac 재시작을 요청합니다. macOS는
  **자동화** 권한이 있을 때만 이를 허용하며, 암호 없이 이 권한을 피할 방법은 없습니다. 처음 한 번
  Claude Code를 실행한 앱이 System Events를 제어해도 되는지 묻습니다. 답은 시스템 설정 > 개인정보
  보호 및 보안 > 자동화에서 바꿀 수 있습니다. 복원은 이 질문보다 먼저 등록됩니다. 거부하면
  재시작하지 않으며, Apple 메뉴에서 직접 재시작해도 세션은 똑같이 이어집니다. `-NoReboot`로 만든
  계획은 권한을 묻지 않습니다. 터미널처럼 실행 중이거나 저장하지 않은 작업이 있는 앱은 종료 전에
  확인을 요청해 재시작을 늦출 수 있습니다.

## 요구 사항

**Windows**: Windows 10 또는 11, `PATH`에서 `pwsh`로 실행할 수 있는 PowerShell 7, Claude Code CLI가
필요합니다. `-TrustFolder`와 테스트에는 PowerShell 7.5 이상이 필요합니다. 세션 조회에는
Claude Code 2.1.145부터 제공되는 `claude agents --json`을 사용합니다. Windows Terminal이
있으면 사용하고, 없으면 일반 콘솔을 엽니다.

**macOS**: Claude Code CLI(위와 같은 버전)와 `jq` 1.7 이상이 필요합니다. macOS 15부터는 `jq`가
기본으로 들어 있습니다. 이전 버전이라면 `brew install jq` 등으로 직접 설치하세요. 스크립트는
macOS에 들어 있는 bash를 사용하므로 그 밖에 설치할 것은 없습니다.

## 설치

명령은 Windows와 macOS에서 같습니다.

```text
claude plugin marketplace add getCurrentThread/windows-session-kit
claude plugin install windows-session-kit@claude-session-kit
```

설치한 뒤 Claude Code 세션을 새로 시작하거나, 열려 있는 세션에서 `/reload-plugins`를 실행하세요.

복제본에서 작업하려면 `~/.claude/skills/` 아래에 두세요. Claude Code는 다음 세션이
시작될 때 변경 사항을 불러옵니다. `CLAUDE_CONFIG_DIR`를 설정했다면 해당 경로의
`skills` 폴더를 사용하세요. 두 방식으로 설치한 경우 Claude Code는 마켓플레이스 설치본을
사용합니다. [Claude Code 플러그인 로딩](https://code.claude.com/docs/en/plugins/loading)
문서를 참고하세요.

```powershell
git clone https://github.com/getCurrentThread/windows-session-kit "$env:USERPROFILE\.claude\skills\windows-session-kit"
```

macOS에서는 다음 명령을 사용합니다.

```bash
git clone https://github.com/getCurrentThread/windows-session-kit ~/.claude/skills/windows-session-kit
```

### 기존 설치 업데이트

저장소 이름이 `getCurrentThread/windows-session-kit`으로 바뀌었습니다. 마켓플레이스
이름 `claude-session-kit`과 상태 폴더 `%USERPROFILE%\.claude\claude-session-kit\`(macOS에서는
`~/.claude/claude-session-kit/`)는 그대로 두었으므로 기존 설치, 별칭과 세션 기록을 계속 사용할 수 있습니다.

마켓플레이스에서 0.5.0을 이미 설치했다면 기존 설치를 그대로 갱신하세요.

```text
claude plugin marketplace update claude-session-kit
claude plugin update windows-session-kit@claude-session-kit
```

GitHub의 소유자/저장소 형식으로 마켓플레이스를 추가했다면 등록된 주소도 바꿀 수 있습니다.
해당 등록을 선언한 설정 파일에서
`extraKnownMarketplaces.claude-session-kit.source.repo`만 `getCurrentThread/windows-session-kit`으로
수정하세요. 그런 다음 같은 설정 범위에서
`claude plugin marketplace add getCurrentThread/windows-session-kit`을 실행하세요.
[Claude Code 마켓플레이스 설정](https://code.claude.com/docs/en/settings-reference#extraknownmarketplaces)에서
설정 항목을 확인할 수 있습니다.

이미 복제했다면 아래 명령을 기존 복제본 폴더에서 실행하세요. 폴더 이름은 그대로 두어도 됩니다.

```powershell
git remote set-url origin https://github.com/getCurrentThread/windows-session-kit.git
git pull --ff-only
```

### 0.5.0으로 전환

0.5.0부터 서드파티 플러그인에 예약된 `claude-` 접두사를 피하기 위해 플러그인 이름을
`windows-session-kit`으로 바꿨습니다. 마켓플레이스 이름과 상태 폴더는 그대로이므로
기존 별칭과 세션 기록을 계속 사용합니다.

기존 마켓플레이스 설치본은 목록을 새로 고친 뒤 새 ID로 설치하고 이전 ID를 제거하세요.

```text
claude plugin marketplace update claude-session-kit
claude plugin install windows-session-kit@claude-session-kit
claude plugin uninstall claude-session-kit@claude-session-kit
```

위 명령은 사용자 범위 설치를 기준으로 합니다. 프로젝트나 로컬 범위에 설치했다면
설치·제거 명령에 기존과 같은 범위인 `--scope project` 또는 `--scope local`을
지정하세요. 복제본은 기존 위치에서 `git pull --ff-only`로 업데이트하면 됩니다.
설정에 이전 ID를 직접 적어 둔 경우 마켓플레이스 설치본은
`windows-session-kit@claude-session-kit`으로, 복제본은 `windows-session-kit@skills-dir`로
바꾸세요. 스킬 이름을 직접 사용한 곳도 `/windows-session-kit:session`으로 고친 다음
Claude Code를 다시 시작하세요.

## 사용

Claude에게 “Claude 세션 하나 새로 열어 줘”, “마지막 세션 다시 열어 줘”, 또는
“재부팅하고 계속해 줘”라고 요청하세요. 작업을 넘겨줄 때는 “docs 폴더를 Opus xhigh로
열고 이 작업을 넘겨줘”처럼 폴더와 설정을 요청에 넣으세요. “예약된 세션 복원 상태를
확인해 줘” 또는 “재부팅을 취소해 줘”라고 하면 대기 중인 작업을 확인하거나 취소합니다.

### 작업 폴더 별칭

[`examples/aliases.example.json`](examples/aliases.example.json)을
`%USERPROFILE%\.claude\claude-session-kit\aliases.json`으로 복사하세요. `path`에는 절대
경로를 설정합니다. 경로의 `%VAR%`는 확장됩니다. `triggers`에 해당 폴더를 가리키는
표현을 추가하고, `note`에 뜻이 모호한 언급을 처리할 방법을 적을 수 있습니다.
`confirm: true`이면 스킬이 폴더를 열기 전에 먼저 확인합니다. `tempTask`는 임시
폴더를 만들 상위 경로와 폴더 이름의 접두사를 지정합니다. Claude에게 “별칭 추가해 줘”라고
요청해 로컬 파일을 편집할 수도 있습니다.

macOS에서는 [`examples/aliases.example.macos.json`](examples/aliases.example.macos.json)을
`~/.claude/claude-session-kit/aliases.json`으로 복사하세요. 이때는 경로 맨 앞의 `~`도 확장됩니다.

임시 폴더의 기본 상위 경로는 두 시스템 모두 `Downloads`입니다. macOS는 터미널 앱이 이 폴더에
접근해도 되는지 한 번 물을 수 있습니다. 질문을 피하려면 `root`를 다른 폴더로 지정하세요.

### 스크립트

스크립트는 [`skills/session/scripts/`](skills/session/scripts/)에 있습니다. 각 스크립트는
`ok`, `code`, `message`를 담은 JSON 객체를 출력합니다. 종료 코드는 성공 0, 요청 거부 1,
내부 오류 2입니다.

| 스크립트 | 동작 |
|---|---|
| `list-aliases.ps1` | 별칭 목록을 읽습니다. |
| `list-sessions.ps1 [-Alias\|-Path] [-Days] [-Top]` | 재개할 수 있는 세션의 제목, 출처, 실행 상태를 나열합니다. |
| `new-temp-task.ps1 [-Name] [-Model] [-Effort] [-Prompt:<text>]` | 임시 폴더를 만들고 세션을 시작합니다. |
| `open-workspace.ps1 -Alias\|-Path [-Name] [-Model] [-Effort] [-Prompt:<text>]` | 작업 폴더에서 세션을 시작합니다. |
| `resume-session.ps1 [-Alias\|-Path] [-SessionId] [-Days]` | 기록된 폴더에서 세션을 다시 엽니다. |
| `reboot-plan.ps1 [-WorkDir] [-PromptFile] [-SessionId] [-OnlyThis] [-NoReboot]` | 재시작 계획을 작성하고 토큰을 발급합니다. |
| `reboot-commit.ps1 -Token <token>` | RunOnce를 등록하고 Windows를 다시 시작합니다. 계획에 `-NoReboot`를 사용했다면 복원만 등록합니다. |
| `reboot-cancel.ps1 [-Status]` | 대기 중인 재시작과 복원을 취소합니다. `-Status`를 지정하면 상태만 조회합니다. |

탭을 여는 세 스크립트는 `-TrustFolder`를 지원합니다.

macOS에서는 `scripts/macos/`에 있는 같은 이름의 `.sh` 스크립트를 같은 인자로 실행하세요.
`-NoReboot` 등도 똑같이 동작하며, RunOnce 대신 LaunchAgent를 사용합니다.

```bash
bash skills/session/scripts/macos/list-sessions.sh -Top 5
```

### 상태 파일

개인 별칭과 상태 파일은 `%USERPROFILE%\.claude\claude-session-kit\`에 있습니다.
인계 메모는 요청한 세션의 `%TEMP%\claude\` 아래 임시 작업 공간에 있습니다. 작업을
받는 세션이 읽을 때까지 메모를 보관하세요. macOS에서는 `~/.claude/claude-session-kit/`에 같은
파일을 둡니다. 임시 작업 공간은 `/private/tmp` 아래에 있으며 재시작하면 비워집니다.

| 파일 | 내용 |
|---|---|
| `aliases.json` | 작업 폴더 별칭 |
| `sessions.jsonl` | 킷이 연 세션의 ID, 폴더, 시각 |
| `plan.json`, `state.json`, `state.last.json` | 계획된 복원, 대기 중인 복원, 마지막 재부팅 복원 기록과 인계 프롬프트 |
| `runtime\resume.ps1`, `resume-prompt.txt` | 고정된 로그온 스크립트와 `.cmd` 래퍼에서 쓰는 프롬프트 파일 |
| `runtime/resume.command`, `restart-pending` | macOS 전용. 고정된 로그인 스크립트와 재시작 대기 중임을 나타내는 표시 |
| `claude.json.before-trust` | 마지막 `-TrustFolder` 변경 직전에 만든 백업 |
| `private-tokens.txt` | 테스트에서 저장소와 Git 기록을 검사할 때 사용하는 개인 문자열. 한 줄에 하나씩 적습니다. |
| `kit.log`, `kit.log.1` | 현재 로그와 이전 1MB 분량의 로그 |

## 테스트

```powershell
pwsh -NoProfile -File tests/run-tests.ps1
```

테스트는 PowerShell 7.5 이상에서 실행하며 Pester나 네트워크 연결이 필요하지 않습니다.
`CLAUDE_SESSION_KIT_HOME`과 `CLAUDE_CONFIG_DIR`을 임시 폴더로 지정하고, Claude Code와
터미널 실행에는 테스트용 대체 프로그램을 쓰며, 재부팅 확정은 `-Simulate`로만 실행합니다.

```bash
bash tests/run-tests-macos.sh
```

macOS 테스트는 macOS에 들어 있는 도구만 사용합니다. 임시 `HOME`에서 Claude Code, `open`,
`osascript`를 대체 프로그램으로 바꿔 실행하므로 창을 열거나 Mac을 재시작하지 않습니다. GitHub
Actions는 각 테스트를 해당 시스템에서 실행합니다.

Windows PowerShell 5.1 및 Legacy 로그온 호스트, 일반 콘솔 대체 동작, 실제 세션 0의
예약 작업, `claude agents --json` 실패 시 PID로 확인하는 동작, 실제 재부팅 취소는
수동으로 확인합니다. Windows Terminal 자체의 명령줄 파싱도 실제 탭에서 확인해야 합니다.

2026-11-14에 Claude Code 2.1.323, Windows Terminal 1.24, PowerShell 7.7.0으로
수동 확인한 결과입니다.

- **시작**에서 임시 세션은 요청한 이름으로 새 폴더에서 실행되었습니다. 첫 프롬프트는
  세션 기록에 저장됐고 `sessions.jsonl`에 세션이 추가됐습니다. 작업 폴더에서 시작하는
  경우에는 같은 방식으로 기존 폴더를 열었으며 프롬프트는 전달하지 않았습니다.
- **재개**에서 닫힌 세션은 원래 폴더에서 다시 열렸고 `RESUMED`를 반환했습니다. 이미
  열린 세션을 명시적으로 재개하려 하면 `ALREADY_RUNNING`을 반환했습니다. 읽기 전용
  검사에서는 다른 곳에서 만든 더 최신 기록 33개보다 킷 목록의 마지막 세션이 우선했습니다.
- **취소**에서 `-NoReboot`로 확정한 뒤 재시작을 수동으로 예약했습니다. 취소하자
  재시작이 중단됐고 RunOnce와 `state.json`이 제거됐습니다. 두 번째 호출에서는
  `NOTHING_PENDING`을 반환했습니다.
- **재부팅**에서 82초 뒤 Windows가 다시 시작됐습니다. RunOnce는 2,374자의 인계
  프롬프트를 그대로 전달해 계획한 세션을 열었고, 다른 대화형 세션도 별도 탭에 열렸습니다.
  백그라운드 세션 3개는 제외됐습니다. RunOnce는 지워졌고 `state.json`은
  `state.last.json`으로 옮겨졌습니다.

릴리스할 때는 [`plugin.json`](.claude-plugin/plugin.json) 및
[`marketplace.json`](.claude-plugin/marketplace.json)의 두 항목에 같은 `version`을
지정하세요. 테스트가 버전 일치 여부를 확인합니다.

## 제거

플러그인을 없애기 전에 대기 중인 재시작 또는 세션 복원이 있는지 확인하고 필요하면
취소하세요. `claude plugin list --json`을 실행한 뒤 활성화된 킷 항목의 `installPath`를
아래 명령의 `$installPath`로 사용하세요. 기본 복제본 경로는
`$env:USERPROFILE\.claude\skills\windows-session-kit`이고, macOS에서는
`~/.claude/skills/windows-session-kit`입니다.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "$installPath\skills\session\scripts\reboot-cancel.ps1" -Status
```

macOS에서는 다음 명령을 사용합니다.

```bash
bash "$installPath/skills/session/scripts/macos/reboot-cancel.sh" -Status
```

재시작을 취소하고 복원 항목을 없애려면 같은 명령에서 `-Status`를 빼고 실행하세요.
그 뒤 복제본을 삭제하거나, 마켓플레이스 설치본이라면
`claude plugin uninstall windows-session-kit@claude-session-kit`을 실행하세요.
별칭과 세션 기록도 지우려면 상태 폴더를 삭제하세요. macOS에서는 취소할 때 LaunchAgent도
지워집니다. 자동화 권한을 허용했다면 시스템 설정 > 개인정보 보호 및 보안 > 자동화에서 끄세요.

## 라이선스

MIT. [LICENSE](LICENSE)를 참고하세요.

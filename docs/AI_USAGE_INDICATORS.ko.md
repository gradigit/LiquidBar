# AI 사용량 표시기

LiquidBar는 Codex와 Claude Code 사용량을 서로 독립된 두 개의 시스템 표시기로
보여 줄 수 있습니다. 각 표시기는 앱 아이콘과 남은 사용량을 표시하고, 기존
시스템 표시기처럼 드래그해 순서를 바꿀 수 있습니다. 호버하면 할당량 구간과
초기화 시간이 나타나며, 클릭하면 해당 앱이 열립니다. 두 표시기는 기본적으로
꺼져 있으며 **환경설정 > 모양 > 시스템 표시기**에서 켤 수 있습니다.

## Codex

Codex 앱 또는 CLI가 설치되어 있고 로그인되어 있으면 자동으로 동작합니다.
LiquidBar는 시작할 때와 이후 10분마다 공식 로컬 Codex app-server 인터페이스를
조회합니다. 조회 작업은 낮은 우선순위로 실행되고 응답을 받으면 종료됩니다.
LiquidBar는 Codex 인증 정보를 읽거나 저장하지 않습니다.

## Claude Code

Anthropic은 Claude Code 상태 표시줄 JSON을 통해 로컬 도구에 플랜 사용량을
제공합니다. LiquidBar는 이 데이터에서 `rate_limits` 객체만 받아 작은 정제
스냅샷으로 저장합니다. OAuth 인증 정보, 키체인 항목, 대화 기록, 작업 공간 경로,
브라우저 쿠키는 읽지 않으며 유휴 상태에서 폴링하지 않습니다.

LiquidBar가 표준 `/Applications` 경로에 설치되어 있다면
`~/.claude/settings.json`에 다음 설정을 추가하세요.

```json
{
  "statusLine": {
    "type": "command",
    "command": "\"/Applications/LiquidBar.app/Contents/MacOS/LiquidBar\" --ingest-claude-usage"
  }
}
```

Claude Code는 세션의 첫 API 응답 이후와 다음 상태 표시줄 이벤트마다 스냅샷을
갱신합니다. 기존 사용자 정의 상태 표시줄이 있다면 설정을 바로 덮어쓰지 마세요.
별도 래퍼 스크립트에서 같은 stdin JSON을 LiquidBar에 전달하고 LiquidBar 출력은
버린 뒤, 기존 상태 표시줄 명령을 실행하면 됩니다. 래퍼와 기존 스크립트는 서로
다른 파일이어야 합니다.

```sh
input="$(cat)"
printf '%s' "$input" | "/Applications/LiquidBar.app/Contents/MacOS/LiquidBar" --ingest-claude-usage >/dev/null
printf '%s' "$input" | "$HOME/.claude/existing-statusline.sh"
```

LiquidBar를 다른 위치에 설치했다면 실제 실행 파일 경로를 사용하세요.
저장소의 로컬 설치 스크립트는 기본적으로
`~/Applications/LiquidBar.app/Contents/MacOS/LiquidBar`를 사용합니다.

Claude 타일에 계속 사용 불가 상태가 표시되면 다음을 확인하세요.

1. **환경설정 > 모양 > 시스템 표시기**에서 **Claude Code 사용량**을 켭니다.
2. 설정된 `statusLine.command`가 LiquidBar를 직접 실행하거나 래퍼에서 같은
   stdin을 LiquidBar에 전달하는지 확인합니다. Claude Code는 상태 표시줄 명령
   하나만 지원하므로, 기존 명령이 LiquidBar를 호출하지 않으면 데이터가
   전달되지 않습니다.
3. Claude Code에서 프롬프트를 보내고 첫 API 응답을 기다립니다. 그 전에는
   `rate_limits` 객체가 없습니다.
4. LiquidBar의 Application Support 디렉터리에 `ai-usage-claude.json`이
   생성되었는지 확인합니다. 이 파일에는 정제된 할당량 스냅샷만 저장됩니다.

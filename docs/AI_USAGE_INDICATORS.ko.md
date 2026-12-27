# AI 사용량 표시기

[English](AI_USAGE_INDICATORS.md)

LiquidBar는 Codex와 Claude Code 사용량을 서로 독립된 두 개의 시스템 표시기로
보여 줄 수 있습니다. 각 표시기는 앱 아이콘과 남은 사용량 비율을 표시하고, 기존
시스템 표시기처럼 드래그해 순서를 바꿀 수 있습니다. 포인터를 올리면 할당량 구간과
초기화 시간이 나타나며, 클릭하면 해당 앱이 열립니다. 두 표시기는
**설정 > 모양 > 시스템 표시기**에서 기본으로 켜져 있으며(v2.0.0부터,
v1.1.0에서는 꺼짐), 해당 서비스가 사용량을 보고한 뒤에만 타일이 나타나므로
쓰지 않는 도구는 표시되지 않습니다.

## Codex

Codex 앱 또는 CLI가 설치되어 있고 로그인되어 있으면 자동으로 동작합니다.
LiquidBar는 시작할 때와 이후 10분마다 공식 로컬 Codex app-server 인터페이스를
조회합니다. 조회 작업은 낮은 우선순위로 실행되고 응답을 받으면 종료됩니다.
LiquidBar는 Codex 인증 정보를 읽거나 저장하지 않습니다.

Codex는 매 턴이 끝날 때마다 `~/.codex/sessions` 아래의 각 세션
파일에 계정의 현재 사용 한도도 기록합니다. LiquidBar는 FSEvents로 이 폴더를
감시하고 가장 최근 세션 파일의 끝에서 최신 `rate_limits` 기록 하나만 읽으므로,
턴이 끝나자마자 타일이 갱신됩니다. 이 파일에서 그 밖의 내용, 즉 프롬프트, 응답,
경로는 읽지 않습니다. 마지막으로 Codex 로그인 계정이 바뀌기 전에 기록된 내용은
무시하므로 다른 계정의 수치가 표시되지 않습니다. app-server 조회는 대체 수단으로
계속 사용되며 다른 기기에서 쓴 사용량도 반영합니다.

### 여러 계정

다른 Codex 계정을 `~/.codex-<이름>` 폴더에 두었다면, 타일에 마우스를 올렸을 때
`~/.codex`와 이름이 붙은 각 폴더의 사용량이 따로 나타나며, 로그아웃된 계정은
**로그아웃됨**으로 표시됩니다. 타일은 가장 최근에 턴이 끝난 계정을 따라갑니다. 이
폴더들이 하나의 `sessions` 폴더를 함께 써도 됩니다. LiquidBar는 할당량 구간의 초기화
시간으로 턴이 어느 계정의 것인지 찾고, 맞는 계정이 없으면 Codex에 조회합니다. 이름이
붙은 계정은 LiquidBar를 시작할 때와 마우스를 올렸을 때 최대 5분에 한 번, 또는 턴이
어느 계정과도 맞지 않을 때 읽습니다.

### 초기화 시간

할당량 구간이 초기화 시간을 지나면, 새 측정값이 아직 오지
않았더라도 타일은 빈칸 대신 그 시점에 할당량이 가득 찬 것으로 표시합니다. 주간
구간은 일주일씩 앞으로 넘어갑니다. 더 짧은 구간은 다음 요청부터 새로 시작되므로,
다음 초기화 시간은 서비스가 알려 준 뒤에 표시됩니다. 14일보다 오래된 측정값은
표시하지 않습니다.

## Claude Code

Anthropic은 Claude Code 상태 표시줄 JSON을 통해 로컬 도구에 플랜 사용량을
제공합니다. LiquidBar는 이 데이터에서 `rate_limits` 객체만 받아, 필요한 값만 남긴 작은
스냅샷으로 저장합니다. Claude OAuth 인증 정보, 키체인 항목, 대화 내용, 워크스페이스
경로, 브라우저 쿠키는 읽지 않으며, 유휴 상태에서는 폴링하지 않습니다.

Claude Code는 쉬고 있는 세션의 상태 표시줄도 갱신하는데, 이때는 그 세션이 마지막
응답에서 받은 사용량이 반복됩니다. LiquidBar는 가장 최근 응답의 수치를 유지합니다.
응답 시점은 세션이 알려 주는 API 시간과 대화 기록 파일의 수정 시각으로 판단하며,
해시 처리한 세션 이름 아래에 그 시간과 시점만 저장합니다.

### 설정에서 연결

1. **설정 > 모양 > 시스템 표시기**를 엽니다.
2. **Claude 연동** 옆의 **연결**을 클릭합니다.
3. Claude Code에서 프롬프트를 보냅니다. 다음 API 응답과 상태 표시줄 갱신이
   끝나면 사용량이 나타납니다.

LiquidBar는 Claude Code에 하나만 지정할 수 있는 상태 표시줄 명령으로 로컬
프록시를 설치합니다. 기존 상태 표시줄이 있으면 같은 입력을 전달하고 기존 출력을
그대로 반환합니다. 연결을 해제하면 명령, 여백, 갱신 주기를 포함한 기존
`statusLine` 객체 전체를 복원합니다.

복원 기록은 소유자만 접근할 수 있는 파일 권한으로 LiquidBar의 로컬 설정 폴더에
저장됩니다. 이 기록에는 Claude Code 설정 전체가 아니라 기존 `statusLine`
객체만 들어 있습니다. LiquidBar는 Claude Code 설정을 원자적으로 기록하며,
연결 후 상태 표시줄 설정이 바뀌었다면 그 위에 덮어쓰지 않고 연결 해제를
중단합니다.

설치된 실행 파일에서도 같은 작업을 할 수 있습니다.

```sh
"$HOME/Applications/LiquidBar.app/Contents/MacOS/LiquidBar" --connect-claude-statusline
"$HOME/Applications/LiquidBar.app/Contents/MacOS/LiquidBar" --disconnect-claude-statusline
```

Claude Code는 다음 상호 작용 때 상태 표시줄 설정을 다시 읽습니다. 프로젝트
수준의 상태 표시줄 설정이 LiquidBar 설정에서 관리하는 사용자 수준 설정을 덮어쓸 수
있습니다. 이 경우 프로젝트 수준 설정에 아래의 수동 래퍼를 사용하세요.
페이로드와 설정 동작은 공식
[Claude Code 상태 표시줄 문서](https://code.claude.com/docs/en/statusline)를
참고하세요.

### 고급 수동 래퍼

Claude Code는 상태 표시줄 명령을 하나만 지원합니다. 연동을 직접 관리하려면
같은 stdin JSON을 LiquidBar에 전달한 다음 기존 상태 표시줄 스크립트를
실행하세요.

```sh
input="$(cat)"
printf '%s' "$input" | "$HOME/Applications/LiquidBar.app/Contents/MacOS/LiquidBar" --ingest-claude-usage >/dev/null
printf '%s' "$input" | "$HOME/.claude/existing-statusline.sh"
```

재귀 호출을 막으려면 래퍼와 기존 스크립트를 서로 다른 파일로 유지하세요.
LiquidBar가 다른 위치에 설치되어 있다면 실제 실행 파일 경로를 사용하세요.

### 문제 해결

Claude 타일에 계속 사용량을 확인할 수 없다고 표시되면 다음을 확인하세요.

1. **설정 > 모양 > 시스템 표시기**에서 **Claude 남은 사용량**이 켜져
   있는지 확인합니다.
2. **Claude 연동**에 **연결됨** 또는 **Claude 응답 대기 중**이 표시되는지
   확인합니다.
3. Claude Code에서 프롬프트를 보내고 첫 API 응답을 기다립니다. 그 전에는
   `rate_limits` 객체가 없습니다.
4. 저장소에 별도 `statusLine`이 정의되어 있다면 그 설정에 수동 래퍼를
   추가합니다.
5. LiquidBar의 Application Support 디렉터리에 `ai-usage-claude.json`이
   생성되었는지 확인합니다. 이 파일에는 정제된 할당량 스냅샷만 저장됩니다.

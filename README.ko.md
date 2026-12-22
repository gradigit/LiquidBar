# LiquidBar

[English](README.md)

**macOS용 오픈 소스 Liquid Glass 작업 표시줄이자 Cmd-Tab 윈도우 전환기입니다.**

## v2.0의 새로운 기능

아래 기능은 모두 LiquidBar v2.0에 포함됩니다. [릴리스를 내려받거나](https://github.com/gradigit/LiquidBar/releases/latest)
소스에서 빌드하세요.

### LiquidScope: 무엇이 Mac을 쓰고 있는지 확인하고 트리째 중지하기

<img src="Assets/Screenshots/liquidscope-tree.png" alt="에이전트 세션이 선택된 LiquidScope 트리 보기" width="760">

작업 표시줄의 CPU, GPU, RAM을 클릭하세요. **Tree**로 전환하면 모든 프로세스가
부모 프로세스 아래에 하위 트리 합계와 함께 표시되고, **Stop tree…**로 폭주한
빌드나 브라우저 자동화 작업, 에이전트 세션을 한 번에 종료할 수 있습니다. Codex나
Claude Code가 시작한 프로세스에는 세션과 프로젝트가 표시되며, 저장 공간 보기에서는
디스크를 많이 차지하는 캐시를 찾을 수 있습니다.

에이전트 세션마다 전용 페이지가 있습니다.
- 세션이 작업 중인지, 입력을 기다리는지.
- CPU와 메모리, Git 브랜치와 변경 사항, 개발 서버가 수신 대기하는 포트.
- 세션이 남긴 프로세스, 폴더와 대화 기록이 차지하는 디스크 용량.

세션을 CPU나 메모리 순으로 정렬할 수 있으며, **⌘J**를 누르거나 세션을 이중
클릭하면 그 세션이 실행 중인 Ghostty, Terminal, iTerm2 탭으로 이동합니다.
[자세히](docs/LIQUIDSCOPE.ko.md)

<img src="Assets/Screenshots/liquidscope-stop-tree.gif" alt="LiquidScope: 실행 중인 swift 빌드를 검색해 프로세스 트리를 선택하고 종료" width="760">

### 작업 표시줄에 포인터 올리기: CPU, 메모리, 에이전트 할당량

<img src="Assets/Screenshots/hover-drawers.png" alt="작업 표시줄에 포인터를 올리면 열리는 서랍: 에이전트 세션의 빌드가 맨 위에 있는 CPU, 메모리, 프로필별 Codex와 Claude 남은 사용량과 초기화 시간" width="640">

CPU나 RAM에 포인터를 올리면 실시간 차트와 사용량이 가장 많은 다섯 항목이 나타나며,
에이전트 세션의 프로세스는 그 세션 아래에 묶입니다. Codex나 Claude에 포인터를
올리면 프로필마다 주간 및 5시간 기준 남은 사용량과 초기화 시간을 보여 줍니다.
Codex는 턴이 끝나자마자 갱신되고, 할당량은 새로 고침하지 않아도 초기화 시간에 맞춰
넘어갑니다. 수치를 클릭하면
LiquidScope나 해당 에이전트 앱이 열립니다.

### 영역: Mac을 위한 FancyZones

<img src="Assets/Screenshots/zones-snap-span.gif" alt="Shift-드래그로 Terminal을 영역에 맞추고, Shift와 Control로 Finder를 두 영역에 걸치기" width="760">

Shift를 누른 채 윈도우를 드래그하면 영역에 맞춰집니다. Control도 함께 누르면
여러 영역에 걸칩니다. 메뉴 막대 아이콘의 **이 디스플레이에서 영역 편집…**으로 화면
위에서 직접 영역을 그리세요. 클릭하여 구분선을 추가하고, 드래그하여 크기를 바꾸고,
×나 이중 클릭으로 삭제할 수 있으며, 편집할 때마다 그 디스플레이의 윈도우가 따라
움직입니다. 디스플레이마다 다른 레이아웃을 쓸 수 있고, 편집기에는 지금 어느
디스플레이를 편집 중인지 표시됩니다. [자세히](docs/WINDOW_MANAGEMENT.ko.md)

<img src="Assets/Screenshots/zone-editor.gif" alt="화면 위 영역 편집기: 구분선 추가, 드래그, ×로 삭제, 윈도우가 실시간으로 따라 움직임" width="760">

<sub>실제 앱에서 녹화했습니다.</sub>

### 그 밖의 새 기능

- **윈도우 명령과 워크스페이스.** 절반 배치, 최대화, 다른 디스플레이로 보내기
  단축키와 실행 취소를 지원합니다. 워크스페이스를 저장하고 데스크탑마다 레이아웃을
  둘 수 있습니다. 기본으로 켜져 있으며 **설정 → 윈도우**에서 끌 수 있습니다.
- **즉시 재생되는 닫기 애니메이션.** 가운데 클릭, Cmd-W, Cmd-Q 중 어떤 방법으로
  닫아도 작업 표시줄에서 닫기 애니메이션이 바로 재생됩니다.
- **4K에 맞춘 작업 표시줄 크기.** 고밀도 외장 디스플레이에서는 27인치 QHD와 같은
  물리적 크기로 커지며, 디스플레이별 배율도 지정할 수 있습니다.
- **터미널 탭.** Ghostty나 Terminal 윈도우를 Option-클릭해 탭을 고릅니다.
- **전체 화면 제어.** 전체 화면 미디어에서만 작업 표시줄을 숨기거나, 화면
  가장자리에서 불러오도록 선택할 수 있습니다.
- **더 안정적인 윈도우 추적.** Chrome 웹 앱(PWA)을 안정적으로 감지하고,
  디스플레이가 깨어난 뒤에도 작업 표시줄 클릭이 동작하며, 디스플레이를 다시
  연결해도 레이아웃이 유지됩니다.

## 소개

![LiquidBar 워드마크](Assets/Brand/liquidbar-brand-bar-transparent.png)

LiquidBar는 Mac 고급 사용자가 늘 아쉬워하던 윈도우 제어 경험을 제공합니다.
제대로 된 작업 표시줄, 큰 윈도우 썸네일, Windows Alt-Tab에 가까운 전환 동작,
시스템 표시기, 세밀한 설정을 macOS의 기본 사용 흐름을 해치지 않고 자연스럽게
더합니다.

## 처음부터 열린 설계

많은 macOS 작업 표시줄 유틸리티는 비공개 소스이면서 손쉬운 사용, 화면 기록,
입력 모니터링 같은 강력한 권한을 요청합니다. LiquidBar는 반대로 접근합니다.
코드를 직접 확인할 수 있고, 릴리스 과정은 문서화되어 있으며, 권한에 민감한
구성 요소는 검토, 빌드, 비활성화가 쉽도록 작은 단위로 분리되어 있습니다.

LiquidBar는 이런 사용자를 위해 만들어졌습니다.

- 가려진 윈도우와 최소화된 윈도우까지 다루는, macOS용 제대로 된 작업 표시줄이
  필요한 사용자
- 손에 익은 macOS의 `Cmd-Tab` 조작은 유지하면서 Windows Alt-Tab 같은 윈도우 전환을
  원하는 사용자
- 큰 윈도우 썸네일과 클릭 선택 방식의 전환기를 원하는 사용자
- macOS와 겉돌지 않고 최신 macOS에 자연스럽게 어울리는 작업 표시줄을 원하는 사용자
- 직접 편집하고 테스트하고 확장할 수 있는 설정을 원하는 사용자
- 미디어 컨트롤 같은 향후 플러그인을 위한 열린 기반을 원하는 사용자

## 하이라이트

### 윈도우 중심 Cmd-Tab

![LiquidBar Cmd-Tab 전환기 애니메이션](Assets/Screenshots/cmd-tab-switcher.gif)

LiquidBar는 `Cmd-Tab`을 앱 전환기가 아니라 윈도우 전환기로 바꿉니다. 큰 썸네일,
최근 사용 순서(MRU) 기반 왕복 전환, `Cmd-Shift-Tab` 역방향 이동, 클릭 선택,
그리고 가로형, 정사각형, 세로형 윈도우에 맞춰지는 카드 레이아웃을 지원합니다.

### macOS에 어울리는 작업 표시줄

![LiquidBar 작업 표시줄 모드](Assets/Brand/liquidbar-taskbar-showcase-zoom.png)

LiquidBar는 윈도우 제목 표시, 아이콘 전용 모드, 앱 그룹, 고정 앱, 사용자 항목,
런처/검색 항목, 디스플레이별 패널을 지원합니다. 기본값은 윈도우 제목을 표시하는
전체 너비 32 px 하단 작업 표시줄이며, 투명한 Liquid Glass, 윤곽선 앱 스택, 간결한
CPU·RAM 표시를 사용합니다.

### 오른쪽 클릭 메뉴

<img src="Assets/Screenshots/taskbar-context-menu.png" alt="LiquidBar 작업 표시줄 오른쪽 클릭 메뉴" width="260">

윈도우를 오른쪽 클릭하면 이름 변경, 색상 적용, 닫기, 고정, 작업 표시줄에서 숨기기,
설정 파일 다시 불러오기, 설정 열기를 바로 실행할 수 있습니다. 윈도우 동작은 위쪽에,
앱 공통 동작은 아래쪽에 배치됩니다.

### 시스템 표시기

![LiquidBar 시스템 표시기](Assets/Brand/liquidbar-system-indicators-showcase.png)

CPU, GPU, 메모리, 온도, Codex, Claude Code 표시기를 작업 표시줄 안에 둘 수
있습니다. Codex와 Claude는 각각 켜고 끄거나 순서를 바꿀 수 있는 앱 아이콘
타일입니다. 남은 사용량을 한눈에 보여 주고, 포인터를 올리면 할당량 구간과
초기화 시간을 표시하며, 클릭하면 해당 앱을 엽니다. Claude는 기존 Claude Code 상태
표시줄을 유지하면서 **설정 → 모양 → 시스템 표시기 → Claude 연동**에서
연결할 수 있습니다. 자세한 내용은
[AI 사용량 표시기](docs/AI_USAGE_INDICATORS.ko.md)를 참고하세요.

### 설정

<img src="Assets/Screenshots/preferences-appearance.png" alt="LiquidBar 모양 설정" width="560">

v1의 동작 대부분은 JSON을 직접 편집하지 않고도 조정할 수 있습니다. 작업 표시줄
크기, 아이콘 크기, 글래스 스타일, 포인터 강조, 시각적 깊이, 애니메이션, 표시기,
멀티 모니터 동작, 언어, 미리보기, 권한, 진단, 플러그인을 설정에서 관리할
수 있습니다. 설정 항목에 포인터를 올리면 그 항목이 하는 일이 바로 나타나고, 각 탭
아래쪽의 **?** 버튼을 누르면 그 탭 전체에 대한 설명을 볼 수 있습니다.

## 기능

- **네이티브 작업 표시줄:** 하단, 상단, 왼쪽, 오른쪽 AppKit 패널을 사용하며,
  화면 전체를 계속 다시 그리는 방식이 아니라 유지형 Core Animation 렌더링을
  사용합니다.
- **윈도우 제어:** 작업 표시줄에서 윈도우 포커스, 가리기, 최소화, 닫기, 순환,
  그룹화와 가려지거나 최소화된 윈도우 표시를 처리할 수 있습니다. 가운데
  클릭, Cmd-W, Cmd-Q 중 어떤 방법으로 닫아도 윈도우가 닫히는 즉시 닫기
  애니메이션이 재생됩니다.
- **컨텍스트 메뉴:** 작업 표시줄 항목을 오른쪽 클릭해 윈도우 동작, 고정, 숨기기,
  설정 파일 다시 불러오기, 설정 열기, 종료를 바로 실행할 수 있습니다.
- **키보드 전환기:** 기본값은 `Cmd-Tab`이며, `Cmd-Shift-Tab` 역방향 이동,
  클릭 선택 썸네일, 모든 디스플레이 범위, 최근 사용 순서(MRU) 기반 왕복 전환을
  지원합니다.
- **큰 썸네일:** 전환기가 빠르게 열리도록 최적화된 정적 ScreenCaptureKit 썸네일을
  사용하며, 백그라운드에서 계속 캡처하지 않습니다.
- **아이콘 전용 전환기:** 일반 설정에서 **전환기에 윈도우 썸네일 표시**를
  끄면 앱 아이콘과 윈도우 제목으로 전환합니다. 작업 표시줄에서 포인터를 올렸을 때
  나타나는 미리보기는 별도로 설정합니다.
- **Liquid Glass 외관:** 네이티브 비브런시와 머티리얼 배경, 글래스 타일 효과,
  포인터 반응, 포커스 표시를 최신 macOS에 맞게 조정했습니다.
- **시스템 표시기:** CPU, GPU, RAM, 선택 사항인 온도와 서로 독립적인 Codex 및
  Claude Code 남은 사용량 타일을 간결한 표시 방식으로 보여 줍니다. 시스템 표시기에 포인터를
  올리면 실시간 그래프와 관련 측정값이 나타납니다. CPU와 RAM은 포인터가 다가올 때
  한 번 요청하는 공유 샘플로 사용량 상위 다섯 항목을 함께 보여 줍니다. 로컬 세션
  기록으로 에이전트를 확인할 수 있으면 해당 행에 세션과 그 하위 프로세스가
  포함됩니다. Claude나 Codex에 포인터를 올리면 프로필별 사용량을 확인할 수
  있습니다. 자세한 내용은 [AI 사용량 표시기](docs/AI_USAGE_INDICATORS.ko.md)를
  참고하세요.
- **LiquidScope**: CPU, GPU, RAM 표시기를 클릭하면 프로세스
  검사기가 열립니다. 앱별 묶음, 하위 트리 합계를 보여 주는 **Tree** 보기,
  **Stop Tree**(트리 전체 중지), 에이전트 세션, 저장 공간 점검을 지원합니다.
  Codex와 Claude Code 세션마다 상태, 리소스, Git 상태, 수신 대기 포트, 남은
  프로세스, 디스크 사용량을 보여 주는 개요가 있고, 터미널 탭으로 바로 이동할 수
  있습니다. 자세한 내용은 [LiquidScope](docs/LIQUIDSCOPE.ko.md)를 참고하세요.
- **멀티 모니터 지원:** 모든 디스플레이, 주 디스플레이만, 또는 디스플레이별
  윈도우 동작을 선택할 수 있습니다. 32인치 4K를 기본 해상도로
  쓰는 것처럼 픽셀 밀도가 높은 외장 디스플레이에서는 27인치 QHD와 비슷한 실제
  크기가 되도록 작업 표시줄이 커집니다. **설정 → 일반**에서 **고밀도 외장
  디스플레이(예: 4K)에서 작업 표시줄 확대**를 끄거나, `display_bar_scales`로
  디스플레이 이름별 배율을 지정할 수 있습니다. 예: `[{"name": "Studio Display", "scale": 1.25}]`.
- **윈도우 관리** *(기본값 켜짐)*: 절반 배치, 최대화, 디스플레이
  사이 윈도우 보내기 단축키, Shift-드래그로 영역에 맞추기(Shift+Control로 여러
  영역에 걸치기), 전체 화면 영역 편집기(메뉴 막대 아이콘의 **이 디스플레이에서 영역 편집…**으로 열기), 저장된 워크스페이스, 데스크탑별 레이아웃을
  제공합니다. 자세한 내용은 [윈도우 관리](docs/WINDOW_MANAGEMENT.ko.md)를
  참고하세요.
- **전체 화면:** **설정 → 일반**의 **전체 화면** 설정은 기본적으로 전체 화면이
  덮은 디스플레이에서 작업 표시줄을 숨깁니다. 브라우저와 재생 앱은 보호하면서
  일반 앱에서만 가장자리에서 불러오도록 하거나, 모든 앱에서 가장자리에서
  불러오도록 선택할 수 있습니다. 브라우저 보호는 동영상뿐 아니라 전체 화면 브라우징에도
  적용됩니다. **전체 화면 미디어에서만 숨기기**를 선택하면 일반
  전체 화면 앱과 브라우저에서도 작업 표시줄이 계속 보입니다. 전용 재생 앱,
  브라우저의 별도 플레이어 화면, 브라우저 윈도우를 가득 채우고 손쉬운 사용으로 인식할 수 있는 동영상을
  미디어로 인식합니다. 동영상 요소를 가리는 사이트에서는 작업 표시줄이 계속 보일
  수 있습니다. 전체 화면인 동안 각 디스플레이는 마지막 데스크탑 윈도우 목록을
  유지합니다. 다시 실행한 뒤에도 이 목록을 복원하기 위해 LiquidBar는 윈도우 ID와
  번들 식별자를 로컬에 저장하고 실제 윈도우와 대조합니다. 이를 위해서는
  LiquidBar가 해당 데스크탑을 먼저 본 적이 있어야 합니다. Spaces 자체는 여전히
  macOS가 관리합니다. 메뉴 막대 아래까지 최대화된 윈도우만으로는 전체 화면 정책이
  적용되지 않습니다.
- **사용자 항목:** 고정 앱, 파일, 폴더, URL, 스페이서, 런처 항목, 사용자 정의
  탭 그룹을 지원합니다.
- **안정적인 고정 앱:** v1 기본값은 전역 고정 앱입니다. macOS가 이 용도에 맞는
  완전히 신뢰할 수 있는 공개 Spaces API를 제공하지 않기 때문에 Space별 고정 앱은
  아직 실험적 기능입니다.
- **플러그인 기반:** 미디어 컨트롤 스타일 타일을 포함한 향후 확장을 위해
  실험적인 제공자 및 플러그인 런타임이 포함되어 있습니다.

## 기본 단축키 및 조작

| 동작 | 기본값 |
| --- | --- |
| 전환기 열기 / 다음 윈도우 | `Cmd-Tab` |
| 전환기에서 이전 윈도우 | `Cmd-Shift-Tab` |
| 전환기에서 포인터를 올리거나 클릭한 항목 선택 | 마우스 클릭 |
| 작업 표시줄에서 윈도우 순환 | 작업 표시줄 위에서 스크롤 |
| Ghostty 또는 Terminal의 탭 선택 | 윈도우나 앱 그룹을 Option-클릭하거나, 오른쪽 클릭한 뒤 **터미널 탭 선택…** 선택 |
| 작업 표시줄 윈도우 닫기 | 해당 항목을 가운데 클릭 |
| 설정 열기 | 메뉴 막대 아이콘 또는 작업 표시줄 컨텍스트 메뉴 |
| 윈도우를 영역에 맞추기 | 제목 막대를 드래그하는 동안 Shift 누르기 |
| 여러 영역에 걸치기 | 드래그하는 동안 Shift와 Control 누르기 |
| 윈도우 명령 | `⌃⌥←/→/↑/↓`, `⌃⌥⇧` + 화살표, 실행 취소 `⌃⌥⌘Z`. [윈도우 관리](docs/WINDOW_MANAGEMENT.ko.md#윈도우-명령) 참고 |
| 에이전트 세션의 터미널 탭으로 이동 | LiquidScope에서 `⌘J` 또는 세션을 이중 클릭 |

전환기 단축키는 설정할 수 있습니다. LiquidBar가 `Cmd-Tab`을 가로채지 않게 하려면
설정에서 `switcher_hotkey`를 바꾸거나 `switcher_enabled`를 끄면 됩니다.

## 권한과 신뢰

LiquidBar는 기능 조합에 따라 일부 권한 없이도 실행할 수 있습니다. 다만 전체 작업
표시줄 및 전환기 경험을 사용하려면 macOS 개인정보 보호 권한이 필요합니다.

- **손쉬운 사용**은 윈도우 포커스, 가리기, 최소화, 닫기와 같은 윈도우 동작, 그리고
  작업 표시줄에 맞춘 윈도우 크기 조정(선택 사항)에 사용합니다. 윈도우 명령, 영역 맞추기, 워크스페이스
  복원도 윈도우를 이동하고 크기를 바꾸는 데 이 권한을 사용합니다. 영역을 켜 두면
  LiquidBar는 Shift-드래그를 감지하기 위해 마우스 버튼과 보조 키 이벤트를 전역으로
  감시합니다. 키 입력은 기록하지 않습니다.
- **화면 기록**은 미리보기와 전환기용 윈도우 썸네일을 캡처하는 데 사용합니다.
  LiquidBar는 지속적인 녹화 루프가 아니라 정적 썸네일을 사용합니다.
- **입력 모니터링**은 macOS가 먼저 처리하는 키 입력을 LiquidBar의 전역 단축키가
  먼저 받아야 할 때만 사용합니다. 대표적인 예가 `Cmd-Tab`입니다.
- **자동화** 권한 요청은 다른 앱을 제어하는 선택적 제공자/미디어 컨트롤 동작을
  사용할 때, 그리고 LiquidScope가 Ghostty, Terminal, iTerm2에서 에이전트 세션의
  탭을 선택할 때 나타날 수 있습니다.

그 밖의 시스템 관련 기능은 범위가 더 제한적입니다. Codex와 Claude 타일은 사용량
비율만 읽고([AI 사용량 표시기](docs/AI_USAGE_INDICATORS.ko.md) 참고), 데스크탑
레이아웃은 macOS Spaces 설정을 읽습니다. 업데이트 확인은 공식
`gradigit/LiquidBar` 저장소의 GitHub 릴리스 메타데이터만 읽고, 로그인 시 실행은
사용자가 확인할 수 있는 LaunchAgent를 사용하며, Dock 자동 숨김은 해당 설정을
켰을 때만 표준 macOS Dock 설정을 변경합니다.

이 권한들은 강력합니다. LiquidBar의 장점은 오픈 소스라는 데 있습니다. 코드를
검토하고, 직접 빌드하고, 릴리스 산출물을 확인하고, 사용하지 않는 기능을 끌 수
있습니다. 같은 시스템 접근 권한을 요청하는 비공개 소스 작업 표시줄보다 훨씬
검증하기 쉬운 신뢰 모델입니다.

## 요구 사항

- macOS 26 이상
- 소스 빌드용 Swift 6.2 이상
- Xcode 명령줄 도구

## 설치

[GitHub Releases](https://github.com/gradigit/LiquidBar/releases/latest)에서
최신 DMG를 내려받아 열고, `LiquidBar.app`을 Applications 폴더로 옮긴 뒤
Applications에서 LiquidBar를 실행하세요.

처음 실행할 때는 사용하는 기능에 필요한 권한만 허용하면 됩니다. 윈도우 제어에는
손쉬운 사용, 썸네일에는 화면 기록, `Cmd-Tab` 전환기에는 입력 모니터링 권한이
필요합니다. 설치하기 전에 [권한과 신뢰](#권한과-신뢰)와
[릴리스 신뢰](#릴리스-신뢰)를 확인하세요.

확인되지 않은 개발자의 앱이라 열 수 없다는 메시지가 나타나면 **시스템 설정 →
개인정보 보호 및 보안**을 열고 LiquidBar에 관한 메시지까지 스크롤한 뒤 **그래도
열기**를 클릭하세요. LiquidBar는 Apple의 공증을 받지 않았으므로 직접 다운로드한
뒤에는 이 과정이 필요합니다.

### 업데이트

메뉴 막대 아이콘의 **업데이트 확인…** 또는 설정 → 정보에서 업데이트를 확인하세요.
`v2.0.3`부터는 LiquidBar가 업데이트를 다운로드해 자체 서명 인증서로 확인한 뒤 앱을
교체하고 다시 실행하며, 허용한 권한도 그대로 유지됩니다.

이전 버전에서 `v2.0.3`으로 올릴 때는 한 번 더 직접 다운로드해야 하고, 권한도 한 번씩
다시 허용해야 합니다. 이전 릴리스는 버전마다 서명이 달랐기 때문입니다. 권한이 켜져
있는데도 동작하지 않으면 LiquidBar를 종료하고 아래 명령을 실행한 뒤 다시 여세요.

```sh
tccutil reset Accessibility com.gradigit.LiquidBar
tccutil reset ScreenCapture com.gradigit.LiquidBar
tccutil reset ListenEvent com.gradigit.LiquidBar
```

## 빌드 및 실행

소스에서 실행:

```sh
swift build
swift test -c debug
swift run LiquidBar
```

`swift run`으로 실행하면 번들에 포함되는 LiquidScope 검사기 없이 작업 표시줄만
시작됩니다. LiquidScope까지 포함하려면 아래와 같이 앱 번들을 빌드하세요.

윈도우를 열지 않는 콘솔 점검입니다. 다른 작업을 계속하면서 실행하기 좋습니다.

```sh
./scripts/check_headless.sh      # 작업 표시줄, 영역, 사용량 파싱 등
./scripts/check_scope.sh         # LiquidScope 수집기와 프로세스 귀속
./scripts/check_scope_view.sh    # LiquidScope 표와 트리 보기(화면 밖 렌더링)
```

실제 릴리스 모드 앱 번들을 로컬에서 빌드:

```sh
LIQUIDBAR_CREATE_DMG=1 LIQUIDBAR_CREATE_ZIP=0 ./scripts/build_release_app.sh
open build/release/LiquidBar.app
```

릴리스 빌더는 `build/release/LiquidBar-2.0.5.dmg`를 만들 수 있습니다. 공식 릴리스는
Apple 인증서가 아닌 LiquidBar 자체 인증서로 서명하므로, 직접 다운로드하면 macOS
Gatekeeper 경고가 표시됩니다. 자세한 내용은 `docs/RELEASE.md`를 참고하세요.

개발용 테스트 번들은 로컬 TCC 초기화와 권한 재부여 워크플로를 위해 남아 있지만,
릴리스 산출물은 아닙니다.

```sh
./scripts/build_test_app.sh
open -a "$HOME/Applications/LiquidBar Test.app"
```

## 설정 파일

설정 파일은 다음 위치에 저장됩니다.

```text
~/Library/Application Support/LiquidBar/config.json
```

유용한 설정 명령:

```sh
swift run LiquidBar -- --print-config-path
swift run LiquidBar -- --print-default-config
swift run LiquidBar -- --write-default-config
```

기본 설정은 윈도우 제목을 표시하는 전체 너비 작업 표시줄, 오른쪽 정렬 시스템
표시기(CPU와 RAM, 사용량 정보가 있으면 Codex와 Claude 타일), 모든 디스플레이를
대상으로 하는 `Cmd-Tab` 전환기, 윈도우 명령과 영역, 투명한 Liquid Glass 스타일을 켭니다.
개발용 성능 로깅은 기본적으로 꺼져 있습니다.

앱 언어는 **설정 → 일반 → 시스템 → 언어**에서 바꿀 수 있습니다. 시스템
설정 따르기, 영어, 한국어 중에서 선택할 수 있습니다.

개발이나 테스트 중 설정과 상태 파일을 분리하려면 `LIQUIDBAR_CONFIG_DIR`을
지정하세요.

```sh
LIQUIDBAR_CONFIG_DIR="$(mktemp -d)" swift run LiquidBar
```

## 문서

- `CONTRIBUTING.md`: 기여 워크플로
- `SECURITY.md`: 보안 제보, 권한, 릴리스 신뢰 모델
- `docs/START_HERE.md`: 새 세션 온보딩 패킷
- [`docs/WINDOW_MANAGEMENT.ko.md`](docs/WINDOW_MANAGEMENT.ko.md): 윈도우 명령, 영역, 영역 편집기, 데스크탑 레이아웃
- [`docs/LIQUIDSCOPE.ko.md`](docs/LIQUIDSCOPE.ko.md): 번들에 포함된 프로세스 검사기
- [`docs/AI_USAGE_INDICATORS.ko.md`](docs/AI_USAGE_INDICATORS.ko.md): Codex 및 Claude 사용량 타일과 Claude 상태 표시줄 연동
- `docs/ARCHITECTURE.md`: 소스 맵과 런타임 흐름
- `docs/DEVELOPMENT.md`: 로컬 설정과 일반 개발 명령
- `docs/TESTING.md`: SwiftPM, UI, 시각 회귀, 릴리스 중심 테스트 흐름
- `docs/PERFORMANCE.md`: 로컬 성능 캡처와 A/B 비교 워크플로
- `docs/RELEASE.md`: 릴리스 패키징, 서명, 공증, 참고 사항
- `docs/MAINTAINER_NOTES.md`: 저장소 위생과 문서 정책

## 릴리스 신뢰

공식 업데이트 메타데이터와 바이너리 릴리스는 반드시 다음 위치에서 제공되어야
합니다.

```text
https://github.com/gradigit/LiquidBar/releases
```

이 저장소에서 명시적으로 연결하지 않은 비슷한 이름의 저장소나 패키지 미러에서
릴리스 자산을 설치하지 마세요. 공식 산출물은 문서화된 릴리스 과정까지 추적할 수
있어야 합니다. `v2.0.3`부터 릴리스는 하나의 자체 서명 인증서로 서명됩니다. 설치된
앱을 확인하려면 다음을 실행하세요.

```sh
codesign --verify --deep --strict -R='identifier "com.gradigit.LiquidBar" and certificate leaf = H"D07D3875C3A0BD3DD9E5E668AAE7B16BF2058839"' /Applications/LiquidBar.app
```

## 상태

현재 릴리스는 `v2.0.5`입니다. 멈칫거림을 없애고, 작업 표시줄이 가득 차도 항목 순서를
바꿀 수 있습니다. [v2.0.5 릴리스 노트](docs/RELEASE_NOTES_v2.0.5.ko.md)를 참고하세요.
`v2.0.4`부터는 최소화한 윈도우가 작업 표시줄에 흐리게 남습니다. `v2.0.3`부터는 앱이
업데이트를 직접 설치하고 권한도 유지합니다. `v2.0.0`은 LiquidScope, 윈도우 관리(명령, 영역과 영역 편집기,
워크스페이스와 데스크탑 레이아웃), 고밀도 디스플레이용 작업 표시줄 배율, 즉시
재생되는 닫기 애니메이션, 실시간 Codex 사용량을 추가했으며, 윈도우 명령이 켜진,
윈도우 제목을 표시하는 전체 너비 작업 표시줄을 기본값으로 바꿨습니다.
[v2.0.0 릴리스 노트](docs/RELEASE_NOTES_v2.0.0.ko.md)를 참고하세요.

바이너리는 자체 서명되어 있으며 Apple의 공증은 받지 않았습니다. 사이드바 모드, 제공자
플러그인, Space별
고정, 윈도우 배치 기억 기능은 아직 실험적입니다.

## 라이선스

LiquidBar는 MIT License로 배포됩니다. 자세한 내용은 `LICENSE`를 참고하세요.

# LiquidBar v2.0.2

LiquidBar v2.0.2는 전체 화면과 Space 전환 문제를 고치고 도움말이 바로 나타나게 한
릴리스입니다.

## 수정 사항

- 전체 화면 설정이 "가장자리에서 불러오기" 옵션일 때, 전체 화면 앱으로 전환하면 작업 표시줄이
  잠깐 나타나던 문제와 데스크탑으로 돌아오면 잠깐 숨겨져 있던 문제를 고쳤습니다.
- 전체 화면 앱과 데스크탑 사이를 빠르게 전환해도 작업 표시줄이 멈추지 않습니다.
  작업 표시줄에 맞춰 윈도우를 조정할 때 전체 화면 애니메이션 중인 앱을 최대 약
  6초까지 기다리던 것을, 이제 앱마다 최대 0.25초만 기다리고 느린 앱은 잠시
  건너뜁니다. LiquidBar의 모든 손쉬운 사용 요청은 최대 1초로 제한됩니다.
- Google Meet 통화처럼 Chrome 탭을 전체 화면으로 띄우면 작업 표시줄에 항목이 여러 개
  나타나던 문제를 고쳤습니다. Chrome의 도구 막대 조각이 별도 윈도우로 표시되었습니다.
- QuickHUD가 대기시켜 둔 예비 윈도우가 작업 표시줄과 전환기에 나타나지 않으며,
  작업 표시줄 회피로 옮겨지지도 않습니다.

## 변경 사항

- 설정의 도움말이 포인터를 올리는 즉시 나타나고 포인터가 벗어나는 즉시 사라집니다.
- LiquidScope 사이드바에서 에이전트 세션에 포인터를 올리면 제목, 상태, 모델, 브랜치와
  폴더, CPU, 메모리, 프로세스, 실행 시간, 터미널 단축키를 요약해 보여 줍니다.

## 검증

- `swift test -c debug`: 테스트 765개 통과
- `scripts/check_headless.sh`, `scripts/check_scope.sh`, `scripts/check_scope_view.sh`:
  모든 검사 통과
- `LIQUIDBAR_CODESIGN_IDENTITY=-`로 릴리스 앱 번들과 DMG 빌드
- `codesign --verify --strict --verbose=2 build/release/LiquidBar.app`
- `hdiutil verify build/release/LiquidBar-2.0.2.dmg`

## 알려진 제한 사항

"전체 화면 미디어에서만 숨기기"에서는 전체 화면 윈도우가 동영상을 재생 중인지 확인되기
전까지 작업 표시줄이 잠깐 보일 수 있습니다. 그 밖에는
[v2.0.0](RELEASE_NOTES_v2.0.0.ko.md#알려진-제한-사항)과 같습니다. DMG는 ad-hoc
서명 상태이며, Developer ID 서명과 공증은 제공되지 않습니다.

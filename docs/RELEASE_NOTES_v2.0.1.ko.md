# LiquidBar v2.0.1

LiquidBar v2.0.1은 `v2.0.0`의 설정 화면과 한국어 표현을 다듬은 릴리스입니다.

## 변경 사항

- 모든 설정에 그 설정이 하는 일을 설명하는 도움말이 표시됩니다. 설정의 각 탭에는
  탭 내용을 요약해 주는 **?** 버튼이 있습니다.
- 데스크탑 및 레이아웃 배지는 이제 설정 → 윈도우의 **작업 표시줄에 데스크탑과
  레이아웃 표시**(`show_desktop_badge`)로 켜고 끄며, 기본값은 꺼짐입니다. 이전에는
  워크스페이스 및 영역 안에서 워크스페이스마다 켜는 옵션이었습니다.
- 제공자 설정은 플러그인 타일에만 적용되므로, 플러그인을 켜지 않으면 비활성화됩니다.
- 설정 창이 더 이상 가로로 스크롤되지 않습니다.
- 앱 안의 한국어 문구와 한국어 문서를 자연스러운 표현과 일관된 용어로 다듬었습니다.
  투명 유리 스타일이 "지우기"로 표시되던 문제도 고쳤습니다.

## 검증

- `swift test -c debug`: 테스트 756개 통과
- `scripts/check_headless.sh`: 모든 검사 통과
- `LIQUIDBAR_CODESIGN_IDENTITY=-`로 릴리스 앱 번들과 DMG 빌드
- `codesign --verify --strict --verbose=2 build/release/LiquidBar.app`
- `hdiutil verify build/release/LiquidBar-2.0.1.dmg`

## 알려진 제한 사항

[v2.0.0](RELEASE_NOTES_v2.0.0.ko.md#알려진-제한-사항)과 같습니다. DMG는 ad-hoc
서명 상태이며, Developer ID 서명과 공증은 제공되지 않습니다.

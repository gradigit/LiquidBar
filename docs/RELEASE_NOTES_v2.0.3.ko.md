# LiquidBar v2.0.3

LiquidBar v2.0.3부터는 업데이트가 간편해집니다. 앱이 업데이트를 직접 설치하고, 허용한
권한도 그대로 유지됩니다.

## 이 버전으로 업데이트하기

이번 버전까지는 직접 설치해야 하며, macOS가 권한을 한 번씩 다시 요청합니다. 다음
업데이트부터는 두 과정 모두 필요하지 않습니다.

1. LiquidBar를 종료하고 DMG를 연 뒤 LiquidBar를 응용 프로그램으로 드래그하세요.
2. 앱을 여세요. macOS가 차단하면 **시스템 설정 → 개인정보 보호 및 보안**에서
   **그래도 열기**를 클릭하세요.
3. 손쉬운 사용, 화면 기록, 입력 모니터링 권한을 허용한 뒤 LiquidBar를 종료했다가 다시
   여세요.

권한이 켜져 있는데도 동작하지 않으면 LiquidBar를 종료하고 터미널에서 다음을 실행한 뒤
다시 여세요.

```sh
tccutil reset Accessibility com.gradigit.LiquidBar
tccutil reset ScreenCapture com.gradigit.LiquidBar
tccutil reset ListenEvent com.gradigit.LiquidBar
```

## 변경 사항

- **설치 후 다시 실행.** 업데이트 확인에서 업데이트를 다운로드하고 검증한 뒤 앱을 교체해
  다시 엽니다. 이전 버전은 휴지통으로 옮겨집니다. 검증에 하나라도 실패하면 아무것도
  변경하지 않습니다.
- **업데이트해도 권한이 유지됩니다.** 이제 모든 릴리스를 같은 인증서로 서명합니다. 이전
  릴리스는 macOS에 매번 다른 앱으로 보였기 때문에, 업데이트하면 권한이 켜져 있어도
  썸네일, 윈도우 명령, 전환기가 동작하지 않았습니다.
- 서명이 바뀌면 LiquidBar가 자신의 오래된 권한 항목을 지워 macOS가 다시 요청할 수 있게
  합니다.
- Cmd-Tab 전환기가 사용 중인 디스플레이에 열리고 그 자리에 머뭅니다. 이전에는 선택한
  윈도우를 따라 디스플레이 사이를 옮겨 다녔습니다.

## 검증

- `swift test -c debug`: 테스트 775개 통과
- `scripts/check_headless.sh`: 모든 검사 통과
- `LIQUIDBAR_CODESIGN_IDENTITY=release`로 빌드
- `hdiutil verify build/release/LiquidBar-2.0.3.dmg`

## 알려진 제한 사항

인증서는 Apple이 아닌 LiquidBar 자체 인증서이고 앱은 공증을 받지 않았으므로, 직접
다운로드하면 macOS 경고가 계속 표시됩니다. 그 밖에는
[v2.0.2](RELEASE_NOTES_v2.0.2.ko.md#알려진-제한-사항)와 같습니다.

# LiquidBar v2.1.3

LiquidBar v2.1.3에서는 Claude와 Codex의 사용량이 잘못 표시되던 문제를 고쳤고, Codex 타일에
마우스를 올리면 모든 계정이 나타납니다.

## 업데이트

v2.0.3 이상에서는 **업데이트 확인**을 누른 뒤 **설치 후 다시 실행**을 선택하세요. 그보다
이전 버전이라면 이번 릴리스의 DMG로
[v2.0.3 안내](RELEASE_NOTES_v2.0.3.ko.md#이-버전으로-업데이트하기)를 한 번만 따라 하세요.

## 수정 사항: 예전 수치로 바뀌던 Claude 사용량

열려 있는 Claude Code 세션은 며칠 동안 쉬고 있어도 마지막 응답에서 받은 사용량을 계속
반복해서 알려 줍니다. LiquidBar가 이를 새 수치로 받아들여, 실제보다 훨씬 많이 남은 것으로
표시될 수 있었습니다. 이제 가장 최근 응답의 수치를 유지합니다.

## Codex 계정

다른 Codex 계정을 `~/.codex-<이름>` 폴더에 두고 쓰는 경우에 해당합니다.

- Codex 타일에 마우스를 올리면 Claude 타일처럼 계정마다 사용량과 초기화 시간이 나타납니다.
  로그아웃된 계정은 로그아웃됨으로 표시됩니다.
- 여러 계정이 하나의 세션 폴더를 함께 써도 한 계정의 사용량이 다른 계정의 것으로 표시되지
  않습니다.
- 타일은 가장 최근에 사용한 계정을 따라갑니다.

수치를 계정과 맞추는 방법과 저장하는 내용은 [AI 사용량 표시기](AI_USAGE_INDICATORS.ko.md)를
참고하세요.

## 검증

- `swift test -c debug`: 테스트 798개 통과
- `scripts/check_headless.sh`: 모든 검사 통과
- UI 자동화 테스트는 실행하지 않음
- `LIQUIDBAR_CODESIGN_IDENTITY=release`로 빌드
- `hdiutil verify build/release/LiquidBar-2.1.3.dmg`

## 알려진 제한 사항

[v2.1.1](RELEASE_NOTES_v2.1.1.ko.md#알려진-제한-사항)과 같습니다.

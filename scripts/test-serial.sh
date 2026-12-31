#!/bin/zsh
# 가상 포트(pty)로 시리얼 송수신을 테스트한다. 장치는 필요 없다.
# 앱 샌드박스는 pty를 열 수 없으므로, 테스트할 때만 pty(/dev/ttysNNN) 제어를 허용한 권한 파일로 서명한다.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate -q
TEST_RUNNER_WITHSHELL_TEST_SERIAL_PTY=1 xcodebuild test \
  -project WithShell.xcodeproj -scheme WithShell -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/SerialTest \
  -skipPackagePluginValidation -skipMacroValidation \
  -only-testing:WithShellTests/SerialPortTests \
  CODE_SIGN_ENTITLEMENTS="$PWD/WithShellTests/SerialTests.entitlements"

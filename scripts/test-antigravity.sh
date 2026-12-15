#!/bin/zsh
set -euo pipefail
quota_root="${0:A:h:h}"
if [[ -x /Library/Developer/CommandLineTools/usr/bin/swift ]]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
  export PATH="$DEVELOPER_DIR/usr/bin:$PATH"
fi
test_directory="$(mktemp -d /private/tmp/quotabar-agy-tests.XXXXXX)"
chmod +x "$quota_root/Tests/Fixtures/agy-success" "$quota_root/Tests/Fixtures/agy-hang" "$quota_root/Tests/Fixtures/agy-oversized" "$quota_root/Tests/Fixtures/agy-fail"
swiftc -swift-version 5 -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$quota_root/.build/test-module-cache" \
  "$quota_root/Xcode/CodexQuotaBar/AntigravitySupport.swift" \
  "$quota_root/Tests/AntigravitySupportTests.swift" -o "$test_directory/tests"
if [[ "${1:-}" == --live ]]; then "$test_directory/tests" --live
else "$test_directory/tests" "$quota_root/Tests/Fixtures"; fi

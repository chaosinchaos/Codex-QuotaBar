#!/bin/zsh
set -euo pipefail
quota_root="${0:A:h:h}"
if [[ -x /Library/Developer/CommandLineTools/usr/bin/swift ]]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
  export PATH="$DEVELOPER_DIR/usr/bin:$PATH"
fi
test_directory="$(mktemp -d /private/tmp/quotabar-tests.XXXXXX)"
swiftc -swift-version 5 -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$quota_root/.build/test-module-cache" \
  "$quota_root/Xcode/CodexQuotaBar/FullResetSupport.swift" \
  "$quota_root/Tests/FullResetSupportTests.swift" -o "$test_directory/tests"
"$test_directory/tests" "$@"

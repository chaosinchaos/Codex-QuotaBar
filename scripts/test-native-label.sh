#!/bin/zsh
set -euo pipefail
quota_root="${0:A:h:h}"
if [[ -x /Library/Developer/CommandLineTools/usr/bin/swift ]]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
  export PATH="$DEVELOPER_DIR/usr/bin:$PATH"
fi
test_directory="$(mktemp -d /private/tmp/quotabar-native-tests.XXXXXX)"
swiftc -swift-version 5 -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$quota_root/.build/module-cache" \
  "$quota_root/Xcode/CodexQuotaBar/AntigravitySupport.swift" \
  "$quota_root/Xcode/CodexQuotaBar/QuotaBarStatusLabel.swift" \
  "$quota_root/Tests/NativeMenuBarLabelTests.swift" -o "$test_directory/tests"
"$test_directory/tests" "$quota_root/Xcode/CodexQuotaBar/ProviderIcons" "$test_directory"
echo "Native label preview output: $test_directory"

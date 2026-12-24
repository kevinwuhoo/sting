#!/bin/bash
# Builds the tests, then runs every suite in its own process at the same time.
# (`swift test` works too; it is just slower, because it runs them one after another.)
set -uo pipefail
cd "$(dirname "$0")/.."
swift build --build-tests -q || exit 1
helper="$(dirname "$(xcrun --find swift)")/../libexec/swift/pm/swiftpm-testing-helper"
platform="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer"
products="$(swift build --show-bin-path)"
logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT

pids=() names=()
for target in CoreTests AppTests; do
  bundle="$products/$target.xctest/Contents/MacOS/$target"
  for suite in $(sed -nE 's/.*@Suite.* struct ([A-Za-z]+).*/\1/p' "Tests/$target"/*.swift); do
    # The variables go inside `timeout`, because macOS strips them from system programs.
    timeout 60 perl -e '$ENV{DYLD_FRAMEWORK_PATH} = "$ARGV[0]/Library/Frameworks"; $ENV{DYLD_LIBRARY_PATH} = "$ARGV[0]/usr/lib"; shift; exec @ARGV' \
      "$platform" "$helper" --test-bundle-path "$bundle" --filter "$target\.$suite/" "$bundle" --testing-library swift-testing >"$logs/$suite" 2>&1 &
    pids+=($!) names+=("$suite")
  done
done

failed=0
for i in "${!pids[@]}"; do
  wait "${pids[$i]}"; status=$?
  summary="$(grep -E 'Test run with' "$logs/${names[$i]}" | tail -1)"
  if [[ $status -ne 0 || -z "$summary" || "$summary" == *" 0 tests"* ]]; then
    failed=1
    echo "FAIL ${names[$i]} (exit $status)"
    grep -vE '^(◇|✔)' "$logs/${names[$i]}" | cut -c1-400 | head -40
  else
    echo "ok   ${names[$i]}: ${summary#* }"
  fi
done
exit $failed

#!/usr/bin/env bash
#
# Run the agent-lume test suite.
#
# Tries `swift test` (XCTest adapter over TestSpec), then always runs the
# hermetic `swiftc` verification runner, which executes the exact same
# TestSpec cases without going through SwiftPM. That fallback keeps the suite
# runnable on Command Line Tools installs where the SwiftPM manifest cannot
# link (see scripts/build.sh).
#
# Usage: ./scripts/test.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$ROOT/dist/.swiftc"
VERIFY="$WORK/agent-lume-verify"

FRAMEWORKS=(
  -framework AppKit
  -framework CoreGraphics
  -framework CoreImage
  -framework QuartzCore
  -framework Metal
  -framework IOKit
  -lsqlite3
)

mkdir -p "$WORK"

printf 'agent-lume tests\n'

# 1. Link the core module + static library once.
"$ROOT/scripts/build.sh" --module-only

# 2. Best effort: the XCTest path, when SwiftPM works on this toolchain.
if command -v swift >/dev/null 2>&1; then
  if swift test >"$WORK/xctest.log" 2>&1; then
    printf '  swift test  passed\n'
  else
    printf '  swift test  unavailable in this toolchain, using verification runner\n'
  fi
fi

# 3. Authoritative run: same TestSpec, no SwiftPM.
swiftc -O -swift-version 5 \
  -I "$WORK" -L "$WORK" -lAgentLumeCore \
  "$ROOT/Tests/AgentLumeCoreTests/TestKit.swift" \
  "$ROOT/Tests/AgentLumeCoreTests/TestSpec.swift" \
  "$ROOT/Verification/main.swift" \
  "${FRAMEWORKS[@]}" \
  -o "$VERIFY" >"$WORK/verify-build.log" 2>&1 || {
    echo "verification runner failed to compile:" >&2
    cat "$WORK/verify-build.log" >&2
    exit 1
  }

if ! "$VERIFY" | tee "$WORK/verify.log"; then
  echo "tests failed" >&2
  exit 1
fi

SUMMARY=$(grep -E '^Executed [0-9]+ test cases, [0-9]+ assertions, [0-9]+ failures$' "$WORK/verify.log" | tail -1 || true)

if [[ ! "$SUMMARY" =~ ^Executed\ ([0-9]+)\ test\ cases,\ ([0-9]+)\ assertions,\ ([0-9]+)\ failures$ ]]; then
  echo "could not parse test summary" >&2
  exit 1
fi

CASES="${BASH_REMATCH[1]}"
ASSERTIONS="${BASH_REMATCH[2]}"
FAILURES="${BASH_REMATCH[3]}"

printf '\n%d test cases, %d assertions, %d failures\n' "$CASES" "$ASSERTIONS" "$FAILURES"

if [[ "$FAILURES" -ne 0 ]]; then
  exit 1
fi

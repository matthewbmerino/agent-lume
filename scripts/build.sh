#!/usr/bin/env bash
#
# Build agent-lume into ./dist/agent-lume.
#
# Prefers SwiftPM (`swift build -c release`). If the installed Command Line
# Tools ship a broken PackageDescription dylib — symptom:
#   Undefined symbols ... PackageDescription.Package.__allocating_init
# — SwiftPM fails system-wide, so this script falls back to a direct `swiftc`
# compile of the same sources. Both paths build the same code.
#
# Usage:
#   ./scripts/build.sh            # build dist/agent-lume
#   ./scripts/build.sh --clean    # remove .build/ + dist/ first
#   ./scripts/build.sh --module-only   # internal: emit AgentLumeCore for tests

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="$ROOT/dist"
WORK="$DIST/.swiftc"
BIN="$DIST/agent-lume"
MODULE_DIR="$WORK"

# Discovery, never a hardcoded list: a new source file (or a new subdirectory
# such as Sources/AgentLumeEngine/ or Sources/AgentLumeCore/Setup/) is picked up
# with no script edit. The engine sources are compiled into the same module here
# — the swiftc fallback is a single-module build — which is exactly what the
# `#if canImport(AgentLumeEngine)` guard in AgentLumeCore/Exports.swift expects.
# `while read` + `find | sort` is Bash 3.2 safe — macOS ships /bin/bash 3.2,
# which has no mapfile/readarray.
CORE_SOURCES=()
while IFS= read -r file; do CORE_SOURCES+=("$file"); done \
  < <(find "$ROOT/Sources/AgentLumeEngine" "$ROOT/Sources/AgentLumeCore" -name '*.swift' -type f | LC_ALL=C sort)

APP_SOURCES=()
while IFS= read -r file; do APP_SOURCES+=("$file"); done \
  < <(find "$ROOT/Sources/agent-lume" -name '*.swift' -type f | LC_ALL=C sort)

if [[ ${#CORE_SOURCES[@]} -eq 0 || ${#APP_SOURCES[@]} -eq 0 ]]; then
  echo "no sources found under Sources/; nothing to build" >&2
  exit 1
fi

FRAMEWORKS=(
  -framework AppKit
  -framework CoreGraphics
  -framework CoreImage
  -framework QuartzCore
  -framework Metal
  -framework IOKit
  -lsqlite3
)

SWIFT_FLAGS=(-O -swift-version 5)

MODE="full"
case "${1:-}" in
  "") ;;
  --clean) MODE="full"; rm -rf "$ROOT/.build" "$DIST" ;;
  --module-only) MODE="module" ;;
  -h|--help) sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 2 ;;
esac

mkdir -p "$DIST" "$MODULE_DIR"

# A fresh full build starts from clean logs: a verify-build.log left behind by
# an earlier `scripts/test.sh` run must never be counted as a build warning.
if [[ "$MODE" == "full" ]]; then
  rm -f "$WORK/core.log" "$WORK/app.log" "$WORK/swiftpm.log"
fi

# Emits AgentLumeCore.swiftmodule + libAgentLumeCore.a so the CLI and the
# test runner can link the library directly.
build_module() {
  swiftc "${SWIFT_FLAGS[@]}" \
    -emit-library -static -emit-module -module-name AgentLumeCore \
    -emit-module-path "$MODULE_DIR/AgentLumeCore.swiftmodule" \
    "${CORE_SOURCES[@]}" "${FRAMEWORKS[@]}" \
    -o "$MODULE_DIR/libAgentLumeCore.a" \
    >"$WORK/core.log" 2>&1
}

build_with_swiftpm() {
  command -v swift >/dev/null 2>&1 || return 1
  swift build -c release >"$WORK/swiftpm.log" 2>&1 || return 1
  [[ -x "$ROOT/.build/release/agent-lume" ]] || return 1
  cp "$ROOT/.build/release/agent-lume" "$BIN.tmp"
  chmod 0755 "$BIN.tmp"
  mv "$BIN.tmp" "$BIN"
}

build_with_swiftc() {
  build_module
  swiftc "${SWIFT_FLAGS[@]}" \
    -I "$MODULE_DIR" -L "$MODULE_DIR" -lAgentLumeCore \
    "${APP_SOURCES[@]}" "${FRAMEWORKS[@]}" \
    -o "$BIN.tmp" >"$WORK/app.log" 2>&1
  chmod 0755 "$BIN.tmp"
  mv "$BIN.tmp" "$BIN"
}

if [[ "$MODE" == "module" ]]; then
  build_module
  exit 0
fi

printf 'agent-lume build\n'

if build_with_swiftpm; then
  printf '  toolchain   SwiftPM (swift build -c release)\n'
  TOOLCHAIN="swiftpm"
else
  printf '  toolchain   swiftc fallback (SwiftPM manifest unavailable)\n'
  build_with_swiftc
  TOOLCHAIN="swiftc"
fi

# Surface any compiler warnings from this build's own logs. The test runner
# owns verify-build.log, so it is deliberately not scanned here.
WARNINGS=0
for log in "$WORK/core.log" "$WORK/app.log" "$WORK/swiftpm.log"; do
  [[ -f "$log" ]] || continue
  count=$(grep -c 'warning:' "$log" 2>/dev/null || true)
  count=${count:-0}
  if [[ "$count" -gt 0 ]]; then
    WARNINGS=$((WARNINGS + count))
    printf '\n%s\n' "--- $log ---"
    grep 'warning:' "$log" || true
  fi
done

SIZE=$(ls -lh "$BIN" | awk '{print $5}')
printf '  output      dist/agent-lume (%s)\n' "$SIZE"
printf '  warnings    %d\n' "$WARNINGS"
printf '  done\n'

if [[ "$WARNINGS" -gt 0 ]]; then
  exit 1
fi

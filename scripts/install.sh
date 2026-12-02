#!/usr/bin/env bash
#
# Install agent-lume into ~/.local/bin.
#
# Usage:
#   ./scripts/install.sh                 # download the latest release
#   ./scripts/install.sh --from-source   # build from this checkout
#   ./scripts/install.sh --prefix DIR    # install somewhere else
#   ./scripts/install.sh --yes           # skip the prompt
#
set -euo pipefail

REPO="matthewbmerino/agent-lume"
ASSET="agent-lume-macos-arm64.tar.gz"
PREFIX="${HOME}/.local/bin"
ASSUME_YES=0
FROM_SOURCE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -y|--yes) ASSUME_YES=1; shift ;;
    --from-source) FROM_SOURCE=1; shift ;;
    --prefix)
      [[ $# -ge 2 ]] || { echo "--prefix needs a directory" >&2; exit 2; }
      PREFIX="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)
      echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ "$(uname -s)" != "Darwin" || "$(uname -m)" != "arm64" ]]; then
  echo "agent-lume ships for macOS on Apple Silicon." >&2
  exit 1
fi

TARGET="$PREFIX/agent-lume"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [[ "$FROM_SOURCE" -eq 1 ]]; then
  ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  "$ROOT/scripts/build.sh"
  BUILT="$ROOT/dist/agent-lume"
else
  URL="https://github.com/${REPO}/releases/latest/download/${ASSET}"
  echo "downloading $URL"
  curl -fsSL "$URL" -o "$TMP/$ASSET"
  curl -fsSL "${URL}.sha256" -o "$TMP/$ASSET.sha256"
  (cd "$TMP" && shasum -a 256 -c "$ASSET.sha256")
  tar -xzf "$TMP/$ASSET" -C "$TMP"
  BUILT="$TMP/agent-lume"
fi

[[ -x "$BUILT" ]] || { echo "no binary at $BUILT" >&2; exit 1; }

if [[ "$ASSUME_YES" -ne 1 ]]; then
  if [[ ! -t 0 ]]; then
    echo "non-interactive shell: re-run with --yes to install to $TARGET" >&2
    exit 1
  fi
  printf 'Install agent-lume to %s? [y/N] ' "$TARGET"
  read -r reply
  case "$reply" in
    [yY]|[yY][eE][sS]) ;;
    *) echo "aborted"; exit 1 ;;
  esac
fi

mkdir -p "$PREFIX"
install -m 0755 "$BUILT" "$TARGET"
# curl downloads arrive quarantined with the Gatekeeper attribute; the binary
# is unsigned, so clear it before the first launch asks about it.
xattr -d com.apple.quarantine "$TARGET" 2>/dev/null || true
echo "installed $TARGET"
"$TARGET" version

case ":$PATH:" in
  *":$PREFIX:"*) ;;
  *) echo "note: $PREFIX is not on your PATH. Add it, or call $TARGET directly." ;;
esac

printf '\nNext:\n'
printf '  agent-lume setup       # auto-configure hooks for your installed agents\n'
printf '  agent-lume showcase    # preview the brand auras\n'

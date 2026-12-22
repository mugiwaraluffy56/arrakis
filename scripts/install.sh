#!/usr/bin/env bash
# Builds and installs the Arrakis Mac app and MCP server for the current user.
#   scripts/install.sh            build + install app and MCP server
#   scripts/install.sh --claude   also register the MCP server with Claude Code (user scope)
#   scripts/install.sh --codex    also add it to ~/.codex/config.toml
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOME_DIR="${ARRAKIS_HOME:-$HOME/Library/Application Support/Arrakis}"
BIN_DIR="$HOME_DIR/bin"
APP_DEST="$HOME/Applications"
REGISTER_CLAUDE=0
REGISTER_CODEX=0

for arg in "$@"; do
  case "$arg" in
    --claude) REGISTER_CLAUDE=1 ;;
    --codex) REGISTER_CODEX=1 ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

cd "$ROOT"
echo "==> Building MCP server (release)"
swift build -c release --product arrakis-mcp
mkdir -p "$BIN_DIR"
chmod 700 "$HOME_DIR"
install -m 755 ".build/release/arrakis-mcp" "$BIN_DIR/arrakis-mcp.new"
mv -f "$BIN_DIR/arrakis-mcp.new" "$BIN_DIR/arrakis-mcp"
echo "    $BIN_DIR/arrakis-mcp"

echo "==> Building Mac app"
xcodegen generate >/dev/null
# A stable Apple Development identity keeps the Keychain "Always Allow" grant across rebuilds;
# ad-hoc signing (the fallback) changes identity every build and re-prompts.
SIGN_ARGS=()
if security find-identity -v -p codesigning 2>/dev/null | grep -q '"Apple Development'; then
  TEAM="$(security find-certificate -c "Apple Development" -p 2>/dev/null \
    | openssl x509 -noout -subject -nameopt multiline 2>/dev/null | awk -F'= ' '/organizationalUnitName/ { print $2; exit }')"
  if [ -n "$TEAM" ]; then
    SIGN_ARGS=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$TEAM")
  fi
fi
xcodebuild -project Arrakis.xcodeproj -scheme ArrakisMac -configuration Release \
  -derivedDataPath .build/xcode "${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"}" build >/dev/null
APP=".build/xcode/Build/Products/Release/Arrakis.app"
[ -d "$APP" ] || { echo "build produced no app at $APP" >&2; exit 1; }
mkdir -p "$APP_DEST"
if pgrep -xq Arrakis; then
  echo "    quitting running Arrakis"
  osascript -e 'tell application "Arrakis" to quit' >/dev/null 2>&1 || pkill -x Arrakis || true
  sleep 1
fi
rm -rf "$APP_DEST/Arrakis.app"
cp -R "$APP" "$APP_DEST/Arrakis.app"
echo "    $APP_DEST/Arrakis.app"

if [ "$REGISTER_CLAUDE" = 1 ]; then
  echo "==> Registering with Claude Code"
  claude mcp remove --scope user arrakis >/dev/null 2>&1 || true
  claude mcp add --scope user arrakis -- "$BIN_DIR/arrakis-mcp"
fi

if [ "$REGISTER_CODEX" = 1 ]; then
  echo "==> Registering with Codex"
  CFG="$HOME/.codex/config.toml"
  mkdir -p "$(dirname "$CFG")"
  touch "$CFG"
  if grep -q '^\[mcp_servers\.arrakis\]' "$CFG"; then
    echo "    already present in $CFG (left unchanged)"
  else
    printf '\n[mcp_servers.arrakis]\ncommand = "%s"\n' "$BIN_DIR/arrakis-mcp" >> "$CFG"
    echo "    added to $CFG"
  fi
fi

echo "==> Starting Arrakis"
open "$APP_DEST/Arrakis.app"
echo "Done. In the Arrakis window (or menu bar icon) choose Pair iPad…"

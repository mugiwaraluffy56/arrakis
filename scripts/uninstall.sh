#!/usr/bin/env bash
# Removes what scripts/install.sh put on this Mac.
#   scripts/uninstall.sh           remove the app, the MCP server and its Claude Code / Codex entries
#   scripts/uninstall.sh --purge   also delete sketches, settings and the pairing key
# The iPad app is removed on the iPad itself (touch and hold the icon, then Remove App).
set -euo pipefail

HOME_DIR="${ARRAKIS_HOME:-$HOME/Library/Application Support/Arrakis}"
APP="$HOME/Applications/Arrakis.app"
CODEX_CFG="$HOME/.codex/config.toml"
PURGE=0

for arg in "$@"; do
  case "$arg" in
    --purge) PURGE=1 ;;
    -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

echo "==> Mac app"
if pgrep -xq Arrakis; then
  echo "    quitting running Arrakis"
  osascript -e 'tell application "Arrakis" to quit' >/dev/null 2>&1 || pkill -x Arrakis || true
  sleep 1
fi
if [ -d "$APP" ]; then
  rm -rf "$APP"
  echo "    removed $APP"
else
  echo "    not installed at $APP"
fi

echo "==> MCP server"
if [ -e "$HOME_DIR/bin/arrakis-mcp" ]; then
  rm -f "$HOME_DIR/bin/arrakis-mcp"
  rmdir "$HOME_DIR/bin" 2>/dev/null || true
  echo "    removed $HOME_DIR/bin/arrakis-mcp"
else
  echo "    not installed"
fi

echo "==> Claude Code"
if command -v claude >/dev/null 2>&1; then
  if claude mcp get arrakis >/dev/null 2>&1; then
    claude mcp remove --scope user arrakis >/dev/null
    echo "    removed the arrakis MCP server (user scope)"
  else
    echo "    no arrakis entry"
  fi
else
  echo "    claude not found, skipped"
fi

echo "==> Codex"
if [ -f "$CODEX_CFG" ] && grep -q '^\[mcp_servers\.arrakis\]' "$CODEX_CFG"; then
  cp "$CODEX_CFG" "$CODEX_CFG.arrakis-backup"
  # Drop the [mcp_servers.arrakis] table (and its sub-tables) up to the next table header.
  awk '
    /^\[/ { skip = ($0 ~ /^\[mcp_servers\.arrakis(\.|\])/) }
    !skip
  ' "$CODEX_CFG.arrakis-backup" > "$CODEX_CFG.arrakis-tmp"
  mv "$CODEX_CFG.arrakis-tmp" "$CODEX_CFG"
  echo "    removed [mcp_servers.arrakis] from $CODEX_CFG (backup: $CODEX_CFG.arrakis-backup)"
else
  echo "    no arrakis entry"
fi

if [ "$PURGE" = 1 ]; then
  echo "==> Data"
  if [ -d "$HOME_DIR" ]; then
    rm -rf "$HOME_DIR"
    echo "    removed $HOME_DIR"
  else
    echo "    nothing at $HOME_DIR"
  fi
  echo "==> Pairing key"
  removed=0
  while security delete-generic-password -s dev.arrakis.host >/dev/null 2>&1; do removed=$((removed + 1)); done
  echo "    removed $removed Keychain item(s) for dev.arrakis.host"
else
  echo "Kept your sketches in $HOME_DIR and the pairing key in the Keychain. Run with --purge to delete them."
fi
echo "Done."

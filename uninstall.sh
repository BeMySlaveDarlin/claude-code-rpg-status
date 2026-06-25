#!/usr/bin/env bash
# Remove claude-code-rpg-status: delete the statusline + engine + character state,
# and unset statusLine in settings.json (Claude Code falls back to its default).
set -euo pipefail
DEST="$HOME/.claude"

rm -f "$DEST/statusline-command.sh"
rm -rf "$DEST/rpg"
if [[ -f "$DEST/settings.json" ]]; then
  tmp=$(mktemp); jq 'del(.statusLine)' "$DEST/settings.json" > "$tmp" && mv "$tmp" "$DEST/settings.json"
fi
echo "Removed. Restart Claude Code to get the default statusline back."
echo "(Backups statusline-command.sh.bak.* in $DEST were left untouched.)"

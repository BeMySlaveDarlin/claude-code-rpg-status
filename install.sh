#!/usr/bin/env bash
# Install claude-code-rpg-status into ~/.claude and wire it up as the statusLine.
# Re-runnable. Backs up any existing statusline first.
set -euo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="$HOME/.claude"

echo "claude-code-rpg-status installer"
echo

# 1. dependencies
missing=()
for c in jq awk find grep date xargs; do
  command -v "$c" >/dev/null 2>&1 || missing+=("$c")
done
if (( ${#missing[@]} )); then
  echo "Missing dependencies: ${missing[*]}"
  echo "Install them and re-run (e.g. apt install jq gawk findutils grep coreutils)."
  exit 1
fi
echo "✓ dependencies ok (jq, awk, find, grep, date, xargs)"
command -v git >/dev/null 2>&1 || echo "  note: git not found — the quest/branch segment will be hidden (optional)"

# 2. back up any existing statusline
mkdir -p "$DEST/rpg"
if [[ -f "$DEST/statusline-command.sh" ]]; then
  bak="$DEST/statusline-command.sh.bak.$(date +%Y%m%d_%H%M%S)"
  cp -a "$DEST/statusline-command.sh" "$bak"
  echo "✓ backed up existing statusline → $bak"
fi

# 3. copy files (config.json is not clobbered if the user already has one)
cp -a "$SRC/statusline-command.sh" "$DEST/statusline-command.sh"
cp -a "$SRC/rpg/rpg-lib.sh" "$SRC/rpg/rpg-update.sh" "$SRC/rpg/rpg-init.sh" "$SRC/rpg/names.txt" "$DEST/rpg/"
cp -n "$SRC/rpg/config.json" "$DEST/rpg/config.json" 2>/dev/null || true
cp -n "$SRC/rpg/theme.json"  "$DEST/rpg/theme.json"  2>/dev/null || true
chmod +x "$DEST/statusline-command.sh" "$DEST/rpg/"*.sh
echo "✓ installed statusline + rpg engine into $DEST"

# 4. build the character FIRST — full scan + persona, so the bar shows a hero
#    the moment it is wired up (no minutes of empty RPG).
echo
echo "Building your character — a one-time scan of your transcript history (~1-3 min)."
RPG_DIR="$DEST/rpg" bash "$DEST/rpg/rpg-init.sh"
RPG_DIR="$DEST/rpg" bash "$DEST/rpg/rpg-update.sh" >/dev/null 2>&1
nm=$(jq -r '.name // "?"' "$DEST/rpg/state/identity.json" 2>/dev/null)
cls=$(jq -r '.class // "" | split("|")[2] // "?"' "$DEST/rpg/state/identity.json" 2>/dev/null)
lv=$(jq -r '.level // "?"' "$DEST/rpg/state/xp.json" 2>/dev/null)
echo "✓ character ready: $nm the $cls (Lv.$lv)"

# 5. wire the statusLine LAST — only after the checkpoint and character exist
SET="$DEST/settings.json"
[[ -f "$SET" ]] || echo '{}' > "$SET"
tmp=$(mktemp)
jq '.statusLine = {type:"command", command:"bash ~/.claude/statusline-command.sh"}' "$SET" > "$tmp" && mv "$tmp" "$SET"
echo "✓ settings.json → statusLine wired"
echo
echo "Open or restart Claude Code to see your hero. To remove: bash $SRC/uninstall.sh"

#!/usr/bin/env bash
# Shared helpers: level curve + character generation (names from names.txt,
# classes and tuning from config.json). Sourced by rpg-update.sh and rpg-init.sh.

RPG_DIR="${RPG_DIR:-$HOME/.claude/rpg}"
RPG_PROJECTS="${RPG_PROJECTS:-$HOME/.claude/projects}"
RPG_CONFIG="$RPG_DIR/config.json"
RPG_NAMES_FILE="$RPG_DIR/names.txt"

mkdir -p "$RPG_DIR"

# Read a config value with a fallback (env vars still take precedence in callers).
rpg_cfg() { jq -r "$1 // empty" "$RPG_CONFIG" 2>/dev/null; }

RPG_LVL_BASE="${RPG_LVL_BASE:-$(rpg_cfg '.level.base')}"; RPG_LVL_BASE="${RPG_LVL_BASE:-15000000}"
RPG_LVL_POW="${RPG_LVL_POW:-$(rpg_cfg '.level.pow')}";    RPG_LVL_POW="${RPG_LVL_POW:-2}"

# Level curve: entry threshold for level N = BASE * N^POW. POW=2 → floor(sqrt(tokens/BASE)).
rpg_level_from_tokens() {
  awk -v t="$1" -v B="$RPG_LVL_BASE" -v p="$RPG_LVL_POW" 'BEGIN{
    n=int((t/B)^(1/p)); if(n<1)n=1; print n
  }'
}
rpg_threshold() {
  awk -v n="$1" -v B="$RPG_LVL_BASE" -v p="$RPG_LVL_POW" 'BEGIN{printf "%.0f", B*(n^p)}'
}

# Random hero name from names.txt (small built-in fallback if the file is missing).
rpg_random_name() {
  if [[ -s "$RPG_NAMES_FILE" ]]; then
    awk 'BEGIN{srand()} {a[NR]=$0} END{if(NR>0) print a[int(rand()*NR)+1]}' "$RPG_NAMES_FILE"
  else
    local f=(Temresh Valdrin Astrid Velmor Nyrell Keymora Erandil Draug)
    echo "${f[$((RANDOM % ${#f[@]}))]}"
  fi
}

# Random class "key|icon|name" from config.json (built-in fallback if absent).
rpg_random_class() {
  local classes
  mapfile -t classes < <(jq -r '.classes[] | "\(.key)|\(.icon)|\(.name)"' "$RPG_CONFIG" 2>/dev/null)
  (( ${#classes[@]} == 0 )) && classes=("warrior|⚔|Warrior" "ranger|🏹|Ranger" "mage|🔮|Mage")
  echo "${classes[$((RANDOM % ${#classes[@]}))]}"
}

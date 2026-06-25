#!/usr/bin/env bash
# claude-code-rpg-status — an RPG character sheet as your Claude Code statusLine.
#
# Reads the statusLine JSON payload on stdin and renders:
#   • a hero line (name · level/class · faction · title stars)
#   • core stats (INT/WIS/SPD/ATT/END)
#   • progress bars: EXP (level progress), STA (context), MP (5h limit), HP (7d limit)
#   • location/quest (project · branch +diff)
#   • model · effort · session duration
#
# Character state lives in ~/.claude/rpg/ and advances as you use Claude Code.
# See rpg/ for the engine. This file is pure presentation.

input=$(cat)

# ── Icons ─────────────────────────────────────────────────────────────────────
IC_MODEL=$'\xe2\x9c\xa6'      # ✦
SEP=$'\xe2\x80\x8a'           # hair space — thin gap between segments (U+200A)

# ── Colors loaded from theme.json (RGB → ANSI), with built-in fallbacks ──────
R=$'\033[0m'
RPG_DIR="${RPG_DIR:-$HOME/.claude/rpg}"
THEME="$RPG_DIR/theme.json"
_fg() { printf '\033[38;2;%sm' "${1//,/;}"; }
_bg() { printf '\033[48;2;%sm' "${1//,/;}"; }
if [[ -f "$THEME" ]]; then
  eval "$(jq -r '
    (.fg | to_entries[] | "_f_\(.key)=\"\(.value)\""),
    (.bg | to_entries[] | "_b_\(.key)=\"\(.value)\""),
    "_sep=\"\(.separator // "91,91,91")\""
  ' "$THEME" 2>/dev/null)"
fi
FW=$(_fg "${_f_text:-255,255,255}")
FL=$(_fg "${_f_label:-153,246,228}")
FTL=$(_fg "${_f_value:-204,251,241}")
FCY=$(_fg "${_f_order:-94,234,212}")
FDT=$(_fg "${_f_dim:-45,212,191}")
FPE=$(_fg "${_f_chaos:-254,215,170}")
FADD=$(_fg "${_f_added:-134,239,172}")
FDEL=$(_fg "${_f_removed:-252,165,165}")
FHP=$(_fg "${_f_hp:-134,239,172}")
FMANA=$(_fg "${_f_mp:-147,197,253}")
FSTAM=$(_fg "${_f_warn:-252,211,77}")
FXP=$(_fg "${_f_exp:-255,255,255}")
FDUR=$(_fg "${_f_empty:-140,180,175}")
BG_NAME=$(_bg "${_b_name:-76,86,106}")
BG_CTX=$(_bg "${_b_level:-91,91,91}")
BG_PS1=$(_bg "${_b_location:-74,104,104}")
BG_BRANCH=$(_bg "${_b_branch:-91,91,91}")
BG_MODEL=$(_bg "${_b_model:-74,104,104}")
BG_EFFORT=$(_bg "${_b_effort:-91,91,91}")
BG_DUR=$(_bg "${_b_duration:-91,91,91}")
SEP_RGB="${_sep:-91,91,91}"

# seg <BG> <FG> <text> — padded segment, reset after
seg() { printf "%s%s %s %s" "$1" "$2" "$3" "$R"; }

# ── Parse the statusLine payload in one jq call ──────────────────────────────
eval "$(echo "$input" | jq -r '
  "model="       + (.model.display_name                   // "" | @sh),
  "used="        + (.context_window.used_percentage       // "" | tostring),
  "ctx_size="    + (.context_window.context_window_size   // "0" | tostring),
  "project_dir=" + (.workspace.project_dir                // "" | @sh),
  "dir="         + (.workspace.current_dir // .cwd        // "" | @sh),
  "rl_5h_pct="   + (.rate_limits.five_hour.used_percentage  // "" | tostring),
  "rl_5h_reset=" + (.rate_limits.five_hour.resets_at        // "" | tostring),
  "rl_7d_pct="   + (.rate_limits.seven_day.used_percentage  // "" | tostring),
  "rl_7d_reset=" + (.rate_limits.seven_day.resets_at        // "" | tostring),
  "lines_add="   + (.cost.total_lines_added               // "0" | tostring),
  "lines_del="   + (.cost.total_lines_removed             // "0" | tostring),
  "duration_ms=" + (.cost.total_duration_ms               // "0" | tostring),
  "effort="      + (.effort.level // .effort              // "" | tostring | @sh)
')"

# ── Helper: format a token count as Xk ───────────────────────────────────────
fmt_k() {
  local v="$1"
  [[ -z "$v" || "$v" == "null" || "$v" == "0" ]] && { printf "--"; return; }
  printf "%s" "$v" | awk '{v=$1/1000; if(v>=1){if(v==int(v)) printf "%dk",v; else printf "%.1fk",v} else printf "%d",$1}'
}

# ── Helper: visible length (strip ANSI, count chars) ─────────────────────────
# wc -m counts characters in the current locale (UTF-8 → correct). Used only to
# size the bars, which are clamped to a minimum anyway, so locale C is harmless.
visible_len() {
  printf '%s' "$1" | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\n' | wc -m | tr -d ' '
}

# ── Helper: unix epoch → relative reset time ─────────────────────────────────
fmt_reset() {
  local epoch="$1"
  [[ -z "$epoch" || "$epoch" == "null" ]] && return
  local now delta h m d
  now=$(date +%s); delta=$(( epoch - now ))
  if   (( delta <= 0 ));    then printf "now"
  elif (( delta < 3600 ));  then printf "%dm" "$(( delta / 60 ))"
  elif (( delta < 86400 )); then h=$(( delta/3600 )); m=$(( (delta%3600)/60 )); printf "%dh %02dm" "$h" "$m"
  else d=$(( delta/86400 )); h=$(( (delta%86400)/3600 )); printf "%dd %dh" "$d" "$h"
  fi
}

# ── Helper: ms → human duration ──────────────────────────────────────────────
fmt_duration() {
  local s=$(( $1 / 1000 )) m h
  if   (( s < 60 ));   then printf "%ds" "$s"
  elif (( s < 3600 )); then m=$(( s/60 )); s=$(( s%60 )); printf "%dm %02ds" "$m" "$s"
  else h=$(( s/3600 )); m=$(( (s%3600)/60 )); printf "%dh %02dm" "$h" "$m"
  fi
}

# ── Derived: context label "290k/1000k" ──────────────────────────────────────
ctx_label="--"
if [[ -n "$used" && "$used" != "null" && "$ctx_size" != "0" ]]; then
  ctx_used=$(awk "BEGIN{v=($ctx_size*$used/100)/1000; if(v==int(v)) printf \"%dk\",v; else printf \"%.0fk\",v}")
  ctx_label="${ctx_used}/$(fmt_k "$ctx_size")"
fi

# ── RPG: throttled background update (~10s) + load character state ───────────
RPG_SD="$RPG_DIR/state"
if [[ -f "$RPG_DIR/rpg-update.sh" ]]; then
  _xpmt=$(stat -c %Y "$RPG_SD/xp.json" 2>/dev/null || echo 0)
  (( $(date +%s) - _xpmt >= 10 )) && ( bash "$RPG_DIR/rpg-update.sh" >/dev/null 2>&1 & )
fi
rpg_on=0
if [[ -f "$RPG_SD/identity.json" && -f "$RPG_SD/xp.json" && -f "$RPG_SD/stats.json" ]]; then
  eval "$(jq -rs '
    .[0] as $id | .[1] as $xp | .[2] as $st | (.[3] // {}) as $ti |
    "rpg_name="  + ($id.name  // "" | @sh),
    "rpg_class=" + ($id.class // "" | @sh),
    "rpg_level=" + ($xp.level // 0 | tostring),
    "rpg_tok="   + ($xp.tokens // 0 | tostring),
    "rpg_floor=" + ($xp.lvl_floor // 0 | tostring),
    "rpg_next="  + ($xp.lvl_next  // 0 | tostring),
    "rpg_int="   + ($st.int // 0 | tostring),
    "rpg_wis="   + ($st.wis // 0 | tostring),
    "rpg_spd="   + ($st.spd // 0 | tostring),
    "rpg_att="   + ($st.att // 0 | tostring),
    "rpg_end="   + ($st.end // 0 | tostring),
    "rpg_fac="   + ($st.faction // "neutral" | @sh),
    "rpg_stars=" + ($ti.stars // 0 | tostring)
  ' "$RPG_SD/identity.json" "$RPG_SD/xp.json" "$RPG_SD/stats.json" "$RPG_SD/titles.json" 2>/dev/null)"
  rpg_icon="${rpg_class#*|}"; rpg_icon="${rpg_icon%%|*}"
  rpg_clsname="${rpg_class##*|}"
  # progress WITHIN the current level (consistent with the percentage)
  rpg_xppct=$(awk -v t="$rpg_tok" -v f="$rpg_floor" -v n="$rpg_next" 'BEGIN{d=n-f; if(d<=0){print 0}else{p=(t-f)/d*100; if(p<0)p=0; if(p>100)p=100; printf "%.0f",p}}')
  rpg_xpcur=$(awk -v v="$rpg_tok" -v f="$rpg_floor" 'BEGIN{x=v-f; if(x<1e9)printf"%.0fM",x/1e6; else if(x<1e12)printf"%.2fB",x/1e9; else printf"%.2fT",x/1e12}')
  rpg_xpnxt=$(awk -v n="$rpg_next" -v f="$rpg_floor" 'BEGIN{x=n-f; if(x<1e9)printf"%.0fM",x/1e6; else if(x<1e12)printf"%.2fB",x/1e9; else printf"%.2fT",x/1e12}')
  [[ -n "$rpg_name" ]] && rpg_on=1
fi

# ── Model line drives the shared bar width ───────────────────────────────────
line1=""
[[ -n "$model" ]] && line1+="$(seg "$BG_MODEL" "$FW" "$IC_MODEL $model")"
target=$(visible_len "$line1")

rl5_reset_str=$(fmt_reset "$rl_5h_reset")
rl7_reset_str=$(fmt_reset "$rl_7d_reset")
reset_max=${#rl5_reset_str}; (( ${#rl7_reset_str} > reset_max )) && reset_max=${#rl7_reset_str}
reset_pad=0; (( reset_max > 0 )) && reset_pad=$(( reset_max + 1 ))
bar_w=$(( target - 12 - reset_pad )); [[ "$bar_w" -lt 24 ]] && bar_w=24

# ── Tile bar: filled ▰ in color, empty ▱ dim ────────────────────────────────
tile_bar() {
  local pct="$1" w="$2" col="$3"
  local filled=$(awk "BEGIN{printf \"%d\", ($pct*$w)/100}")
  local empty=$(( w - filled )); [[ "$empty" -lt 0 ]] && empty=0
  local s="" i
  for i in $(seq 1 "$filled"); do s+="${col}▰"; done
  for i in $(seq 1 "$empty");  do s+="${FDUR}▱"; done
  printf "%s%s" "$s" "$R"
}
# Bar color by value. mode=high: more is better; mode=low: less is better.
bar_color() {
  local pct="$1" mode="$2" good="$3"
  if [[ "$mode" == high ]]; then
    awk "BEGIN{exit !($pct<25)}" && { printf "%s" "$FDEL"; return; }
    awk "BEGIN{exit !($pct<50)}" && { printf "%s" "$FSTAM"; return; }
    printf "%s" "$good"
  else
    awk "BEGIN{exit !($pct>=75)}" && { printf "%s" "$FDEL"; return; }
    awk "BEGIN{exit !($pct>=50)}" && { printf "%s" "$FSTAM"; return; }
    printf "%s" "$FHP"
  fi
}

# STA = context used (low is good) · MP = 5h remaining · HP = 7d remaining
block_stam="" block_mana="" block_hp=""
if [[ -n "$used" && "$used" != "null" ]]; then
  col=$(bar_color "$used" low ""); bar=$(tile_bar "$used" "$bar_w" "$col")
  block_stam="${FL} STA ${R}${bar} ${col}$(printf "%2.0f" "$used")%${R} ${FDT}${ctx_label}${R}"
fi
if [[ -n "$rl_5h_pct" && "$rl_5h_pct" != "null" ]]; then
  mana=$(awk -v p="$rl_5h_pct" 'BEGIN{v=100-p; if(v<0)v=0; printf "%.0f",v}')
  col=$(bar_color "$mana" high "$FMANA"); bar=$(tile_bar "$mana" "$bar_w" "$col")
  s=""; [[ -n "$rl5_reset_str" ]] && s=" ${FDT}${rl5_reset_str}"
  block_mana="${FL} MP  ${R}${bar} ${col}$(printf "%2.0f" "$mana")%${R}${s}"
fi
if [[ -n "$rl_7d_pct" && "$rl_7d_pct" != "null" ]]; then
  hp=$(awk -v p="$rl_7d_pct" 'BEGIN{v=100-p; if(v<0)v=0; printf "%.0f",v}')
  col=$(bar_color "$hp" high "$FHP"); bar=$(tile_bar "$hp" "$bar_w" "$col")
  s=""; [[ -n "$rl7_reset_str" ]] && s=" ${FDT}${rl7_reset_str}"
  block_hp="${FL} HP  ${R}${bar} ${col}$(printf "%2.0f" "$hp")%${R}${s}"
fi

# ── Location / quest line: 📍 project · ⚔️ branch +diff ──────────────────────
ps1_proj=""; ps1_path="$dir"
if [[ -n "$project_dir" ]]; then
  ps1_proj=$(basename "$project_dir")
  [[ "$dir" != "$project_dir" ]] && ps1_path="${dir#"$project_dir"}" || ps1_path=""
fi
ps1_branch=""; _git_dir="${dir:-$project_dir}"
[[ -n "$_git_dir" ]] && ps1_branch=$(git -C "$_git_dir" rev-parse --abbrev-ref HEAD 2>/dev/null)

line0=""
[[ -n "$ps1_path" ]] && line0+="$(seg "$BG_PS1" "$FW" "$ps1_path")"
if [[ -n "$ps1_proj" ]]; then
  [[ -n "$line0" ]] && line0+="$SEP"
  line0+="$(seg "$BG_PS1" "$FW" "📍 $ps1_proj")"
fi
if [[ -n "$ps1_branch" ]]; then
  diff_str=""
  [[ "$lines_add" != "0" ]] && diff_str+="${FADD}+${lines_add}"
  [[ "$lines_del" != "0" ]] && diff_str+="${diff_str:+ }${FDEL}-${lines_del}"
  branch_content="⚔️  $ps1_branch"
  [[ -n "$diff_str" ]] && branch_content+=" ${diff_str}"
  [[ -n "$line0" ]] && line0+="$SEP"
  line0+="$(seg "$BG_BRANCH" "$FW" "$branch_content")"
fi

dur_label=""
[[ -n "$duration_ms" && "$duration_ms" != "0" && "$duration_ms" != "null" ]] && dur_label=$(fmt_duration "$duration_ms")

# ── Hero lines (when a character exists) ─────────────────────────────────────
char1="" char2="" block_xp=""
if [[ "$rpg_on" == "1" ]]; then
  _cfg="$RPG_DIR/config.json"
  case "$rpg_fac" in
    order) fac_lbl="${FCY}$(jq -r '.factions.order // "Order"' "$_cfg" 2>/dev/null)${R}";;
    chaos) fac_lbl="${FPE}$(jq -r '.factions.chaos // "Chaos"' "$_cfg" 2>/dev/null)${R}";;
    *)     fac_lbl="${FDUR}$(jq -r '.factions.neutral // "Neutral"' "$_cfg" 2>/dev/null)${R}";;
  esac
  # title stars (max 5): tiers 1-5 grow as empty ☆, tiers 6-10 fill them in ★
  stars_str="${FPE}"
  if (( rpg_stars <= 5 )); then
    for ((i=1;i<=rpg_stars;i++)); do stars_str+="☆ "; done
  else
    _full=$((rpg_stars-5))
    for ((i=1;i<=5;i++)); do (( i<=_full )) && stars_str+="★ " || stars_str+="☆ "; done
  fi
  stars_str+="$R"
  char1="$(seg "$BG_NAME" "$FW" "$rpg_icon  $rpg_name")${SEP}$(seg "$BG_CTX" "$FTL" "Lv.$rpg_level $rpg_clsname")"
  char1+="  ${fac_lbl}  ${stars_str}"
  sep="${FDT}·${R}"
  char2="${FL} INT ${FTL}${rpg_int} ${sep} ${FL}WIS ${FTL}${rpg_wis} ${sep} ${FL}SPD ${FTL}${rpg_spd} ${sep} ${FL}ATT ${FTL}${rpg_att} ${sep} ${FL}END ${FTL}${rpg_end}${R}"
  xp_bar=$(tile_bar "${rpg_xppct:-0}" "$bar_w" "$FXP")
  block_xp="${FL} EXP ${R}${xp_bar} ${FXP}$(printf "%2.0f" "${rpg_xppct:-0}")%${R} ${FDT}${rpg_xpcur}/${rpg_xpnxt}${R}"
fi

# ── Output ───────────────────────────────────────────────────────────────────
printf "\n"
[[ -n "$char1" ]] && printf "%s\n" "$char1"
[[ -n "$char2" ]] && printf "%s\n" "$char2"
[[ -n "$block_xp" ]]   && printf "%s\n" "$block_xp"
[[ -n "$block_stam" ]] && printf "%s\n" "$block_stam"
[[ -n "$block_mana" ]] && printf "%s\n" "$block_mana"
[[ -n "$block_hp" ]]   && printf "%s\n" "$block_hp"
printf "%s\n" "$line0"
# separator line between the location line and the model line
printf '\033[38;2;%sm' "${SEP_RGB//,/;}"; for ((_i=0;_i<bar_w+16;_i++)); do printf '─'; done; printf "%s\n" "$R"
model_line="$line1"
[[ -n "$effort" && "$effort" != "null" && "$effort" != "" ]] && model_line+="${SEP}$(seg "$BG_EFFORT" "$FW" "🧠  $effort")"
[[ -n "$dur_label" ]] && model_line+="${SEP}$(seg "$BG_DUR" "$FW" "⏱  $dur_label")"
printf "%s\n" "$model_line"

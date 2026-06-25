#!/usr/bin/env bash
# One-time initialization: a full parallel scan of the transcript history into
# scan-checkpoint.json. frozen_agg holds the metrics of every transcript OLDER than
# frozen_until; the active tail stays in "hot" so it is never double-counted.
# Arg: $1 = frozen_until (unix epoch), default now.
# Dependencies: jq, awk, find, xargs, grep, date. One jq per file (with real duration).
set -uo pipefail
RPG_DIR="${RPG_DIR:-$HOME/.claude/rpg}"
PROJECTS="${RPG_PROJECTS:-$HOME/.claude/projects}"
CKPT="$RPG_DIR/scan-checkpoint.json"
FU="${1:-$(date +%s)}"
# lower bound: only scan the last scan_months (0 = whole history). Default 1 month.
SCAN_MONTHS=$(jq -r '.scan_months // 1' "$RPG_DIR/config.json" 2>/dev/null); SCAN_MONTHS=${SCAN_MONTHS:-1}
LOWER=0; (( SCAN_MONTHS > 0 )) && LOWER=$(date -d "$SCAN_MONTHS months ago" +%s 2>/dev/null || echo 0)
WORK="$(mktemp -d)"; mkdir -p "$WORK/rows" "$WORK/skills"
trap 'rm -rf "$WORK"' EXIT

worker() {
  local f="$1" base kind mt
  base=$(basename "$f"); mt=$(stat -c %Y "$f" 2>/dev/null || echo 0)
  (( mt >= FU )) && return                 # newer than the cutoff → leave it for hot
  (( LOWER > 0 && mt < LOWER )) && return   # older than the scan window → ignore
  [[ "$base" == agent-* ]] && kind=agent || kind=session
  local j
  j=$(jq -s --arg kind "$kind" '{
    kind:$kind,
    tokens:([.[]|select(.message.usage)|.message.usage|((.input_tokens//0)+(.output_tokens//0)+(.cache_creation_input_tokens//0)+(.cache_read_input_tokens//0))]|add//0),
    tooluse:([.[]|select(.type=="assistant")|.message.content[]?|select(.type=="tool_use")]|length),
    agents:([.[]|select(.type=="assistant")|.message.content[]?|select(.type=="tool_use" and (.name=="Agent" or .name=="Task" or .name=="TaskCreate"))]|length),
    skills:[.[]|select(.type=="assistant")|.message.content[]?|select(.type=="tool_use" and .name=="Skill")|(.input.skill//.input.command//"?")],
    amsgs:([.[]|select(.type=="assistant")]|length),
    dur:(([.[]|.timestamp//empty]|first) as $a|([.[]|.timestamp//empty]|last) as $b|
         if ($a and $b) then ((($b|sub("\\.[0-9]+Z$";"Z")|fromdateiso8601)-($a|sub("\\.[0-9]+Z$";"Z")|fromdateiso8601))/60|floor) else 0 end)
  }' "$f" 2>/dev/null) || return
  [[ -z "$j" ]] && return
  local intr; intr=$(grep -c 'Request interrupted' "$f" 2>/dev/null); intr=${intr:-0}
  jq -c --argjson i "$intr" '.+{interrupts:$i}' <<<"$j" > "$WORK/rows/$base"
  jq -r '.skills[]?' <<<"$j" > "$WORK/skills/$base" 2>/dev/null
}
export -f worker; export WORK FU LOWER

# total = transcripts that will actually be folded into frozen (within [LOWER, FU))
if (( LOWER > 0 )); then
  total=$(find "$PROJECTS" -name '*.jsonl' ! -newermt "@$FU" -newermt "@$LOWER" 2>/dev/null | wc -l)
else
  total=$(find "$PROJECTS" -name '*.jsonl' ! -newermt "@$FU" 2>/dev/null | wc -l)
fi
find "$PROJECTS" -name '*.jsonl' -print0 2>/dev/null | xargs -0 -P "$(nproc)" -I{} bash -c 'worker "$@"' _ {} &
xpid=$!
# progress bar only when attached to a terminal (interactive install)
if [[ -t 1 ]]; then
  while kill -0 "$xpid" 2>/dev/null; do
    done=$(find "$WORK/rows" -type f 2>/dev/null | wc -l)
    w=30; filled=$(( total>0 ? done*w/total : 0 )); (( filled>w )) && filled=$w
    bar=$(printf '%*s' "$filled" '' | tr ' ' '#')$(printf '%*s' "$((w-filled))" '' | tr ' ' '.')
    printf '\r  scanning history [%s] %d/%d' "$bar" "$done" "$total"
    sleep 0.4
  done
  printf '\r\033[K'
fi
wait "$xpid"

mem=$(find "$PROJECTS" -path '*/memory/*.md' 2>/dev/null | wc -l)
us=$(cat "$WORK"/skills/* 2>/dev/null | sort -u | grep -c .); us=${us:-0}
jq -s --argjson fu "$FU" --argjson mem "$mem" --argjson us "$us" '{
  frozen_until:$fu,
  frozen_agg:{
    tokens_session:([.[]|select(.kind=="session")|.tokens]|add//0),
    tokens_all:    ([.[]|.tokens]|add//0),
    tooluse:       ([.[]|.tooluse]|add//0),
    agents:        ([.[]|.agents]|add//0),
    interrupts:    ([.[]|.interrupts]|add//0),
    clean_sess:    ([.[]|select(.kind=="session" and .interrupts<=1)]|length),
    long_sess:     ([.[]|select(.kind=="session" and .dur>=30)]|length),
    memory:        $mem,
    uniq_skills:   $us
  }
}' "$WORK"/rows/* > "$CKPT.tmp.$$" && mv -f "$CKPT.tmp.$$" "$CKPT"

echo "init done: frozen_until=$FU ($(date -d "@$FU" '+%Y-%m-%d %H:%M'))"

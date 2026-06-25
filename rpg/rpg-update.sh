#!/usr/bin/env bash
# Called from the statusLine on a throttle. Cheap per render: recompute XP from the
# dated checkpoint (frozen_agg + hot tail); recompute stats/titles only on level-up.
# State files (identity/xp/stats/titles) are written atomically and independently.
# Dependencies: jq, awk, find, grep, date.
set -uo pipefail
RPG_DIR="${RPG_DIR:-$HOME/.claude/rpg}"
source "$RPG_DIR/rpg-lib.sh"
PROJECTS="${RPG_PROJECTS:-$HOME/.claude/projects}"
CKPT="$RPG_DIR/scan-checkpoint.json"
SD="$RPG_DIR/state"; mkdir -p "$SD"
XP_SOURCE="${RPG_XP_SOURCE:-$(jq -r '.xp_source // "session"' "$RPG_DIR/config.json" 2>/dev/null)}"; XP_SOURCE="${XP_SOURCE:-session}"

# First run: no checkpoint yet. Kick off the one-time full scan in the background
# (guarded by a lock) and render without RPG until it finishes (~1-3 min once).
if [[ ! -f "$CKPT" ]]; then
  if [[ ! -f "$RPG_DIR/.init.lock" ]]; then
    touch "$RPG_DIR/.init.lock"
    ( bash "$RPG_DIR/rpg-init.sh" >/dev/null 2>&1; rm -f "$RPG_DIR/.init.lock" ) &
  fi
  exit 0
fi

# atomic write from stdin (temp + mv) so the background writer never tears a reader
atomic_write() { local f="$1" t="$1.tmp.$$"; cat > "$t" && mv -f "$t" "$f"; }

# one jq per transcript: all metrics at once (dur = real session length in minutes)
scan_file() {
  local f="$1" base kind; base=$(basename "$f")
  [[ "$base" == agent-* ]] && kind=agent || kind=session
  jq -s --arg kind "$kind" '{
    kind:$kind,
    tokens:  ([.[]|select(.message.usage)|.message.usage|((.input_tokens//0)+(.output_tokens//0)+(.cache_creation_input_tokens//0)+(.cache_read_input_tokens//0))]|add//0),
    tooluse: ([.[]|select(.type=="assistant")|.message.content[]?|select(.type=="tool_use")]|length),
    agents:  ([.[]|select(.type=="assistant")|.message.content[]?|select(.type=="tool_use" and (.name=="Agent" or .name=="Task" or .name=="TaskCreate"))]|length),
    skills:  [.[]|select(.type=="assistant")|.message.content[]?|select(.type=="tool_use" and .name=="Skill")|(.input.skill//.input.command//"?")],
    amsgs:   ([.[]|select(.type=="assistant")]|length),
    dur:     (([.[]|.timestamp//empty]|first) as $a | ([.[]|.timestamp//empty]|last) as $b |
              if ($a and $b) then ((($b|sub("\\.[0-9]+Z$";"Z")|fromdateiso8601) - ($a|sub("\\.[0-9]+Z$";"Z")|fromdateiso8601))/60|floor) else 0 end)
  }' "$f" 2>/dev/null
}

# aggregate the hot tail (transcripts newer than frozen_until)
hot_agg() {
  local fu="$1" files
  files=$(find "$PROJECTS" -name '*.jsonl' -newermt "@$fu" 2>/dev/null)
  if [[ -z "$files" ]]; then echo '{"tokens_session":0,"tokens_all":0,"tooluse":0,"agents":0,"interrupts":0,"clean_sess":0,"long_sess":0,"skills":[]}'; return; fi
  local tmp; tmp=$(mktemp)
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    local j intr; j=$(scan_file "$f"); intr=$(grep -c 'Request interrupted' "$f" 2>/dev/null); intr=${intr:-0}
    echo "$j" | jq -c --argjson intr "$intr" '. + {interrupts:$intr}'
  done <<< "$files" > "$tmp"
  jq -s '{
    tokens_session: ([.[]|select(.kind=="session")|.tokens]|add//0),
    tokens_all:     ([.[]|.tokens]|add//0),
    tooluse:        ([.[]|.tooluse]|add//0),
    agents:         ([.[]|.agents]|add//0),
    interrupts:     ([.[]|.interrupts]|add//0),
    clean_sess:     ([.[]|select(.kind=="session" and .interrupts<=1)]|length),
    long_sess:      ([.[]|select(.kind=="session" and .dur>=30)]|length),
    skills:         ([.[]|.skills[]?]|unique)
  }' "$tmp"; rm -f "$tmp"
}

# total = frozen + hot
total_agg() {
  local frozen hot; frozen=$(jq -c '.frozen_agg' "$CKPT"); hot=$(hot_agg "$(jq -r '.frozen_until' "$CKPT")")
  jq -nc --argjson f "$frozen" --argjson h "$hot" '{
    tokens_session: ($f.tokens_session + $h.tokens_session),
    tokens_all:     ($f.tokens_all + $h.tokens_all),
    tooluse:        ($f.tooluse + $h.tooluse),
    agents:         ($f.agents + $h.agents),
    interrupts:     ($f.interrupts + $h.interrupts),
    clean_sess:     ($f.clean_sess + $h.clean_sess),
    long_sess:      ($f.long_sess + $h.long_sess),
    memory:         $f.memory,
    uniq_skills:    ($f.uniq_skills // 0)
  }'
}

# identity: rolled once (random name + class + small stat jitter for flavor)
init_identity() {
  [[ -f "$SD/identity.json" ]] && return
  local nm cls; nm=$(rpg_random_name); cls=$(rpg_random_class)
  jq -n --arg name "$nm" --arg cls "$cls" --argjson cr "$(date +%s)" \
    --argjson ji "$((RANDOM%5-2))" --argjson jw "$((RANDOM%5-2))" --argjson js "$((RANDOM%5-2))" \
    --argjson ja "$((RANDOM%5-2))" --argjson je "$((RANDOM%5-2))" '{
      name:$name, class:$cls, created_at:$cr,
      jitter:{int:$ji,wis:$jw,spd:$js,att:$ja,end:$je}
    }' | atomic_write "$SD/identity.json"
}

# stats from the aggregate (floor(metric/threshold) + identity jitter, min 1)
write_stats() {
  local agg="$1" level="$2" cfg="$RPG_DIR/config.json" ji
  ji=$(jq -c '.jitter' "$SD/identity.json")
  local di dw ds da de ft
  di=$(jq -r '.stats.int_div // 8000' "$cfg"); dw=$(jq -r '.stats.wis_div // 18' "$cfg")
  ds=$(jq -r '.stats.spd_div // 130' "$cfg"); da=$(jq -r '.stats.att_div // 7' "$cfg")
  de=$(jq -r '.stats.end_div // 5' "$cfg");   ft=$(jq -r '.factions.threshold // 4' "$cfg")
  jq -nc --argjson a "$agg" --argjson j "$ji" --argjson lv "$level" \
     --argjson di "$di" --argjson dw "$dw" --argjson ds "$ds" --argjson da "$da" --argjson de "$de" --argjson ft "$ft" '
    def cl(v): if v<1 then 1 else v end;
    # earned points from a metric; jitter applies only after at least 1 is earned,
    # so a brand-new (empty) character is a clean Lv.1 with every stat = 1.
    def stat(v;d;j): (v/d|floor) as $e | (if $e>0 then $e+j else 0 end);
    {
      int: cl(stat($a.tooluse;$di;$j.int)),       # tool calls (agents + subagents)
      wis: cl(stat($a.memory;$dw;$j.wis)),        # memory notes
      spd: cl(stat($a.agents;$ds;$j.spd)),        # delegated agent/task runs
      att: cl(stat($a.clean_sess;$da;$j.att)),    # sessions with few interruptions
      end: cl(stat($a.long_sess;$de;$j.end)),     # long sessions
      computed_at_level: $lv
    } | . + {faction: (if (.wis+.end)-(.spd+.att) >= $ft then "order" elif (.wis+.end)-(.spd+.att) <= (-$ft) then "chaos" else "neutral" end)}
  ' | atomic_write "$SD/stats.json"
}

# title stars (0-10) from skill diversity
write_titles() {
  local agg="$1" level="$2" dt
  dt=$(jq -r '.stats.title_div // 10' "$RPG_DIR/config.json")
  jq -nc --argjson a "$agg" --argjson lv "$level" --argjson dt "$dt" '
    (($a.uniq_skills/$dt|floor)) as $s | {stars: (if $s>10 then 10 elif $s<0 then 0 else $s end), computed_at_level:$lv}
  ' | atomic_write "$SD/titles.json"
}

# Advance the checkpoint: fold the cooled hot tail into frozen, leaving only the
# active session in hot (so a growing transcript is never frozen and double-counted).
# Called on level-up or once a day. $1 is the already-computed frozen+hot aggregate.
shift_checkpoint() {
  local total="$1" active amt aj aintr
  active=$(find "$PROJECTS" -name '*.jsonl' ! -name 'agent-*' -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -1 | awk '{print $2}')
  [[ -z "$active" ]] && return
  amt=$(stat -c %Y "$active")
  aj=$(scan_file "$active"); aintr=$(grep -c 'Request interrupted' "$active" 2>/dev/null); aintr=${aintr:-0}
  aj=$(echo "$aj" | jq -c --argjson i "$aintr" '.+{interrupts:$i}')
  jq -nc --argjson t "$total" --argjson a "$aj" --argjson fu "$((amt-1))" '{
    frozen_until: $fu,
    frozen_agg: {
      tokens_session: ($t.tokens_session - (if $a.kind=="session" then $a.tokens else 0 end)),
      tokens_all:     ($t.tokens_all - $a.tokens),
      tooluse:        ($t.tooluse - $a.tooluse),
      agents:         ($t.agents - $a.agents),
      interrupts:     ($t.interrupts - $a.interrupts),
      clean_sess:     ($t.clean_sess - (if ($a.kind=="session" and $a.interrupts<=1) then 1 else 0 end)),
      long_sess:      ($t.long_sess - (if ($a.kind=="session" and $a.dur>=30) then 1 else 0 end)),
      memory:         $t.memory,
      uniq_skills:    $t.uniq_skills
    }
  }' | atomic_write "$CKPT"
}

# ── main ─────────────────────────────────────────────────────────────────────
init_identity
agg=$(total_agg)
tok=$(jq -r ".tokens_$XP_SOURCE" <<<"$agg")
level=$(rpg_level_from_tokens "$tok")
thr=$(rpg_threshold "$level"); nxt=$(rpg_threshold "$((level+1))")
jq -nc --argjson t "$tok" --argjson lv "$level" --argjson th "$thr" --argjson nx "$nxt" \
  '{tokens:$t, level:$lv, lvl_floor:$th, lvl_next:$nx}' | atomic_write "$SD/xp.json"

# level-up gate: heavy recompute only when the level actually grows
prev=$(jq -r '.computed_at_level // 0' "$SD/stats.json" 2>/dev/null || echo 0)
levelup=0; [[ "$level" -gt "$prev" ]] && levelup=1
if [[ "$levelup" == 1 ]]; then
  write_stats "$agg" "$level"
  write_titles "$agg" "$level"
fi

# advance the checkpoint on level-up OR once a day, whichever comes first —
# keeps hot small so the per-render cost stays flat forever
fu=$(jq -r '.frozen_until' "$CKPT" 2>/dev/null || echo 0)
if [[ "$levelup" == 1 ]] || (( $(date +%s) - fu >= 86400 )); then
  shift_checkpoint "$agg"
fi

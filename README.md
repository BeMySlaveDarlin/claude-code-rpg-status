# claude-code-rpg-status

![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)
![Platform: Linux | WSL2](https://img.shields.io/badge/platform-Linux%20%7C%20WSL2-blue)
![Shell: Bash](https://img.shields.io/badge/shell-bash-green)

Turn your [Claude Code](https://docs.claude.com/en/docs/claude-code) statusLine into an
**RPG character sheet**. Your hero levels up as you work — experience is the tokens you
spend, stats grow from how you actually use Claude Code (tool calls, subagents, memory,
session habits), and the live bars double as a genuinely useful dashboard.

![screenshot](assets/screenshot.png)

## What the bars mean

The hero flavor sits on top of real metrics, so the card is useful at a glance:

| Bar  | Shows                                  | Color logic                          |
|------|----------------------------------------|--------------------------------------|
| EXP  | progress within the current level      | white                                |
| STA  | context window used (stamina/fatigue)  | green → amber → red as it fills up    |
| MP   | 5-hour rate limit remaining            | blue → amber → red as it runs low     |
| HP   | 7-day rate limit remaining             | green → amber → red as it runs low    |

STA filling up tells you the context is getting full (time to `/compact`); MP/HP draining
tells you you're approaching a usage limit.

## How leveling works

- **Experience** = total tokens spent across your transcript history.
- **Level** follows a power curve: `level = floor(sqrt(tokens / BASE))`, `BASE = 15M`. Levels
  get progressively more expensive but never hit a wall.
- **Stats** are derived from real usage and recomputed on each level-up:

  | Stat | Grows from                                |
  |------|-------------------------------------------|
  | INT  | tool calls (agent + subagents)            |
  | WIS  | memory notes written                      |
  | SPD  | delegated agent/task runs                 |
  | ATT  | sessions with few interruptions           |
  | END  | long (≥30 min) sessions                   |

- **Faction** drifts from the balance of your stats: `WIS+END` (Order) vs `SPD+ATT` (Chaos).
- **Title stars** come from skill diversity (max 5 in a row; tiers 6-10 fill empty stars in).
- Name and class are rolled randomly once, at character creation.

Everything is global to your machine and grows across all your projects.

## Requirements

- **Linux or WSL2 only.** macOS and Windows-native are **not** supported — the engine relies
  on GNU coreutils behavior (`stat -c`, `date -d`, `find -newermt`/`-printf`, `xargs -P`).
- **Claude Code** with statusLine support.
- Command-line tools, all usually preinstalled on Linux:

  | Tool | Used for |
  |------|----------|
  | `jq` | parse transcripts, config, theme, state |
  | `awk` (gawk) | level curve & numeric formatting |
  | `find`, `grep`, `xargs`, `sort`, `wc`, `date` | scanning & aggregation |

  Debian/Ubuntu, if anything is missing:
  ```bash
  sudo apt install jq gawk findutils grep coreutils
  ```
  Optional: `git` (only for the quest/branch segment — hidden if absent),
  `curl` (only to regenerate `names.txt`, never at runtime).

## Install

```bash
git clone https://github.com/BeMySlaveDarlin/claude-code-rpg-status.git
cd claude-code-rpg-status
bash install.sh
```

The installer checks dependencies, copies the statusline + engine into `~/.claude/`, and backs
up any existing statusline. It then runs a **one-time scan** of your transcript history with a
progress bar, builds your character, and **only then** wires `statusLine` — so the moment the
bar turns on, your hero is already there (no minutes of empty RPG).

Scan duration depends on how much history is in scope — see `scan_months` below. With the
default (last month) it's quick; scanning your whole history can take a couple of minutes.

## Uninstall

```bash
bash uninstall.sh
```

Removes the statusline, engine, and character state, and unsets `statusLine` (Claude Code
falls back to its default). Your `*.bak.*` backups are left in place.

## Configuration

Everything customizable lives under `~/.claude/rpg/`:

- **`config.json`** — classes, faction labels, the level curve, the XP source, how much
  history to scan, and the stat divisors. Edit and save; the next render picks it up. Example:
  ```json
  {
    "classes": [ { "key": "warrior", "icon": "⚔", "name": "Warrior" } ],
    "factions": { "order": "Order", "chaos": "Chaos", "neutral": "Neutral", "threshold": 4 },
    "level": { "base": 15000000, "pow": 2 },
    "xp_source": "session",
    "scan_months": 1,
    "stats": { "int_div": 8000, "wis_div": 18, "spd_div": 130, "att_div": 7, "end_div": 5, "title_div": 10 }
  }
  ```
  - **`scan_months`** — how far back the initial scan reaches, in months. `1` (default) =
    last month only, so install is fast and XP reflects recent activity; `0` = your whole
    history (slower install, larger starting XP/level). It bounds **only the initial scan** —
    afterwards XP keeps accumulating forward from everything new, the window doesn't slide back.

  Add/remove classes, rename factions, retune the curve or the divisors — all here.
  `install.sh` will not overwrite an existing `config.json`.

- **`theme.json`** — every color as `"R,G,B"` (24-bit truecolor): bar/text colors and
  the segment backgrounds ("the card"). The statusline builds ANSI from it; built-in
  fallbacks apply if it's missing. Not overwritten on reinstall.

- **`names.txt`** — the hero name pool, one name per line. Random pick at character
  creation. Ships with ~13k fantasy names; replace or trim it freely.

Environment variables still override config (handy for one-off tweaks):
`RPG_LVL_BASE`, `RPG_LVL_POW`, `RPG_XP_SOURCE`.

## How it works under the hood

- `rpg/rpg-init.sh` — one-time full scan → a dated checkpoint (`frozen_agg` = everything
  older than a cutoff; the active tail stays "hot" and is never double-counted).
- `rpg/rpg-update.sh` — called from the statusLine on a ~10s throttle. Cheap per render
  (frozen + hot tail); the heavy stat/title recompute runs only on a real level-up.
- `rpg/rpg-lib.sh` — shared level curve + character generation (names from `names.txt`,
  classes from `config.json`).
- `rpg/config.json` + `rpg/names.txt` — all user-editable content (see Configuration).
- State lives in `~/.claude/rpg/state/` as small JSON files, written atomically.

## License

MIT — see [LICENSE](LICENSE).

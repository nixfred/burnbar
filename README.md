# Burn Bar 3.2

[![Version](https://img.shields.io/badge/version-3.4.0-00e5ff?style=flat-square&labelColor=0b111d)](CHANGELOG.md)
[![Platform](https://img.shields.io/badge/Omarchy-Shell%20Plugin-ff7a18?style=flat-square&labelColor=0b111d)](manifest.json)
[![Tests](https://img.shields.io/badge/tests-506%20passing-10b981?style=flat-square&labelColor=0b111d)](tests/test.sh)
[![License](https://img.shields.io/badge/license-MIT-8b5cf6?style=flat-square&labelColor=0b111d)](LICENSE)

Burn Bar puts AI subscription usage, token activity and local compute in the
Omarchy bar. Open it to see how much quota you have left, when it resets
and how much you can use each day. It tracks Antigravity, Claude, Codex, Grok, Kimi, Zcode, OpenCode Go, local GPUs
and shared Ollama servers.

![Burn Bar v3.2.2 showing five sample plans, reset times and daily targets](docs/img/budget-322.png)

## What's new in 3.2

- **Today** shows the percentage used, the target and the amount still
  available until local midnight or reset, whichever comes first. The target
  uses the quota available at midnight. A fresh reset starts a shorter day.
  If the baseline is missing the row stays hidden. The daily rate above it
  looks forward from now, so the two figures can differ.
- **History** (H) compares yesterday, the last 7 days and the last 30 days
  with the preceding periods. These are completed local days. Changes are in
  percentage points. A weekly quota can add up to more than 100% in a month.
- **Utilization** shows what fraction of the even allowance you used during
  measured hours. Below 50% of pace counts as light use. Gaps longer than 30
  minutes are excluded. A comparison needs 80% coverage in both periods,
  and a utilization verdict needs 80% of the last 30 days.
- **Reading age** appears next to each account. Snapshots expire for advice
  after 15 minutes. The next-hour suggestion checks weekly and five-hour
  headroom and favors live measurements. A delayed provider retries separately.
- **Private sync** is optional. The two machines exchange quota readings for
  identifiable matching accounts and current windows over SSH.

![History with example subscriptions and percentage comparisons](docs/img/history-32.png)

## Budget and display

- **Budget comes first.** Each measured plan shows its remaining percentage,
  sustainable daily share and a comparison of quota used with time elapsed.
  **Show tokens** switches to the activity view.
- **Order the subscriptions in Setup.** Move a row up to move it left.
  The strip, tooltips, gauges and cards follow the chosen order.
- **Know when to slow down.** Each card separates the provider's reset from
  a possible early runout and an optional break. **LIMIT HIT** means the
  provider reports that you've used the full quota.

The budget, history and setup screenshots are Qt renders with sample accounts and
usage. The architecture and feature illustrations below are from 3.0.

## System Architecture

![Burn Bar 3.0 System Architecture](assets/architecture.jpg)

```mermaid
flowchart LR
  subgraph Sources["Telemetry Sources"]
    Cloud["7 Cloud AI Lanes\n(Antigravity, Claude, Codex, Grok, Kimi, Zcode, OpenCode Go)"]
    LocalGPU["Local GPU Telemetry\n(NVIDIA, AMD sysfs, Jetson, Ollama)"]
    SharedMeter["Shared Ollama Box\n(ollama-meter HTTP Proxy + Local Ledger)"]
  end

  subgraph Engine["Collection & Background Service"]
    Collect["bin/burnbar-collect\n(Incremental Cache, Limits, Pace Math)"]
    Status["bin/burnbar-local-status\n& bin/burnbar-local-control"]
    Svc["Service.qml\n(State, Timers, SIGKILL Watchdogs)"]
  end

  subgraph Deck["Omarchy Flight Deck"]
    Strip["BarWidget.qml\n(Thermal Heat Strip & Pace Flames)"]
    Cockpit["BurnPanel.qml\n(Zero-Scroll Cockpit & Setup Deck)"]
  end

  Cloud --> Collect
  LocalGPU --> Status
  LocalGPU --> Collect
  SharedMeter --> Collect
  Collect --> Svc
  Status --> Svc
  Svc --> Strip
  Svc --> Cockpit
```

### Tracked Lanes At a Glance

| Lane | Source | Plan Limits / Quota | Strip & Cockpit Role |
|---|---|---|---|
| **Antigravity (`agy`)** | `~/.gemini/antigravity-cli/brain/*/logs/transcript.jsonl` | Live via `omarchy-agent-usage-agy` + paused-token snapshot mode | Far-left electric-blue lane, tier/account label, Ultra 5-hour window support |
| **Claude** | `~/.claude/projects/**/*.jsonl` (`message.id` final revision) | Live weekly + 5-hour session window | Left half of mirrored pair, hot 5-hour lockout priority |
| **Codex** | `~/.codex/sessions/**/rollout-*.jsonl` (cumulative deltas) | Live weekly + 5-hour session window | Right half of mirrored pair, deduped against rate-limit refreshes |
| **Grok** | `~/.grok/sessions/**/updates.jsonl`, `~/.grok/agent-host/sessions/*/usage.json` | Billing log + Grok Bot app store snapshot | Narrow lane + card, automatic plan-change detection |
| **Kimi** | Claude transcripts filtered by `kimi-*` model id | Direct HTTPS `/usages` + `/me` when `KIMI_API_KEY` is set | Narrow lane + card, 5-minute backoff on empty/failed probes |
| **Zcode** | `~/.zcode/cli/rollout/model-io-sess_*.jsonl` | Burn only (no public quota endpoint) | Narrow lane + card, ring-safe request-id retention |
| **OpenCode Go** | `~/.local/share/opencode/opencode.db` (`providerID = 'opencode-go'`) + quota API (`OPENCODE_GO_API_KEY` or `auth.json`) | Direct HTTPS `/inference/go/v1/usage` (rolling 5h, weekly 7d, monthly) | Narrow gold lane + card, weekly primary gauge, WAL-safe read-only token strip |
| **Shared Ollama (`hex`)** | Local ledger (`"source": "hex"`) + optional `hexUrl` (`/api/ps`, `/api/tags`, `/_meter/usage`) | Whole-box VRAM, warm models, swaps, multi-client tok/s | Dedicated `HEX` card (auto-merges with local lane when pointed at the same box) |
| **Local GPU** | Ollama journal / `ollama-meter` + NVIDIA / AMD sysfs / Tegra telemetry | Offload share + GPU load, power, temp, VRAM, clock | Rightmost violet reactor core + load strip + Model Control |

## How to make your quota last

**Resets Tue 3:00 PM (in 2d 5h)** means your provider refreshes that usage
limit at 3 PM Tuesday in your local time. A five-hour session and a weekly
quota can reset at different times. Billing renewal is separate.

**Target 12.4%/day** means you can use up to 12.4% of the full quota over
the next 24 hours. Burn Bar divides what's left by the time until reset and
rounds down. With less than a day left it shows an hourly target. In the
last hour it shows how long the remaining quota needs to last.

Suppose you've used 15% of a seven-day plan. You have 85% left in both cases.

| Time since reset | Time left | Target | What to do |
|---|---:|---:|---|
| 4 hours | 6d 20h | 12.4%/day | **SLOW DOWN**. Use up to 12.4% per day. Or pause for 21h 12m to catch up. |
| 24 hours | 6d | 14.1%/day | **ON TRACK**. Keep working within the daily target. |

A break is optional. In the first example, taking a break until 25h 12m
into the week lets time catch up with the 15% already used. You still have
85% left when the break ends. Only the provider can restore quota.

| What you see | What to do |
|---|---|
| **UNDER BUDGET** or **ON TRACK** | Keep using the plan within its target. The bright tick marks time elapsed, and the fill shows quota used. |
| **SLOW DOWN** | Follow the lower target or switch plans. “At this rate, out by” estimates when you could run out if you keep going at your recent rate. |
| **ALMOST OUT** | Save large tasks for later. Even 99.6% used leaves a little quota. |
| **LIMIT HIT** | Switch plans or wait until the time marked **Resets** for that limit. |
| **Reset time unknown** | Check the provider for the next reset. Burn Bar keeps the measured percentage and leaves the target blank. |

The recommendation above the cards follows these rules.

- **It needs a choice.** Two or more subscriptions, or it says nothing. One sub
  leaves nothing to choose between.
- **Never the local GPU.** This is about where you stand on your plans, not
  about where work should run.
- **Only a sub that is ahead is ever suggested.** The winner is the one with the
  most plan left against the clock it has left, which compares a week and a
  month on the same scale and turns into earliest-deadline-first as a reset
  nears.
- **A lane you unticked is left out.** No card, no cells, no badge, no advice.
- **Short limits count.** A full or nearly full five-hour quota can block
  a plan even when it has plenty left this week. Burn Bar also skips plans
  projected to run out before reset.
- **Snapshots have a timestamp.** Grok reports quota at startup. Burn Bar
  requires five times the usual margin to recommend that plan. When it
  detects usage since the snapshot, it withholds the target and recommendation
  until it gets a new reading.
- **Timers keep counting down.** The exact provider reset anchors the clock.
  An older measurement can limit how much credit is banked while usage continues.
  The clock still advances, so the same reading keeps the same catch-up time.
- **It does not flap.** The current pick keeps the job until another is clearly
  better, not better by a rounding.

## Install

```sh
omarchy plugin add https://github.com/nixfred/burnbar.git --enable
```

Pick a bar section when asked (it defaults to `center`). Later:

```sh
omarchy plugin update nixfred.burnbar     # pull the latest
omarchy plugin remove nixfred.burnbar     # take it out again
```

Requirements: a stock Omarchy install. `python3` is already there. Burn Bar
detects which AIs you use from their transcripts and usage records
(`~/.claude/projects`, `~/.codex/sessions`, `~/.grok/sessions`,
`~/.zcode/cli/rollout`, `~/.gemini/antigravity-cli/brain`, and
`~/.local/state/omarchy/agents/usage/agy.json`) and only draws those lanes. No
Codex? That lane is omitted, not left cold. The local GPU lane appears only
when a **compute GPU** is detected: NVIDIA, AMD, or a Jetson. Intel
integrated graphics does not count. Default Ollama is this machine
(`http://127.0.0.1:11434`). For a Jetson on the tailnet set `localHost` to
`nano` and `ollamaUrl` to `http://nano:11434`, with `ssh nano` logging in
without a prompt and `./nano/install.sh` run once for the token meter.
Horizontal bars only: the strip lays its lanes across the bar's length and
does not rotate for a left or right bar.

Read [SECURITY.md](SECURITY.md) before installing. Burn Bar opens your local AI
coding transcripts (Claude, Codex, Grok, Zcode, and Antigravity) and OpenCode's
local SQLite metadata (`opencode.db`) to count tokens. It keeps numbers, model names and opaque message/request ids from them,
never text, and it triggers Omarchy's own usage collectors, which contact your
providers with the sign-ins you already have.

Local AMD telemetry reads available `amdgpu` DRM/sysfs counters for
device-wide GPU utilisation, temperature, clock and power. Unsupported
counters are withheld. Dedicated VRAM counters are omitted because they
do not describe an integrated GPU's shared-memory budget. A resident
Ollama model is still required for the lane to report inference activity.

## The strip

The chip names a subscription and says `SLOW DOWN`, `ALMOST OUT` or `LIMIT HIT`. Click it to
dismiss that warning until the window resets or the warning gets worse.
When no warning is active, the chip can suggest a subscription to use next.
Turn off **Suggest a sub** in Setup to keep warnings only.

A five-hour warning can appear here too. `CLAUDE 5-HOUR  OUT IN ~40M` means
your recent usage could exhaust the session in about 40 minutes. Slow down or
switch plans. `CLAUDE 5-HOUR  RESETS IN 2H` means the session limit is already
hit and will refresh in two hours. Hover for the local reset time. Only the
five-hour warning pulses while it has the chip.

The default subscription order is Antigravity, Grok, Claude, Codex, Kimi,
Zcode, OpenCode Go. Only detected and enabled lanes appear. When Claude sits immediately
before Codex, the newest cells of the pair meet at a shared divider. Other
arrangements use independent timelines. Local compute stays at the right.

Colour carries the token count, on a ramp that runs cold ember → agent colour →
amber → white-hot. Both agents converge on the same white at the top, because a
maxed-out burst should look equally alarming whoever caused it. Height is only a
secondary swell (72%→100%) so the strip has a profile without stealing the story
from colour.

Each metered cloud lane carries its own framed vertical quota column beside its
heat cells, drawn in a deliberately different visual language so burn rate and
plan percentage are never confused. Every quota bar carries a bright white-hot
even-pace tick and pulses above 90%.

Right of a hard rule sits the **local intelligence** lane: a reactor core plus a
violet strip of live load on the Ollama box. It is deliberately narrower than
a third of the widget, because free local compute must never read at the same
weight as metered cloud spend, and it is on a different clock entirely
(percent per second, not tokens per half hour). When no cloud lanes are shown,
the local lane expands across the full strip cleanly.

The whole strip sits inside a recessed machined housing bezel (turning urgent
red on collector fault). Each lane carries a tinted plate, vertical thermal cell
gradients, and a baseline in its own identity hue (Antigravity electric blue,
Claude orange, Codex teal/emerald, Grok violet, Kimi cyan, Zcode amber,
OpenCode Go gold, local violet). Hover over a cloud lane to see its token totals, account, quota,
reset time, usage target and any five-hour warning. Grok and paused Antigravity
also show when the last snapshot was taken. The local lane shows state, load,
backend, resident model and warm-model count.

| Input | Does |
|---|---|
| Hover a section | Tooltip for that agent alone |
| Left click | Opens the cockpit |
| Middle click | Forces a fresh collector run and a local poll |

Motion is data, never decoration:

| Effect | Means |
|---|---|
| Ember flicker | scales with each cell's own heat, cold coals sit still |
| Impact shockwave | a band riding outward from the now line: new burn just landed |
| Rising sparks | density and speed follow total energy across all active lanes |
| White-hot filament | a cell that is genuinely at the top of the ramp |
| Reactor pulse | a local model is inferencing; the halo inflates with load |
| Idle drift | a slow travelling swell, so calm never looks broken |
| Solid red + urgent bezel | fault. No idle animation, so an outage cannot hide |

## Pace flames

![Before and after: the strip, then the pace flames, in the same bar](docs/img/pace-flames.png)

The strip is an instrument. In a crowded bar beside 14 px icons it can also be a
lot to look at, so `look: "flames"` swaps it for one icon-sized flame per pace
state. Tick **Pace flames** in SETUP, or set it in `shell.json`. The cockpit
behind it is the same.

Colour says where a subscription stands against an even spend of its week (or
month, for Kimi):

| Flame | Means |
|---|---|
| Red, on fire | Above pace, almost out, at the limit or projected to run out early |
| Green, steady burn | On track according to the card |
| Blue, gone cold | Under budget by at least one percentage point |
| Dashed grey | Not measured: no limit reading, or one too old to trust. Never guessed |
| Grey, struck through | The collector failed. Not red, because red now means on fire |

The flame and card use the same verdict. Slowing down is suggested when
usage exceeds even pace by more than one percentage point and exceeds
105% of that pace. Near-empty and projected early runout warnings take priority.

Size is how hard a subscription is burning right now: its newest heat cell, with
the one before it fading out across the current bucket so a busy flame does not
drop to an ember on the half hour.

Subscriptions in the same state share one flame, as big as the hardest burn
among them. When the states differ the flames sit in one box, hot to cold. Hover
for which subscription is which and the two numbers that decided each colour.

The colours come from the Omarchy theme and are ranked by how far they stand out
from the bar: red the most, because a plan in debt can stop the work; blue in
the middle; green faded, because on pace needs nothing from you. Ranking by
contrast keeps them apart in themes whose blue and green nearly match. Only the
flame for the plan with the active five-hour warning pulses.

## The cockpit

Click the strip to open the cards. The header shows the combined token total
over the selected history window. All visible cards share one row, including
Hex and the local GPU. Narrow cards stack charts above their details. Only
long quota, model and client lists scroll inside their cards.

- **Budget** shows the remaining quota and sustainable rate. The graph plots
  usage against a dashed line for even spending. A second dashed line projects
  usage at the current rate when enough history exists.
- **Show tokens** leads with raw activity. Cards without a usable quota
  automatically show tokens. The chart, token mix and model breakdown use
  the selected history window. Totals include fresh input, cache writes and
  output. Cache reads are shown separately.
- **Additional windows** show their own usage and reset times. Expired or
  unreadable values stay blank until the provider reports a usable reading.

**5-hour session limits** appear automatically when you're close to the
limit, likely to run out early or already at the limit. The row separates
the predicted runout from the session reset. Turn on **5-hour windows**
in Setup to keep them visible all the time.

**Suggested pauses.** If your current rate would use up the daily share
within 12 hours, the strip can suggest a break (`PAUSE BY 4:40P`). You can
also slow down and follow the target on the card. When
every cloud subscription is resting or spent and a shared Ollama box is online,
idle, and has a model warm, the strip offers `USE HEX` and the cockpit banner
names the warm model ready for offload.

### The glow

A card lights up for one reason, which you choose in SETUP. One reason at a
time on purpose: a glow that could mean four things tells you nothing from
across the room. Over pace climbs amber to red and breathes while there is
still something to slow down; a window that is already spent burns steady.
Burning now also lights the local GPU card while the GPU is working.

### Setup

Under **Subscriptions / Display order**, use the up and down arrows to move
a subscription left or right. Changes save immediately. Turn a row off to hide
it without losing its place. **Show all lanes** changes visibility only.
**Restore default order** resets the sequence without changing visibility.
The local GPU stays separate. Pace flames still group subscriptions by state.

Choose the card headline, glow, history window, gauges, account labels and
effects in the same panel. The shell plugin settings hold the bar width,
refresh intervals and server addresses.

![Subscription order arrows, visibility switches and display controls](docs/img/setup-31.png)

### The local GPU card

<img src="docs/img/local-card.png" alt="The LOCALHOST card on an RTX 5070 laptop" width="360" align="right">

It has no plan to run out of, so it leads with what it kept off the frontier
models instead. It is never suggested as a sub to use, and it only glows for
"burning now". This one is an RTX 5070 laptop at idle: 5 W, 57 degrees, 13
models installed, none warm.

<br clear="right">

**What the local GPU card shows**

- The box's name and state (LOCALHOST / NANO · IDLE / INFERENCING / OFFLINE),
  then the GPU name, backend (`CUDA`, `ROCM`, or `TEGRA`), and the local
  runtime's version (Ollama, or Strata when selected or auto-detected).
  If residency answered but hardware telemetry or ssh did not, this line turns
  red and says why, never a board full of zeros.
- *Local tokens*: how many tokens burned on the local runner (the Ollama box or
  Strata) over the same window, with a gauge for the **offload share**: local
  tokens as a fraction of everything that burned (local + all cloud agents).
  Below it, prompt / generated counts and the model that did most of the work.
  The header offload share, the local GPU card's token summary, and the strip's
  local tooltip all carry the same numbers. Strata's counts come from its own
  finished-request metrics rather than an `ollama-meter` journal.
- Six telemetry tiles in two columns show GPU load
  with the runner processes' CPU share, power draw with the GPU rail underneath
  where available, temperature with a plain-language state, memory used of total
  with the models' share (when the runtime reports it) and free headroom, GPU
  clock against its ceiling, and loaded-model count with sample age and poll
  interval.
- Load and power traces, one cell per sample: height is intensity, brightness
  is recency. The caption states the span the ring actually covers.
- *Resident models*: for Ollama, everything it currently holds in memory:
  parameter count, quantisation, family, the VRAM each one actually occupies,
  context length, and "evicts in" (or "pinned"), read from Ollama's own
  `expires_at`. For Strata, the single configured model, its context length,
  and whether it is loaded or inferencing (in-flight request state comes from
  Strata itself, not from desktop GPU load). Strata does not report per-model
  VRAM or an eviction deadline, so those fields are omitted rather than
  guessed. Long lists scroll in place inside a bounded density-aware box so
  they never push the footer off screen. Subscription cards also keep the
  **BY MODEL** list within the card.
- *Model control*: for Ollama, pick any installed model and **Load & keep warm**
  (`keep_alive: -1`) or **Unload** (`keep_alive: 0`) without leaving the bar.
  A load first drops the box's page cache over ssh (see "On nano" below);
  embedding-only models are warmed through `/api/embed`, since generate
  refuses them. For Strata, the drawer shows its single configured model with
  **Load** and **Unload**; Strata has no pin operation, and Unload is disabled
  while a request is in flight. Switching Strata models is done in Strata.

Inside the panel `R` forces a refresh and `Esc` closes it. A figure the board
does not expose reads as zero: its bar hides and its value shows as `--`; the
tiles themselves stay, so the column keeps its shape.

## Where the numbers come from

`bin/burnbar-collect` (Python 3, standard library only) reads the raw
transcripts, the only place per-turn token deltas with timestamps actually
live:

- **Claude**: `~/.claude/projects/**/*.jsonl`, assistant lines carry
  `message.usage`. The same message is re-serialized up to 3× as it streams,
  each revision with more output, so `message.id` is the mandatory dedupe key
  and the largest revision is the one that counts. Counts fresh input + cache
  writes + output; cache *reads* are excluded from the heat map as the cheap
  path that would swamp the graph, and carried separately for the token-mix
  line.
- **Codex**: `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`, `event_msg` lines
  where `payload.type === "token_count"` carry `info.total_token_usage`, a
  cumulative counter. Deltas of that counter are what gets counted: a
  rate-limit refresh re-emits the same `last_token_usage` with an unchanged
  total, and counting `last_token_usage` counted it twice (13 times across 130
  rollouts on the development machine).
- **Grok**: `~/.grok/sessions/**/updates.jsonl`, `_meta.totalTokens` rise per
  `promptId` (an estimate). Newer sessions keep exact per-turn counts in
  `~/.grok/agent-host/sessions/<id>/usage.json`, which wins when a session has
  both. Weekly credits from
  `~/.grok/logs/unified.jsonl` billing snapshots. The plan name (`SuperGrok
  Heavy`, shown as `Heavy plan`) is in the same snapshot; a change inside the
  week is noted on the card and the pace keeps the whole week but forgets the
  samples measured against the old plan.
  The Grok Bot desktop app writes no such log: its weekly percent, reset and
  plan (`Grok Bot Plan`) come from the `weekly-usage.cache` slice it keeps in
  `~/.config/Grok Bot/sand-client-persistence` (`GROK_BOT_STORE` overrides),
  and the newer of the two readings wins. Grok Bot keeps no token counts on
  disk, so its lane has a weekly figure but no burn.
- **Zcode**: `~/.zcode/cli/rollout/model-io-sess_*.jsonl`, one line per
  completed model request with its own usage object and the model id that
  served it. zcode's inputTokens is a bundle (input plus cache write plus
  cache read), so the fresh input is taken back out before the heat; cache
  reads ride in the split and stay out of it. The rollout store is a ring
  rather than a ledger (three files, a 64 MiB reset, deletions), so requests
  already counted survive their file being truncated or deleted until they
  age out of the window, de-duplicated by request id. Burn only: no plan
  meter is read (Z.ai's quota endpoint is undocumented), so the lane has no
  limits rows and no pace advice. Only this machine's rollout directory is
  read; the older `agents/*` transcript store is not read. Request IDs must
  be nonempty strings without control characters; unusable IDs are skipped
  with one warning per file scan, and full IDs are kept for deduplication.
  Upgrading from the earlier Zcode cache rebuilds this lane from disk;
  already-deleted legacy rollouts cannot recover their full IDs and are dropped.

- **Kimi**: runs through Claude Code transcripts, separated from Claude by
  model id (`kimi-*`). When `KIMI_API_KEY` is set (in the environment or
  `~/.env`), `bin/burnbar-collect` fetches quota windows from `/usages` about
  every four minutes and plan tier plus owner identity from `/me` about twice
  a day (with a 5-minute backoff on empty or failed responses).
- **Antigravity (`agy`)**: `~/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl`
  (`AGY_DIR` overrides `~/.gemini/antigravity-cli`). Live plan limits, tier, and
  signed-in account label come from `~/.local/state/omarchy/agents/usage/agy.json`
  maintained by `omarchy-agent-usage-agy`. Google AI Ultra exposes only a
  5-hour session window, so Antigravity keeps that window visible even when
  5-hour windows are hidden for other plans.
- **OpenCode Go (`opencode`)**: reads local `opencode-go` assistant token
  counts, model IDs, and session IDs strictly read-only (`?mode=ro`,
  `json_extract` only — never message text, `part`, or `credential`) from
  `~/.local/share/opencode/opencode.db` (`session_message` on v2, falling back
  to `message` on v1, with DB+WAL mtime caching and reasoning tokens folded
  into output). Plan quota (rolling 5-hour, weekly 7-day, and monthly meters;
  weekly drives the bar gauge and daily pacing) comes from a decoupled HTTPS
  job polling `https://opencode.ai/inference/go/v1/usage` every four minutes
  using `OPENCODE_GO_API_KEY` (env or `~/.env`) or read-only
  `~/.local/share/opencode/auth.json` (`opencode-go.key`), with differentiated
  backoff (5 minutes transient, 1 hour HTTP 401, 6 hours HTTP 403; editing the
  credential file clears backoff immediately).
- **Limits**: read straight off the records `omarchy-agent-usage-update` keeps
  in `~/.local/state/omarchy/agents/usage/`. Burn Bar keeps those records
  fresh itself by running `omarchy-agent-usage-update --limits-only` for
  whichever of `claude`, `codex`, and `agy` are present every
  `limitsRefreshSec` seconds and whenever you open the panel,
  because nothing else guarantees they are: 1.3.0 presented an 8-hour-old
  record with every Claude limit at 0% as live. The time each figure was
  *measured* travels with it, read from Omarchy's probe cache, which only a
  successful probe writes, because the record itself is re-stamped with cached
  limits whenever a probe fails, along with the record's status text. A
  figure the service cannot vouch for, measured too long ago, a window whose
  reset time has passed, a value it could not read, is withheld and
  labelled, never shown as 0%.

Two clocks. The strip and chart use grid-aligned buckets so cells march
instead of jittering; the grid holds `bars - 1` whole buckets plus the partial
newest one, so it reaches back a little less than the window. Every headline
number, totals, rates, turns, activity, split, by-model, is computed over
the exact trailing window from the timestamped points, and the 5-minute and
1-hour rates are exact trailing sums too.

Every point carries the input / cache-write / output / cache-read split, and the
collector reports turns, first and last activity and the peak bucket per
agent, which is what the cockpit's tiles and token-mix lines are built from.

Output goes to `~/.local/state/omarchy/burnbar/history.json`. State deliberately
never lives inside the plugin directory: a plugin writing in its own dir makes
Omarchy rebuild every plugin service.

Run it by hand to check what the widget is seeing: `burnbar-collect --help`
lists the flags the service passes, and `--print` echoes the payload it just
wrote. If it cannot reach its state directory it says so in one line and exits
non-zero rather than dumping a traceback into the service journal.

Scanning is incremental twice over: a file whose size and mtime are unchanged
replays its cached contribution, and a file that merely grew is read from the
previous byte offset rather than re-parsed whole, but only if the 48 bytes
just before that offset still read the same, so a rewrite that happens to be
longer is not mistaken for an append. Cached points older than the longest
supported window are pruned, cache entries are validated before they are
believed, and one collector at a time holds a lock on the state directory.
Cold run ~2s, warm ~150ms, which is what makes a 5-second refresh reasonable.

**Local**: `bin/burnbar-local-status` asks Ollama's `/api/ps` at `ollamaUrl`
what is resident and `/api/version` which build is running, then runs one
shell snippet over `ssh localHost` that reads the Jetson's sysfs: GPU load
and clock from the nvgpu devfreq node, the gpu thermal zone, the INA3221
power rails (VDD_IN is the board, VDD_CPU_GPU_CV is what inference moves),
the fan PWM, `/proc/meminfo` for the unified memory, and the ollama
processes' CPU ticks sampled 200 ms apart. `nvidia-smi` exists on a Jetson
and answers `[N/A]` to every query; `tegrastats` needs a second per sample;
sysfs is instant and needs no privilege. Either channel can fail alone:
no HTTP is OFFLINE, no ssh is "no hardware telemetry" with the reason.
Nothing about load is persisted anywhere, so the service keeps its own
rolling ring of samples; that ring *is* the local lane and the cockpit's
traces. `bin/burnbar-local-control` lists installed models via `/api/tags`
and `/api/ps` (on panel open, on refresh, and after every action) and warms
or evicts one through `/api/generate` with `keep_alive`, or through
`/api/embed` for a model whose `/api/show` capabilities say it can only
embed. A warm first runs the box's `ollama-prepare.sh` over ssh to drop its
page cache.

**Local tokens**: Ollama persists no per-request token counts anywhere and
exposes no metrics endpoint (0.15.0: `OLLAMA_DEBUG=1` adds only the
prompt-cache slot line). Every response *does* carry `prompt_eval_count` and
`eval_count`, so `nano/ollama-meter.py` sits on Ollama's public port on the
box, forwards everything byte for byte, streams relayed chunk by chunk,
and writes one journal line per request with the counts off the way out:

```
meter ts=1788649667803 path=/api/generate model=llama3.2:3b status=200 prompt=33 eval=53 ms=2744 client=100.64.0.2
```

Whatever asks, this widget, a voice server, `ollama run`, is counted the
same. The collector reads that unit's journal over ssh, incrementally by
cursor with a server-side filter: one round trip per run. Burn is prompt +
generated; cache reads are 0 because Ollama does not report prompt-cache
hits. Only status 200 counts. The offload share is local burn divided by all
burn over the window. If ssh fails or the meter is not installed, the panel
says so in red rather than showing a confident 0.

**Local work Ollama never sees**: a local model served by something other
than Ollama (local-ai on TabbyAPI) or an NPU embedder writes no journal line, so
moving work onto it used to *lower* the offload share. Their callers append one
line per request to `$XDG_STATE_HOME/omarchy/burnbar/local-usage.jsonl`
(`BURNBAR_LOCAL_LEDGER` overrides the path):

```
{"ts": 1789308795051, "source": "local-ai", "model": "Qwen3.5-9B-EXL3-4bpw", "prompt": 18, "output": 1, "estimated": true}
```

The collector reads it incrementally, like a transcript, and adds each line to
the local lane under `source:model`. Calls that go to Ollama must not be written
there, because the journal already counts them. `estimated` marks counts derived
from words ×1.3 when the server reports no usage. Writers rotate the file to
`.1` at 4 MB.

**A shared Ollama box you only call over HTTP (hex)**: nothing to ssh to and no
journal to read, and Ollama keeps no per-request count of its own, so the
caller is the only place the numbers exist. Whatever calls the box appends the
same ledger line with `"source": "hex"`, taking `prompt` and `output` from the
`usage` block of each reply:

```
{"ts": 1793673727093, "source": "hex", "model": "chat", "prompt": 900, "output": 300}
```

Add `"ms"` (how long the request took) and the card also shows generation speed.
Those tokens count toward the local lane and the offload share once, exactly as
above. hex gets a card of its own beside the subscriptions, in its own colour,
and the card is about the whole box, not this machine: with `hexUrl` set, Burn
Bar samples what the box itself reports to any caller (`/api/ps`, `/api/tags`,
`/api/version`) every 30 s into `hex-samples.jsonl`. The card shows the memory
resident now, how many models are warm of how many are installed, the memory held
over time, the peak, how often the resident model swapped, how much of the time
something was loaded, and a leaderboard of which models stayed warm longest, all
from every client at once. Tokens and tok/s stay on the card in their own strip
marked "this machine only", because Ollama keeps no per-request count and only the
caller sees them. It does not depend on the local GPU lane.

**All of hex's tokens, from every client**: put `nano/ollama-meter.py` in front of the
box's Ollama (`hex/INSTALL-METER.md` is the setup guide; `hex/ollama-meter.service`
the unit). Besides journalling a line per request it keeps a bounded,
lock-serialized record of them (counts, model and client only, never prompt or
reply text), enforces RFC 9112 framing, body caps, and client timeouts, and
answers `GET /_meter/usage?window=MINUTES&buckets=N` itself. When `hexUrl`
answers that, the card's token strip becomes "ALL CLIENTS": requests and
failures, tok/s, input against output, a leaderboard by model and one by client,
and how many requests are in flight. Plain Ollama answers 404 and the card keeps
the this-machine strip. `model` is whatever the caller asked for (an alias such
as `chat` stays `chat`). Set **Shared Ollama box URL** (`hexUrl`, e.g.
`http://hex:11434`) and Burn Bar also asks the box's `/api/ps`, `/api/tags`, and
`/api/version` for warm models and memory: cached every 30 seconds with a 3
second timeout, and the URL is never written to `history.json`. Left empty, Burn
Bar never touches the network for it. A box that does not answer shows in red as
unreachable, and the counts stay. The card appears once hex has logged a request
or a URL is set, on any machine.

**On nano / remote Ollama hosts**: `./nano/install.sh [host] [--jetson]` streams
the meter files via `tar | ssh --` into a private `mktemp -d` (`0700`) with
passwordless sudo and installs the hardened `ollama-meter` unit (DynamicUser,
`StateDirectory=ollama-meter`, `0.0.0.0:11434` -> `127.0.0.1:11435`) plus the
loopback drop-in `ollama.service.d/zz-burnbar.conf`. On Tegra/Jetson hosts
(`/etc/nv_tegra_release` or `--jetson`), it also applies `OLLAMA_NUM_PARALLEL=1`
and `/etc/sysctl.d/90-burnbar-ollama.conf` (`vm.min_free_kbytes = 1048576`),
because a Jetson's GPU and page cache share one memory pool where contiguous
1-2 GiB allocations otherwise fail with `cudaMalloc` out-of-memory after cache
growth. Non-Jetson hosts and unprivileged containers skip those Tegra-only
overrides cleanly. The rollback commands are in the script's header.

Python 3 with no third-party imports is deliberate. Omarchy depends on `uwsm`
and `kitty`, both of which depend on `python`, so `python3` is present on every
Omarchy install; `bun` is not an Omarchy dependency and cannot be assumed.
Version 1.0 shipped its collector on bun and rendered nothing on a stock
install, silently. That is why 1.1 exists.

If the collector cannot run, the strip turns solid red and the tooltip says why.
The service uses `--independent` to collect each source with a four-second
deadline. The controller publishes the completed results, flags delayed
sources and retries them on the next tick. A 75-second watchdog protects the
controller itself. The original percentage log remains authoritative. A
local SQLite index reads appended samples, rebuilds after log replacement
and prunes old data on a daily pass. History is kept for 63 days.

## Optional private quota sync

On each trusted machine, put a private `peer.json` in the Burn Bar state
directory (`$XDG_STATE_HOME/omarchy/burnbar` or
`~/.local/state/omarchy/burnbar`). Use mode 0600. Set `host` to the other
machine's existing SSH alias and `key` to the same randomly generated
32-byte value in lowercase hexadecimal on both machines. Keep that value
private. Removing the configuration from both ends disables sharing.

Once per minute Burn Bar reads the other machine's small export over SSH.
An import needs a newer live measurement no more than 15 minutes old, a
matching account and plan, the same set of quota labels, and resets within
one minute. If one Antigravity probe omits the plan name, both the
five-hour and weekly reset must match exactly for that account. Different
known plans never match. Codex and Claude require matching workspace IDs.
An unidentifiable account, a snapshot, or an incompatible reset stays local.
Only the quota reading changes. Token activity, account names and transcripts
stay on the machine where they were recorded. See [Security](SECURITY.md).

### Other machines

Transcripts exist only where an agent ran. If you drive the same accounts from
more than one box, for example a laptop whose bar you watch and a server you
run Claude Code or Codex on over ssh, the plan-limit gauges already see all of
it (they come from the provider), but the strip and the token totals would show
only this machine's share. Name the other boxes in `sources`:

```json
{ "id": "nixfred.burnbar", "sources": "thx" }
```

Each one is an ssh alias, and needs key-based ssh and `python3`. Nothing is
installed there. Every 30 seconds at most (the strip still refreshes every few
seconds from the last answer), `burnbar-collect` runs `ssh <host> python3 -
--emit` with itself on stdin. In `--emit` mode it scans that machine's
transcripts with the same extractors and its own incremental cache (under
`~/.local/state/burnbar-source/`, apart from any Burn Bar running there), prints
the points inside your window and exits. It reads no limits and makes no
network calls of its own.

What comes back is per turn: a timestamp, token counts, the message or request
id, and the model name. Sessions are named by a hash of their path, so project
names never cross. Claude, Zcode, and OpenCode Go turns join the same id dedupe
as local ones, so a turn seen from two machines (a synced transcript directory,
say) counts once. Kimi turns on a source still land in Kimi's lane, and a lane another
machine uses appears on this one even if it has never run that agent.

A host that does not answer is asked again after two minutes. Turns already
fetched keep counting until they age out, and the cockpit footer says what went
wrong. When it works, the footer reads `collected 3s ago · with thx`. A source
that resolves to this machine is skipped rather than counted twice.

## Privacy

Burn Bar reads your Claude, Codex, Grok, Zcode, and Antigravity transcripts
(plus the Grok Bot desktop app store and OpenCode's local SQLite metadata when present) to count tokens and read
Grok billing snapshots. From them it keeps timestamps, token counts, model names
and opaque message/request ids, plus the transcript paths it uses as cache keys,
never prompt or reply text. Its own network traffic goes only where configured:
HTTP to `ollamaUrl` (default `http://127.0.0.1:11434`) and `ssh` to `localHost`
when a compute GPU was detected and `localHost` is another machine; HTTPS to
Kimi's API (`/me` and `/usages`) when `KIMI_API_KEY` is set; HTTPS to OpenCode
Go's usage API (`https://opencode.ai/inference/go/v1/usage`) when an OpenCode
Go API key is configured (`OPENCODE_GO_API_KEY` or
`~/.local/share/opencode/auth.json`); and HTTP to
`hexUrl` (`/api/ps`, `/api/tags`, `/api/version`, `/_meter/usage`) when
`hexUrl` is set; and `ssh` to each host in `sources`, which answers with token
counts only (see Other machines). Optional private sync uses SSH to the paired machine. The meter on an Ollama box logs one line per request: path,
model, status, two token counts, latency and client address, never prompts or
replies.

Each card also names the account it is reading (an email, else a name), for
anyone who runs more than one subscription. That comes from the login file or
usage record each tool already keeps: the `oauthAccount` block of
`~/.claude.json`, the ChatGPT identity in `~/.codex/auth.json`,
`$GROK_HOME/auth.json`, `~/.local/state/omarchy/agents/usage/agy.json`, and the
owner of the Kimi key that Kimi's own `/me` call returns. Those login files also
hold the tokens that grant access; Burn Bar reads account labels and binds private sync to workspace IDs
without sending those IDs, and the tests fail if any token reaches its output. The
**Account names** switch in SETUP hides it. It shows the default config of each
tool, not a profile chosen with an environment variable.

It also runs Omarchy's own usage collectors (`claude`, `codex`, `agy`) every
few minutes to keep the plan limits fresh. Those are Omarchy's, not Burn Bar's,
and they contact your providers with the sign-ins each tool already saved; Burn
Bar never touches those credentials itself. So "nothing leaves the machine" is
not a claim this README makes. Read [SECURITY.md](SECURITY.md) for the full
list before installing.

## Settings

Set from the Omarchy plugin settings UI, or in `shell.json`.

| Key | Default | Meaning |
|---|---|---|
| `look` | `strip` | What sits in the bar: `strip`, or `flames` for one flame per pace state (see Pace flames) |
| `width` | 150 | Minimum width in px: the floor the strip grows from, or its fixed width with `stretch` off (raised automatically if too narrow for the configured cells) |
| `stretch` | false | Fill the free room between the strip and the next section of the bar. Off means a fixed size |
| `lanes` | `""` | Comma list of lanes to show (`agy,claude,codex,grok,kimi,zcode,opencode,local`). Empty means every lane this machine knows |
| `laneOrder` | `""` | Comma-separated subscription IDs. Defaults to `agy,grok,claude,codex,kimi,zcode,opencode`. Unknown and repeated IDs are ignored. Missing IDs follow in default order |
| `hero` | `budget` | Remaining budget and sustainable pace (`budget`) or token activity (`tokens`) |
| `glow` | `pace` | What lights a card up: `pace`, `burn`, `spent`, `stop` or `off` |
| `showSession` | false | Show all five-hour limits. Urgent sessions always appear. Antigravity keeps its five-hour quota visible when no weekly quota is available |
| `advice` | true | With two or more subscriptions, name the one to use next on the strip when nothing is over pace. The local GPU is never suggested |
| `showAccounts` | true | Name the login each subscription is signed in to, on its card and in its tooltip. Turn it off before a screen share |
| `maxPerLane` | 10 | Physical ceiling per visible lane in tenths of an inch (2-40; `10` = 1 inch per lane). Still shrinks when the bar is crowded; floor always wins |
| `maxWidth` | 2400 | Ceiling for the fill, px |
| `stretchGap` | 14 | Breathing room kept between the strip and the neighbour it grows towards, px |
| `bars` | 12 | Cells per cloud agent (the collector makes exactly this many buckets) |
| `windowMinutes` | 300 | How far back the cloud lanes and the cockpit chart reach (5 hours by default, aligned with 5-hour provider windows) |
| `refreshIntervalSec` | 5 | Collector cadence |
| `limitsRefreshSec` | 300 | How often Omarchy's usage collectors are asked for fresh Claude, Codex, and Antigravity plan limits (60-3600) |
| `showGauges` | true | Weekly/monthly quota columns beside the cloud lanes |
| `showLocal` | true | Allow the local intelligence lane. It still stays hidden until a compute GPU is detected (or when `ollamaUrl` points at the same box as `hexUrl`) |
| `localCells` | 9 | Cells in the local lane (= length of the sample ring) |
| `localRefreshMs` | 2500 | Poll interval for the local GPU runner (1000-10000). Ignored when no GPU is detected |
| `localThreshold` | 8 | Load above this counts as actively inferencing (Ollama; Strata uses authoritative in-flight request state when available) |
| `localRuntime` | `auto` | Which local inference server to watch on this GPU: `auto`, `ollama`, or `strata` |
| `ollamaUrl` | `http://127.0.0.1:11434` | Where Ollama answers. Set to `http://nano:11434` for a Jetson |
| `strataUrl` | `http://127.0.0.1:8080` | Where a local Strata server answers (loopback only). When Strata has an API key enabled, Burn Bar reads it automatically from Strata's local launch config (`~/.local/state/strata/launch/*.json` / `~/.config/strata/launch-presets/*.json`, bound to the running launch: live last-run PID, port-or-model match), or from `STRATA_API_KEY` / read-only `STRATA_TELEMETRY_KEY` in env or `~/.env`. When `STRATA_TELEMETRY_KEY` is set, status and token metering stay on read-only `/v1/telemetry` and do not discover or use the full API key; Load and Unload still need `STRATA_API_KEY`. Note that `/v1/telemetry` exposes only the last 12 finished requests — requests that finish beyond those between polls are not counted — vs 500 on `/metrics?requests=all`. When `hexUrl` equals `ollamaUrl`, `auto` still probes Strata on `strataUrl` and uses the local lane only if Strata answers there; pin `localRuntime` to `strata` to run the Strata lane unconditionally |
| `localHost` | `localhost` | `localhost` for a GPU on this machine, or an ssh alias of another Ollama box |
| `meterUnit` | `ollama-meter` | The unit on that box whose journal carries one line per request |
| `hexUrl` | `""` | Shared Ollama box URL reached over HTTP (e.g. `http://hex:11434`). Empty disables network probes for the shared box |
| `sources` | `""` | Other machines whose transcripts count toward the same strip: ssh aliases, space or comma separated, up to 8 (see Other machines). Empty reads only this machine |
| `themeColors` | true | Take each lane's hue from the active Omarchy theme; off pins the built-in colour ramp |
| `emberFlicker` | true | Live flicker on hot cells |
| `sparks` | true | Rising embers while anything is burning |

Bucket length is `windowMinutes / bars`, so the defaults give twelve 25-minute
buckets on the strip and the same twelve in the cockpit chart.

### Width

The strip can run at a fixed width (`stretch: false`, the default) or elastically
fill free room on the left section of the bar (`stretch: true`), the way the Now
Playing deck does. When placed on the left section with `stretch: true`, Burn
Bar measures the gap to the centre section, accounts for every sibling in its
row (sharing space proportionally with other elastic partners when crowded), and
scales cleanly between `width` and `maxWidth` (capped by `maxPerLane`). Placed
in `center` or `right`, it stays cleanly locked to `width` so it never enters a
shrink loop or crowds right-edge icons.

## Tests

```sh
./tests/test.sh
```

The test suite covers 367 Python tests and 139 Node tests, plus an end-to-end
synthetic fixture under a pinned clock. The layout tests exercise all 720
six-lane orders plus OpenCode Go placement at every slot and 512 combinations
of visibility, gauges and local compute.

- **Manifest & QML contracts:** `omarchy plugin validate` (skipped cleanly on
  headless hosts without `omarchy`), 1:1 `defaults`/`schema` parity, `bars` and
  `localCells` clamp parity across `manifest.json`, `Service.qml`, and
  `BarWidget.qml`, zero duplicate root declarations, zero QML id/property
  shadowing, and strict `Commons.Color` Qt 6.12 qualification.
- **Collector & pace math:** early `collect.lock` concurrency safety, Go
  zero-time reset handling, Kimi HTTPS/NaN hardening, cursorless journal dedupe
  and window-widen backfill, `window_id` reset-jitter resilience, Antigravity
  paused-snapshot retention, Zcode ring-rotation retention, Grok plan changes,
  cache-read exclusion, tail-fingerprint rewrites, and account-secret isolation.
- **Local telemetry & Ollama meter:** `sh -s` SSH telemetry, binary `/proc`
  reading, NVIDIA/AMD/Tegra discovery, RFC 9112 request/response framing, body
  and concurrency bounds, rotation locking, >64 KiB JSON tail fallback, and
  `/_meter/usage` restart persistence.
- **Strip, cockpit & Law 17:** 512-subset lane allocation, crowded-bar yielding,
  guidance and 5-hour session heat, Pace Flames contrast and state ranking,
  `Esc` auto-repeat focus guard, and single-row layout checks for one to nine
  cards at `1600x1000` logical and `1920x1080` with scaled fonts.

## Changes

Hover over the strip or flames, or open the panel to see **Burn Bar v3.4.0**
beside the token total. Setup shows the same installed version.
See the [changelog](CHANGELOG.md) for release notes.

## Credits

Omarchy is [DHH](https://github.com/dhh)'s and Basecamp's desktop; Burn Bar is
a plugin on top of it and claims none of the underlying shell. The local lane
grew out of the earlier `local-intelligence` plugin and absorbed it in 1.2.0;
in 1.5.0 it moved to a Jetson down the hall. Written by Larry and Dex with
Fred Nix. 2.1 was reviewed before release by Grok 4.6 and Kimi k3 (see
[docs/review-2.1.md](docs/review-2.1.md)); 3.0 shipped after a full 5-agent
top-to-bottom bug and security audit (76 verified fixes) alongside the
Precision Flight-Deck visual overhaul. MIT.

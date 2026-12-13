![Burn Bar 3.0 Hero Banner](assets/banner.jpg)

# Burn Bar 3.0

[![Version](https://img.shields.io/badge/version-3.0.0-00e5ff?style=flat-square&labelColor=0b111d)](CHANGELOG.md)
[![Platform](https://img.shields.io/badge/Omarchy-Shell%20Plugin-ff7a18?style=flat-square&labelColor=0b111d)](manifest.json)
[![Tests](https://img.shields.io/badge/tests-435%20passing-10b981?style=flat-square&labelColor=0b111d)](tests/test.sh)
[![License](https://img.shields.io/badge/license-MIT-8b5cf6?style=flat-square&labelColor=0b111d)](LICENSE)

An Omarchy bar widget and flight-deck cockpit for everyone paying for more than
one AI subscription. It reads what **this machine actually uses** (Google
Antigravity, Claude, Codex, Grok, Kimi, Zcode, local NVIDIA/AMD/Jetson GPUs,
and shared Ollama boxes) and turns it into one machined thermal strip (or
compact Pace Flames) in the bar, plus a zero-scroll click-to-open cockpit that
tells you **what to do**: which subscription has budget in the bank, which one
needs a rest and until when, and which one to reach for next.

## What's New in 3.0

- **Precision Flight-Deck Visual Overhaul:** Machined recessed strip bezel,
  vertical thermal cell gradients, haloed white-hot even-pace cursors, a live
  **Fleet Burn Share Ribbon** across the cockpit header, high-contrast tactical
  dispatch callsign badges, calibrated quarter-grid Burndown flight plots with
  target reticles and dry-out diamonds, luminous card crowns with live status
  orbs, and real animated QML toggle pills + radio reticles in SETUP.
- **Google Antigravity (`agy`) & Shared Ollama (`hex`) Support:** Full
  Antigravity transcript, quota, tier, and paused-snapshot tracking on the far
  left of the strip and cockpit, plus whole-box shared Ollama monitoring and
  optional multi-client `/_meter/usage` telemetry.
- **Pace Flames Mode:** Opt-in compact icon mode showing one flame per pace
  state (hot to cold) inside an obsidian capsule when you want glanceable pace
  without a full strip.
- **Zero-Scroll Responsive 2-Row Cockpit (Law 17):** Automatic density
  tightening, 960 px ceiling clamping, 2-row `GridLayout` wrapping for 6-8
  cards, and bounded in-place list boxes so every card and control stays on
  screen at once with zero page scrolling or clipping.
- **76-Bug Full-Stack Audit & Security Hardening:** Early collector locking,
  RFC 9112 framing and concurrency/size bounds in `ollama-meter.py`, shell-safe
  `sh -s` SSH telemetry, `Esc` auto-repeat protection, and 435 automated tests.

![The Burn Bar cockpit: a guidance banner, then one card per subscription](docs/img/cockpit.png)

Everything in the UI screenshots below is real, captured directly from the
running plugin on recorded daily usage (16.1M tokens in 24 hours across 2,404
turns and 75 sessions). Nothing in the UI captures was fabricated; the captions
and callouts are the only annotations added.

## System Architecture

![Burn Bar 3.0 System Architecture](assets/architecture.jpg)

```mermaid
flowchart LR
  subgraph Sources["Telemetry Sources"]
    Cloud["6 Cloud AI Lanes\n(Antigravity, Claude, Codex, Grok, Kimi, Zcode)"]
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
| **Grok** | `~/.grok/sessions/**/updates.jsonl` | Billing log + Grok Bot app store snapshot | Narrow lane + card, automatic plan-change detection |
| **Kimi** | Claude transcripts filtered by `kimi-*` model id | Direct HTTPS `/usages` + `/me` when `KIMI_API_KEY` is set | Narrow lane + card, 5-minute backoff on empty/failed probes |
| **Zcode** | `~/.zcode/cli/rollout/model-io-sess_*.jsonl` | Burn only (no public quota endpoint) | Narrow lane + card, ring-safe request-id retention |
| **Shared Ollama (`hex`)** | Local ledger (`"source": "hex"`) + optional `hexUrl` (`/api/ps`, `/api/tags`, `/_meter/usage`) | Whole-box VRAM, warm models, swaps, multi-client tok/s | Dedicated `HEX` card (auto-merges with local lane when pointed at the same box) |
| **Local GPU** | Ollama journal / `ollama-meter` + NVIDIA / AMD sysfs / Tegra telemetry | Offload share + GPU load, power, temp, VRAM, clock | Rightmost violet reactor core + load strip + Model Control |

## What it tells you to do

![The guidance banner and the what-to-do line that leads every card](docs/img/guidance.png)

Budget means an **even spend across the window**. Two numbers decide
everything: how much of the plan is used, and how much of the clock. From those:

- **BANKED 49%**, with a clock: `3d 10:03:03 in the bank`. You are ahead. The
  figure is the share of the plan an even spend would have used by now and you
  did not. Leave a sub alone and the clock climbs a second every second, which
  is what "take time off and it comes back to budget" looks like. Shown only
  when you are ahead, never when you are behind.
- **COME BACK IN 8:36:42**, `if you stop · Sun 10:55 PM · 5% over`. You are
  behind. It counts down to the moment the even-spend line catches up with what
  you have already burned. The condition is printed because it is a promise that
  only holds if you stop.
- **BACK AT THE RESET**, with the reset and a countdown. The plan is spent, and
  nothing brings it back sooner.
- **ON PACE**. Within 5% of an even spend. Carry on.

Above the cards, one banner answers the question you actually opened the panel
with: **USE GROK NEXT**, and why (`49% of its week is banked, about 3d 10h
ahead · resets in 3d 8h`), then who is next and when each resting sub is back.
When a reset is close with budget unspent it becomes **USE GROK NOW: use it or
lose it**. When you are already burning the right one it says **KEEP USING
GROK** instead of telling you to switch to what you are on.

![Two subscriptions get a pick; one subscription gets none](docs/img/needs-a-choice.png)

The rules it keeps, so the advice is worth acting on:

- **It needs a choice.** Two or more subscriptions, or it says nothing. One sub
  leaves nothing to choose between.
- **Never the local GPU.** This is about where you stand on your plans, not
  about where work should run.
- **Only a sub that is ahead is ever suggested.** The winner is the one with the
  most plan left against the clock it has left, which compares a week and a
  month on the same scale and turns into earliest-deadline-first as a reset
  nears.
- **A lane you unticked is left out.** No card, no cells, no badge, no advice.
- **A full 5-hour session window blocks a sub**, even with its week wide open,
  and so does one that will be full inside half an hour. Claude is blocked too
  while its 5-hour window is the one that bites (see below), so the strip never
  warns that it is running dry and suggests it in the same breath. Sending you
  into a wall is not guidance.
- **A snapshot is not treated as exact.** Grok only reports its quota when Grok
  starts, so that figure needs five times the margin before it is suggested,
  more again once Grok has been used since, and the words say when it was
  measured (`as of Sun 1:50 PM, used since`, and `BANKED ~49%`).
- **The clocks hold still while you burn.** A provider's percentage only moves
  when it is re-measured, so running the clock past that moment would let
  "banked" climb and then jump back. It ticks while you rest and holds while
  you work.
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
coding transcripts (Claude, Codex, Grok, Zcode, and Antigravity) to count
tokens. It keeps numbers, model names and opaque message/request ids from them,
never text, and it triggers Omarchy's own usage collectors, which contact your
providers with the sign-ins you already have.

Local AMD telemetry reads available `amdgpu` DRM/sysfs counters for
device-wide GPU utilisation, temperature, clock and power. Unsupported
counters are withheld. Dedicated VRAM counters are omitted because they
do not describe an integrated GPU's shared-memory budget. A resident
Ollama model is still required for the lane to report inference activity.

## The strip

![The strip with its two chips: a warning when something is over pace, advice when nothing is](docs/img/strip-chips.png)

The chip beside the cells speaks guidance, not multipliers. While a sub is past
an even spend it says what to do about it: `CLAUDE  REST 8H`, or `SPENT`. Click
it and it fades, and stays gone until that sub reaches a worse stage or its
window rolls over. With nothing to warn about it names the sub to use next, in
that sub's colour. Turn the advice off in SETUP if you only want warnings.

Claude's 5-hour window gets the chip too, the moment it is the one that bites:
running dry before its reset at the measured rate (`CLAUDE 5-HOUR  OUT IN 40M`,
then `RUNNING OUT` once that moment passes) or spent (`SPENT, BACK 2H`). How
much is gone and how far over pace it is are not reasons on their own: 70% with
the clock on its side is not news. It outranks a week that is merely over pace,
because it locks you out in hours and a week takes days; a week that is spent
or way over keeps the chip, because that wall is already up. While the 5-hour
chip shows it is the only thing on the strip or in the cockpit that pulses.

![Hovering a lane: the numbers, then where that sub stands](docs/img/tooltips.png)


```
AGY │ CLAUDE ◄── time ──┤ now ├── time ──► CODEX │ GROK │ KIMI │ ZCODE ║ LOCAL ──► seconds
```

Lanes only appear for AIs present on this machine. Claude burns on the left and
Codex on the right, with the newest bucket for the mirrored pair sitting against
the centre divider so the divider is always "now" and time radiates outward.
Additional lanes (Antigravity, Grok, Kimi, and Zcode) ride alongside as narrow
bands when present, or take a primary side if Claude or Codex is absent. The
agents read as one instrument instead of separate widgets that happen to be
adjacent.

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
Claude orange, Codex teal/emerald, Grok violet, Kimi cyan, Zcode amber, local
violet). Hovering a section brightens it and shows a tooltip for **that agent
only**: totals, the current bucket, session count, account label, and quota
standing for the cloud lanes (plus Claude's 5-hour window while it is about to
run out and snapshot age for Grok or paused Antigravity); state, load, backend,
resident model, and warm-model count for local.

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
| Red, on fire | Going into debt: more than the margin above an even spend, or spent |
| Green, steady burn | On pace: within the margin either side |
| Blue, gone cold | More in the bank than the time left can use: more than the margin below |
| Dashed grey | Not measured: no limit reading, or one too old to trust. Never guessed |
| Grey, struck through | The collector failed. Not red, because red now means on fire |

The margin is 15% of the even spend still ahead: fifteen points of the plan
just after a reset, closing to nothing at the rollover, because the nearer the
deadline the less time is left to correct.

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
flame holding Claude pulses, and only while its 5-hour window is the thing that
bites.

## The cockpit

Left click the strip. A guidance banner, then one card per subscription, laid
out at equal width (wrapping cleanly into two rows when more than five cards are
shown or when the screen is narrow). The panel never scrolls at page level and
never clips: it measures the screen it opens on, engages tighter density (shorter
graphs, closer rows, a one-line footer, and bounded in-place scrollable lists
for long model or window lists) on shorter screens, and tightens automatically if
the rendered content still exceeds the room available. A subscription that is not
ticked in SETUP has no card, and one that burned nothing in the window folds its
burn half down to a single line. The local GPU and shared Ollama box (`hex`) are
cards like the rest.

![Anatomy of a subscription card](docs/img/anatomy.png)

**Header & Fleet Burn Share Ribbon.** Tokens burned in the exact trailing window
(fresh input, cache writes and output; cache reads are left out, and they are
billed too, at a lower rate), turns and sessions across every cloud agent shown,
the share kept on local or shared Ollama, a SETUP button, and a refresh button.
Directly underneath sits the 4 px **Fleet Burn Share Ribbon**: a live
proportional spectrum bar across every active AI and local/shared offload so you
can read the entire fleet balance in 50 ms before scanning individual cards.

**A subscription card**, top to bottom:

- *Luminous crown, live orb, name and verdict.* Each card wears a tapered top
  accent crown, a subtle vertical obsidian surface gradient, a live status orb
  (pulsing while burning right now), the signed-in account and plan tier, and a
  verdict pill: ON TRACK, AT PACE, OVER or WAY OVER. Over starts 5% past an even
  spend across the strip, card border, glow, and instruction so they never
  disagree.
- *What to do.* The directional-gradient callout described above: banked, come
  back, back at the reset, or on pace. It leads the card because it is the first
  thing you want to know.
- *Headline.* Budget (how much of the plan is spent) or tokens (raw burn in
  the window). Click it to flip, or pick one in SETUP. A subscription whose
  quota cannot be measured falls back to tokens.
- *Burndown.* A calibrated quarter-grid flight plot with `100%`/`50%` scale
  watermarks. The dashed diagonal is an even spend across the window, the
  glowing solid curve is what actually happened, a breathing target halo marks
  your exact position now, and a dashed projection carries the current rate to
  the reset or to a crimson diamond intercept where the plan runs dry.
- *The instruction.* What you can spend per hour and still make it, when the
  plan runs dry at this rate, and when to stop today so tomorrow keeps its own
  share (only when today's share really would run out today).
- *Windows.* Every limit the provider reports, each with a framed gradient
  gauge, reset time, and a haloed white-hot tick for where an even spend would
  be. A window whose reset has passed reads "rolled over" with the percentage
  withheld, untouched rolling windows read "untouched", and a stale or expired
  record says so cleanly.
- *Burn.* Tokens per minute now, over the last hour and over the whole window,
  with recessed thermal-gradient bars and 1 px incandescent top caps on the same
  heat ramp as the strip.
- *Token mix.* Input, cache write and output, with cache reads on their own
  line and their share of everything the model took in. That is a token share,
  not a cost saving.
- *By model.* Spend split by model with share bars (plus a `BY CLIENT`
  leaderboard, optional remote GPU vitals, and swap-thrash eviction warning on
  the `HEX` card when backed by an `ollama-meter` `/_meter/usage` proxy).

The four places a subscription can stand, from the same capture:

| Behind | Spent | Ahead | On pace |
|---|---|---|---|
| ![Claude: come back in 8:36:42](docs/img/card-behind.png) | ![Codex: back at the reset](docs/img/card-spent.png) | ![Grok: banked 49%, use next](docs/img/card-ahead.png) | ![Kimi: on pace](docs/img/card-onpace.png) |

**Tokens instead of budget.** The same cards with the headline flipped:

![The cards with tokens as the headline](docs/img/headline-tokens.png)

**5-hour session windows** are hidden by default, because the weekly and
monthly windows are usually the ones that bite. Turn them on in SETUP and they
take their place above the rest. Hidden or not, a full or running-dry 5-hour
window on any subscription (Claude, Codex, Kimi, Antigravity) keeps that sub out
of the advice, can claim the strip's `5-HOUR` chip (with at most one pulse on
screen), and surfaces on its card: how much is gone, when it runs out first,
then when it resets by the clock and counting down (a narrow card shortens the
reset, never the run-out), and its own OVER / WAY OVER verdict when its ratio
earns it, otherwise RUNNING DRY or SPENT. Calm, it stays out of the way.

**Stop-clock & offload autopilot.** When no sub is over pace or hot on a 5-hour
window, the strip chip surfaces an actionable daily stop-clock (`STOP 4:40P`)
whenever current burn rate will exhaust today's share within 12 hours. When
every cloud subscription is resting or spent and a shared Ollama box is online,
idle, and has a model warm, the strip offers `USE HEX` and the cockpit banner
names the warm model ready for offload.

![The same cards with 5-hour session windows turned on](docs/img/session-windows.png)

### The glow

A card lights up for one reason, which you choose in SETUP. One reason at a
time on purpose: a glow that could mean four things tells you nothing from
across the room. Over pace climbs amber to red and breathes while there is
still something to slow down; a window that is already spent burns steady.
Burning now also lights the local GPU card while the GPU is working.

![Three real captures of the same moment: over pace, burning now, budget spent](docs/img/glow-reasons.png)

### SETUP

Every option in one place, three framed avionics columns, no scrolling. Burn Bar
3.0 uses authored QML animated pill toggle switches, precision radio reticles, a
version badge, and a connected segmented `HISTORY WINDOW` selector (`3h`, `5h`,
`12h`, `24h`). Each row writes through the bar, so it survives a restart, and
the notes beside each subscription carry the same live guidance as the cards.

![The SETUP page](docs/img/setup.png)

### The local GPU card

<img src="docs/img/local-card.png" alt="The LOCALHOST card on an RTX 5070 laptop" width="360" align="right">

It has no plan to run out of, so it leads with what it kept off the frontier
models instead. It is never suggested as a sub to use, and it only glows for
"burning now". This one is an RTX 5070 laptop at idle: 5 W, 57 degrees, 13
models installed, none warm.

<br clear="right">

**What the local GPU card shows**

- The box's name and state (LOCALHOST / NANO · IDLE / INFERENCING / OFFLINE),
  then the GPU name, backend (`CUDA`, `ROCM`, or `TEGRA`), and Ollama version.
  If residency answered but hardware telemetry or ssh did not, this line turns
  red and says why, never a board full of zeros.
- *Local tokens*: how many tokens burned on the Ollama box over the same
  window, with a gauge for the **offload share**: local tokens as a fraction
  of everything that burned (local + all cloud agents). Below it, prompt /
  generated counts and the model that did most of the work. The header offload
  share, the local GPU card's token summary, and the strip's local tooltip all
  carry the same numbers.
- Six telemetry tiles (2×3 in single-row mode, 3×2 when cards wrap): GPU load
  with the ollama processes' CPU share, power draw with the GPU rail underneath
  where available, temperature with a plain-language state, memory used of total
  with the models' share and free headroom, GPU clock against its ceiling, and
  warm-model count with sample age and poll interval.
- Load and power traces, one cell per sample: height is intensity, brightness
  is recency. The caption states the span the ring actually covers.
- *Resident models*: everything Ollama currently holds in memory: parameter
  count, quantisation, family, the VRAM each one actually occupies, context
  length, and "evicts in" (or "pinned"), read from Ollama's own `expires_at`.
  Long lists scroll in place inside a bounded density-aware box so they never
  push the footer off screen; subscription cards likewise show up to four models
  under **BY MODEL** (bounded in place when cards wrap).
- *Model control*: pick any installed model and **Load & keep warm**
  (`keep_alive: -1`) or **Unload** (`keep_alive: 0`) without leaving the bar.
  A load first drops the box's page cache over ssh (see "On nano" below);
  embedding-only models are warmed through `/api/embed`, since generate
  refuses them.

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
  `promptId` (estimate; Grok leaves no full API ledger). Weekly credits from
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
A wedged run is killed by a 75-second watchdog. It never fails silently.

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
names never cross. Claude and Zcode turns join the same id dedupe as local ones,
so a turn seen from two machines (a synced transcript directory, say) counts
once. Kimi turns on a source still land in Kimi's lane, and a lane another
machine uses appears on this one even if it has never run that agent.

A host that does not answer is asked again after two minutes. Turns already
fetched keep counting until they age out, and the cockpit footer says what went
wrong. When it works, the footer reads `collected 3s ago · with thx`. A source
that resolves to this machine is skipped rather than counted twice.

## Privacy

Burn Bar reads your Claude, Codex, Grok, Zcode, and Antigravity transcripts
(plus the Grok Bot desktop app store when present) to count tokens and read
Grok billing snapshots. From them it keeps timestamps, token counts, model names
and opaque message/request ids, plus the transcript paths it uses as cache keys,
never prompt or reply text. Its own network traffic goes only where configured:
HTTP to `ollamaUrl` (default `http://127.0.0.1:11434`) and `ssh` to `localHost`
when a compute GPU was detected and `localHost` is another machine; HTTPS to
Kimi's API (`/me` and `/usages`) when `KIMI_API_KEY` is set; and HTTP to
`hexUrl` (`/api/ps`, `/api/tags`, `/api/version`, `/_meter/usage`) when
`hexUrl` is set; and `ssh` to each host in `sources`, which answers with token
counts only (see Other machines). The meter on an Ollama box logs one line per request: path,
model, status, two token counts, latency and client address, never prompts or
replies.

Each card also names the account it is reading (an email, else a name), for
anyone who runs more than one subscription. That comes from the login file or
usage record each tool already keeps: the `oauthAccount` block of
`~/.claude.json`, the ChatGPT identity in `~/.codex/auth.json`,
`$GROK_HOME/auth.json`, `~/.local/state/omarchy/agents/usage/agy.json`, and the
owner of the Kimi key that Kimi's own `/me` call returns. Those login files also
hold the tokens that grant access; Burn Bar takes the one display field and
drops the rest, and the tests fail if any token reaches its output. The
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
| `lanes` | `""` | Comma list of lanes to show (`agy,claude,codex,grok,kimi,zcode,local`). Empty means every lane this machine knows |
| `hero` | `budget` | Card headline: `budget` or `tokens` |
| `glow` | `pace` | What lights a card up: `pace`, `burn`, `spent`, `stop` or `off` |
| `showSession` | false | Always list 5-hour session windows on the cards. Off, Claude's still appears on its card and the strip while it is the one about to run out (and Antigravity keeps its 5-hour window when no weekly window exists) |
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
| `localRefreshMs` | 2500 | Poll interval for the Ollama box (1000-10000). Ignored when no GPU is detected |
| `localThreshold` | 8 | Load above this counts as actively inferencing |
| `ollamaUrl` | `http://127.0.0.1:11434` | Where Ollama answers. Set to `http://nano:11434` for a Jetson |
| `localHost` | `localhost` | `localhost` for a GPU on this machine, or an ssh alias of another box |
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

Runs **435 automated tests** (317 Python unit tests + 118 Node `.cjs` tests
across 10 suites) plus an end-to-end synthetic fixture run under a pinned clock:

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
- **Strip, cockpit & Law 17:** 256-subset lane allocation, crowded-bar yielding,
  guidance and 5-hour session heat, Pace Flames contrast and state ranking,
  `Esc` auto-repeat focus guard, and exact pixel-height budgets proving 1-row
  and 2-row worst-case cockpits fit `1600x1000` logical and `1920x1080` with
  zero page scrolling or clipping.

## Changes

See [CHANGELOG.md](CHANGELOG.md). The running version (`3.0.0`) is printed at
the foot of the cockpit and in SETUP, read live from [manifest.json](manifest.json).

## Credits

Omarchy is [DHH](https://github.com/dhh)'s and Basecamp's desktop; Burn Bar is
a plugin on top of it and claims none of the underlying shell. The local lane
grew out of the earlier `local-intelligence` plugin and absorbed it in 1.2.0;
in 1.5.0 it moved to a Jetson down the hall. Written by Larry and Dex with
Fred Nix. 2.1 was reviewed before release by Grok 4.6 and Kimi k3 (see
[docs/review-2.1.md](docs/review-2.1.md)); 3.0 shipped after a full 5-agent
top-to-bottom bug and security audit (76 verified fixes) alongside the
Precision Flight-Deck visual overhaul. MIT.
